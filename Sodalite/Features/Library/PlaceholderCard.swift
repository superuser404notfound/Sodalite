import SwiftUI

/// The not-yet-loaded cell of a sparse grid (Sodalite#86): the card's footprint, no content.
struct PlaceholderCard: View {
    let style: MediaCardStyle
    let isFocused: Bool
    /// The grid's column width, as on `MediaCard`.
    var fitWidth: CGFloat? = nil

    @Environment(\.dependencies) private var dependencies
    @Environment(\.horizontalSizeClass) private var hSizeClass
    @Environment(\.mediaCardTitleLines) private var titleLines

    private var size: CGSize {
        MediaCard.gridSize(
            for: style, metrics: LayoutMetrics.current(hSizeClass),
            scale: dependencies.appearancePreferences.cardScale, fitWidth: fitWidth
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            RoundedRectangle(cornerRadius: ArtworkCorner.radius)
                .fill(Color.Theme.surface)
                .frame(width: size.width, height: size.height)
                .overlay(MediaFocusRing(cornerRadius: ArtworkCorner.radius, isFocused: isFocused))
                .focusTilt(isFocused: isFocused, cornerRadius: ArtworkCorner.radius)
            // The same lines the card reserves, or the slot changes height when its page lands.
            MediaCard.infoLines(title: " ", subtitle: " ", titleLines: titleLines, reservesSpace: true)
        }
        .frame(width: size.width)
        .accessibilityHidden(true)
    }
}
