import SwiftUI

/// The watch filter's three choices, opened from its chip in the grid header. Same panel as the sort
/// sheet, and it closes on a pick so the grid shows while it reloads.
struct WatchFilterSheet: View {
    let selection: WatchStatusFilter
    let tintColor: Color
    let onSelect: (WatchStatusFilter) -> Void

    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: WatchStatusFilter?
    @Environment(\.horizontalSizeClass) private var hSizeClass
    private var isCompact: Bool { hSizeClass == .compact }

    var body: some View {
        VStack(spacing: isCompact ? 20 : 36) {
            Text("library.watchFilter.title")
                .font(isCompact ? .title3 : .title2)
                .fontWeight(.semibold)

            VStack(spacing: isCompact ? 12 : 16) {
                ForEach(WatchStatusFilter.allCases, id: \.self) { filter in
                    row(filter)
                }
            }
            .frame(maxWidth: 760)
            .padding(.vertical, 8)
        }
        .padding(isCompact ? 24 : 80)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        #if os(iOS)
        .background(.thinMaterial)
        .presentationDetents([.medium])
        #endif
        #if os(tvOS)
        .onAppear { focused = selection }
        #endif
    }

    private func row(_ filter: WatchStatusFilter) -> some View {
        let isFocused = focused == filter
        return HStack(spacing: 16) {
            Image(systemName: filter.systemImage)
                .font(.body)
            Text(filter.localizedTitle)
                .font(.body)
                .fontWeight(.medium)
            Spacer(minLength: 0)
            if selection == filter {
                Image(systemName: "checkmark")
                    .font(.body)
            }
        }
        .libraryPanelRow(isFocused: isFocused, tint: tintColor, compact: isCompact)
        .focused($focused, equals: filter)
        .stableTap(isFocused: isFocused) {
            onSelect(filter)
            dismiss()
        }
        .accessibilityAddTraits(selection == filter ? .isSelected : [])
    }
}
