import Foundation

/// The player's artwork URLs. The backend builds them from the playback address at the player's own
/// quality and without a token, not through the artwork service, so their strings stay what the
/// player always requested.
@MainActor
enum PlayerArtwork {
    /// Episode dropdown thumbnails, 120x68pt on tvOS and 64x38 on a phone, so thumbnails and not cards.
    static func episodeThumbnailURL(for item: MediaItem, backend: any MediaBackend) -> URL? {
        let art = item.artwork
        return url(art.primary ?? art.backdrops.first ?? art.parentBackdrops.first,
                   backend, maxWidth: ImageWidth.thumbnail, quality: 80)
    }

    /// Remote view poster (Sodalite#156). An episode shows its SERIES poster, the portrait shape the
    /// screen is laid out around. Sized like the system Now Playing cover.
    static func remoteViewArtworkURL(for item: MediaItem, backend: any MediaBackend) -> URL? {
        let art = item.artwork
        return url((item.kind == .episode ? art.seriesPrimary : nil) ?? art.primary ?? art.backdrops.first,
                   backend, maxWidth: ImageWidth.cover, quality: 85)
    }

    /// The landscape remote view's 16:9 art. Backdrop first, then the episode's own still, and the
    /// portrait poster last, because a filled screen beats a black one.
    static func remoteViewBackdropURL(for item: MediaItem, backend: any MediaBackend) -> URL? {
        let art = item.artwork
        let wide = art.backdrops.first ?? art.parentBackdrops.first ?? (item.kind == .episode ? art.primary : nil)
        return url(wide, backend, maxWidth: ImageWidth.fullBleed, quality: 85)
            ?? remoteViewArtworkURL(for: item, backend: backend)
    }

    /// System Now Playing artwork, sized like the music screen's cover so one item is not fetched at
    /// two widths for the same slot. With `usesSeriesPoster` an episode shows its series poster,
    /// which fills the square slot better than a landscape still.
    static func nowPlayingURL(for item: MediaItem, backend: any MediaBackend, usesSeriesPoster: Bool) -> URL? {
        if usesSeriesPoster, item.kind == .episode, let seriesId = item.seriesId {
            // Tagless when the episode carries no series tag, so the query keeps its own order here.
            let poster = ArtworkRef.item(id: seriesId, slot: .primary, index: nil, tag: item.artwork.seriesPrimary?.tag)
            return backend.playerArtworkURL(poster, maxWidth: ImageWidth.cover, quality: 85, allowsTagless: true)
        }
        let art = item.artwork
        return url(art.primary ?? art.backdrops.first ?? art.parentBackdrops.first,
                   backend, maxWidth: ImageWidth.cover, quality: 85)
    }

    private static func url(_ ref: ArtworkRef?, _ backend: any MediaBackend, maxWidth: Int, quality: Int) -> URL? {
        ref.flatMap { backend.playerArtworkURL($0, maxWidth: maxWidth, quality: quality, allowsTagless: false) }
    }
}
