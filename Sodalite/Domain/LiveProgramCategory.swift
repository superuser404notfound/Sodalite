import Foundation

/// Live TV "Übersicht" category rows (mirrors Jellyfin's "Programme"). Each case is a boolean filter
/// on the server's recommended programs; declaration order is on-screen row order.
nonisolated enum LiveProgramCategory: String, CaseIterable, Identifiable, Sendable {
    case airing
    case series
    case movies
    case sports
    case kids
    case news

    var id: String { rawValue }
}
