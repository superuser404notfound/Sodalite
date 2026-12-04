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
        members.contains { $0.kind == .series }
    }
}
