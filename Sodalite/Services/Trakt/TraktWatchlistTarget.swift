import Foundation

/// A movie or show the watchlist button can add, whether it sits in the library or only in Seerr.
nonisolated struct TraktWatchlistTarget: Sendable, Hashable {
    let kind: TraktListItem.Kind
    let ids: TraktIDs
    let title: String?
    let year: Int?

    init?(kind: TraktListItem.Kind, ids: TraktIDs, title: String?, year: Int?) {
        guard !ids.isEmpty else { return nil }
        self.kind = kind
        self.ids = ids
        self.title = title
        self.year = year
    }

    /// A library movie or series. Anything else has no watchlist entry on Trakt.
    @MainActor init?(item: MediaItem) {
        let kind: TraktListItem.Kind
        switch item.kind {
        case .movie: kind = .movie
        case .series: kind = .show
        default: return nil
        }
        guard let ids = TraktIDs(item: item) else { return nil }
        self.init(kind: kind, ids: ids, title: item.name, year: item.productionYear)
    }

    /// A Seerr title. Seerr always knows the TMDB id; the detail adds IMDb and, for a show, TVDB.
    init?(seerrType: SeerrMediaType, tmdbID: Int, externalIDs: SeerrExternalIds?, title: String?, year: Int?) {
        let kind: TraktListItem.Kind
        switch seerrType {
        case .movie: kind = .movie
        case .tv: kind = .show
        default: return nil
        }
        let ids = TraktIDs(imdb: externalIDs?.imdbId, tmdb: tmdbID, tvdb: kind == .show ? externalIDs?.tvdbId : nil)
        self.init(kind: kind, ids: ids, title: title, year: year)
    }
}
