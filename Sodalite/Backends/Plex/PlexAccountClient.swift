import Foundation

/// The code a viewer types at plex.tv/link.
nonisolated struct PlexSignInCode: Sendable, Equatable {
    let id: Int
    /// Four characters, shown large on screen.
    let code: String
    /// A QR image of the code, served by plex.tv.
    let qrURL: URL?
    let expiresAt: Date?
}

/// A plex.tv account token. `expiresAt` is nil for a legacy token, which does not expire.
nonisolated struct PlexAccountToken: Codable, Sendable, Equatable {
    /// The plex.tv user id, as plex.tv writes it (`910126640`).
    let accountID: String
    let token: String
    let expiresAt: Date?
}

nonisolated enum PlexSwitchResult: Sendable, Equatable {
    case switched(userToken: String)
    case wrongPIN
    case lockedOut(retryAfter: Duration?)
}

nonisolated enum PlexAccountError: Error, Equatable {
    /// plex.tv no longer takes this account's token or this install's key. Only a new sign-in helps.
    case ended
    /// The token expired (`498`). A refresh helps.
    case expired
    /// The sign-in code ran out before anyone entered it.
    case codeExpired
    /// plex.tv answered in a shape nothing here reads.
    case unexpectedAnswer
    /// The install's key was refused on a refresh (`422`). `refresh` handles it itself.
    case keyRefused
}

/// The wire form of a plex.tv call. Errors come back as data, because a status alone does not say
/// whether a 403 was a wrong PIN, and nothing is cached, because the token in a header scopes it.
private nonisolated struct PlexAccountEndpoint: APIEndpoint {
    let path: String
    let method: HTTPMethod
    let queryItems: [URLQueryItem]?
    let encodedBody: Data?
    var returnsErrorResponses: Bool { true }
    var bypassesResponseCache: Bool { true }
}

/// plex.tv, the account side of Plex: the install's device key, the code sign-in, the token
/// refresh, the server list and Home users. It talks to plex.tv only; no token it holds ever
/// goes to a Plex Media Server, which gets the `accessToken` from `servers` instead.
///
/// The sign-in is Plex's device-key flow, measured against plex.tv on 2026-12-07: the code is
/// created with the install's public key, plex.tv hands the token only to a poll signed with the
/// private key, and a refresh needs nothing but a fresh nonce and the key.
@MainActor
final class PlexAccountClient {
    static let baseURL = URL(string: "https://clients.plex.tv/api/v2/")!

    private let httpClient: HTTPClientProtocol
    let deviceID: String
    private let keyStore: any PlexDeviceKeyStore
    private let now: () -> Date
    private var loadedKey: PlexDeviceKey?

    /// Read once per client. Throws when the keychain cannot be read or written, so a sign-in
    /// fails instead of registering a key this install will not have next launch.
    private func deviceKey() throws -> PlexDeviceKey {
        if let loadedKey { return loadedKey }
        let key = try PlexDeviceKey.loadOrCreate(store: keyStore)
        loadedKey = key
        return key
    }

    init(
        httpClient: HTTPClientProtocol = HTTPClient(),
        deviceID: String = JellyfinClient.getOrCreateDeviceID(),
        keyStore: any PlexDeviceKeyStore,
        now: @escaping () -> Date = Date.init
    ) {
        self.httpClient = httpClient
        self.deviceID = deviceID
        self.keyStore = keyStore
        self.now = now
    }

    // MARK: Sign-in

    /// A new 4-character code for plex.tv/link. Without `strong` plex.tv gives the short code.
    func startSignIn() async throws -> PlexSignInCode {
        let body = try JSONEncoder().encode(["jwk": try deviceKey().jwk])
        let pin: PlexPinDTO = try await decode(send(.post, "pins", body: body))
        guard !pin.code.isEmpty else { throw PlexAccountError.unexpectedAnswer }
        return PlexSignInCode(id: pin.id, code: pin.code, qrURL: pin.qr, expiresAt: pin.expiresAt)
    }

