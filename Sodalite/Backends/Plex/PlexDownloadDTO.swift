import Foundation

// The shapes of a Plex Media Server's download queue (`/downloadQueue`), measured on PMS 1.43.6.
// Read leniently, like every Plex answer.

/// `POST /downloadQueue`: the one queue of this client id and user, the same on every call.
nonisolated struct PlexDownloadQueueDTO: Decodable, Sendable {
    let queueID: Int?

    private struct Queue: Decodable {
        let id: Int?
        enum CodingKeys: String, CodingKey { case id }
        init(from decoder: Decoder) throws {
            id = try decoder.container(keyedBy: CodingKeys.self).lenientInt(forKey: .id)
        }
    }

    enum CodingKeys: String, CodingKey { case queues = "DownloadQueue" }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        queueID = c.plexList(Queue.self, forKey: .queues).first?.id
    }
}

/// `POST /downloadQueue/{q}/add`: the item the server queued.
nonisolated struct PlexAddedQueueItemsDTO: Decodable, Sendable {
    let itemIDs: [Int]

    private struct Added: Decodable {
        let id: Int?
        enum CodingKeys: String, CodingKey { case id }
        init(from decoder: Decoder) throws {
            id = try decoder.container(keyedBy: CodingKeys.self).lenientInt(forKey: .id)
        }
    }

    enum CodingKeys: String, CodingKey { case added = "AddedQueueItems" }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        itemIDs = c.plexList(Added.self, forKey: .added).compactMap(\.id)
    }
}

/// One queued item. Only its `status` says whether the file is ready; the queue's own status stayed
/// `deciding` while every item was `available` (measured).
nonisolated struct PlexDownloadQueueItemDTO: Decodable, Sendable {
    let id: Int?
    let key: String?
    let status: String?
    let error: String?
    /// The server's sentences for the decision, general first.
    let decisionTexts: [String]

    private struct DecisionResult: Decodable {
        let texts: [String]
        enum CodingKeys: String, CodingKey { case generalDecisionText, directPlayDecisionText, transcodeDecisionText }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            texts = [c.lenientString(forKey: .generalDecisionText), c.lenientString(forKey: .directPlayDecisionText),
                     c.lenientString(forKey: .transcodeDecisionText)].compactMap { $0 }.filter { !$0.isEmpty }
        }
    }

    enum CodingKeys: String, CodingKey {
        case id, key, status, error
        case decisionResult = "DecisionResult"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lenientInt(forKey: .id)
        key = c.lenientString(forKey: .key)
        status = c.lenientString(forKey: .status)?.lowercased()
        error = c.lenientString(forKey: .error)
        decisionTexts = (try? c.decodeIfPresent(DecisionResult.self, forKey: .decisionResult))?.texts ?? []
    }

    /// `deciding`, `waiting` and `processing` are on their way. `expired` (never seen on the test
    /// server) is read as failed, like `error`.
    var downloadStatus: ServerDownloadStatus {
        switch status {
        case "deciding", "waiting", "processing": .preparing
        case "available": .ready
        case "error", "expired": .failed
        default: .unknown
        }
    }
}

/// `GET /downloadQueue/{q}/items` and `GET /downloadQueue/{q}/items/{id}`, both a list.
nonisolated struct PlexDownloadQueueItemsDTO: Decodable, Sendable {
    let items: [PlexDownloadQueueItemDTO]

    enum CodingKeys: String, CodingKey { case items = "DownloadQueueItem" }

    init(from decoder: Decoder) throws {
        items = try decoder.container(keyedBy: CodingKeys.self).plexList(PlexDownloadQueueItemDTO.self, forKey: .items)
    }
}

/// `GET /` on the server. `allowSync` is false for a friend or Home user whose share has downloads
/// off; the item's own flag says true for them too (measured), so only this one counts.
nonisolated struct PlexServerRootDTO: Decodable, Sendable {
    let allowSync: Bool?

    enum CodingKeys: String, CodingKey { case allowSync }

    init(from decoder: Decoder) throws {
        allowSync = try decoder.container(keyedBy: CodingKeys.self).lenientBool(forKey: .allowSync)
    }
}

/// `GET /downloadQueue/{q}/item/{id}/decision`: the item as the server will write the file, with the
/// part's decision (`directplay` or `transcode`) and each stream's (`ignore` stays out of the file).
nonisolated struct PlexDownloadDecisionDTO: Decodable, Sendable {
    let metadata: PlexMetadataDTO?
    let partDecision: String?
    /// Stream id to the stream's decision, for the decided part.
    let streamDecisions: [Int: String]
    private let mediaIndex: Int

    private struct DecidedMetadata: Decodable {
        let media: [DecidedMedia]
        enum CodingKeys: String, CodingKey { case media = "Media" }
        init(from decoder: Decoder) throws {
            media = try decoder.container(keyedBy: CodingKeys.self).plexList(DecidedMedia.self, forKey: .media)
        }
    }

    private struct DecidedMedia: Decodable {
        let selected: Bool?
        let parts: [DecidedPart]
        enum CodingKeys: String, CodingKey { case selected, parts = "Part" }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            selected = c.lenientBool(forKey: .selected)
            parts = c.plexList(DecidedPart.self, forKey: .parts)
        }
    }

    private struct DecidedPart: Decodable {
        let decision: String?
        let streams: [DecidedStream]
        enum CodingKeys: String, CodingKey { case decision, streams = "Stream" }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            decision = c.lenientString(forKey: .decision)?.lowercased()
            streams = c.plexList(DecidedStream.self, forKey: .streams)
        }
    }

    private struct DecidedStream: Decodable {
        let id: Int?
        let decision: String?
        enum CodingKeys: String, CodingKey { case id, decision }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = c.lenientInt(forKey: .id)
            decision = c.lenientString(forKey: .decision)?.lowercased()
        }
    }

    enum CodingKeys: String, CodingKey { case metadata = "Metadata" }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        metadata = c.plexList(PlexMetadataDTO.self, forKey: .metadata).first
        let media = c.plexList(DecidedMetadata.self, forKey: .metadata).first?.media ?? []
        mediaIndex = media.firstIndex { $0.selected == true } ?? 0
        let part = media.indices.contains(mediaIndex) ? media[mediaIndex].parts.first : nil
        partDecision = part?.decision
        var decisions: [Int: String] = [:]
        for stream in part?.streams ?? [] {
            if let id = stream.id, let decision = stream.decision { decisions[id] = decision }
        }
        streamDecisions = decisions
    }

    /// The decided media: the selected one, else the first.
    var media: PlexMediaDTO? {
        guard let all = metadata?.media, all.indices.contains(mediaIndex) else { return nil }
        return all[mediaIndex]
    }
}
