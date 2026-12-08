import Foundation

/// Subset of Jellyfin's item DTO the TopShelf renders; PascalCase keys so the same JSON the main app receives decodes here unmassaged. Codable (not just Decodable) so TopShelfCache can persist items for the offline fallback.
nonisolated struct TopShelfItem: Codable, Sendable {
    let id: String
    let name: String
    let type: TopShelfItemType
    let seriesName: String?
    let seriesId: String?
    let parentIndexNumber: Int?
    let indexNumber: Int?
    let imageTags: TopShelfImageTags?
    let backdropImageTags: [String]?
    let parentBackdropImageTags: [String]?
    let parentThumbImageTag: String?
    let parentThumbItemId: String?
    let runTimeTicks: Int64?
    let userData: TopShelfUserData?
    let providerIds: [String: String]?
    /// The links of a Silo card, nil for Jellyfin, whose pictures are built from the tags above.
    /// Signed, so they age; the cell files they fill are named by path (`ResumeBarFile`,
    /// `SiloShelfArtwork`), which is what lets a cached row still find its picture.
    var siloArtwork: TopShelfSiloArtwork? = nil
    /// A Plex item's picture paths on its server (`/library/metadata/1/thumb/1796677109`), nil
    /// elsewhere. No token in them: the URL is built at render time with the session's token.
    var plexArtwork: TopShelfSiloArtwork? = nil
    /// The secondary server this came from in a combined shelf (Sodalite#218), stamped after the
    /// fetch rather than read off `ServerId`: two servers cloned from one setup can share that.
    /// nil for the active server. Not a Jellyfin field; it only round-trips through the cache.
    var sourceServerID: String?

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
        case type = "Type"
        case seriesName = "SeriesName"
        case seriesId = "SeriesId"
        case parentIndexNumber = "ParentIndexNumber"
        case indexNumber = "IndexNumber"
        case imageTags = "ImageTags"
        case backdropImageTags = "BackdropImageTags"
        case parentBackdropImageTags = "ParentBackdropImageTags"
        case parentThumbImageTag = "ParentThumbImageTag"
        case parentThumbItemId = "ParentThumbItemId"
        case runTimeTicks = "RunTimeTicks"
        case userData = "UserData"
        case providerIds = "ProviderIds"
        case siloArtwork = "SodaliteSiloArtwork"
        case plexArtwork = "SodalitePlexArtwork"
        case sourceServerID = "SodaliteSourceServerID"
    }
}

/// A Silo card's picture links (or a Plex item's picture paths), in the slots `TopShelfArtwork`
/// resolves a choice against.
nonisolated struct TopShelfSiloArtwork: Codable, Sendable, Equatable {
    var primary: String?
    var thumb: String?
    var backdrop: String?
    var parentBackdrop: String?
}

nonisolated enum TopShelfItemType: String, Codable, Sendable {
    case movie = "Movie"
    case series = "Series"
    case episode = "Episode"
    case unknown

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = TopShelfItemType(rawValue: raw) ?? .unknown
    }
}

nonisolated struct TopShelfImageTags: Codable, Sendable {
    let primary: String?
    let thumb: String?

    enum CodingKeys: String, CodingKey {
        case primary = "Primary"
        case thumb = "Thumb"
    }
}

/// Per-user playback state; feeds the cell's resume bar.
nonisolated struct TopShelfUserData: Codable, Sendable {
    let playedPercentage: Double?
    let playbackPositionTicks: Int64?
    let lastPlayedDate: String?

    enum CodingKeys: String, CodingKey {
        case playedPercentage = "PlayedPercentage"
        case playbackPositionTicks = "PlaybackPositionTicks"
        case lastPlayedDate = "LastPlayedDate"
    }
}

