import SwiftUI

/// Settings → "What's New": lists every shipped release; parallel to WhatsNewView modal by design.
struct ChangelogListView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var hSizeClass

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                Text(String(
                    localized: "settings.changelog.title",
                    defaultValue: "What's New"
                ))
                .font(.largeTitle)
                .fontWeight(.bold)
                .frame(maxWidth: .infinity)
                .padding(.top, 60)
                .padding(.bottom, 32)

                // One flat lazy stack of headers and rows: a section built as a block put all of a
                // release's highlights on screen at once and stalled the push.
                LazyVStack(alignment: .leading, spacing: 24) {
                    ForEach(Changelog.entries) { entry in
                        Text("Version \(entry.version)")
                            .font(.title2)
                            .fontWeight(.bold)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            // 24 + 32 keeps the 56 between releases.
                            .padding(.top, entry.id == Changelog.entries.first?.id ? 0 : 32)
                        ForEach(entry.highlights) { highlight in
                            ChangelogHighlightRow(highlight: highlight, style: .list)
                        }
                    }
                }
                .frame(maxWidth: 900)
                .padding(.horizontal, hSizeClass == .compact ? 16 : 80)
                .padding(.bottom, 80)
            }
            .frame(maxWidth: .infinity)
        }
        // Bottom edge-fade "scrollable" cue; wider band (88%→100%) than the modal so it reads through the nav-stack container.
        .mask(
            LinearGradient(
                stops: [
                    .init(color: .black, location: 0),
                    .init(color: .black, location: 0.88),
                    .init(color: .clear, location: 1.0),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .hidesNavigationBarChrome()
        // Belt and braces: catch the Menu button and pop back even if focus drifts off the focusable rows.
        .onExitCommandCompat { dismiss() }
    }
}
