import SwiftUI
import os.log


struct AppRouter: View {
    @Environment(\.appState) private var appState
    @Environment(\.dependencies) private var dependencies
    @Environment(\.scenePhase) private var scenePhase

    /// Guards the initial restore + splash against SwiftUI re-firing `.task` on AppRouter disappear (e.g. player modal on screen), which would otherwise re-show the splash.
    @State private var hasRestored = false
    /// Cloud data that landed while a restore was running. That restore may already have read an
    /// empty keychain, so it runs once more when it is done instead of the arrival being dropped.
    @State private var cloudDataArrivedDuringRestore = false
    /// Same `.task` re-fire guard for the server-switch handler: records the last serverDidSwitch value handled so a player dismissal doesn't re-run the probe + Seerr restore.
    @State private var lastHandledServerSwitch = 0

    /// Non-nil while the launch-time profile picker is armed. Picking a profile flips isAuthenticated=true which hides it.
    @State private var launchPickerServer: JellyfinServer?

    /// ContinuousClock (keeps counting through device sleep) instant of the last .background
    /// entry; consumed on return to .active by consumeBackgroundInstant (issue #41). On tvOS the
    /// .inactive entry stamps it too: the screensaver never reaches .background.
    @State private var lastBackgroundedAt: ContinuousClock.Instant?
    /// Whether the trip stamped above reached .background, or only the screensaver's .inactive.
    @State private var tripReachedBackground = false
    /// Set while a due reprompt waits for the paused player or my-requests panel it closed to leave
    /// the screen.
    @State private var repromptAwaitsDismissal = false
    /// Non-nil while the who's-watching cover is up: which server's profiles it offers and why it was
    /// raised (the periodic reprompt for the active server, or a switch to a server this device holds
    /// no resumable session for, Sodalite#74).
    @State private var profileCover: ProfileCoverRequest?

    private struct ProfileCoverRequest: Identifiable {
        let server: JellyfinServer
        let context: LaunchProfilePickerView.Context
        var id: String { server.id }
    }

    /// Item fetched for an incoming deep link plus whether it should start playing; drives the fullScreenCover (non-nil = sheet shown).
    ///
    /// One value, not an item plus a parallel Bool: as two separate `@State`s the cover could be
    /// built from the new item while still reading the old flag, and a TopShelf play link then
    /// landed on the detail page instead of playing (cold launch, where the flag is written in the
    /// same update as the item).
    @State private var deepLinkPresentation: DeepLinkPresentation?

    /// Drives the WhatsNew fullScreenCover after the splash on a release-boundary launch; dismiss callback stamps the version seen.
    @State private var showWhatsNew = false
    /// A reprompt that came due while What's New was up; armed once it closes (R-LIFECYCLE-8).
    @State private var repromptDeferredByWhatsNew: (at: ContinuousClock.Instant, reachedBackground: Bool)?

    /// Last requestContentReload this view answered. `.task(id:)` re-fires with the same id on every
    /// reappear, and re-running the session refresh on each modal dismissal would be pointless traffic.
    @State private var lastHandledContentReload = 0

    /// Both platforms: its change callback is an iOS concern, but the path STATUS it snapshots is
    /// what tells an unreachable server apart from a device with no network (Sodalite#122).
    @State private var pathObserver = NetworkPathObserver()

    /// Whether the fullscreen music player is up, and who may present it (the router only while
    /// nothing above it has claimed it).
    private var nowPlaying: NowPlayingPresentation {
        dependencies.musicPlaybackCoordinator.nowPlayingPresentation
    }

    /// (server, user) identity of the active session. Background music is scoped to it and must stop when it
    /// changes: server switch, same-server profile switch (switchToUser, which does NOT bump serverDidSwitch),
    /// active-server removal, logout (activeServer/activeUser -> nil), and tvOS-user change all land here.
    private var activeSessionIdentity: String {
        "\(appState.activeServer?.id ?? "none")|\(appState.activeUser?.id ?? "none")"
    }

    /// A background launch (BGAppRefresh, a silent push) must not spend its budget on the foreground
    /// refresh; the real foreground runs it from `didBecomeActive`.
    private var launchIsInForeground: Bool {
        #if os(macOS)
        true
        #else
        UIApplication.shared.applicationState == .active
        #endif
    }

    private var launchPickerStillKnown: Bool {
        guard let server = launchPickerServer else { return true }
        return dependencies.listKnownServers().contains { $0.id == server.id }
    }

    /// Set by the first foreground run, so the launch run after the restore does not repeat it.
    @State private var didRunForegroundWork = false

    /// False while something is presented above the router and hosts the PIN cover itself: the
    /// profile picker here, or a `parentalGateHost()` surface such as the iOS Settings sheet.
    private var routerOwnsTheGate: Bool {
        profileCover == nil && dependencies.parentalGate.presenterStack.isEmpty
    }

    /// True while the who's-watching reprompt is up. A deep link or Continue Watching request waits
    /// behind it and resolves for whoever it lets in: it used to drop the cover, and the link that
    /// opened the app became a way past an entry-locked profile's only gate.
    private var repromptHolds: Bool { profileCover?.context == .reprompt || repromptAwaitsDismissal }

