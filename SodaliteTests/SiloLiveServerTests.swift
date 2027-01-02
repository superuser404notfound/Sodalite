import Foundation
import Testing
@testable import Sodalite

nonisolated struct SiloLiveConfig: Sendable {
    let url: URL
    let user: String
    let password: String
    /// A profile PIN to check, optional.
    let pin: String?

    static var current: SiloLiveConfig? {
        let env = ProcessInfo.processInfo.environment
        guard let raw = env["SODALITE_SILO_URL"], let url = URL(string: raw),
              let user = env["SODALITE_SILO_USER"], let password = env["SODALITE_SILO_PASSWORD"] else { return nil }
        return SiloLiveConfig(url: url, user: user, password: password, pin: env["SODALITE_SILO_PIN"])
    }
}

/// The sign-in against a real Silo (`/api/v2`). Off unless a server is named:
///
///     TEST_RUNNER_SODALITE_SILO_URL=http://127.0.0.1:8080 \
///     TEST_RUNNER_SODALITE_SILO_USER=… TEST_RUNNER_SODALITE_SILO_PASSWORD=… \
///     TEST_RUNNER_SODALITE_SILO_PIN=… \
///     xcodebuild test … -only-testing:SodaliteTests/SiloLiveServerTests
///
/// The account needs two profiles, one of them with a PIN. It signs in and out once; a wrong PIN
/// is tried once, which counts against the profile's five tries.
@Suite("Silo live server", .serialized, .enabled(if: SiloLiveConfig.current != nil))
@MainActor
struct SiloLiveServerTests {
    @Test func signInListsProfiles() async throws {
        let config = try #require(SiloLiveConfig.current)
        let client = SiloClient()
        client.baseURL = config.url
        let auth = SiloAuthService(client: client, serverID: "live")

        let signedIn = try await auth.login(username: config.user, password: config.password)
        let account = try #require(signedIn.account)
        #expect(!account.refreshToken.isEmpty)
        #expect(!signedIn.accessToken.isEmpty)

        let profiles = try await auth.listProfiles()
        #expect(profiles.count >= 2)
        #expect(profiles.contains { $0.id == signedIn.user.id })
        #expect(profiles.contains { $0.hasPassword == true })
        // The profile a password sign-in enters has no PIN when the account has one without.
        #expect(signedIn.user.hasPassword != true)

        let current = try await auth.getCurrentUser(userID: signedIn.user.id)
        #expect(current.id == signedIn.user.id)
        #expect(try await auth.getAllUserIDs(candidateIDs: []).count == profiles.count)

        let locked = try #require(profiles.first { $0.hasPassword == true })
        #expect(try await auth.verifyPIN(profileID: locked.id, pin: "0000") == .wrong || config.pin == "0000")
        if let pin = config.pin {
            guard case .unlocked(let token, _) = try await auth.verifyPIN(profileID: locked.id, pin: pin) else {
                Issue.record("the right PIN did not unlock \(locked.name)")
                return
            }
            #expect(token?.isEmpty == false)
        }

        let code = try await auth.initiateQuickConnect()
        #expect(code.displayCode.count == 9)
        #expect(code.verificationURL != nil)
        #expect(try await auth.checkQuickConnect(secret: code.secret) == false)

        try await auth.revokeCurrentSession()
        await #expect(throws: (any Error).self) {
            _ = try await SiloAuthService(client: client, serverID: "live").getCurrentUser(userID: signedIn.user.id)
        }
    }
    /// The movie library, read one title per page so every page after the first goes by cursor,
    /// then the detail, the show's seasons and episodes, the filter menu and the people search.
    /// Reads only; it signs in and leaves the session as it was.
    @Test func browseLibraryPagesByCursor() async throws {
        let config = try #require(SiloLiveConfig.current)
        let client = SiloClient()
        client.baseURL = config.url
        let signedIn = try await SiloAuthService(client: client, serverID: "live")
            .login(username: config.user, password: config.password)
        let catalog = SiloCatalog(client: client)
        let library = SiloLibraryService(catalog: catalog)
        let items = SiloItemService(catalog: catalog)

        let libraries = try await library.getLibraries(userID: signedIn.user.id)
        let movies = try #require(libraries.first { $0.type == .movies })
        let query = MediaQuery(parent: movies.id, kinds: [.movie], sort: [.title], direction: .ascending,
                               page: .first(1), fields: .row)
        let pager = CursorGridPager(library: library, userID: signedIn.user.id, query: query)
        var titles: [MediaItem] = []
        var pages = 0
        while pager.hasMore, pages < 50 {
            titles += try await pager.nextPage()
            pages += 1
        }
        #expect(titles.count >= 2)
        #expect(pages >= 2)
        #expect(Set(titles.map(\.id)).count == titles.count)
        #expect(titles.allSatisfy { $0.kind == .movie })
        #expect(titles.map(\.name) == titles.map(\.name).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending })

        let first = try #require(titles.first)
        let detail = try await items.getItemDetail(userID: signedIn.user.id, itemID: first.id)
        #expect(detail.id == first.id)
        #expect(detail.versions?.isEmpty == false)
        #expect(detail.localTrailerCount != nil)

        let showQuery = MediaQuery(kinds: [.series], page: .cursor(nil, limit: 10), fields: .row)
        if let show = try await library.getItems(userID: signedIn.user.id, query: showQuery).items.first {
            let seasons = try await items.getSeasons(seriesID: show.id, userID: signedIn.user.id).items
            let season = try #require(seasons.first)
            let episodes = try await items.getEpisodes(seriesID: show.id, seasonID: season.id, userID: signedIn.user.id).items
            #expect(!episodes.isEmpty)
            #expect(episodes.allSatisfy { $0.seasonId == season.id && $0.kind == .episode })
            #expect(show.playTargetID != nil)
        }

        let facets = try await library.getFilterFacets(userID: signedIn.user.id, query: query)
        #expect(!facets.genres.isEmpty)
        let genre = try #require(facets.genres.first)
        var narrowed = query
        narrowed.page = .cursor(nil, limit: 100)
        narrowed.genreIDs = [try #require(facets.genreIDs[genre.lowercased()])]
        let inGenre = try await library.getItems(userID: signedIn.user.id, query: narrowed).items
        #expect(inGenre.allSatisfy { $0.genres?.contains(genre) == true })

        // A search over titles and episodes takes whatever scope the server offers for it.
        let everything = try await library.getItems(userID: signedIn.user.id, query: MediaQuery(
            kinds: [.movie, .series, .episode], page: .first(30), search: "test", fields: .row))
        #expect(!everything.items.isEmpty)
        #expect(everything.items.allSatisfy { [.movie, .series, .episode].contains($0.kind) })
        #expect(try await items.boxSet(containing: first.id) == nil)

        _ = try await items.searchPersons(userID: signedIn.user.id, name: "a", limit: 5)
        _ = try await items.getSimilarItems(itemID: first.id, userID: signedIn.user.id, limit: 12)
        #expect(try await items.findByTmdbID(userID: signedIn.user.id, tmdbID: 603, searchTerm: nil) == nil)
    }

    /// A 40 s progress sample puts an episode into Continue Watching. Playback has no app service
    /// yet, so the session runs on the raw routes; the position is cleared again at the end, which
    /// leaves only the history row the stop writes.
    @Test func progressShowsInContinueWatching() async throws {
        let config = try #require(SiloLiveConfig.current)
        let client = SiloClient()
        client.baseURL = config.url
        let signedIn = try await SiloAuthService(client: client, serverID: "live")
            .login(username: config.user, password: config.password)
        let catalog = SiloCatalog(client: client)
        let library = SiloLibraryService(catalog: catalog)
        let items = SiloItemService(catalog: catalog)

        let show = try #require(try await library.getItems(userID: signedIn.user.id, query: MediaQuery(
            kinds: [.series], page: .cursor(nil, limit: 10), fields: .row)).items.first)
        let episodeID = try #require(show.playTargetID)
        let watch = try await client.send(SiloRequest("watch/\(episodeID)", scope: .profile), as: LiveWatch.self)
        let fileID = try #require(watch.versions.first?.fileId)
        let installation = try await client.send(SiloRequest("playback/capabilities", scope: .profile),
                                                 as: LiveCapabilities.self).installationId

        let start = try await client.send(SiloRequest(.post, "playback/start", body: LiveStart(
            installationId: installation, fileId: fileID, profileId: signedIn.user.id
        ), scope: .profile), as: LiveStarted.self)
        #expect(start.outcome == "playable")
        let session = try #require(start.sessionId)
        do {
            _ = try await client.send(SiloRequest(.post, "playback/\(session)/progress", body: LiveProgress(
                installationId: installation, sequence: 1, position: 40, isPaused: false
            ), scope: .profile), as: LiveOutcome.self)
            _ = try await client.send(SiloRequest(.delete, "playback/\(session)", body: LiveStop(
                installationId: installation, stopId: UUID().uuidString.lowercased(), sequence: 2, position: 40, isPaused: true
            ), scope: .profile), as: LiveOutcome.self)

            let resume = try await library.getResumeItems(userID: signedIn.user.id, mediaType: "Video", limit: 16).items
            let card = try #require(resume.first { $0.id == episodeID })
            #expect(card.userState?.position == .seconds(40))
            #expect(card.seriesId == show.id)
            let nextUp = try await library.getNextUp(userID: signedIn.user.id, seriesID: nil, limit: 16, rewatching: false)
            #expect(!nextUp.items.contains { $0.id == episodeID })
        } catch {
            try? await items.clearPlaybackPosition(userID: signedIn.user.id, itemID: episodeID)
            try? await client.send(Self.historyRemoval(episodeID))
            throw error
        }

        try await items.clearPlaybackPosition(userID: signedIn.user.id, itemID: episodeID)
        // The stop wrote a history row; clearing the position keeps it, so it goes too.
        try await client.send(Self.historyRemoval(episodeID))
        let after = try await library.getResumeItems(userID: signedIn.user.id, mediaType: "Video", limit: 16).items
        #expect(!after.contains { $0.id == episodeID })
        let history = try await client.send(SiloRequest("history", scope: .profile), as: LiveHistory.self)
        #expect(!history.items.contains { $0.watch?.mediaItemId == episodeID })
    }

    /// The Top Shelf's own client against the server, with a mirror shaped like the one the app
    /// writes: a position put through `sync/progress` comes back in the shelf's Continue Watching.
    @Test func topShelfReadsContinueWatching() async throws {
        let config = try #require(SiloLiveConfig.current)
        let client = SiloClient()
        client.baseURL = config.url
        let signedIn = try await SiloAuthService(client: client, serverID: "live")
            .login(username: config.user, password: config.password)
        let library = SiloLibraryService(catalog: SiloCatalog(client: client))
        let items = SiloItemService(catalog: SiloCatalog(client: client))
        let movie = try #require(try await library.getItems(userID: signedIn.user.id, query: MediaQuery(
            kinds: [.movie], page: .cursor(nil, limit: 10), fields: .row)).items.first)

        let body = SiloProgressSyncBody(items: [SiloProgressSyncItem(
            mediaItemId: movie.id, positionMs: 40_000, durationMs: 90_000, updatedAt: .now)])
        _ = try await client.send(SiloDownloadEncoding.syncProgressRequest(
            body, profile: SiloProfileBinding(id: signedIn.user.id, token: nil)), as: SiloProgressSyncResultDTO.self)
        let session = SharedSession(baseURL: config.url, userID: signedIn.user.id, accessToken: signedIn.accessToken,
                                    backend: .silo, profileToken: nil, deviceID: client.deviceID)
        let shelf = SiloShelfAPI(session: session)
        let resume: [TopShelfItem]
        do {
            resume = try await shelf.resume()
        } catch {
            try? await items.clearPlaybackPosition(userID: signedIn.user.id, itemID: movie.id)
            throw error
        }
        try await items.clearPlaybackPosition(userID: signedIn.user.id, itemID: movie.id)
        let card = try #require(resume.first { $0.id == movie.id })
        #expect(card.userData?.playbackPositionTicks == 400_000_000)
        #expect(card.type == .movie)
        let link = card.topShelfImageURL(baseURL: config.url, token: signedIn.accessToken, artwork: .still)
        #expect(link == nil || link?.query?.contains(signedIn.accessToken) == false)
        _ = try await shelf.nextUp()

        // A token that is not one answers 401, which is what sends the feed to its cache.
        let refused = SiloShelfAPI(session: SharedSession(baseURL: config.url, userID: signedIn.user.id,
                                                          accessToken: "not-a-token", backend: .silo))
        await #expect(throws: TopShelfHTTPError.self) { _ = try await refused.resume() }
    }

    /// The server's own sections beyond Continue Watching, Next Up and Recently Added. The local
    /// server may list only those three, so an empty answer is fine; what is listed must read.
    @Test func ownSectionsAreListedWithoutTheRowsSodaliteHas() async throws {
        let config = try #require(SiloLiveConfig.current)
        let client = SiloClient()
        client.baseURL = config.url
        _ = try await SiloAuthService(client: client, serverID: "live")
            .login(username: config.user, password: config.password)
        let library = SiloLibraryService(catalog: SiloCatalog(client: client))

        let offered = try await library.serverSections()
        print("[live] server sections offered: \(offered.map { "\($0.id)=\($0.title)" })")
        #expect(offered.allSatisfy { !$0.title.isEmpty })
        for section in offered {
            let page = try await library.serverSectionItems(id: section.id, limit: 8)
            #expect(page.items.count <= 8)
        }
    }

    /// The app's own start body plays the local movie's MKV as the original file: a 206 on a range,
    /// the sidecar answers with the plan's `st`, sequenced progress, the stop, and a 410 on the stream
    /// after it. The resume point and the history row the stop writes are removed again.
    @Test func directPlayStartsAndStops() async throws {
        let config = try #require(SiloLiveConfig.current)
        let client = SiloClient()
        client.baseURL = config.url
        let signedIn = try await SiloAuthService(client: client, serverID: "live")
            .login(username: config.user, password: config.password)
        let backend = SiloBackend(client: client, serverID: "live")
        let playback = backend.playbackService
        let movie = try #require(try await backend.library.getItems(userID: signedIn.user.id, query: MediaQuery(
            kinds: [.movie], page: .cursor(nil, limit: 10), fields: .row)).items.first)

        let offer = try await playback.offer(PlaybackRequest(itemID: movie.id, userID: signedIn.user.id,
                                                             capabilities: .aetherEngine(), purpose: .stream))
        let source = try #require(offer.sources.first)
        let route = try await playback.openRoute(for: source, options: RouteOpenOptions(
            startPosition: .zero, audioTrack: nil, subtitleTrack: nil, quality: .original))
        let handle = try #require(route.session)
        let session = PlaybackSession(itemID: movie.id, versionID: source.id, handle: handle) { playback }
            .pinned(to: playback.boundReporter())
        do {
            #expect(route.method == .directPlay)
            var range = URLRequest(url: route.url)
            range.setValue("bytes=0-1023", forHTTPHeaderField: "Range")
            let (_, streamed) = try await URLSession.shared.data(for: range)
            #expect((streamed as? HTTPURLResponse)?.statusCode == 206)
            if let track = source.tracks?.first(where: { $0.kind == .subtitle }) {
                let sidecar = try #require(playback.subtitleURL(itemID: movie.id, versionID: source.id, track: track,
                                                                format: track.codec ?? "srt"))
                let (body, answer) = try await URLSession.shared.data(from: sidecar)
                #expect((answer as? HTTPURLResponse)?.statusCode == 200)
                print("[live] sidecar \(sidecar.path): \(body.count) bytes")
            }
            try await session.progress(at: .seconds(12), isPaused: false, method: route.method)
            try await session.progress(at: .seconds(14), isPaused: true, method: route.method)
            try await session.stop(at: .seconds(15), method: route.method, liveTuner: nil)
            // A proxy node hears of the stop about a second later (measured), the server knows at once.
            var status: Int?
            for _ in 0..<30 {
                let (_, after) = try await URLSession.shared.data(for: range)
                status = (after as? HTTPURLResponse)?.statusCode
                if status == 410 { break }
                try await Task.sleep(for: .milliseconds(500))
            }
            #expect(status == 410)
        } catch {
            try? await playback.stopTranscode(handle)
            try? await backend.items.clearPlaybackPosition(userID: signedIn.user.id, itemID: movie.id)
            try? await client.send(Self.historyRemoval(movie.id))
            throw error
        }
        try await backend.items.clearPlaybackPosition(userID: signedIn.user.id, itemID: movie.id)
        try await client.send(Self.historyRemoval(movie.id))
        let history = try await client.send(SiloRequest("history", scope: .profile), as: LiveHistory.self)
        #expect(!history.items.contains { $0.watch?.mediaItemId == movie.id })
    }

    /// The test Silo has every subtitle provider disabled and no theme in its library, so the only
    /// answers to assert are the empty and disabled ones. Search, a theme lookup and a delete of an
    /// embedded track; nothing is downloaded and nothing changes.
    @Test func subtitleSearchAndThemesAnswerDisabled() async throws {
        let config = try #require(SiloLiveConfig.current)
        let client = SiloClient()
        client.baseURL = config.url
        let signedIn = try await SiloAuthService(client: client, serverID: "live")
            .login(username: config.user, password: config.password)
        let backend = SiloBackend(client: client, serverID: "live")
        let movie = try #require(try await backend.library.getItems(userID: signedIn.user.id, query: MediaQuery(
            kinds: [.movie], page: .cursor(nil, limit: 10), fields: .row)).items.first)
        let offer = try await backend.playbackService.offer(PlaybackRequest(
            itemID: movie.id, userID: signedIn.user.id, capabilities: .aetherEngine(), purpose: .stream))
        let version = try #require(offer.sources.first).id
        // The stored list answers (empty here) and the offer folds it into the menu. A stored row,
        // when a server has one, shows up as an external track in the stored index space.
        let stored = await backend.playbackService.storedSubtitleTracks(fileID: version)
        print("[live] stored subtitles of file \(version): \(stored.count)")
        #expect(stored.allSatisfy { $0.index >= SiloStoredSubtitleIndex.base })

        do {
            let found = try await backend.playbackService.searchRemoteSubtitles(
                itemID: movie.id, versionID: version, language: "eng")
            print("[live] subtitle search answered \(found.count) results")
            #expect(found.isEmpty)
        } catch let problem as SiloProblem {
            print("[live] subtitle search refused: \(problem.status) \(problem.code ?? "-")")
            #expect([404, 503].contains(problem.status))
        }
        print("[live] theme song: \(String(describing: try await backend.themeSongs?.themeSong(userID: signedIn.user.id, itemID: movie.id)))")
        #expect(try await backend.themeSongs?.themeSong(userID: signedIn.user.id, itemID: movie.id) == nil)
        await #expect(throws: BackendFeatureUnavailable.self) {
            try await backend.playbackService.deleteSubtitle(itemID: movie.id, index: 3)
        }
        try await backend.auth.revokeCurrentSession()
    }

    /// One managed download end to end: capability, registration, the registry, the offline
    /// package, a ranged read of the file as the background session would send it, both status
    /// reports, and the delete that leaves the server's registry as it was found.
    @Test func managedDownloadEndToEnd() async throws {
        let config = try #require(SiloLiveConfig.current)
        let client = SiloClient()
        client.baseURL = config.url
        let signedIn = try await SiloAuthService(client: client, serverID: "live")
            .login(username: config.user, password: config.password)
        let backend = SiloBackend(client: client, serverID: "live")
        let downloads = SiloDownloadBackend(silo: backend, userID: signedIn.user.id)
        let availability = await downloads.downloadAvailability()
        print("[live] downloads: \(availability)")
        guard availability == .offered else {
            #expect(availability == .off)
            try await backend.auth.revokeCurrentSession()
            return
        }
        let movie = try #require(try await backend.library.getItems(userID: signedIn.user.id, query: MediaQuery(
            kinds: [.movie], page: .cursor(nil, limit: 10), fields: .row)).items.first)
        let detail = try await downloads.itemDetail(itemID: movie.id)
        let version = try #require(detail.versions?.first)

        let entry = try await downloads.register(item: detail, quality: .original, versionID: version.id)
        print("[live] registered \(entry.status) revision \(entry.revision) size \(entry.fileSize ?? -1)")
        do {
            #expect(try await downloads.entry(id: entry.id)?.id == entry.id)
            let package = try await downloads.package(id: entry.id, base: version)
            print("[live] package: \(package.source.container ?? "-"), \(package.source.tracks?.count ?? 0) tracks, \(package.sidecars.count) sidecars")
            if entry.status.isServable {
                var request = try #require(downloads.fileRequest(id: entry.id))
                request.setValue("bytes=0-1023", forHTTPHeaderField: "Range")
                let (data, response) = try await URLSession.shared.data(for: request)
                let status = (response as? HTTPURLResponse)?.statusCode
                print("[live] file range: \(status ?? 0), \(data.count) bytes")
                #expect(status == 206)
                #expect(data.count == 1024)
                let ref = ServerDownloadRef(id: entry.id, revision: entry.revision)
                await downloads.report(.started, ref: ref, at: .now)
                await downloads.report(.finished, ref: ref, at: .now)
                #expect(try await downloads.entry(id: entry.id)?.status == .completed)
            }
        } catch {
            await downloads.unregister(id: entry.id)
            throw error
        }
        await downloads.unregister(id: entry.id)
        #expect(try await downloads.entry(id: entry.id) == nil)
        try await backend.auth.revokeCurrentSession()
    }

    /// Upload, list, play and delete a subtitle on the local Silo, which stores uploads under
    /// `artwork.local_path`. Leaves the server as found: the row and the session are removed even when
    /// an expectation fails.
    @Test func storedSubtitleRoundTrip() async throws {
        let config = try #require(SiloLiveConfig.current)
        let client = SiloClient()
        client.baseURL = config.url
        let signedIn = try await SiloAuthService(client: client, serverID: "live")
            .login(username: config.user, password: config.password)
        let backend = SiloBackend(client: client, serverID: "live")
        let playback = backend.playbackService
        let movie = try #require(try await backend.library.getItems(userID: signedIn.user.id, query: MediaQuery(
            kinds: [.movie], page: .cursor(nil, limit: 10), fields: .row)).items.first)
        let request = PlaybackRequest(itemID: movie.id, userID: signedIn.user.id, capabilities: .aetherEngine(),
                                      purpose: .stream)
        let before = try #require(try await playback.offer(request).sources.first)
        let fileID = before.id

        let storedID = try await Self.uploadSubtitle(client: client, fileID: fileID, name: "Sodalite.Live.\(UUID().uuidString.prefix(6))")
        var handle: PlaybackSessionHandle?
        do {
            let offer = try #require(try await playback.offer(request).sources.first)
            let stored = (offer.tracks ?? []).filter { $0.kind == .subtitle && $0.index >= SiloStoredSubtitleIndex.base }
            let mine = try #require(stored.first { $0.index == SiloStoredSubtitleIndex.base + (Int(storedID) ?? -1) })
            // Once each: the watch answer does not list stored rows too.
            #expect(stored.filter { $0.index == mine.index }.count == 1)
            #expect((offer.tracks ?? []).filter { $0.kind == .subtitle && $0.isExternal == true }.count == stored.count)
            #expect(mine.isExternal == true)

            let route = try await playback.openRoute(for: offer, options: RouteOpenOptions(
                startPosition: .zero, audioTrack: nil, subtitleTrack: nil, quality: .original))
            handle = route.session
            let sidecar = try #require(playback.subtitleURL(itemID: movie.id, versionID: fileID, track: mine, format: "srt"))
            let (body, answer) = try await URLSession.shared.data(from: sidecar)
            #expect((answer as? HTTPURLResponse)?.statusCode == 200)
            #expect(String(decoding: body, as: UTF8.self).contains("Hello"))
            print("[live] stored subtitle \(storedID) resolved in the plan: \(sidecar.path)")
        } catch {
            if let handle { try? await playback.stopTranscode(handle) }
            try? await playback.deleteSubtitle(itemID: movie.id, index: SiloStoredSubtitleIndex.base + (Int(storedID) ?? 0))
            throw error
        }
        if let handle { try await playback.stopTranscode(handle) }
        try await playback.deleteSubtitle(itemID: movie.id, index: SiloStoredSubtitleIndex.base + (Int(storedID) ?? 0))
        #expect(await playback.storedSubtitleTracks(fileID: fileID).allSatisfy { $0.index != SiloStoredSubtitleIndex.base + (Int(storedID) ?? -1) })
        try await backend.auth.revokeCurrentSession()
    }

    /// `POST subtitles/upload`, which the app itself has no use for: the test needs a stored row.
    private static func uploadSubtitle(client: SiloClient, fileID: String, name: String) async throws -> String {
        let boundary = "sodalite-\(UUID().uuidString)"
        var body = Data()
        func field(_ key: String, _ value: String) {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(key)\"\r\n\r\n\(value)\r\n".utf8))
        }
        field("media_file_id", fileID)
        field("language", "en")
        field("release_name", name)
        let srt = "1\n00:00:01,000 --> 00:00:03,000\nHello \(name)\n"
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"live.srt\"\r\nContent-Type: application/octet-stream\r\n\r\n\(srt)\r\n--\(boundary)--\r\n".utf8))
        var request = URLRequest(url: try #require(client.baseURL).appendingPathComponent("api/v2/subtitles/upload"))
        request.httpMethod = "POST"
        request.httpBody = body
        for (key, value) in SiloDeviceHeaders.headers(deviceID: client.deviceID) { request.setValue(value, forHTTPHeaderField: key) }
        request.setValue("Bearer \(try #require(client.accessToken))", forHTTPHeaderField: "Authorization")
        request.setValue(try #require(client.profileID), forHTTPHeaderField: "X-Profile-Id")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        struct Uploaded: Decodable { struct Row: Decodable { let id: String }; let subtitle: Row }
        return try JSONDecoder().decode(Uploaded.self, from: data).subtitle.id
    }

    /// With MKV left off the original-file class, Silo packages the same file as HLS
    /// (`server_remux_hls`, measured). The master answers with the plan's `st`; the session is
    /// released without a sample, which writes no resume point and no history row.
    @Test func hlsRemuxPlanParses() async throws {
        let config = try #require(SiloLiveConfig.current)
        let client = SiloClient()
        client.baseURL = config.url
        let signedIn = try await SiloAuthService(client: client, serverID: "live")
            .login(username: config.user, password: config.password)
        let backend = SiloBackend(client: client, serverID: "live")
        let playback = SiloPlaybackService(client: client, watchStore: SiloWatchStore(client: client)) {
            var capabilities = PlaybackCapabilities.aetherEngine()
            capabilities.videoContainers = ["mp4"]
            return capabilities
        }
        let movie = try #require(try await backend.library.getItems(userID: signedIn.user.id, query: MediaQuery(
            kinds: [.movie], page: .cursor(nil, limit: 10), fields: .row)).items.first)
        let offer = try await playback.offer(PlaybackRequest(itemID: movie.id, userID: signedIn.user.id,
                                                             capabilities: .aetherEngine(), purpose: .stream))
        let source = try #require(offer.sources.first)
        #expect(source.version.container == "mkv", "the local test movie is an MKV")
        let route = try await playback.openRoute(for: source, options: RouteOpenOptions(
            startPosition: .zero, audioTrack: nil, subtitleTrack: nil, quality: .original))
        let handle = try #require(route.session)
        do {
            #expect(route.method == .directStream)
            #expect(route.url.lastPathComponent == "master.m3u8")
            let (master, answer) = try await URLSession.shared.data(from: route.url)
            #expect((answer as? HTTPURLResponse)?.statusCode == 200)
            let playlist = String(decoding: master, as: UTF8.self)
            #expect(playlist.hasPrefix("#EXTM3U"))
            print("[live] remux master:\n\(LogRedaction.redact(playlist))")
            // The token of an HLS plan rides in the link's path; the sidecar needs it all the same.
            if let track = source.tracks?.first(where: { $0.kind == .subtitle }) {
                let sidecar = try #require(playback.subtitleURL(itemID: movie.id, versionID: source.id, track: track,
                                                                format: track.codec ?? "srt"))
                let (_, sidecarAnswer) = try await URLSession.shared.data(from: sidecar)
                #expect((sidecarAnswer as? HTTPURLResponse)?.statusCode == 200)
            }
        } catch {
            try? await playback.stopTranscode(handle)
            throw error
        }
        try await playback.stopTranscode(handle)
        let resume = try await backend.library.getResumeItems(userID: signedIn.user.id, mediaType: "Video", limit: 16).items
        #expect(!resume.contains { $0.id == movie.id })
    }

    private static func historyRemoval(_ contentID: String) -> SiloRequest {
        SiloRequest(.post, "history/remove", body: LiveHistoryRemoval(targets: [.init(contentId: contentID)]), scope: .profile)
    }
}

