import Foundation

// Live TV answers of a Plex Media Server. None of these could be measured (the test server has no
// tuner and no Plex Pass); the field names are the ones Plezy parses, and every field is optional so
// a server that spells one differently costs that field, never the page.

private nonisolated struct PlexAnyKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }
    init(_ string: String) { stringValue = string }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

/// `GET /media/providers`: the providers that speak `livetv` and carry a `grid` feature are the
/// EPG sources.
nonisolated struct PlexMediaProvidersDTO: Decodable, Sendable {
    let providers: [Provider]

    nonisolated struct Provider: Decodable, Sendable {
        let identifier: String?
        let id: String?
        let protocols: [String]
        let features: [Feature]

        var gridKey: String? { features.first { $0.type == "grid" }?.key }
        var isLiveTV: Bool { protocols.contains("livetv") && gridKey != nil && !(identifier ?? "").isEmpty }

        enum CodingKeys: String, CodingKey { case identifier, id, protocols, features = "Feature" }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            identifier = c.lenientString(forKey: .identifier)
            id = c.lenientString(forKey: .id)
            protocols = (c.lenientString(forKey: .protocols) ?? "").split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            features = c.plexList(Feature.self, forKey: .features)
        }
    }

    nonisolated struct Feature: Decodable, Sendable {
        let type: String?
        let key: String?

        enum CodingKeys: String, CodingKey { case type, key }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            type = c.lenientString(forKey: .type)?.lowercased()
            key = c.lenientString(forKey: .key)
        }
    }

    enum CodingKeys: String, CodingKey { case providers = "MediaProvider" }

    init(from decoder: Decoder) throws {
        providers = (try? decoder.container(keyedBy: CodingKeys.self))?.plexList(Provider.self, forKey: .providers) ?? []
    }
}

/// `GET /livetv/dvrs`. A DVR without mappings of its own takes the container's root ones.
nonisolated struct PlexDvrsDTO: Decodable, Sendable {
    let dvrs: [Dvr]

    nonisolated struct Dvr: Decodable, Sendable {
        let key: String?
        let lineup: String?
        let lineupTitle: String?
        var mappings: [ChannelMapping]

        enum CodingKeys: String, CodingKey { case key, lineup, lineupTitle, mappings = "ChannelMapping" }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            key = c.lenientString(forKey: .key)
            lineup = c.lenientString(forKey: .lineup)
            lineupTitle = c.lenientString(forKey: .lineupTitle)
            mappings = c.plexList(ChannelMapping.self, forKey: .mappings)
        }

        /// The channel keys this DVR has switched on, or nil when it lists no mapping at all (then
        /// every channel of its lineup counts).
        var enabledChannelKeys: Set<String>? {
            guard !mappings.isEmpty else { return nil }
            return Set(mappings.compactMap { $0.enabled == true ? $0.channelKey : nil })
        }
    }

    nonisolated struct ChannelMapping: Decodable, Sendable {
        let channelKey: String?
        let enabled: Bool?

        enum CodingKeys: String, CodingKey { case channelKey, enabled }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            channelKey = c.lenientString(forKey: .channelKey)
            enabled = c.lenientBool(forKey: .enabled)
        }
    }

    enum CodingKeys: String, CodingKey { case dvrs = "Dvr", rootMappings = "ChannelMapping" }

    init(from decoder: Decoder) throws {
        guard let c = try? decoder.container(keyedBy: CodingKeys.self) else { dvrs = []; return }
        let root = c.plexList(ChannelMapping.self, forKey: .rootMappings)
        dvrs = c.plexList(Dvr.self, forKey: .dvrs).map { dvr in
            var dvr = dvr
            if dvr.mappings.isEmpty { dvr.mappings = root }
            return dvr
        }
    }
}

