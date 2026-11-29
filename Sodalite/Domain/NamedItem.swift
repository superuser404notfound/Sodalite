import Foundation

nonisolated struct NamedItem: Codable, Sendable, Identifiable, Hashable {
    let id: String
    let name: String

    init(id: String, name: String) {
        self.id = id
        self.name = name
    }

    private enum CodingKeys: String, CodingKey {
        case id, name
    }

    /// A missing id reads as empty, the way a studio without one always mapped. A missing name fails
    /// the entry, which the lists that hold it leave out.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: container.lenient(String.self, forKey: .id) ?? "",
                  name: try container.decode(String.self, forKey: .name))
    }
}
