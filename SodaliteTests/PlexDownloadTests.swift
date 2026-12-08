import Foundation
import Testing
@testable import Sodalite

/// Plex downloads through the server's download queue and the offline progress sync, against the
/// answers recorded from the local test server (`plex-download-*.json`, `plex-timeline-offline.json`).
/// The stub answers by route and counts each route's asks.
@Suite("Plex downloads", .serialized)
@MainActor
struct PlexDownloadTests {
    nonisolated static let movieID = "2"
    nonisolated static let userID = "910126640"

    nonisolated static func fixture(_ name: String) -> String {
        String(decoding: (try? ServerProbeBackendTests.fixture(name)) ?? Data(), as: UTF8.self)
    }

    nonisolated static func item(id: String = movieID, status: String) -> String {
        #"{"MediaContainer":{"size":1,"DownloadQueueItem":[{"id":\#(id),"queueId":1,"key":"/library/metadata/\#(id)","status":"\#(status)"}]}}"#
    }

    nonisolated static let emptyItems = #"{"MediaContainer":{"size":0}}"#

    /// Asks per route, so an answer can change from one ask to the next.
    nonisolated final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var counts: [String: Int] = [:]
        func next(_ route: String) -> Int {
            lock.withLock {
                counts[route, default: 0] += 1
                return counts[route]!
            }
        }
    }

    nonisolated final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Bool
        init(_ value: Bool) { stored = value }
        var value: Bool {
            get { lock.withLock { stored } }
            set { lock.withLock { stored = newValue } }
        }
    }

    typealias Answer = @Sendable (_ route: String, _ attempt: Int) -> (Int, String)?

    /// The recorded owner: an original that is available on the first poll.
    nonisolated static func recorded(_ extra: @escaping Answer = { _, _ in nil }) -> Answer {
        { route, attempt in
            if let found = extra(route, attempt) { return found }
            switch route {
            case "GET /": return (200, #"{"MediaContainer":{"size":0,"allowSync":true}}"#)
            case "GET /library/metadata/\(movieID)": return (200, fixture("plex-download-decision-directplay"))
            case "POST /downloadQueue": return (200, fixture("plex-download-queue"))
            case "POST /downloadQueue/1/add": return (200, fixture("plex-download-add"))
            case "GET /downloadQueue/1/items/\(movieID)": return (200, item(status: "available"))
            case "GET /downloadQueue/1/items": return (200, fixture("plex-download-items-available"))
            case "GET /downloadQueue/1/item/\(movieID)/decision": return (200, fixture("plex-download-decision-directplay"))
            case "DELETE /downloadQueue/1/items/\(movieID)": return (204, "")
            case "POST /:/timeline": return (200, fixture("plex-timeline-offline"))
            default: return nil
            }
        }
    }

    private func plex(_ answer: @escaping Answer, token: String = "server-token") -> (PlexBackend, PlexTVStub) {
        let counter = Counter()
        let stub = PlexTVStub { sent in
            guard let (status, body) = answer(sent.route, counter.next(sent.route)) else { return PlexTVStub.Answer(status: 404) }
            return PlexTVStub.Answer(status: status, body: Data(body.utf8))
        }
        let client = PlexClient(httpClient: stub, deviceID: "device-1")
        client.baseURL = URL(string: "http://10.0.0.5:32400")
        client.accessToken = token
        return (PlexBackend(client: client, serverID: PlexTestData.serverOne), stub)
    }

    private func downloads(_ answer: @escaping Answer) -> (PlexDownloadBackend, PlexBackend, PlexTVStub) {
        let (backend, stub) = plex(answer)
        return (PlexDownloadBackend(plex: backend, userID: Self.userID), backend, stub)
    }

    private func movie() -> MediaItem {
        MediaItem(id: Self.movieID, name: "Test Movie Two", kind: .movie, runtime: .seconds(90),
                  versions: [MediaVersion(id: "2", container: "mkv", size: 13_373_090, bitrate: 1_182_000, tracks: [
                      MediaTrack(index: 0, kind: .video, codec: "h264"),
                      MediaTrack(index: 1, kind: .audio, codec: "aac", language: "eng"),
                      MediaTrack(index: 3, kind: .subtitle, codec: "srt", language: "eng", isExternal: false),
                  ])])
    }

    private static func value(_ name: String, in sent: PlexTVStub.Sent) -> String? {
        sent.query.first { $0.name == name }?.value
    }

    private static func sent(_ stub: PlexTVStub, _ route: String) -> [PlexTVStub.Sent] {
        stub.sent.filter { $0.route == route }
    }

    // MARK: The queue

    @Test func originalAddCarriesADirectPlayProfile() async throws {
        let (backend, _, stub) = downloads(Self.recorded())
        let entry = try await backend.register(item: movie(), quality: .original, versionID: "2")
        #expect(entry.id == "1")
        #expect(entry.status == .preparing)
        #expect(entry.fileSize == 13_373_090)
        let add = try #require(Self.sent(stub, "POST /downloadQueue/1/add").first)
        let extra = try #require(Self.value("X-Plex-Client-Profile-Extra", in: add))
        #expect(extra.hasPrefix("add-direct-play-profile("))
        #expect(extra.contains("protocol=http"))
        #expect(extra.contains("container=mp4,"))
        #expect(extra.contains("videoCodec=h264,hevc"))
        #expect(!extra.contains("dts-hd"))
        #expect(Self.value("directPlay", in: add) == "1")
        #expect(Self.value("protocol", in: add) == "http")
        #expect(Self.value("keys", in: add) == "/library/metadata/2")
        #expect(Self.value("mediaIndex", in: add) == "0")
        #expect(Self.value("partIndex", in: add) == "0")
        #expect(Self.value("videoBitrate", in: add) == nil)
        #expect(add.headers["X-Plex-Client-Profile-Name"] == "Generic")
        #expect(add.query.allSatisfy { $0.name != "X-Plex-Token" })
        #expect(add.token == "server-token")
        #expect(Self.sent(stub, "POST /downloadQueue").count == 1)
    }

    @Test func rungAddCarriesAStaticTranscodeTarget() async throws {
        let (backend, _, stub) = downloads(Self.recorded())
        let entry = try await backend.register(item: movie(), quality: .mbps4, versionID: "2")
        #expect(entry.fileSize == nil)
        let add = try #require(Self.sent(stub, "POST /downloadQueue/1/add").first)
        let extra = try #require(Self.value("X-Plex-Client-Profile-Extra", in: add))
        #expect(extra.hasPrefix("add-transcode-target("))
        #expect(extra.contains("context=static"))
        #expect(extra.contains("protocol=http"))
        #expect(extra.contains("container=mp4"))
        #expect(extra.contains("videoCodec=h264&audioCodec=aac"))
        #expect(extra.contains("name=video.bitrate&value=4000"))
        #expect(Self.value("directPlay", in: add) == "0")
        #expect(Self.value("directStream", in: add) == "0")
        #expect(Self.value("videoBitrate", in: add) == "4000")
    }

    /// The queue names a version by its place in the detail's `Media[]`, counted over the raw list:
    /// a media without an id maps to no version but still takes a place.
    @Test func thePickedVersionIsAddedByItsRawMediaIndex() async throws {
        let detail = #"""
        {"MediaContainer":{"Metadata":[{"ratingKey":"2","type":"movie","Media":[
          {"container":"mkv","Part":[{"id":"1","key":"/library/parts/1/1/file.mkv","size":5}]},
          {"id":"9","container":"mp4","Part":[{"id":"8","key":"/library/parts/8/1/file.mp4","size":700}]}]}]}}
        """#
        let (backend, _, stub) = downloads(Self.recorded { route, _ in
            route == "GET /library/metadata/2" ? (200, detail) : nil
        })
        let picked = try await backend.register(item: movie(), quality: .original, versionID: "9")
        #expect(picked.fileSize == 700)
        #expect(Self.value("mediaIndex", in: try #require(Self.sent(stub, "POST /downloadQueue/1/add").last)) == "1")

        _ = try await backend.register(item: movie(), quality: .original, versionID: nil)
        #expect(Self.value("mediaIndex", in: try #require(Self.sent(stub, "POST /downloadQueue/1/add").last)) == "1")

        // A version the detail does not list is refused, never swapped for the first one.
        await #expect(throws: DownloadEnqueueError.noSource) {
            _ = try await backend.register(item: movie(), quality: .original, versionID: "2")
        }
        #expect(Self.sent(stub, "POST /downloadQueue/1/add").count == 2)
    }

    @Test func aRefusedItemIsLogged() async throws {
        let (backend, _, _) = downloads(Self.recorded { route, _ in
            route == "GET /downloadQueue/1/items/1" ? (200, Self.fixture("plex-download-items-error")) : nil
        })
        #expect(try await backend.entry(id: "1")?.status == .failed)
        var line: String?
        for _ in 0..<100 where line == nil {
            line = LogTap.shared.lines.last { $0.contains("[Plex] download queue item 1 refused") }
            if line == nil { try? await Task.sleep(for: .milliseconds(10)) }
        }
        #expect(line?.contains("decisionError") == true)
        #expect(line?.contains("No conversion profile found for protocol http") == true)
    }

    /// The streaming profile did not move when the download profile joined the builder.
    @Test func streamingProfileIsUnchanged() {
        #expect(PlexTranscode.profileExtra(from: .aetherEngine(), bitrateCapKbps: 8000) ==
            "add-settings(DirectPlayStreamSelection=true)"
            + "+add-limitation(scope=videoCodec&scopeName=*&type=upperBound&name=video.bitrate&value=8000&replace=true)"
            + "+add-transcode-target(type=videoProfile&context=streaming&protocol=hls&container=mp4&videoCodec=hevc,h264&audioCodec=aac,ac3,eac3,mp3)"
            + "+add-transcode-target(type=subtitleProfile&context=streaming&protocol=hls&container=webvtt&subtitleCodec=webvtt)")
    }

    /// Only the item's status counts: the queue said `deciding` while its items were ready (measured).
    @Test func itemStatusDrivesPreparation() async throws {
        let processing = Self.fixture("plex-download-items-processing")
        let (backend, _, stub) = downloads(Self.recorded { route, attempt in
            switch route {
            case "POST /downloadQueue":
                return (200, Self.fixture("plex-download-queue").replacingOccurrences(of: "\"done\"", with: "\"deciding\""))
            case "GET /downloadQueue/1/items/4":
                return (200, attempt == 1 ? processing : processing.replacingOccurrences(of: "\"processing\"", with: "\"available\""))
            default: return nil
            }
        })
        #expect(try await backend.entry(id: "4")?.status == .preparing)
        #expect(try await backend.entry(id: "4")?.status == .ready)
        #expect(try await backend.entries().map(\.status) == [.ready])
        #expect(stub.sent.allSatisfy { $0.route != "GET /downloadQueue/1" })
        #expect(Self.sent(stub, "POST /downloadQueue").count == 1)

        // An error item has failed; one the server no longer has is gone.
        let (failing, _, _) = downloads(Self.recorded { route, _ in
            route == "GET /downloadQueue/1/items/1" ? (200, Self.fixture("plex-download-items-error")) : nil
        })
        #expect(try await failing.entry(id: "1")?.status == .failed)
        #expect(try await failing.entry(id: "9") == nil)
    }

    // MARK: Availability

    @Test func friendWithoutSyncGetsNotAllowed() async throws {
        let (backend, plex, stub) = downloads(Self.recorded { route, _ in
            switch route {
            case "GET /": return (200, #"{"MediaContainer":{"size":0,"allowSync":"0"}}"#)
            case "POST /downloadQueue": return (403, "<html><head><title>Forbidden</title></head><body><h1>403 Forbidden</h1></body></html>")
            default: return nil
            }
        })
        #expect(plex.downloadAvailability == .offered)
        #expect(await backend.downloadAvailability() == .notAllowed)
        #expect(plex.downloadAvailability == .notAllowed)
        #expect(plex.downloadAvailability.showsAction)
        await #expect(throws: DownloadEnqueueError.notAllowed) {
            _ = try await backend.register(item: movie(), quality: .original, versionID: "2")
        }

        // A tap answers Jellyfin's 403 text and queues nothing.
        let (manager, _, _) = makeManager(backend)
        await #expect(throws: DownloadEnqueueError.notAllowed) {
            try await manager.enqueue(item: movie(), quality: .original)
        }
        #expect(Self.sent(stub, "POST /downloadQueue/1/add").isEmpty)

        // The owner's root allows it.
        let (owner, ownerPlex, _) = downloads(Self.recorded())
        #expect(await owner.downloadAvailability() == .offered)
        #expect(ownerPlex.downloadAvailability == .offered)
    }

    // MARK: Package and file

    @Test func anOriginalKeepsTheDecidedFile() async throws {
        let (backend, _, stub) = downloads(Self.recorded())
        _ = try await backend.register(item: movie(), quality: .original, versionID: "2")
        let package = try await backend.package(id: Self.movieID, base: try #require(movie().versions?.first))
        #expect(package.source.container == "mkv")
        #expect(package.fileSize == 13_373_090)
        #expect(package.source.tracks?.filter { $0.kind == .audio }.map(\.language) == ["eng", "deu"])
        #expect(package.source.tracks?.contains { $0.kind == .subtitle && $0.index == 3 } == true)
        #expect(package.sidecars.isEmpty)
        #expect(package.artwork[.poster] == "/library/metadata/2/thumb/1796677109")
        #expect(package.artwork[.backdrop] == "/library/metadata/2/art/1796677109")
        #expect(Self.sent(stub, "GET /downloadQueue/1/item/2/decision").count == 1)
    }

    @Test func aTranscodeIsDescribedByTheDecision() async throws {
        let (backend, _, _) = downloads(Self.recorded { route, _ in
            route == "GET /downloadQueue/1/item/2/decision" ? (200, Self.fixture("plex-download-decision-transcode")) : nil
        })
        let package = try await backend.package(id: Self.movieID, base: try #require(movie().versions?.first))
        #expect(package.source.container == "mp4")
        let tracks = package.source.tracks ?? []
        // The German audio and the embedded subtitle are left out of the file (`ignore`).
        #expect(tracks.map(\.kind) == [.video, .audio])
        #expect(tracks.map(\.index) == [0, 1])
        #expect(tracks.last?.language == "eng")
        #expect(tracks.first?.height == 180)
        #expect(package.source.bitrate == 473_000)
    }

    @Test func anExternalSubtitleIsASidecar() throws {
        let json = #"""
        {"MediaContainer":{"Metadata":[{"ratingKey":"7","type":"episode","thumb":"/library/metadata/7/thumb/1",
         "grandparentThumb":"/library/metadata/3/thumb/2","Media":[{"id":"9","container":"mkv","selected":true,
         "Part":[{"id":"9","decision":"directplay","size":100,"Stream":[
           {"id":"20","streamType":1,"index":0,"codec":"h264"},
           {"id":"21","streamType":3,"codec":"srt","languageCode":"ger","key":"/library/streams/21"},
           {"id":"22","streamType":3,"codec":"pgs","languageCode":"eng","key":"/library/streams/22"}]}]}]}]}}
        """#
        let decision = try JSONDecoder().decode(PlexContainer<PlexDownloadDecisionDTO>.self, from: Data(json.utf8)).mediaContainer
        let package = PlexDownloadMapping.package(decision, base: MediaVersion(id: "9", container: "mkv"))
        #expect(package.sidecars.map(\.path) == ["/library/streams/21.srt"])
        #expect(package.sidecars.first?.track.index == PlexExternalSubtitleIndex.base + 21)
        #expect(package.source.tracks?.contains { $0.index == PlexExternalSubtitleIndex.base + 21 } == true)
        #expect(package.source.tracks?.contains { $0.index == PlexExternalSubtitleIndex.base + 22 } == false)
        #expect(package.artwork[.thumb] == "/library/metadata/7/thumb/1")
        #expect(package.artwork[.seriesPoster] == "/library/metadata/3/thumb/2")
    }

    @Test func fileRequestCarriesTheTokenInAHeaderOnly() async throws {
        let gate = RouteGate(isEnforced: true)
        gate.reset()
        let (plex, _) = plex(Self.recorded())
        plex.client.routeGate = gate
        let backend = PlexDownloadBackend(plex: plex, userID: Self.userID)
        // The queue is not known yet: nothing to build without one round trip.
        #expect(backend.fileRequest(id: Self.movieID) == nil)

        gate.record(URL(string: "http://10.0.0.5:32400")!, identity: .matches, epoch: gate.epoch)
        let request = try #require(await backend.freshFileRequest(id: Self.movieID))
        #expect(request.url?.absoluteString == "http://10.0.0.5:32400/downloadQueue/1/item/2/media")
        #expect(request.value(forHTTPHeaderField: "X-Plex-Token") == "server-token")
        #expect(request.value(forHTTPHeaderField: "X-Plex-Client-Identifier") == "device-1")

        // Another profile is on the client now: this download's request is not built under its token.
        plex.client.accessToken = "someone-else"
        #expect(backend.fileRequest(id: Self.movieID) == nil)
        plex.client.accessToken = "server-token"
        #expect(backend.fileRequest(id: Self.movieID) != nil)
        // The address lost its proof: no file request until it proves itself again.
        gate.reset()
        #expect(backend.fileRequest(id: Self.movieID) == nil)
    }

    // MARK: Manager

    final class TestClock {
        var now = Date(timeIntervalSince1970: 1_780_000_000)
    }

    private func makeManager(_ backend: any DownloadBackend, store existing: DownloadStore? = nil,
                             poll: DownloadManager.PreparationPolicy = .init(interval: .milliseconds(5), cap: .seconds(60)),
                             clock: TestClock? = nil,
                             cleanup: @escaping (String, String) -> ServerCopyCleanup = { _, _ in .notNeeded })
        -> (DownloadManager, DownloadStore, FakeDownloadTransport) {
        let store = existing ?? {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("PD-\(UUID().uuidString)")
            let store = DownloadStore(paths: DownloadPaths(root: root))
            store.activate(ProfileKey(serverID: PlexTestData.serverOne, userID: Self.userID))
            return store
        }()
        let transport = FakeDownloadTransport()
        let now: () -> Date = clock.map { clock in { clock.now } } ?? Date.init
        return (DownloadManager(store: store, backend: backend, transport: transport, serverCopyCleanup: cleanup,
                                preparationPolicy: poll, now: now),
                store, transport)
    }

    @Test func mediaBeforeReadyIs503AndPolledAgain() async throws {
        let (backend, _, stub) = downloads(Self.queuedAs(Self.movieID))
        let (manager, store, transport) = makeManager(backend)
        try await manager.enqueue(item: movie(), quality: .original)
        await manager.waitForPreparations()
        let tag = try #require(transport.started.first?.tag)
        #expect(transport.started.first?.request.url?.path == "/downloadQueue/1/item/2/media")
        let polls = Self.sent(stub, "GET /downloadQueue/1/items/2").count

        await manager.handle(event: .finished(tag, status: 503, movedTo: nil))
        #expect(store.item(Self.movieID)?.manifest.failure == nil)
        await manager.waitForPreparations()
        #expect(store.item(Self.movieID)?.manifest.state == .downloading)
        #expect(store.item(Self.movieID)?.manifest.failure == nil)
        #expect(transport.started.count == 2)
        #expect(Self.sent(stub, "GET /downloadQueue/1/items/2").count > polls)
        // The package is not read again, nothing is added again.
        #expect(Self.sent(stub, "GET /downloadQueue/1/item/2/decision").count == 1)
        #expect(Self.sent(stub, "POST /downloadQueue/1/add").count == 1)
    }

    /// A 503 that never ends (the item says available, the file never comes) fails at a bound.
    @Test func aFileThatNeverComesFails() async throws {
        let (backend, _, _) = downloads(Self.queuedAs(Self.movieID))
        let (manager, store, transport) = makeManager(backend)
        try await manager.enqueue(item: movie(), quality: .original)
        await manager.waitForPreparations()
        for _ in 0..<DownloadManager.packageAttempts {
            guard let tag = transport.started.last?.tag, store.item(Self.movieID)?.manifest.state == .downloading else { break }
            await manager.handle(event: .finished(tag, status: 503, movedTo: nil))
            await manager.waitForPreparations()
        }
        #expect(store.item(Self.movieID)?.manifest.state == .failed)
        #expect(store.item(Self.movieID)?.manifest.failure == .server)
    }

    /// The entry already said ready when the file answered 503, so the next look waits one interval
    /// instead of starting the next transfer at once.
    @Test func aFileNotReadyWaitsOneIntervalBeforeAskingAgain() async throws {
        let (backend, _, stub) = downloads(Self.queuedAs(Self.movieID))
        let (manager, store, transport) = makeManager(backend, poll: .init(interval: .milliseconds(400), cap: .seconds(60)))
        try await manager.enqueue(item: movie(), quality: .original)
        await manager.waitForPreparations()
        let tag = try #require(transport.started.first?.tag)
        let polls = Self.sent(stub, "GET /downloadQueue/1/items/2").count

        await manager.handle(event: .finished(tag, status: 503, movedTo: nil))
        try await Task.sleep(for: .milliseconds(150))
        #expect(Self.sent(stub, "GET /downloadQueue/1/items/2").count == polls)
        #expect(transport.started.count == 1)
        #expect(store.item(Self.movieID)?.manifest.state == .preparing)

        await manager.waitForPreparations()
        #expect(Self.sent(stub, "GET /downloadQueue/1/items/2").count == polls + 1)
        #expect(transport.started.count == 2)
    }

    /// A removed download takes its not-ready count with it: the same title downloaded again starts
    /// from a full budget.
    @Test func aRemovedDownloadForgetsItsNotReadyRounds() async throws {
        let (backend, _, _) = downloads(Self.queuedAs(Self.movieID))
        let (manager, store, transport) = makeManager(backend)
        try await manager.enqueue(item: movie(), quality: .original)
        await manager.waitForPreparations()
        for _ in 0..<(DownloadManager.packageAttempts - 1) {
            let tag = try #require(transport.started.last?.tag)
            await manager.handle(event: .finished(tag, status: 503, movedTo: nil))
            await manager.waitForPreparations()
        }
        #expect(store.item(Self.movieID)?.manifest.state == .downloading)

        await manager.cancel(itemID: Self.movieID)
        try await manager.enqueue(item: movie(), quality: .original)
        await manager.waitForPreparations()
        let tag = try #require(transport.started.last?.tag)
        await manager.handle(event: .finished(tag, status: 503, movedTo: nil))
        await manager.waitForPreparations()
        #expect(store.item(Self.movieID)?.manifest.state == .downloading)
        #expect(store.item(Self.movieID)?.manifest.failure == nil)
    }

    @Test func relaunchPollsTheSameQueueItem() async throws {
        let (plex, stub) = plex(Self.queuedAs(Self.movieID) { route, attempt in
            route == "GET /downloadQueue/1/items/\(Self.movieID)"
                ? (200, Self.item(status: attempt >= 2 ? "available" : "processing")) : nil
        })
        let first = PlexDownloadBackend(plex: plex, userID: Self.userID)
        let (manager, store, _) = makeManager(first, poll: .init(interval: .seconds(60), cap: .seconds(600)))
        try await manager.enqueue(item: movie(), quality: .mbps4)
        #expect(store.item(Self.movieID)?.manifest.state == .preparing)
        #expect(store.item(Self.movieID)?.manifest.serverDownload?.id == Self.movieID)
        await waitUntil { Self.sent(stub, "GET /downloadQueue/1/items/2").count == 1 }

        // A new process: the same files, a backend and a manager that know nothing of the first.
        let relaunched = DownloadStore(paths: store.paths)
        relaunched.activate(store.activeProfile)
        let (second, _, transport) = makeManager(PlexDownloadBackend(plex: plex, userID: Self.userID), store: relaunched)
        await second.reattach()
        await second.waitForPreparations()
        #expect(relaunched.item(Self.movieID)?.manifest.state == .downloading)
        #expect(transport.started.count == 1)
        #expect(transport.started.first?.request.url?.path == "/downloadQueue/1/item/2/media")
        #expect(Self.sent(stub, "POST /downloadQueue/1/add").count == 1)
        #expect(Self.sent(stub, "GET /downloadQueue/1/items/2").count >= 2)
    }

    /// A finished download, the way the queue sees it afterwards.
    private func completed(_ answer: @escaping Answer, clock: TestClock = TestClock(),
                           cleanup: ((PlexBackend) -> (String, String) -> ServerCopyCleanup)? = nil,
                           beforeFinish: (PlexBackend) -> Void = { _ in })
        async throws -> (DownloadManager, DownloadStore, PlexTVStub) {
        let (backend, plex, stub) = downloads(answer)
        let (manager, store, transport) = makeManager(backend, clock: clock,
                                                      cleanup: cleanup?(plex) ?? Self.ownProfileCleanup(plex))
        try await manager.enqueue(item: movie(), quality: .original)
        await manager.waitForPreparations()
        let tag = try #require(transport.started.first?.tag)
        let moved = try #require(store.item(Self.movieID)?.directory).appendingPathComponent("media.mkv")
        try Data(count: 10).write(to: moved)
        beforeFinish(plex)
        await manager.handle(event: .finished(tag, status: 200, movedTo: moved))
        #expect(store.item(Self.movieID)?.manifest.state == .complete)
        return (manager, store, stub)
    }

    /// What the container answers for a reachable Plex server: the queue item goes under the token
    /// the download's profile holds here.
    static func ownProfileCleanup(_ plex: PlexBackend, tokens: [String: String] = [userID: "server-token"])
        -> (String, String) -> ServerCopyCleanup {
        { serverID, userID in
            guard serverID == PlexTestData.serverOne, let token = tokens[userID] else { return .later }
            return .now { ref in await PlexDownloadBackend.removeQueueItem(id: ref.id, plex: plex, token: token) }
        }
    }

    /// Entry ids in the recorded queue: the add answers item 1; the routes below stand in for it.
    nonisolated static func queuedAs(_ id: String, _ extra: @escaping Answer = { _, _ in nil }) -> Answer {
        recorded { route, attempt in
            if let found = extra(route, attempt) { return found }
            switch route {
            case "POST /downloadQueue/1/add": return (200, #"{"MediaContainer":{"size":1,"AddedQueueItems":[{"key":"/library/metadata/2","id":\#(id)}]}}"#)
            case "GET /downloadQueue/1/items/\(id)": return (200, item(id: id, status: "available"))
            case "GET /downloadQueue/1/item/\(id)/decision": return (200, fixture("plex-download-decision-directplay"))
            case "DELETE /downloadQueue/1/items/\(id)": return (204, "")
            default: return nil
            }
        }
    }

    @Test func finishedDownloadDeletesTheQueueItem() async throws {
        let (_, store, stub) = try await completed(Self.queuedAs(Self.movieID))
        await waitUntil { store.item(Self.movieID)?.manifest.serverDownload?.cleanupPending == nil }
        #expect(Self.sent(stub, "DELETE /downloadQueue/1/items/2").count == 1)
        #expect(store.completedItem(Self.movieID) != nil)

        // The backend's own reports send nothing: the delete is the manager's, bound to the profile.
        let (backend, _, direct) = downloads(Self.recorded())
        await backend.report(.started, ref: ServerDownloadRef(id: "5", revision: 1), at: .now)
        await backend.report(.finished, ref: ServerDownloadRef(id: "5", revision: 1), at: .now)
        #expect(direct.sent.isEmpty)
    }

    /// The file lands after a switch to another profile on the same server: the queue item still
    /// goes, from that profile's queue and under its token, and nothing goes out as the new profile.
    @Test func aFinishAfterAProfileSwitchDeletesUnderTheDownloadsProfile() async throws {
        let (_, store, stub) = try await completed(Self.queuedAs(Self.movieID), cleanup: { plex in
            Self.ownProfileCleanup(plex, tokens: [Self.userID: "server-token", "parent": "parent-token"])
        }, beforeFinish: { plex in
            plex.client.accessToken = "parent-token"
        })
        await waitUntil { store.item(Self.movieID)?.manifest.serverDownload?.cleanupPending == nil }
        let delete = try #require(Self.sent(stub, "DELETE /downloadQueue/1/items/2").first)
        #expect(delete.token == "server-token")
        #expect(Self.sent(stub, "POST /downloadQueue").last?.token == "server-token")
        #expect(stub.sent.allSatisfy { $0.token != "parent-token" })
    }

    /// The file lands while its server cannot be reached as that profile (another server is active,
    /// or no token for it here): the copy is marked, and the next check removes it.
    @Test func aFinishWhileTheServerIsAwayIsCleanedUpLater() async throws {
        let clock = TestClock()
        var reachable = false
        let deleteFails = Flag(true)
        let (manager, store, stub) = try await completed(Self.queuedAs(Self.movieID) { route, _ in
            route == "DELETE /downloadQueue/1/items/2" && deleteFails.value ? (500, "") : nil
        }, clock: clock, cleanup: { plex in
            let own = Self.ownProfileCleanup(plex)
            return { reachable ? own($0, $1) : .later }
        })
        #expect(store.item(Self.movieID)?.manifest.serverDownload?.cleanupPending == true)
        #expect(Self.sent(stub, "DELETE /downloadQueue/1/items/2").isEmpty)

        // Reachable, but the delete fails: the mark stays for the next check.
        reachable = true
        await manager.recheckServerDownloads()
        #expect(Self.sent(stub, "DELETE /downloadQueue/1/items/2").count == 1)
        #expect(store.item(Self.movieID)?.manifest.serverDownload?.cleanupPending == true)

        deleteFails.value = false
        await manager.recheckServerDownloads()
        #expect(Self.sent(stub, "DELETE /downloadQueue/1/items/2").count == 2)
        #expect(store.item(Self.movieID)?.manifest.serverDownload?.cleanupPending == nil)
        #expect(store.item(Self.movieID)?.manifest.state == .complete)

        // Done: a later check sends nothing more.
        await manager.recheckServerDownloads()
        #expect(Self.sent(stub, "DELETE /downloadQueue/1/items/2").count == 2)
    }

    /// An item the server no longer has counts as removed.
    @Test func aQueueItemAlreadyGoneCountsAsRemoved() async throws {
        let (plex, stub) = plex(Self.recorded { route, _ in
            route == "DELETE /downloadQueue/1/items/7" ? (404, "") : nil
        })
        #expect(await PlexDownloadBackend.removeQueueItem(id: "7", plex: plex, token: "server-token"))
        #expect(Self.sent(stub, "DELETE /downloadQueue/1/items/7").count == 1)
    }

    /// The container finds the download's own server and profile: the token that profile holds on
    /// this device, a later check without one, and no cleanup at all for a server that is not Plex.
    @Test func theContainerResolvesTheCleanupByServerAndProfile() throws {
        let container = DependencyContainer(
            keychainService: InMemoryKeychain(),
            defaults: UserDefaults(suiteName: "plex-cleanup-\(UUID().uuidString)")!)
        let server = try #require(JellyfinServer(plexResource: try PlexRouteTests.ownerResource()))
        try container.saveSession(
            server: server,
            user: try JSONDecoder().decode(UserProfile.self, from: Data(#"{"Id":"1","Name":"Owner","ServerId":"\#(server.id)"}"#.utf8)),
            token: "plex-server-token-0123")
        guard case .now = container.serverCopyCleanup(serverID: server.id, userID: "1") else {
            Issue.record("the signed-in profile's copy goes now")
            return
        }
        guard case .later = container.serverCopyCleanup(serverID: server.id, userID: "no-token-here") else {
            Issue.record("a profile without a token here waits")
            return
        }
        guard case .notNeeded = container.serverCopyCleanup(serverID: "some-jellyfin", userID: "1") else {
            Issue.record("a server that is not Plex keeps no copy")
            return
        }
    }

    /// Jellyfin and Silo manifests never carry the mark: it is left out of the JSON while nil.
    @Test func aRefWithoutCleanupEncodesAsBefore() throws {
        let text = String(decoding: try JSONEncoder().encode(ServerDownloadRef(id: "1", revision: 1)), as: UTF8.self)
        #expect(!text.contains("cleanupPending"))
        var marked = ServerDownloadRef(id: "1", revision: 1)
        marked.cleanupPending = true
        let back = try JSONDecoder().decode(ServerDownloadRef.self, from: JSONEncoder().encode(marked))
        #expect(back.cleanupPending == true)
    }

    /// The item is deleted once the file landed, so the queue never lists it again. That is no
    /// revocation: the copy stays complete and plays.
    @Test func missingEntryIsNoRevocation() async throws {
        let clock = TestClock()
        let (manager, store, stub) = try await completed(Self.queuedAs(Self.movieID) { route, _ in
            route == "GET /downloadQueue/1/items" ? (200, Self.emptyItems) : nil
        }, clock: clock)
        clock.now = clock.now.addingTimeInterval(25 * 60 * 60)
        await manager.recheckServerDownloads()
        #expect(Self.sent(stub, "GET /downloadQueue/1/items").count == 1)
        let manifest = try #require(store.item(Self.movieID)?.manifest)
        #expect(manifest.state == .complete)
        #expect(manifest.serverDownload?.revoked == nil)
        #expect(manifest.serverDownload?.pendingRevision == nil)
        #expect(store.completedItem(Self.movieID) != nil)
        #expect(!PlexDownloadBackend(plex: plex(Self.recorded()).0, userID: Self.userID).revokedRemovesLocal)
    }

    // MARK: Offline progress

    @Test func offlineProgressIsATimelineBoundToTheProfile() async throws {
        let (plex, stub) = plex(Self.recorded { route, _ in
            route == "GET /library/metadata/2"
                ? (200, #"{"MediaContainer":{"Metadata":[{"ratingKey":"2","viewOffset":70000,"viewCount":1,"lastViewedAt":1780000000}]}}"#)
                : nil
        }, token: "kids-token")
        let progress = PlexOfflineProgress(client: plex.client, profileToken: "kids-token")
        // The client moved on to another profile; the download's reports stay with Kids.
        plex.client.accessToken = "parent-token"

        try await progress.updateUserData(itemID: Self.movieID, userID: "kids", position: .milliseconds(30_500),
                                          played: false, lastPlayed: Date(timeIntervalSince1970: 1_780_000_000),
                                          runtime: .seconds(90))
        let sent = try #require(Self.sent(stub, "POST /:/timeline").first)
        #expect(sent.token == "kids-token")
        #expect(Self.value("ratingKey", in: sent) == "2")
        #expect(Self.value("key", in: sent) == "/library/metadata/2")
        #expect(Self.value("state", in: sent) == "stopped")
        #expect(Self.value("time", in: sent) == "30500")
        #expect(Self.value("duration", in: sent) == "90000")
        #expect(Self.value("offline", in: sent) == "1")
        #expect(Self.value("updated", in: sent) == "1780000000")
        #expect(sent.query.allSatisfy { $0.name != "X-Plex-Token" })

        // Played offline: the whole runtime, which the server counts as played.
        try await progress.updateUserData(itemID: Self.movieID, userID: "kids", position: .zero, played: true,
                                          lastPlayed: .now, runtime: .seconds(90))
        #expect(Self.value("time", in: try #require(Self.sent(stub, "POST /:/timeline").last)) == "90000")

        let data = try await progress.userData(itemID: Self.movieID, userID: "kids")
        #expect(Self.sent(stub, "GET /library/metadata/2").first?.token == "kids-token")
        #expect(data.playbackPositionTicks == Duration.milliseconds(70_000).wholeHundredNanoseconds)
        #expect(data.played == true)
        #expect(data.lastPlayedDate.flatMap(JellyfinDate.parse) == Date(timeIntervalSince1970: 1_780_000_000))
        #expect(stub.sent.allSatisfy { $0.token != "parent-token" })
    }

    // MARK: Picking the backend

    @Test func jellyfinAndSiloStillPickTheirBackends() {
        let jellyfin = JellyfinBackend(client: JellyfinClient(httpClient: HTTPClient()))
        let silo = SiloBackend(client: SiloClient(httpClient: HTTPClient(), deviceID: "d"), serverID: "s")
        let (plex, _) = plex(Self.recorded())
        #expect(DependencyContainer.downloadBackendKind(of: jellyfin) == .direct)
        #expect(DependencyContainer.downloadBackendKind(of: silo) == .silo)
        #expect(DependencyContainer.downloadBackendKind(of: plex) == .plex)
        #expect(DependencyContainer.downloadBackendKind(of: nil) == .direct)

        #expect(DependencyContainer.progressService(of: jellyfin, userID: "u") is JellyfinItemService)
        silo.client.profileID = "p"
        #expect(DependencyContainer.progressService(of: silo, userID: "p") is SiloOfflineProgress)
        // A Plex client nobody wired knows no profile's token, so nothing is sent.
        #expect(DependencyContainer.progressService(of: plex, userID: Self.userID) == nil)
        plex.client.rememberedToken = { $0 == Self.userID ? "server-token" : nil }
        #expect(DependencyContainer.progressService(of: plex, userID: Self.userID) is PlexOfflineProgress)
        #expect(DependencyContainer.progressService(of: plex, userID: "someone") == nil)
    }

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }
}
