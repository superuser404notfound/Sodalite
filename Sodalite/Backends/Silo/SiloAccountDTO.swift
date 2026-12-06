import Foundation

// Silo's account, profile and sign-in answers as they arrive. `SiloClient.decoder` converts the
// snake_case keys, so the properties are camelCase. Everything a screen could live without is
// optional, so a field Silo drops or renames costs that field and not the sign-in.

/// `Account` from `POST auth/login`, `GET account/me` and a device approval.
nonisolated struct SiloAccountDTO: Decodable, Sendable, Equatable {
    let id: String
    let username: String?
    let role: String?
    let downloadAllowed: Bool?
    /// Assignable permissions such as `metadata_curation`. An admin lists only the ones assigned
    /// by hand, since the role grants every one of them.
    let permissions: [String]?
}

/// `TokenPair` with the account it belongs to. The refresh route answers the same pair without
/// `user`, which is `SiloTokens`.
nonisolated struct SiloTokenPairDTO: Decodable, Sendable {
    let accessToken: String
    let refreshToken: String
    let expiresIn: Int?
    let user: SiloAccountDTO?
}

/// One household profile of an account.
nonisolated struct SiloProfileDTO: Decodable, Sendable, Equatable {
    let id: String
    let name: String
    let hasPin: Bool?
    let isPrimary: Bool?
    let isChild: Bool?
    /// Where to fetch the avatar, relative to the server (`/avatars/presets/fox.png`). Absent or
    /// empty when the profile has none.
    let avatarUrl: String?
}

/// `GET profiles`.
nonisolated struct SiloProfileCollectionDTO: Decodable, Sendable {
    let items: [SiloProfileDTO]
}

/// `POST profiles/{id}/verify-pin`. A wrong PIN is `valid: false` with status 200.
nonisolated struct SiloPINVerificationDTO: Decodable, Sendable {
    let valid: Bool
    let profileToken: String?
    let expiresAt: Date?
}

/// `POST auth/device/start`. Measured `user_code` is `7818-4749`, already split.
nonisolated struct SiloDeviceStartDTO: Decodable, Sendable {
    let deviceCode: String
    let userCode: String
    let verificationUri: String?
    let verificationUriComplete: String?
    let expiresIn: Int?
    /// Seconds between polls.
    let interval: Int?
}

/// `POST auth/device/poll`. Pending answers carry `profile_id` and `profile_token` as empty
/// strings (measured), so both read as absent when empty.
nonisolated struct SiloDevicePollDTO: Decodable, Sendable {
    enum Status: String, Decodable, Sendable {
        case pending, approved, denied, consumed, canceled, expired, unknown

        init(from decoder: Decoder) throws {
            let raw = try decoder.singleValueContainer().decode(String.self)
            self = Status(rawValue: raw) ?? .unknown
        }
    }

    let status: Status
    /// Seconds until the next poll is welcome.
    let pollAfter: Int?
    let tokens: SiloTokenPairDTO?
    let profileId: String?
    let profileToken: String?

    var approvedProfileID: String? { profileId.flatMap { $0.isEmpty ? nil : $0 } }
    var approvedProfileToken: String? { profileToken.flatMap { $0.isEmpty ? nil : $0 } }
}

// Request bodies. `SiloClient.encoder` writes them in snake_case.

nonisolated struct SiloLoginBody: Encodable, Sendable {
    let username: String
    let password: String
}

nonisolated struct SiloDeviceStartBody: Encodable, Sendable {
    let deviceName: String
    let devicePlatform: String
}

nonisolated struct SiloDevicePollBody: Encodable, Sendable {
    let deviceCode: String
}

nonisolated struct SiloPINBody: Encodable, Sendable {
    let pin: String
}
