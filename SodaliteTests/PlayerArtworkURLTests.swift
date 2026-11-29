import Foundation
import Testing
@testable import Sodalite

/// The player's own artwork URLs (quality 80/85, no token, the address as written). Every expected
/// value is a literal captured from the player's URL builders before artwork became references.
@MainActor
struct PlayerArtworkURLTests {
    private let base = URL(string: "http://nas:8096")!
    private let slash = URL(string: "http://nas:8096/jf/")!

    private func item(_ json: String) throws -> JellyfinItem {
        try JSONDecoder().decode(JellyfinItem.self, from: Data(json.utf8))
    }

    private var episode: JellyfinItem {
        get throws { try item(#"{"Id":"e1","Name":"E","Type":"Episode","SeriesId":"s1","ImageTags":{"Primary":"pe"},"SeriesPrimaryImageTag":"ps","ParentBackdropImageTags":["pb0"]}"#) }
    }
    private var episodeWithParentBackdropOnly: JellyfinItem {
        get throws { try item(#"{"Id":"e3","Name":"E","Type":"Episode","SeriesId":"s1","ParentBackdropImageTags":["pb0"]}"#) }
    }
    private var episodeWithoutSeriesTag: JellyfinItem {
        get throws { try item(#"{"Id":"e4","Name":"E","Type":"Episode","SeriesId":"s1","ImageTags":{"Primary":"pe4"}}"#) }
    }
    private var episodeWithSeriesPosterOnly: JellyfinItem {
        get throws { try item(#"{"Id":"e2","Name":"E","Type":"Episode","SeriesId":"s1","SeriesPrimaryImageTag":"ps"}"#) }
    }
    private var movie: JellyfinItem {
        get throws { try item(#"{"Id":"m1","Name":"M","Type":"Movie","ImageTags":{"Primary":"pm"},"BackdropImageTags":["b0","b1"]}"#) }
    }

    @Test func episodeDropdownThumbnail() throws {
        #expect(PlayerArtwork.episodeThumbnailURL(for: try episode, baseURL: base)?.absoluteString
            == "http://nas:8096/Items/e1/Images/Primary?tag=pe&maxWidth=320&quality=80")
        #expect(PlayerArtwork.episodeThumbnailURL(for: try episodeWithParentBackdropOnly, baseURL: base)?.absoluteString
            == "http://nas:8096/Items/s1/Images/Backdrop?tag=pb0&maxWidth=320&quality=80")
        #expect(PlayerArtwork.episodeThumbnailURL(for: try movie, baseURL: base)?.absoluteString
            == "http://nas:8096/Items/m1/Images/Primary?tag=pm&maxWidth=320&quality=80")
    }

    @Test func remotePosterPrefersTheSeries() throws {
        #expect(PlayerArtwork.remoteViewArtworkURL(for: try episode, baseURL: base)?.absoluteString
            == "http://nas:8096/Items/s1/Images/Primary?tag=ps&maxWidth=960&quality=85")
        #expect(PlayerArtwork.remoteViewArtworkURL(for: try episodeWithoutSeriesTag, baseURL: base)?.absoluteString
            == "http://nas:8096/Items/e4/Images/Primary?tag=pe4&maxWidth=960&quality=85")
        #expect(PlayerArtwork.remoteViewArtworkURL(for: try movie, baseURL: base)?.absoluteString
            == "http://nas:8096/Items/m1/Images/Primary?tag=pm&maxWidth=960&quality=85")
    }

    @Test func remoteBackdropFallsToTheEpisodeStillThenThePoster() throws {
        #expect(PlayerArtwork.remoteViewBackdropURL(for: try movie, baseURL: base)?.absoluteString
            == "http://nas:8096/Items/m1/Images/Backdrop?tag=b0&maxWidth=1920&quality=85")
        #expect(PlayerArtwork.remoteViewBackdropURL(for: try episode, baseURL: base)?.absoluteString
            == "http://nas:8096/Items/s1/Images/Backdrop?tag=pb0&maxWidth=1920&quality=85")
        #expect(PlayerArtwork.remoteViewBackdropURL(for: try episodeWithoutSeriesTag, baseURL: base)?.absoluteString
            == "http://nas:8096/Items/e4/Images/Primary?tag=pe4&maxWidth=1920&quality=85")
        #expect(PlayerArtwork.remoteViewBackdropURL(for: try episodeWithSeriesPosterOnly, baseURL: base)?.absoluteString
            == "http://nas:8096/Items/s1/Images/Primary?tag=ps&maxWidth=960&quality=85")
    }

    @Test func nowPlayingArtwork() throws {
        #expect(PlayerArtwork.nowPlayingURL(for: try episode, baseURL: base, usesSeriesPoster: true)?.absoluteString
            == "http://nas:8096/Items/s1/Images/Primary?maxWidth=960&quality=85&tag=ps")
        #expect(PlayerArtwork.nowPlayingURL(for: try episodeWithoutSeriesTag, baseURL: base, usesSeriesPoster: true)?.absoluteString
            == "http://nas:8096/Items/s1/Images/Primary?maxWidth=960&quality=85")
        #expect(PlayerArtwork.nowPlayingURL(for: try episode, baseURL: base, usesSeriesPoster: false)?.absoluteString
            == "http://nas:8096/Items/e1/Images/Primary?tag=pe&maxWidth=960&quality=85")
        #expect(PlayerArtwork.nowPlayingURL(for: try episodeWithParentBackdropOnly, baseURL: base, usesSeriesPoster: false)?.absoluteString
            == "http://nas:8096/Items/s1/Images/Backdrop?tag=pb0&maxWidth=960&quality=85")
        #expect(PlayerArtwork.nowPlayingURL(for: try movie, baseURL: base, usesSeriesPoster: true)?.absoluteString
            == "http://nas:8096/Items/m1/Images/Primary?tag=pm&maxWidth=960&quality=85")
    }

    /// The player never trimmed a trailing slash, so it still asks for the doubled one.
    @Test func trailingSlashStaysAsWritten() throws {
        #expect(PlayerArtwork.episodeThumbnailURL(for: try episode, baseURL: slash)?.absoluteString
            == "http://nas:8096/jf//Items/e1/Images/Primary?tag=pe&maxWidth=320&quality=80")
        #expect(PlayerArtwork.remoteViewBackdropURL(for: try movie, baseURL: slash)?.absoluteString
            == "http://nas:8096/jf//Items/m1/Images/Backdrop?tag=b0&maxWidth=1920&quality=85")
        #expect(PlayerArtwork.nowPlayingURL(for: try movie, baseURL: slash, usesSeriesPoster: false)?.absoluteString
            == "http://nas:8096/jf//Items/m1/Images/Primary?tag=pm&maxWidth=960&quality=85")
    }
}
