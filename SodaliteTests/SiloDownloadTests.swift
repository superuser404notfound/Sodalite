import Foundation
import Testing
@testable import Sodalite

/// Silo's managed downloads and the offline progress sync. The answers are recorded from the local
/// Silo (an original download, ready at once, `download-*-ready.json`, `download-manifest-original.json`)
/// or written from `downloads-api.md` where the local server cannot produce them (a preparing
/// transcode, `download-manifest-transcode.json`, an expired file).
@Suite("Silo downloads", .serialized)
@MainActor
struct SiloDownloadTests {
    typealias Wire = SiloPlaybackTests.Wire

    nonisolated static let movieID = SiloPlaybackTests.movieID
    nonisolated static let profileA = SiloPlaybackTests.profileA
    nonisolated static let profileB = "0e7f2c55-1d0a-4f41-9c3e-111111111111"
    nonisolated static let downloadID = "154270065473146916"

    nonisolated static func fixture(_ name: String) -> String { SiloPlaybackTests.fixture(name) }

    nonisolated static func entry(status: String, id: String = downloadID, revision: Int = 1,
                                  delivery: String = "original") -> String {
        """
        {"id":"\(id)","content_id":"\(movieID)","device_id":"device-1","media_file_id":"1","file_size":13373090,
         "bytes_sent":0,"kind":"queued","status":"\(status)","quality":"original","effective_quality":"original",
         "delivery_format":"\(delivery)","target_bitrate_kbps":0,"revision":\(revision),"created_at":"2026-11-30T06:15:24.521Z"}
        """
    }

    nonisolated static func created(_ entry: String) -> String {
        #"{"items":[\#(entry)],"skipped":[],"page":{"has_more":false}}"#
    }

    nonisolated static func listed(_ entries: String...) -> String {
        #"{"items":[\#(entries.joined(separator: ","))],"page":{"has_more":false}}"#
    }

    nonisolated static let problem409 = #"{"type":"https://siloserver.org/docs/api/v2/problems/conflict","status":409}"#
    nonisolated static let problem403 = #"{"type":"https://siloserver.org/docs/api/v2/problems/permission_denied","status":403}"#
    nonisolated static let problem503 = #"{"type":"https://siloserver.org/docs/api/v2/problems/dependency_unavailable","status":503}"#

    /// `answer`, except that the requests `dead` names meet a dead link (the stub throws). `recorded`'s
    /// own nil means "not mine, ask the recording", so it cannot express one.
    nonisolated static func unreachable(_ dead: @escaping @Sendable (String, String, Int) -> Bool,
                                        else answer: @escaping @Sendable (String, String, Int) -> (Int, String)?)
        -> @Sendable (String, String, Int) -> (Int, String)? {
        { method, path, attempt in dead(method, path, attempt) ? nil : answer(method, path, attempt) }
    }

    /// The recorded local Silo: capability on, an original that is ready at once.
    nonisolated static func recorded(extra: @escaping @Sendable (String, String, Int) -> (Int, String)? = { _, _, _ in nil })
        -> @Sendable (String, String, Int) -> (Int, String)? {
        let playback = SiloPlaybackTests.recorded()
        return { method, path, attempt in
            if let found = extra(method, path, attempt) { return found }
            switch (method, path) {
            case ("GET", "/api/v2/capabilities/downloads"): return (200, fixture("download-capability-available"))
            case ("POST", "/api/v2/downloads"): return (202, fixture("download-create-ready"))
            case ("GET", "/api/v2/downloads"): return (200, fixture("download-list-ready"))
            case ("GET", "/api/v2/downloads/\(downloadID)/manifest"): return (200, fixture("download-manifest-original"))
            case ("PATCH", "/api/v2/downloads/\(downloadID)"): return (200, fixture("download-patch-completed"))
            case ("DELETE", "/api/v2/downloads/\(downloadID)"): return (204, "")
            case ("POST", "/api/v2/sync/progress"): return (200, fixture("sync-progress-success"))
            default: return playback(method, path, attempt)
            }
        }
    }

    private func silo(_ answer: @escaping @Sendable (String, String, Int) -> (Int, String)?,
                      gate: RouteGate? = nil, base: String = "https://silo.example.com") -> (SiloBackend, Wire) {
        let wire = Wire(answer)
        let client = SiloClient(httpClient: wire, deviceID: "device-1")
        client.routeGate = gate
        client.baseURL = URL(string: base)!
        client.accessToken = "access"
        client.profileID = Self.profileA
        return (SiloBackend(client: client, serverID: "s"), wire)
    }

    private func downloads(_ answer: @escaping @Sendable (String, String, Int) -> (Int, String)?)
        -> (SiloDownloadBackend, SiloBackend, Wire) {
        let (backend, wire) = silo(answer)
        return (SiloDownloadBackend(silo: backend, userID: Self.profileA), backend, wire)
    }

    private func movie() -> MediaItem {
        MediaItem(id: Self.movieID, name: "Test Movie One", kind: .movie, runtime: .seconds(90),
                  versions: [MediaVersion(id: "1", container: "mkv", size: 13_373_090, bitrate: 1_200_000, tracks: [
                      MediaTrack(index: 0, kind: .video, codec: "h264"),
                      MediaTrack(index: 1, kind: .audio, codec: "aac", language: "en"),
                      MediaTrack(index: 2, kind: .subtitle, codec: "srt", language: "en", isExternal: true),
                      MediaTrack(index: 3, kind: .subtitle, codec: "ass", language: "de", isExternal: false),
                  ])])
    }

