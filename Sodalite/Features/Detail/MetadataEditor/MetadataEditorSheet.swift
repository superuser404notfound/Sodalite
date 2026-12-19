import SwiftUI

/// The metadata editor a detail page opens for an admin: the fields, Identify and a refresh, on one
/// panel. It closes itself once the server took a change and tells the page through `onFinished`.
struct MetadataEditorSheet: View {
    @State var model: MetadataEditorModel
    let onFinished: (MetadataEditOutcome) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var hSizeClass

    private var isCompact: Bool { hSizeClass == .compact }
    private var inset: CGFloat { isCompact ? 20 : 48 }

    var body: some View {
        VStack(alignment: .leading, spacing: isCompact ? 16 : 28) {
            header
            switch model.phase {
            case .loading:
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let message):
                failure(message)
            case .ready:
                switch model.page {
                case .fields: fieldsPage
                case .identify: MetadataIdentifyPage(model: model, finish: finish)
                case .refresh: refreshPage
                }
            }
        }
        .padding(inset)
        .frame(maxWidth: isCompact ? .infinity : 1200, maxHeight: isCompact ? .infinity : 940)
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: isCompact ? 0 : 24))
        #if os(iOS)
        .presentationDetents([.large])
        #endif
        .task { await model.load() }
        // Menu or Back on a sub page goes back to the fields instead of closing the editor.
        .onExitCommandIfEnabled(model.page != .fields && !model.isBusy) { model.page = .fields }
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(pageTitle)
                    .font(isCompact ? .title3 : .title2)
                    .fontWeight(.semibold)
                Text(model.displayTitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
    }

    private var pageTitle: LocalizedStringKey {
        switch model.page {
        case .fields: "metadata.title"
        case .identify: "metadata.identify"
        case .refresh: "metadata.refresh"
        }
    }

    private func failure(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 24) {
            Text(message)
                .font(.callout)
                .foregroundStyle(Color.Theme.destructive)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            HStack(spacing: 24) {
                GlassActionButton(title: "common.cancel", systemImage: "xmark") { dismiss() }
                GlassActionButton(title: "metadata.retry", systemImage: "arrow.clockwise", isProminent: true) {
                    Task { await model.load() }
                }
            }
        }
    }

    // MARK: - Fields

    private var fieldsPage: some View {
        VStack(alignment: .leading, spacing: isCompact ? 16 : 24) {
            HStack(spacing: isCompact ? 12 : 24) {
                if model.canIdentify {
                    GlassActionButton(title: "metadata.identify", systemImage: "magnifyingglass") {
                        Task { await model.openIdentify() }
                    }
                    .disabled(model.isBusy)
                }
                GlassActionButton(title: "metadata.refresh", systemImage: "arrow.triangle.2.circlepath") {
                    model.page = .refresh
                }
                .disabled(model.isBusy)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: isCompact ? 20 : 32) {
                    ForEach(MetadataFieldGroup.allCases, id: \.self) { group in
                        let members = group.fields.filter(model.fields.contains)
                        if !members.isEmpty {
                            VStack(alignment: .leading, spacing: isCompact ? 10 : 16) {
                                Text(group.title)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .textCase(.uppercase)
                                ForEach(members, id: \.self) { field in
                                    MetadataFieldRow(
                                        field: field,
                                        text: Binding(get: { model.binding(field) }, set: { model.set(field, $0) })
                                    )
                                }
                            }
                        }
                    }
                    Text("metadata.locksNote")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                // Room for the focused field's lift, inside the clip.
                .padding(.vertical, isCompact ? 4 : 16)
                .padding(.horizontal, isCompact ? 0 : 24)
            }

            if let error = model.saveError {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(Color.Theme.destructive)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: isCompact ? 12 : 24) {
                GlassActionButton(title: "common.cancel", systemImage: "xmark") { dismiss() }
                    .disabled(model.isSaving)
                GlassActionButton(
                    title: "common.save",
                    systemImage: "checkmark",
                    isProminent: true,
                    isLoading: model.isSaving,
                    action: {
                        Task {
                            let changed = model.hasChanges
                            guard await model.save() else { return }
                            if changed { finish(.saved) } else { dismiss() }
                        }
                    }
                )
            }
        }
    }

    // MARK: - Refresh

    private var refreshPage: some View {
        VStack(alignment: .leading, spacing: isCompact ? 16 : 24) {
            MetadataChoiceRow(
                title: "metadata.refresh.missing",
                detail: "metadata.refresh.missing.detail",
                systemImage: "text.badge.plus",
                isLoading: model.refreshingMode == .missing
            ) { runRefresh(.missing) }
            .disabled(model.isBusy)
            MetadataChoiceRow(
                title: "metadata.refresh.replace",
                detail: "metadata.refresh.replace.detail",
                systemImage: "arrow.triangle.2.circlepath",
                isLoading: model.refreshingMode == .replaceAll
            ) { runRefresh(.replaceAll) }
            .disabled(model.isBusy)

            if let error = model.refreshError {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(Color.Theme.destructive)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            GlassActionButton(title: "common.back", systemImage: "chevron.backward") { model.page = .fields }
                .disabled(model.isBusy)
        }
    }

    private func runRefresh(_ mode: MetadataRefreshMode) {
        Task {
            if await model.refresh(mode) { finish(.refreshQueued) }
        }
    }

    private func finish(_ outcome: MetadataEditOutcome) {
        onFinished(outcome)
        dismiss()
    }
}

