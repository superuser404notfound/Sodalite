import Foundation

/// A playback offer prefetched for ONE item, carrying the id it was fetched for.
///
/// The two never travel apart, because the stream URL is built from BOTH: `item.id` goes in the path
/// and the offer's source id into `MediaSourceId`. Crossed, that is
/// `/Videos/{other}/stream.mkv?MediaSourceId={this}`, which Jellyfin answers HTTP 400 (measured: the
/// matching pair returns 206) and the engine reports as "origins answered HTTP 400 for the source".
/// Sodalite#71 crossed them because the guard on the handover read a neighbouring field
/// (`currentEpisodeID`) rather than the offer's own identity.
struct PrefetchedPlaybackInfo: Sendable {
    let itemID: String
    /// The rung the offer was fetched at (Sodalite#87). An offer at another rung describes another
    /// stream. Its transcode route, or its direct-play verdict, belongs to that cap.
    let quality: StreamingQuality
    let offer: PlaybackOffer

    /// The offer if it describes `itemID` at `quality`, else nil. A caller that cannot say which
    /// item it is launching has no business using a prefetch.
    func matching(_ itemID: String, quality: StreamingQuality) -> PlaybackOffer? {
        self.itemID == itemID && self.quality == quality ? offer : nil
    }
}
