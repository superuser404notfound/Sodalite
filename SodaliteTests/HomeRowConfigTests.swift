import Testing
import Foundation
@testable import Sodalite

/// A fresh install and the Customize "Reset to default" button must land on the same home page.
/// Both used to diverge on multi-library servers because only reconciliation applied the
/// per-library default; now both go through `applyingDefaultLayout`. These tests pin that parity,
/// and that a saved layout never gets the default applied behind its back.
@MainActor
struct HomeRowConfigTests {
    private func library(_ id: String, _ name: String, _ type: String) -> MediaLibrary {
        MediaLibrary(id: id, name: name, collectionType: type)
    }

    /// Reconciling the fresh-install default against a multi-library server must equal what
    /// "Reset to default" produces for the same discovered libraries.
    @Test func freshInstallMatchesResetOnMultiLibraryServer() {
        let libraries = [
            library("m1", "Movies A", "movies"),
            library("m2", "Movies B", "movies"),
            library("t1", "Shows", "tvshows"),
        ]
        let fresh = HomeRowConfig.reconciled(
            stored: HomeRowConfig.defaultConfig(), libraries: libraries, isFreshInstall: true
        )
        let reset = HomeRowConfig.resetToDefault(current: fresh)
        #expect(fresh == reset)
    }

    /// Single-library servers were already consistent; guard against regressing that.
    @Test func freshInstallMatchesResetOnSingleLibraryServer() {
        let libraries = [library("m1", "Movies", "movies")]
        let fresh = HomeRowConfig.reconciled(
            stored: HomeRowConfig.defaultConfig(), libraries: libraries, isFreshInstall: true
        )
        let reset = HomeRowConfig.resetToDefault(current: fresh)
        #expect(fresh == reset)
    }

    /// A type with several libraries opens on one row per library, standing where the aggregated
    /// row stood; the aggregated row goes off. A type with one library keeps the aggregated row.
    @Test func freshInstallSplitsATypeWithSeveralLibraries() {
        let libraries = [
            library("m1", "Movies", "movies"),
            library("m2", "TMDB Trending", "movies"),
            library("t1", "Shows", "tvshows"),
        ]
        let fresh = HomeRowConfig.reconciled(
            stored: HomeRowConfig.defaultConfig(), libraries: libraries, isFreshInstall: true
        )
        let ordered = fresh.sorted { $0.sortOrder < $1.sortOrder }

        #expect(fresh.first { $0.type == .latestMovies }?.isEnabled == false)
        #expect(fresh.first { $0.type == .latestShows }?.isEnabled == true)
        let perLibrary = fresh.filter { $0.type == .libraryLatest && $0.libraryType == .movies }
        #expect(perLibrary.map(\.libraryID) == ["m1", "m2"])
        #expect(perLibrary.allSatisfy { $0.isEnabled })
        // The single show library is offered but stays off beside Latest Shows.
        #expect(fresh.first { $0.libraryID == "t1" }?.isEnabled == false)

        let anchor = ordered.firstIndex { $0.type == .latestMovies }!
        #expect(ordered[anchor + 1].libraryID == "m1")
        #expect(ordered[anchor + 2].libraryID == "m2")
        #expect(ordered[anchor + 3].type == .latestShows)
        #expect(ordered.map(\.sortOrder) == Array(0..<ordered.count))
    }

    /// Without a word from the server, one movies and one shows library split nothing: the
    /// aggregated rows stay on and the per-library rows wait in Customize, switched off.
    @Test func freshInstallWithOneLibraryPerTypeKeepsTheAggregates() {
        let libraries = [library("m1", "Movies", "movies"), library("t1", "Shows", "tvshows")]
        let fresh = HomeRowConfig.reconciled(
            stored: HomeRowConfig.defaultConfig(), libraries: libraries, isFreshInstall: true
        )
        #expect(fresh.filter { $0.type != .libraryLatest } == HomeRowConfig.defaultConfig())
        #expect(fresh.filter { $0.type == .libraryLatest }.allSatisfy { !$0.isEnabled })
    }

    // MARK: - The server's own Home (Jellyfin and Emby "Display on home screen")