    /// nil while nobody entered the code. Measured: a poll without `deviceJWT` gets a legacy token
    /// instead of a Plex JWT, so the poll is always signed.
    func pollSignIn(_ code: PlexSignInCode) async throws -> PlexAccountToken? {
        let deviceJWT = try PlexJWT.sign(claims: .init(clientIdentifier: deviceID, now: now()), key: try deviceKey())
        let data: Data
        do {
            data = try await send(.get, "pins/\(code.id)", query: [URLQueryItem(name: "deviceJWT", value: deviceJWT)])
        } catch APIError.httpError(let status, _) where status == 404 || status == 410 {
            throw PlexAccountError.codeExpired
        }
        let pin: PlexPinDTO = try await decode(data)
        guard let token = pin.authToken else { return nil }
        return try await accountToken(token, knownAccountID: nil)
    }

    // MARK: Refresh

    /// A new Plex JWT for the account. plex.tv gives one for any device JWT the registered key signs,
    /// also after the old token expired, so the old token is only needed when plex.tv does not know
    /// the key (`422`): then the key is registered with it once, and the exchange tried once more.
    func refresh(_ token: PlexAccountToken) async throws -> PlexAccountToken {
        do {
            return try await exchange(accountID: token.accountID)
        } catch PlexAccountError.keyRefused {
            do {
                try await registerDeviceKey(token: token.token)
                return try await exchange(accountID: token.accountID)
            } catch PlexAccountError.keyRefused, PlexAccountError.expired {
                throw PlexAccountError.ended
            }
        } catch PlexAccountError.expired {
            throw PlexAccountError.ended
        }
    }

    /// Tells plex.tv this install's public key, with a token of the account. Measured: plex.tv binds
    /// the key to the client identifier the token was issued to. A key it already has answers 422,
    /// which is what was asked for.
    func registerDeviceKey(token: String) async throws {
        let body = try JSONEncoder().encode(["jwk": try deviceKey().jwk])
        do {
            _ = try await send(.post, "auth/jwk", token: token, body: body)
        } catch APIError.httpError(let status, _) where status == 422 {
            return
        }
    }

    private func exchange(accountID: String) async throws -> PlexAccountToken {
        let nonce: PlexNonceDTO = try await decode(send(.get, "auth/nonce"))
        let jwt = try PlexJWT.sign(claims: .init(clientIdentifier: deviceID, now: now(), nonce: nonce.nonce), key: try deviceKey())
        let body = try JSONEncoder().encode(["jwt": jwt])
        let answer: PlexAuthTokenDTO
        do {
            answer = try await decode(send(.post, "auth/token", body: body))
        } catch APIError.httpError(let status, _) where status == 422 {
            throw PlexAccountError.keyRefused
        }
        return try await accountToken(answer.authToken, knownAccountID: accountID)
    }

    /// The account id and expiry come out of a Plex JWT. A token that is not one (legacy) has no
    /// expiry, and its account id is asked of `user` unless the caller knows it.
    private func accountToken(_ token: String, knownAccountID: String?) async throws -> PlexAccountToken {
        let claims = PlexJWT.claims(of: token)
        if let id = claims?.accountID ?? knownAccountID {
            return PlexAccountToken(accountID: id, token: token, expiresAt: claims?.expiresAt)
        }
        let user: PlexUserDTO = try await decode(send(.get, "user", token: token))
        guard let id = user.id else { throw PlexAccountError.unexpectedAnswer }
        return PlexAccountToken(accountID: id, token: token, expiresAt: claims?.expiresAt)
    }

    // MARK: Servers and Home

    /// Every server this token can reach, owned or shared, each with its own `accessToken`.
    func servers(token: String) async throws -> [PlexResource] {
        let query = ["includeHttps", "includeRelay", "includeIPv6"].map { URLQueryItem(name: $0, value: "1") }
        let list: PlexResourceListDTO = try await decode(send(.get, "resources", query: query, token: token))
        return list.resources.filter(\.isServer)
    }

    /// The account's own name (`GET user`), for an account `home/users` does not list.
    func accountName(token: String) async throws -> String? {
        let user: PlexUserDTO = try await decode(send(.get, "user", token: token))
        return user.name
    }

    func homeUsers(token: String) async throws -> [PlexHomeUser] {
        let home: PlexHomeUsersDTO = try await decode(send(.get, "home/users", token: token))
        return home.users
    }

