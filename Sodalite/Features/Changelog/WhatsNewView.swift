import SwiftUI

/// Post-update modal showing the latest release's highlights; fires once after upgrade, then ChangelogPreferences marks it seen. Dismiss button pinned to bottom safe-area inset so it never gets pushed off.
struct WhatsNewView: View {
    let entry: ChangelogEntry
    let onDismiss: () -> Void

    /// Focus-scope namespace so the first highlight row takes default focus, not the leading-top safeAreaInset dismiss button.
    @Namespace private var focusNamespace
    @Environment(\.horizontalSizeClass) private var hSizeClass

    private var isCompact: Bool { hSizeClass == .compact }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                header
                highlightsList
            }
            .frame(maxWidth: 1100)
            .frame(maxWidth: .infinity)
        }
        .focusScopeCompat(focusNamespace)
        // Bottom edge-fade "scrollable" cue, only the bottom 6% so a focused edge highlight stays readable.
        .mask(
            LinearGradient(
                stops: [
                    .init(color: .black, location: 0),
                    .init(color: .black, location: 0.94),
                    .init(color: .clear, location: 1.0),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Pin the Got-it CTA to the bottom edge so it stays visible however tall the list grows.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            dismissButton
                .frame(maxWidth: .infinity)
        }
        // Menu button on the Siri Remote also dismisses.
        .onExitCommandCompat { onDismiss() }
    }

    private var header: some View {
        VStack(spacing: 12) {
            Text(String(localized: "changelog.modal.kicker", defaultValue: "What's New"))
                .font(.headline)
                .foregroundStyle(.tint)
                .textCase(.uppercase)
                .tracking(2)

            // Brand name + version verbatim across languages, no catalog entry needed.
            Text("Sodalite \(entry.version)")
                .font(.system(size: isCompact ? 38 : 56, weight: .bold))
                .multilineTextAlignment(.center)
        }
        .padding(.top, isCompact ? 40 : 80)
        .padding(.bottom, isCompact ? 28 : 50)
    }

    /// Lazy: a release carries dozens of highlights, and building every focusable row at once
    /// stalled the cover's slide-in.
    private var highlightsList: some View {
        LazyVStack(alignment: .leading, spacing: 28) {
            ForEach(Array(entry.highlights.enumerated()), id: \.element.id) { index, highlight in
                ChangelogHighlightRow(
                    highlight: highlight,
                    style: .modal,
                    defaultFocusScope: index == 0 ? focusNamespace : nil
                )
            }
        }
        .frame(maxWidth: 760)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, isCompact ? 20 : 80)
        // Padding-as-margin (not a trailing spacer) so a single down-press from the last row routes to the dismiss button, not into empty scroll space.
        .padding(.bottom, 40)
    }

    private var dismissButton: some View {
        Button {
            onDismiss()
        } label: {
            Text(String(
                localized: "changelog.modal.dismiss",
                defaultValue: "Got it"
            ))
            .font(.body)
            .fontWeight(.semibold)
            .padding(.horizontal, 56)
            .padding(.vertical, 16)
        }
        .buttonStyle(SettingsTileButtonStyle())
        .padding(.vertical, 30)
    }
}
