import Foundation

/// Plex playback, direct play only for Plan 1. The offer is one detail read and opens nothing. A
/// route is the part's own file on the proved address, with the server token in its query the way
/// the engine needs it. The load's open adds a session identifier the reports carry
/// (`PlexPlaybackReporter`); the server keeps no session of its own for a direct play.
@MainActor
final class PlexPlaybackService: MediaPlaybackBackend {
    let client: PlexClient
    let ledger = PlexPlaybackLedger()
    private let items: PlexItemService
    private let engineCapabilities: @MainActor () -> PlaybackCapabilities
    /// The last detail per item, so the markers and the scrub stills of the session the offer starts
    /// need no read of their own.
    private var details: [String: (detail: PlexMetadataDTO, at: ContinuousClock.Instant)] = [:]
    private static let detailReuse: Duration = .seconds(600)

    init(client: PlexClient, items: PlexItemService,
         engineCapabilities: @escaping @MainActor () -> PlaybackCapabilities = { .aetherEngine() }) {
        self.client = client
        self.items = items
        self.engineCapabilities = engineCapabilities
    }

    var baseURL: URL? { client.baseURL }

    /// The reporter for reports made now. Each report carries its session's own token, so the
    /// profile active when it is sent does not matter.
    func boundReporter() -> PlexPlaybackReporter {
        PlexPlaybackReporter(client: client, ledger: ledger)
    }

    // MARK: Offer and route

    /// The detail read alone (with its streams, chapters and markers).
    func offer(_ request: PlaybackRequest) async throws -> PlaybackOffer {
        let detail = try await detail(request.itemID)
        var sources = PlexMediaMapping.sources(detail, capabilities: engineCapabilities())
        if let pinned = request.versionID {
            sources = sources.filter { $0.id == pinned }
        }
        return PlaybackOffer(sources: sources, session: nil)
    }

    /// `<verified base><Part.key>?X-Plex-Token=…&X-Plex-Client-Identifier=…`. nil before the address
    /// proved itself, and for a source the engine cannot direct-play.
    func route(for source: OfferedSource) -> PlaybackRoute? {
        guard source.recipe.method == .directPlay, let key = source.recipe[plex: .partKey],
              let url = fileURL(path: key) else { return nil }
        return PlaybackRoute(url: url, method: .directPlay)
    }

    /// The route the warm built, plus a new session identifier, bound to the token this load runs
    /// under. A source the engine cannot direct-play needs Plex's transcoder, which Plan 2 adds.
    func openRoute(for source: OfferedSource, options: RouteOpenOptions) async throws -> PlaybackRoute {
        guard let itemID = source.recipe[plex: .itemID], let partKey = source.recipe[plex: .partKey] else {
            throw RouteOpenError.noRoute
        }
        guard source.recipe.method == .directPlay else { throw BackendFeatureUnavailable() }
        var route = self.route(for: source)
        if route == nil {
            try await awaitRouteProof()
            route = self.route(for: source)
        }
        guard let route, let token = client.verifiedAccessToken else { throw RouteOpenError.noRoute }
        let id = UUID().uuidString.lowercased()
        ledger.open(PlexPlaybackLedger.Session(
            id: id, itemID: itemID, partKey: partKey,
            durationMs: source.recipe[plex: .durationMs].flatMap(Int.init), token: token))
        return PlaybackRoute(url: route.url, method: .directPlay, session: PlaybackSessionHandle(rawValue: id))
    }

    /// Plex answers a remote stream with 403 when neither the server's owner nor the viewer has Plex
    /// Pass (since 2026-09). On the server's own network a 403 is something else and stays an
    /// ordinary error. A transcode would be refused the same way, so nothing retries.
    func notice(forRefusal status: Int, of route: PlaybackRoute) -> String? {
        guard status == 403, !client.isLocal(route.url) else { return nil }
        LogTap.shared.note("[Plex] remote stream refused (403): Plex Pass or a Remote Watch Pass is needed")
        return PlayerNotice.plexPassNeededAwayFromHome
    }

    func transcodeURL(for source: OfferedSource) -> URL? { nil }
    func transcodeURL(relativePath: String) -> URL? { nil }
    func awaitRouteProof() async throws { _ = try await client.admittedBaseURL() }

