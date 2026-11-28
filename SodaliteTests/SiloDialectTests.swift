import Foundation
import Testing
@testable import Sodalite

/// The rules for Silo's Jellyfin compatibility layer (Sodalite#51). Every "measured" in the Silo
/// code was measured against a local Silo built from `Silo-Server/silo-server` on 2026-11-28.
@Suite("Silo dialect")
@MainActor
struct SiloDialectTests {

    // MARK: Detection

    @Test("only Silo's fixed login disclaimer turns a Jellyfin answer into Silo")
    func detection() {
        let silo = "Silo provides Jellyfin-compatible app support. Silo is not affiliated with or endorsed by the Jellyfin project."
        #expect(ServerKind.refined(.jellyfin, loginDisclaimer: silo) == .silo)
        #expect(ServerKind.refined(.jellyfin, loginDisclaimer: nil) == .jellyfin)
        #expect(ServerKind.refined(.jellyfin, loginDisclaimer: "") == .jellyfin)
        // An admin's own disclaimer that mentions Silo somewhere is still Jellyfin.
        #expect(ServerKind.refined(.jellyfin, loginDisclaimer: "Welcome to the Silo family server") == .jellyfin)
        // Emby is decided by its public info alone.
        #expect(ServerKind.refined(.emby, loginDisclaimer: silo) == .emby)
    }

    @Test("a missed branding answer never turns a known Silo back into Jellyfin")
    func noDowngrade() {
        #expect(DependencyContainer.probedKind(stored: .silo, probed: .jellyfin) == .silo)
        #expect(DependencyContainer.probedKind(stored: .jellyfin, probed: .silo) == .silo)
        #expect(DependencyContainer.probedKind(stored: .jellyfin, probed: .emby) == .emby)
        #expect(DependencyContainer.probedKind(stored: .silo, probed: .emby) == .emby)
    }

    @Test("Silo's public info alone reads as Jellyfin")
    func publicInfo() throws {
        let json = #"{"LocalAddress":"http://127.0.0.1:8096","ServerName":"Silo","Version":"12.1.0","ProductName":"Jellyfin Server","Id":"b2d9e6c9-1237-5add-a687-5dae547ece33","StartupWizardCompleted":true}"#
        let info = try JSONDecoder().decode(JellyfinPublicServerInfo.self, from: Data(json.utf8))
        #expect(info.kind == .jellyfin)
        let branding = #"{"LoginDisclaimer":"Silo provides Jellyfin-compatible app support. Silo is not affiliated with or endorsed by the Jellyfin project.","SplashscreenEnabled":false}"#
        let disclaimer = try JSONDecoder().decode(JellyfinBrandingConfiguration.self, from: Data(branding.utf8)).loginDisclaimer
        #expect(ServerKind.refined(info.kind, loginDisclaimer: disclaimer) == .silo)
    }

    @Test("a stored Silo keeps its kind")
    func storedServerKind() throws {
        let silo = JellyfinServer(id: "s", name: "Silo", internalURL: URL(string: "http://10.0.0.4:8096"), externalURL: nil, kind: .silo)
        let round = try JSONDecoder().decode(JellyfinServer.self, from: JSONEncoder().encode(silo))
        #expect(round.kind == .silo)
    }

    @Test("what Silo can and cannot do")
    func capabilities() {
        #expect(!ServerKind.silo.supportsUserRating)
        #expect(ServerKind.silo.offersQuickConnect)
        #expect(!ServerKind.silo.filtersByStudioName)
        #expect(!ServerKind.silo.supportsRewatchingNextUp)
        #expect(!ServerKind.silo.sortsByRuntime)
        #expect(ServerKind.silo.filterSupport == .silo)
        // Jellyfin and Emby are untouched.
        for kind in [ServerKind.jellyfin, .emby] {
            #expect(kind.filtersByStudioName)
            #expect(kind.supportsRewatchingNextUp)
            #expect(kind.sortsByRuntime)
            #expect(kind.filterSupport == .full)
        }
        #expect(LibrarySortKey.menuChoices(for: .silo) == [.title, .releaseDate, .dateAdded, .rating])
        #expect(LibrarySortKey.menuChoices(for: .jellyfin) == LibrarySortKey.menuChoices)
    }

