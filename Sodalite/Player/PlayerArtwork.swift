import Foundation

/// The player's artwork URLs. They are built from the playback service's address at the player's
/// own quality and without a token, not through the artwork service, so their strings stay what the
/// player always requested.
@MainActor
enum PlayerArtwork {
    /// Episode dropdown thumbnails, 120x68pt on tvOS and 64x38 on a phone, so thumbnails and not cards.
    static func episodeThumbnailURL(for item: JellyfinItem, baseURL: URL) -> URL? {
        let art = item.artwork
        return JellyfinArtworkResolver.playerURL(
            for: art.primary ?? art.backdrops.first ?? art.parentBackdrops.first,
            base: "\(baseURL)", maxWidth: ImageWidth.thumbnail, quality: 80)
    }

    /// Remote view poster (Sodalite#156). An episode shows its SERIES poster, the portrait shape the
    /// screen is laid out around. Sized like the system Now Playing cover.
    static func remoteViewArtworkURL(for item: JellyfinItem, baseURL: URL) -> URL? {
        let art = item.artwork
        return JellyfinArtworkResolver.playerURL(
            for: (item.kind == .episode ? art.seriesPrimary : nil) ?? art.primary ?? art.backdrops.first,
            base: "\(baseURL)", maxWidth: ImageWidth.cover, quality: 85)
    }

    /// The landscape remote view's 16:9 art. Backdrop first, then the episode's own still, and the
    /// portrait poster last, because a filled screen beats a black one.
    static func remoteViewBackdropURL(for item: JellyfinItem, baseURL: URL) -> URL? {
        let art = item.artwork
        let wide = art.backdrops.first ?? art.parentBackdrops.first ?? (item.kind == .episode ? art.primary : nil)
        return JellyfinArtworkResolver.playerURL(
            for: wide, base: "\(baseURL)", maxWidth: ImageWidth.fullBleed, quality: 85)
            ?? remoteViewArtworkURL(for: item, baseURL: baseURL)
    }

    /// System Now Playing artwork, sized like the music screen's cover so one item is not fetched at
    /// two widths for the same slot. With `usesSeriesPoster` an episode shows its series poster,
    /// which fills the square slot better than a landscape still.
    static func nowPlayingURL(for item: JellyfinItem, baseURL: URL, usesSeriesPoster: Bool) -> URL? {
        let base = baseURL.absoluteString
        if usesSeriesPoster, item.kind == .episode, let seriesId = item.seriesId {
            // Tagless when the episode carries no series tag, so the query keeps its own order here.
            let tagParam = item.artwork.seriesPrimary?.tag.map { "&tag=\($0)" } ?? ""
            return URL(string: "\(base)/Items/\(seriesId)/Images/Primary?maxWidth=\(ImageWidth.cover)&quality=85\(tagParam)")
        }
        let art = item.artwork
        return JellyfinArtworkResolver.playerURL(
            for: art.primary ?? art.backdrops.first ?? art.parentBackdrops.first,
            base: base, maxWidth: ImageWidth.cover, quality: 85)
    }
}