/// The editor's sections, in order.
enum MetadataFieldGroup: CaseIterable {
    case titles, release, description, details, ids

    var title: LocalizedStringKey {
        switch self {
        case .titles: "metadata.section.titles"
        case .release: "metadata.section.release"
        case .description: "metadata.section.description"
        case .details: "metadata.section.details"
        case .ids: "metadata.section.ids"
        }
    }

    var fields: [MetadataField] {
        switch self {
        case .titles: [.title, .originalTitle, .sortTitle]
        case .release: [.year, .releaseDate]
        case .description: [.tagline, .overview]
        case .details: [.genres, .studios, .contentRating]
        case .ids: [.tmdbID, .imdbID, .tvdbID]
        }
    }
}

/// One labelled text field.
struct MetadataFieldRow: View {
    let field: MetadataField
    @Binding var text: String
    @Environment(\.horizontalSizeClass) private var hSizeClass

    private var isCompact: Bool { hSizeClass == .compact }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.callout)
                .fontWeight(.medium)
            textField
                .font(isCompact ? .body : .callout)
                .autocorrectionDisabled(field.isIdentifier || field == .releaseDate || field == .year)
                #if os(iOS)
                .keyboardType(field == .year ? .numberPad : .default)
                .textInputAutocapitalization(field.isIdentifier ? .never : .sentences)
                #endif
                .metadataFieldSurface(isCompact: isCompact)
        }
    }

    @ViewBuilder
    private var textField: some View {
        if field == .overview {
            TextField(label, text: $text, prompt: prompt, axis: .vertical)
                .lineLimit(3...10)
        } else {
            TextField(label, text: $text, prompt: prompt)
        }
    }

    private var label: LocalizedStringKey {
        switch field {
        case .title: "metadata.field.title"
        case .originalTitle: "metadata.field.originalTitle"
        case .sortTitle: "metadata.field.sortTitle"
        case .year: "metadata.field.year"
        case .releaseDate: "metadata.field.releaseDate"
        case .overview: "metadata.field.overview"
        case .tagline: "metadata.field.tagline"
        case .genres: "metadata.field.genres"
        case .studios: "metadata.field.studios"
        case .contentRating: "metadata.field.contentRating"
        case .tmdbID: "metadata.field.tmdb"
        case .imdbID: "metadata.field.imdb"
        case .tvdbID: "metadata.field.tvdb"
        }
    }

    private var prompt: Text? {
        switch field {
        case .sortTitle: Text("metadata.field.sortTitle.prompt")
        case .releaseDate: Text(verbatim: "YYYY-MM-DD")
        case .genres, .studios: Text("metadata.field.list.prompt")
        default: nil
        }
    }
}

private extension MetadataField {
    var isIdentifier: Bool {
        self == .tmdbID || self == .imdbID || self == .tvdbID
    }
}

/// A focusable row with a title, a line of explanation and an action, for the refresh choices.
struct MetadataChoiceRow: View {
    let title: LocalizedStringKey
    let detail: LocalizedStringKey
    let systemImage: String
    var isLoading = false
    let action: () -> Void

    @FocusState private var focused: Bool
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(spacing: 20) {
            Group {
                if isLoading {
                    ProgressView()
                } else {
                    Image(systemName: systemImage)
                        .font(.title3)
                        .foregroundStyle(.tint)
                }
            }
            .frame(width: 44)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.callout)
                    .fontWeight(.medium)
                    .foregroundStyle(.white)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 18)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(focused ? AnyShapeStyle(TintShapeStyle.tint.opacity(0.18)) : AnyShapeStyle(Color.Theme.restFill))
        )
        .contentShape(RoundedRectangle(cornerRadius: 16))
        .focusStroke(cornerRadius: 16, isFocused: focused)
        .focusResponse(.inline.withShadow(opacity: 0.25, radius: 10, y: 5), isFocused: focused)
        .focusableSurface(isEnabled)
        .focused($focused)
        .opacity(isEnabled || isLoading ? 1 : 0.5)
        .stableTap(isFocused: focused) {
            if isEnabled { action() }
        }
        .accessibilityAddTraits(.isButton)
    }
}