    private static func json(_ data: Data?) throws -> [String: Any] {
        let data = try #require(data)
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // MARK: Quality

    @Test func qualityPresetNearestRung() {
        let all = SiloDownloadEncoding.presets
        #expect(SiloDownloadEncoding.preset(for: .original, allowed: all) == "original")
        #expect(SiloDownloadEncoding.preset(for: .mbps40, allowed: all) == "20mbps")
        #expect(SiloDownloadEncoding.preset(for: .mbps20, allowed: all) == "20mbps")
        #expect(SiloDownloadEncoding.preset(for: .mbps10, allowed: all) == "10mbps")
        #expect(SiloDownloadEncoding.preset(for: .mbps4, allowed: all) == "5mbps")
        #expect(SiloDownloadEncoding.preset(for: .mbps2, allowed: all) == "2mbps")
        // Only what the account may ask for: the recorded server offers the original alone.
        #expect(SiloDownloadEncoding.preset(for: .mbps4, allowed: ["original"]) == "original")
        #expect(SiloDownloadEncoding.preset(for: .mbps40, allowed: ["original", "10mbps", "2mbps"]) == "10mbps")
        #expect(SiloDownloadEncoding.preset(for: .mbps10, allowed: []) == nil)
    }

    // MARK: Registration

    @Test func registerSendsTheContractBody() async throws {
        let (backend, _, wire) = downloads(Self.recorded())
        let entry = try await backend.register(item: movie(), quality: .original, versionID: "1")
        #expect(entry == ServerDownloadEntry(id: Self.downloadID, revision: 1, status: .ready,
                                             fileSize: 13_373_090, versionID: "1"))
        let post = try #require(wire.sent("POST", "/api/v2/downloads").first)
        let body = try Self.json(post.body)
        #expect(body["content_id"] as? String == Self.movieID)
        #expect(body["media_file_id"] as? String == "1")
        #expect(body["quality"] as? String == "original")
        #expect(body["expected_revision"] as? Int == 0)
        #expect(body["episode_id"] == nil)
        let caps = try #require(body["caps"] as? [String: Any])
        #expect((caps["codecs_video"] as? [String])?.contains("hevc") == true)
        #expect(caps["max_resolution"] as? String == "2160p")
        #expect(post.headers["X-Profile-Id"] == Self.profileA)
        #expect(post.headers["X-Silo-Device-Id"] == "device-1")
        #expect(post.headers["Authorization"] == "Bearer access")
    }

    @Test func anEpisodeRegistersUnderItsSeries() async throws {
        let (backend, _, wire) = downloads(Self.recorded())
        let episode = MediaItem(id: "ep-1", name: "E", kind: .episode, seriesId: "series-1",
                                versions: [MediaVersion(id: "9")])
        _ = try await backend.register(item: episode, quality: .original, versionID: nil)
        let body = try Self.json(wire.sent("POST", "/api/v2/downloads").first?.body)
        #expect(body["content_id"] as? String == "series-1")
        #expect(body["episode_id"] as? String == "ep-1")
        #expect(body["media_file_id"] == nil)
    }

    @Test func downloadPostIsNeverRetried() async throws {
        // A dead link, a 503 and a 500: each is one POST and an error, never a second POST.
        for answer: (Int, String)? in [nil, (503, Self.problem503), (500, "")] {
            let (backend, _, wire) = downloads(Self.unreachable({ method, path, _ in
                answer == nil && method == "POST" && path == "/api/v2/downloads"
            }, else: Self.recorded { method, path, _ in
                guard method == "POST", path == "/api/v2/downloads" else { return nil }
                return answer
            }))
            await #expect(throws: (any Error).self) {
                _ = try await backend.register(item: movie(), quality: .original, versionID: "1")
            }
            #expect(wire.sent("POST", "/api/v2/downloads").count == 1, "\(String(describing: answer))")
        }
    }

    /// The device already has an entry for the title (an earlier answer got lost): the registry is
    /// read instead of a second creation, as the contract asks.
    @Test func aConflictAdoptsTheExistingEntry() async throws {
        let (backend, _, wire) = downloads(Self.recorded { method, path, _ in
            method == "POST" && path == "/api/v2/downloads" ? (409, Self.fixture("download-create-conflict")) : nil
        })
        let entry = try await backend.register(item: movie(), quality: .original, versionID: "1")
        #expect(entry.id == Self.downloadID)
        #expect(wire.sent("POST", "/api/v2/downloads").count == 1)
        #expect(wire.sent("GET", "/api/v2/downloads").count == 1)
    }

    @Test func aForbiddenRegistrationIsNotAllowed() async throws {
        let (backend, _, _) = downloads(Self.recorded { method, path, _ in
            method == "POST" && path == "/api/v2/downloads" ? (403, Self.problem403) : nil
        })
        await #expect(throws: DownloadEnqueueError.notAllowed) {
            _ = try await backend.register(item: movie(), quality: .original, versionID: "1")
        }
    }

    /// `caps` and each progress item are closed schemas too.
    @Test func nestedBodiesDeclareOnlyContractKeys() async throws {
        let schema = try SiloPlaybackContract.declared()
        let body = try JSONSerialization.jsonObject(with: try SiloClient.encoder.encode(SiloDownloadCreateBody(
            item: movie(), quality: "original", versionID: "1", capabilities: .aetherEngine()))) as? [String: Any]
        let caps = Set(try #require(body?["caps"] as? [String: Any]).keys)
        let declaredCaps = try #require(schema["ClientCapabilities"])
        #expect(caps.isSubset(of: declaredCaps.properties), "caps sends \(caps.subtracting(declaredCaps.properties))")
        #expect(Set(declaredCaps.required).isSubset(of: caps))

        let sync = try JSONSerialization.jsonObject(with: try SiloClient.encoder.encode(SiloProgressSyncBody(items: [
            SiloProgressSyncItem(mediaItemId: "m", positionMs: 1, durationMs: 2, updatedAt: .now)]))) as? [String: Any]
        let item = Set(try #require((sync?["items"] as? [[String: Any]])?.first).keys)
        let declaredItem = try #require(schema["ProgressSyncItem"])
        #expect(item.isSubset(of: declaredItem.properties))
        #expect(Set(declaredItem.required).isSubset(of: item))
    }

    // MARK: Availability

    @Test func disabledServerHidesDownloadAction() async throws {
        let (off, _) = silo(Self.recorded { method, path, _ in
            path == "/api/v2/capabilities/downloads" ? (200, Self.fixture("download-capability-disabled")) : nil
        })
        #expect(off.downloadAvailability == .offered)
        await off.downloadAccess.refresh()
        #expect(off.downloadAvailability == .off)
        #expect(!off.downloadAvailability.showsAction)

        let (on, _) = silo(Self.recorded())
        await on.downloadAccess.refresh()
        #expect(on.downloadAvailability == .offered)

        let refusing = Self.fixture("download-capability-available")
            .replacingOccurrences(of: #""allowed": true"#, with: #""allowed": false"#)
        let (account, wire) = silo(Self.recorded { _, path, _ in
            path == "/api/v2/capabilities/downloads" ? (200, refusing) : nil
        })
        await account.downloadAccess.refresh()
        #expect(account.downloadAvailability == .notAllowed)
        #expect(account.downloadAvailability.showsAction)

        // A tap answers Jellyfin's 403 text and sends no registration.
        let (manager, _, _) = makeManager(SiloDownloadBackend(silo: account, userID: Self.profileA))
        await #expect(throws: DownloadEnqueueError.notAllowed) {
            try await manager.enqueue(item: movie(), quality: .original)
        }
        #expect(wire.sent("POST", "/api/v2/downloads").isEmpty)
        #expect(DownloadEnqueueError.notAllowed.errorDescription == DownloadFailure.notAllowed.message)
    }

    // MARK: File and reports

    @Test func fileRequestWaitsForTheGateAndCarriesTheProfile() throws {
        let gate = RouteGate(isEnforced: true)
        gate.reset()
        let lan = "http://192.168.178.30:8080"
        let (backend, _) = silo(Self.recorded(), gate: gate, base: lan)
        let downloads = SiloDownloadBackend(silo: backend, userID: Self.profileA)
        #expect(downloads.fileRequest(id: Self.downloadID) == nil)
        #expect(downloads.baseURL == nil)

        gate.record(URL(string: lan)!, identity: .matches, epoch: gate.epoch)
        let request = try #require(downloads.fileRequest(id: Self.downloadID))
        #expect(request.url?.absoluteString == "\(lan)/api/v2/downloads/\(Self.downloadID)/file")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer access")
        #expect(request.value(forHTTPHeaderField: "X-Profile-Id") == Self.profileA)
        #expect(request.value(forHTTPHeaderField: "X-Silo-Device-Id") == "device-1")

        // Another profile is active now: this download's request is not built under its headers.
        backend.client.profileID = Self.profileB
        #expect(downloads.fileRequest(id: Self.downloadID) == nil)
    }

    @Test func reportsCarryTheRevision() async throws {
        let (backend, _, wire) = downloads(Self.recorded())
        let at = Date(timeIntervalSince1970: 1_780_000_000)
        await backend.report(.finished, ref: ServerDownloadRef(id: Self.downloadID, revision: 3), at: at)
        let body = try Self.json(wire.sent("PATCH", "/api/v2/downloads/\(Self.downloadID)").first?.body)
        #expect(body["status"] as? String == "completed")
        #expect(body["revision"] as? Int == 3)
        #expect(body["updated_at"] as? String == "2026-05-28T20:26:40.000Z")
    }

    // MARK: Package

    @Test func anOriginalKeepsTheCatalogVersion() async throws {
        let (backend, _, _) = downloads(Self.recorded())
        let base = try #require(movie().versions?.first)
        let package = try await backend.package(id: Self.downloadID, base: base)
        // The recorded manifest lists no subtitles: the external track has no local file, so it goes.
        #expect(package.source.container == "mkv")
        #expect(package.source.tracks?.map(\.index) == [0, 1, 3])
        #expect(package.sidecars.isEmpty)
        #expect(package.artwork.isEmpty)
        #expect(package.fileSize == 13_373_090)
    }

    @Test func aTranscodeIsDescribedByTheServersManifest() async throws {
        let (backend, _, _) = downloads(Self.recorded { method, path, _ in
            method == "GET" && path == "/api/v2/downloads/\(Self.downloadID)/manifest"
                ? (200, Self.fixture("download-manifest-transcode")) : nil
        })
        let package = try await backend.package(id: Self.downloadID, base: try #require(movie().versions?.first))
        let source = package.source
        #expect(source.id == "1")
        #expect(source.container == "mp4")
        let audio = (source.tracks ?? []).filter { $0.kind == .audio }
        #expect(audio.map(\.language) == ["en", "de"])
        #expect(audio.first?.isDefault == true)
        // Text sidecars only; the PGS track is not fetched.
        #expect(package.sidecars.map(\.path) == ["downloads/dl_01HPREP/subtitles/external:0",
                                                 "downloads/dl_01HPREP/subtitles/embedded:1"])
        #expect(package.sidecars.map(\.fileExtension) == ["srt", "ass"])
        #expect(package.sidecars.map(\.track.isForced) == [false, true])
        let sidecarIndices = Set(package.sidecars.map(\.track.index))
        #expect(sidecarIndices.isSubset(of: Set((source.tracks ?? []).map(\.index))))
        #expect(package.artwork[.poster] == "downloads/dl_01HPREP/artwork/poster")
        #expect(package.artwork[.backdrop] == "downloads/dl_01HPREP/artwork/backdrop")
    }

    // MARK: Manager

    /// A clock a test moves by hand.
    final class TestClock {
        var now = Date(timeIntervalSince1970: 1_780_000_000)
    }

    private func makeManager(_ backend: any DownloadBackend, store existing: DownloadStore? = nil,
                             poll: DownloadManager.PreparationPolicy = .init(interval: .milliseconds(5), cap: .seconds(60)),
                             clock: TestClock? = nil)
        -> (DownloadManager, DownloadStore, FakeDownloadTransport) {
        let store = existing ?? {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("SD-\(UUID().uuidString)")
            let store = DownloadStore(paths: DownloadPaths(root: root))
            store.activate(ProfileKey(serverID: "s", userID: Self.profileA))
            return store
        }()
        let transport = FakeDownloadTransport()
        let now: () -> Date = clock.map { clock in { clock.now } } ?? Date.init
        return (DownloadManager(store: store, backend: backend, transport: transport, preparationPolicy: poll, now: now),
                store, transport)
    }

    /// A transcode the server prepares first: preparing on the POST and on the first poll, ready on the second.
    nonisolated static func preparing(readyOnListAttempt ready: Int = 2) -> @Sendable (String, String, Int) -> (Int, String)? {
        recorded { method, path, attempt in
            switch (method, path) {
            case ("POST", "/api/v2/downloads"): return (202, created(entry(status: "preparing", delivery: "transcode")))
            case ("GET", "/api/v2/downloads"):
                return (200, listed(entry(status: attempt >= ready ? "ready" : "preparing", delivery: "transcode")))
            case ("GET", "/api/v2/downloads/\(downloadID)/manifest"): return (200, fixture("download-manifest-transcode"))
            case ("GET", "/api/v2/downloads/dl_01HPREP/subtitles/external:0"): return (200, "1\n00:00:01,000 --> 00:00:02,000\nHi\n")
            case ("GET", "/api/v2/downloads/dl_01HPREP/subtitles/embedded:1"): return (200, "[Script Info]\n")
            case ("GET", "/api/v2/downloads/dl_01HPREP/artwork/poster"): return (200, "poster")
            case ("GET", "/api/v2/downloads/dl_01HPREP/artwork/backdrop"): return (200, "backdrop")
            default: return nil
            }
        }
    }

    @Test func theServerIDIsStoredBeforeTheFileIsReady() async throws {
        let (backend, _, wire) = downloads(Self.preparing(readyOnListAttempt: 1000))
        let (manager, store, transport) = makeManager(backend, poll: .init(interval: .seconds(60), cap: .seconds(600)))
        try await manager.enqueue(item: movie(), quality: .mbps4)
        let manifest = try #require(store.item(Self.movieID)?.manifest)
        #expect(manifest.state == .preparing)
        #expect(manifest.serverDownload?.id == Self.downloadID)
        #expect(manifest.serverDownload?.preparingSince != nil)
        #expect(transport.started.isEmpty)
        #expect(try Self.json(wire.sent("POST", "/api/v2/downloads").first?.body)["quality"] as? String == "original")
        #expect(DownloadButtonState.from(store.item(Self.movieID), liveProgress: nil) == .preparing)
        await manager.cancel(itemID: Self.movieID)
        await waitUntil { !wire.sent("DELETE", "/api/v2/downloads/\(Self.downloadID)").isEmpty }
        #expect(wire.sent("DELETE", "/api/v2/downloads/\(Self.downloadID)").count == 1)
    }

    @Test func aReadyPreparationQueuesTheFileAndRewritesTheSnapshotOnce() async throws {
        let (backend, _, wire) = downloads(Self.preparing())
        let (manager, store, transport) = makeManager(backend)
        try await manager.enqueue(item: movie(), quality: .original)
        await manager.waitForPreparations()

        let item = try #require(store.item(Self.movieID))
        #expect(item.manifest.state == .downloading)
        #expect(item.manifest.serverDownload?.packaged == true)
        #expect(item.manifest.serverDownload?.preparingSince == nil)
        #expect(item.snapshot.source.container == "mp4")
        #expect(item.manifest.subtitleFiles.count == 2)
        #expect(item.artworkURL(.poster) != nil)
        let started = try #require(transport.started.first)
        #expect(started.request.url?.path == "/api/v2/downloads/\(Self.downloadID)/file")
        #expect(started.tag.fileExtension == "mp4")
        // Read from disk, as a relaunch would.
        let reread = DownloadStore(paths: store.paths)
        reread.activate(store.activeProfile)
        #expect(reread.item(Self.movieID)?.snapshot.source.container == "mp4")
        #expect(reread.item(Self.movieID)?.snapshot.version == DownloadSnapshot.currentVersion)
        #expect(wire.sent("GET", "/api/v2/downloads/\(Self.downloadID)/manifest").count == 1)
        #expect(wire.sent("POST", "/api/v2/downloads").count == 1)
        await waitUntil { !wire.sent("PATCH", "/api/v2/downloads/\(Self.downloadID)").isEmpty }
        let patch = try Self.json(wire.sent("PATCH", "/api/v2/downloads/\(Self.downloadID)").first?.body)
        #expect(patch["status"] as? String == "downloading")
    }

    @Test func aRelaunchPollsTheStoredEntryWithoutPostingAgain() async throws {
        let (backend, _, wire) = downloads(Self.preparing(readyOnListAttempt: 3))
        let (first, store, _) = makeManager(backend, poll: .init(interval: .seconds(60), cap: .seconds(600)))
        try await first.enqueue(item: movie(), quality: .original)
        #expect(store.item(Self.movieID)?.manifest.state == .preparing)
        // The first process asked once and sleeps for a minute; it does not take part below.
        await waitUntil { wire.sent("GET", "/api/v2/downloads").count == 1 }

        // A new process: the same files, a manager that knows nothing of the first.
        let relaunched = DownloadStore(paths: store.paths)
        relaunched.activate(store.activeProfile)
        let (second, _, transport) = makeManager(backend, store: relaunched)
        await second.reattach()
        await second.waitForPreparations()
        #expect(relaunched.item(Self.movieID)?.manifest.state == .downloading)
        #expect(transport.started.count == 1)
        #expect(wire.sent("POST", "/api/v2/downloads").count == 1)
    }

    @Test func expiredPreparationPreparesAgain() async throws {
        let prepared = Self.entry(status: "preparing", delivery: "transcode")
        let (backend, _, wire) = downloads(Self.recorded { method, path, attempt in
            switch (method, path) {
            case ("POST", "/api/v2/downloads/\(Self.downloadID)/prepare"): return (200, prepared)
            case ("GET", "/api/v2/downloads"):
                // The create answered ready; after the prepare-again the first poll is still preparing.
                return (200, Self.listed(Self.entry(status: attempt == 1 ? "preparing" : "ready", delivery: "transcode")))
            default: return nil
            }
        })
        let (manager, store, transport) = makeManager(backend)
        try await manager.enqueue(item: movie(), quality: .original)
        await manager.waitForPreparations()
        let tag = try #require(transport.started.first?.tag)
        #expect(store.item(Self.movieID)?.manifest.state == .downloading)

        await manager.handle(event: .finished(tag, status: 409, movedTo: nil))
        #expect(wire.sent("POST", "/api/v2/downloads/\(Self.downloadID)/prepare").count == 1)
        await manager.waitForPreparations()
        #expect(store.item(Self.movieID)?.manifest.state == .downloading)
        #expect(store.item(Self.movieID)?.manifest.failure == nil)
        #expect(transport.started.count == 2)
        // The package is not fetched again for the second preparation.
        #expect(wire.sent("GET", "/api/v2/downloads/\(Self.downloadID)/manifest").count == 1)
        #expect(wire.sent("POST", "/api/v2/downloads").count == 1)
    }

    @Test func aPreparationPastTheCapFails() async throws {
        let (backend, _, _) = downloads(Self.preparing(readyOnListAttempt: 1000))
        let (manager, store, transport) = makeManager(backend, poll: .init(interval: .milliseconds(5), cap: .milliseconds(30)))
        try await manager.enqueue(item: movie(), quality: .original)
        await manager.waitForPreparations()
        #expect(store.item(Self.movieID)?.manifest.state == .failed)
        #expect(store.item(Self.movieID)?.manifest.failure == .server)
        #expect(transport.started.isEmpty)
    }

    @Test func aFailedPreparationShowsFailed() async throws {
        let (backend, _, _) = downloads(Self.recorded { method, path, _ in
            switch (method, path) {
            case ("POST", "/api/v2/downloads"): return (202, Self.created(Self.entry(status: "preparing")))
            case ("GET", "/api/v2/downloads"): return (200, Self.listed(Self.entry(status: "failed")))
            default: return nil
            }
        })
        let (manager, store, _) = makeManager(backend)
        try await manager.enqueue(item: movie(), quality: .original)
        await manager.waitForPreparations()
        #expect(store.item(Self.movieID)?.manifest.state == .failed)
        #expect(store.item(Self.movieID)?.manifest.failure == .server)
    }

    @Test func aFinishedFileReportsCompleted() async throws {
        let (backend, _, wire) = downloads(Self.recorded())
        let (manager, store, transport) = makeManager(backend)
        try await manager.enqueue(item: movie(), quality: .original)
        await manager.waitForPreparations()
        let tag = try #require(transport.started.first?.tag)
        let moved = try #require(store.item(Self.movieID)?.directory).appendingPathComponent("media.mkv")
        try Data(count: 10).write(to: moved)
        await manager.handle(event: .finished(tag, status: 200, movedTo: moved))
        #expect(store.item(Self.movieID)?.manifest.state == .complete)
        await waitUntil {
            wire.sent("PATCH", "/api/v2/downloads/\(Self.downloadID)").contains {
                ((try? JSONSerialization.jsonObject(with: $0.body ?? Data())) as? [String: Any])?["status"] as? String == "completed"
            }
        }
        let bodies = try wire.sent("PATCH", "/api/v2/downloads/\(Self.downloadID)").map { try Self.json($0.body) }
        #expect(bodies.last?["status"] as? String == "completed")
        #expect(bodies.last?["revision"] as? Int == 1)
    }

    // MARK: Fix round 1

    /// I1. The server finished while the app was away for longer than the cap: the entry is read
    /// first, so the file downloads instead of failing on the clock.
    @Test func aRelaunchAfterTheCapStillDownloadsAReadyEntry() async throws {
        let clock = TestClock()
        let (backend, _, wire) = downloads(Self.preparing(readyOnListAttempt: 2))
        let (first, store, _) = makeManager(backend, poll: .init(interval: .seconds(60), cap: .seconds(30 * 60)), clock: clock)
        try await first.enqueue(item: movie(), quality: .original)
        await waitUntil { wire.sent("GET", "/api/v2/downloads").count == 1 }

        clock.now = clock.now.addingTimeInterval(31 * 60)
        let relaunched = DownloadStore(paths: store.paths)
        relaunched.activate(store.activeProfile)
        let (second, _, transport) = makeManager(backend, store: relaunched,
                                                 poll: .init(interval: .milliseconds(5), cap: .seconds(30 * 60)), clock: clock)
        await second.reattach()
        await second.waitForPreparations()
        #expect(relaunched.item(Self.movieID)?.manifest.state == .downloading)
        #expect(relaunched.item(Self.movieID)?.manifest.failure == nil)
        #expect(transport.started.count == 1)
    }

    /// I1. Offline at launch: the item stays preparing and polls on until the server answers.
    @Test func anOfflineLaunchKeepsPreparing() async throws {
        let clock = TestClock()
        // Three dead links, then the server is back with the file ready.
        let (backend, _, wire) = downloads(Self.unreachable({ method, path, attempt in
            method == "GET" && path == "/api/v2/downloads" && attempt <= 3
        }, else: Self.recorded { method, path, _ in
            switch (method, path) {
            case ("POST", "/api/v2/downloads"): return (202, Self.created(Self.entry(status: "preparing")))
            case ("GET", "/api/v2/downloads"): return (200, Self.listed(Self.entry(status: "ready")))
            default: return nil
            }
        }))
        let (manager, store, transport) = makeManager(backend, clock: clock)
        clock.now = clock.now.addingTimeInterval(-40 * 60)
        try await manager.enqueue(item: movie(), quality: .original)
        clock.now = clock.now.addingTimeInterval(40 * 60)
        await manager.waitForPreparations()
        #expect(wire.sent("GET", "/api/v2/downloads").count == 4)
        #expect(store.item(Self.movieID)?.manifest.state == .downloading)
        #expect(store.item(Self.movieID)?.manifest.failure == nil)
        #expect(transport.started.count == 1)
    }

    /// I2. A package read that fails is asked again; the file waits for it.
    @Test func aPackageThatFailsIsAskedAgain() async throws {
        let (backend, _, wire) = downloads(Self.recorded { method, path, attempt in
            method == "GET" && path == "/api/v2/downloads/\(Self.downloadID)/manifest" && attempt <= 2 ? (500, "") : nil
        })
        let (manager, store, transport) = makeManager(backend)
        try await manager.enqueue(item: movie(), quality: .original)
        #expect(store.item(Self.movieID)?.manifest.state == .preparing)
        await manager.waitForPreparations()
        #expect(store.item(Self.movieID)?.manifest.state == .downloading)
        #expect(store.item(Self.movieID)?.manifest.serverDownload?.packaged == true)
        #expect(wire.sent("GET", "/api/v2/downloads/\(Self.downloadID)/manifest").count == 3)
        #expect(transport.started.count == 1)
    }

    /// I2. A package that never comes fails at the bound, and Retry waits for it again instead of
    /// downloading a file without its tracks and sidecars.
    @Test func anUnpackagedDownloadNeverStarts() async throws {
        let (backend, _, wire) = downloads(Self.recorded { method, path, _ in
            method == "GET" && path == "/api/v2/downloads/\(Self.downloadID)/manifest" ? (500, "") : nil
        })
        let (manager, store, transport) = makeManager(backend)
        try await manager.enqueue(item: movie(), quality: .original)
        await manager.waitForPreparations()
        #expect(store.item(Self.movieID)?.manifest.state == .failed)
        #expect(wire.sent("GET", "/api/v2/downloads/\(Self.downloadID)/manifest").count == 1 + DownloadManager.packageAttempts)
        #expect(store.item(Self.movieID)?.manifest.serverDownload?.packaged != true)

        manager.retry(itemID: Self.movieID)
        #expect(store.item(Self.movieID)?.manifest.state == .preparing)
        await manager.waitForPreparations()
        #expect(transport.started.isEmpty)
    }

    /// I3. The token went stale while the app was away: the file request goes out after a refresh.
    @Test func aStaleTokenIsRefreshedBeforeTheFile() async throws {
        let tokens = #"{"access_token":"fresh","refresh_token":"r2","expires_in":28800}"#
        let stale = #"{"type":"https://siloserver.org/docs/api/v2/problems/token_refresh_required","status":401}"#
        let (silo, wire) = silo(Self.recorded { method, path, attempt in
            switch (method, path) {
            // The enqueue's read passes; the start's read meets the expired token once.
            case ("GET", "/api/v2/capabilities/downloads") where attempt == 2: return (401, stale)
            case ("POST", "/api/v2/auth/refresh"): return (200, tokens)
            default: return nil
            }
        })
        silo.client.refreshToken = "r1"
        let (manager, _, transport) = makeManager(SiloDownloadBackend(silo: silo, userID: Self.profileA))
        try await manager.enqueue(item: movie(), quality: .original)
        await manager.waitForPreparations()
        #expect(wire.sent("POST", "/api/v2/auth/refresh").count == 1)
        #expect(transport.started.first?.request.value(forHTTPHeaderField: "Authorization") == "Bearer fresh")
    }

    /// I3. A 401 on the file restarts it once with a fresh request; a second one fails as unauthorized.
    @Test func a401OnTheFileRestartsOnce() async throws {
        let (backend, _, _) = downloads(Self.recorded())
        let (manager, store, transport) = makeManager(backend)
        try await manager.enqueue(item: movie(), quality: .original)
        await manager.waitForPreparations()
        let tag = try #require(transport.started.first?.tag)

        await manager.handle(event: .finished(tag, status: 401, movedTo: nil))
        await manager.waitForPreparations()
        #expect(transport.started.count == 2)
        #expect(transport.started[1].resumeData == nil)
        #expect(store.item(Self.movieID)?.manifest.state == .downloading)

        await manager.handle(event: .finished(tag, status: 401, movedTo: nil))
        #expect(store.item(Self.movieID)?.manifest.state == .failed)
        #expect(store.item(Self.movieID)?.manifest.failure == .unauthorized)
    }

    /// I4. A Silo transfer paused at one address does not replay its resume data at another.
    @Test func siloResumeDataStaysOnItsAddress() async throws {
        let (backend, silo, _) = downloads(Self.recorded())
        let (manager, _, transport) = makeManager(backend)
        transport.resumeDataOnCancel = Data("resume".utf8)
        try await manager.enqueue(item: movie(), quality: .original)
        await manager.waitForPreparations()
        await manager.pause(itemID: Self.movieID)
        manager.resume(itemID: Self.movieID)
        await manager.waitForPreparations()
        #expect(transport.started.last?.resumeData == Data("resume".utf8))

        await manager.pause(itemID: Self.movieID)
        silo.client.baseURL = URL(string: "https://silo.elsewhere.example")
        manager.resume(itemID: Self.movieID)
        await manager.waitForPreparations()
        #expect(transport.started.count == 3)
        #expect(transport.started.last?.resumeData == nil)
        #expect(transport.started.last?.request.url?.host == "silo.elsewhere.example")
    }

    /// A finished download, the way a recheck finds it.
    private func completed(_ answer: @escaping @Sendable (String, String, Int) -> (Int, String)?, clock: TestClock)
        async throws -> (DownloadManager, DownloadStore, FakeDownloadTransport, Wire) {
        let (backend, _, wire) = downloads(answer)
        let (manager, store, transport) = makeManager(backend, clock: clock)
        try await manager.enqueue(item: movie(), quality: .original)
        await manager.waitForPreparations()
        let tag = try #require(transport.started.first?.tag)
        let moved = try #require(store.item(Self.movieID)?.directory).appendingPathComponent("media.mkv")
        try Data(count: 10).write(to: moved)
        await manager.handle(event: .finished(tag, status: 200, movedTo: moved))
        #expect(store.item(Self.movieID)?.manifest.state == .complete)
        return (manager, store, transport, wire)
    }

    /// The registry's list after the download finished, with the entry as given.
    nonisolated static func afterCompletion(_ entry: String, capability: String = fixture("download-capability-available"))
        -> @Sendable (String, String, Int) -> (Int, String)? {
        recorded { method, path, attempt in
            switch (method, path) {
            case ("GET", "/api/v2/downloads"): return (200, listed(entry))
            case ("GET", "/api/v2/capabilities/downloads"): return (200, capability)
            default: return nil
            }
        }
    }

    /// I5. A revoked entry on a server that asks for it: the copy goes and a DELETE confirms it.
    @Test func aRevokedDownloadIsRemovedWhenTheServerAsks() async throws {
        let clock = TestClock()
        let (manager, store, _, wire) = try await completed(Self.afterCompletion(Self.entry(status: "revoked")), clock: clock)
        await manager.recheckServerDownloads()
        #expect(store.item(Self.movieID) == nil)
        #expect(wire.sent("DELETE", "/api/v2/downloads/\(Self.downloadID)").count == 1)
    }

    /// I5. Without `revoked_removes_local` the copy keeps playing and the row says it was withdrawn.
    @Test func aRevokedDownloadKeepsPlayingWithoutTheFlag() async throws {
        let clock = TestClock()
        let keeps = Self.fixture("download-capability-available")
            .replacingOccurrences(of: #""revoked_removes_local": true"#, with: #""revoked_removes_local": false"#)
        let (manager, store, _, wire) = try await completed(Self.afterCompletion(Self.entry(status: "revoked"), capability: keeps),
                                                            clock: clock)
        await manager.recheckServerDownloads()
        #expect(store.item(Self.movieID)?.manifest.state == .complete)
        #expect(store.item(Self.movieID)?.manifest.serverDownload?.revoked == true)
        #expect(store.completedItem(Self.movieID) != nil)
        #expect(wire.sent("DELETE", "/api/v2/downloads/\(Self.downloadID)").isEmpty)
    }

    /// I5. Once a day per entry.
    @Test func aFinishedDownloadIsCheckedOnceADay() async throws {
        let clock = TestClock()
        let (manager, _, _, wire) = try await completed(Self.afterCompletion(Self.entry(status: "completed")), clock: clock)
        let before = wire.sent("GET", "/api/v2/downloads").count
        await manager.recheckServerDownloads()
        await manager.recheckServerDownloads()
        #expect(wire.sent("GET", "/api/v2/downloads").count == before + 1)
        clock.now = clock.now.addingTimeInterval(25 * 60 * 60)
        await manager.recheckServerDownloads()
        #expect(wire.sent("GET", "/api/v2/downloads").count == before + 2)
    }

    /// M4. A new revision downloads beside the old file and replaces it with its package once it is in.
    @Test func aNewRevisionReplacesTheFile() async throws {
        let clock = TestClock()
        let (manager, store, transport, wire) = try await completed(
            Self.afterCompletion(Self.entry(status: "ready", revision: 2)), clock: clock)
        await manager.recheckServerDownloads()
        await manager.waitForPreparations()
        #expect(transport.started.count == 2)
        #expect(store.item(Self.movieID)?.manifest.state == .complete)
        #expect(store.item(Self.movieID)?.manifest.serverDownload?.pendingRevision == 2)
        #expect(store.completedItem(Self.movieID) != nil)

        let tag = try #require(transport.started.last?.tag)
        #expect(tag.fileExtension == DownloadManager.replacementExtension)
        let moved = try #require(store.item(Self.movieID)?.directory).appendingPathComponent("media.\(tag.fileExtension)")
        try Data(count: 20).write(to: moved)
        await manager.handle(event: .finished(tag, status: 200, movedTo: moved))
        let manifest = try #require(store.item(Self.movieID)?.manifest)
        #expect(manifest.state == .complete)
        #expect(manifest.mediaFileName == "media.mkv")
        #expect(!FileManager.default.fileExists(atPath: moved.path))
        #expect(manifest.serverDownload?.revision == 2)
        #expect(manifest.serverDownload?.pendingRevision == nil)
        #expect(manifest.receivedBytes == 20)
        #expect(wire.sent("GET", "/api/v2/downloads/\(Self.downloadID)/manifest").count == 2)
        await waitUntil {
            wire.sent("PATCH", "/api/v2/downloads/\(Self.downloadID)").contains {
                ((try? JSONSerialization.jsonObject(with: $0.body ?? Data())) as? [String: Any])?["revision"] as? Int == 2
            }
        }
        #expect(wire.sent("PATCH", "/api/v2/downloads/\(Self.downloadID)").contains {
            ((try? JSONSerialization.jsonObject(with: $0.body ?? Data())) as? [String: Any])?["revision"] as? Int == 2
        })
    }

    // MARK: Fix round 2

    /// N-I1. Rechecks during a running replacement start it once.
    @Test func twoRechecksStartOneReplacement() async throws {
        let clock = TestClock()
        let (manager, _, transport, _) = try await completed(
            Self.afterCompletion(Self.entry(status: "ready", revision: 2)), clock: clock)
        await manager.recheckServerDownloads()
        await manager.waitForPreparations()
        await manager.recheckServerDownloads()
        await manager.waitForPreparations()
        #expect(transport.started.count == 2)
        #expect(transport.started.last?.tag.fileExtension == DownloadManager.replacementExtension)
    }

    /// N-I1. After a relaunch the manager knows nothing of the replacement, the session still does.
    @Test func aRelaunchDoesNotRestartARunningReplacement() async throws {
        let clock = TestClock()
        let (manager, first, transport, _) = try await completed(
            Self.afterCompletion(Self.entry(status: "ready", revision: 2)), clock: clock)
        await manager.recheckServerDownloads()
        await manager.waitForPreparations()
        let running = try #require(transport.started.last?.tag)
        #expect(transport.live[running] != nil)
        // The same live task, as the background session would report it to a fresh manager.
        let (backend, _, _) = downloads(Self.afterCompletion(Self.entry(status: "ready", revision: 2)))
        let store = DownloadStore(paths: first.paths)
        store.activate(ProfileKey(serverID: "s", userID: Self.profileA))
        let fresh = DownloadManager(store: store, backend: backend, transport: transport, now: { clock.now })
        await fresh.recheckServerDownloads()
        await fresh.waitForPreparations()
        #expect(transport.started.count == 2)
    }

    /// N-M1 and the extension. Without the new package the old revision, file and package stay; the
    /// next recheck asks for the package only, then the file moves in under the package's container.
    @Test func aReplacementWaitsForItsPackage() async throws {
        let clock = TestClock()
        let (manager, store, transport, wire) = try await completed(Self.recorded { method, path, attempt in
            switch (method, path) {
            case ("GET", "/api/v2/downloads"): return (200, Self.listed(Self.entry(status: "ready", revision: 2, delivery: "transcode")))
            case ("GET", "/api/v2/downloads/\(Self.downloadID)/manifest"):
                // The enqueue's package, a failed read, then the new revision's (an mp4 transcode).
                if attempt == 2 { return (500, "") }
                if attempt >= 3 { return (200, Self.fixture("download-manifest-transcode")) }
                return nil
            default: return nil
            }
        }, clock: clock)
        await manager.recheckServerDownloads()
        await manager.waitForPreparations()
        let tag = try #require(transport.started.last?.tag)
        let directory = try #require(store.item(Self.movieID)?.directory)
        let staged = directory.appendingPathComponent("media.\(tag.fileExtension)")
        try Data(count: 20).write(to: staged)
        await manager.handle(event: .finished(tag, status: 200, movedTo: staged))

        var manifest = try #require(store.item(Self.movieID)?.manifest)
        #expect(manifest.serverDownload?.revision == 1)
        #expect(manifest.serverDownload?.pendingRevision == 2)
        #expect(manifest.mediaFileName == "media.mkv")
        #expect(store.item(Self.movieID)?.snapshot.source.container == "mkv")
        #expect(FileManager.default.fileExists(atPath: staged.path))
        #expect(store.completedItem(Self.movieID) != nil)

        await manager.recheckServerDownloads()
        await manager.waitForPreparations()
        #expect(transport.started.count == 2)
        manifest = try #require(store.item(Self.movieID)?.manifest)
        #expect(manifest.serverDownload?.revision == 2)
        #expect(manifest.serverDownload?.pendingRevision == nil)
        #expect(manifest.mediaFileName == "media.mp4")
        #expect(store.item(Self.movieID)?.snapshot.source.container == "mp4")
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("media.mkv").path))
        #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent("media.mp4").path))
        #expect(wire.sent("GET", "/api/v2/downloads/\(Self.downloadID)/manifest").count == 3)
    }

    /// The first download of a prepared file is named after the package's container.
    @Test func aPreparedFileIsNamedAfterItsContainer() {
        #expect(DownloadManager.fileExtension(container: "mp4", route: .original) == "mp4")
        #expect(DownloadManager.fileExtension(container: "matroska,webm", route: .original) == "mkv")
        #expect(DownloadManager.fileExtension(container: nil, route: .original) == "mkv")
        #expect(DownloadManager.fileExtension(container: "mkv", route: .transcode) == "mp4")
    }

    /// Offline backoff: 5 s doubling to a five minute ceiling, the interval again once the server answers.
    @Test func pollBackoffDoublesToTheCeiling() {
        let policy = DownloadManager.PreparationPolicy.standard
        #expect((0...8).map { policy.delay(afterFailures: $0) } ==
                [.seconds(5), .seconds(10), .seconds(20), .seconds(40), .seconds(80), .seconds(160),
                 .seconds(300), .seconds(300), .seconds(300)])
        #expect(policy.delay(afterFailures: 1000) == .seconds(300))
    }

    /// A network path change wakes a poll waiting out its backoff.
    @Test func aPathChangeWakesABackedOffPoll() async throws {
        let (backend, _, wire) = downloads(Self.unreachable({ method, path, attempt in
            method == "GET" && path == "/api/v2/downloads" && attempt == 1
        }, else: Self.recorded { method, path, _ in
            switch (method, path) {
            case ("POST", "/api/v2/downloads"): return (202, Self.created(Self.entry(status: "preparing")))
            case ("GET", "/api/v2/downloads"): return (200, Self.listed(Self.entry(status: "ready")))
            default: return nil
            }
        }))
        let (manager, store, transport) = makeManager(backend, poll: .init(interval: .seconds(30), cap: .seconds(3600)))
        try await manager.enqueue(item: movie(), quality: .original)
        await waitUntil { manager.backedOffPolls.contains(Self.movieID) }
        #expect(manager.backedOffPolls.contains(Self.movieID))
        #expect(wire.sent("GET", "/api/v2/downloads").count == 1)

        manager.networkPathChanged()
        await manager.waitForPreparations()
        #expect(store.item(Self.movieID)?.manifest.state == .downloading)
        #expect(transport.started.count == 1)
    }

    /// M3. Remove deletes the copy at once; the server hears about it in the background.
    @Test func removeDoesNotWaitForTheServer() async throws {
        let clock = TestClock()
        let (manager, store, _, wire) = try await completed(Self.recorded(), clock: clock)
        await manager.cancel(itemID: Self.movieID)
        // Gone here before the request has even gone out.
        #expect(store.item(Self.movieID) == nil)
        #expect(wire.sent("DELETE", "/api/v2/downloads/\(Self.downloadID)").isEmpty)
        await waitUntil { wire.sent("DELETE", "/api/v2/downloads/\(Self.downloadID)").count == 1 }
        #expect(wire.sent("DELETE", "/api/v2/downloads/\(Self.downloadID)").count == 1)
    }

    // MARK: Offline progress

    @Test func offlineProgressSendsMilliseconds() async throws {
        let (backend, wire) = silo(Self.recorded())
        // Synced as the download's profile, whatever the client is on.
        let progress = SiloOfflineProgress(client: backend.client, profile: SiloProfileBinding(id: Self.profileB, token: "pin-b"))
        try await progress.updateUserData(itemID: Self.movieID, userID: Self.profileB, position: .milliseconds(30_500),
                                          played: false, lastPlayed: Date(timeIntervalSince1970: 1_780_000_000),
                                          runtime: .seconds(90))
        let sent = try #require(wire.sent("POST", "/api/v2/sync/progress").first)
        #expect(sent.headers["X-Profile-Id"] == Self.profileB)
        #expect(sent.headers["X-Profile-Token"] == "pin-b")
        let item = try #require((try Self.json(sent.body)["items"] as? [[String: Any]])?.first)
        #expect(item["media_item_id"] as? String == Self.movieID)
        #expect(item["position_ms"] as? Int == 30_500)
        #expect(item["duration_ms"] as? Int == 90_000)
        #expect(item["updated_at"] as? String == "2026-05-28T20:26:40.000Z")

        // Played offline: the whole runtime, so Silo's watched threshold latches it.
        try await progress.updateUserData(itemID: Self.movieID, userID: Self.profileB, position: .zero, played: true,
                                          lastPlayed: .now, runtime: .seconds(90))
        let played = try #require((try Self.json(wire.sent("POST", "/api/v2/sync/progress").last?.body)["items"] as? [[String: Any]])?.first)
        #expect(played["position_ms"] as? Int == 90_000)
    }

    @Test func aFailedProgressItemThrows() async throws {
        let failure = #"{"items":[{"index":0,"media_item_id":"x","status":"failure","failure":{"code":"not_found"}}],"summary":{"total":1,"succeeded":0,"failed":1}}"#
        let (backend, _) = silo(Self.recorded { _, path, _ in path == "/api/v2/sync/progress" ? (200, failure) : nil })
        let progress = SiloOfflineProgress(client: backend.client, profile: SiloProfileBinding(id: Self.profileA, token: nil))
        await #expect(throws: (any Error).self) {
            try await progress.updateUserData(itemID: "x", userID: Self.profileA, position: .seconds(1), played: false,
                                              lastPlayed: .now, runtime: nil)
        }
    }

    @Test func serverProgressIsReadAsTheDownloadsProfile() async throws {
        let (backend, wire) = silo(Self.recorded())
        let progress = SiloOfflineProgress(client: backend.client, profile: SiloProfileBinding(id: Self.profileB, token: nil))
        let data = try await progress.userData(itemID: Self.movieID, userID: Self.profileB)
        #expect(wire.sent("GET", "/api/v2/watch/\(Self.movieID)").first?.headers["X-Profile-Id"] == Self.profileB)
        #expect(data.lastPlayedDate == nil)
        #expect(!progress.readsLastPlayed)
    }

    /// Silo's progress read carries no stamp: a local play newer than the last sync is pushed, else
    /// the server's state is taken.
    @Test func withoutAServerStampTheLastSyncDecides() {
        var local = DownloadLocalProgress()
        #expect(DownloadProgressSync.decideWithoutServerStamp(local: local) == .adopt)
        local.lastPlayed = Date(timeIntervalSince1970: 100)
        #expect(DownloadProgressSync.decideWithoutServerStamp(local: local) == .push)
        local.lastSyncedAt = Date(timeIntervalSince1970: 200)
        #expect(DownloadProgressSync.decideWithoutServerStamp(local: local) == .adopt)
        local.lastPlayed = Date(timeIntervalSince1970: 300)
        #expect(DownloadProgressSync.decideWithoutServerStamp(local: local) == .push)
    }

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }
}
