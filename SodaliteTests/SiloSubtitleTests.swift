import Foundation
import Testing
@testable import Sodalite

/// Subtitle search, download and delete on Silo, and its theme songs. The test Silo has every
/// subtitle provider disabled and no theme in its library, so the answers here are written from the
/// contract (`subtitles-api.md`, `ThemePlayback`), not recorded.
@Suite("Silo subtitles and themes", .serialized)
@MainActor
struct SiloSubtitleTests {
    typealias Wire = SiloPlaybackTests.Wire

    nonisolated private static let problem404 = #"{"type":"https://siloserver.org/docs/api/v2/problems/not_found","status":404}"#

    nonisolated private static let results = """
    {"results":[
      {"id":"os/991","provider":"opensubtitles","language":"en","release_name":"Movie.2020.1080p","format":"srt",
       "score":8.5,"downloads":1200,"hearing_impaired":true,"upload_date":"2024-01-02T03:04:05.000Z"},
      {"id":"sd-7","provider":"subdl","language":"en-GB","release_name":"Movie.2020.WEB","format":"srt",
       "score":6,"downloads":3,"hearing_impaired":false}
    ],"warnings":["subsource unreachable"]}
    """

    nonisolated private static let stored = """
    {"subtitle":{"id":"77","media_file_id":"1","provider":"opensubtitles","language":"en","format":"srt",
     "release_name":"Movie.2020.1080p","score":8.5,"hearing_impaired":true,"created_at":"2026-11-30T10:00:00.000Z",
     "timing":{"offset_ms":0}}}
    """

    /// The recorded direct start with a stored subtitle added to the plan's inventory, the way a
    /// session opened after a download lists it.
    nonisolated private static func startWithStoredSubtitle() -> String {
        func row(_ id: Int, ordinal: Int) -> String {
            """
            ,{"track_id":"file:1:subtitle:\(ordinal)","combined_index":\(ordinal),"source":"downloaded","codec":"srt",
              "language":"en","forced":false,"default":false,"hearing_impaired":false,"delivery":"sidecar",
              "url":"/api/v2/stream/\(SiloPlaybackTests.sessionID)/subtitles/\(ordinal).vtt?stored_subtitle_id=\(id)",
              "stored_subtitle_id":\(id)}
            """
        }
        let plain = SiloPlaybackTests.fixture("playback-start-direct")
        let marker = #""container_track_id": "4"\#n        }"#
        precondition(plain.contains(marker))
        return plain.replacingOccurrences(of: marker, with: marker + row(77, ordinal: 1) + row(78, ordinal: 2))
    }

