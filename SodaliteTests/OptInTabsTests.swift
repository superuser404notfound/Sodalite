import Foundation
import Testing
@testable import Sodalite

/// Sodalite#270: Favorites and My Media as tabs of their own, off until the viewer turns them on.
@Suite("Opt-in tabs", .serialized)
@MainActor
struct OptInTabsTests {
    private func scratch(_ name: String) -> UserDefaults {
        let suite = "optInTabs.\(name)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    @Test("the two tabs sit right after Home, ahead of the probed ones")
    func placement() {
        let probed = AppTab.probedTabs(hasLiveTV: true, hasMusic: true)
        #expect(!probed.contains(.favorites))
        #expect(!AppTab.baseTabs.contains(.myMedia))
        #expect(AppTab.withOptInTabs(probed).prefix(4) == [.home, .favorites, .myMedia, .liveTV])
        // Idempotent: a second pass adds nothing.
        #expect(AppTab.withOptInTabs(AppTab.withOptInTabs(probed)) == AppTab.withOptInTabs(probed))
    }

    @Test("switching one on shows it, and only that one")
    func enabling() {
        let store = scratch("enable")
        let prefs = AppearancePreferences(store: store)
        prefs.setEnabledTabs([.favorites])
        #expect(!prefs.isTabHidden(.favorites))
        #expect(prefs.isTabHidden(.myMedia))

        let reloaded = AppearancePreferences(store: store)
        #expect(reloaded.enabledTabs == [.favorites])
    }

    @Test("hiding never reaches an opt-in tab, and enabling never reaches a regular one")
    func setsStayApart() {
        let prefs = AppearancePreferences(store: scratch("apart"))
        prefs.setHiddenTabs([.favorites, .catalog])
        #expect(prefs.hiddenTabs == [.catalog])
        prefs.setEnabledTabs([.catalog, .myMedia])
        #expect(prefs.enabledTabs == [.myMedia])
        #expect(!prefs.isTabHidden(.myMedia))
        #expect(prefs.isTabHidden(.catalog))
    }

    @Test("a tab only a newer build knows stays switched on through this build's edits")
    func unknownNamesSurvive() {
        let prefs = AppearancePreferences(store: scratch("unknown"))
        prefs.setEnabledTabNames(["favorites", "watchlist"])
        prefs.setEnabledTabs([.myMedia])
        #expect(prefs.enabledTabNames == ["myMedia", "watchlist"])
    }

    @Test("both tabs can be ordered like any other")
    func orderKeys() {
        #expect(TabOrder.key(for: AppTab.favorites) == "favorites")
        #expect(TabOrder.key(for: AppTab.myMedia) == "myMedia")
        let bar: [ShellTab] = [.home, .favorites, .myMedia, .search, .settings]
        #expect(TabOrder.arrange(bar, by: ["search", "myMedia", "favorites"])
            == [.home, .search, .myMedia, .favorites, .settings])
    }

    @Test("the profile record carries the switch, and a record without it changes nothing")
    func syncPayload() throws {
        let source = AppearancePreferences(store: scratch("syncSource"))
        source.setEnabledTabs([.favorites, .myMedia])
        let payload = ProfileAppearancePayload(collecting: source, stamp: Date(timeIntervalSince1970: 1))
        let decoded = try JSONDecoder().decode(
            ProfileAppearancePayload.self, from: try JSONEncoder().encode(payload)
        )
        #expect(decoded.enabledTabNames == ["favorites", "myMedia"])

        let target = AppearancePreferences(store: scratch("syncTarget"))
        decoded.apply(to: target)
        #expect(target.enabledTabs == [.favorites, .myMedia])

        // An older build's record has no field: the tabs stay as they are.
        var older = decoded
        older.enabledTabNames = nil
        target.setEnabledTabs([.myMedia])
        older.apply(to: target)
        #expect(target.enabledTabs == [.myMedia])
    }

    @Test("the favorites tab and the row's Show All share one list, one cache slot and one sort")
    func favoritesRoute() {
        let routes = LibraryGridRoutes(
            sources: [], cacheIdentity: CacheIdentity(serverID: "srv", userID: "u"), sortScope: "srv:u"
        )
        let tab = routes.favorites()
        #expect(tab.query == HomeShowAll.favoritesGrid.query)
        #expect(tab.query.favoriteOnly == true)
        #expect(tab.cacheScope?.key == FilterCacheKey.Home.row(HomeRowType.favorites.rawValue))
        #expect(tab.sortScope == LibrarySortScope.homeRow(HomeRowType.favorites.rawValue, scope: "srv:u"))
        #expect(tab.sources == nil)
    }

    // MARK: The iPhone bar's own More

    @Test("five tabs fit the iPhone bar, and no More slot appears")
    func phoneBarFits() {
        let tabs: [ShellTab] = [.home, .liveTV, .music, .catalog, .search]
        let split = PhoneTabBar.split(tabs)
        #expect(split.bar == tabs)
        #expect(split.overflow.isEmpty)
    }

    @Test("past five, Search keeps its place and the rest goes behind More in bar order")
    func phoneBarOverflows() {
        let tabs: [ShellTab] = [.home, .favorites, .myMedia, .liveTV, .music, .catalog, .search]
        let split = PhoneTabBar.split(tabs)
        #expect(split.bar == [.home, .favorites, .myMedia, .search, .more])
        #expect(split.overflow == [.liveTV, .music, .catalog])
    }

    @Test("a viewer who moved Search first keeps it first, and a bar without Search keeps four tabs")
    func phoneBarSearchPlacement() {
        let moved: [ShellTab] = [.home, .search, .favorites, .myMedia, .liveTV, .catalog]
        #expect(PhoneTabBar.split(moved).bar == [.home, .search, .favorites, .myMedia, .more])
        #expect(PhoneTabBar.split(moved).overflow == [.liveTV, .catalog])

        let noSearch: [ShellTab] = [.home, .favorites, .myMedia, .liveTV, .music, .catalog]
        #expect(PhoneTabBar.split(noSearch).bar == [.home, .favorites, .myMedia, .liveTV, .more])
        #expect(PhoneTabBar.split(noSearch).overflow == [.music, .catalog])
    }

    @Test("More is never stored or ordered")
    func moreHasNoOrderKey() {
        #expect(TabOrder.key(for: ShellTab.more) == nil)
    }

    // MARK: Grid cards fit their column

    @Test("a grid card shrinks into a narrower column and never grows past its size")
    func cardFitsItsColumn() {
        let poster = CGSize(width: 120, height: 180)
        #expect(MediaCard.fitted(poster, into: 112) == CGSize(width: 112, height: 168))
        #expect(MediaCard.fitted(poster, into: 125) == poster)
        #expect(MediaCard.fitted(poster, into: nil) == poster)
        #expect(MediaCard.fitted(poster, into: 0) == poster)
    }
}
