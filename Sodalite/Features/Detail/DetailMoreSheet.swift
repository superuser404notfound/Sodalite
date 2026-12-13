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

/// The row's last control: nothing without actions, the action's own pill for exactly one (a
/// panel with one entry is a press for nothing), and the More pill with its panel otherwise.
struct DetailMoreButton: View {
    let actions: [DetailMoreAction]
    let focus: FocusState<DetailAction?>.Binding

    @Environment(\.dependencies) private var dependencies
    @State private var isPresented = false
    @State private var pending: DetailMoreAction?
    @State private var failure: Failure?

    private struct Failure {
        let title: LocalizedStringKey
        let text: String
    }

    var body: some View {
        if actions.count == 1, let only = actions.first {
            GlassActionButton(
                title: only.title,
                systemImage: only.systemImage,
                isDestructive: only.isDestructive,
                subtitle: only.pillSubtitle,
                action: { run(only) }
            )
            .focused(focus, equals: only.id)
            .detailMoreMenu(only.menu)
            .alert(failure?.title ?? "detail.more", isPresented: failureShown) {
                Button("common.ok", role: .cancel) {}
            } message: {
                Text(verbatim: failure?.text ?? "")
            }
        } else if actions.count > 1 {
            GlassActionButton(
                title: "detail.more",
                systemImage: "ellipsis",
                action: { isPresented = true }
            )
            .focused(focus, equals: .more)
            // Every row here that presents something (rating, reader, editor, delete) would be
            // dropped if it presented while this panel is still on its way out, so the pick is
            // parked and runs once the panel is gone, the way the delete sheet chains its pop.
            .menuPresentation(isPresented: $isPresented, onDismiss: runPending) {
                DetailMoreSheet(
                    actions: actions,
                    tintColor: dependencies.appearancePreferences.effectiveTint(
                        isSupporter: dependencies.storeKitService.isSupporter
                    )
                ) { picked in
                    pending = picked
                    isPresented = false
                }
            }
            .alert(failure?.title ?? "detail.more", isPresented: failureShown) {
                Button("common.ok", role: .cancel) {}
            } message: {
                Text(verbatim: failure?.text ?? "")
            }
        }
    }

    private var failureShown: Binding<Bool> {
        Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })
    }

    private func runPending() {
        guard let action = pending else { return }
        pending = nil
        // onDismiss can still land inside the cover's teardown transaction on tvOS; one hop
        // puts a following presentation after it.
        DispatchQueue.main.async { run(action) }
    }

    private func run(_ action: DetailMoreAction) {
        Task { @MainActor in
            do {
                try await action.perform()
            } catch {
                guard !ErrorText.isCancellation(error) else { return }
                failure = Failure(title: action.failureTitle, text: ErrorText.user(for: error))
            }
        }
    }
}

/// The panel behind More: one labelled row per action, in the sort panel's style.
struct DetailMoreSheet: View {
    let actions: [DetailMoreAction]
    let tintColor: Color
    let onSelect: (DetailMoreAction) -> Void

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
        .detailMoreMenu(action.menu)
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
