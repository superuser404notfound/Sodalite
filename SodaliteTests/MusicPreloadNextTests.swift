import Testing
import Foundation
import Combine
import AetherEngine
@testable import Sodalite

/// Albums play without a gap: the coordinator hands the engine the next track (`preloadNext`) and,
/// when the engine moved on by itself, does the bookkeeping of a normal advance without a load
/// (AetherEngine#1288).
@MainActor
struct MusicPreloadNextTests {

    // MARK: - Plan

    @Test func planPicksTheFollowingEntry() {
        #expect(MusicPreloadPlan.nextIndex(current: 1, queueCount: 4, preloadsAllowed: { _ in true }) == 2)
    }

    @Test func planEndsWithTheQueue() {
        #expect(MusicPreloadPlan.nextIndex(current: 3, queueCount: 4, preloadsAllowed: { _ in true }) == nil)
        #expect(MusicPreloadPlan.nextIndex(current: 0, queueCount: 0, preloadsAllowed: { _ in true }) == nil)
    }

    @Test func planObeysTheSwitch() {
        #expect(MusicPreloadPlan.nextIndex(current: 0, queueCount: 4, preloadsAllowed: { _ in false }) == nil)
        // The switch is asked about the entry that would be preloaded.
        #expect(MusicPreloadPlan.nextIndex(current: 0, queueCount: 4, preloadsAllowed: { $0 == 1 }) == 1)
    }

    // MARK: - Coordinator