/// `GET /{provider}/lineups/dvr/channels`: `Channel[]`, on some servers `Metadata[]`.
nonisolated struct PlexLiveChannelsDTO: Decodable, Sendable {
    let channels: [Channel]

    nonisolated struct Channel: Decodable, Sendable {
        /// What a DVR's `ChannelMapping.channelKey` and the tune route name the channel by.
        let key: String?
        /// What a guide airing's `channelIdentifier` names it by, when it differs from `key`.
        let identifier: String?
        let title: String?
        let number: String?
        let thumb: String?

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: PlexAnyKey.self)
            func first(_ names: String...) -> String? {
                for name in names {
                    if let value = c.lenientString(forKey: PlexAnyKey(name)), !value.isEmpty { return value }
                }
                return nil
            }
            key = first("key", "ratingKey", "identifier", "id", "channelIdentifier")
            identifier = first("identifier", "id", "channelIdentifier")
            title = first("title", "callSign")
            number = first("number", "channelNumber", "channelVcn", "vcn")
            thumb = first("thumb")
        }
    }

    enum CodingKeys: String, CodingKey { case channels = "Channel", metadata = "Metadata" }

    init(from decoder: Decoder) throws {
        guard let c = try? decoder.container(keyedBy: CodingKeys.self) else { channels = []; return }
        let listed = c.plexList(Channel.self, forKey: .channels)
        channels = listed.isEmpty ? c.plexList(Channel.self, forKey: .metadata) : listed
    }
}

/// The grid feature's answer: programs under `Metadata[]` and `Hub[].Metadata[]`, each `Media[]`
/// entry one airing.
nonisolated struct PlexLiveGridDTO: Decodable, Sendable {
    let programs: [Program]

    nonisolated struct Program: Decodable, Sendable {
        let key: String?
        let ratingKey: String?
        let guid: String?
        let title: String?
        let summary: String?
        let type: String?
        let year: Int?
        let grandparentTitle: String?
        let index: Int?
        let parentIndex: Int?
        let thumb: String?
        let grandparentThumb: String?
        let art: String?
        let live: Bool?
        /// The series rule that records this airing's show (`grandparentSubscriptionID`).
        let seriesRuleID: String?
        let genres: [String]
        let airings: [Airing]
        /// `Channel[0].id`, the airing's channel when the airing names none.
        let channelID: String?

        enum CodingKeys: String, CodingKey {
            case key, ratingKey, guid, title, summary, type, year, grandparentTitle, index, parentIndex
            case thumb, grandparentThumb, art, live, grandparentSubscriptionID
            case genres = "Genre", airings = "Media", channel = "Channel"
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            key = c.lenientString(forKey: .key)
            ratingKey = c.lenientString(forKey: .ratingKey)
            guid = c.lenientString(forKey: .guid)
            title = c.lenientString(forKey: .title)
            summary = c.lenientString(forKey: .summary)
            type = c.lenientString(forKey: .type)?.lowercased()
            year = c.lenientInt(forKey: .year)
            grandparentTitle = c.lenientString(forKey: .grandparentTitle)
            index = c.lenientInt(forKey: .index)
            parentIndex = c.lenientInt(forKey: .parentIndex)
            thumb = c.lenientString(forKey: .thumb)
            grandparentThumb = c.lenientString(forKey: .grandparentThumb)
            art = c.lenientString(forKey: .art)
            live = c.lenientBool(forKey: .live)
            seriesRuleID = c.lenientString(forKey: .grandparentSubscriptionID).flatMap { $0.isEmpty ? nil : $0 }
            genres = c.plexList(PlexTagDTO.self, forKey: .genres).compactMap(\.tag)
            airings = c.plexList(Airing.self, forKey: .airings)
            channelID = c.plexList(ChannelRef.self, forKey: .channel).first?.id
        }
    }

    nonisolated struct Airing: Decodable, Sendable {
        /// Epoch seconds.
        let beginsAt: Int?
        let endsAt: Int?
        let channelIdentifier: String?
        let channelCallSign: String?

        enum CodingKeys: String, CodingKey { case beginsAt, endsAt, channelIdentifier, channelCallSign }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            beginsAt = c.lenientInt(forKey: .beginsAt)
            endsAt = c.lenientInt(forKey: .endsAt)
            channelIdentifier = c.lenientString(forKey: .channelIdentifier)
            channelCallSign = c.lenientString(forKey: .channelCallSign)
        }
    }

    private nonisolated struct ChannelRef: Decodable, Sendable {
        let id: String?
        enum CodingKeys: String, CodingKey { case id }
        init(from decoder: Decoder) throws {
            id = (try? decoder.container(keyedBy: CodingKeys.self))?.lenientString(forKey: .id)
        }
    }

    private nonisolated struct Hub: Decodable, Sendable {
        let programs: [Program]
        enum CodingKeys: String, CodingKey { case programs = "Metadata" }
        init(from decoder: Decoder) throws {
            programs = (try? decoder.container(keyedBy: CodingKeys.self))?.plexList(Program.self, forKey: .programs) ?? []
        }
    }

    enum CodingKeys: String, CodingKey { case metadata = "Metadata", hubs = "Hub" }

    init(from decoder: Decoder) throws {
        guard let c = try? decoder.container(keyedBy: CodingKeys.self) else { programs = []; return }
        programs = c.plexList(Program.self, forKey: .metadata)
            + c.plexList(Hub.self, forKey: .hubs).flatMap(\.programs)
    }
}

