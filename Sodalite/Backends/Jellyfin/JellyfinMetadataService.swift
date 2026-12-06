import Foundation

/// The metadata editor on Jellyfin and Emby. Both servers take the same four routes, so there is
/// no Emby branch.
@MainActor
final class JellyfinMetadataService: MetadataBackend {
    private let client: JellyfinClient

    init(client: JellyfinClient) {
        self.client = client
    }

    func editableMetadata(userID: String, itemID: String) async throws -> EditableMetadata {
        let item = try await fullItem(userID: userID, itemID: itemID)
        let kind = item["Type"]?.stringValue.flatMap(ItemType.init(rawValue:)).map { MediaKind($0) } ?? .unknown
        return EditableMetadata(
            itemID: itemID,
            kind: kind,
            draft: JellyfinMetadataMapping.draft(from: item),
            fields: JellyfinMetadataMapping.fields(for: kind)
        )
    }

    /// Reads the item again right before the write, so a change made elsewhere since the editor
    /// opened (a refresh, the web editor) survives in every field this edit leaves alone.
    func saveMetadata(userID: String, itemID: String, from original: MetadataDraft, to edited: MetadataDraft) async throws {
        guard !edited.changedFields(from: original).isEmpty else { return }
        let item = try await fullItem(userID: userID, itemID: itemID)
        let updated = JellyfinMetadataMapping.applying(edited, over: original, to: item)
        try await client.request(endpoint: JellyfinMetadataEndpoint.update(itemID: itemID, payload: .object(updated)))
    }

    var offersImageReplacement: Bool { true }
    var canClearYear: Bool { true }

    func canEdit(_ kind: MediaKind) -> Bool {
        [.movie, .series, .season, .episode, .video, .boxSet].contains(kind)
    }

    func canIdentify(_ kind: MediaKind) -> Bool {
        JellyfinMetadataMapping.searchType(for: kind) != nil
    }

    func identifyCandidates(itemID: String, kind: MediaKind, name: String, year: Int?) async throws -> [MetadataMatch] {
        guard let type = JellyfinMetadataMapping.searchType(for: kind) else { return [] }
        let results = try await client.request(
            endpoint: JellyfinMetadataEndpoint.remoteSearch(
                type: type, payload: JellyfinMetadataMapping.searchPayload(itemID: itemID, name: name, year: year)),
            responseType: [JSONValue].self
        )
        return JellyfinMetadataMapping.matches(from: results)
    }

    func applyMatch(_ match: MetadataMatch, itemID: String, replacesImages: Bool) async throws -> String {
        try await client.request(endpoint: JellyfinMetadataEndpoint.applyMatch(
            itemID: itemID, replaceAllImages: replacesImages, payload: JellyfinMetadataMapping.applyPayload(match)))
        return itemID
    }

    func refreshMetadata(itemID: String, mode: MetadataRefreshMode) async throws {
        try await client.request(endpoint: JellyfinMetadataEndpoint.refresh(
            itemID: itemID, replaceAllMetadata: mode == .replaceAll))
    }

    private func fullItem(userID: String, itemID: String) async throws -> [String: JSONValue] {
        let value = try await client.request(
            endpoint: JellyfinMetadataEndpoint.item(userID: userID, itemID: itemID), responseType: JSONValue.self)
        guard let object = value.objectValue else { throw APIError.decodingError(MetadataReadError.notAnItem) }
        return object
    }
}

/// The server answered the item read with something other than an item.
nonisolated enum MetadataReadError: LocalizedError {
    case notAnItem

    var errorDescription: String? {
        String(localized: "error.unexpected", defaultValue: "Something went wrong. Please try again.")
    }
}
