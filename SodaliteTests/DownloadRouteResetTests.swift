import Foundation
import Testing
@testable import Sodalite

/// Sodalite#280: a network path callback while a download is being prepared resets the route gate,
/// and a LAN server has no verified address until it is probed again. Reported with a failing test
/// by bmikaili.
@MainActor
struct DownloadRouteResetTests {
    private func makeManager(_ backend: FakeDownloadBackend) -> (DownloadManager, DownloadStore) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DM-\(UUID().uuidString)")
        let store = DownloadStore(paths: DownloadPaths(root: root))
        store.activate(ProfileKey(serverID: "srv", userID: "usr"))
        return (DownloadManager(store: store, backend: backend, transport: FakeDownloadTransport()), store)
    }

    private func movie(_ id: String) -> MediaItem {
        try! JSONDecoder().decodeJellyfinItem(from: Data(#"{"Id":"\#(id)","Name":"M","Type":"Movie","RunTimeTicks":36000000000}"#.utf8))
    }

    @Test func aResetDuringTheSeasonKeepsEveryEpisode() async throws {
        let backend = FakeDownloadBackend()
        backend.seasonEpisodes = ["ep1", "ep2", "ep3"]
        backend.gateResetDuringDetail = "ep2"
        let (manager, store) = makeManager(backend)
        try await manager.enqueueSeason(seriesID: "s", seasonID: "se", quality: .original)
        #expect(store.items.keys.sorted() == ["ep1", "ep2", "ep3"])
        #expect(backend.routeProofWaits == 1)
    }

    /// Without a proof there was no transcode URL either, and the plan fell back to the original file.
    @Test func aResetDuringATranscodeStillPlansTheTranscode() async throws {
        let backend = FakeDownloadBackend()
        backend.sourceBitrate = 30_000_000
        backend.transcodingUrl = "/videos/a/stream.mp4?MediaSourceId=src&api_key=T"
        backend.gateResetDuringDetail = "a"
        let (manager, store) = makeManager(backend)
        try await manager.enqueue(item: movie("a"), quality: .mbps4)
        #expect(store.item("a")?.manifest.route == .transcode)
    }

    @Test func anAddressThatNeverProvesItselfStillRefuses() async throws {
        let backend = FakeDownloadBackend()
        backend.gateResetDuringDetail = "a"
        backend.provesAgain = false
        let (manager, store) = makeManager(backend)
        await #expect(throws: DownloadEnqueueError.noServer) {
            try await manager.enqueue(item: movie("a"), quality: .original)
        }
        #expect(store.item("a") == nil)
        #expect(backend.routeProofWaits == 2)
    }

    @Test func aVerifiedAddressIsNotWaitedFor() async throws {
        let backend = FakeDownloadBackend()
        let (manager, _) = makeManager(backend)
        try await manager.enqueue(item: movie("a"), quality: .original)
        #expect(backend.routeProofWaits == 0)
    }

    /// A reset during the series request used to leave the subtitle without a URL, and the download
    /// finished without it.
    @Test func aResetDuringTheSeriesRequestKeepsTheSubtitle() async throws {
        let backend = FakeDownloadBackend()
        backend.textSubtitle = true
        backend.detailSeriesID = "series"
        backend.gateResetDuringDetail = "series"
        let (manager, store) = makeManager(backend)
        try await manager.enqueue(item: movie("a"), quality: .original)
        #expect(backend.fetched.contains { $0?.path.hasSuffix("/Subtitles/2/Stream.srt") == true })
        #expect(store.item("a")?.manifest.subtitleFiles.isEmpty == false)
    }
}