/// `POST /livetv/dvrs/{dvr}/channels/{channel}/tune`. The tuned session sits in
/// `MediaSubscription[0].MediaGrabOperation[0].Metadata`, on some servers in the container's own
/// `Metadata`. A `status` other than 0 or 200 is a refusal with `message`.
nonisolated struct PlexTuneDTO: Decodable, Sendable {
    let status: Int?
    let message: String?
    let metadata: Metadata?

    nonisolated struct Metadata: Decodable, Sendable {
        /// The session path the transcoder plays (`path=`) and the heartbeat names (`key=`).
        let key: String?
        let ratingKey: String?
        let duration: Int?
        let videoCodec: String?
        let audioCodec: String?

        enum CodingKeys: String, CodingKey { case key, ratingKey, duration, media = "Media" }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            key = c.lenientString(forKey: .key)
            ratingKey = c.lenientString(forKey: .ratingKey)
            duration = c.lenientInt(forKey: .duration)
            let media = c.plexList(Media.self, forKey: .media).first
            videoCodec = media?.videoCodec
            audioCodec = media?.audioCodec
        }
    }

    private nonisolated struct Media: Decodable, Sendable {
        let videoCodec: String?
        let audioCodec: String?
        enum CodingKeys: String, CodingKey { case videoCodec, audioCodec }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            videoCodec = c.lenientString(forKey: .videoCodec)?.lowercased()
            audioCodec = c.lenientString(forKey: .audioCodec)?.lowercased()
        }
    }

    private nonisolated struct Subscription: Decodable, Sendable {
        let operations: [Operation]
        enum CodingKeys: String, CodingKey { case operations = "MediaGrabOperation" }
        init(from decoder: Decoder) throws {
            operations = (try? decoder.container(keyedBy: CodingKeys.self))?.plexList(Operation.self, forKey: .operations) ?? []
        }
    }

    private nonisolated struct Operation: Decodable, Sendable {
        let metadata: Metadata?
        enum CodingKeys: String, CodingKey { case metadata = "Metadata" }
        init(from decoder: Decoder) throws {
            metadata = (try? decoder.container(keyedBy: CodingKeys.self))?.plexList(Metadata.self, forKey: .metadata).first
        }
    }

    enum CodingKeys: String, CodingKey {
        case status, message, metadata = "Metadata", subscriptions = "MediaSubscription"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = c.lenientInt(forKey: .status)
        message = c.lenientString(forKey: .message)
        let grabbed = c.plexList(Subscription.self, forKey: .subscriptions).first?.operations.first?.metadata
        metadata = grabbed ?? c.plexList(Metadata.self, forKey: .metadata).first
    }

    /// The server's sentence when the tune failed, else nil.
    var refusal: String? {
        guard let status, status != 0, status != 200 else { return nil }
        return message ?? ""
    }
}

