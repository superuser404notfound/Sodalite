import Foundation
import Testing
@testable import Sodalite

/// Subtitle search and download through the server's provider search. The fixtures come from the
/// local PMS (OpenSubtitles answered there), scrubbed.
@Suite("Plex subtitle search", .serialized)
@MainActor
struct PlexSubtitleSearchTests {
    private static let lan = URL(string: "http://10.0.0.5:32400")!

    private nonisolated static func fixture(_ name: String) -> PlexTVStub.Answer {
        PlexTVStub.Answer(body: (try? ServerProbeBackendTests.fixture(name)) ?? Data())
    }

    /// The detail reads before the download answer with the plain movie, the ones after with
    /// `after` (the movie with the downloaded stream), counted from the PUT on.
    private nonisolated static func answers(
        putDone: Box = Box(), reads: @escaping @Sendable (Int) -> String
    ) -> @Sendable (PlexTVStub.Sent) -> PlexTVStub.Answer {
        { sent in
            switch (sent.method, sent.path) {
            case ("GET", "/library/metadata/1"):
                return fixture(putDone.isSet ? reads(putDone.countRead()) : "plex-movie-detail")
            case ("GET", "/library/metadata/1/subtitles"): return fixture("plex-subtitle-search")
            case ("PUT", "/library/metadata/1/subtitles"):
                putDone.set()
                return PlexTVStub.Answer(body: Data(#"{"MediaContainer":{"size":0}}"#.utf8))
            default: return PlexTVStub.Answer(body: Data(#"{"MediaContainer":{"size":0}}"#.utf8))
            }
        }
    }

    nonisolated final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        private var reads = 0
        var isSet: Bool { lock.withLock { done } }
        func set() { lock.withLock { done = true } }
        func countRead() -> Int { lock.withLock { defer { reads += 1 }; return reads } }
    }

    private func service(_ stub: PlexTVStub) -> PlexPlaybackService {
        let client = PlexClient(httpClient: stub, deviceID: "device-1")
        client.baseURL = Self.lan
        client.accessToken = "server-token"
        let gate = RouteGate(isEnforced: true)
        gate.reset()
        gate.record(Self.lan, identity: .matches, epoch: gate.epoch)
        client.routeGate = gate
        let items = PlexItemService(catalog: PlexCatalog(client: client, serverID: PlexTestData.serverOne))
        return PlexPlaybackService(client: client, items: items, detailReuse: .seconds(600),
                                   subtitleRecheck: .milliseconds(10))
    }

    private func value(_ name: String, in sent: PlexTVStub.Sent) -> String? {
        sent.query.first { $0.name == name }?.value
    }

    private func offer(_ service: PlexPlaybackService) async throws {
        _ = try await service.offer(PlaybackRequest(itemID: "1", userID: "u", capabilities: .aetherEngine(), purpose: .stream))
    }

    @Test func searchSendsTwoLetterLanguage() async throws {
        let stub = PlexTVStub(Self.answers { _ in "plex-movie-detail-subtitle-downloaded" })
        let found = try await service(stub).searchRemoteSubtitles(itemID: "1", versionID: "1", language: "ger")
        let sent = try #require(stub.sent.first)
        #expect(sent.route == "GET /library/metadata/1/subtitles")
        #expect(value("language", in: sent) == "de")
        #expect(value("hearingImpaired", in: sent) == "0")
        #expect(value("forced", in: sent) == "0")
        #expect(found.count == 10)
        let first = try #require(found.first)
        #expect(first.provider == "OpenSubtitles")
        #expect(first.language == "eng")
        #expect(first.format == "srt")
        #expect(first.name == "Le test (2021)")
        #expect(first.downloadPayload["key"] == first.id)
        #expect(first.downloadPayload["codec"] == "srt")
        #expect(first.downloadPayload["providerTitle"] == "OpenSubtitles")
        #expect(PlexCapabilities.value.remoteSubtitleSearch)
    }

    @Test func downloadPutsThenRereads() async throws {
        let stub = PlexTVStub(Self.answers { _ in "plex-movie-detail-subtitle-downloaded" })
        let service = service(stub)
        let found = try await service.searchRemoteSubtitles(itemID: "1", versionID: "1", language: "eng")
        try await offer(service)
        let before = stub.sent.count
        let downloaded = try await service.downloadRemoteSubtitle(
            itemID: "1", versionID: "1", candidate: try #require(found.first))
        let track = try #require(downloaded)
        let sent = Array(stub.sent.dropFirst(before))
        #expect(sent.map(\.route) == ["PUT /library/metadata/1/subtitles", "GET /library/metadata/1"])
        let put = sent[0]
        #expect(value("key", in: put) == found.first?.id)
        #expect(value("codec", in: put) == "srt")
        #expect(value("language", in: put) == "eng")
        #expect(value("hearingImpaired", in: put) == "0")
        #expect(value("forced", in: put) == "0")
        #expect(value("providerTitle", in: put) == "OpenSubtitles")
        #expect(track.index == PlexExternalSubtitleIndex.base + 53)
        #expect(track.isExternal == true)
        #expect(track.language == "eng")
        let url = service.subtitleURL(itemID: "1", versionID: "1", track: track, format: "srt")
        #expect(url?.path() == "/library/streams/53.srt")
    }

    @Test func downloadReadsOnceMoreWhenTheStreamIsLate() async throws {
        let stub = PlexTVStub(Self.answers { n in n == 0 ? "plex-movie-detail" : "plex-movie-detail-subtitle-downloaded" })
        let service = service(stub)
        let found = try await service.searchRemoteSubtitles(itemID: "1", versionID: "1", language: "eng")
        try await offer(service)
        let track = try await service.downloadRemoteSubtitle(itemID: "1", versionID: "1", candidate: try #require(found.first))
        #expect(track?.index == PlexExternalSubtitleIndex.base + 53)
        #expect(stub.sent.filter { $0.route == "GET /library/metadata/1" }.count == 3)
    }

    @Test func downloadAnswersNilWhenTheStreamNeverAppears() async throws {
        let stub = PlexTVStub(Self.answers { _ in "plex-movie-detail" })
        let service = service(stub)
        let found = try await service.searchRemoteSubtitles(itemID: "1", versionID: "1", language: "eng")
        try await offer(service)
        let track = try await service.downloadRemoteSubtitle(itemID: "1", versionID: "1", candidate: try #require(found.first))
        #expect(track == nil)
        #expect(stub.sent.filter { $0.route == "GET /library/metadata/1" }.count == 3, "the offer, then two looks")
    }

    @Test func downloadNeedsNewSession() {
        #expect(service(PlexTVStub(Self.answers { _ in "plex-movie-detail" })).subtitleDownloadNeedsNewSession)
    }
}
