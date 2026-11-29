import Foundation

/// A Live TV channel as Jellyfin and Emby send it (a `BaseItemDto` of type `TvChannel`), only the
/// guide's fields. `toChannel()` in `JellyfinLiveTvMapping.swift` turns it into the app's `Channel`.
struct JellyfinChannelDTO: Codable, Sendable, Identifiable, Equatable {
    let id: String
    let name: String
    let channelNumber: String?
    var imageTags: [String: String]? = nil
    /// Present when the channel list is fetched with `addCurrentProgram=true`.
    let currentProgram: JellyfinProgramDTO?
    /// Present when the channel list is fetched with `EnableUserData=true`.
    let userData: ChannelUserDataDTO?
    var serverID: String? = nil
    /// Jellyfin's `ChannelType` ("TV" / "Radio"), filled on every channel without a `Fields` entry.
    var channelType: String? = nil

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
        case channelNumber = "ChannelNumber"
        case imageTags = "ImageTags"
        case currentProgram = "CurrentProgram"
        case userData = "UserData"
        case serverID = "ServerId"
        case channelType = "ChannelType"
    }
}

extension JellyfinChannelDTO {
    /// Same XMLTV over-escaping as program text (#182): the name is display-only, so it is decoded
    /// here once rather than on every surface that draws it.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try c.decode(String.self, forKey: .id),
            name: try c.decode(String.self, forKey: .name).epgDisplayText,
            channelNumber: try c.decodeIfPresent(String.self, forKey: .channelNumber),
            imageTags: try c.decodeIfPresent([String: String].self, forKey: .imageTags),
            // A bad nested program must not cost the channel its place in the guide.
            currentProgram: try? c.decodeIfPresent(JellyfinProgramDTO.self, forKey: .currentProgram),
            userData: try c.decodeIfPresent(ChannelUserDataDTO.self, forKey: .userData),
            serverID: try c.decodeIfPresent(String.self, forKey: .serverID),
            channelType: try c.decodeIfPresent(String.self, forKey: .channelType))
    }
}

/// Channel `UserData` slice the guide reads; favorites use the same UserData.IsFavorite as regular items.
struct ChannelUserDataDTO: Codable, Sendable, Equatable {
    let isFavorite: Bool?

    enum CodingKeys: String, CodingKey {
        case isFavorite = "IsFavorite"
    }
}

/// A single EPG program as the server sends it (a `BaseItemDto` of type `Program`).
struct JellyfinProgramDTO: Codable, Sendable, Identifiable, Equatable {
    let id: String
    let channelId: String?
    let channelName: String?
    let name: String
    let overview: String?
    let startDate: Date?
    let endDate: Date?
    let genres: [String]?
    var imageTags: [String: String]? = nil
    let isLive: Bool?
    let isNews: Bool?
    let isMovie: Bool?
    let isSeries: Bool?
    let isKids: Bool?
    let isSports: Bool?
    /// Series name for episode-type programs (populated when the EPG source provides it).
    let seriesName: String?
    /// Season number for episode-type programs.
    let parentIndexNumber: Int?
    /// Episode number within its season.
    let indexNumber: Int?
    /// The episode title, separate from `name` (available when the EPG source provides it).
    let episodeTitle: String?
    /// Set when a single-program record timer exists for this program.
    let timerId: String?
    /// Set when a series timer covers this program.
    let seriesTimerId: String?
    /// The film's year for a movie; for anything else Jellyfin derives it from the original air
    /// date, which identifies nothing on a guide entry, so only `movieYear` reads it.
    var productionYear: Int? = nil
    var serverID: String? = nil

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case serverID = "ServerId"
        case channelId = "ChannelId"
        case channelName = "ChannelName"
        case name = "Name"
        case overview = "Overview"
        case startDate = "StartDate"
        case endDate = "EndDate"
        case genres = "Genres"
        case imageTags = "ImageTags"
        case isLive = "IsLive"
        case isNews = "IsNews"
        case isMovie = "IsMovie"
        case isSeries = "IsSeries"
        case isKids = "IsKids"
        case isSports = "IsSports"
        case seriesName = "SeriesName"
        case parentIndexNumber = "ParentIndexNumber"
        case indexNumber = "IndexNumber"
        case episodeTitle = "EpisodeTitle"
        case timerId = "TimerId"
        case seriesTimerId = "SeriesTimerId"
        case productionYear = "ProductionYear"
    }

    /// "live-" ids were the guide's own placeholders and never name a server item, so one that
    /// arrives here still reads as a placeholder and offers no recording.
    var isSynthesized: Bool { id.hasPrefix("live-") }
}

