import Foundation

/// What a server already worked out about an item's best file, sent along with the card so the
/// poster's corner pills need no read of the streams. Silo sends it on every card
/// (`overlay_summary`). Jellyfin and Plex leave it nil, and their pills come from the tracks.
nonisolated struct FormatSummary: Codable, Sendable, Hashable {
    /// The picture's line count ("2160p" is 2160).
    var lines: Int?
    var isInterlaced: Bool
    var dynamicRange: DynamicRange?
    var hasAtmos: Bool

    init(lines: Int? = nil, isInterlaced: Bool = false, dynamicRange: DynamicRange? = nil, hasAtmos: Bool = false) {
        self.lines = lines
        self.isInterlaced = isInterlaced
        self.dynamicRange = dynamicRange
        self.hasAtmos = hasAtmos
    }

    private enum CodingKeys: String, CodingKey { case lines, isInterlaced, dynamicRange, hasAtmos }

    nonisolated init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            lines: c.lenient(Int.self, forKey: .lines),
            isInterlaced: c.lenient(Bool.self, forKey: .isInterlaced) ?? false,
            dynamicRange: c.lenient(DynamicRange.self, forKey: .dynamicRange),
            hasAtmos: c.lenient(Bool.self, forKey: .hasAtmos) ?? false
        )
    }
}
