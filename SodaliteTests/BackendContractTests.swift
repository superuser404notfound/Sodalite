import Foundation
import Testing
@testable import Sodalite

/// One set of expectations every backend meets, written only against the Domain protocols. It runs
/// against a Jellyfin fake, a Silo stub and a Plex stub on every test run, and live against a real
/// Jellyfin, Emby, Silo or Plex when that server is named in the environment (Plex with
/// `TEST_RUNNER_SODALITE_PLEX_URL` and `_PLEX_TOKEN`, as `PlexLiveServerTests` reads them):
///
///     TEST_RUNNER_SODALITE_JELLYFIN_URL=… TEST_RUNNER_SODALITE_JELLYFIN_USER=… TEST_RUNNER_SODALITE_JELLYFIN_PASSWORD=…
///     TEST_RUNNER_SODALITE_EMBY_URL=…     TEST_RUNNER_SODALITE_EMBY_USER=…     TEST_RUNNER_SODALITE_EMBY_PASSWORD=…
///     TEST_RUNNER_SODALITE_SILO_URL=…     TEST_RUNNER_SODALITE_SILO_USER=…     TEST_RUNNER_SODALITE_SILO_PASSWORD=…
///
/// A live run needs a movie library with at least two titles. It marks one movie played and
/// favorite (where the server has favorites) and back, plays it for 15 seconds, and puts back what it changed: the flags, the resume
/// point, Silo's history row, and the session it signed in with.
@MainActor
enum BackendContract {
    struct Target {
        let name: String
        let makeBackend: @MainActor () -> any MediaBackend
        let user: String
        let password: String
        /// Small on a fake so paging takes several pages, larger on a big live library.
        var pageSize: Int
        /// What the movie's markers must map to. nil on a live server, whose markers are whatever it found.
        var expectedSegments: SkipSegments? = nil
        /// Called before the first write with the movie the writes go to. The closure it returns runs
        /// after the last one and removes what the Domain cannot clear (Silo's history rows).
        var prepareCleanup: (@MainActor (any MediaBackend, String) async -> (@MainActor () async -> Void))? = nil
        /// For a backend that does not sign in with a username and password (Plex signs in through
        /// plex.tv): puts the server token on the connection and answers the user. The run then
        /// revokes nothing, since the session is not its own.
        var signIn: (@MainActor (any MediaBackend) async throws -> String)? = nil
    }

    /// What a run did, for a fake to check against what it received.
    struct Run {
        let userID: String
        let movieID: String
        let versionID: String
        let route: PlaybackRoute
        let session: PlaybackSessionHandle?
        let pages: Int
        let titles: [MediaItem]
    }