extension JellyfinProgramDTO {
    /// Decodes the XML entities over-escaping XMLTV feeds leave in the text ("Food &amp; Cooking",
    /// #182) once, here, so no surface has to remember to. Genres stay raw: the guide sends them back
    /// as `Genres`, which the server matches against the stored, still-escaped value.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func text(_ key: CodingKeys) throws -> String? {
            try c.decodeIfPresent(String.self, forKey: key)?.epgDisplayText
        }
        self.init(
            id: try c.decode(String.self, forKey: .id),
            channelId: try c.decodeIfPresent(String.self, forKey: .channelId),
            channelName: try text(.channelName),
            name: try c.decode(String.self, forKey: .name).epgDisplayText,
            overview: try text(.overview),
            startDate: try c.decodeIfPresent(Date.self, forKey: .startDate),
            endDate: try c.decodeIfPresent(Date.self, forKey: .endDate),
            genres: try c.decodeIfPresent([String].self, forKey: .genres),
            imageTags: try c.decodeIfPresent([String: String].self, forKey: .imageTags),
            isLive: try c.decodeIfPresent(Bool.self, forKey: .isLive),
            isNews: try c.decodeIfPresent(Bool.self, forKey: .isNews),
            isMovie: try c.decodeIfPresent(Bool.self, forKey: .isMovie),
            isSeries: try c.decodeIfPresent(Bool.self, forKey: .isSeries),
            isKids: try c.decodeIfPresent(Bool.self, forKey: .isKids),
            isSports: try c.decodeIfPresent(Bool.self, forKey: .isSports),
            seriesName: try text(.seriesName),
            parentIndexNumber: try c.decodeIfPresent(Int.self, forKey: .parentIndexNumber),
            indexNumber: try c.decodeIfPresent(Int.self, forKey: .indexNumber),
            episodeTitle: try text(.episodeTitle),
            timerId: try c.decodeIfPresent(String.self, forKey: .timerId),
            seriesTimerId: try c.decodeIfPresent(String.self, forKey: .seriesTimerId),
            productionYear: try c.decodeIfPresent(Int.self, forKey: .productionYear),
            serverID: try c.decodeIfPresent(String.self, forKey: .serverID))
    }
}

/// Global EPG bounds from `/LiveTv/GuideInfo`; sets the guide's time axis.
struct JellyfinGuideInfoDTO: Codable, Sendable, Equatable {
    let startDate: Date?
    let endDate: Date?

    enum CodingKeys: String, CodingKey {
        case startDate = "StartDate"
        case endDate = "EndDate"
    }
}

/// `/LiveTv/Channels` and `/LiveTv/Programs` both return the standard
/// `{ Items, TotalRecordCount }` envelope.
struct LiveTvChannelsResponseDTO: Codable, Sendable {
    let items: [JellyfinChannelDTO]
    let totalRecordCount: Int?
    /// Elements `LossyList` threw away. Pagers count them, or a page that lost one reads as the last (audit FR-DAT-1).
    var dropped = 0
    var pageCount: Int { items.count + dropped }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let list = try c.decode(LossyList<JellyfinChannelDTO>.self, forKey: .items)
        items = list.elements
        dropped = list.dropped
        totalRecordCount = try c.decodeIfPresent(Int.self, forKey: .totalRecordCount)
        JellyfinDecodeReport.droppedElements(list.dropped, of: list.dropped + list.elements.count)
    }

    init(items: [JellyfinChannelDTO], totalRecordCount: Int?, dropped: Int = 0) {
        self.items = items
        self.dropped = dropped
        self.totalRecordCount = totalRecordCount
    }

    enum CodingKeys: String, CodingKey {
        case items = "Items"
        case totalRecordCount = "TotalRecordCount"
    }
}

