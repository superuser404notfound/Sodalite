import Foundation

/// One call to a Plex Media Server.
nonisolated struct PlexRequest: Sendable {
    var method: HTTPMethod
    /// Absolute on the server, with a leading slash: `/library/sections`, `/identity`.
    var path: String
    var query: [URLQueryItem]
    var headers: [String: String]
    var body: Data?
    /// nil keeps the client's default (30 s).
    var timeout: TimeInterval?
    /// A 401 on this route says the server's plan lacks the feature, not that the token is bad: the
    /// DVR routes answer the owner 401 without Plex Pass (measured). Such a 401 asks for no refetch
    /// and comes back as `httpError(401)`, never as `unauthorized`, so nothing reads it as a sign-in
    /// that ended. The skip is deliberate and per route: every other route of the Live TV tab still
    /// renews a refused token as before.
    var unauthorizedIsAPlanLimit = false
    /// Sent byte for byte in front of `query`, already percent-encoded (a recording template's own
    /// `parameters`, which Plex expects back as it gave them).
    var rawQuery: String?

    init(_ path: String, query: [URLQueryItem] = [], headers: [String: String] = [:]) {
        self.init(.get, path, query: query, headers: headers)
    }

    init(_ method: HTTPMethod, _ path: String, query: [URLQueryItem] = [],
         headers: [String: String] = [:], body: Data? = nil) {
        self.method = method
        self.path = path
        self.query = query
        self.headers = headers
        self.body = body
    }
}

/// The wire form of a `PlexRequest`. Error answers come back as data so the client reads the status
/// itself, and the cache is off because a token in a header scopes the answer (the cache keys by URL).
private nonisolated struct PlexEndpoint: APIEndpoint {
    let path: String
    let method: HTTPMethod
    let queryItems: [URLQueryItem]?
    let encodedBody: Data?
    let timeoutInterval: TimeInterval?
    let percentEncodedQueryPrefix: String?
    var returnsErrorResponses: Bool { true }
    var bypassesResponseCache: Bool { true }
}

/// What the container answered a client whose server token was refused
/// (`PlexClient.onServerTokenRejected`).
nonisolated enum PlexTokenRefetch: Sendable, Equatable {
    /// The profile's renewed server token. The container already wrote it into every holder, the
    /// asking client included, and the client holds it right now: the request may go out once more.
    case renewed(String)
    /// plex.tv lists no token for this server any more, or there is no plex.tv token to ask with
    /// (a PIN user nobody entered here). The refusal stands.
    case refused
    /// plex.tv could not be asked, repeated the refused token, or no profile here holds it. Nothing
    /// was learned, so nothing may be removed.
    case unavailable
    /// The client no longer holds the refused token or its renewal (pointed at another profile or
    /// emptied by a server switch). Nothing was asked, and the request ends as cancelled.
    case superseded
}

/// Sends every request to one Plex Media Server: the client headers, JSON, the server's own token
/// in `X-Plex-Token` (a header, never the query), and the route gate in front of all of it.
@MainActor
final class PlexClient: BackendConnection {
    let httpClient: HTTPClientProtocol
    let deviceID: String

    var baseURL: URL?
    var accessToken: String? {
        didSet { if let accessToken { onAccessTokenSet?(accessToken) } }
    }
    var routeGate: RouteGate?
    var onAccessTokenSet: ((String) -> Void)?
    /// A 401 for `token`: the container fetches the profile's server token from plex.tv again
    /// (spec 3), or reuses a renewal another client on this server already got, and writes it into
    /// every holder. The client never writes a renewal itself. nil leaves a 401 as it came.
    var onServerTokenRejected: (@MainActor (_ token: String) async -> PlexTokenRefetch)?
    /// The remembered profile behind a user id, which `PlexSessionAuth.getCurrentUser` answers with.
    var rememberedProfile: (@MainActor (_ userID: String) -> UserProfile?)?
    /// The server token a remembered profile holds now, for the work bound to one profile whichever
    /// is active when it runs (offline progress, downloads). nil for a profile without one here.
    var rememberedToken: (@MainActor (_ userID: String) -> String?)?
    /// Whether `newer` is a renewal of `older` (the same profile, one or more 401 refetches later),
    /// from the container's renewal ledger. nil counts nothing as a renewal.
    var isRenewal: (@MainActor (_ older: String, _ newer: String) -> Bool)?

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

