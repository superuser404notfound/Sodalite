import Foundation

// plex.tv answers (clients.plex.tv/api/v2). Recorded shapes are in SodaliteTests/Fixtures/Plex/
// (plex-pin-new, plex-resources-*, plex-home-users, plex-switch-*, plex-user). Every field is
// read leniently: plex.tv writes `owned` as true or 1, ids as numbers or strings.

/// `POST pins` and `GET pins/{id}`.
nonisolated struct PlexPinDTO: Decodable, Sendable {
    let id: Int
    let code: String
    let qr: URL?
    let expiresAt: Date?
    /// null until the code was entered at plex.tv/link.
    let authToken: String?

    enum CodingKeys: String, CodingKey { case id, code, qr, expiresAt, authToken }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let id = c.lenientInt(forKey: .id) else {
            throw DecodingError.keyNotFound(CodingKeys.id, .init(codingPath: c.codingPath, debugDescription: "pin without id"))
        }
        self.id = id
        code = c.lenientString(forKey: .code) ?? ""
        qr = c.lenientString(forKey: .qr).flatMap(URL.init(string:))
        expiresAt = c.lenientString(forKey: .expiresAt).flatMap(ISODateParser.parse)
        authToken = c.lenientString(forKey: .authToken).flatMap { $0.isEmpty ? nil : $0 }
    }
}

/// `GET user`: the id, for a token that does not name its account, and the account's name.
nonisolated struct PlexUserDTO: Decodable, Sendable {
    let id: String?
    let name: String?

    enum CodingKeys: String, CodingKey { case id, title, username, friendlyName }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lenientString(forKey: .id)
        name = [CodingKeys.title, .friendlyName, .username]
            .lazy.compactMap { c.lenientString(forKey: $0) }.first { !$0.isEmpty }
    }
}

/// One entry of `GET resources`: a server, a player or anything else signed in to the account.
nonisolated struct PlexResource: Decodable, Sendable, Equatable {
    let name: String
    /// The PMS `machineIdentifier`, which `/identity` answers.
    let clientIdentifier: String
    /// The token for this server and this plex.tv user. Each server gets only its own.
    let accessToken: String?
    let provides: [String]
    let owned: Bool?
    let ownerID: String?
    let home: Bool?
    /// The owner's name on a shared server.
    let sourceTitle: String?
    let product: String?
    let productVersion: String?
    let platform: String?
    let presence: Bool?
    let httpsRequired: Bool?
    let publicAddressMatches: Bool?
    let dnsRebindingProtection: Bool?
    let connections: [Connection]

    var isServer: Bool { provides.contains("server") }

    /// One way to reach the server. Task 3 turns these into stored `PlexConnection`s.
    nonisolated struct Connection: Decodable, Sendable, Equatable {
        /// `http` or `https` (the wire name is `protocol`).
        let scheme: String?
        let address: String?
        let port: Int?
        let uri: URL
        let local: Bool
        let relay: Bool
        let ipv6: Bool

        enum CodingKeys: String, CodingKey {
            case scheme = "protocol", address, port, uri, local, relay, ipv6 = "IPv6"
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            guard let uri = c.lenientString(forKey: .uri).flatMap(URL.init(string:)) else {
                throw DecodingError.keyNotFound(CodingKeys.uri, .init(codingPath: c.codingPath, debugDescription: "connection without uri"))
            }
            self.uri = uri
            scheme = c.lenientString(forKey: .scheme)
            address = c.lenientString(forKey: .address)
            port = c.lenientInt(forKey: .port)
            local = c.lenientBool(forKey: .local) ?? false
            relay = c.lenientBool(forKey: .relay) ?? false
            ipv6 = c.lenientBool(forKey: .ipv6) ?? false
        }
    }

    enum CodingKeys: String, CodingKey {
        case name, clientIdentifier, accessToken, provides, owned, ownerID = "ownerId", home, sourceTitle
        case product, productVersion, platform, presence, httpsRequired, publicAddressMatches
        case dnsRebindingProtection, connections
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let id = c.lenientString(forKey: .clientIdentifier), !id.isEmpty else {
            throw DecodingError.keyNotFound(CodingKeys.clientIdentifier, .init(codingPath: c.codingPath, debugDescription: "resource without clientIdentifier"))
        }
        clientIdentifier = id
        product = c.lenientString(forKey: .product)
        name = c.lenientString(forKey: .name).flatMap { $0.isEmpty ? nil : $0 } ?? product ?? id
        accessToken = c.lenientString(forKey: .accessToken).flatMap { $0.isEmpty ? nil : $0 }
        provides = (c.lenientString(forKey: .provides) ?? "")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
        owned = c.lenientBool(forKey: .owned)
        ownerID = c.lenientString(forKey: .ownerID)
        home = c.lenientBool(forKey: .home)
        sourceTitle = c.lenientString(forKey: .sourceTitle)
        productVersion = c.lenientString(forKey: .productVersion)
        platform = c.lenientString(forKey: .platform)
        presence = c.lenientBool(forKey: .presence)
        httpsRequired = c.lenientBool(forKey: .httpsRequired)
        publicAddressMatches = c.lenientBool(forKey: .publicAddressMatches)
        dnsRebindingProtection = c.lenientBool(forKey: .dnsRebindingProtection)
        connections = c.lossyList(Connection.self, forKey: .connections) ?? []
    }
}

