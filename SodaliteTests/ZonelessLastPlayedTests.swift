import Foundation
import Testing
@testable import Sodalite

/// A last-played stamp without a zone. Before the neutral model, Trakt (`TraktDate.parse`) and the
/// downloads (`JellyfinDate.parse`) read it as no date at all. Read as UTC instead, a download made
/// from it would push its progress over newer server state, so both keep dropping it.
@MainActor
struct ZonelessLastPlayedTests {
    private func userData(_ stamp: String) -> String {
        #"{"PlaybackPositionTicks":600000000,"Played":false,"LastPlayedDate":"\#(stamp)"}"#
    }

    private func serverData(_ stamp: String) throws -> UserItemData {
        try JSONDecoder().decode(UserItemData.self, from: Data(userData(stamp).utf8))
    }

    private func enqueued(_ stamp: String) async throws -> DownloadLocalProgress {
        let backend = FakeDownloadBackend()
        backend.detailUserData = userData(stamp)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ZL-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = DownloadStore(paths: DownloadPaths(root: root))
        store.activate(ProfileKey(serverID: "srv", userID: "usr"))
        let manager = DownloadManager(store: store, backend: backend, transport: FakeDownloadTransport())
        let movie = try JSONDecoder().decodeJellyfinItem(from: Data(#"{"Id":"a","Name":"M","Type":"Movie","RunTimeTicks":36000000000}"#.utf8))
        try await manager.enqueue(item: movie, quality: .original)
        return try #require(store.item("a")).manifest.progress
    }

    @Test(arguments: ["2026-10-01T20:00:00", "2026-10-01T20:00:00.1234567"])
    func aDownloadStartsWithoutADateAndAdoptsTheServer(stamp: String) async throws {
        let progress = try await enqueued(stamp)
        #expect(progress.lastPlayed == nil)
        #expect(progress.lastPlayed == JellyfinDate.parse(stamp))
        #expect(DownloadProgressSync.decide(local: progress, server: try serverData(stamp)) == .adopt)
    }

    @Test(arguments: ["2026-10-01T20:00:00.9999995Z", "2026-10-01T22:00:00+02:00"])
    func aZonedStampStillStartsTheManifestAndComparesEqual(stamp: String) async throws {
        let progress = try await enqueued(stamp)
        #expect(progress.lastPlayed == JellyfinDate.parse(stamp))
        #expect(DownloadProgressSync.decide(local: progress, server: try serverData(stamp)) == .nothing)
    }

    @Test func traktReadsNoDateForAZonelessStamp() async throws {
        let library = TraktProfileBindingTests.Library()
        func episode(_ id: String, _ number: Int, _ stamp: String) throws -> MediaItem {
            try JSONDecoder().decodeJellyfinItem(from: Data(
                #"{"Id":"\#(id)","Name":"E","Type":"Episode","SeriesId":"s1","ParentIndexNumber":1,"IndexNumber":\#(number),"UserData":{"Played":true,"LastPlayedDate":"\#(stamp)"}}"#.utf8))
        }
        let zoned = "2026-10-01T20:00:00.1234567Z"
        library.episodes = [try episode("e1", 1, "2026-10-01T20:00:00.1234567"), try episode("e2", 2, zoned)]
        let (loaded, _) = try await TraktLibrary.load(service: library, userID: "u", playedOnly: false)
        let byID = Dictionary(uniqueKeysWithValues: loaded.episodes.map { ($0.itemID, $0) })
        #expect(try #require(byID["e1"]).lastPlayed == nil)
        let e2 = try #require(byID["e2"]).lastPlayed
        #expect(TraktDate.wire(e2) == TraktDate.wire(TraktDate.parse(zoned)))
    }
}