/// A recording rule (`MediaSubscription`), from `GET /media/subscriptions` and inside a template
/// (`GET /media/subscriptions/template`). A rule names its show (`Directory`, a series rule) or one
/// airing (`Video`), the section its recordings land in, and its settings.
nonisolated struct PlexSubscriptionDTO: Decodable, Sendable {
    /// Plex's metadata type: 2 a show (a series rule), 4 an episode, 1 a movie.
    static let seriesType = 2

    /// `key`; the provider-scoped routes name the same number `id`.
    let key: String?
    let type: Int?
    let targetSectionID: String?
    let targetLocationID: String?
    let title: String?
    /// The template's own query, already percent-encoded, which a create sends back as it came.
    let parameters: String?
    let subject: Subject?
    let settings: [Setting]
    let operations: [PlexGrabOperationDTO]

    var isSeries: Bool { type == Self.seriesType }

    nonisolated struct Subject: Decodable, Sendable {
        let title: String?
        let guid: String?
        let summary: String?

        enum CodingKeys: String, CodingKey { case title, guid, summary }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            title = c.lenientString(forKey: .title)
            guid = c.lenientString(forKey: .guid)
            summary = c.lenientString(forKey: .summary)
        }
    }

    nonisolated struct Setting: Decodable, Sendable {
        let id: String?
        /// `value`, else `default`, as text; nil when the template names neither.
        let value: String?

        enum CodingKeys: String, CodingKey { case id, value, defaultValue = "default" }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = c.lenientString(forKey: .id)
            value = c.lenientString(forKey: .value) ?? c.lenientString(forKey: .defaultValue)
        }
    }

    enum CodingKeys: String, CodingKey {
        case key, id, type, targetLibrarySectionID, targetSectionLocationID, title, parameters
        case directory = "Directory", video = "Video", settings = "Setting", operations = "MediaGrabOperation"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = c.lenientString(forKey: .key) ?? c.lenientString(forKey: .id)
        type = c.lenientInt(forKey: .type)
        targetSectionID = c.lenientString(forKey: .targetLibrarySectionID)
        targetLocationID = c.lenientString(forKey: .targetSectionLocationID)
        title = c.lenientString(forKey: .title)
        parameters = c.lenientString(forKey: .parameters)
        subject = c.plexList(Subject.self, forKey: .directory).first ?? c.plexList(Subject.self, forKey: .video).first
        settings = c.plexList(Setting.self, forKey: .settings)
        operations = c.plexList(PlexGrabOperationDTO.self, forKey: .operations)
    }
}

/// `GET /media/subscriptions`.
nonisolated struct PlexSubscriptionsDTO: Decodable, Sendable {
    let rules: [PlexSubscriptionDTO]

    enum CodingKeys: String, CodingKey { case rules = "MediaSubscription" }

    init(from decoder: Decoder) throws {
        rules = (try? decoder.container(keyedBy: CodingKeys.self))?.plexList(PlexSubscriptionDTO.self, forKey: .rules) ?? []
    }
}

/// `GET /media/subscriptions/template?guid=`: `SubscriptionTemplate[].MediaSubscription[]`, one entry
/// per way to record the airing (the airing alone, its whole show).
nonisolated struct PlexSubscriptionTemplateDTO: Decodable, Sendable {
    let rules: [PlexSubscriptionDTO]

    private nonisolated struct Template: Decodable, Sendable {
        let rules: [PlexSubscriptionDTO]
        enum CodingKeys: String, CodingKey { case rules = "MediaSubscription" }
        init(from decoder: Decoder) throws {
            rules = (try? decoder.container(keyedBy: CodingKeys.self))?.plexList(PlexSubscriptionDTO.self, forKey: .rules) ?? []
        }
    }

    enum CodingKeys: String, CodingKey { case templates = "SubscriptionTemplate" }

    init(from decoder: Decoder) throws {
        rules = ((try? decoder.container(keyedBy: CodingKeys.self))?.plexList(Template.self, forKey: .templates) ?? [])
            .flatMap(\.rules)
    }
}

/// One grab of a rule (`MediaGrabOperation`). A scheduled grab carries its airing under `Metadata`,
/// a running, finished or failed one under `Video` (Plezy's reading).
nonisolated struct PlexGrabOperationDTO: Decodable, Sendable {
    let id: String?
    let key: String?
    let subscriptionID: String?
    let status: String?
    let program: PlexLiveGridDTO.Program?

    enum CodingKeys: String, CodingKey {
        case id, key, mediaSubscriptionID, status, metadata = "Metadata", video = "Video"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lenientString(forKey: .id)
        key = c.lenientString(forKey: .key)
        subscriptionID = c.lenientString(forKey: .mediaSubscriptionID)
        status = c.lenientString(forKey: .status)?.lowercased()
        program = c.plexList(PlexLiveGridDTO.Program.self, forKey: .metadata).first
            ?? c.plexList(PlexLiveGridDTO.Program.self, forKey: .video).first
    }
}

/// `GET /media/subscriptions/scheduled`.
nonisolated struct PlexScheduledGrabsDTO: Decodable, Sendable {
    let operations: [PlexGrabOperationDTO]

    enum CodingKeys: String, CodingKey { case operations = "MediaGrabOperation" }

    init(from decoder: Decoder) throws {
        operations = (try? decoder.container(keyedBy: CodingKeys.self))?
            .plexList(PlexGrabOperationDTO.self, forKey: .operations) ?? []
    }
}
