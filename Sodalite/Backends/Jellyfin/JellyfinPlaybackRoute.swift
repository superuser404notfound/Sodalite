import Foundation

/// Turns a Jellyfin PlaybackInfo answer into the offer the player, downloads and music negotiate
/// with, and builds an offered source's route when it is opened. Everything that reads a
/// `TranscodingUrl` lives here.
enum JellyfinPlaybackRoute {
    /// The offer for `itemID`. It holds no URL, see `PlaybackRouteRecipe`.
    static func offer(from response: PlaybackInfoResponse, itemID: String) -> PlaybackOffer {
        PlaybackOffer(sources: response.mediaSources.map { $0.offered(itemID: itemID) },
                      session: response.playSessionId.map(PlaybackSessionHandle.init(rawValue:)))
    }

    /// The order `startPlayback` has always used. Direct play comes first, then direct stream, then
    /// the server's transcode path.
    static func recipe(itemID: String, source: PlaybackMediaSource) -> PlaybackRouteRecipe {
        let method: PlayMethod?
        if source.supportsDirectPlay == true {
            method = .directPlay
        } else if source.supportsDirectStream == true {
            method = .directStream
        } else if let path = source.transcodingUrl, !path.isEmpty {
            method = .transcode
        } else {
            method = nil
        }
        return PlaybackRouteRecipe(method: method, itemID: itemID, versionID: source.id,
                                   container: source.container, transcodePath: source.transcodingUrl)
    }

    /// The route as `service` builds it now, from its address and token as they stand. nil means the
    /// source offers no route this app can open, or the address may not get credentials yet.
    ///
    /// The one place that turns a source into the URL playback opens, because warming a source the
    /// app has not started yet (AetherEngine#551) only pays off if it warms the SAME URL the load
    /// will later open, byte for byte. The engine adopts warmed bytes by exact URL.
    static func route(_ recipe: PlaybackRouteRecipe, using service: JellyfinPlaybackServiceProtocol) -> PlaybackRoute? {
        switch recipe.method {
        case .directPlay, .directStream:
            let isDirectPlay = recipe.method == .directPlay
            guard let url = service.buildStreamURL(
                itemID: recipe.itemID,
                mediaSourceID: recipe.versionID,
                container: recipe.container,
                isStatic: isDirectPlay
            ) else { return nil }
            return PlaybackRoute(url: url, method: isDirectPlay ? .directPlay : .directStream)
        case .transcode:
            guard let path = recipe.transcodePath, let url = service.buildTranscodeURL(relativePath: path) else { return nil }
            return PlaybackRoute(url: url, method: .transcode)
        case nil:
            return nil
        }
    }

    /// The transcode a source offers, anchored on `base`, whatever its play verdict. Downloads pass
    /// the verified address, read when the plan is made.
    static func transcodeURL(_ source: OfferedSource, base: URL) -> URL? {
        source.recipe.transcodePath.flatMap { spliced(relativePath: $0, onto: base) }
    }

    /// TranscodingUrl is a path+query WITHOUT the server base path; URL(string:relativeTo:) would anchor at host root and drop a reverse-proxy subpath like "/jellyfin" (404). Splice onto the base components instead. String-assembled (NOT the percentEncoded setters, which fatalError on invalid chars and TranscodingUrl is server-controlled); URL(string:) returns nil instead.
    static func spliced(relativePath: String, onto baseURL: URL) -> URL? {
        let trimmed = relativePath.hasPrefix("/") ? relativePath : "/\(relativePath)"
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: true) else {
            return nil
        }
        let encodedBasePath = components.percentEncodedPath
        let basePath = encodedBasePath.hasSuffix("/") ? String(encodedBasePath.dropLast()) : encodedBasePath
        components.percentEncodedPath = ""
        components.percentEncodedQuery = nil
        guard let root = components.url?.absoluteString else { return nil }
        let rootBase = root.hasSuffix("/") ? String(root.dropLast()) : root
        return URL(string: rootBase + basePath + trimmed)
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
}

extension JellyfinPlaybackServiceProtocol {
    /// The route of an offered source, built now. Load and warm both come through here, so for the
    /// same address and token they open the same string (AetherEngine#551).
    func route(for source: OfferedSource) -> PlaybackRoute? {
        JellyfinPlaybackRoute.route(source.recipe, using: self)
    }

    /// The transcode a source offers, built now, for the codec probe.
    func transcodeURL(for source: OfferedSource) -> URL? {
        source.recipe.transcodePath.flatMap { buildTranscodeURL(relativePath: $0) }
    }
}

extension PlaybackMediaSource {
    /// This source as an offer carries it.
    func offered(itemID: String) -> OfferedSource {
        OfferedSource(version: version,
                      recipe: JellyfinPlaybackRoute.recipe(itemID: itemID, source: self),
                      requestedAudioTrack: JellyfinPlaybackRoute.transcodeAudioStreamIndex(transcodingURL: transcodingUrl),
                      burnsInSubtitle: JellyfinPlaybackRoute.serverBurnsInSubtitle(transcodingUrl),
                      canTranscode: supportsTranscoding == true,
                      transcodeDelivery: transcodingUrl.map {
                          JellyfinPlaybackRoute.isPlaylist(transcodingPath: $0) ? .playlist : .progressive
                      })
    }
}

extension PlayMethod {
    /// The `PlayMethod` value Jellyfin's session reports take.
    nonisolated var jellyfinValue: String {
        switch self {
        case .directPlay: "DirectPlay"
        case .directStream: "DirectStream"
        case .transcode: "Transcode"
        }
    }
}
