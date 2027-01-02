import Foundation

/// The handle that releases a live stream the server opened for a tune.
///
/// On Jellyfin it is the `LiveStreamId`, and that names the CHANNEL, not this stream
/// (`idPrefix + MediaSourceInfo.Id`, which a tuner host derives from the profile, the channel and the
/// tuner URL, so it is the same string for every tune of that channel). A close aimed at a stale
/// handle therefore lands on whatever is registered for that channel now, which is why an open never
/// overtakes a close (`LiveTunerGate`) and the leftover sweep asks who is on the air first (#70).
nonisolated struct LiveTunerHandle: Codable, Sendable, Hashable {
    let rawValue: String
}

/// What the server's live answer says about how a source can reach the picture, read by the backend
/// so the player never parses a server URL.
nonisolated struct LiveRouteFacts: Sendable, Hashable {
    /// The picture has to be re-encoded (a codec outside the copy list), which turns the copy ceiling
    /// into an encode target. Audio never counts here.
    let needsVideoReencode: Bool
    /// The offered transcode re-encodes picture or sound, rather than copying what the tuner file
    /// already is.
    let isRealReencode: Bool
    /// The server offered to rebuild the soundtrack into one this device can play, with a transcode
    /// to take it from.
    let offersAudioReencode: Bool
    /// Every reason the server named, sorted. Only the `[Live]` log lines read it.
    let diagnosticReasons: [String]
    /// What the source's path is.
    let path: LiveSourcePath
    /// The most this viewer may rewind, where the server sets a limit. Zero allows none.
    var rewindLimit: Duration?
}

/// The server did not open a channel, or ended it for good, and said why. The viewer reads `message`
/// on the error screen and can pick the channel again.
nonisolated struct LiveTuneRefused: LocalizedError, Equatable {
    let message: String
    var errorDescription: String? { message }
}

/// What a live source's path names.
nonisolated enum LiveSourcePath: Sendable, Hashable {
    /// The server's own buffered tuner stream. `streamID` is the id the server names that file after,
    /// the one id in a live answer that differs between two opens of the same channel.
    case tunerFile(streamID: String)
    /// An http(s) URL outside the server, a provider playlist or stream.
    case upstream(URL)
    /// Missing, a local file, or anything else that is not an http(s) URL.
    case other
}

/// The URLs a server-mediated live tune can load, built when the tune asks for them. nil where the
/// source offers no such route, or the address may not get credentials yet.
nonisolated struct LiveServerRoutes: Sendable, Hashable {
    /// The server's transcode, a copy-remux or a real re-encode.
    let transcode: URL?
    /// The tuner's own buffered stream, read without a second server process (#70).
    let tunerFile: URL?
    /// The static stream route, the pure-copy path a direct-play channel needs.
    let staticStream: URL?
}

/// One stream the server says is playing right now.
nonisolated struct OnAirStream: Sendable {
    let itemID: String?
    /// Played by this install. A session that names no device is not this device.
    let isThisDevice: Bool
}

/// Opening, closing and sweeping live streams. Part of a backend's Live TV service.
protocol LivePlaybackServing: Sendable {
    /// Opens the channel's live stream and answers how to play it. The answer's sources carry the
    /// tuner handle that closes it again.
    ///
    /// `enableDirectPlay` is true for every ordinary tune and false only on the second pass a channel
    /// with undecodable audio takes (#100).
    func openLive(_ request: PlaybackRequest, maxStreamingBitrate: Int, enableDirectPlay: Bool) async throws -> PlaybackOffer
    /// Asks how the channel would play without opening anything. No tuner, no probe, no handle to
    /// close (#204).
    func peekLive(_ request: PlaybackRequest, maxStreamingBitrate: Int) async throws -> PlaybackOffer
    func closeLive(_ tuner: LiveTunerHandle) async throws
    /// Ends the server's transcode for this device and session. A lost stop report otherwise leaves
    /// it writing until the disk fills.
    func stopTranscode(_ session: PlaybackSessionHandle) async throws
    /// Who the server thinks is playing what. The leftover sweep reads it before closing a handle,
    /// because that handle names the channel and could belong to another client by now (#147).
    func streamsOnAir() async throws -> [OnAirStream]
    /// The server routes of an offered live source, built now from the address and token as they
    /// stand.
    func liveServerRoutes(for source: OfferedSource) -> LiveServerRoutes
    /// How long the server may take to answer an open. An open given up on is waited out that long,
    /// because the close that follows its answer would land on the next open of the channel.
    var liveOpenTimeout: Duration { get }
    /// Why the server ended a stream that must not be opened again on its own. nil where a new open
    /// is fine, or the server does not say.
    func endedForGood(_ tuner: LiveTunerHandle) async -> LiveTuneRefused?
}

extension LivePlaybackServing {
    func endedForGood(_ tuner: LiveTunerHandle) async -> LiveTuneRefused? { nil }
}
