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
        } else if offeredTranscodePath(source.transcodingUrl) != nil {
            method = .transcode
        } else {
            method = nil
        }
        return .jellyfin(method: method, itemID: itemID, versionID: source.id,
                         container: source.container, transcodePath: source.transcodingUrl)
    }

    /// The transcode path a source really offers. An empty `TranscodingUrl` offers none. Spliced onto
    /// the address it would name the server root.
    static func offeredTranscodePath(_ transcodingURL: String?) -> String? {
        guard let transcodingURL, !transcodingURL.isEmpty else { return nil }
        return transcodingURL
    }

    /// The route as `service` builds it now, from its address and token as they stand. nil means the
    /// source offers no route this app can open, or the address may not get credentials yet.
    ///
    /// The one place that turns a source into the URL playback opens, because warming a source the
    /// app has not started yet (AetherEngine#551) only pays off if it warms the SAME URL the load
    /// will later open, byte for byte. The engine adopts warmed bytes by exact URL.
    static func route(_ recipe: PlaybackRouteRecipe, using service: MediaPlaybackBackend) -> PlaybackRoute? {
        switch recipe.method {
        case .directPlay, .directStream:
            let isDirectPlay = recipe.method == .directPlay
            guard let url = service.streamURL(
                itemID: recipe[.itemID] ?? "",
                versionID: recipe[.versionID] ?? "",
                container: recipe[.container],
                isStatic: isDirectPlay
            ) else { return nil }
            return PlaybackRoute(url: url, method: isDirectPlay ? .directPlay : .directStream)
        case .transcode:
            guard let path = recipe[.transcodePath], let url = service.transcodeURL(relativePath: path) else { return nil }
            return PlaybackRoute(url: url, method: .transcode)
        case nil:
            return nil
        }
    }

    /// The transcode a recipe offers, whatever its play verdict. What `transcodeURL(for:)` answers.
    static func transcodeURL(_ recipe: PlaybackRouteRecipe, using service: MediaPlaybackBackend) -> URL? {
        offeredTranscodePath(recipe[.transcodePath]).flatMap { service.transcodeURL(relativePath: $0) }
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
        serverBurnsInSubtitle(parsed: transcodingURL.flatMap { URLComponents(string: $0) })
    }

    /// The same, from a TranscodingUrl parsed once for every question asked of it.
    static func serverBurnsInSubtitle(parsed transcode: URLComponents?) -> Bool {
        guard let items = transcode?.queryItems else { return false }
        func value(_ name: String) -> String? {
            items.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
        }
        guard value("SubtitleMethod")?.caseInsensitiveCompare("Encode") == .orderedSame,
              let index = value("SubtitleStreamIndex").flatMap(Int.init) else { return false }
        return index >= 0
    }

    /// The `AudioStreamIndex` a Jellyfin transcode URL names.
    static func transcodeAudioStreamIndex(transcodingURL: String?) -> Int? {
        transcodeAudioStreamIndex(parsed: transcodingURL.flatMap { URLComponents(string: $0) })
    }

    static func transcodeAudioStreamIndex(parsed transcode: URLComponents?) -> Int? {
        guard let value = transcode?.queryItems?
                .first(where: { $0.name.caseInsensitiveCompare("AudioStreamIndex") == .orderedSame })?.value
        else { return nil }
        return Int(value)
    }

    /// Only an HLS playlist is cheap to fetch. Under a policy without video transcoding Jellyfin answers
    /// with a progressive stream (`stream.mkv`), whose fetch starts ffmpeg and never ends (Sodalite#191).
    static func isPlaylist(transcodingPath: String) -> Bool {
        isPlaylist(transcodingPath: transcodingPath, parsed: URLComponents(string: transcodingPath))
    }

    static func isPlaylist(transcodingPath: String, parsed transcode: URLComponents?) -> Bool {
        let path = transcode?.path ?? transcodingPath
        return path.lowercased().hasSuffix(".m3u8")
    }
}

/// The names a Jellyfin recipe keeps its fields under. Nothing outside this backend reads them.
enum JellyfinRecipeKey: String {
    case itemID
    case versionID
    case container
    /// The server's own path for the transcode, relative to its address.
    case transcodePath
    /// A live source's buffered tuner stream, relative to the server's address.
    case tunerFilePath
}

extension PlaybackRouteRecipe {
    /// A Jellyfin recipe. A nil field is left out of the payload.
    static func jellyfin(method: PlayMethod?, itemID: String, versionID: String, container: String?,
                         transcodePath: String?, tunerFilePath: String? = nil) -> PlaybackRouteRecipe {
        var payload = [JellyfinRecipeKey.itemID.rawValue: itemID, JellyfinRecipeKey.versionID.rawValue: versionID]
        payload[JellyfinRecipeKey.container.rawValue] = container
        payload[JellyfinRecipeKey.transcodePath.rawValue] = transcodePath
        payload[JellyfinRecipeKey.tunerFilePath.rawValue] = tunerFilePath
        return PlaybackRouteRecipe(method: method, payload: payload)
    }

    subscript(key: JellyfinRecipeKey) -> String? { payload[key.rawValue] }
}

extension PlaybackMediaSource {
    /// This source as an offer carries it.
    func offered(itemID: String) -> OfferedSource {
        let transcode = transcodingUrl.flatMap { URLComponents(string: $0) }
        return OfferedSource(version: version,
                             recipe: JellyfinPlaybackRoute.recipe(itemID: itemID, source: self),
                             requestedAudioTrack: JellyfinPlaybackRoute.transcodeAudioStreamIndex(parsed: transcode),
                             burnsInSubtitle: JellyfinPlaybackRoute.serverBurnsInSubtitle(parsed: transcode),
                             transcodeDelivery: JellyfinPlaybackRoute.offeredTranscodePath(transcodingUrl).map {
                                 JellyfinPlaybackRoute.isPlaylist(transcodingPath: $0, parsed: transcode) ? .playlist : .progressive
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
