import Foundation

/// Which backend implementation talks to a server. Emby is a dialect of the Jellyfin backend,
/// so it is not a case here; `ServerKind` stays the finer detail inside it.
nonisolated enum BackendKind: String, Codable, Sendable, Hashable {
    case jellyfin
    case silo
    case plex

    /// Same rule as `ServerKind`: an unknown name reads as Jellyfin instead of failing the record.
    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = BackendKind(rawValue: raw) ?? .jellyfin
    }
}
