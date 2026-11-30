import Foundation

/// `CatalogItemDetail.themes`, the only part of the detail this service reads.
nonisolated struct SiloThemesDetailDTO: Decodable, Sendable {
    nonisolated struct Song: Decodable, Sendable {
        let id: String
    }

    nonisolated struct Set: Decodable, Sendable {
        let items: SiloList<Song>?
    }

    let themes: Set?
}

/// `ThemeSongsCapability`.
nonisolated struct SiloThemeCapabilityDTO: Decodable, Sendable {
    let allowed: Bool?
    let state: String?
}

/// `ThemePlayback`. The link is a short-lived grant, relative to the server or on a proxy node.
nonisolated struct SiloThemePlaybackDTO: Decodable, Sendable {
    let url: String
}

nonisolated struct SiloThemePlaybackBody: Encodable, Sendable {
    nonisolated struct Format: Encodable, Sendable {
        let container: String
        let audioCodec: String?
    }

    let acceptedFormats: [Format]
}

nonisolated enum SiloThemeEncoding {
    static func capabilityRequest() -> SiloRequest {
        SiloRequest("catalog/themes/capabilities", scope: .profile)
    }

    /// What AVPlayer opens as it is. Anything else Silo converts to AAC in audio-only MP4 when the list
    /// names it, so the song plays whatever the library holds.
    static let acceptedFormats = SiloThemePlaybackBody(acceptedFormats: [
        .init(container: "mp3", audioCodec: nil),
        .init(container: "aac", audioCodec: nil),
        .init(container: "m4a", audioCodec: nil),
        .init(container: "mp4", audioCodec: "aac"),
        .init(container: "flac", audioCodec: nil),
    ])

    static func playbackRequest(itemID: String, themeID: String) -> SiloRequest {
        SiloRequest(.post, "catalog/items/\(itemID)/themes/\(themeID)/playback", body: acceptedFormats, scope: .profile)
    }
}

/// Theme songs from the item's own detail. Silo grants each play a link, so a song is asked for
/// every time it is wanted (the grant expires, a converted one cannot be replayed).
@MainActor
final class SiloThemeSongService: ThemeSongBackend {
    private let client: SiloClient
    private var allowed: Bool?

    init(client: SiloClient) {
        self.client = client
    }

    func themeSong(userID: String, itemID: String) async throws -> ThemeSongTarget? {
        if allowed == nil {
            let capability = try await client.send(SiloThemeEncoding.capabilityRequest(), as: SiloThemeCapabilityDTO.self)
            allowed = capability.allowed != false && (capability.state ?? "available") == "available"
        }
        guard allowed == true else { return nil }
        let detail = try await client.send(SiloQueryEncoding.itemRequest(id: itemID), as: SiloThemesDetailDTO.self)
        guard let song = detail.themes?.items?.values.first else { return nil }
        let grant = try await client.send(SiloThemeEncoding.playbackRequest(itemID: itemID, themeID: song.id),
                                          as: SiloThemePlaybackDTO.self)
        guard let url = Self.resolve(grant.url, base: client.verifiedBaseURL) else { return nil }
        return ThemeSongTarget(songID: song.id, url: url)
    }

    /// The grant's token rides in its link, so an absolute one goes only where the verified address
    /// is, the rule the playback route follows. A grant on a proxy node's origin is refused until
    /// the player takes stream origins a plan names. A relative link is anchored on the verified
    /// address only.
    static func resolve(_ link: String, base: URL?) -> URL? {
        guard let url = URL(string: link), let base else { return nil }
        if url.scheme != nil { return SiloPlaybackService.sameOrigin(url, base) ? url : nil }
        return SiloArtworkResolver.anchor(url, on: base)
    }
}
