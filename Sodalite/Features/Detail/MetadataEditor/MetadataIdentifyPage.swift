import SwiftUI

/// Identify: search the providers for the right title and apply one. The server then rewrites the
/// item from that match, so the editor closes and the page reloads.
struct MetadataIdentifyPage: View {
    @Bindable var model: MetadataEditorModel
    let finish: (MetadataEditOutcome) -> Void

    @Environment(\.horizontalSizeClass) private var hSizeClass
    private var isCompact: Bool { hSizeClass == .compact }

    var body: some View {
        VStack(alignment: .leading, spacing: isCompact ? 14 : 22) {
            Text("metadata.identify.hint")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            searchBar

            if model.offersImageReplacement {
                MetadataToggleRow(title: "metadata.identify.replaceImages", isOn: $model.replacesImages)
                    .disabled(model.isBusy)
            }

            if let error = model.identifyError {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(Color.Theme.destructive)
                    .fixedSize(horizontal: false, vertical: true)
            }

            results

            GlassActionButton(title: "common.back", systemImage: "chevron.backward") { model.page = .fields }
                .disabled(model.isBusy)
        }
    }

    private var searchBar: some View {
        let layout = isCompact
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 20))
        return layout {
            TextField("metadata.identify.name", text: $model.searchName)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit { Task { await model.search() } }
                .metadataFieldSurface(isCompact: isCompact)
            TextField("metadata.field.year", text: $model.searchYear)
                #if os(iOS)
                .keyboardType(.numberPad)
                #endif
                .metadataFieldSurface(isCompact: isCompact)
                .frame(maxWidth: isCompact ? .infinity : 220)
            GlassActionButton(
                title: "metadata.identify.search",
                systemImage: "magnifyingglass",
                isProminent: true,
                isLoading: model.isSearching,
                action: { Task { await model.search() } }
            )
            .disabled(model.isBusy || model.searchName.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }

    @ViewBuilder
    private var results: some View {
        if let matches = model.matches {
            if matches.isEmpty {
                Text("metadata.identify.noResults")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: isCompact ? 10 : 16) {
                        ForEach(matches) { match in
                            MetadataMatchRow(match: match, isApplying: model.applyingMatchID == match.id) {
                                Task {
                                    if let itemID = await model.apply(match) { finish(.matched(itemID: itemID)) }
                                }
                            }
                            .disabled(model.isBusy)
                        }
                    }
                    .padding(.vertical, isCompact ? 4 : 16)
                    .padding(.horizontal, isCompact ? 0 : 24)
                }
            }
        } else {
            Spacer(minLength: 0)
        }
    }
}

/// One provider result: its picture, name, year, source and a few lines of its synopsis.
private struct MetadataMatchRow: View {
    let match: MetadataMatch
    let isApplying: Bool
    let action: () -> Void

    @FocusState private var focused: Bool
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.horizontalSizeClass) private var hSizeClass
    private var posterWidth: CGFloat { hSizeClass == .compact ? 54 : 92 }

    var body: some View {
        HStack(alignment: .top, spacing: 20) {
            AsyncCachedImage(url: match.imageURL) { image in
                image.resizable().aspectRatio(contentMode: .fill)
            } placeholder: {
                Rectangle().fill(Color.Theme.restFillFaint)
                    .overlay(Image(systemName: "photo").foregroundStyle(.secondary))
            }
            .frame(width: posterWidth, height: posterWidth * 1.5)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.Theme.hairline, lineWidth: 1))

            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(match.name)
                        .font(.callout)
                        .fontWeight(.semibold)
                        .foregroundStyle(.white)
                        .lineLimit(2)
                    if let year = match.year {
                        Text(verbatim: String(year))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                if let source = match.source {
                    Text(verbatim: source)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let overview = match.overview {
                    Text(verbatim: overview)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            if isApplying {
                ProgressView()
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(focused ? AnyShapeStyle(TintShapeStyle.tint.opacity(0.18)) : AnyShapeStyle(Color.Theme.restFill))
        )
        .contentShape(RoundedRectangle(cornerRadius: 16))
        .focusStroke(cornerRadius: 16, isFocused: focused)
        .focusResponse(.inline.withShadow(opacity: 0.25, radius: 10, y: 5), isFocused: focused)
        .focusableSurface(isEnabled)
        .focused($focused)
        .opacity(isEnabled || isApplying ? 1 : 0.5)
        .stableTap(isFocused: focused) {
            if isEnabled { action() }
        }
        .accessibilityAddTraits(.isButton)
    }
}

/// An on/off row in the editor's style.
struct MetadataToggleRow: View {
    let title: LocalizedStringKey
    @Binding var isOn: Bool

    @FocusState private var focused: Bool
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(spacing: 16) {
            Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                .font(.title3)
                .foregroundStyle(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.white.opacity(0.5)))
            Text(title)
                .font(.callout)
                .fontWeight(.medium)
                .foregroundStyle(.white)
            Spacer(minLength: 12)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(focused ? AnyShapeStyle(TintShapeStyle.tint.opacity(0.18)) : AnyShapeStyle(Color.Theme.restFill))
        )
        .contentShape(RoundedRectangle(cornerRadius: 16))
        .focusStroke(cornerRadius: 16, isFocused: focused)
        .focusResponse(.inline.withShadow(opacity: 0.25, radius: 10, y: 5), isFocused: focused)
        .focusableSurface(isEnabled)
        .focused($focused)
        .opacity(isEnabled ? 1 : 0.5)
        .stableTap(isFocused: focused) {
            if isEnabled { isOn.toggle() }
        }
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(isOn ? Text("common.on") : Text("common.off"))
    }
}

extension View {
    /// The field's own box on iOS and macOS. tvOS draws its text field as a capsule of its own, and
    /// a second box around it read as a frame inside a frame.
    func metadataFieldSurface(isCompact: Bool) -> some View {
        #if os(tvOS)
        self
        #else
        padding(isCompact ? 12 : 16)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.Theme.surfaceElevated))
        #endif
    }
}