    /// The Home user's own plex.tv token. A wrong PIN is an answer (measured: `403` with error code
    /// 1041), and so is a lockout (`429`); the lockout's code is not known, only its status.
    ///
    /// The switch goes out under its own client identifier. Measured 2027-01-02: a switch to the
    /// account's owner answers a legacy token, and plex.tv refuses that token for good (401, code 1001)
    /// when it was issued to an identifier that registered a device key, as this install's has. A
    /// managed user's token works either way. Another adult of the Home should behave like the owner,
    /// but that one is not measured. Issued to another identifier the token is taken, also in calls
    /// that carry this install's own.
    func switchUser(uuid: String, pin: String?, token: String) async throws -> PlexSwitchResult {
        let query = pin.map { [URLQueryItem(name: "pin", value: $0)] } ?? []
        let path = "home/users/\(uuid)/switch"
        let (data, response) = try await raw(.post, path, query: query, token: token, clientIdentifier: homeSwitchDeviceID)
        switch response.statusCode {
        case 403 where PlexErrorsDTO.codes(in: data).contains(Self.wrongPINCode):
            return .wrongPIN
        case 429:
            return .lockedOut(retryAfter: Self.retryAfter(response.value(forHTTPHeaderField: "Retry-After"), now: now()))
        default:
            let answer: PlexSwitchDTO = try await decode(Self.checked(data, response))
            guard let userToken = answer.authToken, !userToken.isEmpty else { throw PlexAccountError.unexpectedAnswer }
            return .switched(userToken: userToken)
        }
    }

    static let wrongPINCode = 1041

    private var homeSwitchDeviceID: String { deviceID + "-home" }

    /// `Retry-After` is either seconds or an HTTP date (RFC 9110). A date in the past reads as zero.
    static func retryAfter(_ value: String?, now: Date) -> Duration? {
        guard let text = value?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
        if let seconds = Int(text) { return .seconds(max(0, seconds)) }
        guard let date = try? Date(text, strategy: httpDate) else { return nil }
        return .seconds(max(0, Int(date.timeIntervalSince(now).rounded(.up))))
    }

    /// IMF-fixdate, `Mon, 30 Nov 2026 00:00:30 GMT`. One immutable strategy, not a formatter per
    /// call (the NET-203 rule).
    private static let httpDate = Date.ParseStrategy(
        format: "\(weekday: .abbreviated), \(day: .twoDigits) \(month: .abbreviated) \(year: .padded(4)) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits) GMT",
        locale: Locale(identifier: "en_US_POSIX"),
        timeZone: TimeZone(identifier: "GMT")!
    )

    // MARK: Sending

    private func send(_ method: HTTPMethod, _ path: String, query: [URLQueryItem] = [],
                      token: String? = nil, body: Data? = nil) async throws -> Data {
        let (data, response) = try await raw(method, path, query: query, token: token, body: body)
        return try Self.checked(data, response)
    }

    private func raw(_ method: HTTPMethod, _ path: String, query: [URLQueryItem] = [],
                     token: String? = nil, body: Data? = nil,
                     clientIdentifier: String? = nil) async throws -> (Data, HTTPURLResponse) {
        var headers = PlexClientHeaders.headers(deviceID: clientIdentifier ?? deviceID)
        headers["Accept"] = "application/json"
        if let token { headers["X-Plex-Token"] = token }
        let endpoint = PlexAccountEndpoint(
            path: path, method: method, queryItems: query.isEmpty ? nil : query, encodedBody: body
        )
        return try await httpClient.requestData(baseURL: Self.baseURL, endpoint: endpoint, headers: headers)
    }

    /// 401 is a token plex.tv no longer takes and 498 one that expired. 429 (rate limit) and a 5xx
    /// say nothing about the account, so they read as the transient error a dead link does.
    static func checked(_ data: Data, _ response: HTTPURLResponse) throws -> Data {
        switch response.statusCode {
        case 200...299: return data
        case 401: throw PlexAccountError.ended
        case 498: throw PlexAccountError.expired
        case 429, 500...599: throw APIError.serverUnreachable
        default: throw APIError.httpError(statusCode: response.statusCode, data: data)
        }
    }

    private func decode<T: Decodable & Sendable>(_ data: Data) async throws -> T {
        do {
            return try await HTTPClient.decodeValue(from: data, using: JSONDecoder())
        } catch {
            throw PlexAccountError.unexpectedAnswer
        }
    }
}
