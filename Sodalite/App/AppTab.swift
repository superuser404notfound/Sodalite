import SwiftUI

enum AppTab: String, CaseIterable, Sendable {
    case home
    /// Sodalite#270. The favorites grid and the library tiles of Home's two rows, as tabs of their
    /// own. Off until the viewer turns them on (`isOptIn`).
    case favorites
    case myMedia
    case liveTV
    case music
    case catalog
    case search
    /// Sodalite#81, iOS only, and only while the profile has downloads.
    case downloads
    case settings
    /// tvOS only, and only while the server has more than one remembered profile: the profile
    /// picker as a tab after Settings, so switching does not go through Settings.
    case profiles

    /// Home is the landing tab and Settings the only route back to the settings screen on tvOS,
    /// so hiding either would strand the user. Everything else is the user's choice (Sodalite#62).
    var isHideable: Bool {
        switch self {
        case .home, .settings, .profiles: false
        case .favorites, .myMedia, .liveTV, .catalog, .search, .music, .downloads: true
        }
    }

    /// Tabs a viewer switches on rather than off. Every other tab shows until it is hidden, these
    /// stay away until they are shown (`AppearancePreferences.enabledTabs`), so an update does not
    /// drop two new tabs into everyone's bar.
    var isOptIn: Bool {
        self == .favorites || self == .myMedia
    }

    /// The switchable tabs, in the order the settings screen lists them.
    static var hideableCases: [AppTab] {
        #if os(iOS)
        allCases.filter(\.isHideable)
        #else
        allCases.filter { $0.isHideable && $0 != .downloads }
        #endif
    }

    var labelKey: LocalizedStringKey {
        switch self {
        case .home: "tab.home"
        case .favorites: "home.favorites"
        case .myMedia: "home.myMedia"
        case .liveTV: "tab.liveTV"
        case .catalog: "tab.catalog"
        case .search: "tab.search"
        case .music: "tab.music"
        case .downloads: "tab.downloads"
        case .settings: "tab.settings"
        case .profiles: "settings.profile.switchTo"
        }
    }

    var systemImage: String {
        switch self {
        case .home: "house"
        case .favorites: "heart"
        case .myMedia: "rectangle.grid.2x2"
        case .liveTV: "tv"
        case .catalog: "film.stack"
        case .search: "magnifyingglass"
        case .music: "music.note"
        case .downloads: "arrow.down.circle"
        case .settings: "gearshape"
        case .profiles: "person.crop.circle"
        }
    }
}

// MARK: - Optional tabs

/// Live TV and Music exist only on servers that offer them, so the tab set is probed per server
/// and assembled here. One function, because the three probe sites (server switch, login
/// completion, outage recovery) each carried their own copy of the same assembly and drifted
/// apart (Sodalite#141).
extension AppTab {
    /// The tabs every server has. The probed set is built by inserting into this. The opt-in tabs
    /// are not part of it: they join at display time (`withOptInTabs`), like Downloads.
    static var baseTabs: [AppTab] {
        allCases.filter { $0 != .music && $0 != .liveTV && $0 != .downloads && $0 != .profiles && !$0.isOptIn }
    }

    /// Order: Home, [Live TV,] [Music,] Catalog, Search, [Downloads,] Settings. The media tabs sit
    /// together after Home, so the bar keeps its order whichever server offers them (Sodalite#85).
    static func probedTabs(hasLiveTV: Bool, hasMusic: Bool, hasDownloads: Bool = false) -> [AppTab] {
        var tabs = baseTabs
        if hasLiveTV, let homeIndex = tabs.firstIndex(of: .home) {
            tabs.insert(.liveTV, at: homeIndex + 1)
        }
        if hasMusic, let catalogIndex = tabs.firstIndex(of: .catalog) {
            tabs.insert(.music, at: catalogIndex)
        }
        return withDownloads(tabs, hasDownloads: hasDownloads)
    }

    /// Sodalite#81. Inserted at display time rather than by the probe sites: a download finishing
    /// must not re-run a server probe, and on tvOS nothing downloads, so this never touches its bar.
    static func withDownloads(_ tabs: [AppTab], hasDownloads: Bool) -> [AppTab] {
        #if os(iOS)
        guard hasDownloads, !tabs.contains(.downloads) else { return tabs }
        var tabs = tabs
        tabs.insert(.downloads, at: tabs.firstIndex(of: .settings) ?? tabs.endIndex)
        return tabs
        #else
        return tabs
        #endif
    }

    /// Sodalite#270. Favorites and My Media right after Home, where their rows sit on Home. Inserted
    /// at display time, because they are no server property and the probe sites never see them.
    /// Whether one is shown is the hidden-tab filter's call, which reads `enabledTabs` for them.
    static func withOptInTabs(_ tabs: [AppTab]) -> [AppTab] {
        let missing = allCases.filter { $0.isOptIn && !tabs.contains($0) }
        guard !missing.isEmpty else { return tabs }
        var tabs = tabs
        tabs.insert(contentsOf: missing, at: tabs.firstIndex(of: .home).map { $0 + 1 } ?? 0)
        return tabs
    }

    /// Appended at display time like Downloads: remembered profiles and saved servers are not a
    /// server property, so the probe sites never see them. `canSwitch` is true with a second
    /// profile on this server or a second saved server, since the page also holds the server card.
    static func withProfiles(_ tabs: [AppTab], canSwitch: Bool) -> [AppTab] {
        #if os(tvOS)
        guard canSwitch, !tabs.contains(.profiles) else { return tabs }
        return tabs + [.profiles]
        #else
        return tabs
        #endif
    }
}
