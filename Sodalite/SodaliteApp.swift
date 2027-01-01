import SwiftUI
import AetherEngine
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

#if os(iOS)
/// Drives app orientation: the app rotates freely on iPhone; a fullscreen player session narrows it
/// via PlayerOrientation.playerMask (nil in follow mode = free rotation); iPad allows all. The
/// delegate method overrides Info.plist at runtime.
final class OrientationAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        if UIDevice.current.userInterfaceIdiom == .pad { return .all }
        return PlayerOrientation.playerMask ?? .allButUpsideDown
    }

    /// Sodalite#81: iOS relaunches the app to deliver background download events. The container
    /// recreates the session on launch; this handler is called once the session reports that every
    /// event has been delivered.
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        guard DownloadSessionDelegate.identifiers.contains(identifier) else { completionHandler(); return }
        DownloadRelaunch.store(completionHandler, for: identifier)
    }
}
#endif

struct SodaliteApp: App {
    #if os(iOS)
    @UIApplicationDelegateAdaptor(OrientationAppDelegate.self) private var orientationDelegate
    #endif

    // Shared singletons, NOT fresh instances: SwiftUI may build the App value and the @Environment default separately, and a fresh DependencyContainer spawns a zombie MusicPlaybackCoordinator that clears system Now-Playing on every engine state change.
    @State private var appState = AppState.shared
    @State private var dependencies = DependencyContainer.shared

