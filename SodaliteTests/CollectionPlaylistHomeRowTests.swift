import Testing
import Foundation
@testable import Sodalite

/// Collections and Playlists were opt-in rows nobody found: a reporter took the missing shelves for
/// a missing feature (mikepaggi, Sodalite#73). Both are on by default now, which is safe because a
/// server without either renders nothing (HomeViewModel drops empty rows before display).
///
/// Playlists carries one condition: Jellyfin fixes a playlist's media type at creation and returns
/// audio and video playlists from the same query, while the playlist screen lists video leaves only.
/// An audio playlist on a video shelf therefore opens a page with no list and two buttons that
/// enqueue nothing, so the row has to drop them before the default can be turned on.
struct CollectionPlaylistHomeRowTests {

    private func json(type: String, mediaType: String?) -> Data {
        let media = mediaType.map { ",\"MediaType\":\"\($0)\"" } ?? ""
        return Data("{\"Id\":\"p1\",\"Name\":\"Item\",\"Type\":\"\(type)\"\(media)}".utf8)
    }

    private func item(type: String, mediaType: String?) -> MediaItem {
        try! JSONDecoder().decodeJellyfinItem(from: json(type: type, mediaType: mediaType))
    }

    /// The wire shape, where the media type is still a word.
    private func dto(type: String, mediaType: String?) -> JellyfinItemDTO {
        try! JSONDecoder().decode(JellyfinItemDTO.self, from: json(type: type, mediaType: mediaType))
    }

    @Test func bothRowsAreEnabledByDefault() {
        #expect(HomeRowType.collections.defaultEnabled)
        #expect(HomeRowType.playlists.defaultEnabled)
        let defaults = HomeRowConfig.defaultConfig()
        #expect(defaults.first { $0.type == .collections }?.isEnabled == true)
        #expect(defaults.first { $0.type == .playlists }?.isEnabled == true)
    }

    /// Placement, not just presence: both sit above Genres, which is the last shelf that carries
    /// no titles of its own. A collection is library content and outranks a tag wall.
    @Test func bothRowsSitAboveGenresByDefault() {
        let defaults = HomeRowConfig.defaultConfig()
        func order(_ type: HomeRowType) -> Int {
            defaults.first { $0.type == type }?.sortOrder ?? Int.max
        }
        #expect(order(.collections) < order(.genres))
        #expect(order(.playlists) < order(.genres))
        #expect(order(.discoverProviders) < order(.collections))
    }

    /// A saved layout wins over a changed default: reconciliation only appends types it has never
    /// seen, so nobody's home screen grows a row behind their back on update.
    @Test func changedDefaultDoesNotOverrideASavedLayout() {
        var stored = HomeRowConfig.defaultConfig()
        for type in [HomeRowType.collections, .playlists] {
            if let idx = stored.firstIndex(where: { $0.type == type }) {
                stored[idx].isEnabled = false
            }
        }

        let after = HomeRowConfig.reconciled(stored: stored, libraries: [])

        #expect(after.first { $0.type == .collections }?.isEnabled == false)
        #expect(after.first { $0.type == .playlists }?.isEnabled == false)
    }

    @Test func audioPlaylistIsRecognised() {
        #expect(item(type: "Playlist", mediaType: "Audio").isAudioPlaylist)
        // Jellyfin's own casing is "Audio"; a server that spells it differently must not slip through.
        #expect(item(type: "Playlist", mediaType: "audio").isAudioPlaylist)
        #expect(!item(type: "Playlist", mediaType: "Video").isAudioPlaylist)
        // Unknown or absent stays visible: dropping it would hide video playlists on any server
        // that does not report the field.
        #expect(!item(type: "Playlist", mediaType: nil).isAudioPlaylist)
    }

    /// The flag is about playlists, not about audio: a music track carries MediaType "Audio" too,
    /// and the rows that legitimately show tracks must not lose them.
    @Test func audioTrackIsNotAnAudioPlaylist() {
        let track = item(type: "Audio", mediaType: "Audio")
        #expect(!track.isAudioPlaylist)
    }

    /// MediaType rides along on a plain /Items response, no `Fields=` entry to forget.
    @Test func mediaTypeDecodesFromTheItemPayload() {
        #expect(dto(type: "Playlist", mediaType: "Video").mediaType == "Video")
        #expect(dto(type: "Playlist", mediaType: nil).mediaType == nil)
    }
}
