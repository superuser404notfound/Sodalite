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

    var neutral: NamedItem { NamedItem(id: id, name: name) }
}
