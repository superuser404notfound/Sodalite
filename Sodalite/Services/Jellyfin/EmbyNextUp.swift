import Foundation

/// Home's Next Up and Continue Watching on Emby (Sodalite#51), kept apart from the service so the
/// rules can be tested without a server.
///
/// Measured on Emby 4.10.2: `/Shows/NextUp` without `SeriesId` is always empty, and with one it
/// returns the episode in progress first. Resume can carry unstarted next episodes (plezy saw it on
/// 4.9.5).
enum EmbyNextUp {
    /// Episodes the user finished, newest first. Several per series is normal, so the page is
    /// larger than the row.
    static func recentlyPlayedQuery(limit: Int) -> ItemQuery {
        var query = ItemQuery(fields: "")
        query.includeItemTypes = [.episode]
        query.filters = ["IsPlayed"]
        query.sortBy = "DatePlayed"
        query.sortOrder = "Descending"
        query.limit = max(limit * 4, 40)
        return query
    }

    /// Distinct series in the order their latest episode was watched.
    static func seriesOrder(_ episodes: [JellyfinItem], limit: Int) -> [String] {
        var seen = Set<String>()
        var order: [String] = []
        for episode in episodes {
            guard let id = episode.seriesId, !id.isEmpty, seen.insert(id).inserted else { continue }
            order.append(id)
            if order.count == limit { break }
        }
        return order
    }

    static func assemble(_ perSeries: [(Int, JellyfinItem?)]) -> [JellyfinItem] {
        perSeries.sorted { $0.0 < $1.0 }.compactMap(\.1)
    }

    static func dropInProgress(_ response: JellyfinItemsResponse) -> JellyfinItemsResponse {
        let kept = response.items.filter { !isInProgress($0) }
        return JellyfinItemsResponse(
            items: kept,
            totalRecordCount: max(0, response.totalRecordCount - (response.items.count - kept.count))
        )
    }

    static func resumableOnly(_ response: JellyfinItemsResponse) -> JellyfinItemsResponse {
        let kept = response.items.filter(isInProgress)
        return JellyfinItemsResponse(
            items: kept,
            totalRecordCount: max(0, response.totalRecordCount - (response.items.count - kept.count))
        )
    }

    private static func isInProgress(_ item: JellyfinItem) -> Bool {
        (item.userData?.playbackPositionTicks ?? 0) > 0
    }
}