    /// A profile picker or PIN entry is up or may come due. The my-requests panel waits behind it,
    /// because its events belong to whoever it lets in, and steps aside unread when one comes due over
    /// it. A time away not yet weighed counts, so the panel neither stays up under the tvOS
    /// screensaver nor shows on return ahead of the reprompt decision.
    private var profileLocked: Bool {
        profileCover != nil || repromptAwaitsDismissal || lastBackgroundedAt != nil
            || dependencies.parentalGate.activeRequest != nil
    }

    private struct PendingLink: Equatable {
        let itemID: String?
        let held: Bool
    }

    private struct PendingContinueWatching: Equatable {
        let requested: Bool
        let held: Bool
    }

    /// Refresh the pending-approval count and, on iOS, keep the app-icon badge + notifications in sync.
    private func refreshPending() async {
        #if os(iOS)
        await PendingRequestsSync.refreshAndSync(
            monitor: dependencies.pendingRequestsMonitor,
            preferences: dependencies.seerrNotificationPreferences,
            jellyfinServerID: dependencies.activeServer?.id,
            jellyfinUserID: dependencies.activeUserID,
            syncBadge: { await dependencies.syncAppIconBadge() }
        )
        #else
        await dependencies.pendingRequestsMonitor.refresh()
        #endif
    }

    /// Who the Seerr connection belongs to, nil when there is none.
    private var seerrIdentityKey: String? {
        guard appState.isSeerrConnected else { return nil }
        return "\(appState.activeSeerrProfile?.serverID ?? ""):\(appState.activeSeerrProfile?.userID ?? ""):\(appState.activeSeerrUser?.id ?? 0)"
    }

