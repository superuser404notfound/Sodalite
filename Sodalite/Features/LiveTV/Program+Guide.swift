import Foundation

extension Program {
    /// The identity line both guide surfaces draw under the program name: the episode cascade, and
    /// for a movie, which has none, its year.
    var identityLabel: String? {
        EpisodeMetadataFormatter.programLabel(season: parentIndexNumber,
                                              episode: indexNumber,
                                              episodeTitle: episodeTitle,
                                              seriesName: seriesName,
                                              header: name)
            ?? movieYear.map { String($0) }
    }

    /// Fills a stretch of a row the EPG does not cover. The hero and the program popover treat it
    /// like `guidePlaceholder`. The id only has to be unique in the guide.
    static func guideGap(on channel: Channel, range: GuideTimeRange) -> Program {
        Program(
            id: "gap-\(channel.id)-\(Int(range.start.timeIntervalSince1970))", channelId: channel.id,
            channelName: channel.name, name: NSLocalizedString("livetv.noProgramInfo", comment: ""),
            startDate: range.start, endDate: range.end, isSynthesized: true)
    }

    /// Stands in for the program of a channel with no EPG data, so the row can still be played.
    /// It names nothing on the server, so it offers no recording.
    static func guidePlaceholder(for channel: Channel, now: Date) -> Program {
        Program(
            id: "placeholder-\(channel.id)", channelId: channel.id, channelName: channel.name,
            name: channel.name, startDate: now.addingTimeInterval(-1),
            endDate: now.addingTimeInterval(3600), isLive: true, isSynthesized: true)
    }
}
