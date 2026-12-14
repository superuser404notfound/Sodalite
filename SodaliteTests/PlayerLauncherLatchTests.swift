#if canImport(UIKit) && !os(macOS)
import Testing
import UIKit
import AetherEngine
@testable import Sodalite

/// Sodalite#278: Watch Live closes the sheet it sits on and asks for the player in the same action.
/// The player went up on the closing sheet, left with it, and the launcher kept its latch, so no
/// later press opened a player until a relaunch.
@MainActor
@Suite(.serialized)
struct PlayerLauncherLatchTests {
    private func makeWindow() async throws -> (UIWindow, UIViewController) {
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
            "the test host has no window scene to build a window against")
        let window = UIWindow(windowScene: scene)
        let root = UIViewController()
        window.rootViewController = root
        window.makeKeyAndVisible()
        await spin(0.2)
        return (window, root)
    }

    /// Sleeps instead of spinning the run loop: the test itself runs on the main queue, and a nested run
    /// loop never drains it, so the launcher's queued attempts would never run.
    private func spin(_ seconds: TimeInterval) async {
        try? await Task.sleep(for: .seconds(seconds))
    }

    /// UIKit finishes even an unanimated dismissal a few hundred ms later in the simulator.
    private func spin(until done: () -> Bool, timeout: TimeInterval = 4) async {
        let end = Date().addingTimeInterval(timeout)
        while !done(), Date() < end { await spin(0.05) }
    }

    private func makePlayer(onDismiss: @escaping () -> Void) throws -> PlayerHostController {
        let channel = Channel(id: "c", name: "c", channelNumber: nil, currentProgram: nil)
        let recording = RecordingPlaybackService()
        let vm = PlayerViewModel(
            item: MediaItem(liveChannel: channel, program: nil),
            startFromBeginning: true,
            playbackService: recording,
            userID: "user",
            preferences: PlaybackPreferences(store: UserDefaults(suiteName: "test.launcherlatch.\(UUID())")!),
            isLiveSession: true, liveChannel: channel, livePlayback: recording,
            engine: try AetherEngine(), sharedOutputRole: .primary)
        return PlayerHostController(viewModel: vm, theme: .default, onDismiss: onDismiss)
    }

    @Test("a launch asked for while a cover closes lands on what is left, not on the cover")
    func launchWaitsForTheClosingCover() async throws {
        let (window, root) = try await makeWindow()
        defer { window.isHidden = true }
        let host = PlayerLauncherHostVC()
        root.addChild(host)
        root.view.addSubview(host.view)
        host.didMove(toParent: root)

        let cover = UIViewController()
        root.present(cover, animated: false)
        await spin(until: { cover.viewIfLoaded?.window != nil && !cover.isBeingPresented })
        #expect(root.presentedViewController === cover)

        // The popover's order: the launch first, the cover's dismissal in the same turn.
        let built = UIViewController()
        host.isLaunching = true
        host.presentWhenContextIsFree { built }
        root.dismiss(animated: false)
        await spin(until: { root.presentedViewController === built })

        #expect(host.presentedPlayer === built)
        #expect(root.presentedViewController === built)
        host.tearDownPlayer(nil)
        await spin(0.2)
    }

    @Test("a player that leaves with the cover under it still releases its launcher")
    func playerTakenAwaySendsOnDismiss() async throws {
        let (window, root) = try await makeWindow()
        defer { window.isHidden = true }
        let cover = UIViewController()
        root.present(cover, animated: false)
        await spin(0.2)

        var dismissals = 0
        let player = try makePlayer { dismissals += 1 }
        player.modalPresentationStyle = .fullScreen
        cover.present(player, animated: false)
        await spin(until: { player.viewIfLoaded?.window != nil && !player.isBeingPresented })
        #expect(cover.presentedViewController === player)

        root.dismiss(animated: false)
        await spin(until: { dismissals > 0 })
        await spin(0.3)

        #expect(dismissals == 1)
    }

    @Test("tearing down a player that is no longer presented still runs the completion")
    func teardownOfAGonePlayerCompletes() {
        let host = PlayerLauncherHostVC()
        let gone = UIViewController()
        host.presentedPlayer = gone
        host.isLaunching = true
        var completed = false
        host.tearDownPlayer { completed = true }
        #expect(completed)
        #expect(host.presentedPlayer == nil)
        #expect(!host.isLaunching)
    }
}
#endif
