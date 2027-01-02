import SwiftUI

#if os(tvOS)

/// The tvOS navigation shell when the viewer keeps the top bar: the bar Sodalite draws itself, over
/// the selected tab's content. It does what the system `TabView` did, measured against it in the
/// tvOS 26 simulator, and only the bar's look changes:
///
/// - focus on a tab selects it, and an up-press from the content lands on the selected tab;
/// - the bar rides up with the page's scroll, one point per point, and comes back with it;
/// - a tab's page is built the first time focus rests on it (`ShellPageSwitch.waitsToBuild`) and kept
///   from then on, so walking the bar builds nothing it only passes, and a page keeps its scroll and
///   its stack;
/// - Menu leaves the content for the bar, then the bar for Home, then the app (`SidebarExitPolicy`).
struct TopBarShell<Content: View>: View {
    let tabs: [ShellTab]
    @Binding var selectedTab: ShellTab
    @ViewBuilder let content: (ShellTab) -> Content

    @FocusState private var focus: TopBarFocus?
    @Environment(\.resetFocus) private var resetFocus
    /// Mirrors the focus, so the Menu policy and the bar's offset can ask where it is without reading
    /// `@FocusState` mid-update.
    @State private var focusIsInBar = false
    @Namespace private var shellFocus
    /// Tabs whose page exists. A page is built on its first visit, the way `TabView` built it.
    @State private var builtTabs: Set<ShellTab> = []
    /// Per tab, because each page asks for itself: a detail left open in one tab must not hide the
    /// bar over another.
    @State private var chromeHidden: [ShellTab: Bool] = [:]
    /// Not `@State` values: a scroll writes here every frame, and only the bar may redraw for it.
    @State private var ride = ShellBarRide()
    /// Bumped per tab when Menu brings the viewer up to the bar, which the page answers by
    /// scrolling to its top (see `drivesShellBar`).
    @State private var scrollToTopRequests: [ShellTab: Int] = [:]
    /// Bumped per tab when a click on the bar hands focus to the page (see `shellPageFocusRequest`).
    @State private var pageFocusRequests: [ShellTab: Int] = [:]
    /// The page on screen. It trails `selectedTab` by one update so the switch can run in an
    /// animation that knows its direction, including the first visit that builds the page.
    @State private var shownTab: ShellTab?
    /// Shows a page that does not exist yet once focus has rested on its tab.
    @State private var pendingBuild: Task<Void, Never>?
    /// Where the arriving page comes from, see `ShellPageSwitch`.
    @State private var switchDirection: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var selectedHidesChrome: Bool { chromeHidden[selectedTab] ?? false }

    private var exitOutcome: SidebarExitPolicy.Outcome {
        SidebarExitPolicy.next(focusIsInRail: focusIsInBar, selectedTab: selectedTab)
    }

    var body: some View {
        ZStack(alignment: .top) {
            ForEach(tabs.filter { builtTabs.contains($0) }, id: \.self) { tab in
                page(for: tab)
            }
        }
        .focusSectionCompat()
        .overlay(alignment: .top) {
            RidingBar(ride: ride, tab: selectedTab, isDown: focusIsInBar, isHidden: selectedHidesChrome) {
                bar
            }
                .padding(.top, TopBarMetrics.barTop)
                .opacity(selectedHidesChrome ? 0 : 1)
                .disabled(selectedHidesChrome)
                .animation(.easeInOut(duration: SidebarMetrics.expandDuration), value: selectedHidesChrome)
                .animation(.easeInOut(duration: SidebarMetrics.expandDuration), value: focusIsInBar)
                .ignoresSafeArea(edges: .top)
        }
        .onAppear {
            builtTabs.insert(selectedTab)
            shownTab = selectedTab
        }
        .onChange(of: selectedTab) { _, tab in
            pendingBuild?.cancel()
            guard ShellPageSwitch.waitsToBuild(tab, built: builtTabs, focusIsInBar: focusIsInBar) else {
                show(tab)
                return
            }
            pendingBuild = Task {
                try? await Task.sleep(for: ShellPageSwitch.buildDelay)
                guard !Task.isCancelled else { return }
                show(tab)
            }
        }
        .onChange(of: tabs) { _, now in
            builtTabs.formIntersection(now)
        }
        .onChange(of: focus) { _, newValue in
            focusIsInBar = newValue != nil
            // Focus selects, as it did in the system bar.
            if case .item(let tab) = newValue, tab != selectedTab {
                selectedTab = tab
            }
        }
        // Menu is ours only while the bar is on screen and there is a step left in the chain; on the
        // last step the system's own handling has to see the press (see SidebarShell).
        .onExitCommandIfEnabled(!selectedHidesChrome && exitOutcome != .leaveApp) {
            switch exitOutcome {
            case .focusRail:
                // The system bar scrolled the page back to its top here. Left where it was, the bar
                // came down over a page still scrolled deep into its rows.
                scrollToTopRequests[selectedTab, default: 0] += 1
                focus = .item(selectedTab)
            case .selectHome:
                selectedTab = .home
                focus = .item(.home)
            case .leaveApp:
                break
            }
        }
        .focusScope(shellFocus)
    }

