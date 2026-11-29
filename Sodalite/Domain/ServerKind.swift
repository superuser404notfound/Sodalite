import Foundation

/// Which server software answers at an address (Sodalite#51). Emby and Jellyfin share most of the
/// API since the fork, so both run through the same client; the services branch on this where the
/// two stopped being the same.
nonisolated enum ServerKind: String, Codable, Sendable, Hashable {
    case jellyfin
    case emby

    /// A kind a later build knows and this one does not reads as Jellyfin, so one record never
    /// fails the whole server list it sits in.
    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = ServerKind(rawValue: raw) ?? .jellyfin
    }

    /// From `/System/Info/Public`. Jellyfin names itself in `ProductName`; Emby 4.9 and 4.10 send
    /// no `ProductName` at all but always send `RemoteAddresses`, and number their versions
    /// `4.x.y.z`. Anything else is treated as Jellyfin, which is what every server was before.
    static func detect(productName: String?, version: String?, hasRemoteAddresses: Bool) -> ServerKind {
        if let productName {
            let lowered = productName.lowercased()
            if lowered.contains("jellyfin") { return .jellyfin }
            if lowered.contains("emby") { return .emby }
        }
        if hasRemoteAddresses { return .emby }
        if let version {
            let parts = version.split(separator: ".")
            if parts.count == 4, parts.first == "4" { return .emby }
        }
        return .jellyfin
    }

    var displayName: String {
        switch self {
        case .jellyfin: "Jellyfin"
        case .emby: "Emby"
        }
    }
}

extension ServerKind {
    nonisolated var backend: BackendKind {
        switch self {
        case .jellyfin, .emby: .jellyfin
        }
    }
}