    /// A first layout follows the server: each library it shows gets its row, also a single one,
    /// one it leaves out stays off, and the aggregated row goes off. Shows here have no word from
    /// the server and keep the plain default.
    @Test func freshInstallFollowsTheServersHome() {
        let libraries = [
            library("m1", "Movies For You", "movies"),
            library("m2", "Old Movies", "movies"),
            library("t1", "Shows", "tvshows"),
        ]
        let fresh = HomeRowConfig.reconciled(
            stored: HomeRowConfig.defaultConfig(), libraries: libraries,
            shownOnServer: ["m1": true, "m2": false], isFreshInstall: true
        )
        let ordered = fresh.sorted { $0.sortOrder < $1.sortOrder }
        let anchor = ordered.firstIndex { $0.type == .latestMovies }!

        #expect(ordered[anchor].isEnabled == false)
        #expect(ordered[anchor + 1].libraryID == "m1")
        #expect(ordered[anchor + 1].isEnabled)
        #expect(ordered[anchor + 2].libraryID == "m2")
        #expect(!ordered[anchor + 2].isEnabled)
        #expect(fresh.first { $0.type == .latestShows }?.isEnabled == true)
        #expect(fresh.first { $0.libraryID == "t1" }?.isEnabled == false)
        #expect(HomeRowConfig.reconciled(stored: fresh, libraries: libraries) == fresh)
    }

    @Test func aSingleLibraryTheServerShowsReplacesTheAggregate() {
        let libraries = [library("m1", "Movies For You", "movies")]
        let fresh = HomeRowConfig.reconciled(
            stored: HomeRowConfig.defaultConfig(), libraries: libraries,
            shownOnServer: ["m1": true], isFreshInstall: true
        )
        #expect(fresh.first { $0.type == .latestMovies }?.isEnabled == false)
        #expect(fresh.first { $0.libraryID == "m1" }?.isEnabled == true)
    }

    /// A saved layout never reads the server on its own.
    @Test func aSavedLayoutIgnoresTheServersHome() {
        let libraries = [library("m1", "Movies For You", "movies")]
        let saved = HomeRowConfig.reconciled(
            stored: HomeRowConfig.defaultConfig(), libraries: libraries, shownOnServer: ["m1": true]
        )
        #expect(saved.first { $0.type == .latestMovies }?.isEnabled == true)
        #expect(saved.first { $0.libraryID == "m1" }?.isEnabled == false)
    }

    @Test func resetFollowsTheServerLikeAFreshInstall() {
        let libraries = [library("m1", "A", "movies"), library("t1", "B", "tvshows")]
        let shown = ["m1": true, "t1": false]
        let fresh = HomeRowConfig.reconciled(
            stored: HomeRowConfig.defaultConfig(), libraries: libraries,
            shownOnServer: shown, isFreshInstall: true
        )
        #expect(HomeRowConfig.resetToDefault(current: fresh, shownOnServer: shown) == fresh)
    }

    /// "Match server" lays the server's choice over a saved layout and leaves every other row,
    /// its custom title included, as it was.
    @Test func matchServerTouchesOnlyWhatTheServerSpokeFor() {
        let libraries = [library("m1", "Movies For You", "movies"), library("t1", "Series For You", "tvshows")]
        var saved = HomeRowConfig.reconciled(stored: HomeRowConfig.defaultConfig(), libraries: libraries)
        let favorites = saved.firstIndex { $0.type == .favorites }!
        saved[favorites].isEnabled.toggle()
        let movies = saved.firstIndex { $0.libraryID == "m1" }!
        saved[movies].customTitle = "Picks"

        let shown = ["m1": true]
        #expect(HomeRowConfig.canMatchServerHome(saved, shownOnServer: shown))
        let matched = HomeRowConfig.matchingServerHome(saved, shownOnServer: shown)

        #expect(matched.first { $0.libraryID == "m1" }?.isEnabled == true)
        #expect(matched.first { $0.libraryID == "m1" }?.customTitle == "Picks")
        #expect(matched.first { $0.type == .latestMovies }?.isEnabled == false)
        #expect(matched.first { $0.type == .latestShows }?.isEnabled == true)
        #expect(matched.first { $0.libraryID == "t1" }?.isEnabled == false)
        #expect(matched.first { $0.type == .favorites }?.isEnabled == saved[favorites].isEnabled)
        #expect(HomeRowConfig.matchingServerHome(matched, shownOnServer: shown) == matched)
        // Nothing left to do, so the button goes away.
        #expect(!HomeRowConfig.canMatchServerHome(matched, shownOnServer: shown))
    }