// MARK: Raw playback routes for the live progress test

private nonisolated struct LiveWatch: Decodable, Sendable {
    nonisolated struct Version: Decodable, Sendable { let fileId: String }
    let versions: [Version]
}

private nonisolated struct LiveCapabilities: Decodable, Sendable { let installationId: String }

private nonisolated struct LiveStarted: Decodable, Sendable {
    let outcome: String
    let sessionId: String?
}

private nonisolated struct LiveOutcome: Decodable, Sendable { let outcome: String }

private nonisolated struct LiveHistoryRemoval: Encodable, Sendable {
    nonisolated struct Target: Encodable, Sendable { let contentId: String }
    let targets: [Target]
}

private nonisolated struct LiveHistory: Decodable, Sendable {
    nonisolated struct Watch: Decodable, Sendable { let mediaItemId: String? }
    nonisolated struct Entry: Decodable, Sendable { let watch: Watch? }
    let items: [Entry]
}

private nonisolated struct LiveProgress: Encodable, Sendable {
    let installationId: String
    let sequence: Int
    let position: Double
    let isPaused: Bool
}

private nonisolated struct LiveStop: Encodable, Sendable {
    let installationId: String
    let stopId: String
    let sequence: Int
    let position: Double
    let isPaused: Bool
}

/// The smallest start body the local Silo plays an H.264 MKV from over `original_http`. Silo
/// refuses an upper-case UUID (`validation_failed`, "Expected a canonical UUID").
private nonisolated struct LiveStart: Encodable, Sendable {
    nonisolated struct Capabilities: Encodable, Sendable {
        var videoEvidence = "declared"
        var audioEvidence = "declared"
        var codecsVideo = ["h264", "hevc"]
        var codecsVideoHardware = ["h264", "hevc"]
        var codecsAudio = ["aac", "ac3", "eac3"]
        var containers = ["mp4", "mov", "mkv"]
        var hdr = false
    }
    nonisolated struct Subtitles: Encodable, Sendable {
        var embeddedText = true
        var sidecarText = true
        var assStyling = false
        var embeddedBitmap = false
        var sidecarBitmap = false
        var fontAttachments = false
    }
    nonisolated struct Delivery: Encodable, Sendable {
        var enabled = true
        var supportedOnDevice = true
        var containers = ["mp4", "mov", "mkv"]
        var videoCodecs = ["h264", "hevc"]
        var audioDecodeCodecs = ["aac", "ac3", "eac3"]
        var audioPassthroughCodecs: [String] = []
        var subtitles = Subtitles()
        var features: [String] = []
        var authHeaderRefresh = false
        var validatedClaims: [String] = []
        var transformations: [String] = []
    }
    nonisolated struct Device: Encodable, Sendable {
        var platform = "tvOS"
        var osVersion = "26.0"
        var manufacturer = "Apple"
        var model = "AppleTV14,1"
    }
    nonisolated struct Output: Encodable, Sendable {}
    nonisolated struct Context: Encodable, Sendable {
        var protocolVersion = 3
        var formFactor = "tv"
        var appVersion = "1.2"
        var device = Device()
        var output = Output()
        var deliveries = ["original_http": Delivery()]
    }

    var protocolVersion = 3
    let installationId: String
    let fileId: String
    let profileId: String
    var playbackAttemptId = UUID().uuidString.lowercased()
    var qualityPreference = "original"
    var subtitleFidelityPreference = "compatible"
    var clientFeatures: [String] = []
    var clientCapabilities = Capabilities()
    var clientPlaybackContext = Context()
}

