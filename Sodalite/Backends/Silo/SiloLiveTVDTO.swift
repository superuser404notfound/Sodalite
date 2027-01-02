import Foundation

nonisolated struct SiloTVCapabilitiesDTO: Decodable, Sendable {
    let state: String?
    let allowed: Bool?
    let supportedModes: [String]?
    /// The server takes `direct` in a start and answers `release` on a stop.
    let liveDirect: Bool?
    /// The server takes HEVC and HDR in a start. An older one refuses the fields.
    let liveHevc: Bool?
    /// A session read takes `wait_seconds` and holds its answer until the channel is ready.
    let liveQuickStart: Bool?

    /// Silo's two switches and the profile's own right, in the order its docs name them.
    var offersLive: Bool {
        state == "available" && allowed == true && supportedModes?.contains("live") == true
    }
}

nonisolated struct SiloTVPageDTO: Decodable, Sendable {
    let hasMore: Bool?
    let nextCursor: String?
}

nonisolated struct SiloTVPositionDTO: Decodable, Sendable {
    let offset: Int?
    let total: Int?
}

nonisolated struct SiloTVChannelDTO: Decodable, Sendable {
    let id: String
    let name: String?
    let number: String?
    let logoUrl: String?
    let favorite: Bool?
}

nonisolated struct SiloTVChannelListDTO: Decodable, Sendable {
    let items: SiloList<SiloTVChannelDTO>
    let position: SiloTVPositionDTO?
}

nonisolated struct SiloTVProgramDTO: Decodable, Sendable {
    let id: String
    let channelId: String?
    let startAt: Date
    let endAt: Date
    let title: String?
    let subtitle: String?
    let seasonNumber: Int?
    let episodeNumber: Int?
    let categories: [String]?
    let isLive: Bool?
    let kind: String?
    /// `none` for a stretch the guide says nothing about. Its title is the channel's name.
    let listing: String?
    let year: Int?
    let imageUrl: String?
    let description: String?
}

nonisolated struct SiloTVGuideDTO: Decodable, Sendable {
    nonisolated struct Row: Decodable, Sendable {
        let channel: SiloTVChannelDTO
        let cells: SiloList<Cell>
    }

    nonisolated struct Cell: Decodable, Sendable {
        let program: SiloTVProgramDTO?
        let block: Block?
    }

    /// A run of programs under five minutes, which Silo shows as one without naming any of them.
    nonisolated struct Block: Decodable, Sendable {
        let startAt: Date
        let endAt: Date
    }

    let items: SiloList<Row>
    let page: SiloTVPageDTO?
    /// Earlier than asked when one channel alone passed a size limit.
    let end: Date?
}

nonisolated struct SiloTVOnNowDTO: Decodable, Sendable {
    nonisolated struct Item: Decodable, Sendable {
        let channel: SiloTVChannelDTO
        let now: Slot?
        let upcoming: SiloList<Slot>?
    }

    nonisolated struct Slot: Decodable, Sendable {
        let program: SiloTVProgramDTO
    }

    let items: SiloList<Item>
    let page: SiloTVPageDTO?
}

nonisolated struct SiloTVSessionDTO: Decodable, Sendable {
    nonisolated struct Refusal: Decodable, Sendable {
        let type: String?
        let code: String?
    }

    nonisolated struct Playback: Decodable, Sendable {
        nonisolated struct Stream: Decodable, Sendable {
            let videoCodec: String?
            let audioCodec: String?
        }

        nonisolated struct Plan: Decodable, Sendable {
            let action: String?
            let codec: String?
        }

        nonisolated struct Reason: Decodable, Sendable {
            let code: String?
        }

        let method: String?
        let source: Stream?
        let video: Plan?
        let audio: Plan?
        let reasons: SiloList<Reason>?
    }

    let id: String
    let state: String?
    let delivery: String?
    /// Both are relative and carry the session's grant in the path: whoever has one can watch.
    let masterUrl: String?
    let streamUrl: String?
    let heartbeatIntervalSeconds: Int?
    /// How far this profile may rewind. 0 for a child profile.
    let timeshiftWindowSeconds: Int?
    let endReason: String?
    let refusal: Refusal?
    let playback: Playback?
}

nonisolated struct SiloTVStartBody: Encodable, Sendable {
    let installationId: String
    let playerInstanceId: String
    let attemptId: String
    let clientCapabilities: Capabilities

    nonisolated struct Capabilities: Encodable, Sendable {
        var videoCodecs: [String]?
        var dynamicRanges: [String]?
        var maxWidth: Int?
        var maxHeight: Int?
        var direct: Direct?
    }

    nonisolated struct Direct: Encodable, Sendable {
        let videoCodecs = ["h264", "hevc", "mpeg2video"]
        let audioCodecs = ["aac", "aac_latm", "ac3", "eac3", "mp2"]
        let dynamicRanges = ["hdr10", "hlg"]
        let interlaced = true
    }
}

nonisolated struct SiloTVHeartbeatBody: Encodable, Sendable {
    let isPaused: Bool
}
