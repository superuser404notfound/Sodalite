import Testing
import Foundation
@testable import Sodalite

/// The watchlist button on Seerr pages: a Seerr title maps onto Trakt's ids, and a movie and a show
/// that share a TMDB number stay two titles.
@Suite(.timeLimit(.minutes(3)))
struct TraktWatchlistTargetTests {

    @Test func seerrMovieCarriesTMDBAndIMDbButNoTVDB() throws {
        let target = try #require(TraktWatchlistTarget(
            seerrType: .movie, tmdbID: 603,
            externalIDs: SeerrExternalIds(tvdbId: 99, imdbId: "tt0133093"),
            title: "The Matrix", year: 1999))
        #expect(target.kind == .movie)
        #expect(target.ids == TraktIDs(imdb: "tt0133093", tmdb: 603))
        #expect(target.title == "The Matrix")
        #expect(target.year == 1999)
    }

    @Test func seerrShowCarriesTVDB() throws {
        let target = try #require(TraktWatchlistTarget(
            seerrType: .tv, tmdbID: 1399,
            externalIDs: SeerrExternalIds(tvdbId: 121361, imdbId: "tt0944947"),
            title: "Game of Thrones", year: 2011))
        #expect(target.kind == .show)
        #expect(target.ids == TraktIDs(imdb: "tt0944947", tmdb: 1399, tvdb: 121361))
    }

    @Test func seerrTitleWithoutExternalIDsStillHasTMDB() throws {
        let target = try #require(TraktWatchlistTarget(
            seerrType: .movie, tmdbID: 42, externalIDs: nil, title: nil, year: nil))
        #expect(target.ids == TraktIDs(tmdb: 42))
    }

    @Test func personAndUnknownHaveNoTarget() {
        #expect(TraktWatchlistTarget(seerrType: .person, tmdbID: 1, externalIDs: nil, title: nil, year: nil) == nil)
        #expect(TraktWatchlistTarget(seerrType: .unknown, tmdbID: 1, externalIDs: nil, title: nil, year: nil) == nil)
    }

    @Test func sameTMDBNumberOfAnotherKindIsNotOnTheList() {
        let movie = TraktListItem(kind: .movie, ids: TraktIDs(tmdb: 1399), title: nil, year: nil, posterURL: nil)
        let snapshot = TraktListsSnapshot(watchlist: [movie])
        #expect(snapshot.isOnWatchlist(TraktIDs(tmdb: 1399), kind: .movie))
        #expect(!snapshot.isOnWatchlist(TraktIDs(tmdb: 1399), kind: .show))
    }

    @Test func anySharedIDMatchesWithinOneKind() {
        let show = TraktListItem(kind: .show, ids: TraktIDs(imdb: "TT0944947", tvdb: 121361), title: nil, year: nil, posterURL: nil)
        let snapshot = TraktListsSnapshot(watchlist: [show])
        #expect(snapshot.isOnWatchlist(TraktIDs(imdb: "tt0944947", tmdb: 1399), kind: .show))
        #expect(!snapshot.isOnWatchlist(TraktIDs(tmdb: 1399), kind: .show))
    }
}
