import Foundation

/// A Jellyfin server with up to two URL slots. `internalURL` is the home-LAN
/// address, `externalURL` the reverse-proxy/public one; at least one is set.
/// Custom Codable migrates legacy single-`url` blobs (keychain, CloudKit) by
/// classifying the host, and keeps emitting the legacy `url` key so older
/// builds can still decode synced records.
struct JellyfinServer: Codable, Sendable, Identifiable, Equatable, Hashable {
    let id: String
    let name: String
    let internalURL: URL?
    let externalURL: URL?
    let version: String?
    /// Jellyfin or Emby (Sodalite#51). A blob written before Emby support has no kind and decodes
    /// as Jellyfin, which every stored server was until then.
    let kind: ServerKind
    /// Which backend talks to it. Stored under `backend` only when it is not Jellyfin, so a Jellyfin
    /// or Emby record keeps the exact shape older builds read; absent reads as Jellyfin.
    let backend: BackendKind
    /// Plex only, nil everywhere else and left out of the JSON while nil, so a Jellyfin, Emby or
    /// Silo record keeps the bytes older builds wrote. Every way plex.tv listed to reach the server;
    /// `internalURL` / `externalURL` hold the last local and remote one that won a route pass.
    let plexConnections: [PlexConnection]?
    /// Plex only: whether the signed-in plex.tv account owns the server, and for a shared one the
    /// owner's name ("Shared by Anna").
    let owned: Bool?
    let sourceTitle: String?

    /// Primary URL for display and single-URL call sites; live routing goes
    /// through ServerRouteResolver instead.
    var url: URL { internalURL ?? externalURL! }

    /// Whether its two address slots are what routing reads, so editing them means something. A
    /// Plex record routes over plex.tv's connection list and only shows the last winners there.
    var hasEditableAddresses: Bool { backend != .plex }

    /// Whether `other` is this record apart from what the app writes into a record whose addresses
    /// are not the viewer's (`hasEditableAddresses` false): the two slots the route pass fills with
    /// its winners and the connection list plex.tv refreshes. Every other field, a new one included,
    /// still has to match. False for records whose addresses the viewer edits.
    func differsOnlyInAppWrittenRoutes(from other: JellyfinServer) -> Bool {
        guard !hasEditableAddresses, !other.hasEditableAddresses else { return self == other }
        return withoutAppWrittenRoutes == other.withoutAppWrittenRoutes
    }

    private var withoutAppWrittenRoutes: JellyfinServer {
        JellyfinServer(id: id, name: name, internalURL: Self.routePlaceholder, externalURL: nil, version: version,
                       kind: kind, backend: backend, plexConnections: nil, owned: owned, sourceTitle: sourceTitle)
    }

    private static let routePlaceholder = URL(string: "about:blank")!

    /// The owner of a server shared with the signed-in Plex account ("Shared by Anna").
    var sharedBy: String? {
        guard owned != true, let sourceTitle, !sourceTitle.isEmpty else { return nil }
        return sourceTitle
    }

    init(
        id: String, name: String, internalURL: URL?, externalURL: URL?, version: String? = nil,
        kind: ServerKind = .jellyfin, backend: BackendKind? = nil,
        plexConnections: [PlexConnection]? = nil, owned: Bool? = nil, sourceTitle: String? = nil
    ) {
        precondition(internalURL != nil || externalURL != nil, "server needs at least one URL")
        self.id = id
        self.name = name
        self.internalURL = internalURL
        self.externalURL = externalURL
        self.version = version
        self.kind = kind
        self.backend = backend ?? kind.backend
        self.plexConnections = plexConnections
        self.owned = owned
        self.sourceTitle = sourceTitle
    }

