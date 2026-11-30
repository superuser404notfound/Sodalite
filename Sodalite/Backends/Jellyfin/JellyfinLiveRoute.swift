import Foundation

/// Turns a Jellyfin live PlaybackInfo answer into the offer the live player tunes with, and builds a
/// live source's server routes when the tune asks for them. Everything that reads a live answer's
/// `TranscodingUrl`, `TranscodeReasons`, `Path` or `LiveStreamId` lives here.
enum JellyfinLiveRoute {
    static func offer(from response: PlaybackInfoResponse, itemID: String) -> PlaybackOffer {
        PlaybackOffer(sources: response.mediaSources.map { $0.offeredLive(itemID: itemID) },
                      session: response.playSessionId.map(PlaybackSessionHandle.init(rawValue:)))
    }

    static func facts(_ source: PlaybackMediaSource) -> LiveRouteFacts {
        let reasons = transcodeReasons(source.transcodeReasons, transcodingURL: source.transcodingUrl)
        let copiesAudio = transcodeCopiesAudio(
            transcodingURL: source.transcodingUrl,
            audioStreams: (source.mediaStreams ?? []).filter { $0.type == .audio })
        return LiveRouteFacts(
            needsVideoReencode: needsVideoReencode(reasons),
            isRealReencode: isRealReencode(reasons, transcodeCopiesAudio: copiesAudio),
            offersAudioReencode: !copiesAudio
                && offersAudioReencode(reasons, hasTranscodingURL: source.transcodingUrl != nil),
            diagnosticReasons: reasons.sorted(),
            path: sourcePath(source.path))
    }

    /// The three server routes, built now. The transcode and the tuner file wait for the address
    /// proof (`transcodeURL`), the static route for a verified token.
    static func routes(for source: OfferedSource, using service: MediaPlaybackBackend,
                       tunerFile: (String) -> URL?) -> LiveServerRoutes {
        let recipe = source.recipe
        let offersStatic = recipe.method == .directPlay || recipe.method == .directStream
        return LiveServerRoutes(
            transcode: recipe[.transcodePath].flatMap { service.transcodeURL(relativePath: $0) },
            tunerFile: recipe[.tunerFilePath].flatMap(tunerFile),
            staticStream: offersStatic ? service.streamURL(
                itemID: recipe[.itemID] ?? "",
                versionID: recipe[.versionID] ?? "",
                container: "ts",
                isStatic: true
            ) : nil)
    }

