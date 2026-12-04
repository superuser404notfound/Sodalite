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
