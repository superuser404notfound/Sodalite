import Foundation

/// Whether a show still airs. `other` keeps a word the server sent that the app has no case for,
/// spelled as it came, so the detail panel can still print it.
nonisolated enum SeriesStatus: Codable, Hashable, Sendable {
    case continuing
    case ended
    case other(String)
}