    // MARK: Requests

    @Test("a series page asks Silo with EnableResumable on, Jellyfin's Next Up stays off")
    func seriesNextUp() {
        let silo = JellyfinEndpoint.siloSeriesNextUp(userID: "u", seriesID: "s", limit: 1)
        #expect(silo.path == "/Shows/NextUp")
        #expect(silo.queryItems?.first { $0.name == "EnableResumable" }?.value == "true")
        #expect(silo.queryItems?.first { $0.name == "SeriesId" }?.value == "s")
        let jellyfin = JellyfinEndpoint.nextUp(userID: "u", seriesID: "s", limit: 1, rewatching: false)
        #expect(jellyfin.queryItems?.first { $0.name == "EnableResumable" }?.value == "false")
    }

    @Test("the branding probe is anonymous and short")
    func brandingEndpoint() {
        #expect(JellyfinEndpoint.brandingConfiguration.path == "/Branding/Configuration")
        #expect(!JellyfinEndpoint.brandingConfiguration.requiresAuth)
        #expect(JellyfinEndpoint.brandingConfiguration.timeoutInterval == 3)
    }

    @Test("subtitle sidecars go out in the four formats Silo serves")
    func subtitleFormats() {
        #expect(SiloDialect.subtitleRouteFormat(forCodec: "subrip") == "srt")
        #expect(SiloDialect.subtitleRouteFormat(forCodec: "SSA") == "ass")
        #expect(SiloDialect.subtitleRouteFormat(forCodec: "ass") == "ass")
        #expect(SiloDialect.subtitleRouteFormat(forCodec: "webvtt") == "vtt")
        #expect(SiloDialect.subtitleRouteFormat(forCodec: "mov_text") == "vtt")
        // Picture subtitles keep their name; Silo has no file for them either way.
        #expect(SiloDialect.subtitleRouteFormat(forCodec: "pgssub") == "pgssub")
        // Jellyfin's own mapping did not change.
        #expect(JellyfinPlaybackService.subtitleRouteFormat(forCodec: "ssa") == "ssa")
    }

    // MARK: Watched order

    private func episode(_ id: String, lastPlayed: String?) throws -> JellyfinItem {
        var json = #"{"Id":"\#(id)","Name":"\#(id)","Type":"Episode""#
        if let lastPlayed {
            json += #","UserData":{"PlaybackPositionTicks":0,"PlayCount":1,"IsFavorite":false,"Played":true,"LastPlayedDate":"\#(lastPlayed)"}"#
        }
        json += "}"
        return try JSONDecoder().decode(JellyfinItem.self, from: Data(json.utf8))
    }

    @Test("DatePlayed is rebuilt from LastPlayedDate, newest first, unplayed last")
    func lastPlayedOrder() throws {
        let response = JellyfinItemsResponse(items: [
            try episode("added-last", lastPlayed: "2026-11-01T10:00:00.0000000Z"),
            try episode("never", lastPlayed: nil),
            try episode("watched-today", lastPlayed: "2026-11-28T18:22:19.549655Z"),
            try episode("watched-yesterday", lastPlayed: "2026-11-27T09:00:00Z"),
        ], totalRecordCount: 40)
        let ordered = SiloDialect.lastPlayedFirst(response, limit: 3)
        #expect(ordered.items.map(\.id) == ["watched-today", "watched-yesterday", "added-last"])
        #expect(ordered.totalRecordCount == 40)
    }