    /// The record's connections, so a route can say whether it reaches the server on its own
    /// network (`isLocal`).
    func adopt(_ server: JellyfinServer) {
        connections = server.plexConnections ?? []
    }

    /// The ways to the server plex.tv listed for this record. Empty for a server typed in or found on
    /// the LAN before a sign-in brought them.
    var connections: [PlexConnection] = []

    /// Whether `url` reaches the server on its own network. Plex blocks remote video for accounts
    /// without Plex Pass, but never on the server's own network. Without listed connections the
    /// address decides (a private, link-local or loopback one is local).
    func isLocal(_ url: URL) -> Bool {
        let origin = Self.origin(url)
        if let listed = connections.first(where: { Self.origin($0.uri) == origin }) {
            return listed.isLocal && !listed.isRelay
        }
        // The plain http twin of a local plex.direct connection is not listed itself.
        var parts = URLComponents()
        parts.scheme = url.scheme
        parts.host = url.host()
        parts.port = url.port
        if let bare = parts.url, PlexRoutePlanner.isLocal(bare, in: connections) { return true }
        // An address no listed connection names (typed in, found over GDM): the address decides.
        if let host = url.host()?.lowercased(), host == "localhost" || host == "::1" || host.hasPrefix("127.") { return true }
        return ServerURLClassifier.isInternal(url)
    }

    /// Scheme, host and port, lowercased, with the default port filled in, so `https://h:443/`
    /// and `https://h` are one origin.
    private static func origin(_ url: URL) -> String {
        let scheme = url.scheme?.lowercased() ?? ""
        let port = url.port ?? (scheme == "https" ? 443 : scheme == "http" ? 80 : 0)
        return "\(scheme)://\(url.host()?.lowercased() ?? ""):\(port)"
    }

    /// A client for the reports of one session: the address of now, the session's own token. The
    /// token is the one the session started under, so a report sent after a profile switch still
    /// lands in that profile's history (the LTM-201 rule). Not proved yet, it waits at this
    /// session's gate, and only for this address.
    func reportSnapshot(token: String) -> PlexClient {
        let snapshot = PlexClient(httpClient: httpClient, deviceID: deviceID)
        snapshot.connections = connections
        if let verified = verifiedBaseURL {
            snapshot.baseURL = verified
        } else {
            snapshot.baseURL = baseURL
            snapshot.routeGate = routeGate
        }
        snapshot.accessToken = token
        return snapshot
    }

    /// The token this client holds now when it still stands for the profile `token` was read for:
    /// `token` itself or its renewal. nil after a switch to another profile or server, or before
    /// the address proved itself.
    func currentToken(sameProfileAs token: String) -> String? {
        guard let current = verifiedAccessToken else { return nil }
        if current == token { return current }
        return isRenewal?(token, current) == true ? current : nil
    }

    // MARK: Sending

    func send<T: Decodable & Sendable>(_ request: PlexRequest, as type: T.Type) async throws -> T {
        try await send(request, as: type, profileToken: nil)
    }

    /// `profileToken` set: the request goes out only under that profile's token or its renewal, and
    /// ends as cancelled when the client was pointed at another profile meanwhile.
    func send<T: Decodable & Sendable>(_ request: PlexRequest, as type: T.Type, profileToken: String?) async throws -> T {
        let data = try await perform(request, profileToken: profileToken)
        do {
            let container: PlexContainer<T> = try await HTTPClient.decodeValue(from: data, using: Self.decoder)
            return container.mediaContainer
        } catch {
            throw APIError.decodingError(error)
        }
    }

