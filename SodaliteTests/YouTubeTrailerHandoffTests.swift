import Testing
import Foundation
@testable import Sodalite

/// tvOS hands a YouTube trailer to the YouTube app, and Seerr pages offer TMDB's trailers. The app
/// link form was measured on a tvOS 26 Apple TV: only the full path form starts the video.
@Suite(.timeLimit(.minutes(3)))
struct YouTubeTrailerHandoffTests {

    @Test func appLinkIsTheFormThatStartsTheVideo() {
        let trailer = YouTubeTrailer(videoID: "vKQi3bBA1y8", title: nil)
        #expect(trailer.appURL.absoluteString == "youtube://www.youtube.com/watch?v=vKQi3bBA1y8")
    }

    @Test func seerrVideosDecodeFromTheMovieDetail() throws {
        let json = #"""
        {"id": 603, "title": "The Matrix", "relatedVideos": [
          {"url": "https://www.youtube.com/watch?v=vKQi3bBA1y8", "site": "YouTube", "key": "vKQi3bBA1y8",
           "name": "Official Trailer", "size": 1080, "type": "Trailer"},
          {"site": "Vimeo", "key": "12345", "name": "Clip", "size": 720, "type": "Clip"}
        ]}
        """#
        let detail = try JSONDecoder().decode(SeerrMovieDetail.self, from: Data(json.utf8))
        #expect(detail.relatedVideos?.count == 2)
        #expect(detail.relatedVideos?.youTubeTrailers.map(\.videoID) == ["vKQi3bBA1y8"])
    }

    @Test func detailWithoutVideosStillDecodes() throws {
        let detail = try JSONDecoder().decode(SeerrTVDetail.self, from: Data(#"{"id": 1399, "name": "GoT"}"#.utf8))
        #expect(detail.relatedVideos == nil)
    }

    @Test func trailersComeBeforeTeasersAndOtherKindsStayOut() {
        let videos: [SeerrVideo] = [
            .init(key: "teaser00001", name: "Teaser", site: "YouTube", type: "Teaser"),
            .init(key: "featurette1", name: "Making of", site: "YouTube", type: "Featurette"),
            .init(key: "trailer0001", name: "Trailer", site: "YouTube", type: "Trailer"),
            .init(key: "trailer0001", name: "Trailer again", site: "YouTube", type: "Trailer"),
            .init(key: "vimeotrail1", name: "Vimeo trailer", site: "Vimeo", type: "Trailer"),
            .init(key: "bad key!", name: "Broken", site: "YouTube", type: "Trailer"),
        ]
        #expect(videos.youTubeTrailers.map(\.videoID) == ["trailer0001", "teaser00001"])
        #expect(videos.youTubeTrailers.first?.title == "Trailer")
    }
}
