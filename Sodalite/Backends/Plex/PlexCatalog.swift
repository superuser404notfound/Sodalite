import Foundation

/// The reads both services share, and what they learned about the server.
@MainActor
final class PlexCatalog {
    /// Most hits a search or a provider lookup reads.
    static let candidateLimit = 25

    let client: PlexClient
    /// The server's `machineIdentifier`, which every library id of it carries.
    let serverID: String
    /// Each library's kind from the last `library/sections` answer.
    var sectionTypes: [String: LibraryType] = [:]
    /// Each Home hub's `key`, by its identifier, from the last `/hubs` answer.
    var hubKeys: [String: String] = [:]
    /// What kind of item an id is, so a query under it knows its scope. An item's kind never changes.
    private var kinds: [String: MediaKind] = [:]

    init(client: PlexClient, serverID: String) {
        self.client = client
        self.serverID = serverID
    }

    func items(query: MediaQuery) async throws -> Page<MediaItem> {
        if let ids = query.ids, !ids.isEmpty {
            let path = "/library/metadata/" + ids.joined(separator: ",")
            let items = try await client.send(PlexRequest(path), as: PlexMediaContainerDTO.self).metadata.map { $0.toMediaItem() }
            return Page(items: items, total: items.count)
        }
        if let term = query.search, !term.isEmpty {
            return try await search(term: term, query: query)
        }
        // Another server's library holds nothing here.
        if PlexSectionID.isSection(query.parent), PlexSectionID.key(of: query.parent, serverID: serverID) == nil {
            return Page(items: [], total: 0)
        }
        let scope = try await scope(of: query)
        let encoded = PlexQueryEncoding.encode(query, scope: scope)
        PlexQueryEncoding.noteDropped(encoded.dropped)
        if encoded.unanswerable { return Page(items: [], total: 0) }
        if let bound = encoded.letterBound {
            // Only a section answers `firstCharacter`; without a count the rail does not jump.
            guard encoded.request.path.hasSuffix("/firstCharacter") else { throw BackendFeatureUnavailable() }
            let letters = try await client.send(encoded.request, as: PlexMediaContainerDTO.self).directories
            return Page(items: [], total: bound.count(in: letters))
        }
        let answer = try await client.send(encoded.request, as: PlexMediaContainerDTO.self)
        if encoded.countOnly { return Page(items: [], total: answer.totalSize ?? answer.size) }
        var page = answer.toPage()
        if let kinds = query.kinds, !kinds.isEmpty, scope == .library(sectionKey: nil) || isChildren(scope) {
            // The children routes take no `type`, so the kinds are narrowed here. An unpaged answer
            // is the whole list and counts what is left. A paged one can only take off what this page
            // dropped; later pages may drop more, and a grid ends on the short page either way.
            let before = page.items.count
            page.items = page.items.filter { kinds.contains($0.kind) }
            let removed = before - page.items.count
            if removed > 0 {
                page.total = answer.totalSize == nil ? page.items.count : max(0, (page.total ?? before) - removed)
            }
        }
        return page
    }

    private func isChildren(_ scope: PlexQueryScope) -> Bool {
        if case .children = scope { return true }
        if case .collection = scope { return true }
        return false
    }

    /// Plex's own search, narrowed to the asked kinds. Plex ranks inside one hub per kind, so the hubs
    /// are taken in turn: appended, an exact show would sit behind every loose movie.
    func search(term: String, query: MediaQuery) async throws -> Page<MediaItem> {
        let limit = query.page.limit ?? Self.candidateLimit
        let request = PlexQueryEncoding.searchRequest(term: term, limit: limit,
                                                      sectionKey: PlexSectionID.key(of: query.parent, serverID: serverID))
        let hubs = try await client.send(request, as: PlexMediaContainerDTO.self).hubs
        let wanted = Set(query.kinds ?? [.movie, .series, .episode])
        let ranked = hubs.filter { ["movie", "show", "episode"].contains($0.type ?? "") }
            .map { $0.metadata.map { $0.toMediaItem() }.filter { wanted.contains($0.kind) } }
        let items = (0..<(ranked.map(\.count).max() ?? 0)).flatMap { rank in
            ranked.compactMap { $0.indices.contains(rank) ? $0[rank] : nil }
        }
        return Page(items: items, total: items.count)
    }

    /// Where a query reads from. A section id carries its prefix; any other parent is an item, whose
    /// kind decides (one read the first time an id is seen).
    func scope(of query: MediaQuery) async throws -> PlexQueryScope {
        guard let parent = query.parent else { return .library(sectionKey: nil) }
        if let key = PlexSectionID.key(of: parent, serverID: serverID) { return .library(sectionKey: key) }
        let kind = try await kind(of: parent)
        let kinds = query.kinds ?? []
        switch kind {
        case .series:
            let wantsSeasons = !kinds.isEmpty && kinds.allSatisfy { $0 == .season }
            return query.recursive && !wantsSeasons ? .show(parent) : .children(parent)
        case .season:
            return .season(parent)
        case .boxSet:
            return .collection(parent)
        default:
            return .children(parent)
        }
    }

    func kind(of id: String) async throws -> MediaKind {
        if let known = kinds[id] { return known }
        let item = try await client.send(PlexRequest("/library/metadata/\(id)"), as: PlexMediaContainerDTO.self).metadata.first
        let kind = MediaKind(plex: item?.type)
        kinds[id] = kind
        return kind
    }

    func remember(_ items: [MediaItem]) {
        for item in items { kinds[item.id] = item.kind }
    }
}