    init() {
        // Back-wire so switchServer/removeServer can bump serverDidSwitch; must run before any switch fires.
        dependencies.appState = appState

        // Now that appState is wired, connect the pending-requests monitor (reads appState + Seerr service).
        dependencies.wirePendingRequestsMonitor()
        dependencies.wireMyRequestsWatcher()
        dependencies.seerrRejectionHandler.start()
        #if !os(macOS)
        let watcherDeps = dependencies
        MyRequestsBackgroundRefresh.register {
            let watcher = watcherDeps.myRequestsWatcher
            await watcherDeps.restoreSeerrSessionForBackgroundLaunch()
            if await BackgroundRefreshTask.waitFor({ watcher.isEnabled }) {
                watcher.reloadForActiveProfile()
                await watcher.refresh()
                await watcherDeps.syncAppIconBadge()
            }
            return MyRequestsBackgroundRefresh.keepScheduling(
                scope: watcherDeps.myRequestsScope,
                notifyEnabled: { watcherDeps.seerrNotificationPreferences.notifyMyRequests(scope: $0) }
            )
        }
        #endif

        #if os(iOS)
        // Register the background refresh that fires a local notification when new requests await approval.
        let deps = dependencies
        PendingRequestsBackgroundRefresh.register {
            let prefs = deps.seerrNotificationPreferences
            guard prefs.notifyPendingRequests else { return false }
            await deps.restoreSeerrSessionForBackgroundLaunch()
            // Without the session the monitor has nothing to count, and the chain would reschedule blind (PTD-204).
            _ = await BackgroundRefreshTask.waitFor { deps.pendingRequestsMonitor.isEligible() }
            await PendingRequestsSync.refreshAndSync(
                monitor: deps.pendingRequestsMonitor,
                preferences: prefs,
                jellyfinServerID: deps.activeServer?.id,
                jellyfinUserID: deps.activeUserID,
                syncBadge: { await deps.syncAppIconBadge() }
            )
            return true
        }
        // Show notifications as banners even while the app is foregrounded.
        PendingRequestsNotifier.configureForegroundPresentation()
        #endif

        #if os(macOS)
        MacPlayerWindowSession.installTerminationHook()
        #endif

        // Hand the live AppState/DependencyContainer to the intent layer so AppIntent.perform() drives navigation without rebuilding its own DI graph.
        IntentBridge.bind(appState: appState, dependencies: dependencies)

        // Cloud sync: attach after the container is fully built, then register
        // for the silent CloudKit pushes that drive near-real-time propagation.
        dependencies.attachCloudSync()
        Task { @MainActor in
            #if canImport(UIKit)
            UIApplication.shared.registerForRemoteNotifications()
            #elseif canImport(AppKit)
            NSApplication.shared.registerForRemoteNotifications()
            #endif
        }

        // Wire AetherEngine diagnostics into LogTap on EVERY build, App Store included: a playback bug
        // reported after 1.0 is only cheap to fix if the reporter can read the engine's own lines out of
        // Settings > Diagnostic Log instead of needing a Mac and a TestFlight seat. `.verbose` lines stay
        // out of this by construction (EngineLog sends those to OSLog .debug only), and LogTap.note strips
        // credentials on the way in, since a log this reachable is a log that gets pasted into an issue.
        EngineLog.handler = { line in
            LogTap.shared.note(line)
        }
        LogTap.shared.note(LogTap.environmentLine)

        // Same door for the Top Shelf code the app runs itself (the pre-render pass). What the extension
        // logged in its own process comes in from a file, on every activation, because the shelf runs
        // while the app is in the background.
        ShelfLog.sink = { line in
            LogTap.shared.note(line)
        }
        NotificationCenter.default.addObserver(forName: AppActivity.didBecomeActive,
                                               object: nil, queue: nil) { _ in
            LogTap.shared.importShelfLines()
        }

        // A measurement that outlives the app: the in-memory buffer is 300 lines and is wiped on
        // every launch, so a session that ends with a force-quit, a reboot, or an hour of standby
        // comes back holding the aftermath and none of the transition. Off by default, armed here
        // when the switch under the diagnostic log is on (AE#597).
        LogTap.fileSinkEnabled = UserDefaults.standard.bool(forKey: LogTap.fileSinkDefaultsKey)
        if LogTap.fileSinkEnabled { LogTap.startFileSink() }
        LogTap.noteLastCrash()
        if LogTap.fileSinkEnabled { CrashNote.arm(header: LogTap.environmentLine) }

        // The engine's own fetches, and AVPlayer's behind the AE#495 relay, answer a server-trust
        // challenge from the same pin store the app's sessions read. Same fingerprint, same
        // comparison, so browsing and playback cannot disagree about one origin: without this a
        // self-signed server would list its library and then refuse to play a frame.
        EngineTLS.serverTrustEvaluator = { space in
            guard let trust = space.serverTrust,
                  let offered = CertificateFingerprint.sha256(ofLeafIn: trust)
            else { return false }
            let host = ServerTrustStore.hostKey(host: space.host, port: space.port)
            return ServerTrustDelegate.shared.store.pinnedFingerprint(forHost: host) == offered
        }

        // Let the network layer raise the Local Network state without knowing what an AppState is
        // (Sodalite#92). Any request against a LAN server can be the one that finds out, so the
        // answer travels this way rather than up one call stack that happened to notice.
        #if os(iOS)
        let state = appState
        LocalNetworkAccess.onDenial = { state.isLocalNetworkDenied = true }
        #endif

        // Re-derive the cached TestFlight/sandbox flag from StoreKit 2; takes effect next launch (see LogTap.isDiagnosticBuild).
        Task {
            await LogTap.refreshDiagnosticBuildFlag()
        }
    }

