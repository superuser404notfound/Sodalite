import SwiftUI

enum MediaCardStyle: Sendable {
    case poster    // Vertical 2:3 (movies, series)
    case landscape // Horizontal 16:9 (episodes, continue watching)
    case square    // 1:1 (album / music covers)

}

struct MediaCard: View {
    let item: MediaItem
    let imageURL: URL?
    /// Tried when `imageURL` is nil or fails (e.g. series Thumb to backdrop/episode still for Continue Watching).
    let fallbackURL: URL?
    let style: MediaCardStyle

    /// Passed explicitly because tvOS's `@Environment(\.isFocused)` doesn't propagate reliably through Button labels; caller forwards from `FocusableCard` or a `@FocusState` match.
    let isFocused: Bool

    /// Sodalite#66. Set where the row paints show-level art (Continue Watching on Backdrop or
    /// Thumb): a series backdrop is marketing art, so the spoiler veil stays off the image.
    let showsSeriesArtwork: Bool
    /// Server name for a same-name collection or playlist from another server (Sodalite#85).
    let serverLabel: String?
    /// A grid's column width. The card shrinks into a narrower column instead of spilling over it
    /// (see `fitted`), and only a 16:9 card on a phone grows to fill a wider one (`gridSize`).
    let fitWidth: CGFloat?

    @Environment(\.dependencies) private var dependencies
    @Environment(\.appState) private var appState
    @Environment(\.horizontalSizeClass) private var hSizeClass
    /// Two in a library grid, where a title has the column to itself; one in a row.
    @Environment(\.mediaCardTitleLines) private var titleLines

    /// Enlarge factor from Appearance settings (1.0 normal), applied to every style so rows stay proportional.
    private var scale: CGFloat { dependencies.appearancePreferences.cardScale }

    private var cardSize: CGSize {
        Self.gridSize(for: style, metrics: LayoutMetrics.current(hSizeClass), scale: scale, fitWidth: fitWidth)
    }

    /// The card's size in a column of `fitWidth`, its plain size without one. Large Cards leave a
    /// phone one 16:9 column, and a card that stopped at its own 260pt there sat in the middle with
    /// bare strips on both sides, so on a phone that shape takes the whole column.
    static func gridSize(
        for style: MediaCardStyle, metrics: LayoutMetrics, scale: CGFloat, fitWidth: CGFloat?
    ) -> CGSize {
        let base = metrics.size(for: style)
        let size = CGSize(width: base.width * scale, height: base.height * scale)
        guard style == .landscape, metrics == .compact, let fitWidth, fitWidth > size.width else {
            return fitted(size, into: fitWidth)
        }
        return CGSize(width: fitWidth, height: (size.height * fitWidth / size.width).rounded())
    }

    /// `size`, scaled down as a whole when `width` is narrower. A 120pt poster in a 112pt column
    /// (a 402pt iPhone, three columns) pushed every row past the screen edge, and the grid's whole
    /// page slid sideways with it; beside the alphabet rail the cards ran into each other instead.
    static func fitted(_ size: CGSize, into width: CGFloat?) -> CGSize {
        guard let width, width > 0, width < size.width else { return size }
        return CGSize(width: width, height: (size.height * width / size.width).rounded())
    }
    private var cardWidth: CGFloat { cardSize.width }

    /// Off the tier's poster width, not this card's, so a landscape card wears the same pill as the
    /// poster beside it (Sodalite#79). The watched badge opposite reads the same width (Sodalite#89).
    private var tierPosterWidth: CGFloat { LayoutMetrics.current(hSizeClass).posterSize.width }

    private var badgeFontSize: CGFloat {
        PosterBadgeMetrics.fontSize(posterWidth: tierPosterWidth, scale: scale)
    }
    private var cardHeight: CGFloat { cardSize.height }

