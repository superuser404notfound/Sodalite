import Foundation

nonisolated struct NamedItemsResponse: Codable, Sendable {
    let items: [NamedItem]
    let totalRecordCount: Int

    enum CodingKeys: String, CodingKey {
        case items = "Items"
        case totalRecordCount = "TotalRecordCount"
    }
}