    /// What a live `MediaSource.Path` names. Jellyfin's own `/LiveTv/LiveStreamFiles/` route is the
    /// server route's input, never a playlist, so it is told apart from a provider URL here (#70).
    static func sourcePath(_ path: String?) -> LiveSourcePath {
        guard let path else { return .other }
        if let relative = JellyfinPlaybackService.liveStreamFileRelativePath(fromSourcePath: path) {
            // "", "LiveTv", "LiveStreamFiles", streamId, "stream.ts"; the relative path guarantees all five.
            let parts = relative.split(separator: "/", omittingEmptySubsequences: false)
            return .tunerFile(streamID: String(parts[3]))
        }
        guard let upstream = URL(string: path),
              let scheme = upstream.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return .other }
        return .upstream(upstream)
    }

    /// Every reason Jellyfin gave for not direct-playing this live source, from BOTH places it puts
    /// them. It populates the source's `TranscodeReasons` unreliably (empty for some channels even when the URL
    /// carries the reason), so neither source alone can be trusted.
    static func transcodeReasons(_ transcodeReasons: [String]?, transcodingURL: String?) -> Set<String> {
        var reasons = Set(transcodeReasons ?? [])
        if let t = transcodingURL,
           let comps = URLComponents(string: t.hasPrefix("http") ? t : "http://x" + t),
           let query = comps.queryItems?.first(where: { $0.name == "TranscodeReasons" })?.value {
            reasons.formUnion(query.split(separator: ",").map(String.init))
        }
        return reasons
    }

    /// Whether the live source needs a real VIDEO re-encode (codec not in liveProfile's copy list).
    ///
    /// Deliberately video-only, and it must stay that way: its one caller re-negotiates the whole
    /// source at `liveReencodeCapBitrate`, which is a 12 Mbps 1080p H.264 target. An audio-only
    /// mismatch does not turn the copy ceiling into an encode target, so re-negotiating for one would
    /// push a 20 Mbps HEVC broadcast through a 12 Mbps video encode for the sake of its soundtrack.
    static func needsVideoReencode(_ transcodeReasons: [String]?, transcodingURL: String?) -> Bool {
        needsVideoReencode(self.transcodeReasons(transcodeReasons, transcodingURL: transcodingURL))
    }

    static func needsVideoReencode(_ reasons: Set<String>) -> Bool {
        reasons.contains("VideoCodecNotSupported")
    }

    /// Whether the TranscodingUrl is a real re-encode rather than the stream copy the tuner file
    /// already is, which is the question the route ranking asks (#70).
    ///
    /// Audio counts here even though it does not count for the bitrate re-negotiation above. The
    /// ranking prefers the tuner file because a copy-remux is a second ffmpeg copying the very file
    /// the tuner route reads, and that argument holds only while the answer really is a copy: when
    /// the server is re-encoding audio our own profile says we cannot decode, the raw tuner stream is
    /// the one route that ends in silence. The cost is real and accepted: Jellyfin's remux maps only
    /// `a:0`, so this trades the extra audio PIDs the raw stream carries (#64) for a track that makes
    /// sound, and it is only reached when the server was told we cannot play the original.
    ///
    /// This spelling sees no streams, so it cannot vouch for a copy and keeps the reasons' verdict.
    /// The offer's facts go through `transcodeCopiesAudio` (#262).
    static func isRealReencode(_ transcodeReasons: [String]?, transcodingURL: String?) -> Bool {
        isRealReencode(self.transcodeReasons(transcodeReasons, transcodingURL: transcodingURL))
    }

    /// `transcodeCopiesAudio` overrides the audio reason: Jellyfin names `AudioCodecNotSupported` on
    /// live channels whose AAC its own job then copies (#262), and a copy loses to the tuner file.
    static func isRealReencode(_ reasons: Set<String>, transcodeCopiesAudio: Bool = false) -> Bool {
        reasons.contains("VideoCodecNotSupported")
            || (reasons.contains("AudioCodecNotSupported") && !transcodeCopiesAudio)
    }

    /// Whether the job behind this TranscodingUrl will copy the soundtrack rather than re-encode it,
    /// read off the URL with the rules Jellyfin's `EncodingHelper.CanStreamCopyAudio` applies when the
    /// job starts.
    ///
    /// The live answer's reasons cannot say this. After the live probe Jellyfin sets every stream's
    /// `Index` to -1 (`LiveStreamHelper`), StreamBuilder then finds no matching audio stream and names
    /// `AudioCodecNotSupported` for plain AAC LC stereo, while the job it starts runs
    /// `-codec:a:0 copy` (#262, 5 of 5 channels on Jellyfin 12.1 behind Dispatcharr). Counted as a
    /// re-encode, that copy beat the tuner file, and a reconnect to the remux rejoins its growing file
    /// at byte 0, so the picture jumped back to the moment of the tune. The tuner file joins near live.
    ///
    /// Every audio stream has to pass, since the job may map any of them. Anything this cannot see
    /// (no codec list, an unknown codec or channel count, a sample rate or bit depth cap) answers
    /// false, which keeps the old ranking.
    static func transcodeCopiesAudio(transcodingURL: String?, audioStreams: [JellyfinMediaStreamDTO]) -> Bool {
        guard let transcodingURL, !audioStreams.isEmpty,
              let comps = URLComponents(string: transcodingURL.hasPrefix("http") ? transcodingURL : "http://x" + transcodingURL)
        else { return false }
        var query: [String: String] = [:]
        for item in comps.queryItems ?? [] {
            query[item.name.lowercased()] = item.value ?? ""
        }
        func int(_ key: String) -> Int? { query[key.lowercased()].flatMap { Int($0) } }

        if query["allowaudiostreamcopy"]?.lowercased() == "false"
            || query["enableautostreamcopy"]?.lowercased() == "false" { return false }
        // Not read from the source, so any cap on them could force an encode.
        if query["audiosamplerate"] != nil || query["audiobitdepth"] != nil
            || query.keys.contains(where: { $0.hasSuffix("-audiobitdepth") }) { return false }
        guard let listed = query["audiocodec"] else { return false }
        let codecs = Set(listed.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() })

        return audioStreams.allSatisfy { stream in
            guard let codec = stream.codec?.lowercased(), !codec.isEmpty, codecs.contains(codec) else { return false }
            // Jellyfin's order: the codec's own option, then MaxAudioChannels, AudioChannels,
            // TranscodingMaxAudioChannels.
            let channelCap = int("\(codec)-audiochannels") ?? int("MaxAudioChannels")
                ?? int("AudioChannels") ?? int("TranscodingMaxAudioChannels")
            if let channelCap {
                guard let channels = stream.channels, channels > 0, channels <= channelCap else { return false }
            }
            // Only a known bitrate over the cap stops the copy, as on the server.
            if let cap = int("AudioBitrate"), let bitRate = stream.bitRate, bitRate > cap { return false }
            return true
        }
    }

    /// Whether Jellyfin offered to rebuild this source's AUDIO into something we can play.
    ///
    /// Both halves matter. The reason has to name audio, because a picture-only re-encode copies the
    /// soundtrack through untouched and would leave an AC-4 channel just as silent. And the offer
    /// needs a TranscodingUrl to consume: with a reason but no URL the route ranking has nothing but
    /// the tuner file, which is the original stream (#100).
    static func offersAudioReencode(_ transcodeReasons: [String]?, transcodingURL: String?) -> Bool {
        offersAudioReencode(self.transcodeReasons(transcodeReasons, transcodingURL: transcodingURL),
                            hasTranscodingURL: transcodingURL != nil)
    }

    static func offersAudioReencode(_ reasons: Set<String>, hasTranscodingURL: Bool) -> Bool {
        hasTranscodingURL && reasons.contains("AudioCodecNotSupported")
    }
}