    var body: some View {
        ZStack {
            if appState.isAuthenticated {
                TabRootView()
            } else {
                Group {
                    if let server = launchPickerServer {
                        LaunchProfilePickerView(server: server)
                    } else {
                        ServerDiscoveryView()
                    }
                }
                .themedRootBackground()
            }

            // Now-Playing is surfaced in the Music tab + track tap (not a global bar, which covered detail action buttons); both bump the coordinator's presentation request, observed below.

            // Splash overlays until restore finishes AND the minimum display time elapses, then cross-fades out (avoids a jarring snap on a <100ms restore).
            if appState.isLoading {
                SplashView()
                    .transition(.opacity)
            }

            // Masks the stale detail view (~1-2s) between deep-link player dismiss and the new fullScreenCover sliding in.
            if appState.isResolvingDeepLink {
                Color.black
                    .ignoresSafeArea()
                    .overlay {
                        ProgressView()
                            .tint(.white)
                    }
                    .transition(.opacity)
            }

            // Topmost, splash included: with Local Network access off, every screen underneath is
            // showing a wrong reason for the same one cause (Sodalite#92). Raised only once nothing
            // in the app is getting through, so a session another route is serving stays uncovered.
            #if os(iOS)
            if appState.isLocalNetworkDenied {
                LocalNetworkDeniedView {
                    await recheckLocalNetworkAccess()
                }
                .transition(.opacity)
            }
            #endif
        }
        .animation(.easeOut(duration: 0.4), value: appState.isLoading)
        .animation(.easeInOut(duration: 0.2), value: appState.isResolvingDeepLink)
        .animation(.easeInOut(duration: 0.2), value: appState.isLocalNetworkDenied)
        // Trakt follows the active profile; a connected one syncs right away (rate-limited inside).
        // onChange, not .task(id:): a task restarts whenever the router reappears under the player.
        .onChange(of: appState.profileKey, initial: true) { _, key in
            dependencies.trakt.activate(profile: key)
            dependencies.trakt.sync()
        }
        // Keyed on who is connected, not on the flag: a switch between two Seerr profiles keeps the flag true.
        // onChange, not .task(id:), for the same reason as the Trakt hook above.
        .onChange(of: seerrIdentityKey, initial: true) { _, identity in
            if identity != nil, appState.isSeerrConnected {
                Task { await refreshPending() }
            } else {
                dependencies.pendingRequestsMonitor.reset()
            }
        }
        .myRequestsPresentation(profileLocked: profileLocked)
        .onReceive(NotificationCenter.default.publisher(for: .seerrPendingRequestsShouldRefresh)) { _ in
            Task { await refreshPending() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .seerrRequestsDidChange)) { _ in
            Task { await refreshPending() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .cloudSyncDidApplyChanges)) { _ in
            // Fresh install: the initial restore finishes on an empty keychain and
            // routes to discovery before the first cloud-sync fetch lands. Re-run
            // the restore when synced data arrives so the profile picker appears
            // without an app relaunch.
            guard CloudArrivalRestorePolicy.shouldRerunRestore(
                isAuthenticated: appState.isAuthenticated, launchPickerShown: launchPickerServer != nil,
                launchPickerServerStillKnown: launchPickerStillKnown,
                hasKnownServers: true)
            else { return }
            guard !appState.isLoading else {
                cloudDataArrivedDuringRestore = true
                return
            }
            Task { await restoreSession() }
        }
        // The lifecycle runs off UIApplication's notifications, not scenePhase: a player (or any UIKit
        // fullScreen modal) over the router makes it disappear, and a disappeared view gets no
        // .task(id: scenePhase) or .onChange(of: scenePhase) at all, while .onReceive still fires.
        // Driven by scenePhase, the shield went up on the way out and never came down (Sodalite#237).
        #if os(macOS)
        .task(id: scenePhase) { handleLifecycle(scenePhase) }
        #else
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            handleLifecycle(.inactive)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            // Synchronous on the way out, so the shield is in the snapshot the system takes next.
            raisePrivacyShieldIfRepromptPossible()
            handleLifecycle(.background)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            handleLifecycle(.active)
        }
        #endif
        .task {
            guard !hasRestored else { return }
            hasRestored = true
            await restoreSession()
            if !didRunForegroundWork, launchIsInForeground { runForegroundWork() }
        }
        .task {
            // The change callback re-resolves the route on a Wi-Fi handoff, which a phone or a Mac
            // has and an Apple TV does not, and takes back what the old network proved (audit
            // NET-201). The monitor itself runs everywhere: NetworkPathSnapshot is what tells an
            // unreachable server apart from a device with no network at all (Sodalite#122).
            #if os(iOS) || os(macOS)
            pathObserver.onPathChange = { dependencies.networkPathDidSettle() }
            #endif
            pathObserver.start()
        }
        // The server is back within a running session, so re-learn what the launch could not
        // (Sodalite#122). Home has its own observer for its rows, TabRootView for its optional
        // tabs; these two are the rest, and without them the recovered session kept a blank profile
        // picture and a Seerr that claimed it was never set up until the app was force-quit.
        .task(id: appState.requestContentReload) {
            let signal = appState.requestContentReload
            guard signal > 0, signal != lastHandledContentReload else { return }
            lastHandledContentReload = signal
            defer {
                if Task.isCancelled, lastHandledContentReload == signal {
                    lastHandledContentReload = 0
                }
            }
            await refreshSessionAfterOutage()
        }
        // Keyed on the hold too, so a link parked behind the reprompt resolves once it closes.
        .task(id: PendingLink(itemID: appState.pendingDeepLinkItemID, held: repromptHolds)) {
            await resolvePendingDeepLink()
        }
        .task(id: PendingContinueWatching(requested: appState.requestContinueWatching, held: repromptHolds)) {
            await resolveContinueWatchingRequest()
        }
        // A switch to a server this device holds no resumable session for (Sodalite#74). Nothing was
        // switched, so the current session stands: offer that server's profiles (and the sign-in behind
        // "Add another profile") and let the pick do the switching.
        .task(id: appState.pendingProfilePickerServerID) {
            guard let serverID = appState.pendingProfilePickerServerID else { return }
            appState.pendingProfilePickerServerID = nil
            guard let server = dependencies.listKnownServers().first(where: { $0.id == serverID }) else { return }
            if appState.isAuthenticated {
                profileCover = ProfileCoverRequest(server: server, context: .switchServer)
            } else {
                // Already on the launch picker: re-point it rather than stack a cover on top of it.
                // Also what stops that picker from lingering on the previous server after a switch out
                // of its own server sheet.
                launchPickerServer = server
            }
        }
        .task(id: appState.serverDidSwitch) {
            guard appState.serverDidSwitch > 0 else { return }
            guard appState.serverDidSwitch != lastHandledServerSwitch else { return }
            let handledSignal = appState.serverDidSwitch
            lastHandledServerSwitch = handledSignal
            // Latch rollback on cancellation (player cover presenting mid-probe cancels AFTER the latch); else the reappear re-fire is guarded away and the switch is left half-applied.
            defer {
                if Task.isCancelled, lastHandledServerSwitch == handledSignal {
                    lastHandledServerSwitch = handledSignal - 1
                }
            }
            // Capture the probe target ONCE: re-reading activeServer after the await could observe a NEWER switch's pointer and authenticate a mixed identity.
            let probedServer = dependencies.activeServer
            do {
                let user = try await dependencies.probeActiveUser()
                // Superseded mid-probe (newer switch re-keyed the task): stale result must not touch AppState/Seerr.
                guard !Task.isCancelled else { return }
                if let user, let server = probedServer {
                    appState.setAuthenticated(server: server, user: user)
                    // The probe carries the server's own name; re-stamp the caches so the switched-to identity is right on the next cold launch too.
                    dependencies.persistActiveUserName(user.name, userID: user.id, serverID: server.id)
                    // Restore the per-(server,user) Seerr session so Catalog reflects the new identity.
                    await dependencies.applySeerrSession(
                        forJellyfinUserID: user.id,
                        jellyfinServerID: server.id
                    )
                    guard !Task.isCancelled else { return }
                    // Last, because it delays nothing the user is waiting for: the profiles of the
                    // server just switched to are a cache nobody has re-read since it was last
                    // active (Sodalite#90).
                    let reconcile = await dependencies.reconcileRememberedProfiles()
                    // The pass can end the session it rode on (the profile was deleted on the
                    // server between the probe above and this request). Route it here rather than
                    // through requestSessionReroute, whose bump would re-key this very task.
                    if reconcile.endedActiveSession, !Task.isCancelled {
                        launchPickerServer = dependencies.activeServer
                        appState.isAuthenticated = false
                    }
                } else {
                    // Token expired, no remembered user, or the active server was removed with no
                    // successor: route to the picker for the new active server, or fall through to
                    // ServerDiscoveryView when there is none. Assign unconditionally so a nil
                    // activeServer clears any stale picker instead of stranding a deleted server.
                    launchPickerServer = dependencies.activeServer
                    appState.isAuthenticated = false
                }
            } catch {
                // Cancellation is never a verdict on the target server: a superseded switch cancels this task and URLSession throws, which we must not misread as a transport failure and roll back the user's NEWER pick.
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                // Avoid rollback loops: if appState already holds the active server (just rolled back, probe still failing), let the failure stand for the next user action to surface.
                if let previous = appState.activeServer,
                   previous.id != dependencies.activeServer?.id {
                    try? dependencies.rollbackSwitch(to: previous.id)
                }
            }
        }
        // The same cover every other detail page opens in, so a deep-linked page closes from the same
        // corner, hides its close while a page is pushed, and can host the music player (Sodalite#142).
        .detailCoverModal(item: $deepLinkPresentation) { presentation in
            DetailRouterView(item: presentation.item, autoPlay: presentation.autoPlay)
        }
        // The router's own player cover, for a track started where nothing is presented above it
        // (the Music tab's card and track list). A surface that IS presented above it hosts its own
        // via `nowPlayingCoverHost()`, because a cover cannot stack on a cover from the same hosting
        // controller, and BOTH shells are one such controller (Sodalite#140, re-measured in #110
        // round 3: the top bar is no exception).
        .fullScreenCoverCompat(isPresented: Binding(
            get: { nowPlaying.isPresented && nowPlaying.routerPresents },
            set: { if !$0 { nowPlaying.dismiss() } }
        )) {
            NowPlayingView(onClose: { nowPlaying.dismiss() })
                .pausesAppBackgroundMotion()
        }
        // Background music is scoped to the active (server, user) session; stop it whenever that identity
        // changes (server switch, profile switch, active-server removal, logout). No-op when nothing is playing.
        .onChange(of: activeSessionIdentity) { _, _ in
            if dependencies.musicPlaybackCoordinator.currentItem != nil {
                dependencies.musicPlaybackCoordinator.stop()
            }
        }
        .fullScreenCoverCompat(isPresented: $showWhatsNew) {
            if let entry = Changelog.latest {
                WhatsNewView(entry: entry) {
                    ChangelogPreferences.markCurrentSeen()
                    showWhatsNew = false
                    if let trip = repromptDeferredByWhatsNew {
                        repromptDeferredByWhatsNew = nil
                        maybeRequestProfileReprompt(backgroundedAt: trip.at, reachedBackground: trip.reachedBackground)
                    }
                }
                .themedPresentationBackground()
            }
        }
        // The router hosts the PIN cover for everything that lives at its own level. A surface
        // presented above it (the iOS Settings sheet) registers with the gate and hosts its own,
        // because a cover cannot stack on a sheet from the same hosting controller.
        .fullScreenCoverCompat(item: Binding(
            get: { routerOwnsTheGate ? dependencies.parentalGate.activeRequest : nil },
            set: { if $0 == nil { dependencies.parentalGate.resolve(false) } }
        )) { request in
            PINEntryView(mode: .unlock(reason: request.reason)) { unlocked in
                dependencies.parentalGate.resolve(unlocked)
            }
            .pausesAppBackgroundMotion()
        }
        .fullScreenCoverCompat(item: $profileCover) { cover in
            LaunchProfilePickerView(
                server: cover.server,
                context: cover.context,
                onFinished: { profileCover = nil }
            )
            .themedPresentationBackground()
            // Menu would close the reprompt as "continue as current" without the entry lock's PIN.
            // The picker routes that press through its gated select instead.
            .interactiveDismissDisabled(cover.context == .reprompt)
            #if !os(macOS)
            // Held past the cover's slide-in, so the page it closed never shows.
            .onAppear { PrivacyShield.lower(after: .milliseconds(400)) }
            #endif
            // The AppRouter-level PIN cover can't stack on this cover (one cover per host view),
            // so the gate presents from inside while this one is up.
            .fullScreenCoverCompat(item: Binding(
                get: { dependencies.parentalGate.activeRequest },
                set: { if $0 == nil { dependencies.parentalGate.resolve(false) } }
            )) { request in
                PINEntryView(mode: .unlock(reason: request.reason)) { unlocked in
                    dependencies.parentalGate.resolve(unlocked)
                }
                .pausesAppBackgroundMotion()
            }
        }
        // iOS profile badge: the picker as a cover, opened on purpose (context .chooser). Never over
        // a sibling cover, the same rule the reprompt follows.
        .onChange(of: appState.requestProfilePicker) { _, requested in
            guard requested else { return }
            appState.requestProfilePicker = false
            guard profileCover == nil, deepLinkPresentation == nil, !nowPlaying.isPresented, !showWhatsNew,
                  let server = appState.activeServer else { return }
            profileCover = ProfileCoverRequest(server: server, context: .chooser)
        }
        .onChange(of: appState.isLoading) { _, isLoading in
            // Splash finished: fire What's-New on a release-boundary crossing. isAuthenticated lets the prefs layer tell a fresh install (don't pester) from a pre-Changelog upgrade (0.3.2 and earlier never wrote lastSeenVersion).
            guard !isLoading else { return }
            if ChangelogPreferences.shouldShowOnLaunch(isExistingUser: appState.isAuthenticated) {
                showWhatsNew = true
            } else {
                ChangelogPreferences.bootstrapIfNeeded()
            }
        }
    }

    /// Feeds the active user's first Resume item through the deep-link channel. Triggered by ContinueWatchingIntent; the intent stays trivial to respect tvOS-Siri's "no async work" voice-invocation policy.
    private func resolveContinueWatchingRequest() async {
        guard appState.requestContinueWatching else { return }
        // Left armed: the task re-fires when the reprompt closes and asks for the profile it let in.
        guard !holdForReprompt() else { return }

        // Cold-launch wait (Siri may hand control before restoreSession finishes), 8s cap so a fresh install / picker doesn't poll for the process lifetime and pop a sheet minutes later.
        let waitDeadline = Date().addingTimeInterval(8)
        while !appState.isAuthenticated, !Task.isCancelled, Date() < waitDeadline {
            try? await Task.sleep(for: .milliseconds(150))
        }
        // Cancelled (re-keyed/disappeared): leave the signal armed so the restarted task still acts on it.
        guard !Task.isCancelled else { return }
        guard appState.isAuthenticated, let user = appState.activeUser else {
            appState.requestContinueWatching = false
            return
        }

        let response = try? await dependencies.jellyfinLibraryService.getResumeItems(
            userID: user.id,
            mediaType: "Video",
            limit: 1
        )
        guard !Task.isCancelled else { return }
        appState.requestContinueWatching = false
        if let item = response?.items.first {
            appState.pendingDeepLinkServerID = nil
            appState.pendingDeepLinkItemID = item.id
        }
    }

    /// Re-asks the system about the address the standing Local Network denial was measured on, and
    /// takes the overlay down if it is gone. Runs when the app comes forward, because returning from
    /// Settings is exactly how the answer changes, and from the overlay's own retry button.
    ///
    /// Clearing the flag is not enough on its own: the screens behind it gave up while the
    /// permission was off and would still be showing that failure, so this also asks them to reload.
    #if os(iOS)
    private func recheckLocalNetworkAccess() async {
        guard appState.isLocalNetworkDenied else { return }
        let denied = await LocalNetworkAccess.stillDenied()
        guard !denied else { return }
        appState.isLocalNetworkDenied = false
        appState.requestContentReload &+= 1
    }
    #endif

    /// Waits for auth, fetches the item, triggers the fullScreenCover. Clears the pending id last so a repeat tap on the same TopShelf cell re-fires.
    private func resolvePendingDeepLink() async {
        guard let id = appState.pendingDeepLinkItemID else {
            appState.pendingDeepLinkAutoPlay = false
            appState.pendingDeepLinkServerID = nil
            appState.isResolvingDeepLink = false
            return
        }
        // Cold-launch race: URL arrives before restoreSession finishes. Wait, 8s cap, since a missing-token state can leave isAuthenticated false at the picker and an unbounded wait would lock the user behind our overlay.
        let waitDeadline = Date().addingTimeInterval(8)
        while !appState.isAuthenticated, !Task.isCancelled, Date() < waitDeadline {
            try? await Task.sleep(for: .milliseconds(150))
        }
        // Cancelled (re-keyed/disappeared): don't consume the pending id; the restarted task picks it up with full time.
        guard !Task.isCancelled else { return }
        guard appState.isAuthenticated, let user = appState.activeUser else {
            // Couldn't restore in time: drop the pending link + overlay so the user can interact with picker/discovery.
            appState.pendingDeepLinkItemID = nil
            appState.pendingDeepLinkAutoPlay = false
            appState.pendingDeepLinkServerID = nil
            appState.isResolvingDeepLink = false
            return
        }
        // The pending id stays: this task re-fires when the reprompt closes, for the profile it let in.
        guard !holdForReprompt() else { return }
        if appState.isMyRequestsPanelPresented {
            // Same host: the detail cover cannot land until the panel's own dismissal has finished.
            appState.isMyRequestsPanelPresented = false
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
        }
        // Dismiss any active player before the new sheet (TopShelf often fires over a backgrounded paused player, else its modal stays on top of the new cover). Two-step: (1) bump requestPlayerDismissal so detail views flip showPlayer (keeps the binding path consistent on return); (2) walk the modal chain to dismiss PlayerHostController directly, since binding-driven dismiss proved unreliable across scene-foreground.
        // A deep link is deliberate navigation: drop a server-switch cover (abandon the pending
        // switch) and cancel any PIN challenge started from it, else its continuation later runs a
        // stale switch. The reprompt never gets here, see holdForReprompt.
        if profileCover != nil {
            profileCover = nil
            if dependencies.parentalGate.activeRequest != nil {
                dependencies.parentalGate.resolve(false)
            }
        }
        appState.requestPlayerDismissal &+= 1
        PlayerModalDismisser.dismissActive(logPrefix: "[AppRouter]")
        // Let UIKit finish the dismiss before the new fullScreenCover, else it races and SwiftUI warns "presenting from a VC that is being dismissed" or the modal never lands.
        try? await Task.sleep(for: .milliseconds(250))
        // A detail cover a tab page opened (a playlist, say) holds the host, so the router's cover
        // waited behind it and landed, playing, on the Back press that closed that page. Close them
        // the way the reprompt does.
        if PlayerModalDismisser.isModalPresented || deepLinkPresentation != nil || nowPlaying.isPresented {
            deepLinkPresentation = nil
            nowPlaying.dismiss()
            NotificationCenter.default.post(name: .closeDetailCovers, object: nil)
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
        }

        let item = await fetchDeepLinkItem(id: id, serverID: appState.pendingDeepLinkServerID, activeUserID: user.id)
        guard !Task.isCancelled else { return }
        deepLinkPresentation = item.map {
            DeepLinkPresentation(item: $0, autoPlay: appState.pendingDeepLinkAutoPlay)
        }
        // Hold the overlay past the cover binding flip so the slide-in fully obscures the view before we fade out. Pending id cleared LAST: this task is keyed on it, so nilling earlier self-cancels at the next suspension and the 300ms hold never happens (stale-view flash returns).
        try? await Task.sleep(for: .milliseconds(300))
        appState.isResolvingDeepLink = false
        appState.pendingDeepLinkAutoPlay = false
        appState.pendingDeepLinkServerID = nil
        appState.pendingDeepLinkItemID = nil
    }

    /// An item from another server of a combined shelf is asked of that server and keeps its id, so
    /// the detail page plays it and reports progress there (Sodalite#218). A server that is no
    /// longer a secondary is either the active one by now, which then answers, or one Combine left
    /// since the shelf drew it, which the active server knows nothing of: that link opens nothing,
    /// as one to an item deleted since does.
    private func fetchDeepLinkItem(id: String, serverID: String?, activeUserID: String) async -> MediaItem? {
        let registry = dependencies.sessionRegistry
        guard let serverID, let session = registry.secondary(serverID: serverID) else {
            if let serverID, serverID != registry.active.server?.id {
                LogTap.shared.note("[deeplink] server \(serverID.prefix(8)) is not combined any more, asking the active one")
            }
            return try? await dependencies.jellyfinItemService.getItemDetail(userID: activeUserID, itemID: id)
        }
        var item = try? await session.backend.items.getItemDetail(userID: session.userID, itemID: id)
        if item != nil, item?.serverID == nil { item?.serverID = serverID }
        return item
    }

    private func handleLifecycle(_ phase: ScenePhase) {
        if phase == .background {
            #if os(tvOS)
            if lastBackgroundedAt == nil { lastBackgroundedAt = ContinuousClock().now }
            TopShelfRefresher.refreshBeforeSuspension()
            #else
            lastBackgroundedAt = ContinuousClock().now
            #endif
            tripReachedBackground = true
            #if os(iOS)
            // Queue the next background poll when leaving the foreground, only while opted in.
            if dependencies.seerrNotificationPreferences.notifyPendingRequests {
                PendingRequestsBackgroundRefresh.schedule()
            }
            #endif
        }
        #if os(tvOS)
        if phase == .inactive, lastBackgroundedAt == nil {
            lastBackgroundedAt = ContinuousClock().now
            tripReachedBackground = false
        }
        #endif
        guard phase == .active else { return }
        runForegroundWork()
        consumeBackgroundInstant()
        #if !os(macOS)
        // A due reprompt lowers it once the picker is up, see the profile cover. The late lower
        // is the backstop for a cover that never lands, which would leave the app unseeable.
        if !repromptHolds { PrivacyShield.lower() } else { PrivacyShield.lower(after: .seconds(3)) }
        #endif
    }

    /// What a return to the front refreshes: the Catalog badge, Trakt, CloudKit, the live-stream sweep and
    /// (iOS) the route. It runs off the UIApplication notification like the rest of `handleLifecycle`.
    /// A `.task(id: scenePhase)` re-ran all of it on every player dismissal and stayed silent for a
    /// foreground with the player up (SHELL-204).
    private func runForegroundWork() {
        didRunForegroundWork = true
        // plex.tv tokens inside their last day renew, and every ten minutes the servers'
        // connections are read again (spec 5.3). A task of its own, so a slow plex.tv never holds
        // up the route pass below.
        Task { @MainActor in await dependencies.runPlexForegroundWork() }
        Task { @MainActor in
            #if os(iOS)
            await recheckLocalNetworkAccess()
            #endif
            dependencies.trakt.sync()
            await refreshPending()
            await sweepOrphanedLiveStreams()
            await dependencies.cloudSync?.fetchNow()
            #if os(iOS)
            dependencies.scheduleRouteResolve()
            #endif
            // Last, and once per launch per record: a Jellyfin record that is Silo's compat layer
            // gets the move banner on Home (spec 5.8).
            await dependencies.checkSiloCompatServers()
            dependencies.retryCompatDownloadMoves()
        }
    }

    /// Consumed on every .active entry and by a deep link that got here first: the URL and the
    /// phase change arrive in either order, and the link must not be resolved ahead of the reprompt
    /// the same return to the app is due.
    private func consumeBackgroundInstant() {
        let backgroundedAt = lastBackgroundedAt
        let reachedBackground = tripReachedBackground
        lastBackgroundedAt = nil
        tripReachedBackground = false
        // Skip until the initial restore has run, so a cold launch does not re-prompt on top of it.
        guard hasRestored else { return }
        maybeRequestProfileReprompt(backgroundedAt: backgroundedAt, reachedBackground: reachedBackground)
    }

    #if !os(macOS)
    private func raisePrivacyShieldIfRepromptPossible() {
        guard hasRestored, let server = appState.activeServer else { return }
        let possible = ProfileRepromptPolicy.canReprompt(
            interval: dependencies.authPreferences.profileReprompt,
            launchBehavior: dependencies.authPreferences.launchBehavior,
            isAuthenticated: appState.isAuthenticated,
            rememberedCount: dependencies.listRememberedUsers(serverID: server.id).count
        )
        guard possible else { return }
        PrivacyShield.raise(isSupporter: dependencies.storeKitService.isSupporter)
    }
    #endif

    /// Whether a deep link or Continue Watching request has to wait for the reprompt.
    private func holdForReprompt() -> Bool {
        if lastBackgroundedAt != nil { consumeBackgroundInstant() }
        return repromptHolds
    }

    /// Only decides whether to arm the cover; `consumeBackgroundInstant` owns the instant.
    private func maybeRequestProfileReprompt(backgroundedAt: ContinuousClock.Instant?, reachedBackground: Bool) {
        guard let backgroundedAt else { return }
        // Never arm over a sibling cover (one fullScreenCover per host view). Detail covers, the
        // music player, the player and a dismissable profile cover are closed first below instead of
        // skipping, else the instant is spent and the next viewer lands in this profile (SHELL-202).
        guard profileCover?.context != .reprompt, !repromptAwaitsDismissal else { return }
        guard let server = appState.activeServer else { return }
        let should = ProfileRepromptPolicy.shouldReprompt(
            elapsed: backgroundedAt.duration(to: ContinuousClock().now),
            interval: dependencies.authPreferences.profileReprompt,
            launchBehavior: dependencies.authPreferences.launchBehavior,
            isAuthenticated: appState.isAuthenticated,
            rememberedCount: dependencies.listRememberedUsers(serverID: server.id).count,
            isPlaybackRunning: PlayerModalPresence.isPlaybackRunning,
            tvUserChanged: false,
            wasBackgrounded: reachedBackground
        )
        guard should else { return }
        if showWhatsNew {
            repromptDeferredByWhatsNew = (backgroundedAt, reachedBackground)
            return
        }
        let playerUp = PlayerModalPresence.isPlayerActive
        let panelUp = appState.isMyRequestsPanelPresented
        let plan = ProfileRepromptPolicy.coverPlan(
            playerUp: playerUp, panelUp: panelUp,
            detailCoverUp: deepLinkPresentation != nil || !nowPlaying.routerPresents,
            musicPlayerUp: nowPlaying.isPresented, whatsNewUp: showWhatsNew,
            repromptCoverUp: profileCover?.context == .reprompt,
            otherProfileCoverUp: profileCover != nil && profileCover?.context != .reprompt,
            awaitsDismissal: repromptAwaitsDismissal)
        guard case .closeThenArm(let closePlayer, let closeRouterCovers, let closeProfileCover) = plan else {
            if plan == .armNow { profileCover = ProfileCoverRequest(server: server, context: .reprompt) }
            return
        }
        // Setting this closes the panel unread through `profileLocked`.
        repromptAwaitsDismissal = true
        if closeProfileCover {
            profileCover = nil
            if dependencies.parentalGate.activeRequest != nil {
                dependencies.parentalGate.resolve(false)
            }
        }
        if closePlayer {
            // A paused player left open would hand the next viewer this profile's title and library.
            // Closed the way a deep link closes it, so the stop report saves the position.
            appState.requestPlayerDismissal &+= 1
            PlayerModalDismisser.dismissActive(logPrefix: "[Reprompt]")
        }
        Task { @MainActor in
            // Same settles as the deep-link path: a cover presented mid-dismiss never lands, and the
            // player has to be gone before the cover under it is dismissed (R-LIFECYCLE-2).
            if closePlayer { try? await Task.sleep(for: .milliseconds(250)) }
            if closeRouterCovers {
                deepLinkPresentation = nil
                nowPlaying.dismiss()
                NotificationCenter.default.post(name: .closeDetailCovers, object: nil)
            }
            if closeRouterCovers || panelUp || closeProfileCover {
                try? await Task.sleep(for: .milliseconds(450))
            } else {
                try? await Task.sleep(for: .milliseconds(250))
            }
            repromptAwaitsDismissal = false
            guard profileCover == nil, deepLinkPresentation == nil, !nowPlaying.isPresented,
                  let server = appState.activeServer
            else {
                #if !os(macOS)
                PrivacyShield.lower()
                #endif
                return
            }
            profileCover = ProfileCoverRequest(server: server, context: .reprompt)
        }
    }

    private func restoreSession() async {
        appState.isLoading = true
        let splashStart = Date()

        // Fresh install: give the first iCloud fetch a bounded head start so a
        // synced household lands on the profile picker instead of discovery.
        if dependencies.listKnownServers().isEmpty,
           dependencies.cloudSync?.isEnabled == true {
            appState.isCloudSyncProbing = true
            await dependencies.cloudSync?.waitForInitialSync(timeout: 6)
            appState.isCloudSyncProbing = false
        }

        await performRestore()

        // Sodalite#147: a live session that ended with the Apple TV rather than with a Back press
        // left a tuner open on the server, and this is the first moment a session exists to close it
        // with. Detached: it is a repair of the last run, not something the splash should wait on.
        Task { await sweepOrphanedLiveStreams() }

        // Hold the splash for at least the minimum so the brand moment
        // isn't reduced to a flash on a fast restore path.
        let elapsed = Date().timeIntervalSince(splashStart)
        let remaining = SplashView.minimumDisplayDuration - elapsed
        if remaining > 0 {
            try? await Task.sleep(for: .seconds(remaining))
        }
        appState.isLoading = false

        if cloudDataArrivedDuringRestore {
            cloudDataArrivedDuringRestore = false
            if CloudArrivalRestorePolicy.shouldRerunRestore(
                isAuthenticated: appState.isAuthenticated, launchPickerShown: launchPickerServer != nil,
                launchPickerServerStillKnown: launchPickerStillKnown,
                hasKnownServers: !dependencies.listKnownServers().isEmpty) {
                await restoreSession()
            }
        }
    }

    /// Close live streams an earlier run left open on the server (#147). Cheap when there is nothing
    /// to do: the ledger is a local read, and a run with no leftovers makes no request at all.
    private func sweepOrphanedLiveStreams() async {
        guard appState.isAuthenticated else { return }
        var targets: [LiveTunerLedger.SweepTarget] = []
        if let userID = dependencies.activeUserID, let live = dependencies.jellyfinLiveTvService {
            targets.append(.init(userID: userID, playback: dependencies.jellyfinPlaybackService, live: live))
        }
        // A tuner opened on a secondary Combine server sits under that server's user id. A server
        // without Live TV opened none.
        for session in dependencies.sessionRegistry.participants where !session.isActive && !session.userID.isEmpty {
            guard let live = session.backend.liveTV else { continue }
            targets.append(.init(userID: session.userID, playback: session.backend.playback, live: live))
        }
        await LiveTunerLedger.shared.sweep(targets: targets)
    }

    private func performRestore() async {
        // Fire-and-forget: StoreKit is independent of the Jellyfin restore and shouldn't block the splash; isSupporter starts cached and flips live.
        Task { @MainActor in
            await dependencies.storeKitService.refreshSupporterStatus()
            await dependencies.storeKitService.loadProducts()
        }

        // Restore policy (pointer repair, default-server promotion, migrations, launch routing) lives in SessionRestorer; this view only maps the outcome onto AppState + picker state.
        let outcome = SessionRestorer(env: dependencies).restore()
        let syncSeerr: Bool
        switch outcome {
        case .authenticated(let server, let user):
            appState.setAuthenticated(server: server, user: user)
            Task { await refreshActiveUserIdentity(expectedUserID: user.id) }
            syncSeerr = true
        case .picker(let server, let wantsSeerr):
            launchPickerServer = server
            syncSeerr = wantsSeerr
        case .discovery:
            syncSeerr = false
        }
        guard syncSeerr else { return }

        // Seerr restore (policy in syncSeerrSession), with legacy fallback for pre-0.3.0 logins. Runs
        // AFTER the AppState flip so TabRootView mounts under the splash and loads concurrently with
        // the probe.
        //
        // Fire-and-forget, like the StoreKit refresh above and for the same reason (Sodalite#122).
        // It makes a live request, and a secondary service must never be able to hold the splash for
        // a primary one's launch: a LAN-only Seerr off the home network used to park the brand
        // screen for a full thirty second timeout before the tab bar existed. Catalog already reacts
        // to the connection landing late, since it keys on `appState.isSeerrConnected`.
        Task { @MainActor in
            await dependencies.applySeerrSession(
                forJellyfinUserID: appState.activeUser?.id,
                jellyfinServerID: appState.activeServer?.id,
                allowLegacyFallback: true,
                disconnectUnlessConnected: false
            )
        }
    }

    /// Re-runs the parts of the launch restore that need the server, after an outage made their
    /// launch-time results wrong (Sodalite#122).
    ///
    /// Not the whole restore: the session itself stands, only what it failed to LEARN is missing.
    /// Both calls are the same ones `performRestore` makes, with the same handling, so a recovered
    /// session ends up in the state a launch on a healthy network would have produced.
    private func refreshSessionAfterOutage() async {
        guard appState.isAuthenticated, let user = appState.activeUser else { return }
        await refreshActiveUserIdentity(expectedUserID: user.id)
        guard !Task.isCancelled else { return }

        // allowLegacyFallback matches the launch call: a pre-0.3.0 install whose first launch of the
        // day happened off the network must still get its Seerr session back here.
        await dependencies.applySeerrSession(
            forJellyfinUserID: appState.activeUser?.id,
            jellyfinServerID: appState.activeServer?.id,
            allowLegacyFallback: true,
            disconnectUnlessConnected: false
        )
    }

    /// The first thing a restored session asks the server: who this token resolves to (the Policy
    /// block drives the canDeleteContent gate, and keychain-bootstrapped users carry permissions: nil),
    /// and whether it still resolves at all. `expectedUserID` discards the result if a racing profile
    /// switch changed the active user.
    ///
    /// A refused token used to be swallowed here, so a session whose user had been deleted on the
    /// server entered the app and failed one request at a time. Now the container drops that profile
    /// and this lands on the server's picker instead, in one update so the discovery screen never
    /// flashes between the two (Sodalite#90).
    private func refreshActiveUserIdentity(expectedUserID: String) async {
        guard let serverID = appState.activeServer?.id else { return }
        switch await dependencies.refreshActiveUserDetails(
            expectedUserID: expectedUserID,
            serverID: serverID
        ) {
        case .kept(let fresh):
            if let fresh { appState.activeUser = fresh }
            // The session stands, so its token can speak for the profiles beside it: hold them
            // against the server's own user table.
            if await dependencies.reconcileRememberedProfiles().endedActiveSession {
                launchPickerServer = dependencies.activeServer
                appState.isAuthenticated = false
            }
        case .rejected:
            launchPickerServer = dependencies.activeServer
            appState.isAuthenticated = false
        }
    }
}
