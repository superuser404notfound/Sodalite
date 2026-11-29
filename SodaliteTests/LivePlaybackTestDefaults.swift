import Foundation
@testable import Sodalite

/// The Live TV fakes in this target answer guide questions only, so they open and close nothing. A
/// test that tunes hands its player a `LivePlaybackServing` of its own (`livePlayback:`).
struct LivePlaybackNotFaked: Error {}

extension JellyfinLiveTvServiceProtocol {
    func openLive(_ request: PlaybackRequest, maxStreamingBitrate: Int, enableDirectPlay: Bool) async throws -> PlaybackOffer {
        throw LivePlaybackNotFaked()
    }
    func peekLive(_ request: PlaybackRequest, maxStreamingBitrate: Int) async throws -> PlaybackOffer {
        throw LivePlaybackNotFaked()
    }
    func closeLive(_ tuner: LiveTunerHandle) async throws {}
    func stopTranscode(_ session: PlaybackSessionHandle) async throws {}
    func streamsOnAir() async throws -> [OnAirStream] { [] }
    func liveServerRoutes(for source: OfferedSource) -> LiveServerRoutes {
        LiveServerRoutes(transcode: nil, tunerFile: nil, staticStream: nil)
    }
}