    @discardableResult
    static func run(_ target: Target) async throws -> Run {
        let backend = target.makeBackend()

        // Sign in.
        let userID: String
        if let signIn = target.signIn {
            userID = try await signIn(backend)
        } else {
            let signedIn = try await backend.auth.login(username: target.user, password: target.password)
            #expect(!signedIn.user.id.isEmpty, "\(target.name): sign-in names no user")
            #expect(!signedIn.accessToken.isEmpty, "\(target.name): sign-in hands out no token")
            if backend.connection.accessToken != signedIn.accessToken {
                backend.connection.accessToken = signedIn.accessToken
            }
            userID = signedIn.user.id
        }
        // The session check a server switch makes: Plex answers it too, with its remembered profile.
        #expect(try await backend.auth.getCurrentUser(userID: userID).id == userID)
        let ownsSession = target.signIn == nil
        let hasFavorites = backend.capabilities.favorites

        // List the libraries.
        let libraries = try await backend.library.getLibraries(userID: userID)
        let movies = try #require(libraries.first { $0.type == .movies }, "\(target.name) lists no movie library")

        // Page the movie library to its end, the way the server pages.
        let size = target.pageSize
        var query = MediaQuery(parent: movies.id, kinds: [.movie], sort: [.title], direction: .ascending,
                               page: .first(size), fields: .row)
        var titles: [MediaItem] = []
        var pages = 0
        var cursor: String?
        var total: Int?
        while pages < 200 {
            query.page = backend.library.pagesByOffset
                ? .offset(start: titles.count, limit: size)
                : .cursor(cursor, limit: size)
            let page = try await backend.library.getItems(userID: userID, query: query)
            pages += 1
            titles += page.items
            total = page.total ?? total
            if backend.library.pagesByOffset {
                if page.items.count < size || total.map({ titles.count >= $0 }) == true { break }
            } else {
                #expect(page.total == nil || page.items.count <= size)
                guard let next = page.nextCursor, !page.items.isEmpty else { break }
                cursor = next
            }
        }
        #expect(pages < 200, "\(target.name): paging never ended")
        #expect(titles.count >= 2, "\(target.name): the movie library needs two titles")
        #expect(Set(titles.map(\.id)).count == titles.count, "\(target.name): a title came back twice")
        #expect(titles.allSatisfy { $0.kind == .movie })
        if backend.library.pagesByOffset, let total { #expect(titles.count == total) }

        // Open a detail. The writes go to a movie nobody has touched where there is one.
        let pick = titles.first {
            $0.userState?.played != true && $0.userState?.favorite != true && ($0.userState?.position ?? .zero) == .zero
        } ?? titles[0]
        let detail = try await backend.items.getItemDetail(userID: userID, itemID: pick.id)
        #expect(detail.id == pick.id)
        #expect(detail.kind == .movie)
        #expect(detail.name == pick.name)
        let original = detail.userState

        let cleanup = await target.prepareCleanup?(backend, pick.id)
        func state() async throws -> UserState? {
            try await backend.items.getItemDetail(userID: userID, itemID: pick.id).userState
        }
        func restore() async {
            try? await backend.items.setPlayed(userID: userID, itemID: pick.id, isPlayed: original?.played == true)
            if hasFavorites {
                try? await backend.items.setFavorite(userID: userID, itemID: pick.id, isFavorite: original?.favorite == true)
            }
            if (original?.position ?? .zero) == .zero {
                try? await backend.items.clearPlaybackPosition(userID: userID, itemID: pick.id)
            }
            await cleanup?()
        }

        let run: Run
        do {
            // Mark played and unplayed, favorite and unfavorite.
            try await backend.items.setPlayed(userID: userID, itemID: pick.id, isPlayed: true)
            #expect(try await state()?.played == true, "\(target.name): played did not stick")
            try await backend.items.setPlayed(userID: userID, itemID: pick.id, isPlayed: false)
            #expect(try await state()?.played == false, "\(target.name): unplayed did not stick")
            if hasFavorites {
                try await backend.items.setFavorite(userID: userID, itemID: pick.id, isFavorite: true)
                #expect(try await state()?.favorite == true, "\(target.name): favorite did not stick")
                try await backend.items.setFavorite(userID: userID, itemID: pick.id, isFavorite: false)
                #expect(try await state()?.favorite == false, "\(target.name): unfavorite did not stick")
            }

            // Offer and open a route. Only the open may start a server session.
            let offer = try await backend.playback.offer(PlaybackRequest(
                itemID: pick.id, userID: userID, capabilities: .aetherEngine(), purpose: .stream))
            let source = try #require(offer.sources.first, "\(target.name): the offer has no source")
            #expect(!source.id.isEmpty)
            let route = try await backend.playback.openRoute(for: source, options: RouteOpenOptions(
                startPosition: .zero, audioTrack: nil, subtitleTrack: nil, quality: .original))
            // A Silo with a proxy node serves the stream from that node's address (Sodalite#298).
            if target.name != "Silo" {
                #expect(route.url.host == backend.baseURL?.host, "\(target.name): the route leaves the server")
            }
            let handle = route.session ?? offer.session

            // Report progress and stop, through the reporter the player pins.
            let session = PlaybackSession(itemID: pick.id, versionID: source.id, handle: handle) { backend.playback }
                .pinned(to: backend.playback)
            try await session.start(at: .zero, method: route.method)
            try await session.progress(at: .seconds(12), isPaused: false, method: route.method)
            try await session.progress(at: .seconds(14), isPaused: true, method: route.method)
            try await session.stop(at: .seconds(15), method: route.method, liveTuner: nil)

            // Read the markers.
            let segments = try await backend.playback.getEpisodeSegments(itemID: pick.id)
            let ranges = [segments.intro, segments.credits, segments.recap].compactMap { $0 } + segments.commercials
            #expect(ranges.allSatisfy { $0.lowerBound >= .zero && $0.lowerBound < $0.upperBound })
            if let expected = target.expectedSegments { #expect(segments == expected) }

            run = Run(userID: userID, movieID: pick.id, versionID: source.id, route: route, session: handle,
                      pages: pages, titles: titles)
        } catch {
            await restore()
            if ownsSession { try? await backend.auth.revokeCurrentSession() }
            throw error
        }

        // Clear the resume point and put the flags back.
        try await backend.items.clearPlaybackPosition(userID: userID, itemID: pick.id)
        #expect((try await state()?.position ?? .zero) == .zero, "\(target.name): the resume point stayed")
        await restore()
        let after = try await state()
        #expect(after?.played == original?.played && after?.favorite == original?.favorite,
                "\(target.name): the movie was not left as found")

        if ownsSession { try await backend.auth.revokeCurrentSession() }
        return run
    }
}

extension BackendContract {
    /// The stop and the watched mark write Silo history rows the Domain has no way to remove.
    /// `history/remove` takes every row of the title, so it runs only when there was none before.
    static func removeSiloHistory(_ backend: any MediaBackend, _ itemID: String) async -> (@MainActor () async -> Void) {
        let client = (backend as? SiloBackend)?.client
        let before = try? await client?.send(SiloRequest("history", scope: .profile), as: ContractHistory.self)
        let hadRows = before?.items.contains { $0.watch?.mediaItemId == itemID } ?? true
        return {
            guard let client, !hadRows else { return }
            try? await client.send(SiloRequest(.post, "history/remove", body: ContractHistoryRemoval(
                targets: [.init(contentId: itemID)]), scope: .profile))
        }
    }
}

// MARK: - Fakes

@Suite("Backend contract, fakes", .serialized)
@MainActor
struct BackendContractFakeTests {
    @Test func jellyfinFakeMeetsTheContract() async throws {
        let server = JellyfinContractFake()
        defer { #expect(server.unrouted.isEmpty) }
        let run = try await BackendContract.run(BackendContract.Target(
            name: "Jellyfin fake",
            makeBackend: { server.backend(kind: .jellyfin) },
            user: "alex", password: "secret", pageSize: 2,
            expectedSegments: SkipSegments(intro: .seconds(5) ..< .seconds(65), credits: .seconds(5_000) ..< .seconds(5_400))))

        #expect(run.pages == 3)
        #expect(run.titles.map(\.id) == ["m1", "m2", "m3", "m4", "m5"])
        #expect(run.route.method == .directPlay)
        #expect(run.route.url.path == "/Videos/m1/stream.mkv")
        #expect(run.session == PlaybackSessionHandle(rawValue: "play-1"))
        // The reports went out once each, with the offer's session and the positions in ticks.
        #expect(server.reports.map(\.path) == ["/Sessions/Playing", "/Sessions/Playing/Progress",
                                               "/Sessions/Playing/Progress", "/Sessions/Playing/Stopped"])
        #expect(server.reports.allSatisfy { $0.playSessionID == "play-1" && $0.itemID == "m1" })
        #expect(server.reports.map(\.positionTicks) == [0, 120_000_000, 140_000_000, 150_000_000])
        #expect(server.isLeftAsFound)
    }