/// A member of the account's Plex Home (`GET home/users`).
nonisolated struct PlexHomeUser: Decodable, Sendable, Equatable {
    /// The plex.tv user id.
    let id: String
    /// What `home/users/{uuid}/switch` takes.
    let uuid: String
    let title: String
    let thumb: URL?
    /// Has a Home PIN, so every switch to it asks for one.
    let `protected`: Bool
    /// A managed user: no plex.tv login of its own, its server access carries restrictions.
    let restricted: Bool
    let admin: Bool

    enum CodingKeys: String, CodingKey { case id, uuid, title, username, friendlyName, thumb, `protected`, restricted, admin }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let id = c.lenientString(forKey: .id) else {
            throw DecodingError.keyNotFound(CodingKeys.id, .init(codingPath: c.codingPath, debugDescription: "home user without id"))
        }
        guard let uuid = c.lenientString(forKey: .uuid) else {
            throw DecodingError.keyNotFound(CodingKeys.uuid, .init(codingPath: c.codingPath, debugDescription: "home user without uuid"))
        }
        self.id = id
        self.uuid = uuid
        title = [CodingKeys.title, .friendlyName, .username]
            .lazy.compactMap { c.lenientString(forKey: $0) }.first { !$0.isEmpty } ?? ""
        thumb = c.lenientString(forKey: .thumb).flatMap(URL.init(string:))
        `protected` = c.lenientBool(forKey: .protected) ?? false
        restricted = c.lenientBool(forKey: .restricted) ?? false
        admin = c.lenientBool(forKey: .admin) ?? false
    }
}

nonisolated struct PlexHomeUsersDTO: Decodable, Sendable {
    let users: [PlexHomeUser]

    enum CodingKeys: String, CodingKey { case users }

    init(from decoder: Decoder) throws {
        users = try decoder.container(keyedBy: CodingKeys.self).lossyList(PlexHomeUser.self, forKey: .users) ?? []
    }
}

/// `POST home/users/{uuid}/switch`: the user's own plex.tv token.
nonisolated struct PlexSwitchDTO: Decodable, Sendable {
    let authToken: String?

    enum CodingKeys: String, CodingKey { case authToken }

    init(from decoder: Decoder) throws {
        authToken = try decoder.container(keyedBy: CodingKeys.self).lenientString(forKey: .authToken)
    }
}

/// `{"nonce": "<uuid>"}` and `{"auth_token": "<Plex JWT>"}`.
nonisolated struct PlexNonceDTO: Decodable, Sendable {
    let nonce: String
}

nonisolated struct PlexAuthTokenDTO: Decodable, Sendable {
    let authToken: String

    enum CodingKeys: String, CodingKey { case authToken = "auth_token" }
}

/// plex.tv's error body: `{"errors":[{"code":1041,"message":"...","status":403}]}`.
nonisolated struct PlexErrorsDTO: Decodable, Sendable {
    let codes: [Int]

    enum CodingKeys: String, CodingKey { case errors }
    private struct Entry: Decodable {
        let code: Int?
        enum CodingKeys: String, CodingKey { case code }
        init(from decoder: Decoder) throws {
            code = try decoder.container(keyedBy: CodingKeys.self).lenientInt(forKey: .code)
        }
    }

    init(from decoder: Decoder) throws {
        let entries = try decoder.container(keyedBy: CodingKeys.self).lossyList(Entry.self, forKey: .errors) ?? []
        codes = entries.compactMap(\.code)
    }

    static func codes(in data: Data) -> [Int] {
        (try? JSONDecoder().decode(PlexErrorsDTO.self, from: data))?.codes ?? []
    }
}

/// `GET resources` is a bare array. An entry that does not read is dropped, never the list.
nonisolated struct PlexResourceListDTO: Decodable, Sendable {
    let resources: [PlexResource]

    init(from decoder: Decoder) throws {
        var list = try decoder.unkeyedContainer()
        var read: [PlexResource] = []
        while !list.isAtEnd {
            if let resource = try list.decode(LossyElement<PlexResource>.self).value { read.append(resource) }
        }
        resources = read
    }
}