    private func show(_ tab: ShellTab) {
        pendingBuild?.cancel()
        guard tab != shownTab, tabs.contains(tab) else { return }
        // From the page on screen: the tabs passed on the way may never have shown one.
        switchDirection = shownTab.map { ShellPageSwitch.direction(from: $0, to: tab, in: tabs) } ?? 0
        withAnimation(ShellPageSwitch.fadeIn) {
            builtTabs.insert(tab)
            shownTab = tab
        }
    }

    /// A click hands focus to the page under it. Clearing the binding alone left focus on the tab
    /// (measured); a reset in the shell's scope lands on the page that prefers default focus, which is
    /// the selected one.
    private func enterPage(of tab: ShellTab) {
        resetFocus(in: shellFocus)
        pageFocusRequests[tab, default: 0] += 1
    }

    /// Left before its page was due: build it now. The reset needs a page to land on, and this one is not
    /// in the tree before the next update.
    private func buildAndEnter(_ tab: ShellTab) {
        show(tab)
        Task {
            try? await Task.sleep(for: .milliseconds(50))
            if selectedTab == tab { enterPage(of: tab) }
        }
    }

    private func page(for tab: ShellTab) -> some View {
        let isSelected = tab == selectedTab
        let isShown = tab == shownTab
        return content(tab)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // The room the bar takes, which the page's ROOT claims (see `reservesShellBar`).
            .environment(\.shellBarInset, TopBarMetrics.contentInset)
            .environment(\.shellBarScroll, ShellBarScroll(ride: ride, tab: tab))
            .environment(\.shellBarScrollToTop, scrollToTopRequests[tab] ?? 0)
            .environment(\.shellPageFocusRequest, pageFocusRequests[tab] ?? 0)
            .environment(\.shellPageIsShown, isShown)
            .onPreferenceChange(ShellChromeHiddenKey.self) { hidden in
                chromeHidden[tab] = hidden
            }
            // A kept page stays mounted but leaves the screen and the focus engine. It fades out
            // towards the side it lies on, and the arriving one fades in from the other.
            .opacity(isShown ? 1 : 0)
            .offset(x: slideDistance * ShellPageSwitch.restingSide(of: tab, shown: shownTab, in: tabs))
            .transition(
                AnyTransition.opacity.combined(with: .offset(x: slideDistance * switchDirection))
                    .animation(ShellPageSwitch.fadeIn)
            )
            .animation(ShellPageSwitch.animation(isShown: isShown), value: isShown)
            .allowsHitTesting(isSelected)
            // Hit testing alone leaves its buttons focusable (as in SidebarShell): when the focused
            // button of the shown page went away, focus landed on Home's hidden Play.
            .disabled(!isSelected)
            .accessibilityHidden(!isSelected)
            // The shell opens on the content, as it did under the system bar.
            .prefersDefaultFocus(isSelected, in: shellFocus)
    }

    private var slideDistance: CGFloat {
        reduceMotion ? 0 : TopBarMetrics.pageSlide
    }

    private var bar: some View {
        HStack(spacing: TopBarMetrics.itemSpacing) {
            ForEach(tabs, id: \.self) { tab in
                TopBarItem(
                    tab: tab,
                    isSelected: tab == selectedTab,
                    barIsFocused: focusIsInBar,
                    focus: $focus,
                    onClick: {
                        guard !builtTabs.contains(tab) else { return enterPage(of: tab) }
                        buildAndEnter(tab)
                    }
                )
            }
        }
        // Down before the page was due has nothing under it to land on. On the bar and never on an item,
        // where it costs Select presses (see `StableTapModifier`).
        .onMoveCommand { direction in
            if direction == .down, !builtTabs.contains(selectedTab) { buildAndEnter(selectedTab) }
        }
        .padding(TopBarMetrics.panelPadding)
        // The same frosted dark the sidebar's rail sits on.
        .background(Capsule().fill(.regularMaterial))
        // One curve for everything the bar does, keyed on the focus too: the pill follows focus,
        // and keyed on the selection alone it jumped to the new tab a frame before the titles moved.
        .animation(.smooth(duration: 0.32), value: focus)
        .animation(.smooth(duration: 0.32), value: selectedTab)
        .animation(.smooth(duration: 0.32), value: focusIsInBar)
        // Screen-wide, like the system bar's frame: a focus section only catches a move whose path
        // crosses it, and an up-press from a card at the leading edge passes left of the capsule.
        .frame(maxWidth: .infinity)
        .focusSectionCompat()
    }
}