    @Test func embyFakeMeetsTheContract() async throws {
        let server = JellyfinContractFake()
        server.isEmby = true
        defer { #expect(server.unrouted.isEmpty) }
        let run = try await BackendContract.run(BackendContract.Target(
            name: "Emby fake",
            makeBackend: { server.backend(kind: .emby) },
            user: "alex", password: "secret", pageSize: 2,
            expectedSegments: SkipSegments(intro: .seconds(5) ..< .seconds(65))))

        #expect(run.titles.count == 5)
        #expect(server.reports.count == 4)
        #expect(server.reports.allSatisfy { $0.playSessionID == "play-1" })
        #expect(server.isLeftAsFound)
    }

    @Test func siloStubMeetsTheContract() async throws {
        let server = SiloContractStub()
        defer { #expect(server.unrouted.isEmpty) }
        let run = try await BackendContract.run(BackendContract.Target(
            name: "Silo stub",
            makeBackend: { server.backend() },
            user: "alex", password: "secret", pageSize: 2,
            expectedSegments: SkipSegments(intro: .seconds(5) ..< .seconds(65)),
            prepareCleanup: BackendContract.removeSiloHistory))

        #expect(run.pages == 3)
        #expect(run.titles.map(\.id) == SiloContractStub.movieIDs)
        #expect(run.route.method == .directPlay)
        #expect(run.session == PlaybackSessionHandle(rawValue: SiloContractStub.sessionID))
        // Only the open started a session: the offer read the watch answer and nothing else.
        #expect(server.starts == 1)
        // Progress is sequenced and the stop carries the next number and a lowercase stop id.
        #expect(server.progress.map(\.sequence) == [1, 2])
        #expect(server.progress.map(\.position) == [12, 14])
        let stop = try #require(server.stop)
        #expect(stop.sequence == 3)
        #expect(stop.position == 15)
        #expect(stop.stopID == stop.stopID.lowercased())
        #expect(server.isLeftAsFound)
    }

    @Test func plexStubMeetsTheContract() async throws {
        let server = PlexContractStub()
        defer { #expect(server.unrouted.isEmpty) }
        let run = try await BackendContract.run(BackendContract.Target(
            name: "Plex stub",
            makeBackend: { server.backend() },
            user: "", password: "", pageSize: 2,
            expectedSegments: SkipSegments(intro: .seconds(5) ..< .seconds(65), credits: .seconds(5_000) ..< .seconds(5_400)),
            signIn: { backend in
                backend.connection.accessToken = PlexContractStub.token
                return "1"
            }))

        #expect(run.pages == 3)
        #expect(run.titles.map(\.id) == PlexContractStub.movieIDs)
        #expect(run.route.method == .directPlay)
        #expect(run.route.url.path == "/library/parts/1100/1700000000/file.mkv")
        #expect(run.route.url.query?.contains("X-Plex-Token=\(PlexContractStub.token)") == true)
        // Each report went out once, in milliseconds, under the session the open started.
        let handle = try #require(run.session)
        #expect(server.timelines.map(\.state) == ["playing", "playing", "paused", "stopped"])
        #expect(server.timelines.map(\.time) == [0, 12_000, 14_000, 15_000])
        #expect(server.timelines.allSatisfy { $0.sessionID == handle.rawValue && $0.duration == 5_400_000 })
        #expect(server.isLeftAsFound)
    }
}

// MARK: - Live

@Suite("Backend contract, live", .serialized)
@MainActor
struct BackendContractLiveTests {
    @Test(.enabled(if: JellyfinContractLiveConfig.current != nil))
    func jellyfinMeetsTheContract() async throws {
        let config = try #require(JellyfinContractLiveConfig.current)
        try await BackendContract.run(BackendContract.Target(
            name: "Jellyfin",
            makeBackend: {
                let client = JellyfinClient()
                client.baseURL = config.url
                return JellyfinBackend(client: client)
            },
            user: config.user, password: config.password, pageSize: 50))
    }

    @Test(.enabled(if: EmbyLiveConfig.current != nil))
    func embyMeetsTheContract() async throws {
        let config = try #require(EmbyLiveConfig.current)
        try await BackendContract.run(BackendContract.Target(
            name: "Emby",
            makeBackend: {
                let client = JellyfinClient()
                client.baseURL = config.url
                client.serverKind = .emby
                return JellyfinBackend(client: client)
            },
            user: config.user, password: config.password, pageSize: 50))
    }

    /// One title per page, so every page after the first goes by cursor on the small test library.
    @Test(.enabled(if: SiloLiveConfig.current != nil))
    func siloMeetsTheContract() async throws {
        let config = try #require(SiloLiveConfig.current)
        try await BackendContract.run(BackendContract.Target(
            name: "Silo",
            makeBackend: {
                let client = SiloClient()
                client.baseURL = config.url
                return SiloBackend(client: client, serverID: "contract")
            },
            user: config.user, password: config.password, pageSize: 1,
            prepareCleanup: BackendContract.removeSiloHistory))
    }
}

extension BackendContractLiveTests {
    /// The owner's token on the local test server. The movie library holds two titles, so one per
    /// page. Positions under 60 s leave no resume point on Plex, so the run's 15 s leave none.
    @Test(.enabled(if: PlexAccountLiveConfig.current != nil && PlexLiveServer.url != nil))
    func plexMeetsTheContract() async throws {
        let config = try #require(PlexAccountLiveConfig.current)
        let url = try #require(PlexLiveServer.url)
        try await BackendContract.run(BackendContract.Target(
            name: "Plex",
            makeBackend: {
                let client = PlexClient(deviceID: "sodalite-contract-" + UUID().uuidString)
                client.baseURL = url
                client.rememberedProfile = { UserProfile(id: $0, name: "sodaliteplexa", serverID: "c5b5b46d3741cb6dfd0e5aafcbbd95003b2fac6b",
                                                         hasPassword: nil, avatar: nil, permissions: nil) }
                return PlexBackend(client: client, serverID: "c5b5b46d3741cb6dfd0e5aafcbbd95003b2fac6b")
            },
            user: "", password: "", pageSize: 1,
            signIn: { backend in
                backend.connection.accessToken = config.ownerToken
                return "910126640"
            }))
    }
}

nonisolated struct JellyfinContractLiveConfig: Sendable {
    let url: URL
    let user: String
    let password: String

    static var current: JellyfinContractLiveConfig? {
        let env = ProcessInfo.processInfo.environment
        guard let raw = env["SODALITE_JELLYFIN_URL"], let url = URL(string: raw),
              let user = env["SODALITE_JELLYFIN_USER"] else { return nil }
        return JellyfinContractLiveConfig(url: url, user: user, password: env["SODALITE_JELLYFIN_PASSWORD"] ?? "")
    }
}

private nonisolated struct ContractHistory: Decodable, Sendable {
    nonisolated struct Watch: Decodable, Sendable { let mediaItemId: String? }
    nonisolated struct Entry: Decodable, Sendable { let watch: Watch? }
    let items: [Entry]
}

private nonisolated struct ContractHistoryRemoval: Encodable, Sendable {
    nonisolated struct Target: Encodable, Sendable { let contentId: String }
    let targets: [Target]
}
