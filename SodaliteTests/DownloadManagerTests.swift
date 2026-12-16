import Foundation
import Testing
@testable import Sodalite

@MainActor
struct DownloadManagerTests {
    private let profile = ProfileKey(serverID: "srv", userID: "usr")

    private func makeManager(backend: FakeDownloadBackend = FakeDownloadBackend(),
                             transport: FakeDownloadTransport = FakeDownloadTransport()) -> (DownloadManager, DownloadStore, FakeDownloadTransport) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DM-\(UUID().uuidString)")
        let store = DownloadStore(paths: DownloadPaths(root: root))
        store.activate(profile)
        let manager = DownloadManager(store: store, backend: backend, transport: transport)
        return (manager, store, transport)
    }

    private func movie(_ id: String) -> MediaItem {
        try! JSONDecoder().decodeJellyfinItem(from: Data(#"{"Id":"\#(id)","Name":"M","Type":"Movie","RunTimeTicks":36000000000}"#.utf8))
    }

    @Test func enqueueStoresTheSnapshotAndStartsTheTask() async throws {
        let (manager, store, transport) = makeManager()
        try await manager.enqueue(item: movie("a"), quality: .original)
        #expect(store.item("a")?.manifest.state == .downloading)
        #expect(store.item("a")?.manifest.route == .original)
        #expect(transport.started.map(\.tag.itemID) == ["a"])
        #expect(transport.started.first?.request.value(forHTTPHeaderField: "Authorization") == "MediaBrowser Token=\"T\"")
        #expect(transport.started.first?.request.url?.query == nil)
    }

    @Test func enqueueRefusesWithoutSpace() async {
        let backend = FakeDownloadBackend()
        backend.available = 10
        let (manager, store, transport) = makeManager(backend: backend)
        await #expect(throws: DownloadEnqueueError.noSpace) {
            try await manager.enqueue(item: movie("a"), quality: .original)
        }
        #expect(store.item("a") == nil)
        #expect(transport.started.isEmpty)
    }

    @Test func aThirdOriginalWaits() async throws {
        let (manager, store, transport) = makeManager()
        for id in ["a", "b", "c"] { try await manager.enqueue(item: movie(id), quality: .original) }
        #expect(transport.started.count == 2)
        #expect(store.item("c")?.manifest.state == .queued)
    }

    @Test func finishingMovesTheFileAndStartsTheNext() async throws {
        let (manager, store, transport) = makeManager()
        for id in ["a", "b", "c"] { try await manager.enqueue(item: movie(id), quality: .original) }
        let tag = transport.started[0].tag
        let dir = store.item("a")!.directory
        let moved = dir.appendingPathComponent("media.mkv")
        try Data(count: 10).write(to: moved)
        await manager.handle(event: .finished(tag, status: 200, movedTo: moved))
        #expect(store.item("a")?.manifest.state == .complete)
        #expect(store.item("a")?.manifest.mediaFileName == "media.mkv")
        #expect(store.completedItem("a") != nil)
        #expect(transport.started.map(\.tag.itemID) == ["a", "b", "c"])
    }

    @Test func finishWithForbiddenMarksNotAllowed() async throws {
        let (manager, store, transport) = makeManager()
        try await manager.enqueue(item: movie("a"), quality: .original)
        await manager.handle(event: .finished(transport.started[0].tag, status: 403, movedTo: nil))
        #expect(store.item("a")?.manifest.state == .failed)
        #expect(store.item("a")?.manifest.failure == .notAllowed)
    }

    @Test func aNetworkFailureKeepsResumeDataForOriginals() async throws {
        let (manager, store, transport) = makeManager()
        try await manager.enqueue(item: movie("a"), quality: .original)
        await manager.handle(event: .failed(transport.started[0].tag, resumeData: Data([1, 2, 3]), cancelled: false))
        #expect(store.item("a")?.manifest.state == .failed)
        #expect(store.item("a")?.manifest.failure == .network)
        manager.retry(itemID: "a")
        #expect(transport.started.last?.resumeData == Data([1, 2, 3]))
    }

    @Test func pauseAndResume() async throws {
        let (manager, store, transport) = makeManager()
        try await manager.enqueue(item: movie("a"), quality: .original)
        transport.resumeDataOnCancel = Data([9])
        await manager.pause(itemID: "a")
        #expect(store.item("a")?.manifest.state == .paused)
        manager.resume(itemID: "a")
        #expect(store.item("a")?.manifest.state == .downloading)
        #expect(transport.started.last?.resumeData == Data([9]))
    }

    @Test func aTranscodeRestartsFromZeroAndKillsItsEncodeOnCancel() async throws {
        let backend = FakeDownloadBackend()
        backend.sourceBitrate = 30_000_000
        backend.transcodingUrl = "/videos/a/stream.mp4?MediaSourceId=src&api_key=T"
        let (manager, store, transport) = makeManager(backend: backend)
        try await manager.enqueue(item: movie("a"), quality: .mbps4)
        #expect(store.item("a")?.manifest.route == .transcode)
        await manager.handle(event: .failed(transport.started[0].tag, resumeData: Data([1]), cancelled: false))
        manager.retry(itemID: "a")
        #expect(transport.started.last?.resumeData == nil)
        await manager.cancel(itemID: "a")
        #expect(backend.killedSessions == ["ps-a"])
        #expect(store.item("a") == nil)
    }

    /// Sodalite#202: Jellyfin hands such a user a transcode URL but copies the video, so a rung
    /// would download the original under a size it never had.
    @Test func aUserWithoutVideoTranscodingDownloadsTheOriginalForAnyRung() async throws {
        let backend = FakeDownloadBackend()
        backend.sourceBitrate = 30_000_000
        backend.transcodingUrl = "/videos/a/stream.mp4?MediaSourceId=src&api_key=T"
        backend.canTranscodeVideo = false
        let (manager, store, _) = makeManager(backend: backend)
        try await manager.enqueue(item: movie("a"), quality: .mbps2)
        #expect(store.item("a")?.manifest.route == .original)
        #expect(store.item("a")?.manifest.quality == .original)
        #expect(store.item("a")?.manifest.expectedBytes == 1000)
    }

    @Test func unauthorizedRetryRebuildsTheRequest() async throws {
        let backend = FakeDownloadBackend()
        let (manager, store, transport) = makeManager(backend: backend)
        try await manager.enqueue(item: movie("a"), quality: .original)
        await manager.handle(event: .finished(transport.started[0].tag, status: 401, movedTo: nil))
        #expect(store.item("a")?.manifest.failure == .unauthorized)
        backend.authorization = "MediaBrowser Token=\"NEW\""
        manager.retry(itemID: "a")
        #expect(transport.started.last?.request.value(forHTTPHeaderField: "Authorization") == "MediaBrowser Token=\"NEW\"")
    }

    @Test func reattachRequeuesOrphans() async throws {
        let (manager, store, transport) = makeManager()
        try await manager.enqueue(item: movie("a"), quality: .original)
        transport.live = [:]
        let before = transport.started.count
        await manager.reattach()
        // orphaned "downloading" went back to the queue and was started again
        #expect(transport.started.count == before + 1)
        #expect(store.item("a")?.manifest.state == .downloading)
    }

    @Test func reattachKeepsLiveTasks() async throws {
        let (manager, _, transport) = makeManager()
        try await manager.enqueue(item: movie("a"), quality: .original)
        let before = transport.started.count
        await manager.reattach()
        #expect(transport.started.count == before)
    }

    @Test func enqueueDownloadsTheChosenVersionByItsOwnID() async throws {
        let backend = FakeDownloadBackend()
        let (manager, store, transport) = makeManager(backend: backend)
        try await manager.enqueue(item: movie("a"), quality: .original, mediaSourceID: "v2")
        #expect(backend.requestedSourceIDs.first == "v2")
        #expect(store.item("a")?.manifest.mediaSourceID == "v2")
        #expect(transport.started.first?.request.url?.path == "/Items/v2/Download")
    }

    @Test func enqueueWithoutAChoiceTakesTheBestVersion() async throws {
        let backend = FakeDownloadBackend()
        let (manager, store, transport) = makeManager(backend: backend)
        let item = try JSONDecoder().decodeJellyfinItem(from: Data(#"""
            {"Id":"a","Name":"M","Type":"Movie","RunTimeTicks":36000000000,"MediaSources":[
            {"Id":"a","MediaStreams":[{"Index":0,"Type":"Video","Width":1920,"Height":1080}]},
            {"Id":"uhd","MediaStreams":[{"Index":0,"Type":"Video","Width":3840,"Height":2160}]}]}
            """#.utf8))
        try await manager.enqueue(item: item, quality: .original)
        #expect(store.item("a")?.manifest.mediaSourceID == "uhd")
        #expect(transport.started.first?.request.url?.path == "/Items/uhd/Download")
    }

    @Test func enqueueOfASingleVersionKeepsTheItemPath() async throws {
        let backend = FakeDownloadBackend()
        let (manager, _, transport) = makeManager(backend: backend)
        try await manager.enqueue(item: movie("a"), quality: .original)
        #expect(backend.requestedSourceIDs.first == .some(nil))
        #expect(transport.started.first?.request.url?.path == "/Items/a/Download")
    }

    /// Resume data replays its request, the token included: it may only go back to the address the
    /// gate admits now. Paused at home and resumed elsewhere, the file starts over from the new address.
    @Test func resumeDataStaysOnItsAddress() async throws {
        let backend = FakeDownloadBackend()
        let (manager, store, transport) = makeManager(backend: backend)
        transport.resumeDataOnCancel = Data("resume".utf8)
        try await manager.enqueue(item: movie("a"), quality: .original)
        await manager.pause(itemID: "a")
        manager.resume(itemID: "a")
        #expect(transport.started.count == 2)
        #expect(transport.started[1].resumeData == Data("resume".utf8))

        await manager.pause(itemID: "a")
        backend.baseURL = URL(string: "https://other.example")
        manager.resume(itemID: "a")
        #expect(transport.started.count == 3)
        #expect(transport.started[2].resumeData == nil)
        #expect(transport.started[2].request.url?.host == "other.example")
        #expect(store.item("a")?.manifest.state == .downloading)
    }

    @Test func aBaseOnlyMatchesItsOwnAddress() {
        let base = URL(string: "https://jf.example/jellyfin")!
        #expect(DownloadPlanner.lies(URL(string: "https://jf.example/jellyfin/Items/a/Download")!, under: base))
        #expect(DownloadPlanner.lies(URL(string: "https://jf.example:443/jellyfin/Items/a/Download")!, under: base))
        #expect(!DownloadPlanner.lies(URL(string: "https://jf.example.evil.com/jellyfin/Items/a")!, under: base))
        #expect(!DownloadPlanner.lies(URL(string: "http://jf.example/jellyfin/Items/a")!, under: base))
        #expect(!DownloadPlanner.lies(URL(string: "https://jf.example/jellyfinx/Items/a")!, under: base))
        #expect(!DownloadPlanner.lies(URL(string: "http://192.168.1.5:8096/Items/a")!, under: URL(string: "https://jf.example")!))
    }

    @Test func enqueueSeasonAddsEveryEpisodeOnce() async throws {
        let backend = FakeDownloadBackend()
        backend.seasonEpisodes = ["e1", "e2", "e3"]
        let (manager, store, _) = makeManager(backend: backend)
        try await manager.enqueueSeason(seriesID: "s", seasonID: "se", quality: .original)
        try await manager.enqueueSeason(seriesID: "s", seasonID: "se", quality: .original)
        #expect(Set(store.items.keys) == ["e1", "e2", "e3"])
    }
}

@MainActor
final class FakeDownloadBackend: DownloadBackend {
    var available: Int64? = 1_000_000_000_000
    var authorization = "MediaBrowser Token=\"T\""
    var sourceBitrate = 8_000_000
    var transcodingUrl: String?
    var seasonEpisodes: [String] = []
    var killedSessions: [String] = []
    var baseURL: URL? = URL(string: "https://jf.example")
    var userIDOverride: String?
    var userID: String { userIDOverride ?? "usr" }
    let preferredAudioLanguage: String? = nil
    var versionOrder: VersionOrder = .quality
    var canTranscodeVideo = true

    /// Anchored the way the Jellyfin backend does, on `baseURL`.
    func transcodeURL(for source: OfferedSource) -> URL? {
        baseURL.flatMap { jellyfinTranscodeURL(source, base: $0) }
    }

    func offer(_ request: PlaybackRequest) async throws -> PlaybackOffer {
        let itemID = request.itemID
        let mediaSourceID = request.versionID
        if yieldsInPlaybackInfo { try await Task.sleep(for: .milliseconds(20)) }
        if failingItemIDs.contains(itemID) { throw Refused() }
        let tc = transcodingUrl.map { #","TranscodingUrl":"\#($0)""# } ?? ""
        requestedSourceIDs.append(mediaSourceID)
        let json = #"{"PlaySessionId":"ps-\#(itemID)","MediaSources":[{"Id":"\#(mediaSourceID ?? "src-\(itemID)")","Container":"mkv","Size":1000,"Bitrate":\#(sourceBitrate)\#(tc),"MediaStreams":[{"Index":0,"Type":"Video","Codec":"hevc"},{"Index":1,"Type":"Audio","Codec":"aac"}\#(textSubtitle ? #",{"Index":2,"Type":"Subtitle","Codec":"subrip","IsExternal":true}"# : "")]}]}"#
        let response = try JSONDecoder().decode(PlaybackInfoResponse.self, from: Data(json.utf8))
        return JellyfinPlaybackRoute.offer(from: response, itemID: itemID)
    }
    /// Server `UserData` JSON the detail carries, for the progress a new manifest starts from.
    var detailUserData: String?
    func itemDetail(itemID: String) async throws -> MediaItem {
        if itemID == gateResetDuringDetail, let url = baseURL {
            parkedBaseURL = url
            baseURL = nil
        }
        let userData = detailUserData.map { #","UserData":\#($0)"# } ?? ""
        let series = itemID == detailSeriesID ? "" : detailSeriesID.map { #","SeriesId":"\#($0)""# } ?? ""
        return try JSONDecoder().decodeJellyfinItem(from: Data(#"{"Id":"\#(itemID)","Name":"x","Type":"Movie","RunTimeTicks":36000000000\#(userData)\#(series)}"#.utf8))
    }
    func seasonEpisodes(seriesID: String, seasonID: String) async throws -> [MediaItem] {
        try seasonEpisodes.map {
            try JSONDecoder().decodeJellyfinItem(from: Data(#"{"Id":"\#($0)","Name":"e","Type":"Episode","SeriesId":"s","SeasonId":"se","RunTimeTicks":18000000000}"#.utf8))
        }
    }
    /// Like Jellyfin's, nil while the address has not proved itself.
    func subtitleURL(itemID: String, versionID: String, track: MediaTrack) -> URL? {
        textSubtitle ? baseURL?.appendingPathComponent("Videos/\(itemID)/Subtitles/\(track.index)/Stream.srt") : nil
    }
    func artworkURLs(for item: MediaItem) -> [DownloadArtwork: URL] { [:] }
    func fetch(_ request: URLRequest) async throws -> Data {
        fetched.append(request.url)
        return Data()
    }
    func availableCapacity() -> Int64? { available }
    func stopTranscode(_ session: PlaybackSessionHandle) async { killedSessions.append(session.rawValue) }
    var allowsCellular = false
    var probedDuration: Double?
    var yieldsInPlaybackInfo = false
    var failingItemIDs: Set<String> = []
    var requestedSourceIDs: [String?] = []
    struct Refused: Error {}
    func mediaDuration(of url: URL) async -> Double? { probedDuration }

    /// Sodalite#280: a path callback resets the route gate while this item's detail request is out,
    /// and the address comes back only through `awaitRouteProof`, unless it never proves again.
    var gateResetDuringDetail: String?
    var textSubtitle = false
    var detailSeriesID: String?
    private(set) var fetched: [URL?] = []
    var provesAgain = true
    private(set) var routeProofWaits = 0
    private var parkedBaseURL: URL?
    func awaitRouteProof() async {
        routeProofWaits += 1
        guard provesAgain, let parked = parkedBaseURL else { return }
        baseURL = parked
        parkedBaseURL = nil
    }
}

@MainActor
final class FakeDownloadTransport: DownloadTransport {
    struct Start { let request: URLRequest; let resumeData: Data?; let tag: DownloadTaskTag; let allowsCellular: Bool }
    var started: [Start] = []
    var live: [DownloadTaskTag: Int] = [:]
    var resumeDataOnCancel: Data?
    private var nextID = 1

    func start(request: URLRequest, resumeData: Data?, tag: DownloadTaskTag, allowsCellular: Bool) -> Int {
        started.append(Start(request: request, resumeData: resumeData, tag: tag, allowsCellular: allowsCellular))
        nextID += 1
        live[tag] = nextID
        return nextID
    }
    func cancel(tag: DownloadTaskTag, producingResumeData: Bool) async -> Data? {
        live[tag] = nil
        return producingResumeData ? resumeDataOnCancel : nil
    }
    func liveTags() async -> Set<DownloadTaskTag> { Set(live.keys) }
    func cancelAll(where matches: @escaping @Sendable (DownloadTaskTag) -> Bool) async {
        for tag in live.keys where matches(tag) { live[tag] = nil }
    }
}
