import Foundation

/// The token pair Silo answers a login, a device sign-in and a refresh with.
nonisolated struct SiloTokens: Decodable, Sendable, Equatable {
    let accessToken: String
    let refreshToken: String
    /// Seconds. Measured 28800 (8 h) on a default server.
    let expiresIn: Int
}

/// A profile's headers, `X-Profile-Id` and, for a PIN profile, `X-Profile-Token`.
nonisolated struct SiloProfileBinding: Sendable, Equatable {
    let id: String
    let token: String?
}

/// One call to Silo's `/api/v2`.
nonisolated struct SiloRequest: Sendable {
    /// Which credentials go with it. `.public` sends none, `.account` the bearer, `.profile` the
    /// bearer plus `X-Profile-Id` and, for a PIN profile, `X-Profile-Token`.
    enum Scope: Sendable {
        case `public`
        case account
        case profile
    }

    var method: HTTPMethod
    /// Relative to `/api/v2`, without a leading slash: `catalog`, `auth/refresh`.
    var path: String
    /// Silo reads an array as the same key repeated (`genre=a&genre=b`), see `repeated(_:_:)`.
    /// Send only what the OpenAPI declares for the route: an unknown parameter is a 422.
    var query: [URLQueryItem]
    /// Encoded with snake_case keys.
    var body: (any Encodable & Sendable)?
    var scope: Scope
    var timeout: TimeInterval?
    /// The profile a `.profile` request goes out as, when it is not the client's current one. A
    /// playback report belongs to the profile its session started under (the LTM-201 rule), and one
    /// account token serves every profile, so the headers are what binds it.
    var profile: SiloProfileBinding?
    /// A 503 comes back as the `SiloProblem` the server sent instead of the dead-link error. A live
    /// channel's start says in it why the channel does not open.
    var keepsUnavailableProblem = false
    /// Request headers beyond the device and credential ones (`If-Match`).
    var headers: [String: String] = [:]

    init(
        _ path: String,
        query: [URLQueryItem] = [],
        scope: Scope,
        timeout: TimeInterval? = nil
    ) {
        self.init(.get, path, query: query, scope: scope, timeout: timeout)
    }

    init(
        _ method: HTTPMethod,
        _ path: String,
        query: [URLQueryItem] = [],
        body: (any Encodable & Sendable)? = nil,
        scope: Scope,
        timeout: TimeInterval? = nil
    ) {
        self.method = method
        self.path = path
        self.query = query
        self.body = body
        self.scope = scope
        self.timeout = timeout
    }

    static func repeated(_ name: String, _ values: [String]) -> [URLQueryItem] {
        values.map { URLQueryItem(name: name, value: $0) }
    }
}

/// The wire form of a `SiloRequest`. Error answers come back as data so the client can read the
/// problem document, a 401's included.
private nonisolated struct SiloEndpoint: APIEndpoint {
    let path: String
    let method: HTTPMethod
    let queryItems: [URLQueryItem]?
    let encodedBody: Data?
    let timeoutInterval: TimeInterval?
    var returnsErrorResponses: Bool { true }
    /// One account token serves every profile and the profile rides in a header, so a cached
    /// answer of one profile would answer for the next (final review F5).
    var bypassesResponseCache: Bool { true }
}

/// Sends every Silo request: the device headers, the credentials its scope asks for, the route
/// gate, and one shared token refresh when a 401 says the access token is stale.
///
/// Response DTOs decode with `.convertFromSnakeCase`, so they name their properties in camelCase
/// and need no `CodingKeys` for it (a snake_case `CodingKeys` value would no longer match). Dates
/// go through `ISODateParser`.
@MainActor
final class SiloClient: BackendConnection {
    let httpClient: HTTPClientProtocol
    /// The per-install id the Jellyfin header carries too.
    let deviceID: String

