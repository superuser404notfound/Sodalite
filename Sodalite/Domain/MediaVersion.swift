import Foundation

/// One file of an item. An item with a 4K and a 1080p copy has two.
nonisolated struct MediaVersion: Codable, Sendable, Hashable, Identifiable {
    let id: String
    let name: String?
    let path: String?
    let container: String?
    let size: Int64?
    let bitrate: Int?
    /// nil when the server did not list the file's tracks; an item then falls back to its own list.
    let tracks: [MediaTrack]?
    /// A stand-in for versions the server resolves later. AIOMetadata's emulated Jellyfin lists two
    /// of them on every item ("Streams load when played", "Load the stream list") and swaps the real
    /// ones in when the item is fetched asking for `MediaSources`.
    let isPlaceholder: Bool
    /// A Blu-ray (BDMV) or DVD (VIDEO_TS) folder (Sodalite#185). The server has no single file to
    /// hand over for one. It refuses direct play, and it answers even a request for the original
    /// bytes by starting ffmpeg, so every request that expects them (scrub stills, the HDR10+ probe)
    /// costs the server an encode session instead.
    let isDiscFolder: Bool

    init(id: String, name: String? = nil, path: String? = nil, container: String? = nil, size: Int64? = nil,
         bitrate: Int? = nil, tracks: [MediaTrack]? = nil, isPlaceholder: Bool = false, isDiscFolder: Bool = false) {
        self.id = id
        self.name = name
        self.path = path
        self.container = container
        self.size = size
        self.bitrate = bitrate
        self.tracks = tracks
        self.isPlaceholder = isPlaceholder
        self.isDiscFolder = isDiscFolder
    }

    /// The same version with another track list: the local file of a transcode carries fewer tracks.
    func replacingTracks(_ tracks: [MediaTrack]) -> MediaVersion {
        MediaVersion(id: id, name: name, path: path, container: container, size: size, bitrate: bitrate,
                     tracks: tracks, isPlaceholder: isPlaceholder, isDiscFolder: isDiscFolder)
    }
}

extension MediaVersion {
    private enum CodingKeys: String, CodingKey {
        case id, name, path, container, size, bitrate, tracks, isPlaceholder, isDiscFolder
    }

    /// Only the id is required. A track this build cannot read is left out, the rest of the version stays.
    nonisolated init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try c.decode(String.self, forKey: .id),
            name: c.lenient(String.self, forKey: .name),
            path: c.lenient(String.self, forKey: .path),
            container: c.lenient(String.self, forKey: .container),
            size: c.lenient(Int64.self, forKey: .size),
            bitrate: c.lenient(Int.self, forKey: .bitrate),
            tracks: c.lossyList(MediaTrack.self, forKey: .tracks),
            isPlaceholder: c.lenient(Bool.self, forKey: .isPlaceholder) ?? false,
            isDiscFolder: c.lenient(Bool.self, forKey: .isDiscFolder) ?? false
        )
    }
}
