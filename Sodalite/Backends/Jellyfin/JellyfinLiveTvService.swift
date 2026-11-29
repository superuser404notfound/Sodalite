import Foundation

protocol JellyfinLiveTvServiceProtocol: LivePlaybackServing {
    func getChannels(userID: String, startIndex: Int, limit: Int,
                     filter: GuideFilter) async throws -> ChannelPage
    func getPrograms(channelIDs: [String], userID: String, start: Date, end: Date) async throws -> [Program]
    /// Programs across the whole line-up in `window`, narrowed to `genres` (Jellyfin's pipe-delimited
    /// OR) and to `category`'s program flag when given. Paged internally up to `cap`.
    func getProgramIndex(userID: String, window: GuideProgramWindow, genres: String?,
                         category: GuideFilter.Category?, cap: Int) async throws -> [Program]
    func getGuideInfo() async throws -> GuideRange
    /// Channels are BaseItemDto, so favorite reuses the generic FavoriteItems endpoint.
    func setFavorite(userID: String, channelID: String, isFavorite: Bool) async throws
    /// `isInProgress` nil = everything; true/false filters server-side (active-recording detection).
    func getRecordings(userID: String, isInProgress: Bool?) async throws -> [MediaItem]
    func getTimers() async throws -> [RecordingTimer]
    func getSeriesTimers() async throws -> [SeriesRecordingRule]
    func createTimer(programID: String) async throws
    func cancelTimer(timerID: String) async throws
    func createSeriesTimer(programID: String) async throws
    func cancelSeriesTimer(timerID: String) async throws
    func getRecommendedPrograms(userID: String, category: LiveProgramCategory, limit: Int) async throws -> [Program]
}

final class JellyfinLiveTvService: JellyfinLiveTvServiceProtocol {
    private let client: JellyfinClient
    /// The live PlaybackInfo and the stream URL builders are the playback service's, on the same client.
    private let playback: JellyfinPlaybackService

    init(client: JellyfinClient) {
        self.client = client
        self.playback = JellyfinPlaybackService(client: client)
    }

    // MARK: - Live playback

    func openLive(_ request: PlaybackRequest, maxStreamingBitrate: Int, enableDirectPlay: Bool) async throws -> PlaybackOffer {
        let response = try await playback.getLivePlaybackInfo(
            itemID: request.itemID, userID: request.userID,
            capabilities: request.capabilities, purpose: request.purpose,
            maxStreamingBitrate: maxStreamingBitrate,
            enableDirectPlay: enableDirectPlay,
            autoOpenLiveStream: true)
        return JellyfinLiveRoute.offer(from: response, itemID: request.itemID)
    }

    func peekLive(_ request: PlaybackRequest, maxStreamingBitrate: Int) async throws -> PlaybackOffer {
        let response = try await playback.getLivePlaybackInfo(
            itemID: request.itemID, userID: request.userID,
            capabilities: request.capabilities, purpose: request.purpose,
            maxStreamingBitrate: maxStreamingBitrate,
            enableDirectPlay: true,
            autoOpenLiveStream: false)
        return JellyfinLiveRoute.offer(from: response, itemID: request.itemID)
    }

    func closeLive(_ tuner: LiveTunerHandle) async throws {
        try await client.request(
            endpoint: JellyfinEndpoint.closeLiveStream(liveStreamID: tuner.rawValue)
        )
    }

    func stopTranscode(_ session: PlaybackSessionHandle) async throws {
        try await playback.stopTranscode(session)
    }

    func streamsOnAir() async throws -> [OnAirStream] {
        let sessions = try await client.request(
            endpoint: JellyfinEndpoint.sessions,
            responseType: [JellyfinSessionInfo].self
        )
        let ourDeviceID = client.deviceID
        return sessions.map { $0.onAir(ourDeviceID: ourDeviceID) }
    }

    func liveServerRoutes(for source: OfferedSource) -> LiveServerRoutes {
        JellyfinLiveRoute.routes(for: source, using: playback,
                                 tunerFile: { self.playback.buildLiveStreamFileURL(relativePath: $0) })
    }

    // MARK: - Guide

    func getChannels(userID: String, startIndex: Int, limit: Int,
                     filter: GuideFilter) async throws -> ChannelPage {
        try await client.request(
            endpoint: JellyfinEndpoint.liveTvChannels(
                userID: userID, startIndex: startIndex, limit: limit, filter: filter),
            responseType: LiveTvChannelsResponseDTO.self,
            decoder: .jellyfinLiveTv
        ).page
    }

    func getPrograms(channelIDs: [String], userID: String, start: Date, end: Date) async throws -> [Program] {
        guard !channelIDs.isEmpty else { return [] }
        let response: LiveTvProgramsResponseDTO = try await client.request(
            endpoint: JellyfinEndpoint.liveTvPrograms(
                channelIDs: channelIDs, userID: userID, minEndDate: start, maxStartDate: end),
            responseType: LiveTvProgramsResponseDTO.self,
            decoder: .jellyfinLiveTv
        )
        return response.items.map { $0.toProgram() }
    }

