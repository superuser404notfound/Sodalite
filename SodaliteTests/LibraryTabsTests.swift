import Foundation
import SwiftUI
import Testing
@testable import Sodalite

/// Libraries pinned as tabs of their own (tvOS, Discord 2026-10-23).
@Suite("Library tabs", .serialized)
@MainActor
struct LibraryTabsTests {
    private func scratch(_ name: String) -> UserDefaults {
        let suite = "libraryTabs.\(name)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    private let movies = MediaLibrary(id: "lib1", name: "Movies", collectionType: "movies", serverID: "srv")

    @Test("a pin carries the library's identity and type")
    func pinIdentity() {
        let pin = PinnedLibraryTab(library: movies)
        #expect(pin.originKey == movies.originKey)
        #expect(pin.library.type == .movies)
        #expect(pin.library.id == "lib1")
        #expect(ShellTab.library(pin).systemImage == "film")
    }

    @Test("pins survive a relaunch, in order, per profile")
    func persistence() {
        let defaults = scratch("persist")
        let shows = MediaLibrary(id: "lib2", name: "Shows", collectionType: "tvshows", serverID: "srv")
        let pins = [PinnedLibraryTab(library: shows), PinnedLibraryTab(library: movies)]
        AppearancePreferences(store: defaults, scope: "srv:a").setPinnedLibraryTabs(pins)
        #expect(AppearancePreferences(store: defaults, scope: "srv:a").pinnedLibraryTabs == pins)
        #expect(AppearancePreferences(store: defaults, scope: "srv:b").pinnedLibraryTabs.isEmpty)
    }

    @Test("the profile record carries pins, and a record without them changes nothing")
    func sync() {
        let defaults = scratch("sync")
        let source = AppearancePreferences(store: defaults, scope: "srv:a")
        source.setPinnedLibraryTabs([PinnedLibraryTab(library: movies)])
        let payload = ProfileAppearancePayload(collecting: source, stamp: .now)

        let target = AppearancePreferences(store: defaults, scope: "srv:b")
        payload.apply(to: target)
        #expect(target.pinnedLibraryTabs == source.pinnedLibraryTabs)

        var older = payload
        older.pinnedLibraryTabs = nil
        target.setPinnedLibraryTabs([])
        older.apply(to: target)
        #expect(target.pinnedLibraryTabs.isEmpty)
    }

    @Test("the iPad bar follows the size classes, not only the idiom (Sodalite#263)")
    func iPadBarBySizeClass() {
        // iPhone Duo inner display: phone idiom, regular both ways.
        #expect(ShellTab.usesIPadBar(isPad: false, horizontal: .regular, vertical: .regular))
        // Any iPhone upright, and a Pro Max or a Duo's outer display held sideways.
        #expect(!ShellTab.usesIPadBar(isPad: false, horizontal: .compact, vertical: .regular))
        #expect(!ShellTab.usesIPadBar(isPad: false, horizontal: .regular, vertical: .compact))
        #expect(!ShellTab.usesIPadBar(isPad: false, horizontal: nil, vertical: nil))
        // The iPad keeps it in every window, as before.
        #expect(ShellTab.usesIPadBar(isPad: true, horizontal: .compact, vertical: .regular))
    }

    @Test("a library tab opens the grid its My Media tile opens")
    func gridQuery() {
        let movieQuery = MyMediaLibraries.gridQuery(for: movies, grouping: .system)
        #expect(movieQuery.parent == "lib1")
        #expect(movieQuery.kinds == [.movie])

        let boxSets = MediaLibrary(id: "bs", name: "Collections", collectionType: "boxsets")
        #expect(MyMediaLibraries.gridQuery(for: boxSets, grouping: .system).parent == nil)

        let home = MediaLibrary(id: "hv", name: "Home Videos", collectionType: "homevideos")
        #expect(MyMediaLibraries.gridQuery(for: home, grouping: .system).recursive == false)
    }
}
