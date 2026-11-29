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
