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
}