    func getProgramIndex(userID: String, window: GuideProgramWindow, genres: String?,
                         category: GuideFilter.Category?, cap: Int) async throws -> [Program] {
        let pageSize = 500
        var collected: [Program] = []
        var offset = 0
        while collected.count < cap {
            let response: LiveTvProgramsResponseDTO = try await client.request(
                endpoint: JellyfinEndpoint.liveTvProgramIndex(
                    userID: userID, window: window, genres: genres, category: category,
                    startIndex: offset, limit: pageSize),
                responseType: LiveTvProgramsResponseDTO.self,
                decoder: .jellyfinLiveTv
            )
            collected.append(contentsOf: response.items.map { $0.toProgram() })
            offset += response.pageCount
            if response.pageCount < pageSize { break }
        }
        return collected
    }

    func getGuideInfo() async throws -> GuideRange {
        try await client.request(
            endpoint: JellyfinEndpoint.liveTvGuideInfo,
            responseType: JellyfinGuideInfoDTO.self,
            decoder: .jellyfinLiveTv
        ).range
    }

    func setFavorite(userID: String, channelID: String, isFavorite: Bool) async throws {
        let endpoint: JellyfinEndpoint = isFavorite
            ? .markFavorite(userID: userID, itemID: channelID)
            : .unmarkFavorite(userID: userID, itemID: channelID)
        try await client.request(endpoint: endpoint)
    }

    func getRecordings(userID: String, isInProgress: Bool?) async throws -> [MediaItem] {
        // Recordings are plain BaseItemDtos: standard decoder, not the lenient LiveTv one.
        let response: Page<MediaItem> = try await client.request(
            endpoint: JellyfinEndpoint.liveTvRecordings(userID: userID, isInProgress: isInProgress),
            responseType: JellyfinItemsResponseDTO.self
        ).neutral
        return response.items
    }

    func getTimers() async throws -> [RecordingTimer] {
        let response: LiveTvTimersResponseDTO = try await client.request(
            endpoint: JellyfinEndpoint.liveTvTimers,
            responseType: LiveTvTimersResponseDTO.self,
            decoder: .jellyfinLiveTv
        )
        return response.items.map { $0.toRecordingTimer() }
    }

    func getSeriesTimers() async throws -> [SeriesRecordingRule] {
        let response: LiveTvSeriesTimersResponseDTO = try await client.request(
            endpoint: JellyfinEndpoint.liveTvSeriesTimers,
            responseType: LiveTvSeriesTimersResponseDTO.self,
            decoder: .jellyfinLiveTv
        )
        return response.items.map { $0.toSeriesRecordingRule() }
    }

    /// GET the server defaults (TimerInfoDto: padding, priority, program/channel binding) and POST them back unchanged, avoiding re-modeling every field.
    func createTimer(programID: String) async throws {
        let defaults: JSONValue = try await client.request(
            endpoint: JellyfinEndpoint.liveTvTimerDefaults(programID: programID),
            responseType: JSONValue.self,
            decoder: .jellyfinLiveTv
        )
        try await client.request(
            endpoint: JellyfinEndpoint.createLiveTvTimer(payload: defaults)
        )
    }

    func cancelTimer(timerID: String) async throws {
        try await client.request(
            endpoint: JellyfinEndpoint.deleteLiveTvTimer(timerID: timerID)
        )
    }

    /// Same defaults round-trip; POSTing to /LiveTv/SeriesTimers makes a series rule (record every episode).
    func createSeriesTimer(programID: String) async throws {
        let defaults: JSONValue = try await client.request(
            endpoint: JellyfinEndpoint.liveTvTimerDefaults(programID: programID),
            responseType: JSONValue.self,
            decoder: .jellyfinLiveTv
        )
        try await client.request(
            endpoint: JellyfinEndpoint.createLiveTvSeriesTimer(payload: defaults)
        )
    }

    func cancelSeriesTimer(timerID: String) async throws {
        try await client.request(
            endpoint: JellyfinEndpoint.deleteLiveTvSeriesTimer(timerID: timerID)
        )
    }

    func getRecommendedPrograms(userID: String, category: LiveProgramCategory, limit: Int) async throws -> [Program] {
        let response: LiveTvProgramsResponseDTO = try await client.request(
            endpoint: JellyfinEndpoint.liveTvRecommendedPrograms(
                userID: userID, category: category, limit: limit),
            responseType: LiveTvProgramsResponseDTO.self,
            decoder: .jellyfinLiveTv
        )
        return response.items.map { $0.toProgram() }
    }
}