nonisolated extension TopShelfItem {
    /// The cell's identity on the shelf and in the artwork file names. The bare item id for the
    /// active server, so nothing a single-server shelf already rendered changes name; a secondary's
    /// carries its server, since two servers can hold the same id. Item first: `ResumeBarFile`
    /// keeps 48 characters of it, which must still hold the whole item id.
    var shelfKey: String {
        sourceServerID.map { "\(id)-\($0)" } ?? id
    }

    func stamped(serverID: String?) -> TopShelfItem {
        var copy = self
        copy.sourceServerID = serverID
        return copy
    }

    /// The two rows as the shelf shows them: an item appears once, in Continue Watching if it is
    /// there. `EnableResumable=false` keeps a part-watched episode out of Next Up on current
    /// servers, older ones ignore it, and a repeated identifier is one the shelf has no use for.
    static func shelfRows(resume: [TopShelfItem],
                          nextUp: [TopShelfItem]) -> (resume: [TopShelfItem], nextUp: [TopShelfItem]) {
        var seen = Set<String>()
        let resume = resume.filter { seen.insert($0.shelfKey).inserted }
        let nextUp = nextUp.filter { seen.insert($0.shelfKey).inserted }
        return (resume, nextUp)
    }

    /// Wide thumbnail for the carousel cell, along whichever chain the viewer picked in Settings
    /// (`TopShelfArtwork`). Episode resolution is capped at the server's image-extraction-width
    /// setting (320 old default, can't upscale client-side), which is the reason the choice exists:
    /// a still that reads fine on a card can be soft on a cell three times its width.
    func topShelfImageURL(baseURL: URL, token: String, artwork: TopShelfArtwork.Choice) -> URL? {
        if let siloArtwork {
            // The same chains, with the link standing in for the tag. Silo has no show Thumb.
            let links = TopShelfArtwork.Available(isEpisode: type == .episode, itemID: id, seriesID: seriesId,
                                                  primary: siloArtwork.primary, thumb: siloArtwork.thumb,
                                                  backdrop: siloArtwork.backdrop,
                                                  parentBackdrop: siloArtwork.parentBackdrop,
                                                  parentThumb: nil, parentThumbID: nil)
            return TopShelfArtwork.source(for: artwork, links).flatMap { SiloArtworkLink.resolve($0.tag, on: baseURL) }
        }
        if let plexArtwork {
            // Plex has no landscape show Thumb either; the show's `thumb` is its poster.
            let paths = TopShelfArtwork.Available(isEpisode: type == .episode, itemID: id, seriesID: seriesId,
                                                  primary: plexArtwork.primary, thumb: plexArtwork.thumb,
                                                  backdrop: plexArtwork.backdrop,
                                                  parentBackdrop: plexArtwork.parentBackdrop,
                                                  parentThumb: nil, parentThumbID: nil)
            return TopShelfArtwork.source(for: artwork, paths).flatMap { PlexShelfLink.image($0.tag, on: baseURL, token: token) }
        }
        guard let source = TopShelfArtwork.source(for: artwork, available) else { return nil }
        return imageURL(baseURL: baseURL,
                        itemID: source.itemID,
                        kind: source.kind.rawValue,
                        tag: source.tag,
                        token: token)
    }

    private var available: TopShelfArtwork.Available {
        TopShelfArtwork.Available(isEpisode: type == .episode,
                                  itemID: id,
                                  seriesID: seriesId,
                                  primary: imageTags?.primary,
                                  thumb: imageTags?.thumb,
                                  backdrop: backdropImageTags?.first,
                                  parentBackdrop: parentBackdropImageTags?.first,
                                  parentThumb: parentThumbImageTag,
                                  parentThumbID: parentThumbItemId)
    }

    /// The cell as the artwork renderer wants it. Both callers go through this: the extension when
    /// it has to render on the spot, and the app when it renders ahead of time. Two mappings would
    /// be two chances to pick a different picture, and the file names would then miss each other.
    nonisolated func artworkCell(session: SharedSession,
                                 artwork: TopShelfArtwork.Choice) -> ResumeBarArtwork.Cell? {
        guard let remote = topShelfImageURL(baseURL: session.baseURL,
                                            token: session.accessToken,
                                            artwork: artwork)
        else { return nil }
        return ResumeBarArtwork.Cell(itemID: shelfKey, remote: remote, fraction: topShelfProgress)
    }

    /// Resume bar for the cell. Percentage first (what /Items/Resume returns), ticks as the
    /// fallback for anything that only carries a position.
    var topShelfProgress: Double? {
        TopShelfProgress.fraction(playedPercentage: userData?.playedPercentage,
                                  positionTicks: userData?.playbackPositionTicks,
                                  runTimeTicks: runTimeTicks)
    }

    /// Card headline: movies render bare name; episodes prefix series + S/E breadcrumb (the still alone doesn't identify the show).
    /// A title veiled by `TopShelfTitleVeil` drops out and leaves the series and the numbers.
    func topShelfTitle(veil: TopShelfTitleVeil = .off) -> String {
        guard type == .episode, let series = seriesName else { return name }
        return EpisodeMetadataFormatter.label(seriesName: series,
                                              season: parentIndexNumber,
                                              episode: indexNumber,
                                              title: veil.hidesTitle(of: self) ? nil : name)
    }

    /// format=Jpg so the image-cache daemon never hits a WebP/AVIF response ImageIO can choke on in
    /// the tight extension budget, and it costs nothing on a JPEG source, which Jellyfin passes
    /// through unconverted. The width is `ImageWidth.topShelfSource`, a cap rather than a request,
    /// and no `quality`: both exist to stop the server re-encoding a file it could hand over as it
    /// is. enableImageEnhancers=false skips a downscaling server transform. The token goes under
    /// both names: Jellyfin 12 reads only `ApiKey`, servers before 10.9 only `api_key`.
    private func imageURL(baseURL: URL, itemID: String, kind: String, tag: String, token: String) -> URL? {
        var base = baseURL.absoluteString
        while base.hasSuffix("/") { base.removeLast() }
        let raw = "\(base)/Items/\(itemID)/Images/\(kind)?tag=\(tag)&maxWidth=\(ImageWidth.topShelfSource)&format=Jpg&enableImageEnhancers=false&api_key=\(token)&ApiKey=\(token)"
        return URL(string: raw)
    }
}
