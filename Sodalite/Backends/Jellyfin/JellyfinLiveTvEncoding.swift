import Foundation

/// How a guide filter reaches Jellyfin's channel list. Only favourites are a server-side
/// question, see `GuideFilter.serverScope`.
enum JellyfinLiveTvEncoding {
    static func queryItems(for filter: GuideFilter) -> [URLQueryItem] {
        filter.serverScope ? [URLQueryItem(name: "IsFavorite", value: "true")] : []
    }
}

extension GuideFilter.Category {
    /// The program flag. Jellyfin applies these correctly to `/LiveTv/Programs` only.
    nonisolated var queryName: String {
        switch self {
        case .sports: "IsSports"
        case .kids: "IsKids"
        case .news: "IsNews"
        case .movies: "IsMovie"
        }
    }
}
