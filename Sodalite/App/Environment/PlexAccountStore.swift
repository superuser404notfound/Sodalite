import Foundation

/// One plex.tv account signed in on this device: its own token and the plex.tv side of its Home
/// users. Stored as JSON under `KeychainKeys.plexAccount(accountID:)`, never synced, never in the
/// Top Shelf mirror. The servers' own tokens live on the remembered profiles, not here.
nonisolated struct PlexAccountRecord: Codable, Sendable, Equatable {
    /// The bare plex.tv user id (`910126640`).
    let accountID: String
    /// The account's own name, for the Settings row.
    var name: String
    var token: PlexAccountToken
    var members: [Member]
    /// The servers this account's own `resources` list as `owned`, from the import and the
    /// ten-minute refresh. Device-local like the rest of the record, never in the server record or
    /// iCloud, whose merged `owned` is true when any account here owns the server. Absent in a
    /// record written before it, which then owns nothing until the next `resources` read.
    var ownedServerIDs: [String] = []

    /// A Plex Home user of the account (the account itself included).
    nonisolated struct Member: Codable, Sendable, Equatable {
        /// The plex.tv user id, which is also the profile id on every server.
        let id: String
        /// What plex.tv's switch takes.
        let uuid: String
        var name: String
        var isProtected: Bool
        /// The user's own plex.tv token from a switch. A legacy token without expiry, so it is
        /// stored as it came and never refreshed. Nil for the account itself and for a protected
        /// user nobody entered here yet.
        var userToken: String?
    }

    /// What a remembered profile of this account carries as `accountID`, so a Silo account id and a
    /// plex.tv one never meet.
    var profileAccountID: String { Self.profileAccountID(accountID) }

    static func profileAccountID(_ bareID: String) -> String { "plex:" + bareID }

    /// The bare plex.tv id of a remembered profile's account, nil for anything that is not Plex.
    static func bareAccountID(of profileAccountID: String?) -> String? {
        guard let profileAccountID, profileAccountID.hasPrefix("plex:") else { return nil }
        return String(profileAccountID.dropFirst("plex:".count))
    }

    func member(_ id: String) -> Member? { members.first { $0.id == id } }

    /// The plex.tv token that speaks for profile `id`: the account's own for the account, the
    /// switched token for a Home user once there is one.
    func plexToken(forProfile id: String) -> String? {
        id == accountID ? token.token : member(id)?.userToken
    }
}

nonisolated extension PlexAccountRecord {
    enum CodingKeys: String, CodingKey { case accountID, name, token, members, ownedServerIDs }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        accountID = try c.decode(String.self, forKey: .accountID)
        name = try c.decode(String.self, forKey: .name)
        token = try c.decode(PlexAccountToken.self, forKey: .token)
        members = try c.decode([Member].self, forKey: .members)
        ownedServerIDs = (try? c.decodeIfPresent([String].self, forKey: .ownedServerIDs)) ?? []
    }

    /// Whether this account's own `resources` said it owns `serverID`.
    func owns(_ serverID: String) -> Bool { ownedServerIDs.contains(serverID) }

    static func ownedServerIDs(in resources: [PlexResource]) -> [String] {
        resources.filter { $0.owned == true }.map(\.clientIdentifier)
    }
}

/// The plex.tv accounts in the keychain. Only `DependencyContainer` writes them.
nonisolated struct PlexAccountStore: Sendable {
    let keychain: KeychainServiceProtocol

    var accountIDs: [String] {
        guard let data = try? keychain.loadData(for: KeychainKeys.plexAccountIDs) else { return [] }
        return (try? JSONDecoder().decode([String].self, from: data)) ?? []
    }

    func all() -> [PlexAccountRecord] { accountIDs.compactMap(load) }

    func load(_ accountID: String) -> PlexAccountRecord? {
        guard let data = try? keychain.loadData(for: KeychainKeys.plexAccount(accountID: accountID)) else { return nil }
        return try? JSONDecoder().decode(PlexAccountRecord.self, from: data)
    }

    func save(_ record: PlexAccountRecord) throws {
        try keychain.save(try JSONEncoder().encode(record), for: KeychainKeys.plexAccount(accountID: record.accountID))
        var ids = accountIDs
        guard !ids.contains(record.accountID) else { return }
        ids.append(record.accountID)
        try keychain.save(try JSONEncoder().encode(ids), for: KeychainKeys.plexAccountIDs)
    }

    func remove(_ accountID: String) {
        try? keychain.delete(for: KeychainKeys.plexAccount(accountID: accountID))
        let ids = accountIDs.filter { $0 != accountID }
        if ids.isEmpty {
            try? keychain.delete(for: KeychainKeys.plexAccountIDs)
        } else if let data = try? JSONEncoder().encode(ids) {
            try? keychain.save(data, for: KeychainKeys.plexAccountIDs)
        }
    }
}
