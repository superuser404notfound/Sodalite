import Foundation
import AetherEngine

/// Warms the route an offer would play, before anyone presses play (AetherEngine#551).
///
/// The engine adopts warmed bytes by exact URL, so the warm builds the offer's route the way
/// `resolveServerSource` later does, through the backend, from the address and token of the moment.
enum PlaybackStreamSelection {
    /// The source the app would play out of an offer, with no preference expressed.
    ///
    /// `startPlayback` prefers a named version (one the user picked); an item nobody has opened yet
    /// has no such choice attached to it, so it takes the first, exactly as `startPlayback` does when
    /// its preference does not match.
    static func defaultSource(in offer: PlaybackOffer) -> OfferedSource? {
        offer.sources.first
    }

    /// Fetch the opening bytes of a source nobody has asked to play yet, so that pressing play does
    /// not pay for them (AetherEngine#551).
    ///
    /// Silent by design: a warm is an optimisation, and every reason it can decline (a metered
    /// origin, a transcode route, an origin that ignores ranges) is a reason to do nothing rather
    /// than to tell the user something. The engine logs what it did either way, so the diagnostic
    /// log carries it without this having to.
    ///
    /// `preloads` is the server's switch in Settings (Sodalite#277). Off, nothing reads the file
    /// before Play: a server that fetches streams on demand counts every read as a grab.
    ///
    /// `position` is where the viewer would resume. The engine then also reads a few seconds there: the
    /// opening bytes alone leave a resumed film to fetch its first picture after Play. `vodSegmentDuration`
    /// has to be what the load will use: it decides where the first read at that position starts.
    static func warm(_ source: OfferedSource, using service: MediaPlaybackBackend, preloads: Bool,
                     resumingAt position: Duration? = nil, vodSegmentDuration: Double?) async {
        guard let route = service.route(for: source), route.isWarmable else { return }
        guard preloads else {
            LogTap.shared.note("[SourcePrewarm] skipped, preloading is off for this server")
            return
        }
        // Already warm: the engine would fetch the same bytes a second time and throw the first set
        // away, which is the one outcome worse than not warming at all.
        guard !AetherEngine.isPrewarmed(url: route.url) else { return }
        _ = await AetherEngine.prewarm(url: route.url, startPosition: position?.inSeconds,
                                          vodSegmentDuration: vodSegmentDuration)
    }
}