struct LiveTvProgramsResponseDTO: Codable, Sendable {
    let items: [JellyfinProgramDTO]
    let totalRecordCount: Int?
    /// Elements `LossyList` threw away. Pagers count them, or a page that lost one reads as the last (audit FR-DAT-1).
    var dropped = 0
    var pageCount: Int { items.count + dropped }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let list = try c.decode(LossyList<JellyfinProgramDTO>.self, forKey: .items)
        items = list.elements
        dropped = list.dropped
        totalRecordCount = try c.decodeIfPresent(Int.self, forKey: .totalRecordCount)
        JellyfinDecodeReport.droppedElements(list.dropped, of: list.dropped + list.elements.count)
    }

    init(items: [JellyfinProgramDTO], totalRecordCount: Int?, dropped: Int = 0) {
        self.items = items
        self.dropped = dropped
        self.totalRecordCount = totalRecordCount
    }

    enum CodingKeys: String, CodingKey {
        case items = "Items"
        case totalRecordCount = "TotalRecordCount"
    }
}

/// Recording timer status from `/LiveTv/Timers`. Unknown server values decode to `.unknown` rather than failing the whole timer (same tolerance as a media segment type).
enum LiveTimerStatusDTO: String, Codable, Sendable, Equatable {
    case new = "New"
    case inProgress = "InProgress"
    case completed = "Completed"
    case cancelled = "Cancelled"
    case error = "Error"
    case unknown

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = LiveTimerStatusDTO(rawValue: raw) ?? .unknown
    }
}

/// A scheduled single-program recording (`/LiveTv/Timers`).
struct LiveTvTimerDTO: Codable, Sendable, Identifiable, Equatable {
    let id: String
    let programId: String?
    let channelId: String?
    let name: String?
    let channelName: String?
    let startDate: Date?
    let endDate: Date?
    /// Set when this timer was spawned by a series timer.
    let seriesTimerId: String?
    let status: LiveTimerStatusDTO?

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case programId = "ProgramId"
        case channelId = "ChannelId"
        case name = "Name"
        case channelName = "ChannelName"
        case startDate = "StartDate"
        case endDate = "EndDate"
        case seriesTimerId = "SeriesTimerId"
        case status = "Status"
    }
}

/// A series recording rule (`/LiveTv/SeriesTimers`).
struct LiveTvSeriesTimerDTO: Codable, Sendable, Identifiable, Equatable {
    let id: String
    let name: String?
    let channelName: String?
    let overview: String?

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
        case channelName = "ChannelName"
        case overview = "Overview"
    }
}

struct LiveTvTimersResponseDTO: Codable, Sendable {
    let items: [LiveTvTimerDTO]

    enum CodingKeys: String, CodingKey {
        case items = "Items"
    }
}

struct LiveTvSeriesTimersResponseDTO: Codable, Sendable {
    let items: [LiveTvSeriesTimerDTO]

    enum CodingKeys: String, CodingKey {
        case items = "Items"
    }
}

/// Decodes a list one element at a time, so an entry that fails (an EPG program with no title) is
/// dropped and the rest of the page survives (audit NET-206). The generic twin of `FailableJellyfinItemDTO`.
struct LossyList<Element: Decodable>: Decodable {
    let elements: [Element]
    let dropped: Int

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var kept: [Element] = []
        var dropped = 0
        while !container.isAtEnd {
            if let element = try? container.decode(Element.self) {
                kept.append(element)
            } else {
                dropped += 1
                // A failed decode leaves the cursor on the element; step over it. If even that
                // throws, the cursor cannot move and the loop would never end (audit review R-W2-4).
                do { _ = try container.decode(DiscardedValue.self) } catch { break }
            }
        }
        elements = kept
        self.dropped = dropped
    }

    private struct DiscardedValue: Decodable {
        init(from decoder: Decoder) throws {}
    }
}

extension JSONDecoder {
    /// Lenient ISO parse: Jellyfin timestamps carry up to 7 fractional digits + `Z`, which `.iso8601` (max 3) rejects.
    static let jellyfinLiveTv: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { dec in
            let container = try dec.singleValueContainer()
            let raw = try container.decode(String.self)
            if let date = ISODateParser.parse(raw) { return date }
            throw DecodingError.dataCorruptedError(
                in: container, debugDescription: "Unparseable date: \(raw)")
        }
        return decoder
    }()
}
