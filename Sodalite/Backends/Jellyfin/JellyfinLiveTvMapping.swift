import Foundation

extension JellyfinChannelDTO {
    /// The channel every Live TV screen reads.
    func toChannel() -> Channel {
        Channel(
            id: id,
            name: name,
            channelNumber: channelNumber,
            artwork: Self.artwork(id: id, tags: imageTags),
            currentProgram: currentProgram?.toProgram(),
            isFavorite: userData?.isFavorite ?? false,
            serverID: serverID,
            // The M3U tuner never sets a type, and Jellyfin defaults a channel without one to TV.
            kind: channelType == "Radio" ? .radio : .tv
        )
    }

    /// Jellyfin serves a channel's or program's primary image by id even without a tag, and the
    /// guide always asked for it that way, so the primary reference is there with or without one.
    static func artwork(id: String, tags: [String: String]?) -> ArtworkSet {
        ArtworkSet(
            primary: .item(id: id, slot: .primary, index: nil, tag: tags?["Primary"]),
            thumb: tags?["Thumb"].map { .item(id: id, slot: .thumb, index: nil, tag: $0) },
            logo: tags?["Logo"].map { .item(id: id, slot: .logo, index: nil, tag: $0) },
            banner: tags?["Banner"].map { .item(id: id, slot: .banner, index: nil, tag: $0) }
        )
    }
}

extension JellyfinProgramDTO {
    func toProgram() -> Program {
        Program(
            id: id,
            channelId: channelId,
            channelName: channelName,
            name: name,
            overview: overview,
            startDate: startDate,
            endDate: endDate,
            genres: genres,
            artwork: JellyfinChannelDTO.artwork(id: id, tags: imageTags),
            isLive: isLive,
            isNews: isNews,
            isMovie: isMovie,
            isSeries: isSeries,
            isKids: isKids,
            isSports: isSports,
            seriesName: seriesName,
            parentIndexNumber: parentIndexNumber,
            indexNumber: indexNumber,
            episodeTitle: episodeTitle,
            timerId: timerId,
            seriesTimerId: seriesTimerId,
            productionYear: productionYear,
            serverID: serverID,
            isSynthesized: isSynthesized
        )
    }
}

extension LiveTvChannelsResponseDTO {
    var page: ChannelPage {
        ChannelPage(items: items.map { $0.toChannel() }, totalRecordCount: totalRecordCount, dropped: dropped)
    }
}

extension LiveTvTimerDTO {
    func toRecordingTimer() -> RecordingTimer {
        RecordingTimer(
            id: id,
            programId: programId,
            channelId: channelId,
            name: name,
            channelName: channelName,
            startDate: startDate,
            endDate: endDate,
            seriesTimerId: seriesTimerId,
            status: status.map(RecordingTimer.Status.init(jellyfin:))
        )
    }
}

extension RecordingTimer.Status {
    init(jellyfin status: LiveTimerStatusDTO) {
        switch status {
        case .new: self = .new
        case .inProgress: self = .inProgress
        case .completed: self = .completed
        case .cancelled: self = .cancelled
        case .error: self = .error
        case .unknown: self = .unknown
        }
    }
}

extension LiveTvSeriesTimerDTO {
    func toSeriesRecordingRule() -> SeriesRecordingRule {
        SeriesRecordingRule(id: id, name: name, channelName: channelName, overview: overview)
    }
}

extension JellyfinGuideInfoDTO {
    var range: GuideRange { GuideRange(startDate: startDate, endDate: endDate) }
}
