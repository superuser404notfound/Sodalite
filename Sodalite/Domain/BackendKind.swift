import Foundation

/// Which backend implementation talks to a server. Emby is a dialect of the Jellyfin backend,
/// so it is not a case here; `ServerKind` stays the finer detail inside it.
nonisolated enum BackendKind: String, Sendable, Hashable {
    case jellyfin
    case silo
}

extension ServerKind {
    nonisolated var backend: BackendKind {
        switch self {
        case .jellyfin, .emby: .jellyfin
        }
    }
}