    private func backend(_ answer: @escaping @Sendable (String, String, Int) -> (Int, String)?)
        -> (SiloBackend, SiloPlaybackService, Wire) {
        let wire = Wire(answer)
        let client = SiloClient(httpClient: wire, deviceID: "device-1")
        client.baseURL = URL(string: "https://silo.example.com")!
        client.accessToken = "access"
        client.profileID = SiloPlaybackTests.profileA
        let backend = SiloBackend(client: client, serverID: "s")
        return (backend, try! #require(backend.playback as? SiloPlaybackService), wire)
    }

    private func answers(extra: @escaping @Sendable (String, String, Int) -> (Int, String)? = { _, _, _ in nil })
        -> @Sendable (String, String, Int) -> (Int, String)? {
        let recorded = SiloPlaybackTests.recorded()
        return { method, path, attempt in
            if let found = extra(method, path, attempt) { return found }
            switch (method, path) {
            case ("POST", "/api/v2/subtitles/search"): return (200, Self.results)
            case ("POST", "/api/v2/subtitles/download"): return (200, Self.stored)
            default: return recorded(method, path, attempt)
            }
        }
    }

    private func candidate() async throws -> RemoteSubtitleCandidate {
        let (_, playback, _) = backend(answers())
        return try #require(try await playback.searchRemoteSubtitles(itemID: SiloPlaybackTests.movieID,
                                                                     versionID: "1", language: "eng").first)
    }

    // MARK: Search

    @Test func searchSendsBcp47() async throws {
        let (_, playback, wire) = backend(answers())
        let found = try await playback.searchRemoteSubtitles(itemID: SiloPlaybackTests.movieID, versionID: "1",
                                                             language: "eng")
        let sent = try #require(wire.sent("POST", "/api/v2/subtitles/search").first)
        #expect(sent.json["media_file_id"] as? String == "1")
        #expect(sent.json["languages"] as? [String] == ["en"])
        #expect(sent.headers["X-Profile-Id"] == SiloPlaybackTests.profileA)

        #expect(found.map(\.id) == ["os/991", "sd-7"])
        #expect(found.first?.provider == "opensubtitles")
        #expect(found.first?.name == "Movie.2020.1080p")
        #expect(found.first?.downloads == 1200)
        #expect(found.first?.language == "eng")
        #expect(found.last?.language == "eng", "a regional tag shows by its language")
    }

    @Test func languageCodesMapToBcp47() {
        for (iso, tag) in [("eng", "en"), ("deu", "de"), ("fra", "fr"), ("jpn", "ja"), ("spa", "es")] {
            #expect(SiloSubtitleEncoding.bcp47(fromISO639_2: iso) == tag, "\(iso)")
        }
        // A code Foundation cannot shorten goes out as it is, which Silo reads as an alias.
        #expect(SiloSubtitleEncoding.bcp47(fromISO639_2: "zzz") == "zzz")
        #expect(SiloSubtitleEncoding.bcp47(fromISO639_2: "pt-BR") == "pt-br")
    }

    @Test func disabledProvidersAnswerEmpty() async throws {
        let (_, playback, _) = backend(answers(extra: { m, p, _ in
            (m, p) == ("POST", "/api/v2/subtitles/search") ? (200, #"{"results":[],"warnings":[]}"#) : nil
        }))
        let found = try await playback.searchRemoteSubtitles(itemID: SiloPlaybackTests.movieID, versionID: "1",
                                                             language: "eng")
        #expect(found.isEmpty)
    }

    // MARK: Download

    @Test func downloadSendsWholeResult() async throws {
        let (_, playback, wire) = backend(answers())
        let found = try await playback.searchRemoteSubtitles(itemID: SiloPlaybackTests.movieID, versionID: "1",
                                                             language: "eng")
        let track = try #require(try await playback.downloadRemoteSubtitle(
            itemID: SiloPlaybackTests.movieID, versionID: "1", candidate: found[0]))
        #expect(track.index == SiloStoredSubtitleIndex.base + 77)
        #expect(track.language == "en" && track.isExternal == true)
        let body = try #require(wire.sent("POST", "/api/v2/subtitles/download").first).json
        #expect(body["media_file_id"] as? String == "1")
        #expect(body["provider"] as? String == "opensubtitles")
        #expect(body["subtitle_id"] as? String == "os/991")
        #expect(body["language"] as? String == "en")
        #expect(body["release_name"] as? String == "Movie.2020.1080p")
        #expect(body["score"] as? Double == 8.5)
        #expect(body["hearing_impaired"] as? Bool == true)
        #expect(Set(body.keys) == ["media_file_id", "provider", "subtitle_id", "language", "release_name", "score",
                                   "hearing_impaired"])

        // The regional tag goes back exactly as the search returned it.
        _ = try await playback.downloadRemoteSubtitle(itemID: SiloPlaybackTests.movieID, versionID: "1",
                                                      candidate: found[1])
        #expect(try #require(wire.sent("POST", "/api/v2/subtitles/download").last).json["language"] as? String == "en-GB")
    }

    @Test func downloadWithoutAPayloadIsUnsupported() async throws {
        let (_, playback, wire) = backend(answers())
        let bare = RemoteSubtitleCandidate(id: "x", provider: nil, name: nil, format: nil, language: nil,
                                           downloads: nil, isHashMatch: false, comment: nil)
        await #expect(throws: BackendFeatureUnavailable.self) {
            _ = try await playback.downloadRemoteSubtitle(itemID: SiloPlaybackTests.movieID, versionID: "1", candidate: bare)
        }
        #expect(wire.sent("POST", "/api/v2/subtitles/download").isEmpty)
    }

    /// The running session's plan does not list a downloaded file. The player reopens (the flag asks
    /// it to, with no poll), and each stored track then resolves from the new plan by its own id, so
    /// two of one language and codec stay apart.
    @Test func downloadTriggersFreshPlan() async throws {
        #expect(backend(answers()).1.subtitleDownloadNeedsNewSession)

        let (_, firstPlayback, _) = backend(SiloPlaybackTests.recorded())
        let firstSource = try await firstPlayback.offer(PlaybackRequest(
            itemID: SiloPlaybackTests.movieID, userID: SiloPlaybackTests.profileA,
            capabilities: .aetherEngine(), purpose: .stream)).sources[0]
        _ = try await firstPlayback.openRoute(for: firstSource, options: Self.open)
        let second = MediaTrack(index: SiloStoredSubtitleIndex.base + 78, kind: .subtitle, codec: "srt", language: "en",
                                isExternal: true)
        let first = MediaTrack(index: SiloStoredSubtitleIndex.base + 77, kind: .subtitle, codec: "srt", language: "en",
                               isExternal: true)
        #expect(firstPlayback.subtitleURL(itemID: SiloPlaybackTests.movieID, versionID: "1", track: second,
                                          format: "srt") == nil)

        let (playback, wire) = try await openedPlayback(storedAnswers: { _, _, _ in nil })
        #expect(wire.sent("POST", "/api/v2/playback/start").count == 1)
        let url78 = try #require(playback.subtitleURL(itemID: SiloPlaybackTests.movieID, versionID: "1", track: second,
                                                      format: "srt"))
        let url77 = try #require(playback.subtitleURL(itemID: SiloPlaybackTests.movieID, versionID: "1", track: first,
                                                      format: "srt"))
        #expect(url78.query?.contains("stored_subtitle_id=78") == true)
        #expect(url77.query?.contains("stored_subtitle_id=77") == true)
        #expect(url78.query?.contains("st=") == true)
    }

    private static let open = RouteOpenOptions(startPosition: .zero, audioTrack: nil, subtitleTrack: nil, quality: .original)

    /// The menu lists a stored subtitle under an index of its own, from the file's stored list.
    @Test func offerListsStoredSubtitles() async throws {
        let list = #"{"subtitles":[{"id":"77","media_file_id":"1","language":"en","format":"srt","release_name":"One","hearing_impaired":false},{"id":"78","media_file_id":"1","language":"en","format":"srt","release_name":"Two","hearing_impaired":true}]}"#
        let (_, playback, wire) = backend(answers(extra: { m, p, _ in
            (m, p) == ("GET", "/api/v2/subtitles/1") ? (200, list) : nil
        }))
        let source = try await playback.offer(PlaybackRequest(
            itemID: SiloPlaybackTests.movieID, userID: SiloPlaybackTests.profileA,
            capabilities: .aetherEngine(), purpose: .stream)).sources[0]
        let stored = (source.tracks ?? []).filter { $0.kind == .subtitle && $0.isExternal == true }
        #expect(stored.map(\.index) == [SiloStoredSubtitleIndex.base + 77, SiloStoredSubtitleIndex.base + 78])
        #expect(stored.map(\.title) == ["One", "Two"])
        #expect(wire.sent("GET", "/api/v2/subtitles/1").count == 1)
    }

    // MARK: Delete

    private func openedPlayback(storedAnswers: @escaping @Sendable (String, String, Int) -> (Int, String)?)
        async throws -> (SiloPlaybackService, Wire) {
        let withStored = Self.startWithStoredSubtitle()
        let (_, playback, wire) = backend(answers(extra: { m, p, a in
            if (m, p) == ("POST", "/api/v2/playback/start") { return (201, withStored) }
            return storedAnswers(m, p, a)
        }))
        wire.responseHeaders = ["ETag": "\"rev-3\""]
        let source = try await playback.offer(PlaybackRequest(
            itemID: SiloPlaybackTests.movieID, userID: SiloPlaybackTests.profileA,
            capabilities: .aetherEngine(), purpose: .stream)).sources[0]
        _ = try await playback.openRoute(for: source, options: Self.open)
        return (playback, wire)
    }

    @Test func deleteReadsTheETagFirst() async throws {
        let (playback, wire) = try await openedPlayback(storedAnswers: { m, p, _ in
            switch (m, p) {
            case ("GET", "/api/v2/subtitles/stored/77/metadata"): (200, #"{"id":"77"}"#)
            case ("DELETE", "/api/v2/subtitles/stored/77"): (204, "")
            default: nil
            }
        })
        try await playback.deleteSubtitle(itemID: SiloPlaybackTests.movieID, index: SiloStoredSubtitleIndex.base + 77)
        let sent = wire.sent.map { "\($0.method) \($0.path)" }.suffix(2)
        #expect(Array(sent) == ["GET /api/v2/subtitles/stored/77/metadata", "DELETE /api/v2/subtitles/stored/77"])
        #expect(try #require(wire.sent("DELETE", "/api/v2/subtitles/stored/77").first).headers["If-Match"] == "\"rev-3\"")
    }

    @Test func deleteRetriesOnceOnAStaleTag() async throws {
        let (playback, wire) = try await openedPlayback(storedAnswers: { m, p, attempt in
            switch (m, p) {
            case ("GET", "/api/v2/subtitles/stored/77/metadata"): (200, #"{"id":"77"}"#)
            case ("DELETE", "/api/v2/subtitles/stored/77"):
                attempt == 1 ? (412, #"{"type":"https://siloserver.org/docs/api/v2/problems/precondition_failed","status":412}"#)
                    : (204, "")
            default: nil
            }
        })
        try await playback.deleteSubtitle(itemID: SiloPlaybackTests.movieID, index: SiloStoredSubtitleIndex.base + 77)
        #expect(wire.sent("DELETE", "/api/v2/subtitles/stored/77").count == 2)
        #expect(wire.sent("GET", "/api/v2/subtitles/stored/77/metadata").count == 2)
    }

    @Test func deleteOfSomeoneElsesUploadIsUnsupported() async throws {
        let (playback, _) = try await openedPlayback(storedAnswers: { m, p, _ in
            switch (m, p) {
            case ("GET", "/api/v2/subtitles/stored/77/metadata"):
                (403, #"{"type":"https://siloserver.org/docs/api/v2/problems/forbidden","status":403}"#)
            default: nil
            }
        })
        await #expect(throws: BackendFeatureUnavailable.self) {
            try await playback.deleteSubtitle(itemID: SiloPlaybackTests.movieID, index: SiloStoredSubtitleIndex.base + 77)
        }
    }

    /// An embedded track has no stored row, so nothing is sent.
    @Test func deleteOfAnEmbeddedTrackSendsNothing() async throws {
        let (playback, wire) = try await openedPlayback(storedAnswers: { _, _, _ in nil })
        let before = wire.sent.count
        // The watch index of the embedded track (3) and the plan ordinals of the stored rows (1, 2) are
        // other spaces than the stored id, and none of them deletes anything.
        for index in [3, 1, 2, 77] {
            await #expect(throws: BackendFeatureUnavailable.self) {
                try await playback.deleteSubtitle(itemID: SiloPlaybackTests.movieID, index: index)
            }
        }
        #expect(wire.sent.count == before)

        // Two stored rows: the second one's id reaches the second one's route, not the first's.
        _ = try? await playback.deleteSubtitle(itemID: SiloPlaybackTests.movieID, index: SiloStoredSubtitleIndex.base + 78)
        #expect(wire.sent("GET", "/api/v2/subtitles/stored/78/metadata").count == 1)
        #expect(wire.sent("GET", "/api/v2/subtitles/stored/77/metadata").isEmpty)
    }

    // MARK: Theme songs

    nonisolated private static let themeDetail = #"{"id":"movie:heat-1995","themes":{"owner_id":"movie:heat-1995","items":[{"id":"t9","title":"Theme","duration_seconds":42,"container":"mp3"}]}}"#
    nonisolated private static let themeGrant = #"{"url":"/api/v2/catalog/items/movie:heat-1995/themes/t9/audio?token=GRANT","expires_at":"2026-11-30T12:00:00Z","delivery":"original","content_type":"audio/mpeg"}"#
    nonisolated private static let capability = #"{"allowed":true,"state":"available","delivery":"local_direct_play","transcode":true,"cluster_routing":false,"grant_lifetime_seconds":300,"revision":"1"}"#

    @Test func themeSongURLComesFromPlayback() async throws {
        let (backend, _, wire) = backend { method, path, _ in
            switch (method, path) {
            case ("GET", "/api/v2/catalog/themes/capabilities"): (200, Self.capability)
            case ("GET", "/api/v2/catalog/items/movie:heat-1995"): (200, Self.themeDetail)
            case ("POST", "/api/v2/catalog/items/movie:heat-1995/themes/t9/playback"): (200, Self.themeGrant)
            default: (404, Self.problem404)
            }
        }
        let songs = try #require(backend.themeSongs)
        let target = try #require(try await songs.themeSong(userID: "u", itemID: "movie:heat-1995"))
        #expect(target.songID == "t9")
        #expect(target.url.host == "silo.example.com")
        #expect(target.url.path == "/api/v2/catalog/items/movie:heat-1995/themes/t9/audio")
        #expect(target.url.query == "token=GRANT")

        let grant = try #require(wire.sent("POST", "/api/v2/catalog/items/movie:heat-1995/themes/t9/playback").first)
        #expect(grant.headers["X-Profile-Id"] == SiloPlaybackTests.profileA)
        let formats = try #require(grant.json["accepted_formats"] as? [[String: Any]])
        #expect(formats.contains { $0["container"] as? String == "mp3" })
        let allowed: Set<String> = ["container", "audio_codec"]
        #expect(formats.allSatisfy { Set($0.keys).isSubset(of: allowed) })

        // The capability is read once, not per song.
        _ = try await songs.themeSong(userID: "u", itemID: "movie:heat-1995")
        #expect(wire.sent("GET", "/api/v2/catalog/themes/capabilities").count == 1)
    }

    @Test func itemWithoutThemesHasNoSong() async throws {
        let (backend, _, wire) = backend { method, path, _ in
            switch (method, path) {
            case ("GET", "/api/v2/catalog/themes/capabilities"): (200, Self.capability)
            case ("GET", "/api/v2/catalog/items/movie:heat-1995"):
                (200, #"{"id":"movie:heat-1995","themes":{"owner_id":"movie:heat-1995","items":[]}}"#)
            default: (404, Self.problem404)
            }
        }
        #expect(try await backend.themeSongs?.themeSong(userID: "u", itemID: "movie:heat-1995") == nil)
        #expect(wire.sent.filter { $0.method == "POST" }.isEmpty)
    }

    @Test func disabledThemeSongsAskNothingElse() async throws {
        let (backend, _, wire) = backend { method, path, _ in
            (method, path) == ("GET", "/api/v2/catalog/themes/capabilities")
                ? (200, #"{"allowed":true,"state":"disabled","delivery":"local_direct_play","transcode":false,"cluster_routing":false,"grant_lifetime_seconds":0,"revision":"1"}"#)
                : (404, Self.problem404)
        }
        #expect(try await backend.themeSongs?.themeSong(userID: "u", itemID: "movie:heat-1995") == nil)
        #expect(wire.sent.count == 1)
    }

    @Test func themeLinkOnAForeignOriginIsRefused() {
        let base = URL(string: "https://silo.example.com")!
        #expect(SiloThemeSongService.resolve("https://node.example.org/t?token=x", base: base) == nil)
        #expect(SiloThemeSongService.resolve("http://silo.example.com/t?token=x", base: base) == nil)
        #expect(SiloThemeSongService.resolve("https://silo.example.com/t?token=x", base: base)?.host == "silo.example.com")
        #expect(SiloThemeSongService.resolve("/api/v2/t?token=x", base: base)?.path == "/api/v2/t")
        #expect(SiloThemeSongService.resolve("/api/v2/t?token=x", base: nil) == nil)
    }
}
