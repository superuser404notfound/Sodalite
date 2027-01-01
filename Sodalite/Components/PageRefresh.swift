import SwiftUI

/// Why a page reads the server again. Every browse page shares this one rule.
enum PageRefreshReason: String, Sendable {
    /// The page is the screen again and what it shows has aged.
    case returned
    /// It stayed on screen for a while.
    case idle
    /// Pulled down on iPhone and iPad, Cmd-R on the Mac.
    case asked
}

enum PageRefreshPolicy {
    /// Coming back to a page reads it again past this age. Home's window.
    static let staleSeconds: TimeInterval = 60
    /// A page nobody leaves is read again at this pace.
    static let idleSeconds: TimeInterval = 5 * 60
    /// Keeps a late or postponed tick from spinning.
    static let shortestWait: TimeInterval = 30

    static func isStale(checkedAt: Date, now: Date) -> Bool {
        now.timeIntervalSince(checkedAt) > staleSeconds
    }

    static func secondsUntilIdle(checkedAt: Date, now: Date) -> TimeInterval {
        // The upper bound is for a clock set back while the app slept.
        min(idleSeconds, max(shortestWait, idleSeconds - now.timeIntervalSince(checkedAt)))
    }
}

/// When a page last asked its server, and the one reload that may run at a time.
@MainActor
final class PageRefreshClock {
    typealias Reload = @MainActor (PageRefreshReason) async -> Void

    /// Replaced on every render, so a waiting loop never calls an outdated copy.
    var reload: Reload = { _ in }
    private(set) var checkedAt: Date?
    private var running: Task<Void, Never>?

    /// The page's own first load, or a player's stop report, already brought it up to date.
    func markFresh(now: Date = .now) { checkedAt = now }

    /// False on the first sight of a page, whose own load is on its way then.
    func isStale(now: Date = .now) -> Bool {
        guard let checkedAt else { return false }
        return PageRefreshPolicy.isStale(checkedAt: checkedAt, now: now)
    }

    func secondsUntilIdle(now: Date = .now) -> TimeInterval {
        PageRefreshPolicy.secondsUntilIdle(checkedAt: checkedAt ?? now, now: now)
    }

    /// The reload outlives the caller: a page left halfway must not read its own cancelled requests
    /// as a failure. An asked one waits for a running one and then still runs, the others join it.
    func run(_ reason: PageRefreshReason) async {
        if let running {
            await running.value
            guard reason == .asked, self.running == nil else { return }
        }
        checkedAt = .now
        let task = Task {
            await reload(reason)
            // Here and not after the await below, so whoever joined finds it cleared.
            running = nil
            checkedAt = .now
        }
        running = task
        await task.value
    }
}

/// Reads the page again on request. Equal per page, so a re-render does not invalidate readers.
struct PageRefreshAction: Equatable {
    let page: UUID
    let perform: @MainActor () async -> Void

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.page == rhs.page }
}

extension EnvironmentValues {
    @Entry var pageRefresh: PageRefreshAction?
    /// The page is pulled down or a pull is being answered. iOS then holds the content lower than its
    /// frame says, by the spinner's height, and the page's ground shows above artwork at the top. See
    /// `mirrorsAboveWhilePulled`.
    @Entry var isPulledDown = false
}

extension FocusedValues {
    /// The page on screen, for the Refresh command.
    @Entry var refreshPage: PageRefreshAction?
}

extension View {
    /// Keeps a page current without a button: on the way back to it, and every few minutes while it
    /// stays on screen. Nothing runs while it is covered, hidden, in the background or under a player.
    ///
    /// `reload` must leave what is shown in place (no spinner, same ids), so scroll position and tvOS
    /// focus hold. Put this inside the page's covers, or they inherit its pull to refresh.
    func refreshesPage(
        _ name: String, isUncovered: Bool = true, reload: @escaping PageRefreshClock.Reload
    ) -> some View {
        modifier(PageRefresher(name: name, isUncovered: isUncovered, reload: reload))
    }

    /// Pull to refresh for the page's own scroll view (iPhone and iPad).
    ///
    /// `overArtwork` is for a page that opens with artwork up to the screen's edge. The system's spinner
    /// sits behind the content and is never seen there, so the page draws its own on top.
    func pullsToRefresh(overArtwork: Bool = false) -> some View {
        modifier(PullToRefresh(overArtwork: overArtwork))
    }
}

extension View {
    /// Artwork at the top of a page carries on above itself, mirrored, while the page is pulled down.
    /// The pages stretch their artwork by the pull, but iOS holds the content lower than its frame
    /// says by the spinner's height. Stretching by that too made the art jump on the way back.
    func mirrorsAboveWhilePulled() -> some View { modifier(MirrorAboveWhilePulled()) }
}

private struct MirrorAboveWhilePulled: ViewModifier {
    @Environment(\.isPulledDown) private var isPulledDown