@Suite("Silo live server, Live TV", .serialized, .enabled(if: SiloLiveConfig.current != nil))
@MainActor
struct SiloLiveServerTVTests {
    /// Needs Live TV turned on with a source. Tunes every channel named in `SODALITE_SILO_CHANNELS`
    /// (numbers, comma separated), or the first one, and reads the start of what the player would get.
    @Test func liveChannelsTuneAndClose() async throws {
        let config = try #require(SiloLiveConfig.current)
        let client = SiloClient()
        client.baseURL = config.url
        let user = try await SiloAuthService(client: client, serverID: "live")
            .login(username: config.user, password: config.password).user.id
        let backend = SiloBackend(client: client, serverID: "live")
        let live = try #require(backend.liveTV)

        let page = try await live.getChannels(userID: user, startIndex: 0, limit: 200, filter: .default)
        guard !page.items.isEmpty else { return }
        #expect(page.totalRecordCount == page.items.count)
        let now = Date()
        let programs = try await live.getPrograms(channelIDs: page.items.map(\.id), userID: user,
                                                  start: now.addingTimeInterval(-3600), end: now.addingTimeInterval(23 * 3600))
        #expect(!programs.isEmpty)
        #expect(Set(programs.map(\.id)).count == programs.count)
        #expect(!(try await live.getProgramIndex(userID: user, window: .airing, genres: nil, category: nil, cap: 100)).isEmpty)
        #expect(!(try await live.getRecommendedPrograms(userID: user, category: .airing, limit: 20)).isEmpty)
        _ = try await live.programOverview(programID: try #require(programs.first).id)

        let first = try #require(page.items.first)
        try await live.setFavorite(userID: user, channelID: first.id, isFavorite: true)
        let favorites = try await live.getChannels(userID: user, startIndex: 0, limit: 200, filter: GuideFilter(favoritesOnly: true))
        #expect(favorites.items.map(\.id).contains(first.id))
        try await live.setFavorite(userID: user, channelID: first.id, isFavorite: first.isFavorite)

        let numbers = ProcessInfo.processInfo.environment["SODALITE_SILO_CHANNELS"]?.split(separator: ",").map(String.init)
        let wanted = numbers.map { list in page.items.filter { list.contains($0.channelNumber ?? "") } } ?? [first]
        for channel in wanted {
            for direct in [true, false] {
                let offer = try await live.openLive(
                    PlaybackRequest(itemID: channel.id, userID: user, capabilities: nil, purpose: .live),
                    maxStreamingBitrate: PlaybackCapabilities.liveCopyCeilingBitrate, enableDirectPlay: direct)
                let source = try #require(offer.sources.first)
                let routes = live.liveServerRoutes(for: source)
                let url = try #require(routes.tunerFile ?? routes.transcode)
                let (bytes, response) = try await URLSession.shared.bytes(from: url)
                #expect((response as? HTTPURLResponse)?.statusCode == 200)
                var iterator = bytes.makeAsyncIterator()
                let byte = try await iterator.next()
                // 0x47 opens every transport stream packet, "#" a playlist.
                #expect(byte == (routes.tunerFile != nil ? 0x47 : UInt8(ascii: "#")))
                bytes.task.cancel()
                try await live.closeLive(try #require(source.liveTuner))
            }
        }
    }
}
