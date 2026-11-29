import Foundation

/// Which image of an item a reference points at.
nonisolated enum ArtworkSlot: String, Codable, Hashable, Sendable {
    case primary, backdrop, thumb, logo, banner
}

/// An image as the server describes it. The backend of the item's server turns it into a URL, so a
/// reference never holds an address or a token.
nonisolated enum ArtworkRef: Codable, Hashable, Sendable {
    /// `index` counts the item's images of one slot from 0; the first is the one asked for without it.
    case item(id: String, slot: ArtworkSlot, index: Int?, tag: String?)
    case person(id: String, tag: String?)
    case user(id: String, tag: String?)
    /// A chapter thumbnail the server rendered. `index` is the server's number for the chapter.
    case chapter(itemID: String, index: Int, tag: String)
    /// A finished URL, for backends that hand out presigned links.
    case url(URL, expires: Date?)

    /// The server's version stamp for the image, nil for a finished URL.
    var tag: String? {
        switch self {
        case .item(_, _, _, let tag), .person(_, let tag), .user(_, let tag): tag
        case .chapter(_, _, let tag): tag
        case .url: nil
        }
    }
}

/// A compact preview a view can paint while the image loads.
nonisolated struct ArtworkPlaceholder: Codable, Hashable, Sendable {
    enum Kind: String, Codable, Hashable, Sendable { case blurHash, thumbHash }
    let kind: Kind
    let hash: String
}

/// Every image an item carries, plus the ones it borrows from its series or album.
nonisolated struct ArtworkSet: Codable, Hashable, Sendable {
    var primary: ArtworkRef?
    var backdrops: [ArtworkRef]
    var thumb: ArtworkRef?
    var logo: ArtworkRef?
    var banner: ArtworkRef?
    var parentBackdrops: [ArtworkRef]
    var seriesPrimary: ArtworkRef?
    var albumPrimary: ArtworkRef?
    var placeholders: [ArtworkSlot: ArtworkPlaceholder]

    init(
        primary: ArtworkRef? = nil,
        backdrops: [ArtworkRef] = [],
        thumb: ArtworkRef? = nil,
        logo: ArtworkRef? = nil,
        banner: ArtworkRef? = nil,
        parentBackdrops: [ArtworkRef] = [],
        seriesPrimary: ArtworkRef? = nil,
        albumPrimary: ArtworkRef? = nil,
        placeholders: [ArtworkSlot: ArtworkPlaceholder] = [:]
    ) {
        self.primary = primary
        self.backdrops = backdrops
        self.thumb = thumb
        self.logo = logo
        self.banner = banner
        self.parentBackdrops = parentBackdrops
        self.seriesPrimary = seriesPrimary
        self.albumPrimary = albumPrimary
        self.placeholders = placeholders
    }
}

extension ArtworkSet {
    private enum CodingKeys: String, CodingKey {
        case primary, backdrops, thumb, logo, banner, parentBackdrops, seriesPrimary, albumPrimary, placeholders
    }

    /// A reference or placeholder this build cannot read (a new slot, kind or reference case) is
    /// left out; the rest of the set stays.
    nonisolated init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // The dictionary is stored as a flat key, value list (ArtworkSlot is no CodingKey), so it
        // is read twice, once per element type, and paired by position. Every element fails one of
        // the two reads by design, so only a pair that fails both ways counts as a drop.
        let slots = container.unreportedLossyList(ArtworkSlot.self, forKey: .placeholders) ?? []
        let previews = container.unreportedLossyList(ArtworkPlaceholder.self, forKey: .placeholders) ?? []
        var placeholders: [ArtworkSlot: ArtworkPlaceholder] = [:]
        var pairs = 0
        for pair in stride(from: 0, to: min(slots.count, previews.count) - 1, by: 2) {
            pairs += 1
            if let slot = slots[pair], let preview = previews[pair + 1] { placeholders[slot] = preview }
        }
        LossyDecodeReport.droppedElements(pairs - placeholders.count, of: pairs,
                                          field: CodingKeys.placeholders.stringValue)
        self.init(
            primary: container.lenient(ArtworkRef.self, forKey: .primary),
            backdrops: container.lossyList(ArtworkRef.self, forKey: .backdrops) ?? [],
            thumb: container.lenient(ArtworkRef.self, forKey: .thumb),
            logo: container.lenient(ArtworkRef.self, forKey: .logo),
            banner: container.lenient(ArtworkRef.self, forKey: .banner),
            parentBackdrops: container.lossyList(ArtworkRef.self, forKey: .parentBackdrops) ?? [],
            seriesPrimary: container.lenient(ArtworkRef.self, forKey: .seriesPrimary),
            albumPrimary: container.lenient(ArtworkRef.self, forKey: .albumPrimary),
            placeholders: placeholders
        )
    }
}
