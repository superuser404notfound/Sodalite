import Foundation

/// The image URLs the screens ask for. Each one goes through the backend of the server its item
/// lives on, resolved on every call, so a route change or a new token shows on the next request.
@MainActor
final class ArtworkService {
    /// The backend of a server; nil `serverID` means the active one, and so does a server that is
    /// not taking part (Sodalite#85).
    private let backend: (String?) -> (any MediaBackend)?

    init(backend: @escaping (String?) -> (any MediaBackend)?) {
        self.backend = backend
    }

    func url(_ ref: ArtworkRef?, serverID: String?, maxWidth: Int? = nil, maxHeight: Int? = nil) -> URL? {
        guard let ref else { return nil }
        return backend(serverID)?.artworkURL(ref, maxWidth: maxWidth, maxHeight: maxHeight)
    }

    /// An image of an item by id. Without a tag the server serves whatever it has now, which is
    /// what a logo asked for before the item loaded relies on.
    func imageURL(
        itemID: String,
        serverID: String? = nil,
        slot: ArtworkSlot = .primary,
        tag: String? = nil,
        maxWidth: Int? = nil,
        maxHeight: Int? = nil
    ) -> URL? {
        url(.item(id: itemID, slot: slot, index: nil, tag: tag), serverID: serverID, maxWidth: maxWidth, maxHeight: maxHeight)
    }

    /// The title logo. By id where the server can serve that, so a stub shows its mark on the first
    /// frame and the URL never moves. Silo builds no image from an id and sends a finished link, which
    /// arrives with the item (Sodalite#298).
    func logoURL(itemID: String, ref: ArtworkRef?, serverID: String?, maxWidth: Int, maxHeight: Int) -> URL? {
        imageURL(itemID: itemID, serverID: serverID, slot: .logo, maxWidth: maxWidth, maxHeight: maxHeight)
            ?? url(ref, serverID: serverID, maxWidth: maxWidth, maxHeight: maxHeight)
    }

    func backdropURL(for item: MediaItem, maxWidth: Int = ImageWidth.fullBleed) -> URL? {
        let art = item.artwork
        return url(art.backdrops.first ?? art.parentBackdrops.first, serverID: item.serverID, maxWidth: maxWidth)
    }

    /// Sodalite#50. Skips the item's own backdrop and goes straight to the parent series, so a
    /// veiled episode cannot paint its own art full bleed behind the whole screen.
    func parentBackdropURL(for item: MediaItem, maxWidth: Int = ImageWidth.fullBleed) -> URL? {
        url(item.artwork.parentBackdrops.first, serverID: item.serverID, maxWidth: maxWidth)
    }

    /// Sodalite#66. Show-level art only: the series backdrop, else the series poster. Never the
    /// item's own still or backdrop, so a veiled episode can be painted unblurred wherever the
    /// user asked for show art (Continue Watching set to Backdrop or Thumb).
    func seriesArtworkURL(for item: MediaItem, maxWidth: Int = ImageWidth.wideCard) -> URL? {
        let art = item.artwork
        return url(art.parentBackdrops.first ?? art.seriesPrimary, serverID: item.serverID, maxWidth: maxWidth)
    }

    /// Episode thumbnail fallback chain: own primary, own thumb, own backdrop, series backdrop, series poster.
    func episodeThumbnailURL(for item: MediaItem, maxWidth: Int = ImageWidth.wideCard) -> URL? {
        let art = item.artwork
        let ref = art.primary ?? art.thumb ?? art.backdrops.first ?? art.parentBackdrops.first
            ?? (item.kind == .episode ? art.seriesPrimary : nil)
        return url(ref, serverID: item.serverID, maxWidth: maxWidth)
    }

    /// 16:9 card art in a folder-browsed library (Sodalite#180). A video's own primary is already its
    /// still; a folder's primary is usually a portrait or a square channel avatar, so its thumb and
    /// backdrop go first and the primary is the last resort.
    func folderBrowseArtworkURL(for item: MediaItem, maxWidth: Int = ImageWidth.wideCard) -> URL? {
        guard item.kind == .folder else { return episodeThumbnailURL(for: item, maxWidth: maxWidth) }
        let art = item.artwork
        if let ref = art.thumb ?? art.backdrops.first {
            return url(ref, serverID: item.serverID, maxWidth: maxWidth)
        }
        return posterURL(for: item, maxWidth: maxWidth)
    }

    func posterURL(for item: MediaItem, maxWidth: Int = ImageWidth.card) -> URL? {
        let art = item.artwork
        return url(art.primary ?? (item.kind == .episode ? art.seriesPrimary : nil),
                   serverID: item.serverID, maxWidth: maxWidth)
    }

    /// Music cover: album primary image else the item's own poster.
    func musicCoverURL(for item: MediaItem, maxWidth: Int = ImageWidth.card) -> URL? {
        if let album = item.artwork.albumPrimary {
            return url(album, serverID: item.serverID, maxWidth: maxWidth)
        }
        return posterURL(for: item, maxWidth: maxWidth)
    }

    /// Sodalite#84. Tile art for a library (CollectionFolder / UserView): its own Primary image,
    /// else its Thumb. Nil when the library carries neither, which is what leaves the generic-icon
    /// tile on screen.
    func libraryArtworkURL(for library: MediaLibrary, maxWidth: Int = ImageWidth.wideCard) -> URL? {
        url(library.artwork.primary ?? library.artwork.thumb, serverID: library.serverID, maxWidth: maxWidth)
    }

    func personImageURL(personID: String, tag: String?, maxWidth: Int = ImageWidth.avatar, serverID: String? = nil) -> URL? {
        url(.person(id: personID, tag: tag), serverID: serverID, maxWidth: maxWidth)
    }

    /// A user avatar on the server of `serverID`. Nil when there is none, so the UI falls back to initials.
    func userProfileImageURL(_ avatar: ArtworkRef?, maxWidth: Int = ImageWidth.avatar, serverID: String? = nil) -> URL? {
        url(avatar, serverID: serverID, maxWidth: maxWidth)
    }

    /// Avatar on a named server rather than the active one. The server list and the launch picker draw the remembered profiles of EVERY known server, and the active session answers for whichever one happens to be active, so those URLs pointed at the wrong host with an id it does not know and answered 404 into the initials placeholder (Sodalite#119). It never carries a token. `AsyncCachedImage` attaches `X-Emby-Token` only for a session's own host, and a token here could only go to a host nothing proved.
    func userProfileImageURL(_ avatar: ArtworkRef?, baseURL: URL, maxWidth: Int = ImageWidth.avatar) -> URL? {
        guard let avatar else { return nil }
        return BackendFactory.anonymousArtworkURL(avatar, baseURL: baseURL, maxWidth: maxWidth)
    }
}
