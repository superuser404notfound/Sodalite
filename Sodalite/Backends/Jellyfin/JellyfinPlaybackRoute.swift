import Foundation

/// Turns a Jellyfin PlaybackInfo answer into the offer the player, downloads and music negotiate
/// with. Everything that reads a `TranscodingUrl` lives here.
enum JellyfinPlaybackRoute {
    /// The offer for `itemID`, its routes built through `service`.
    static func offer(from response: PlaybackInfoResponse, itemID: String,
                      using service: JellyfinPlaybackServiceProtocol) -> PlaybackOffer {
        PlaybackOffer(sources: response.mediaSources.map { offeredSource(itemID: itemID, source: $0, using: service) },
                      session: response.playSessionId.map(PlaybackSessionHandle.init(rawValue:)))
    }

    static func offeredSource(itemID: String, source: PlaybackMediaSource,
                              using service: JellyfinPlaybackServiceProtocol) -> OfferedSource {
        source.offered(route: resolve(itemID: itemID, source: source, using: service),
                       transcodeDelivery: transcodeDelivery(source.transcodingUrl, using: service))
    }

    /// Mirrors the order `startPlayback` has always used: direct play, then direct stream, then the
    /// server's transcode path. nil means the source offers no route this app can open.
    ///
    /// The one place that turns a source into the URL playback opens, because warming a source the
    /// app has not started yet (AetherEngine#551) only pays off if it warms the SAME URL the load
    /// will later open, byte for byte. The engine adopts warmed bytes by exact URL.
    static func resolve(itemID: String, source: PlaybackMediaSource,
                        using service: JellyfinPlaybackServiceProtocol) -> PlaybackRoute? {
        if source.supportsDirectPlay == true || source.supportsDirectStream == true {
            let isDirectPlay = source.supportsDirectPlay == true
            guard let url = service.buildStreamURL(
                itemID: itemID,
                mediaSourceID: source.id,
                container: source.container,
                isStatic: isDirectPlay
            ) else { return nil }
            return PlaybackRoute(url: url, method: isDirectPlay ? .directPlay : .directStream)
        }
        if let transcodePath = source.transcodingUrl, !transcodePath.isEmpty,
           let url = service.buildTranscodeURL(relativePath: transcodePath) {
            return PlaybackRoute(url: url, method: .transcode)
        }
        return nil
    }

    /// Whether a Jellyfin transcode URL burns a subtitle into the picture. `SubtitleMethod=Encode` alone
    /// says nothing: Jellyfin writes it into every transcode URL, Encode being its enum's default. Only a
    /// subtitle stream named next to it is burned in.
    static func serverBurnsInSubtitle(_ transcodingURL: String?) -> Bool {
        guard let transcodingURL, let items = URLComponents(string: transcodingURL)?.queryItems else { return false }
        func value(_ name: String) -> String? {
            items.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
        }
        guard value("SubtitleMethod")?.caseInsensitiveCompare("Encode") == .orderedSame,
              let index = value("SubtitleStreamIndex").flatMap(Int.init) else { return false }
        return index >= 0
    }

    /// The `AudioStreamIndex` a Jellyfin transcode URL names.
    static func transcodeAudioStreamIndex(transcodingURL: String?) -> Int? {
        guard let transcodingURL,
              let value = URLComponents(string: transcodingURL)?.queryItems?
                .first(where: { $0.name.caseInsensitiveCompare("AudioStreamIndex") == .orderedSame })?.value
        else { return nil }
        return Int(value)
    }

    /// Only an HLS playlist is cheap to fetch. Under a policy without video transcoding Jellyfin answers
    /// with a progressive stream (`stream.mkv`), whose fetch starts ffmpeg and never ends (Sodalite#191).
    static func isPlaylist(transcodingPath: String) -> Bool {
        let path = URLComponents(string: transcodingPath)?.path ?? transcodingPath
        return path.lowercased().hasSuffix(".m3u8")
    }

    /// nil without a transcode, and also when the playlist's URL cannot be built, which leaves the
    /// codec probe asking again later, as it did.
    static func transcodeDelivery(_ transcodingURL: String?,
                                  using service: JellyfinPlaybackServiceProtocol) -> TranscodeDelivery? {
        guard let transcodingURL else { return nil }
        guard isPlaylist(transcodingPath: transcodingURL) else { return .progressive }
        return service.buildTranscodeURL(relativePath: transcodingURL).map(TranscodeDelivery.playlist)
    }
}

extension PlaybackMediaSource {
    /// This source with the routes already built. Live TV hands its own in.
    func offered(route: PlaybackRoute?, transcodeDelivery: TranscodeDelivery?) -> OfferedSource {
        OfferedSource(version: version, route: route,
                      requestedAudioTrack: JellyfinPlaybackRoute.transcodeAudioStreamIndex(transcodingURL: transcodingUrl),
                      burnsInSubtitle: JellyfinPlaybackRoute.serverBurnsInSubtitle(transcodingUrl),
                      canTranscode: supportsTranscoding == true,
                      transcodeDelivery: transcodeDelivery)
    }
}

extension PlayMethod {
    /// The `PlayMethod` value Jellyfin's session reports take.
    var jellyfinValue: String {
        switch self {
        case .directPlay: "DirectPlay"
        case .directStream: "DirectStream"
        case .transcode: "Transcode"
        }
    }
}
