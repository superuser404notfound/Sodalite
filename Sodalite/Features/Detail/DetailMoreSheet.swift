import SwiftUI

/// One of the rarely used detail actions that live behind the row's More button.
struct DetailMoreAction: Identifiable {
    /// The focus case the action's own pill takes when it is the only one and stands in the row.
    let id: DetailAction
    let title: LocalizedStringKey
    let systemImage: String
    /// State at the end of the panel row, like the current rating.
    var trailing: String? = nil
    /// Subtitle of the action's own pill when it stands in the row alone.
    var pillSubtitle: String? = nil
    var isDestructive = false
    /// Long-press choices, for an action whose press only flips between two of several states.
    var menu: [DetailMoreMenuItem] = []
    /// Title of the alert a thrown error shows.
    var failureTitle: LocalizedStringKey = "detail.more"
    let perform: @MainActor () async throws -> Void
}

struct DetailMoreMenuItem: Identifiable {
    let id: String
    let title: LocalizedStringKey
    let systemImage: String
    let perform: @MainActor () -> Void
}

/// What the More button hands to the page: the panel's actions while it is up, a pick parked until
/// the panel is gone, and a failure to show. The page presents both from its root through
/// `detailMorePanel(_:)`, never from the button, because on tvOS the row's buttons sit under
/// `focusSuppressed`, which is `.disabled`, and a presentation inherits that: the panel opened from
/// the button showed focus but ignored every press.
@MainActor
@Observable
final class DetailMorePanel {
    /// Whether the panel is up.
    fileprivate(set) var isOpen = false
    /// What the panel draws. Kept until the panel is gone, so its rows do not vanish while it fades.
    fileprivate(set) var shown: [DetailMoreAction] = []
    fileprivate var pending: DetailMoreAction?
    fileprivate var pendingMenu: DetailMoreMenuItem?
    /// Keeps the row's secondary pills reachable from opening the panel until the viewer leaves the
    /// row afterwards. The row suppresses them whenever focus is outside it (Sodalite#53), and the
    /// panel or the sheet a row opened takes focus outside it, so on the way back tvOS could not
    /// return focus to More and put it on Play, where the next click started playback (UI round,
    /// 2026-12-13).
    var holdsRowOpen: Bool { phase != .released }

    /// Where the panel's trip out of the row stands. A picked row runs after the panel is gone, and
    /// in that gap focus touches More for a moment before the row's own sheet takes it again, so
    /// "focus is back" alone released the row too early (measured in the tvOS simulator).
    private enum Phase { case released, panelOpen, actionLaunched, followUpShown, backInRow }
    private var phase: Phase = .released
    fileprivate var failure: Failure?

    fileprivate struct Failure {
        let title: LocalizedStringKey
        let text: String
    }

    func run(_ action: DetailMoreAction) {
        Task { @MainActor in
            do {
                try await action.perform()
            } catch {
                guard !ErrorText.isCancellation(error) else { return }
                failure = Failure(title: action.failureTitle, text: ErrorText.user(for: error))
            }
        }
    }

    func open(_ actions: [DetailMoreAction]) {
        shown = actions
        phase = .panelOpen
        isOpen = true
    }

    /// Called by the page whenever focus enters or leaves the row.
    func rowFocusChanged(inRow: Bool) {
        switch phase {
        case .released, .panelOpen:
            break
        case .actionLaunched:
            if !inRow { phase = .followUpShown }
        case .followUpShown:
            if inRow { phase = .backInRow }
        case .backInRow:
            if !inRow { phase = .released }
        }
    }

    fileprivate func pick(_ action: DetailMoreAction) {
        pending = action
        isOpen = false
    }

    /// A long-press choice closes the panel too: the panel's rows are a snapshot, and left open
    /// they would keep showing the state from before the choice.
    fileprivate func pick(_ item: DetailMoreMenuItem) {
        pendingMenu = item
        isOpen = false
    }

    /// Every row that presents something (rating, reader, editor, delete) would be dropped if it
    /// presented while the panel is still on its way out, so the pick runs once the panel is gone.
    fileprivate func runPending() {
        shown = []
        let action = pending
        let item = pendingMenu
        pending = nil
        pendingMenu = nil
        // Cancelled: focus comes straight back to More. Picked: the row's action may present
        // something of its own first.
        phase = (action == nil && item == nil) ? .backInRow : .actionLaunched
        // onDismiss can still land inside the cover's teardown transaction on tvOS; one hop puts a
        // following presentation after it.
        DispatchQueue.main.async {
            if let action { self.run(action) }
            item?.perform()
        }
        // A row that presents nothing (the watchlist, the spoiler rule, an in-place reveal) leaves
        // focus on More. Without this the trip would wait for a sheet that never comes, and the
        // next move out of the row would skip the Play landing once. Rating and the reader present
        // within a few frames, well inside the second.
        if phase == .actionLaunched {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                if self.phase == .actionLaunched { self.phase = .backInRow }
            }
        }
    }
}