    private func track(_ id: String) throws -> MediaItem {
        try JSONDecoder().decodeJellyfinItem(
            from: Data(#"{"Id":"\#(id)","Name":"\#(id)","Type":"Audio","RunTimeTicks":1800000000}"#.utf8)
        )
    }

    private func waitFor(_ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    /// A queue of A, B, C with A's session open and B handed to the spy. A has no audio URL, so its
    /// load stops before the engine and no real engine is involved.
    private func stagedCoordinator(
        _ service: RecordingPlaybackService, _ spy: SpyPreloader,
        routeNotifications: NotificationCenter = NotificationCenter()
    ) async throws -> MusicPlaybackCoordinator {
        let url = URL(fileURLWithPath: "/nonexistent/track.flac")
        service.audioStreamURLs = ["B": url, "C": url]
        let coordinator = MusicPlaybackCoordinator(
            engine: DependencyContainer.playerEngine,
            playbackService: service,
            imageService: ArtworkService(baseURLProvider: { nil }),
            userIDProvider: { "user" },
            preloader: spy,
            routeNotifications: routeNotifications
        )
        coordinator.play(queue: [try track("A"), try track("B"), try track("C")], startAt: 0)
        await waitFor { !coordinator.isLoading }
        coordinator.planNextPreload()
        await waitFor { spy.preloadedTokens == ["B"] }
        return coordinator
    }

    @Test func advanceReportsStopThenStart() async throws {
        let service = RecordingPlaybackService()
        let spy = SpyPreloader()
        let coordinator = try await stagedCoordinator(service, spy)
        #expect(spy.preloadedTokens == ["B"])

        spy.advance.send("B")
        await waitFor { !service.startedReports.isEmpty && spy.preloadedTokens.count == 2 }

        #expect(coordinator.currentIndex == 1)
        #expect(service.stoppedReports.map(\.itemId) == ["A"])
        #expect(service.stoppedReports.first?.mediaSourceId == "src-A")
        #expect(service.stoppedReports.first?.playSessionId == "ps-A")
        // A played to its end, whatever the clock already says for B.
        #expect(service.stoppedReports.first?.positionTicks == 1_800_000_000)
        #expect(service.startedReports.map(\.itemID) == ["B"])
        #expect(service.startedReports.first?.versionID == "src-B")
        #expect(service.startedReports.first?.session?.rawValue == "ps-B")
        #expect(spy.preloadedTokens == ["B", "C"])
        // The engine already plays B, so B's offer is not asked for a second time.
        #expect(service.playbackInfoRequests == ["A", "B", "C"])
        coordinator.stop()
    }

    /// The engine moved to a track no queue entry names: nobody owns it, so it stops rather than play
    /// under another title (review of the #1288 branch).
    @Test func advanceToATrackOutsideTheQueueStops() async throws {
        let service = RecordingPlaybackService()
        let spy = SpyPreloader()
        let coordinator = try await stagedCoordinator(service, spy)

        coordinator.handleAdvanceToPreloaded(token: "Z")
        try? await Task.sleep(for: .milliseconds(100))

        #expect(coordinator.queue.isEmpty)
        #expect(service.stoppedReports.map(\.itemId) == ["A"])
        #expect(service.startedReports.isEmpty)
    }

    /// The video's load comes after `yieldToVideo`, and may never come, so the staged track is cancelled
    /// right there.
    @Test func yieldingToVideoCancelsTheStagedTrack() async throws {
        let service = RecordingPlaybackService()
        let spy = SpyPreloader()
        let coordinator = try await stagedCoordinator(service, spy)

        coordinator.yieldToVideo()

        #expect(spy.cancelCount == 1)
        #expect(coordinator.queue.isEmpty)
    }

    /// A cancel the engine refused keeps the staged track, so a failed join for it after the queue
    /// changed is matched and ignored, and a committed join into it stops.
    @Test func refusedCancelOnANewQueueStopsTheOrphanedJoin() async throws {
        let service = RecordingPlaybackService()
        let spy = SpyPreloader()
        let coordinator = try await stagedCoordinator(service, spy)
        spy.accepts = false

        coordinator.play(queue: [try track("X"), try track("Y")], startAt: 0)
        await waitFor { !coordinator.isLoading }
        spy.failAdvance.send("B")
        try? await Task.sleep(for: .milliseconds(100))
        #expect(coordinator.currentIndex == 0 && coordinator.queue.map(\.id) == ["X", "Y"])

        spy.advance.send("B")
        await waitFor { coordinator.queue.isEmpty }
        #expect(coordinator.queue.isEmpty)
    }

    @Test func unexpectedTokenInQueueIsTheTruth() async throws {
        let service = RecordingPlaybackService()
        let spy = SpyPreloader()
        let coordinator = try await stagedCoordinator(service, spy)

        // A replace the engine refused: it plays what it holds, and C here stands for that.
        coordinator.handleAdvanceToPreloaded(token: "C")
        await waitFor { !service.startedReports.isEmpty }

        #expect(coordinator.currentIndex == 2)
        #expect(service.stoppedReports.map(\.itemId) == ["A"])
        #expect(service.startedReports.map(\.itemID) == ["C"])
        #expect(service.startedReports.first?.versionID == "src-C")
        coordinator.stop()
    }

    @Test func nextDuringJoinAdvancesOnce() async throws {
        let service = RecordingPlaybackService()
        let spy = SpyPreloader()
        let coordinator = try await stagedCoordinator(service, spy)
        // B's own load stops before the engine.
        service.audioStreamURLs["B"] = nil

        coordinator.next()
        await waitFor { !coordinator.isLoading }
        // The engine's event for B was already on its way when Next loaded B itself.
        coordinator.handleAdvanceToPreloaded(token: "B")
        try? await Task.sleep(for: .milliseconds(100))

        #expect(coordinator.currentIndex == 1)
        #expect(service.stoppedReports.map(\.itemId) == ["A"])
        #expect(service.startedReports.isEmpty)
        #expect(spy.cancelCount >= 1)
        coordinator.stop()
    }

    @Test func refusedReplaceKeepsTheStagedTrack() async throws {
        let service = RecordingPlaybackService()
        let spy = SpyPreloader()
        let routes = NotificationCenter()
        let coordinator = try await stagedCoordinator(service, spy, routeNotifications: routes)

        // The engine committed to B, so the replace after a route change is refused.
        spy.accepts = false
        routes.post(name: .serverRouteDidChange, object: nil)
        await waitFor { service.playbackInfoRequests.count == 3 }
        try? await Task.sleep(for: .milliseconds(50))
        spy.accepts = true

        spy.advance.send("B")
        await waitFor { !service.startedReports.isEmpty && spy.preloadedTokens.count == 2 }

        #expect(coordinator.currentIndex == 1)
        // B's start still carries the offer that was staged first.
        #expect(service.startedReports.map(\.versionID) == ["src-B"])
        #expect(service.startedReports.first?.session?.rawValue == "ps-B")
        #expect(spy.preloadedTokens == ["B", "C"])
        coordinator.stop()
    }

    @Test func routeChangeStagesTheTrackAgain() async throws {
        let service = RecordingPlaybackService()
        let spy = SpyPreloader()
        let routes = NotificationCenter()
        let coordinator = try await stagedCoordinator(service, spy, routeNotifications: routes)

        routes.post(name: .serverRouteDidChange, object: nil)
        await waitFor { spy.preloadedTokens.count == 2 }

        #expect(spy.preloadedTokens == ["B", "B"])
        #expect(service.playbackInfoRequests == ["A", "B", "B"])
        coordinator.stop()
    }

    @Test func refusedCancelStillAdvancesOnce() async throws {
        let service = RecordingPlaybackService()
        let spy = SpyPreloader()
        let coordinator = try await stagedCoordinator(service, spy)
        service.audioStreamURLs["B"] = nil
        spy.accepts = false

        coordinator.next()
        await waitFor { !coordinator.isLoading }
        // The engine had committed to B and plays it, then reports the advance.
        spy.advance.send("B")
        try? await Task.sleep(for: .milliseconds(100))

        #expect(spy.cancelCount >= 1)
        #expect(coordinator.currentIndex == 1)
        #expect(service.stoppedReports.map(\.itemId) == ["A"])
        coordinator.stop()
    }

    @Test func advanceDuringOwnLoadIsIgnored() async throws {
        let service = RecordingPlaybackService()
        let spy = SpyPreloader()
        let coordinator = try await stagedCoordinator(service, spy)
        service.hangingItemIDs = ["C"]

        coordinator.skip(toQueueIndex: 2)
        await waitFor { service.playbackInfoRequests.count == 3 }
        #expect(coordinator.isLoading)
        coordinator.handleAdvanceToPreloaded(token: "B")
        try? await Task.sleep(for: .milliseconds(100))

        #expect(coordinator.currentIndex == 2)
        #expect(service.stoppedReports.map(\.itemId) == ["A"])
        #expect(service.startedReports.isEmpty)
        coordinator.stop()
    }

    @Test func failedJoinLoadsTheNextTrackItself() async throws {
        let service = RecordingPlaybackService()
        let spy = SpyPreloader()
        let coordinator = try await stagedCoordinator(service, spy)
        // B's new load stops before the engine.
        service.audioStreamURLs["B"] = nil

        // The engine could not load B after A ended.
        spy.failAdvance.send("B")
        await waitFor { service.playbackInfoRequests.count == 3 }
        try? await Task.sleep(for: .milliseconds(50))

        #expect(coordinator.currentIndex == 1)
        #expect(service.stoppedReports.map(\.itemId) == ["A"])
        #expect(service.stoppedReports.first?.mediaSourceId == "src-A")
        // A played to its end. The engine's failed load of B already reset the clock to zero.
        #expect(service.stoppedReports.first?.positionTicks == 1_800_000_000)
        // A fresh offer, and with it a fresh URL, for B.
        #expect(service.playbackInfoRequests == ["A", "B", "B"])
        coordinator.stop()
    }

    @Test func failedAdvanceForAnotherTokenIsIgnored() async throws {
        let service = RecordingPlaybackService()
        let spy = SpyPreloader()
        let coordinator = try await stagedCoordinator(service, spy)

        spy.failAdvance.send("Z")
        try? await Task.sleep(for: .milliseconds(100))

        #expect(coordinator.currentIndex == 0)
        #expect(service.stoppedReports.isEmpty)
        coordinator.stop()
    }

    @Test func switchOffSendsNoPreload() async throws {
        let service = RecordingPlaybackService()
        let spy = SpyPreloader()
        service.audioStreamURLs = ["B": URL(fileURLWithPath: "/nonexistent/track.flac")]
        let coordinator = MusicPlaybackCoordinator(
            engine: DependencyContainer.playerEngine,
            playbackService: service,
            imageService: ArtworkService(baseURLProvider: { nil }),
            userIDProvider: { "user" },
            preloader: spy
        )
        coordinator.preloadsAllowedProvider = { _ in false }
        coordinator.play(queue: [try track("A"), try track("B")], startAt: 0)
        await waitFor { !coordinator.isLoading }
        coordinator.planNextPreload()
        try? await Task.sleep(for: .milliseconds(100))

        #expect(spy.preloadedTokens.isEmpty)
        // Nothing is fetched for a track that will not be preloaded.
        #expect(service.playbackInfoRequests == ["A"])
        coordinator.stop()
    }
}

@MainActor
final class SpyPreloader: MusicPreloading {
    private(set) var preloadedTokens: [String] = []
    private(set) var cancelCount = 0
    /// What `preloadNext` and `cancelPreloadedNext` answer; false stands for an engine that committed.
    var accepts = true
    let advance = PassthroughSubject<String, Never>()
    let failAdvance = PassthroughSubject<String, Never>()

    func preloadNext(_ item: PreloadItem) -> Bool {
        guard accepts else { return false }
        preloadedTokens.append(item.token)
        return true
    }

    func cancelPreloadedNext() -> Bool {
        cancelCount += 1
        return accepts
    }

    var didAdvanceToPreloaded: AnyPublisher<String, Never> { advance.eraseToAnyPublisher() }
    var didFailAdvanceToPreloaded: AnyPublisher<String, Never> { failAdvance.eraseToAnyPublisher() }
}
