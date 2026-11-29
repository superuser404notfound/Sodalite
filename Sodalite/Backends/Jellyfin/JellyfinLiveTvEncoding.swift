import Foundation

/// How a guide filter reaches Jellyfin's channel list. Only favourites are a server-side
/// question, see `GuideFilter.serverScope`.
enum JellyfinLiveTvEncoding {
    static func queryItems(for filter: GuideFilter) -> [URLQueryItem] {
        filter.serverScope ? [URLQueryItem(name: "IsFavorite", value: "true")] : []
    }
}