    /// A Plex server from plex.tv's `resources`. Nil for a server plex.tv lists without a single
    /// connection we would try, since a record needs an address. The slots start on the best local
    /// and the best remote candidate; the route pass moves them to whatever wins.
    init?(plexResource resource: PlexResource) {
        let connections = resource.connections.map(PlexConnection.init)
        let candidates = PlexRoutePlanner.candidates(connections)
        let local = candidates.first { PlexRoutePlanner.isLocal($0, in: connections) }
        let remote = candidates.first { !PlexRoutePlanner.isLocal($0, in: connections) }
        guard local != nil || remote != nil else { return nil }
        self.init(
            id: resource.clientIdentifier, name: resource.name, internalURL: local, externalURL: remote,
            version: resource.productVersion, kind: .jellyfin, backend: .plex,
            plexConnections: connections, owned: resource.owned, sourceTitle: resource.sourceTitle)
    }

    /// Legacy convenience: classifies the single address into the matching slot.
    init(id: String, name: String, url: URL, version: String? = nil, kind: ServerKind = .jellyfin,
         backend: BackendKind? = nil) {
        if ServerURLClassifier.isInternal(url) {
            self.init(id: id, name: name, internalURL: url, externalURL: nil, version: version, kind: kind, backend: backend)
        } else {
            self.init(id: id, name: name, internalURL: nil, externalURL: url, version: version, kind: kind, backend: backend)
        }
    }

    /// A copy with another kind and backend. A device keeps what it detected itself over an iCloud
    /// record's: a build from before Emby support writes no kind, and every build before this one no
    /// backend, and both read back as Jellyfin.
    func with(kind: ServerKind, backend: BackendKind? = nil) -> JellyfinServer {
        JellyfinServer(id: id, name: name, internalURL: internalURL, externalURL: externalURL, version: version,
                       kind: kind, backend: backend ?? self.backend,
                       plexConnections: plexConnections, owned: owned, sourceTitle: sourceTitle)
    }

    /// A copy with other URL slots, everything else kept.
    func with(internalURL: URL?, externalURL: URL?) -> JellyfinServer {
        JellyfinServer(id: id, name: name, internalURL: internalURL, externalURL: externalURL,
                       version: version, kind: kind, backend: backend,
                       plexConnections: plexConnections, owned: owned, sourceTitle: sourceTitle)
    }

    /// A copy whose slots hold the last local and remote connection that won; nil keeps a slot.
    func withPlexRoute(local: URL?, remote: URL?) -> JellyfinServer {
        with(internalURL: local ?? internalURL, externalURL: remote ?? externalURL)
    }

    /// A copy with a fresh connection list from plex.tv.
    func withPlexConnections(_ connections: [PlexConnection]?) -> JellyfinServer {
        JellyfinServer(id: id, name: name, internalURL: internalURL, externalURL: externalURL, version: version,
                       kind: kind, backend: backend,
                       plexConnections: connections, owned: owned, sourceTitle: sourceTitle)
    }

    func withPlexOwnership(owned: Bool?, sourceTitle: String?) -> JellyfinServer {
        JellyfinServer(id: id, name: name, internalURL: internalURL, externalURL: externalURL, version: version,
                       kind: kind, backend: backend,
                       plexConnections: plexConnections, owned: owned, sourceTitle: sourceTitle)
    }

    /// Whether the route pass has another way to the server than the one it is on: for Plex the
    /// distinct kinds of candidate (local, remote, relay), for the others both slots set.
    var hasAlternateRoute: Bool {
        if backend == .plex, let plexConnections, !plexConnections.isEmpty,
           !PlexRoutePlanner.candidates(plexConnections).isEmpty {
            return PlexRoutePlanner.routeClassCount(plexConnections) > 1
        }
        return internalURL != nil && externalURL != nil
    }

    /// Whether a Plex candidate reaches the server on its own network.
    func plexRoute(for url: URL) -> ServerRoute {
        if let plexConnections, !plexConnections.isEmpty, PlexRoutePlanner.candidates(plexConnections).contains(url) {
            return PlexRoutePlanner.isLocal(url, in: plexConnections) ? .internal : .external
        }
        return url == internalURL ? .internal : .external
    }

