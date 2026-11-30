import Foundation

nonisolated struct NamedItemsResponse: Codable, Sendable {
    let items: [JellyfinNamedItemDTO]
    let totalRecordCount: Int

    enum CodingKeys: String, CodingKey {
        case items = "Items"
        case totalRecordCount = "TotalRecordCount"
    }
}

/// A genre or studio as Jellyfin and Emby send it. Kept apart from `NamedItem`, whose keys are the
/// app's own on disk (download snapshots, the filter cache).
nonisolated struct JellyfinNamedItemDTO: Codable, Sendable, Equatable {
    let id: String
    let name: String

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
    }

    /// Emby numbers the ids of its name/id pairs, see `StudioInfo`.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIDString(forKey: .id)
        name = try container.decode(String.self, forKey: .name)
    }

    var neutral: NamedItem { NamedItem(id: id, name: name) }
}