extension PlaybackMediaSource {
    /// This source as a live offer carries it. On top of the VOD facts that is the tuner handle, the
    /// route facts and the tuner file's server-relative path for the route built later.
    func offeredLive(itemID: String) -> OfferedSource {
        let vod = offered(itemID: itemID)
        let recipe = PlaybackRouteRecipe.jellyfin(
            method: vod.recipe.method, itemID: itemID, versionID: id,
            container: container, transcodePath: transcodingUrl,
            tunerFilePath: path.flatMap { JellyfinPlaybackService.liveStreamFileRelativePath(fromSourcePath: $0) })
        return OfferedSource(version: vod.version, recipe: recipe,
                             requestedAudioTrack: vod.requestedAudioTrack,
                             burnsInSubtitle: vod.burnsInSubtitle,
                             transcodeDelivery: vod.transcodeDelivery,
                             liveTuner: liveStreamId.map(LiveTunerHandle.init(rawValue:)),
                             liveRoute: JellyfinLiveRoute.facts(self))
    }
}

// MARK: - Sessions

/// One entry of `GET /Sessions`, decoded down to the two fields a tuner sweep needs (#147).
///
/// Deliberately narrow: `NowPlayingItem` is a full item, and decoding it would drag this small
/// question into the date formats and optionality of the whole library model for nothing. The sweep
/// asks one thing, whether somebody else is on that channel, and these are the two fields that
/// answer it.
struct JellyfinSessionInfo: Decodable, Sendable {
    let deviceID: String?
    let nowPlayingItemID: String?

    private enum CodingKeys: String, CodingKey {
        case deviceId = "DeviceId"
        case nowPlayingItem = "NowPlayingItem"
    }

    private enum ItemKeys: String, CodingKey {
        case id = "Id"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        deviceID = try container.decodeIfPresent(String.self, forKey: .deviceId)
        let item = try? container.nestedContainer(keyedBy: ItemKeys.self, forKey: .nowPlayingItem)
        nowPlayingItemID = try? item?.decodeIfPresent(String.self, forKey: .id)
    }

    init(deviceID: String?, nowPlayingItemID: String?) {
        self.deviceID = deviceID
        self.nowPlayingItemID = nowPlayingItemID
    }

    /// A session with no device id counts as somebody else. The sweep has to be sure, and a leftover
    /// tuner survives one more launch at no cost while a wrong close ends a stranger's programme.
    func onAir(ourDeviceID: String) -> OnAirStream {
        OnAirStream(itemID: nowPlayingItemID, isThisDevice: deviceID != nil && deviceID == ourDeviceID)
    }
}
