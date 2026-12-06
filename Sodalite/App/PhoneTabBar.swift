import SwiftUI

/// The iPhone's tab bar holds five items. With more tabs than that, the ones that do not fit go
/// behind a More tab of our own (Sodalite#270).
///
/// Not the system's More. UIKit wraps every page it lists in a navigation controller of its own, and
/// each of our tabs already roots a NavigationStack, so a page opened from the system's list stood
/// in two stacks: two back buttons on a pushed album, the corner chrome left over it, and Back from
/// the album skipped the Music page and landed on the list (measured in the iOS 27 simulator; the
/// same skip took Settings out of the bar in 2026-06). Ours shows the picked page in the More slot
/// itself, with its own stack and nothing around it.
enum PhoneTabBar {
    static let capacity = 5

    /// The bar's items and the tabs behind More, both in bar order. Search keeps its place on the
    /// bar (it is the bar's search item), More takes the last slot.
    static func split(_ tabs: [ShellTab]) -> (bar: [ShellTab], overflow: [ShellTab]) {
        guard tabs.count > capacity else { return (tabs, []) }
        let others = tabs.filter { $0 != .search }
        let room = capacity - 1 - (tabs.count - others.count)
        let kept = Set(others.prefix(room))
        let bar = tabs.filter { $0 == .search || kept.contains($0) } + [.more]
        return (bar, Array(others.dropFirst(room)))
    }
}

#if os(iOS)
/// The More tab's list: one row per tab that did not fit, opening it in this slot.
struct PhoneMoreList: View {
    let tabs: [ShellTab]
    /// A row's count, the one its tab would wear on the bar (Catalog's pending approvals).
    let badge: (ShellTab) -> Int?
    let onSelect: (ShellTab) -> Void

    @Environment(\.horizontalSizeClass) private var hSizeClass
    private var metrics: LayoutMetrics { LayoutMetrics.current(hSizeClass) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("tab.more")
                    .font(.title3)
                    .fontWeight(.semibold)
                    .padding(.top, 20)
                    .padding(.bottom, 4)

                ForEach(tabs, id: \.self) { tab in
                    Button { onSelect(tab) } label: {
                        HStack(spacing: 20) {
                            Image(systemName: tab.systemImage)
                                .symbolRenderingMode(.monochrome)
                                .font(.title2)
                                .frame(width: 40, alignment: .center)
                                .foregroundStyle(.tint)
                            tab.title
                                .font(.body)
                                .fontWeight(.medium)
                            Spacer()
                            if let count = badge(tab) {
                                Text(count, format: .number)
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Capsule().fill(Color.Theme.destructive))
                            }
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                        .padding(20)
                    }
                    .buttonStyle(SettingsTileButtonStyle())
                }
            }
            .padding(.horizontal, metrics.gridInset)
            .padding(.bottom, 40)
        }
        .reservesShellChrome()
    }
}
#endif
