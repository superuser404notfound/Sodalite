import Foundation

/// Which server software answers at an address (Sodalite#51). Emby and Jellyfin share most of the
/// API since the fork, and Silo speaks Jellyfin's through a compatibility layer, so all three run
/// through the same client; the services branch on this where they stopped being the same.
nonisolated enum ServerKind: String, Codable, Sendable, Hashable {
    case jellyfin
    case emby
    case silo

    /// From `/System/Info/Public`. Jellyfin names itself in `ProductName`; Emby 4.9 and 4.10 send
    /// no `ProductName` at all but always send `RemoteAddresses`, and number their versions
    /// `4.x.y.z`. Anything else is treated as Jellyfin, which is what every server was before.
    /// Silo answers exactly like Jellyfin here, so it takes a second look, see `refined`.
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

    /// Silo's `/System/Info/Public` says "Jellyfin Server" with an emulated 12.1.0. The anonymous
    /// `/Branding/Configuration` is where it gives itself away: a fixed `LoginDisclaimer` that no
    /// setting changes ("Silo provides Jellyfin-compatible app support. ..."). Jellyfin sends the
    /// admin's own text there, usually none.
    static func refined(_ kind: ServerKind, loginDisclaimer: String?) -> ServerKind {
        guard kind == .jellyfin, let loginDisclaimer else { return kind }
        return loginDisclaimer.hasPrefix(siloDisclaimerPrefix) ? .silo : kind
    }

    static let siloDisclaimerPrefix = "Silo provides Jellyfin-compatible app support"

    /// The viewer's own 0 to 10 score (Sodalite#48). Emby 4.10.2 accepts a `Rating` write and a like,
    /// but neither ever comes back in UserData (measured), so on Emby the button would only lie.
    /// Silo answers a `Rating` write with 400.
    var supportsUserRating: Bool { self == .jellyfin }

    /// Emby has no Quick Connect, only Emby Connect through its own cloud. Silo has it, and it is
    /// the easy way in there: the approver picks the profile.
    var offersQuickConnect: Bool { self != .emby }

    /// Silo's `/Items` takes `Studios=` names, switches to a recursive search and then never applies
    /// them, so a studio or streaming tile listed the whole library (measured 2026-11-28). It only
    /// filters by `StudioIds`.
    var filtersByStudioName: Bool { self != .silo }

    /// What the library grid's filter menu can send this server and get applied.
    var filterSupport: FilterSupport { self == .silo ? .silo : .full }

    /// `EnableRewatching` on Next Up. Silo does not read it.
    var supportsRewatchingNextUp: Bool { self != .silo }

    /// `SortBy=Runtime`. Silo does not know the key and falls back to its default order.
    var sortsByRuntime: Bool { self != .silo }

    var displayName: String {
        switch self {
        case .jellyfin: "Jellyfin"
        case .emby: "Emby"
        case .silo: "Silo"
        }
    }
}

/// Which library filters a server applies. Jellyfin and Emby take all of them. Silo accepts the
/// subtitle, trailer, extras, theme, resolution, disc type and series status parameters and ignores
/// them, and it ORs a genre tile's `Genres` names with the menu's `GenreIds`, where Jellyfin wants
/// both (all measured 2026-11-28).
nonisolated struct FilterSupport: Sendable, Hashable {
    /// `HasSubtitles`, `HasTrailer`, `HasSpecialFeature`, `HasThemeSong`, `HasThemeVideo`, `IsHd`,
    /// `Is4K`, `Is3D`, `VideoTypes`, `SeriesStatus`, `Tags`.
    var detailFlags: Bool
    /// A `Genres` name and `GenreIds` in one query both have to match.
    var genreNamesAndIDsCombine: Bool

    static let full = FilterSupport(detailFlags: true, genreNamesAndIDsCombine: true)
    static let silo = FilterSupport(detailFlags: false, genreNamesAndIDsCombine: false)
}
