import Foundation

/// One size of the scrub thumbnails a server generated. A tile image is a sprite of
/// `tileWidth` x `tileHeight` thumbnails, each `width` x `height`, one every `interval`.
nonisolated struct TrickplayRendition: Codable, Sendable, Hashable {
    let width: Int
    let height: Int
    let tileWidth: Int
    let tileHeight: Int
    let thumbnailCount: Int
    let interval: Duration
    let bandwidth: Int?
}

extension TrickplayRendition {
    private enum CodingKeys: String, CodingKey {
        case width, height, tileWidth, tileHeight, thumbnailCount, interval, bandwidth
    }

    /// The tile geometry is required, a sprite cannot be cut without it. The bandwidth reads as nil
    /// when this build cannot read it.
    nonisolated init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        width = try c.decode(Int.self, forKey: .width)
        height = try c.decode(Int.self, forKey: .height)
        tileWidth = try c.decode(Int.self, forKey: .tileWidth)
        tileHeight = try c.decode(Int.self, forKey: .tileHeight)
        thumbnailCount = try c.decode(Int.self, forKey: .thumbnailCount)
        interval = try c.decode(Duration.self, forKey: .interval)
        bandwidth = c.lenient(Int.self, forKey: .bandwidth)
    }
}
