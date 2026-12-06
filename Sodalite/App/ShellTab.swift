import SwiftUI

/// A place in the navigation shell: one of the app's own tabs, or a library the viewer pinned as a
/// tab of its own (tvOS and iPad). `AppTab` stays the closed set the settings, the sync payloads and the
/// optional-tab probes reason about; only the shell and its selection know about libraries.
enum ShellTab: Hashable, Sendable {
    case app(AppTab)
    case library(PinnedLibraryTab)
    /// The iPhone bar's own More slot, holding the tabs that do not fit (`PhoneTabBar`). Never stored,
    /// never ordered, and never on tvOS, the iPad or the Mac.
    case more

    // So the shells and their policies keep writing `.home` and `.settings`.
    static let home = ShellTab.app(.home)
    static let favorites = ShellTab.app(.favorites)
    static let myMedia = ShellTab.app(.myMedia)
    static let liveTV = ShellTab.app(.liveTV)
    static let music = ShellTab.app(.music)
    static let catalog = ShellTab.app(.catalog)
    static let search = ShellTab.app(.search)
    static let downloads = ShellTab.app(.downloads)
    static let settings = ShellTab.app(.settings)
    static let profiles = ShellTab.app(.profiles)

    /// The iPhone bar has no room for pins, and the Mac's sidebar is not the bar they were asked for.
    /// On iOS pins come with the iPad bar, see `usesIPadBar`.
    @MainActor
    static func supportsLibraryTabs(horizontal: UserInterfaceSizeClass?, vertical: UserInterfaceSizeClass?) -> Bool {
        #if os(tvOS)
        true
        #elseif os(iOS)
        usesIPadBar(horizontal: horizontal, vertical: vertical)
        #else
        false
        #endif
    }

    #if os(iOS)
    /// The iPad bar (pins, Settings as a gear at the trailing end) goes to every screen with iPad
    /// room in both directions, not only to the iPad. The iPhone Duo's inner display is a phone
    /// idiom with regular size classes and got the iPhone bar (Sodalite#263). A large iPhone held
    /// sideways is regular wide but compact tall, so it keeps the iPhone bar.
    @MainActor
    static func usesIPadBar(horizontal: UserInterfaceSizeClass?, vertical: UserInterfaceSizeClass?) -> Bool {
        usesIPadBar(isPad: UIDevice.current.userInterfaceIdiom == .pad, horizontal: horizontal, vertical: vertical)
    }
    #endif

    nonisolated static func usesIPadBar(isPad: Bool, horizontal: UserInterfaceSizeClass?,
                                        vertical: UserInterfaceSizeClass?) -> Bool {
        isPad || (horizontal == .regular && vertical == .regular)
    }

    var appTab: AppTab? {
        if case .app(let tab) = self { tab } else { nil }
    }

    var systemImage: String {
        switch self {
        case .app(let tab): tab.systemImage
        case .library(let library): library.systemImage
        case .more: "ellipsis"
        }
    }

    var title: Text {
        switch self {
        case .app(let tab): Text(tab.labelKey)
        case .library(let library): Text(verbatim: library.name)
        case .more: Text("tab.more")
        }
    }
}

/// A library pinned as a tab. Name and type are kept with the pin, so the bar is complete on the
/// first frame instead of waiting for the library list; the settings screen refreshes them.
struct PinnedLibraryTab: Codable, Hashable, Sendable {
    let serverID: String?
    let libraryID: String
    var name: String
    var collectionType: String?

    init(library: MediaLibrary) {
        serverID = library.serverID
        libraryID = library.id
        name = library.name
        collectionType = library.collectionType
    }

    /// The same identity `MediaLibrary.originKey` gives the library.
    var originKey: String { "\(serverID ?? "")|\(libraryID)" }

    var library: MediaLibrary {
        MediaLibrary(id: libraryID, name: name, collectionType: collectionType, serverID: serverID)
    }

    var systemImage: String {
        switch library.type {
        case .movies: "film"
        case .tvshows: "play.tv"
        case .homevideos: "video"
        case .boxsets: "square.stack"
        case .playlists: "list.bullet"
        default: "square.grid.2x2"
        }
    }
}
