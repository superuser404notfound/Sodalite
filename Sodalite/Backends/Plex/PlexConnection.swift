import Foundation

/// One way to reach a Plex server, as plex.tv's `resources` listed it, stored on the server record
/// (`JellyfinServer.plexConnections`). It holds no token, so it may travel through iCloud.
nonisolated struct PlexConnection: Codable, Sendable, Hashable {
    let uri: URL
    /// plex.tv says the device can reach it on the server's own network.
    let isLocal: Bool
    /// Plex's relay, about 2 Mbit/s.
    let isRelay: Bool
    let isIPv6: Bool
    /// The bare address and port behind `uri`, for the plain http twin of a local plex.direct
    /// connection (`PlexRoutePlanner`). Left out of the JSON while nil.
    let address: String?
    let port: Int?

    init(uri: URL, isLocal: Bool, isRelay: Bool, isIPv6: Bool, address: String? = nil, port: Int? = nil) {
        self.uri = uri
        self.isLocal = isLocal
        self.isRelay = isRelay
        self.isIPv6 = isIPv6
        self.address = address
        self.port = port
    }

    init(_ connection: PlexResource.Connection) {
        self.init(uri: connection.uri, isLocal: connection.local, isRelay: connection.relay, isIPv6: connection.ipv6,
                  address: connection.address, port: connection.port)
    }

    enum CodingKeys: String, CodingKey { case uri, local, relay, ipv6, address, port }

    /// Lenient: a newer build may add to the shape, and only the uri is needed.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        uri = try c.decode(URL.self, forKey: .uri)
        isLocal = c.lenient(Bool.self, forKey: .local) ?? false
        isRelay = c.lenient(Bool.self, forKey: .relay) ?? false
        isIPv6 = c.lenient(Bool.self, forKey: .ipv6) ?? false
        address = c.lenient(String.self, forKey: .address)
        port = c.lenient(Int.self, forKey: .port)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(uri, forKey: .uri)
        try c.encode(isLocal, forKey: .local)
        try c.encode(isRelay, forKey: .relay)
        try c.encode(isIPv6, forKey: .ipv6)
        try c.encodeIfPresent(address, forKey: .address)
        try c.encodeIfPresent(port, forKey: .port)
    }
}