    /// For the routes whose answer nobody reads.
    func send(_ request: PlexRequest) async throws {
        _ = try await perform(request)
    }

    /// The answer's bytes as they came.
    func sendData(_ request: PlexRequest) async throws -> Data {
        try await perform(request)
    }

    /// The bytes, sent only under `profileToken` or its renewal (see `send(_:as:profileToken:)`).
    func sendData(_ request: PlexRequest, profileToken: String) async throws -> Data {
        try await perform(request, profileToken: profileToken)
    }

    /// A 401 gets the server token fetched again and the request sent once more with it. Only a
    /// refusal that survives that, or one plex.tv confirms, comes back as `unauthorized`.
    private func perform(_ request: PlexRequest, profileToken: String? = nil) async throws -> Data {
        let (data, response, sentToken) = try await sendOnce(request, profileToken: profileToken)
        if response.statusCode == 401, request.unauthorizedIsAPlanLimit {
            throw APIError.httpError(statusCode: 401, data: data)
        }
        guard response.statusCode == 401, let sentToken, let onServerTokenRejected else {
            return try Self.checked(data, response)
        }
        switch await onServerTokenRejected(sentToken) {
        case .renewed(let fresh):
            // Checked again at the send: a profile or server switch during the wait for the gate
            // must not see this request re-sent under another identity.
            let (retryData, retryResponse, _) = try await sendOnce(request, onlyWith: fresh)
            return try Self.checked(retryData, retryResponse)
        case .refused:
            throw APIError.unauthorized(message: nil)
        case .unavailable:
            throw APIError.serverUnreachable
        case .superseded:
            throw CancellationError()
        }
    }

    /// `onlyWith` set: the request goes out with that token or not at all (a retry after a refetch).
    private func sendOnce(_ request: PlexRequest, onlyWith required: String? = nil,
                          profileToken: String? = nil) async throws -> (Data, HTTPURLResponse, String?) {
        // A raw query that is not validly encoded is refused, not dropped: a recording rule sent
        // without its template's airing would create a rule nobody asked for. No values in the line.
        if let raw = request.rawQuery, !HTTPClient.isPercentEncodedQuery(raw) {
            LogTap.shared.note("[Plex] refused \(request.method.rawValue) \(request.path): its raw query is not percent-encoded")
            throw APIError.invalidURL
        }
        // The token is read after the wait, when the request actually goes out.
        let base = try await admittedBaseURL()
        var headers = PlexClientHeaders.headers(deviceID: deviceID)
        headers["Accept"] = "application/json"
        headers.merge(request.headers) { _, new in new }
        let token = verifiedAccessToken
        if let required, token != required { throw CancellationError() }
        if let profileToken, currentToken(sameProfileAs: profileToken) == nil { throw CancellationError() }
        if let token { headers["X-Plex-Token"] = token }
        let endpoint = PlexEndpoint(
            path: request.path,
            method: request.method,
            queryItems: request.query.isEmpty ? nil : request.query,
            encodedBody: request.body,
            timeoutInterval: request.timeout,
            percentEncodedQueryPrefix: request.rawQuery
        )
        let (data, response) = try await httpClient.requestData(baseURL: base, endpoint: endpoint, headers: headers)
        return (data, response, token)
    }

    /// 503 is a server in maintenance (it says when to come back in `Retry-After`) and 429 a rate
    /// limit. Neither says a credential is bad, so both read as the transient error a dead link does.
    static func checked(_ data: Data, _ response: HTTPURLResponse) throws -> Data {
        switch response.statusCode {
        case 200...299: return data
        case 401: throw APIError.unauthorized(message: nil)
        case 429, 503: throw APIError.serverUnreachable
        default: throw APIError.httpError(statusCode: response.statusCode, data: data)
        }
    }

    nonisolated static let decoder = JSONDecoder()
}