/// The row's last control: nothing without actions, the action's own pill for exactly one (a
/// panel with one entry is a press for nothing), and the More pill otherwise.
struct DetailMoreButton: View {
    let actions: [DetailMoreAction]
    let focus: FocusState<DetailAction?>.Binding
    let panel: DetailMorePanel

    var body: some View {
        if actions.count == 1, let only = actions.first {
            GlassActionButton(
                title: only.title,
                systemImage: only.systemImage,
                isDestructive: only.isDestructive,
                subtitle: only.pillSubtitle,
                action: { panel.run(only) }
            )
            .focused(focus, equals: only.id)
            .detailMoreMenu(only.menu)
        } else if actions.count > 1 {
            GlassActionButton(
                title: "detail.more",
                systemImage: "ellipsis",
                action: { panel.open(actions) }
            )
            .focused(focus, equals: .more)
        }
    }
}

extension View {
    /// The More panel and its failure alert, attached at the detail page's root (see `DetailMorePanel`).
    func detailMorePanel(_ panel: DetailMorePanel) -> some View {
        modifier(DetailMorePanelPresenter(panel: panel))
    }
}

private struct DetailMorePanelPresenter: ViewModifier {
    @Bindable var panel: DetailMorePanel
    @Environment(\.dependencies) private var dependencies

    func body(content: Content) -> some View {
        content
            .menuPresentation(
                isPresented: Binding(get: { panel.isOpen }, set: { if !$0 { panel.isOpen = false } }),
                onDismiss: { panel.runPending() }
            ) {
                DetailMoreSheet(
                    actions: panel.shown,
                    tintColor: dependencies.appearancePreferences.effectiveTint(
                        isSupporter: dependencies.storeKitService.isSupporter
                    ),
                    onSelect: { panel.pick($0) },
                    onMenuPick: { panel.pick($0) }
                )
            }
            .alert(
                panel.failure?.title ?? "detail.more",
                isPresented: Binding(get: { panel.failure != nil }, set: { if !$0 { panel.failure = nil } })
            ) {
                Button("common.ok", role: .cancel) {}
            } message: {
                Text(verbatim: panel.failure?.text ?? "")
            }
    }
}

/// The panel behind More: one labelled row per action, in the sort panel's style.
struct DetailMoreSheet: View {
    let actions: [DetailMoreAction]
    let tintColor: Color
    let onSelect: (DetailMoreAction) -> Void
    let onMenuPick: (DetailMoreMenuItem) -> Void

    @FocusState private var focused: DetailAction?
    @Environment(\.horizontalSizeClass) private var hSizeClass
    private var isCompact: Bool { hSizeClass == .compact }

    var body: some View {
        VStack(spacing: isCompact ? 20 : 36) {
            Text("detail.more")
                .font(isCompact ? .title3 : .title2)
                .fontWeight(.semibold)

            ScrollView {
                VStack(spacing: isCompact ? 12 : 16) {
                    ForEach(actions) { action in
                        row(action)
                    }
                }
                .frame(maxWidth: 760)
                .padding(.vertical, 8)
            }
        }
        .padding(isCompact ? 24 : 80)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        #if os(iOS)
        .background(.thinMaterial)
        .presentationDetents([.medium, .large])
        #endif
        #if os(tvOS)
        .onAppear { focused = actions.first?.id }
        #endif
    }

    private func row(_ action: DetailMoreAction) -> some View {
        let isFocused = focused == action.id
        return HStack(spacing: 16) {
            Image(systemName: action.systemImage)
                .font(.body)
                .frame(width: isCompact ? 24 : 36)
            Text(action.title)
                .font(.body)
                .fontWeight(.medium)
            Spacer(minLength: 0)
            if let trailing = action.trailing {
                Text(verbatim: trailing)
                    .font(.callout)
                    .opacity(0.75)
            }
        }
        .foregroundStyle(foreground(action, isFocused: isFocused))
        .libraryPanelRow(
            isFocused: isFocused,
            tint: action.isDestructive ? Color.Theme.destructive : tintColor,
            compact: isCompact
        )
        .focused($focused, equals: action.id)
        .detailMoreMenu(action.menu.map { item in
            DetailMoreMenuItem(id: item.id, title: item.title, systemImage: item.systemImage) { onMenuPick(item) }
        })
        .stableTap(isFocused: isFocused, longPressOpensMenu: !action.menu.isEmpty) {
            onSelect(action)
        }
    }

    /// The panel row's own colours, except a destructive row, which reads red at rest and white
    /// on its red focus fill.
    private func foreground(_ action: DetailMoreAction, isFocused: Bool) -> Color {
        if action.isDestructive { return isFocused ? .white : Color.Theme.destructive }
        return isFocused ? .black : .primary
    }
}

private extension View {
    @ViewBuilder
    func detailMoreMenu(_ items: [DetailMoreMenuItem]) -> some View {
        if items.isEmpty {
            self
        } else {
            contextMenu {
                ForEach(items) { item in
                    Button { item.perform() } label: {
                        Label(item.title, systemImage: item.systemImage)
                    }
                }
            }
        }
    }
}