    var baseURL: URL? {
        // The route probe writes the address it settled on, often the one already set. That is no
        // new session, and a refresh in flight must not be dropped for it.
        didSet { if baseURL != oldValue { identityMoved(addressOnly: true) } }
    }
    var accessToken: String? {
        didSet {
            if let accessToken { onAccessTokenSet?(accessToken) }
            identityMoved()
        }
    }
    var refreshToken: String? {
        didSet {
            if let refreshToken { onAccessTokenSet?(refreshToken) }
            identityMoved()
        }
    }
    var profileID: String? {
        didSet { identityMoved() }
    }
    /// Only a PIN profile has one; `X-Profile-Token` is sent only while it is set.
    var profileToken: String? {
        didSet {
            if let profileToken { onAccessTokenSet?(profileToken) }
            identityMoved()
        }
    }

    /// The profile requests go out as right now.
    var profileBinding: SiloProfileBinding? {
        profileID.map { SiloProfileBinding(id: $0, token: profileToken) }
    }

    /// Moves whenever anything but the refresh itself writes the address, a token or the profile.
    /// A refresh or a retry that started under an older value belongs to that session, and a sign
    /// out, an account switch or a profile switch in between must not receive its result (the
    /// LTM-201 rule: a late write belongs to the session it started under).
    private(set) var identityEpoch: UInt64 = 0
    private var isApplyingRefresh = false

    /// Like `identityEpoch`, but a new address of the same server does not move it.
    private(set) var accountEpoch: UInt64 = 0

    private func identityMoved(addressOnly: Bool = false) {
        guard !isApplyingRefresh else { return }
        identityEpoch &+= 1
        if !addressOnly { accountEpoch &+= 1 }
    }

    /// Thrown inside the client when a refresh answered for a session that is no longer this one.
    /// Always caught in `perform`, so it never reaches a screen.
    private struct IdentityMoved: LocalizedError {}
    /// Hands every token this client receives to the log redactors: access, refresh and profile.
    var onAccessTokenSet: ((String) -> Void)?
    var routeGate: RouteGate?
    /// Called after every successful refresh, so the container can write the new pair to the
    /// keychain and the session mirror.
    var onTokensRefreshed: ((SiloTokens) -> Void)?
    var onAccountTokensRefreshed: ((RefreshedAccountTokens) -> Void)?
    /// The refresh route itself answered 401. Fires once per such answer; concurrent requests that
    /// joined the same refresh share it.
    var onAccountSessionEnded: (() -> Void)?

    private let refresher = SiloTokenRefresher()
    /// Set on a report snapshot only: the account token its live client holds now, while that is
    /// still the session the snapshot was taken from.
    private var currentAccountToken: (@MainActor () -> String?)?

    init(httpClient: HTTPClientProtocol = HTTPClient(), deviceID: String = JellyfinClient.getOrCreateDeviceID()) {
        self.httpClient = httpClient
        self.deviceID = deviceID
    }

    // MARK: BackendConnection

    var verifiedBaseURL: URL? {
        guard let baseURL, routeGate?.allows(baseURL) ?? true else { return nil }
        return baseURL
    }

    var verifiedAccessToken: String? {
        guard let baseURL, routeGate?.allows(baseURL) ?? true else { return nil }
        return accessToken
    }

    func admittedBaseURL() async throws -> URL {
        if let routeGate {
            return try await routeGate.admit { self.baseURL }
        }
        guard let baseURL else { throw APIError.invalidURL }
        return baseURL
    }

    /// Nothing on the record changes how Silo is spoken to.
    func adopt(_ server: JellyfinServer) {}

    func adoptAccount(_ credentials: AccountCredentials) {
        profileID = credentials.profileID
        profileToken = credentials.profileToken
        refreshToken = credentials.refreshToken
    }

    /// A client for reports that keeps this session's address, account token and profile, so a
    /// report that goes out after a server or profile switch still lands in the session it started
    /// under (the LTM-201 rule, as `snapshotPlaybackService` does for Jellyfin). Silo refreshes one
    /// account token in place, so while only a refresh moved this client the snapshot sends the
    /// renewed token. It holds no refresh token: two clients renewing one pair would spend it twice.
    func reportSnapshot() -> SiloClient {
        let snapshot = SiloClient(httpClient: httpClient, deviceID: deviceID)
        snapshot.onAccessTokenSet = onAccessTokenSet
        if let verified = verifiedBaseURL {
            snapshot.baseURL = verified
        } else {
            // Not proved yet: it waits at this session's gate, and only for this address.
            snapshot.baseURL = baseURL
            snapshot.routeGate = routeGate
        }
        snapshot.accessToken = accessToken
        snapshot.profileID = profileID
        snapshot.profileToken = profileToken
        let epoch = identityEpoch
        snapshot.currentAccountToken = { [weak self] in
            guard let self, self.identityEpoch == epoch else { return nil }
            return self.accessToken
        }
        return snapshot
    }