    @Test("only the first page of a DatePlayed list is rebuilt")
    func lastPlayedScope() {
        var query = ItemQuery(fields: "")
        query.sortBy = "DatePlayed"
        query.sortOrder = "Descending"
        query.limit = 12
        #expect(SiloDialect.sortsByLastPlayed(query))
        query.sortBy = "DatePlayed,SortName"
        #expect(SiloDialect.sortsByLastPlayed(query))
        query.startIndex = 200
        #expect(!SiloDialect.sortsByLastPlayed(query))
        query.startIndex = nil
        query.limit = 0
        #expect(!SiloDialect.sortsByLastPlayed(query))
        query.limit = nil
        #expect(!SiloDialect.sortsByLastPlayed(query))
        query.limit = 12
        query.sortOrder = "Ascending"
        #expect(!SiloDialect.sortsByLastPlayed(query))
        query.sortOrder = "Descending"
        query.sortBy = "SortName"
        #expect(!SiloDialect.sortsByLastPlayed(query))
    }

    @Test("studio names map to Silo's ids case-blind, the first spelling wins")
    func studioDirectory() {
        let directory = SiloDialect.studioDirectory([
            NamedItem(id: "1", name: "Alpha Pictures"),
            NamedItem(id: "2", name: "alpha pictures"),
            NamedItem(id: "3", name: "Netflix"),
        ])
        #expect(directory["alpha pictures"] == "1")
        #expect(directory["netflix"] == "3")
    }

    // MARK: Filter menu

    private func facets(_ support: FilterSupport) -> LibraryFacets {
        var server = ServerFacets()
        server.genres = ["Drama", "Comedy"]
        server.genreIDs = ["drama": "g1", "comedy": "g2"]
        server.support = support
        return LibraryFacets.merge([(serverID: "s", facets: server)])
    }

    @Test("on Silo the menu hides what Silo ignores")
    func visibleGroups() {
        var movies = ItemQuery(fields: "")
        movies.includeItemTypes = [.movie, .series]
        let silo = LibraryFilterGroups.visible(for: movies, facets: facets(.silo))
        #expect(!silo.contains(.features))
        #expect(!silo.contains(.videoType))
        #expect(!silo.contains(.seriesStatus))
        #expect(silo.contains(.genres))
        let jellyfin = LibraryFilterGroups.visible(for: movies, facets: facets(.full))
        #expect(jellyfin.contains(.features) && jellyfin.contains(.videoType) && jellyfin.contains(.seriesStatus))

        // A genre tile can only take more genres where tile and menu both have to match.
        var genreTile = movies
        genreTile.genres = ["Drama"]
        #expect(!LibraryFilterGroups.visible(for: genreTile, facets: facets(.silo)).contains(.genres))
        #expect(LibraryFilterGroups.visible(for: genreTile, facets: facets(.full)).contains(.genres))
    }

    @Test("a Silo server drops out of a filter it would ignore instead of answering unfiltered")
    func appliedDropsOut() throws {
        let query = ItemQuery(fields: "")
        var server = ServerFacets()
        server.support = .silo
        var selection = LibraryFilterSelection()
        selection.videoTypes = [.uhd]
        #expect(selection.applied(to: query, facets: server) == nil)
        server.support = .full
        #expect(try #require(selection.applied(to: query, facets: server)).is4K == true)
        // Before the facets are in, the server's kind decides.
        #expect(selection.applied(to: query, facets: nil, fallbackSupport: .silo) == nil)
        #expect(selection.applied(to: query, facets: nil) != nil)

        var genre = LibraryFilterSelection()
        genre.genres = ["Comedy"]
        var tile = query
        tile.genres = ["Drama"]
        var silo = ServerFacets()
        silo.genreIDs = ["comedy": "g2"]
        silo.support = .silo
        #expect(genre.applied(to: tile, facets: silo) == nil)
        // Without a tile genre the id goes out on Silo as on Jellyfin.
        #expect(try #require(genre.applied(to: query, facets: silo)).genreIDs == ["g2"])
    }
}