    /// Match server flips switches only; a row the user moved stays where it is.
    @Test func matchServerKeepsTheOrderTheUserSet() {
        let libraries = [library("m1", "Kids", "movies")]
        var saved = HomeRowConfig.reconciled(stored: HomeRowConfig.defaultConfig(), libraries: libraries)
        let kids = saved.firstIndex { $0.libraryID == "m1" }!
        saved[kids].sortOrder = -1

        let matched = HomeRowConfig.matchingServerHome(saved, shownOnServer: ["m1": true])

        #expect(matched.map(\.id) == saved.map(\.id))
        #expect(matched.map(\.sortOrder) == saved.map(\.sortOrder))
        #expect(matched.first { $0.libraryID == "m1" }?.isEnabled == true)
    }

    /// A server that shows none of a type's libraries does not count: Reset keeps that type's
    /// aggregated row instead of leaving Home without one.
    @Test func aServerThatShowsNoneOfATypeLeavesTheAggregateOn() {
        let libraries = [library("m1", "A", "movies")]
        let shown = ["m1": false]
        let fresh = HomeRowConfig.reconciled(
            stored: HomeRowConfig.defaultConfig(), libraries: libraries,
            shownOnServer: shown, isFreshInstall: true
        )
        #expect(fresh.first { $0.type == .latestMovies }?.isEnabled == true)
        #expect(!HomeRowConfig.canMatchServerHome(fresh, shownOnServer: shown))
    }

    @Test func matchServerIsOfferedOnlyWithAWordFromTheServer() {
        let saved = HomeRowConfig.reconciled(
            stored: HomeRowConfig.defaultConfig(), libraries: [library("m1", "A", "movies")]
        )
        #expect(!HomeRowConfig.canMatchServerHome(saved, shownOnServer: [:]))
        #expect(HomeRowConfig.matchingServerHome(saved, shownOnServer: [:]) == saved)
    }

    /// Jellyfin answers the view ids without dashes; the settings may hold them with dashes.
    @Test func serverExcludesMatchLibrariesWithoutDashesOrCase() {
        var a = library("f137a2dd21bbc1b99aa5c0f6bf02a805", "A", "movies")
        a.serverID = "s1"
        var b = library("0c41907140d802bb58430fed7e2cd79e", "B", "movies")
        b.serverID = "s1"
        var other = library("x", "C", "movies")
        other.serverID = "s2"
        let shown = ServerHomeLatest.shown(
            [a, b, other],
            excludedByServer: ["s1": ["F137A2DD-21BB-C1B9-9AA5-C0F6BF02A805"]],
            fallbackServerID: "s1"
        )
        #expect(shown == [a.id: false, b.id: true])
    }

    /// Two Combine servers can mint one id for the same path; the row is on when either shows it.
    @Test func aSharedLibraryIDIsShownWhenEitherServerShowsIt() {
        var a = library("same", "A", "movies")
        a.serverID = "s1"
        var b = library("same", "B", "movies")
        b.serverID = "s2"
        let shown = ServerHomeLatest.shown(
            [a, b], excludedByServer: ["s1": ["same"], "s2": []], fallbackServerID: "s1"
        )
        #expect(shown == ["same": true])
    }

    @Test func theUserConfigurationDecodesTheExcludes() throws {
        func decode(_ json: String) throws -> [String]? {
            try JSONDecoder().decode(JellyfinUserConfigurationDTO.self, from: Data(json.utf8)).latestItemsExcludes
        }
        #expect(try decode(#"{"Id":"u","Configuration":{"LatestItemsExcludes":["a","b"],"OrderedViews":[]}}"#) == ["a", "b"])
        #expect(try decode(#"{"Id":"u"}"#) == nil)
        // A shape it does not expect costs the hint, never the decode.
        #expect(try decode(#"{"Id":"u","Configuration":{"LatestItemsExcludes":[1,2]}}"#) == nil)
        #expect(try decode(#"{"Id":"u","Configuration":"odd"}"#) == nil)
    }

    /// A saved layout that meets a second library gets the new row switched off, so nothing on an
    /// existing Home moves.
    @Test func savedLayoutGetsNewPerLibraryRowsDisabled() {
        let libraries = [
            library("m1", "Movies A", "movies"),
            library("m2", "Movies B", "movies"),
            library("t1", "Shows A", "tvshows"),
            library("t2", "Shows B", "tvshows"),
        ]
        let saved = HomeRowConfig.reconciled(stored: HomeRowConfig.defaultConfig(), libraries: libraries)

        #expect(saved.first { $0.type == .latestMovies }?.isEnabled == true)
        #expect(saved.first { $0.type == .latestShows }?.isEnabled == true)
        let perLibrary = saved.filter { $0.type == .libraryLatest }
        #expect(perLibrary.count == 4)
        #expect(perLibrary.allSatisfy { !$0.isEnabled })
    }

