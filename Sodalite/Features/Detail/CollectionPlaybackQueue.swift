import Foundation

/// Queue construction shared by a collection's Play and Shuffle actions.
enum CollectionPlaybackQueue {
    /// Leaf video types only; a nested series or folder has no playable source (Sodalite#53).
    static let playableTypes: Set<MediaKind> = [.movie, .episode]

    /// First entry that is not fully watched, or 0 when the collection is finished or empty.
    static func startIndex(playedFlags: [Bool]) -> Int {
        playedFlags.firstIndex(of: false) ?? 0
    }

    static func playable(_ items: [MediaItem]) -> [MediaItem] {
        items.filter { playableTypes.contains($0.kind) }
    }

    /// A show in the collection plays as its episodes (Sodalite#266), which the flat member list does
    /// not hold, so the queue needs a request of its own. A collection of films plays its members.
    static func expandsShows(_ members: [MediaItem]) -> Bool {
        members.contains { $0.kind == .series || $0.kind == .season }
    }

    /// Puts the expanded queue (release order) in the order the page lists the members. A collection
    /// listed by release keeps a show's episodes between the films by air date. In any other order
    /// each show plays whole at its own place. What belongs to no member comes from a collection
    /// inside this one and plays at the first such place, or last.
    static func arranged(_ expanded: [MediaItem], like members: [MediaItem]) -> [MediaItem] {
        let expanded = inShowOrder(playable(expanded))
        guard !readsByRelease(members) else { return expanded }

        let byID = Dictionary(expanded.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let bySeries = Dictionary(grouping: expanded.filter { $0.kind == .episode }) { $0.seriesId ?? "" }
        let bySeason = Dictionary(grouping: expanded.filter { $0.kind == .episode }) { $0.seasonId ?? "" }
        var queue: [MediaItem] = []
        var placed = Set<String>()
        func place(_ items: [MediaItem]) {
            queue += items.filter { placed.insert($0.id).inserted }
        }
        let named = Set(members.map(\.id))
        let nested = expanded.filter { item in
            ![item.id, item.seriesId, item.seasonId].contains { $0.map(named.contains) == true }
        }
        for member in members {
            switch member.kind {
            case .series: place(bySeries[member.id] ?? [])
            case .season: place(bySeason[member.id] ?? [])
            case .boxSet: place(nested)
            default: place(playable([byID[member.id] ?? member]))
            }
        }
        place(expanded)
        return queue
    }

    /// Whether the members run from oldest to newest. Release dates decide, years only where fewer
    /// than two members have one: a year-only film has no exact place among full dates. A list that
    /// says too little to tell counts as its own order, so Play follows the page.
    static func readsByRelease(_ members: [MediaItem]) -> Bool {
        guard members.count > 1 else { return true }
        let dates = members.compactMap(\.premiere)
        if dates.count > 1 { return ascends(dates) }
        let years = members.compactMap { member in
            member.productionYear ?? member.premiere.map { Calendar(identifier: .gregorian).component(.year, from: $0) }
        }
        return years.count > 1 && ascends(years)
    }

    private static func ascends<Value: Comparable>(_ values: [Value]) -> Bool {
        zip(values, values.dropFirst()).allSatisfy { $0 <= $1 }
    }

    /// The queue comes in release order, which puts an episode without an air date ahead of every
    /// film. Each show's episodes keep the places the server gave them but take them in season and
    /// episode order, so the show still starts where its first air date puts it and plays in order.
    /// Specials and episodes without numbers stay where they are.
    static func inShowOrder(_ queue: [MediaItem]) -> [MediaItem] {
        func numbered(_ item: MediaItem) -> Bool {
            item.kind == .episode && item.seriesId != nil
                && (item.parentIndexNumber ?? 0) > 0 && item.indexNumber != nil
        }
        var result = queue
        let slotsBySeries = Dictionary(grouping: queue.indices.filter { numbered(queue[$0]) }) { queue[$0].seriesId ?? "" }
        for slots in slotsBySeries.values {
            let ordered = slots.map { queue[$0] }.sorted {
                ($0.parentIndexNumber ?? 0, $0.indexNumber ?? 0) < ($1.parentIndexNumber ?? 0, $1.indexNumber ?? 0)
            }
            for (slot, episode) in zip(slots, ordered) { result[slot] = episode }
        }
        return result
    }
}
