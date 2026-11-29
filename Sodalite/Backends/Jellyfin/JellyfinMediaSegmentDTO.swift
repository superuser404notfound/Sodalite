import Foundation

// MARK: - Media Segments

/// `/MediaSegments/{itemId}` intro/outro/recap/commercial markers; native on Jellyfin 10.10+, intro-skipper plugin on 10.9.
struct MediaSegmentsResponse: Codable, Sendable {
    let items: [MediaSegment]
    let totalRecordCount: Int?

    enum CodingKeys: String, CodingKey {
        case items = "Items"
        case totalRecordCount = "TotalRecordCount"
    }
}

struct MediaSegment: Codable, Sendable, Identifiable {
    let id: String
    let itemId: String
    let type: SegmentType
    let startTicks: Int64
    let endTicks: Int64

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case itemId = "ItemId"
        case type = "Type"
        case startTicks = "StartTicks"
        case endTicks = "EndTicks"
    }
}

enum SegmentType: String, Codable, Sendable {
    case intro = "Intro"
    case outro = "Outro"
    case preview = "Preview"
    case recap = "Recap"
    case commercial = "Commercial"
    case unknown

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = SegmentType(rawValue: raw) ?? .unknown
    }
}