/// The bar's ride, split from the shell so the page's scroll redraws the bar and nothing else. Read
/// in the shell's body, every scroll frame rebuilt the shell and with it every kept page.
private struct RidingBar<Bar: View>: View {
    let ride: ShellBarRide
    let tab: ShellTab
    /// A focused bar is always fully down: Menu from a scrolled page brings the viewer to it, and it
    /// has to be there to be seen.
    let isDown: Bool
    let isHidden: Bool
    @ViewBuilder let bar: Bar

    var body: some View {
        bar.offset(y: isHidden ? -TopBarMetrics.travel : (isDown ? 0 : -ride.lift(for: tab)))
    }
}
#endif

/// How far each tab's root scroll has carried the top bar up, clamped to the bar's travel. Only a
/// change inside that range is stored, so scrolling deeper than the bar can go costs nothing.
@MainActor @Observable
final class ShellBarRide {
    private var lifts: [ShellTab: CGFloat] = [:]

    func lift(for tab: ShellTab) -> CGFloat {
        lifts[tab] ?? 0
    }

    func report(_ offset: CGFloat, for tab: ShellTab) {
        let lift = min(max(offset, 0), TopBarMetrics.travel)
        if lifts[tab] != lift {
            lifts[tab] = lift
        }
    }
}

/// Hands a tab's root scroll offset to the top bar, which rides up with it. Equatable by identity,
/// so the environment value stays the same across the shell's updates and no page redraws for it.
struct ShellBarScroll: Equatable {
    let ride: ShellBarRide
    let tab: ShellTab

    @MainActor
    func report(_ offset: CGFloat) {
        ride.report(offset, for: tab)
    }

    static func == (lhs: ShellBarScroll, rhs: ShellBarScroll) -> Bool {
        lhs.ride === rhs.ride && lhs.tab == rhs.tab
    }
}

extension EnvironmentValues {
    @Entry var shellBarScroll: ShellBarScroll?
    /// Changes when the top bar asks the page under it to scroll back to its top.
    @Entry var shellBarScrollToTop = 0
    /// Changes when a click on the top bar hands focus to the page. The shell's focus reset only
    /// reaches SwiftUI views, so a page whose first stop is UIKit (the search keyboard) takes it here.
    @Entry var shellPageFocusRequest = 0
    /// The room the top bar takes above a tab's root page, zero everywhere else. Claimed once, by
    /// the page's root, and zeroed for everything inside it, so a pushed screen, a sheet or a cover
    /// never inherits it.
    @Entry var shellBarInset: CGFloat = 0
    /// False while a kept tab page sits hidden behind the one on screen. Kept pages stay mounted,
    /// so anything that animates on a clock (the Home banner's dwell line) has to stop by itself:
    /// it otherwise drew every frame under the other tabs, about 7% of the main thread while idle
    /// on Settings in a tvOS simulator trace.
    @Entry var shellPageIsShown = true
}

extension View {
    /// Claims the top bar's room for a tab root that has no navigation stack of its own.
    /// `ThemeNavigationStack` does this for every root that has one: a safe-area inset applied
    /// OUTSIDE a navigation stack never reaches its root on tvOS, where the stack is UIKit (measured
    /// in the tvOS 26 simulator, the root page started at the top as if nothing were there).
    func reservesShellBar() -> some View {
        modifier(ReservesShellBar())
    }

    /// The inset itself, for a caller that read `shellBarInset` outside the content it pads.
    @ViewBuilder
    func shellBarInset(_ inset: CGFloat) -> some View {
        if inset > 0 {
            safeAreaInset(edge: .top, spacing: 0) {
                Color.clear.frame(height: inset)
            }
        } else {
            self
        }
    }

    /// Marks the scroll view the top bar rides with: a tab's ROOT page, the one under the bar. The
    /// system bar picked that scroll view by itself; a hand-drawn bar has to be told. A page that does
    /// not say keeps the bar in place, which costs nothing but the ride. It is also the scroll view
    /// Menu sends back to the top.
    func drivesShellBar() -> some View {
        modifier(DrivesShellBar())
    }
}

private struct ReservesShellBar: ViewModifier {
    @Environment(\.shellBarInset) private var inset

    func body(content: Content) -> some View {
        content
            .environment(\.shellBarInset, 0)
            .shellBarInset(inset)
    }
}

private struct DrivesShellBar: ViewModifier {
    @Environment(\.shellBarScroll) private var shellBarScroll
    @Environment(\.shellBarScrollToTop) private var scrollToTop
    @State private var position = ScrollPosition(edge: .top)

    func body(content: Content) -> some View {
        #if os(tvOS)
        content
            .scrollPosition($position)
            // Clamped here as well, so the action stops firing once the bar is fully up.
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                min(max(geometry.contentOffset.y + geometry.contentInsets.top, 0), TopBarMetrics.travel)
            } action: { _, offset in
                shellBarScroll?.report(offset)
            }
            .onChange(of: scrollToTop) {
                withAnimation(.easeOut(duration: 0.25)) {
                    position.scrollTo(edge: .top)
                }
            }
        #else
        content
        #endif
    }
}
