import SwiftUI

/// Display-only badge: non-focusable (`allowsHitTesting(false)`, no `.focusable`) so an up-press lands on the Home tab (issue #25). Only renders when there is a second profile on the active server or a second saved server.
///
/// Visibility is handed in, not read here (Sodalite#169). This view is empty until it knows the count,
/// and behind the shell's `if` an empty view is never started: its `.task` never ran, so the count
/// stayed 0 and the badge never showed (measured on device and reproduced on the tvOS 27 simulator).
struct ActiveUserBadge: View {
    @Environment(\.appState) private var appState
    @Environment(\.dependencies) private var dependencies

    let isShown: Bool
    /// iOS: the badge opens the profile picker. nil keeps it display-only, which tvOS needs so an
    /// up-press lands on the Home tab (issue #25).
    var onTap: (() -> Void)? = nil

    private let diameter: CGFloat = 36

    /// tvOS: the tab bar beside it is near-opaque dark on any page, and `.thickMaterial` lands on the
    /// same grey (measured 50 against the bar's 46 over a white backdrop). `.ultraThinMaterial` went
    /// pale there and left the white name unreadable over bright artwork. iOS keeps the thin frost
    /// its chrome circles share.
    #if os(tvOS)
    private static let material: Material = .thickMaterial
    #else
    private static let material: Material = .ultraThinMaterial
    #endif

    var body: some View {
        Group {
            if let user = appState.activeUser, isShown {
                content(for: user)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: isShown)
        .animation(.easeInOut(duration: 0.2), value: appState.activeUser?.id)
    }

    // MARK: - Content

    private func content(for user: UserProfile) -> some View {
        HStack(spacing: 8) {
            Text(user.name)
                .font(.callout)
                .fontWeight(.medium)
                .foregroundStyle(.white)
                .lineLimit(1)
            avatar(for: user)
        }
        // Tight insets so the avatar nearly defines the pill height (compact account chip).
        .padding(.leading, 18)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .background(Capsule().fill(Self.material))
        .overlay(
            Capsule().strokeBorder(Color.Theme.panelEdge, lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.15), radius: 6, y: 3)
        // The tap belongs to the pill, not to the 360 pt slot below. Shaped after the frame, the
        // empty slot caught taps meant for the iPad bar's pinned Settings gear in portrait.
        .contentShape(Capsule())
        .onTapGesture { onTap?() }
        .allowsHitTesting(onTap != nil)
        .accessibilityAddTraits(onTap != nil ? .isButton : [])
        // Width-cap + right-anchor: long names truncate instead of growing left into the tab-bar pills.
        .frame(maxWidth: 360, alignment: .trailing)
        // Title-safe top; negative offset lifts center level with the tab-bar pills (sit above the title-safe inset).
        .padding(.trailing, 6)
        .offset(y: -4)
    }

    private func avatar(for user: UserProfile) -> some View {
        ProfileAvatar(
            name: user.name,
            url: dependencies.activeProfileAvatarURL(user.avatar),
            diameter: diameter,
            font: .system(size: 18, weight: .semibold, design: .rounded)
        )
        .overlay(
            Circle().strokeBorder(Color.Theme.hairline, lineWidth: 1)
        )
    }
}
