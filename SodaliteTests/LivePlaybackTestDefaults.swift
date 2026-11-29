import Foundation
import Testing
@testable import Sodalite

/// The Live TV fakes in this target answer guide questions only, so they open and close nothing. A
/// test that tunes hands its player a `LivePlaybackServing` of its own (`livePlayback:`). A close or a
/// kill that lands here records an issue, so a live test that forgot `livePlayback:` fails instead
/// of passing on a silent no-op.
struct LivePlaybackNotFaked: Error {}

extension LiveTVBackend {
    func openLive(_ request: PlaybackRequest, maxStreamingBitrate: Int, enableDirectPlay: Bool) async throws -> PlaybackOffer {
        throw LivePlaybackNotFaked()
    }
    func peekLive(_ request: PlaybackRequest, maxStreamingBitrate: Int) async throws -> PlaybackOffer {
        throw LivePlaybackNotFaked()
    }
    func closeLive(_ tuner: LiveTunerHandle) async throws {
        Issue.record("closeLive(\(tuner.rawValue)) reached a guide-only Live TV fake; pass livePlayback:")
    }
    func stopTranscode(_ session: PlaybackSessionHandle) async throws {
        Issue.record("stopTranscode(\(session.rawValue)) reached a guide-only Live TV fake; pass livePlayback:")
    }
    func streamsOnAir() async throws -> [OnAirStream] { [] }
    var liveOpenTimeout: Duration { .seconds(60) }
    func liveServerRoutes(for source: OfferedSource) -> LiveServerRoutes {
        LiveServerRoutes(transcode: nil, tunerFile: nil, staticStream: nil)
    }
}
