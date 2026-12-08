import Foundation

/// The metadata editor on a Plex Media Server: one `PUT /library/metadata/{id}` for the fields,
/// `matches` and `match` for Identify, `refresh` for a fresh fetch. Only the server owner may write;
/// a Home user or a friend gets 403 on every route (measured), so only the owner's own profile is
/// given `canEditMetadata`.
@MainActor
final class PlexMetadataService: MetadataBackend {
    private let client: PlexClient
    /// Called with the item's id after every write, so the next detail read asks the server.
    var onWrite: ((String) -> Void)?

    init(client: PlexClient) {
        self.client = client
    }

    /// The profile token the editor was opened under, so Save writes as that profile or not at all.
    private var editorToken: (itemID: String, token: String)?

    func editableMetadata(userID: String, itemID: String) async throws -> EditableMetadata {
        let id = try ratingKey(itemID)
        guard let token = client.accessToken else { throw APIError.unauthorized(message: nil) }
        let answer = try await client.send(PlexRequest("/library/metadata/\(id)"), as: PlexMediaContainerDTO.self,
                                           profileToken: token)
        editorToken = (id, token)
        guard let item = answer.metadata.first else { throw APIError.httpError(statusCode: 404, data: nil) }
        let kind = MediaKind(plex: item.type)
        return EditableMetadata(itemID: id, kind: kind, draft: PlexMetadataMapping.draft(from: item),
                                fields: PlexMetadataMapping.fields(for: kind))
    }

    /// Plex keeps every field a write leaves out, so only the changed ones go, each with its lock.
    func saveMetadata(userID: String, itemID: String, from original: MetadataDraft, to edited: MetadataDraft) async throws {
        let id = try ratingKey(itemID)
        let query = PlexMetadataMapping.editQuery(edited, over: original)
        guard !query.isEmpty else { return }
        try await write(PlexMetadataMapping.editRequest(id: id, query: query), for: id)
    }

    var offersImageReplacement: Bool { false }
    var canClearYear: Bool { false }

    func canEdit(_ kind: MediaKind) -> Bool {
        !PlexMetadataMapping.fields(for: kind).isEmpty
    }

    func canIdentify(_ kind: MediaKind) -> Bool {
        kind == .movie || kind == .series
    }

    func identifyCandidates(itemID: String, kind: MediaKind, name: String, year: Int?) async throws -> [MetadataMatch] {
        let id = try ratingKey(itemID)
        let answer = try await client.send(PlexMetadataMapping.matchesRequest(id: id, kind: kind, title: name, year: year),
                                           as: PlexMatchesDTO.self)
        return PlexMetadataMapping.matches(from: answer.results)
    }

    /// The rating key survives a match (measured), so the page stays on the same id.
    func applyMatch(_ match: MetadataMatch, itemID: String, replacesImages: Bool) async throws -> String {
        let id = try ratingKey(itemID)
        let guid = match.providerIDs["plex"] ?? match.id
        try await write(PlexMetadataMapping.applyRequest(id: id, guid: guid, name: match.name, year: match.year), for: id)
        return id
    }

    func refreshMetadata(itemID: String, mode: MetadataRefreshMode) async throws {
        let id = try ratingKey(itemID)
        try await write(PlexMetadataMapping.refreshRequest(id: id, mode: mode), for: id)
    }

    /// Under the token the editor was opened with for this item, or else the one held now. A switch
    /// to another profile in between ends the write as cancelled instead of writing as that profile.
    private func write(_ request: PlexRequest, for id: String) async throws {
        let opened = editorToken.flatMap { $0.itemID == id ? $0.token : nil }
        guard let token = opened ?? client.accessToken else { throw APIError.unauthorized(message: nil) }
        defer { onWrite?(id) }
        _ = try await client.sendData(request, profileToken: token)
    }

    private func ratingKey(_ id: String) throws -> String {
        guard PlexMetadataMapping.isRatingKey(id) else { throw APIError.invalidURL }
        return id
    }
}
