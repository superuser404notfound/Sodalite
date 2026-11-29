import Foundation

/// A chapter of a file, or one of the markers some servers keep in the same list.
nonisolated struct Chapter: Codable, Sendable, Hashable {
    /// The server's number for the chapter, which its chapter image is addressed by. nil when the
    /// server numbers them only by their place in the list.
    var index: Int?
    var start: Duration
    var name: String?
    /// Set only when the server rendered a thumbnail for the chapter.
    var image: ArtworkRef?
    /// A marker (an intro or credits point), not a chapter a viewer would jump to.
    var isMarker: Bool

    init(index: Int? = nil, start: Duration, name: String? = nil, image: ArtworkRef? = nil, isMarker: Bool = false) {
        self.index = index
        self.start = start
        self.name = name
        self.image = image
        self.isMarker = isMarker
    }
}

extension Chapter {
    private enum CodingKeys: String, CodingKey {
        case index, start, name, image, isMarker
    }

    /// The start is required, the rest reads as nil or false when this build cannot read it.
    nonisolated init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            index: c.lenient(Int.self, forKey: .index),
            start: try c.decode(Duration.self, forKey: .start),
            name: c.lenient(String.self, forKey: .name),
            image: c.lenient(ArtworkRef.self, forKey: .image),
            isMarker: c.lenient(Bool.self, forKey: .isMarker) ?? false
        )
    }
}