    /// The fresh layout is saved by its first reconcile, and every later load reconciles it as a
    /// saved layout; that pass must leave it alone.
    @Test func freshLayoutIsStableOnTheNextReconcile() {
        let libraries = [
            library("m1", "Movies A", "movies"),
            library("m2", "Movies B", "movies"),
        ]
        let fresh = HomeRowConfig.reconciled(
            stored: HomeRowConfig.defaultConfig(), libraries: libraries, isFreshInstall: true
        )
        #expect(HomeRowConfig.reconciled(stored: fresh, libraries: libraries) == fresh)
    }

    /// Vanished libraries drop their per-library row; surviving ones keep their user toggle.
    @Test func reconcileDropsVanishedLibraryRows() {
        let libraries = [
            library("m1", "Movies A", "movies"),
            library("m2", "Movies B", "movies"),
            library("m3", "Movies C", "movies"),
        ]
        var stored = HomeRowConfig.reconciled(stored: HomeRowConfig.defaultConfig(), libraries: libraries)
        // User enables one per-library row.
        if let idx = stored.firstIndex(where: { $0.type == .libraryLatest && $0.libraryID == "m1" }) {
            stored[idx].isEnabled = true
        }
        // One library is removed server-side.
        let after = HomeRowConfig.reconciled(stored: stored, libraries: Array(libraries.prefix(2)))
        let dynamic = after.filter { $0.type == .libraryLatest }
        #expect(dynamic.map(\.libraryID) == ["m1", "m2"])
        #expect(dynamic.first?.isEnabled == true)
    }

    /// A row type added in a later app version must reach users who already have a persisted
    /// config: reconciliation used to append only `.libraryLatest`, so a new static row was
    /// unreachable short of Reset to default.
    @Test func reconcileAppendsMissingStaticRowType() {
        var stored = HomeRowConfig.defaultConfig()
        stored.removeAll { $0.type == .topRatedMovies }
        #expect(!stored.contains { $0.type == .topRatedMovies })

        let after = HomeRowConfig.reconciled(stored: stored, libraries: [])

        let restored = after.first { $0.type == .topRatedMovies }
        #expect(restored != nil)
        #expect(restored?.isEnabled == HomeRowType.topRatedMovies.defaultEnabled)
    }

    /// The appended row must not disturb what the user configured: an off-by-default row they
    /// enabled stays enabled, and nobody's sortOrder shifts.
    @Test func reconcileAppendingPreservesExistingRowState() {
        var stored = HomeRowConfig.defaultConfig()
        stored.removeAll { $0.type == .topRatedMovies }
        if let idx = stored.firstIndex(where: { $0.type == .recentlyAdded }) {
            stored[idx].isEnabled = true
        }
        if let idx = stored.firstIndex(where: { $0.type == .favorites }) {
            stored[idx].isEnabled = false
        }
        let before = stored

        let after = HomeRowConfig.reconciled(stored: stored, libraries: [])

        for old in before {
            let survivor = after.first { $0.id == old.id }
            #expect(survivor?.isEnabled == old.isEnabled)
            #expect(survivor?.sortOrder == old.sortOrder)
        }
        // Appended at the end, after the highest existing sortOrder.
        let appended = after.first { $0.type == .topRatedMovies }
        #expect((appended?.sortOrder ?? -1) > (before.map(\.sortOrder).max() ?? -1))
    }

    /// Reconciliation runs on every load; a second pass over its own output must be a no-op,
    /// else the persisted config churns and sortOrder drifts on each launch.
    @Test func reconcileIsIdempotentAfterAppending() {
        var stored = HomeRowConfig.defaultConfig()
        stored.removeAll { $0.type == .topRatedMovies }
        let libraries = [library("m1", "Movies", "movies")]

        let once = HomeRowConfig.reconciled(stored: stored, libraries: libraries)
        let twice = HomeRowConfig.reconciled(stored: once, libraries: libraries)
        #expect(once == twice)
    }
}