    /// The addresses the route pass tries, best first: the ranked connection list for Plex, and for
    /// a Plex record that lost its list (an older build re-saved it) the two slots.
    var routeCandidates: [URL] {
        if let plexConnections, !plexConnections.isEmpty {
            let ranked = PlexRoutePlanner.candidates(plexConnections)
            if !ranked.isEmpty { return ranked }
        }
        return [internalURL, externalURL].compactMap { $0 }
    }

    func url(for route: ServerRoute) -> URL? {
        switch route {
        case .internal: internalURL
        case .external: externalURL
        }
    }

    /// Synchronous best guess for first-frame client setup; the async resolver corrects it.
    func preferredURL(lastKnown: ServerRoute?) -> URL {
        if let lastKnown, let match = url(for: lastKnown) { return match }
        return url
    }

    enum CodingKeys: String, CodingKey {
        case id, name, url, internalURL, externalURL, version, kind, backend, plexConnections, owned, sourceTitle
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decode(String.self, forKey: .id)
        let name = try container.decode(String.self, forKey: .name)
        let version = try container.decodeIfPresent(String.self, forKey: .version)
        let internalURL = try container.decodeIfPresent(URL.self, forKey: .internalURL)
        let externalURL = try container.decodeIfPresent(URL.self, forKey: .externalURL)
        // An unknown value (a later kind synced from a newer build) falls back too.
        let kind = (try? container.decodeIfPresent(ServerKind.self, forKey: .kind)) ?? .jellyfin
        let backend = (try? container.decodeIfPresent(BackendKind.self, forKey: .backend)) ?? .jellyfin
        if internalURL != nil || externalURL != nil {
            self.init(id: id, name: name, internalURL: internalURL, externalURL: externalURL, version: version,
                      kind: kind, backend: backend)
        } else {
            let legacy = try container.decode(URL.self, forKey: .url)
            self.init(id: id, name: name, url: legacy, version: version, kind: kind, backend: backend)
        }
        // Read leniently: a connection this build cannot read drops itself, never the server list.
        let connections = container.lossyList(PlexConnection.self, forKey: .plexConnections)
        let owned = container.lenient(Bool.self, forKey: .owned)
        let sourceTitle = container.lenient(String.self, forKey: .sourceTitle)
        if connections != nil || owned != nil || sourceTitle != nil {
            self = JellyfinServer(
                id: self.id, name: self.name, internalURL: self.internalURL, externalURL: self.externalURL,
                version: self.version, kind: self.kind, backend: self.backend,
                plexConnections: connections, owned: owned, sourceTitle: sourceTitle)
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encodeIfPresent(internalURL, forKey: .internalURL)
        try container.encodeIfPresent(externalURL, forKey: .externalURL)
        try container.encode(url, forKey: .url)
        try container.encodeIfPresent(version, forKey: .version)
        try container.encode(kind, forKey: .kind)
        if backend != .jellyfin { try container.encode(backend, forKey: .backend) }
        try container.encodeIfPresent(plexConnections, forKey: .plexConnections)
        try container.encodeIfPresent(owned, forKey: .owned)
        try container.encodeIfPresent(sourceTitle, forKey: .sourceTitle)
    }
}

nonisolated struct JellyfinPublicServerInfo: Codable, Sendable {
    // The Jellyfin PublicSystemInfo schema marks Id/ServerName/Version nullable with no required
    // constraint; reverse-proxied, freshly-installed, or forked servers can omit them. Modeling
    // them non-optional rejected those valid servers and blocked discovery, so they are optional.
    let id: String?
    let serverName: String?
    let version: String?
    let productName: String?
    /// Only read for whether it is there: Emby sends it (often empty), Jellyfin does not.
    let remoteAddresses: [String]?
    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case serverName = "ServerName"
        case version = "Version"
        case productName = "ProductName"
        case remoteAddresses = "RemoteAddresses"
    }

    var kind: ServerKind {
        ServerKind.detect(productName: productName, version: version, hasRemoteAddresses: remoteAddresses != nil)
    }
}