    var body: some Scene {
        let theme = dependencies.appearancePreferences.resolvedTheme(
            isSupporter: dependencies.storeKitService.isSupporter
        )
        WindowGroup {
            AppRouter()
                .phoneLandscapeKeepsPhoneLayout()
                .environment(\.appState, appState)
                .environment(\.dependencies, dependencies)
                .environment(\.appearanceTheme, theme)
                .preferredColorScheme(.dark)
                .tint(theme.palette.control.color)
                // The extension draws the Top Shelf resume bar in this colour. Keyed on the
                // resolved value, not the stored preset, so losing supporter status moves the
                // shelf back to a free accent along with the rest of the app.
                .task(id: theme.palette.control.hex) {
                    TopShelfAccent.write(theme.palette.control.hex)
                    // The accent is part of every rendered cell's file name, so a change leaves the
                    // shelf holding artwork nothing will ask for again.
                    TopShelfRefresher.invalidate()
                }
                // Same bridge, same reason: the extension cannot read the app's preferences.
                .task(id: dependencies.appearancePreferences.showTopShelfRow) {
                    TopShelfEnabled.write(dependencies.appearancePreferences.showTopShelfRow)
                }
                // Third crossing of the same bridge. The shelf is redrawn afterwards because the
                // cells it is holding were built from the old choice and nothing else will ask.
                // Fourth crossing: an episode title the app veils must not sit on the home screen.
                .task(id: dependencies.spoilerPolicy(userID: appState.activeUser?.id).topShelfTitleVeil) {
                    let veil = dependencies.spoilerPolicy(userID: appState.activeUser?.id).topShelfTitleVeil
                    guard veil != TopShelfTitleVeil.read() else { return }
                    TopShelfTitleVeil.write(veil)
                    TopShelfRefresher.invalidate()
                }
                .task(id: dependencies.appearancePreferences.topShelfImage) {
                    TopShelfArtwork.write(rawValue: dependencies.appearancePreferences.topShelfImage.rawValue)
                    TopShelfRefresher.invalidate()
                }
                // Fifth crossing: a show hidden from Home's rows stays off the shelf as well.
                .task(id: appState.profileKey) { mirrorHiddenShowsToShelf() }
                .onReceive(NotificationCenter.default.publisher(for: .homeConfigDidChange)) { _ in
                    mirrorHiddenShowsToShelf()
                }
                .onReceive(NotificationCenter.default.publisher(for: .cloudSyncDidApplyChanges)) { _ in
                    mirrorHiddenShowsToShelf()
                }
                .onOpenURL { url in
                    handleDeepLink(url)
                }
                #if os(macOS)
                // Artwork runs up to the window's top edge with only the traffic lights over it;
                // the sidebar already names where you are, so the title is noise.
                .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
                // Hidden on the window rather than removed from the toolbar: `.toolbar(removing:
                // .title)` changed how the toolbar lays out, and with the sidebar collapsed its
                // toggle went into the overflow menu at the far right. The window keeps its title
                // for the Window menu and Mission Control.
                .navigationTitle(Text(verbatim: ""))
                #endif
        }
        #if os(macOS)
        // Wide enough for the sidebar plus a poster grid that is not one column, which is the shape
        // every library screen was laid out for.
        .defaultSize(width: 1280, height: 820)
        .commands {
            BackCommands()
            RefreshCommands()
        }
        // Restoration alone can bring back nothing: quit with only the player window open and the
        // next launch restores that one, which opts out of restoring, and no window at all.
        .defaultLaunchBehavior(.presented)
        #endif

        #if os(macOS)
        MacPlayerWindowScene()
        MacAboutWindowScene()

        MacSettingsWindowScene {
            MacSettingsWindowContent()
                .environment(\.appState, appState)
                .environment(\.dependencies, dependencies)
                .environment(\.appearanceTheme, theme)
                .preferredColorScheme(.dark)
                .tint(theme.palette.control.color)
        }
        #endif
    }

    /// Writes only on a change: the home-config signal fires for every row edit too, and each
    /// write would otherwise ask the shelf to reload.
    private func mirrorHiddenShowsToShelf() {
        guard let profile = appState.profileKey else { return }
        let mirror = DroppedSeriesStore.shelfMirror(for: profile)
        guard mirror != TopShelfHiddenShows.read() else { return }
        TopShelfHiddenShows.write(mirror)
        TopShelfRefresher.invalidate()
    }

    /// Handles `sodalite://item/{id}` and `sodalite://play/{id}` (TopShelf's display and play actions): stashes the id in AppState for AppRouter to resolve. Synchronously tears down any active player modal first, else a TopShelf tap waking the app from a paused player loses ~10s to the player's own appDidBecomeActive reload before AppRouter's .task(id:) cycles in.
    private func handleDeepLink(_ url: URL) {
        guard let route = DeepLinkRoute.parse(url) else { return }
        PlayerModalDismisser.dismissActive(logPrefix: "[SodaliteApp]")
        appState.requestPlayerDismissal &+= 1
        // Mask the prior detail view during the fetch + cover slide-in; AppRouter clears this once the new sheet takes over.
        appState.isResolvingDeepLink = true
        // Assigned before the id: AppRouter's .task is keyed on the id, so the flag has to be in place when it fires.
        appState.pendingDeepLinkAutoPlay = route.autoPlay
        appState.pendingDeepLinkServerID = route.serverID
        appState.pendingDeepLinkItemID = route.itemID
    }
}
