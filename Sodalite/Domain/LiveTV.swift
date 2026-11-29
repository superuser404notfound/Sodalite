import Foundation

/// What a channel carries. A channel the server types as neither is TV.
nonisolated enum LiveChannelKind: Sendable, Hashable {
    case tv
    case radio
}

/// A Live TV channel as the guide, the channel list and the player see it.
nonisolated struct Channel: Sendable, Identifiable, Hashable {
    let id: String
    let name: String
    let channelNumber: String?
    let artwork: ArtworkSet
    /// Present when the channel list was asked for the program airing now.
    let currentProgram: Program?
    /// False when the server was not asked for the user's flags.
    let isFavorite: Bool
    let serverID: String?
    let kind: LiveChannelKind

    init(
        id: String,
        name: String,
        channelNumber: String? = nil,
        artwork: ArtworkSet = ArtworkSet(),
        currentProgram: Program? = nil,
        isFavorite: Bool = false,
        serverID: String? = nil,
        kind: LiveChannelKind = .tv
    ) {
        self.id = id
        self.name = name
        self.channelNumber = channelNumber
        self.artwork = artwork
        self.currentProgram = currentProgram
        self.isFavorite = isFavorite
        self.serverID = serverID
        self.kind = kind
    }
}

/// One page of the channel list.
nonisolated struct ChannelPage: Sendable {
    let items: [Channel]
    let totalRecordCount: Int?
    /// Entries the server sent that could not be read. Pagers count them, or a page that lost one
    /// reads as the last (audit FR-DAT-1).
    let dropped: Int
    var pageCount: Int { items.count + dropped }

    init(items: [Channel], totalRecordCount: Int?, dropped: Int = 0) {
        self.items = items
        self.totalRecordCount = totalRecordCount
        self.dropped = dropped
    }
}

/// One guide entry.
nonisolated struct Program: Sendable, Identifiable, Hashable {
    let id: String
    let channelId: String?
    let channelName: String?
    let name: String
    let overview: String?
    let startDate: Date?
    let endDate: Date?
    let genres: [String]?
    let artwork: ArtworkSet
    let isLive: Bool?
    let isNews: Bool?
    let isMovie: Bool?
    let isSeries: Bool?
    let isKids: Bool?
    let isSports: Bool?
    let seriesName: String?
    let parentIndexNumber: Int?
    let indexNumber: Int?
    /// The episode title, separate from `name`, when the EPG source names one.
    let episodeTitle: String?
    /// Set when a single-program recording is scheduled for this program.
    let timerId: String?
    /// Set when a series rule covers this program.
    let seriesTimerId: String?
    /// The film's year for a movie; for anything else the server derives it from the original air
    /// date, which identifies nothing on a guide entry, so only `movieYear` reads it.
    let productionYear: Int?
    let serverID: String?
    /// A guide placeholder the app drew for a stretch without EPG data. Its id names nothing on the
    /// server, so it offers no recording and loads no artwork.
    let isSynthesized: Bool

    init(
        id: String,
        channelId: String? = nil,
        channelName: String? = nil,
        name: String,
        overview: String? = nil,
        startDate: Date? = nil,
        endDate: Date? = nil,
        genres: [String]? = nil,
        artwork: ArtworkSet = ArtworkSet(),
        isLive: Bool? = nil,
        isNews: Bool? = nil,
        isMovie: Bool? = nil,
        isSeries: Bool? = nil,
        isKids: Bool? = nil,
        isSports: Bool? = nil,
        seriesName: String? = nil,
        parentIndexNumber: Int? = nil,
        indexNumber: Int? = nil,
        episodeTitle: String? = nil,
        timerId: String? = nil,
        seriesTimerId: String? = nil,
        productionYear: Int? = nil,
        serverID: String? = nil,
        isSynthesized: Bool = false
    ) {
        self.id = id
        self.channelId = channelId
        self.channelName = channelName
        self.name = name
        self.overview = overview
        self.startDate = startDate
        self.endDate = endDate
        self.genres = genres
        self.artwork = artwork
        self.isLive = isLive
        self.isNews = isNews
        self.isMovie = isMovie
        self.isSeries = isSeries
        self.isKids = isKids
        self.isSports = isSports
        self.seriesName = seriesName
        self.parentIndexNumber = parentIndexNumber
        self.indexNumber = indexNumber
        self.episodeTitle = episodeTitle
        self.timerId = timerId
        self.seriesTimerId = seriesTimerId
        self.productionYear = productionYear
        self.serverID = serverID
        self.isSynthesized = isSynthesized
    }

    /// Sodalite#159: the line a stored movie draws under its title.
    var movieYear: Int? { isMovie == true ? productionYear : nil }

    /// True when `now` falls inside [startDate, endDate).
    func isAiring(at now: Date) -> Bool {
        guard let start = startDate, let end = endDate else { return false }
        return now >= start && now < end
    }
}

/// A scheduled single-program recording.
nonisolated struct RecordingTimer: Sendable, Identifiable, Hashable {
    enum Status: Sendable, Hashable {
        case new, inProgress, completed, cancelled, error
        /// A state this app does not know. The timer stays readable.
        case unknown
    }

    let id: String
    let programId: String?
    let channelId: String?
    let name: String?
    let channelName: String?
    let startDate: Date?
    let endDate: Date?
    /// Set when a series rule spawned this timer.
    let seriesTimerId: String?
    let status: Status?

    init(
        id: String,
        programId: String? = nil,
        channelId: String? = nil,
        name: String? = nil,
        channelName: String? = nil,
        startDate: Date? = nil,
        endDate: Date? = nil,
        seriesTimerId: String? = nil,
        status: Status? = nil
    ) {
        self.id = id
        self.programId = programId
        self.channelId = channelId
        self.name = name
        self.channelName = channelName
        self.startDate = startDate
        self.endDate = endDate
        self.seriesTimerId = seriesTimerId
        self.status = status
    }
}

/// A rule that records every episode of a series.
nonisolated struct SeriesRecordingRule: Sendable, Identifiable, Hashable {
    let id: String
    let name: String?
    let channelName: String?
    let overview: String?

    init(id: String, name: String? = nil, channelName: String? = nil, overview: String? = nil) {
        self.id = id
        self.name = name
        self.channelName = channelName
        self.overview = overview
    }
}

/// The span the server holds EPG data for; sets the guide's time axis.
nonisolated struct GuideRange: Sendable, Hashable {
    let startDate: Date?
    let endDate: Date?
}