    /// A path on the proved address with the token and this install's id in the query, which is how
    /// a URL the engine or AVKit fetches carries its credentials.
    private func fileURL(path: String) -> URL? {
        guard let base = client.verifiedBaseURL, let token = client.verifiedAccessToken,
              var parts = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        let pieces = path.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let bare = pieces[0].removingPercentEncoding ?? pieces[0]
        let basePath = parts.path.hasSuffix("/") ? String(parts.path.dropLast()) : parts.path
        parts.path = basePath + (bare.hasPrefix("/") ? bare : "/" + bare)
        var items = pieces.count > 1 ? (URLComponents(string: "?" + pieces[1])?.queryItems ?? []) : []
        items.append(URLQueryItem(name: "X-Plex-Token", value: token))
        items.append(URLQueryItem(name: "X-Plex-Client-Identifier", value: client.deviceID))
        parts.queryItems = items
        return parts.url
    }

    // MARK: Reports

    func reportStart(_ event: PlaybackEvent) async throws { try await boundReporter().reportStart(event) }
    func reportProgress(_ event: PlaybackEvent) async throws { try await boundReporter().reportProgress(event) }
    func reportStop(_ event: PlaybackEvent) async throws { try await boundReporter().reportStop(event) }
    func stopTranscode(_ session: PlaybackSessionHandle) async throws { try await boundReporter().stopTranscode(session) }

    // MARK: The session's files

    /// The part of one version, for the scrub stills, from the detail the offer read.
    func streamURL(itemID: String, versionID: String, container: String?, isStatic: Bool) -> URL? {
        guard let media = recentDetail(itemID)?.media.first(where: { $0.id == versionID }),
              let key = media.parts.first?.key else { return nil }
        return fileURL(path: key)
    }

    func audioStreamURL(itemID: String, versionID: String, container: String?) -> URL? { nil }

    /// An external subtitle as a file (`/library/streams/<id>.<ext>`, the server converts to the
    /// extension). Embedded ones play through the engine with the file.
    func subtitleURL(itemID: String, versionID: String, track: MediaTrack, format: String) -> URL? {
        guard track.isExternal == true, let id = PlexExternalSubtitleIndex.streamID(forIndex: track.index) else { return nil }
        let ext = format.isEmpty ? (track.codec ?? "srt") : format
        return fileURL(path: "/library/streams/\(id).\(ext)")
    }

    func trickplayTileURL(itemID: String, width: Int, tileIndex: Int) -> URL? { nil }

    func searchRemoteSubtitles(itemID: String, versionID: String, language: String) async throws -> [RemoteSubtitleCandidate] {
        throw BackendFeatureUnavailable()
    }

    func downloadRemoteSubtitle(itemID: String, versionID: String, candidate: RemoteSubtitleCandidate) async throws -> MediaTrack? {
        throw BackendFeatureUnavailable()
    }

    func deleteSubtitle(itemID: String, index: Int) async throws { throw BackendFeatureUnavailable() }

    // MARK: Markers

    /// From the detail the offer read when it is that recent, else one detail read. Without Plex
    /// Pass on the server there are none, and the answer is empty.
    func getEpisodeSegments(itemID: String) async throws -> SkipSegments {
        let detail = if let kept = recentDetail(itemID) { kept } else { try await self.detail(itemID) }
        return PlexMediaMapping.segments(detail.markers)
    }

    // MARK: Episodes

    func getSeasons(seriesID: String, userID: String) async throws -> [MediaItem] {
        try await items.getSeasons(seriesID: seriesID, userID: userID).items
    }

    func getEpisodes(seriesID: String, seasonID: String, userID: String) async throws -> [MediaItem] {
        try await items.getEpisodes(seriesID: seriesID, seasonID: seasonID, userID: userID).items
    }

    // MARK: Detail

    private func detail(_ itemID: String) async throws -> PlexMetadataDTO {
        guard let detail = try await client.send(PlexQueryEncoding.detailRequest(id: itemID), as: PlexMediaContainerDTO.self)
            .metadata.first else { throw APIError.httpError(statusCode: 404, data: nil) }
        details = details.filter { ContinuousClock.now - $0.value.at < Self.detailReuse }
        details[itemID] = (detail, .now)
        return detail
    }

    private func recentDetail(_ itemID: String) -> PlexMetadataDTO? {
        guard let kept = details[itemID], ContinuousClock.now - kept.at < Self.detailReuse else { return nil }
        return kept.detail
    }
}