    init(
        item: MediaItem,
        imageURL: URL?,
        fallbackURL: URL? = nil,
        style: MediaCardStyle = .poster,
        isFocused: Bool = false,
        showsSeriesArtwork: Bool = false,
        serverLabel: String? = nil,
        fitWidth: CGFloat? = nil
    ) {
        self.item = item
        self.imageURL = imageURL
        self.fallbackURL = fallbackURL
        self.style = style
        self.isFocused = isFocused
        self.showsSeriesArtwork = showsSeriesArtwork
        self.serverLabel = serverLabel
        self.fitWidth = fitWidth
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            posterImage
            itemInfo
        }
        .frame(width: cardWidth)
        .accessibilityElement(children: .combine)
        .accessibilityValue(accessibilityProgress)
    }

    private var posterImage: some View {
        AsyncCachedImage(url: imageURL, fallbackURL: fallbackURL) { image in
            image
                .resizable()
                .aspectRatio(contentMode: .fill)
        } placeholder: {
            ZStack {
                Rectangle()
                    .fill(Color.Theme.surface)
                Image(systemName: iconForType)
                    .font(.system(size: 40))
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(width: cardWidth, height: cardHeight)
        // Sodalite#50: before the clip so the blur cannot bleed past the tile edge. No type check
        // here, the policy already passes everything that is not an unseen episode or movie.
        .spoilerVeil(for: item, style: .image, veils: !showsSeriesArtwork)
        .clipShape(RoundedRectangle(cornerRadius: ArtworkCorner.radius))
        // The clip is visual only, so without this the artwork stays TAPPABLE where it is invisible.
        // A fill-scaled image overflows the card on one axis by design: a 16:9 still in a 2:3 card
        // draws 320pt wide inside a 120pt frame, so it reached 100pt past both edges and, being a
        // later sibling in the row, sat on top of the card to its left and answered its taps
        // (measured on device, discussion #98: a tap at x=89 fired the card whose frame is 148..268).
        // Only cards whose artwork aspect matches their style were ever safe, which is why it showed
        // up on one row and not the rest.
        .contentShape(RoundedRectangle(cornerRadius: ArtworkCorner.radius))
        .overlay(alignment: .bottom) {
            progressOverlay
        }
        .overlay(alignment: .topLeading) {
            // Music cards are excluded: an album has no picture to describe (Sodalite#79).
            if style != .square {
                PosterBadgeOverlay(item: item, fontSize: badgeFontSize)
            }
        }
        .overlay(alignment: .topTrailing) {
            ArtworkStateBadges(
                isPlayed: item.userState?.played == true,
                posterWidth: tierPosterWidth,
                scale: scale
            )
        }
        .overlay(
            MediaFocusRing(
                cornerRadius: ArtworkCorner.radius,
                isFocused: isFocused
            )
        )
        .focusTilt(isFocused: isFocused, cornerRadius: ArtworkCorner.radius)
    }

    private var itemInfo: some View {
        // Always render the subtitle slot (even empty) so cards keep equal height; otherwise subtitle-less items stagger title y-positions across the row.
        // The reserve keeps every card in a grid row the same height, which the alphabet rail's jump
        // relies on (one cellHeight, Sodalite#86). It sits behind the text instead of inside the
        // title, so a one-line title has its year right under it and the spare line goes below the
        // year. Reserved on the title itself, the year dropped to line 3 (Sodalite#283).
        ZStack(alignment: .topLeading) {
            Self.infoLines(title: " ", subtitle: " ", titleLines: titleLines, reservesSpace: true)
                .hidden()
                .accessibilityHidden(true)
            Self.infoLines(title: displayTitle, subtitle: displaySubtitle ?? " ",
                           titleLines: titleLines, reservesSpace: false)
        }
    }

    /// The title and subtitle as a card draws them. `PlaceholderCard` builds its blank footprint from
    /// the same lines, so a slot keeps its height when its page lands.
    static func infoLines(title: String, subtitle: String, titleLines: Int, reservesSpace: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: title)
                .font(.caption)
                .lineLimit(titleLines, reservesSpace: reservesSpace && titleLines > 1)

            Text(verbatim: subtitle)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private var displayTitle: String {
        let policy = dependencies.spoilerPolicy(userID: appState.activeUser?.id)
        guard style == .landscape, item.kind == .episode else { return policy.displayName(of: item) }
        let label = EpisodeMetadataFormatter.label(season: nil, episode: item.indexNumber,
                                                   title: policy.visibleTitle(of: item))
        return label.isEmpty ? policy.displayName(of: item) : label
    }

    private var displaySubtitle: String? {
        if let serverLabel { return serverLabel }
        if item.kind == .episode, let seriesName = item.seriesName {
            // Season only: the episode number is already on the title line above.
            return EpisodeMetadataFormatter.label(seriesName: seriesName,
                                                  season: item.parentIndexNumber,
                                                  episode: nil, title: nil)
        }
        if let year = item.productionYear {
            return String(year)
        }
        return nil
    }

    @ViewBuilder
    private var progressOverlay: some View {
        if let resumeFraction {
            ResumeProgressBar(fraction: resumeFraction,
                              remaining: item.resumeRemaining?.durationDisplay,
                              posterWidth: tierPosterWidth,
                              scale: scale)
        }
    }

    /// nil means this card shows no progress at all, which is both the bar and what VoiceOver
    /// reads: one source, so the spoken description cannot describe something that is not drawn.
    private var resumeFraction: Double? {
        ResumeIndicator.cardFraction(
            style: style,
            posterProgressEnabled: dependencies.appearancePreferences.showPosterProgress,
            playedPercentage: item.userState?.playedPercentage,
            isPlayed: item.userState?.played == true,
            position: item.userState?.position
        )
    }

    /// Progress was purely visual before this, VoiceOver got nothing from the bar at all. Composed
    /// from a percent style and the same compact remaining string the label shows, so it carries no
    /// sentence of its own into 26 languages.
    private var accessibilityProgress: String {
        guard let resumeFraction else { return "" }
        let percent = resumeFraction.formatted(.percent.precision(.fractionLength(0)))
        guard let remaining = item.resumeRemaining?.durationDisplay else { return percent }
        return "\(percent), \(remaining)"
    }

    private var iconForType: String {
        switch item.kind {
        case .movie: "film"
        case .series: "tv"
        case .episode: "play.rectangle"
        case .season: "tv"
        case .musicAlbum, .audio: "music.note"
        case .video: "play.rectangle"
        case .folder: "folder"
        default: "photo"
        }
    }
}

extension EnvironmentValues {
    /// How many lines a card's title may take. A grid reserves both lines on every card, below the
    /// subtitle, so a row of cards keeps one height whether a title wraps or not.
    @Entry var mediaCardTitleLines: Int = 1
}