    // MARK: Sending

    func send<T: Decodable & Sendable>(_ request: SiloRequest, as type: T.Type) async throws -> T {
        let data = try await perform(request)
        do {
            return try await HTTPClient.decodeValue(from: data, using: Self.decoder)
        } catch {
            throw APIError.decodingError(error)
        }
    }

    /// The answer and the `ETag` it came with, for a route whose next call needs it as `If-Match`.
    func sendWithETag<T: Decodable & Sendable>(_ request: SiloRequest, as type: T.Type) async throws -> (T, String?) {
        let (data, response) = try await performFull(request)
        do {
            return (try await HTTPClient.decodeValue(from: data, using: Self.decoder),
                    response.value(forHTTPHeaderField: "ETag"))
        } catch {
            throw APIError.decodingError(error)
        }
    }

    /// For the routes that answer 204, or whose answer nobody reads.
    func send(_ request: SiloRequest) async throws {
        _ = try await perform(request)
    }

    /// The answer's bytes as they came (a subtitle file, an image).
    func sendData(_ request: SiloRequest) async throws -> Data {
        try await perform(request)
    }

    /// A GET another session sends (the background download session), with the headers `transmit`
    /// would send for `profile`. nil while the address has not proved itself or there is no token,
    /// since the session sends it without asking this client again.
    func outsideRequest(path: String, profile: SiloProfileBinding) -> URLRequest? {
        guard let base = verifiedBaseURL, let token = verifiedAccessToken else { return nil }
        var request = URLRequest(url: base.appendingPathComponent("api/v2/" + path))
        for (name, value) in SiloDeviceHeaders.headers(deviceID: deviceID) { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(profile.id, forHTTPHeaderField: "X-Profile-Id")
        if let pin = profile.token { request.setValue(pin, forHTTPHeaderField: "X-Profile-Token") }
        return request
    }

    private func perform(_ request: SiloRequest) async throws -> Data {
        try await performFull(request).data
    }

    private func performFull(_ request: SiloRequest) async throws -> (data: Data, response: HTTPURLResponse) {
        let first = try await transmit(request)
        if first.response.isSuccess { return (first.data, first.response) }
        let problem = SiloProblem(response: first.response, data: first.data)
        guard request.scope != .public, problem.asksForRefresh else {
            throw request.keepsUnavailableProblem && problem.code != nil ? problem : Self.mapped(problem)
        }

        // The identity moved before or during the refresh: the request fails as it would have
        // without one, and nothing is written or retried under the new session.
        do {
            try await refreshAfterRejection(of: first.sentToken, epoch: first.epoch)
        } catch is IdentityMoved {
            throw Self.mapped(problem)
        }
        guard identityEpoch == first.epoch else { throw Self.mapped(problem) }
        let retry = try await transmit(request)
        if retry.response.isSuccess { return (retry.data, retry.response) }
        // A fresh token turned away again is not proof the session is gone; only the refresh
        // route's own 401 signs out.
        let second = SiloProblem(response: retry.response, data: retry.data)
        throw request.keepsUnavailableProblem && second.code != nil ? second : Self.mapped(second)
    }

    /// Every request waits at the gate, the public ones too: a login carries the password and a
    /// device poll hands out tokens, so neither may go to a LAN address that has not proved itself.
    /// The token is read after the wait, when the request actually goes out.
    private func transmit(_ request: SiloRequest) async throws
        -> (data: Data, response: HTTPURLResponse, sentToken: String?, epoch: UInt64)
    {
        let base = try await admittedBaseURL()
        if let renewed = currentAccountToken?(), renewed != accessToken { accessToken = renewed }
        let epoch = identityEpoch
        var headers = SiloDeviceHeaders.headers(deviceID: deviceID)
        headers["Accept"] = "application/json"
        headers.merge(request.headers) { _, new in new }
        var sentToken: String?
        if request.scope != .public, let accessToken {
            headers["Authorization"] = "Bearer \(accessToken)"
            sentToken = accessToken
        }
        if request.scope == .profile {
            let profile = request.profile ?? profileBinding
            if let profile { headers["X-Profile-Id"] = profile.id }
            if let token = profile?.token { headers["X-Profile-Token"] = token }
        }
        let endpoint = SiloEndpoint(
            path: "/api/v2/" + request.path,
            method: request.method,
            queryItems: request.query.isEmpty ? nil : request.query,
            encodedBody: try request.body.map { try Self.encoder.encode($0) },
            timeoutInterval: request.timeout
        )
        let (data, response) = try await httpClient.requestData(baseURL: base, endpoint: endpoint, headers: headers)
        return (data, response, sentToken, epoch)
    }

    /// The refresh a rejected request waits for. A request whose token was already replaced by a
    /// refresh that finished meanwhile just retries.
    private func refreshAfterRejection(of sentToken: String?, epoch: UInt64) async throws {
        guard epoch == identityEpoch else { throw IdentityMoved() }
        if let accessToken, accessToken != sentToken, !refresher.isRefreshing(epoch: epoch) { return }
        _ = try await refresher.refresh(epoch: epoch) { [weak self] in
            guard let self else { throw CancellationError() }
            return try await self.performRefresh(epoch: epoch)
        }
    }

    /// `POST auth/refresh`. Only its own 401 drops the tokens. A 503 or a dead link means the
    /// server could not check, and the pair stays for the next try.
    /// Its answer is applied only while the session it started under is still this client's.
    private func performRefresh(epoch: UInt64) async throws -> SiloTokens {
        guard let refreshToken else {
            clearTokens()
            throw APIError.unauthorized(message: nil)
        }
        let request = SiloRequest(.post, "auth/refresh", body: RefreshBody(refreshToken: refreshToken), scope: .public)
        let answer = try await transmit(request)
        guard identityEpoch == epoch else { throw IdentityMoved() }
        guard answer.response.isSuccess else {
            let problem = SiloProblem(response: answer.response, data: answer.data)
            if problem.status == 401 {
                clearTokens()
                onAccountSessionEnded?()
                throw APIError.unauthorized(message: problem.detail)
            }
            throw Self.mapped(problem)
        }
        let tokens: SiloTokens
        do {
            tokens = try await HTTPClient.decodeValue(from: answer.data, using: Self.decoder)
        } catch {
            throw APIError.decodingError(error)
        }
        // The decode suspended too.
        guard identityEpoch == epoch else { throw IdentityMoved() }
        isApplyingRefresh = true
        accessToken = tokens.accessToken
        self.refreshToken = tokens.refreshToken
        isApplyingRefresh = false
        onTokensRefreshed?(tokens)
        onAccountTokensRefreshed?(RefreshedAccountTokens(accessToken: tokens.accessToken, refreshToken: tokens.refreshToken))
        return tokens
    }

    /// A sign out the client itself decided. It moves the identity, so any retry still waiting
    /// stops instead of going out without a token.
    private func clearTokens() {
        accessToken = nil
        refreshToken = nil
        profileToken = nil
    }

    /// 503 (`dependency_unavailable` and the like) says the server could not check, never that a
    /// credential is bad, so it becomes the same transient error a dead link does.
    private static func mapped(_ problem: SiloProblem) -> Error {
        problem.status == 503 ? APIError.serverUnreachable : problem
    }

    private nonisolated struct RefreshBody: Encodable, Sendable {
        let refreshToken: String
    }

    // MARK: Coding

    nonisolated static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            guard let date = ISODateParser.parse(raw) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not an ISO 8601 date: \(raw)")
            }
            return date
        }
        return decoder
    }()

    nonisolated static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()
}

private extension HTTPURLResponse {
    var isSuccess: Bool { (200...299).contains(statusCode) }
}
