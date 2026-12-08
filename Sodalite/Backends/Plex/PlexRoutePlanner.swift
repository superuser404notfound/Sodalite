import Foundation

/// The order a Plex server's connections are tried in. The route pass probes them all at once and
/// takes the best one that answers (`ServerRouteResolver.resolve(candidates:)`), so this order is
/// the preference, not a sequence.
///
/// 1. Local `https` (`*.plex.direct`). Its certificate is issued to this server alone, so it proves
///    the server the way a public address does, and the route gate does not hold it.
/// 2. Its plain `http://<address>:<port>` twin, right after it. Many home routers refuse to resolve
///    `plex.direct` names to a private address (DNS rebinding protection), and plex.tv rarely lists
///    the http one. A twin is a LAN address, so it gets no token before `/identity` named this
///    server.
/// 3. Listed local `http`, only on a LAN address (same rule as the twin).
/// 4. Remote `https`.
/// 5. Relay.
///
/// Remote `http` is never a candidate: the token would cross the internet in the clear, and a public
/// address does not wait at the gate. For the same reason no twin is made for a remote or relay
/// connection, or for a "local" one whose address is public. IPv4 comes before IPv6 in each class.
nonisolated enum PlexRoutePlanner {
    static func candidates(_ connections: [PlexConnection]) -> [URL] {
        let ranked = connections.enumerated()
            .compactMap { offset, connection in rank(connection).map { (rank: $0, offset: offset, connection: connection) } }
            .sorted { ($0.rank, $0.connection.isIPv6 ? 1 : 0, $0.offset) < ($1.rank, $1.connection.isIPv6 ? 1 : 0, $1.offset) }
        var seen: Set<URL> = []
        var urls: [URL] = []
        func add(_ url: URL) {
            if seen.insert(url).inserted { urls.append(url) }
        }
        for entry in ranked {
            add(entry.connection.uri)
            if entry.rank == 0, let twin = httpTwin(of: entry.connection) { add(twin) }
        }
        return urls
    }

    /// How many different ways the candidates reach the server: on its network, remotely, through
    /// the relay. A plex.direct name and its own http twin are one way, so a server listed with
    /// only those has no alternate to fall back on.
    static func routeClassCount(_ connections: [PlexConnection]) -> Int {
        Set(candidates(connections).map { url -> Int in
            if isLocal(url, in: connections) { return 0 }
            return isRelay(url, in: connections) ? 2 : 1
        }).count
    }

    /// Whether `url` is one of the relay connections.
    static func isRelay(_ url: URL, in connections: [PlexConnection]) -> Bool {
        connections.contains { $0.isRelay && $0.uri == url }
    }

    /// Whether `url` reaches the server on its own network: a local connection or a twin of one.
    static func isLocal(_ url: URL, in connections: [PlexConnection]) -> Bool {
        connections.contains { $0.isLocal && !$0.isRelay && ($0.uri == url || httpTwin(of: $0) == url) }
    }

    private static func rank(_ connection: PlexConnection) -> Int? {
        let isTLS = connection.uri.scheme?.lowercased() == "https"
        switch (connection.isRelay, connection.isLocal, isTLS) {
        case (true, _, true): return 4
        case (true, _, false): return nil
        case (false, true, true): return 0
        // Plain http only on a LAN address, which waits at the gate for `/identity`. plex.tv also
        // flags global IPv6, CGNAT/Tailscale and public interfaces as local; those would get the
        // token in the clear without any proof.
        case (false, true, false): return RouteGate.needsProof(connection.uri) ? 2 : nil
        case (false, false, true): return 3
        case (false, false, false): return nil
        }
    }

    /// `http://<address>:<port>` for a local https connection on a LAN address, nil otherwise.
    private static func httpTwin(of connection: PlexConnection) -> URL? {
        guard connection.isLocal, !connection.isRelay, connection.uri.scheme?.lowercased() == "https",
              let address = connection.address, !address.isEmpty
        else { return nil }
        let port = connection.port ?? connection.uri.port ?? 32400
        let host = address.contains(":") ? "[\(address)]" : address
        guard let twin = URL(string: "http://\(host):\(port)"),
              // A public address would skip the identity proof, so it gets no twin.
              RouteGate.needsProof(twin)
        else { return nil }
        return twin
    }
}
