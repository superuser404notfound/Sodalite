import Foundation

/// Home's Next Up and Continue Watching on Emby (Sodalite#51), kept apart from the service so the
/// rules can be tested without a server.
///
/// Measured on Emby 4.10.2: `/Shows/NextUp` without `SeriesId` is always empty, and with one it
/// returns the episode in progress first. The played-episode list comes from
/// `HomeUpcoming.recentlyPlayedQuery`, the one the Upcoming row reads. Resume can carry unstarted next episodes (plezy saw it on
/// 4.9.5).
enum EmbyNextUp {
    /// Series asked per Home load. Upcoming only looks at the 20 most recent ones, and Next Up shows 16.
    static let seriesCap = 24
    /// Per-series requests in flight at once, so the row does not crowd out artwork and other rows.
    static let batchSize = 6

    /// Distinct series in the order their latest episode was watched.
    static func seriesOrder(_ episodes: [JellyfinItemDTO], limit: Int) -> [String] {
        var seen = Set<String>()
        var order: [String] = []
        for episode in episodes {
            guard let id = episode.seriesId, !id.isEmpty, seen.insert(id).inserted else { continue }
            order.append(id)
            if order.count == limit { break }
        }
        return order
    }

    static func assemble(_ perSeries: [(Int, JellyfinItemDTO?)]) -> [JellyfinItemDTO] {
        perSeries.sorted { $0.0 < $1.0 }.compactMap(\.1)
    }

    static func dropInProgress(_ response: JellyfinItemsResponseDTO) -> JellyfinItemsResponseDTO {
        let kept = response.items.filter { !isInProgress($0) }
        return JellyfinItemsResponseDTO(
            items: kept,
            totalRecordCount: max(0, response.totalRecordCount - (response.items.count - kept.count))
        )
    }

    static func resumableOnly(_ response: JellyfinItemsResponseDTO) -> JellyfinItemsResponseDTO {
        let kept = response.items.filter(isInProgress)
        return JellyfinItemsResponseDTO(
            items: kept,
            totalRecordCount: max(0, response.totalRecordCount - (response.items.count - kept.count))
        )
    }

    private static func isInProgress(_ item: JellyfinItemDTO) -> Bool {
        (item.userData?.playbackPositionTicks ?? 0) > 0
    }
}
