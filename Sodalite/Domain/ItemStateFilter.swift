import Foundation

/// Per-user state an item list can be narrowed to.
nonisolated enum ItemStateFilter: Hashable, Sendable {
    case played, unplayed, favorite, resumable
}