    func body(content: Content) -> some View {
        content.background {
            if isPulledDown {
                content
                    .scaleEffect(y: -1)
                    .visualEffect { copy, proxy in copy.offset(y: -proxy.size.height) }
                    .transition(.identity)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

private struct PullToRefresh: ViewModifier {
    let overArtwork: Bool
    @Environment(\.pageRefresh) private var pageRefresh
    /// Counted, since a second pull can start while the first is still being answered.
    @State private var answering = 0
    private var isRefreshing: Bool { answering > 0 }
    @State private var isPulled = false

    func body(content: Content) -> some View {
        #if os(iOS)
        if let pageRefresh {
            content
                .environment(\.isPulledDown, overArtwork && (isPulled || isRefreshing))
                .onScrollGeometryChange(for: Bool.self) { geometry in
                    geometry.contentOffset.y + geometry.contentInsets.top < -30
                } action: { _, pulled in
                    isPulled = pulled
                }
                .refreshable {
                    // A task of its own: SwiftUI can cancel this one when the page redraws, and the
                    // wait below then ended at once, so the spinner only flashed up.
                    await Task {
                        answering += 1
                        // A server on the same network answers before the spinner could be seen.
                        async let shown: Void? = try? Task.sleep(for: .milliseconds(600))
                        await pageRefresh.perform()
                        _ = await shown
                        answering -= 1
                    }.value
                }
                .overlay(alignment: .top) {
                    // The animation stays in here, on the page it would also move arriving rows.
                    ZStack {
                        if overArtwork, isRefreshing {
                            ProgressView()
                                .tint(.white)
                                .padding(10)
                                .background(.black.opacity(0.45), in: Circle())
                                .padding(.top, 8)
                                .transition(.opacity.combined(with: .scale(scale: 0.8)))
                        }
                    }
                    .animation(.easeOut(duration: 0.2), value: isRefreshing)
                    .allowsHitTesting(false)
                }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

private struct PageRefresher: ViewModifier {
    let name: String
    let isUncovered: Bool
    let reload: PageRefreshClock.Reload

    @Environment(\.shellPageIsShown) private var pageIsShown
    @State private var clock = PageRefreshClock()
    @State private var page = UUID()
    @State private var isOnScreen = false
    @State private var appIsActive = true
    @State private var playerIsUp = false

    private var isShown: Bool { isOnScreen && isUncovered && pageIsShown }
    private var isWatched: Bool { isShown && appIsActive && !playerIsUp }

    /// The page takes a player's stop by notification, so closing one is no reason to read again.
    private var playerCover: Binding<Bool> {
        Binding {
            playerIsUp
        } set: { isUp in
            if playerIsUp, !isUp { clock.markFresh() }
            playerIsUp = isUp
        }
    }

    func body(content: Content) -> some View {
        let _ = (clock.reload = { [name, reload] reason in
            LogTap.shared.note("[PageRefresh] \(name): \(reason.rawValue)")
            await reload(reason)
        })
        let action = PageRefreshAction(page: page) { [clock] in await clock.run(.asked) }
        content
            .environment(\.pageRefresh, action)
            #if os(macOS)
            .focusedSceneValue(\.refreshPage, isShown ? action : nil)
            #endif
            .onAppear { isOnScreen = true }
            .onDisappear { isOnScreen = false }
            .modifier(PlayerCoverTracker(isUp: playerCover))
            .onReceive(NotificationCenter.default.publisher(for: AppActivity.didBecomeActive)) { _ in
                appIsActive = true
            }
            .onReceive(NotificationCenter.default.publisher(for: AppActivity.didLeaveForeground)) { _ in
                appIsActive = false
            }
            .task(id: isWatched) {
                guard isWatched else { return }
                if clock.checkedAt == nil { clock.markFresh() }
                // Picture in Picture leaves the page usable, but its stream needs the connection.
                if clock.isStale(), !PlayerModalPresence.isPlayerActive { await clock.run(.returned) }
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(clock.secondsUntilIdle()))
                    guard !Task.isCancelled else { return }
                    guard !PlayerModalPresence.isPlayerActive else { continue }
                    await clock.run(.idle)
                }
            }
    }
}

/// Keeps `isUp` current from the player presence notification (audit FR-BRW-1).
struct PlayerCoverTracker: ViewModifier {
    @Binding var isUp: Bool

    func body(content: Content) -> some View {
        content.onReceive(NotificationCenter.default.publisher(for: .playerModalPresenceDidChange)) { _ in
            isUp = PlayerModalPresence.isPlayerCoverUp
            // The modal chain can still list the player in its didDisappear; look once more.
            if isUp {
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(600))
                    isUp = PlayerModalPresence.isPlayerCoverUp
                }
            }
        }
    }
}

#if os(macOS)
/// View > Refresh, Cmd-R. There is no pull on a Mac.
struct RefreshCommands: Commands {
    @FocusedValue(\.refreshPage) private var refreshPage

    var body: some Commands {
        CommandGroup(before: .sidebar) {
            Button("common.refresh") {
                guard let refreshPage else { return }
                Task { await refreshPage.perform() }
            }
            .keyboardShortcut("r", modifiers: .command)
            .disabled(refreshPage == nil)
        }
    }
}
#endif
