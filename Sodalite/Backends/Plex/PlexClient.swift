import Foundation

/// One call to a Plex Media Server.
nonisolated struct PlexRequest: Sendable {
    var method: HTTPMethod
    /// Absolute on the server, with a leading slash: `/library/sections`, `/identity`.
    var path: String
    var query: [URLQueryItem]
    var headers: [String: String]
    var body: Data?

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
    var returnsErrorResponses: Bool { true }
    var bypassesResponseCache: Bool { true }
}

/// What fetching a refused server token again from plex.tv came to (`PlexClient.onServerTokenRejected`).
nonisolated enum PlexTokenRefetch: Sendable, Equatable {
    /// plex.tv handed out this server token for the profile; it is stored everywhere already.
    case renewed(String)
    /// plex.tv lists no token for this server any more, repeats the refused one, or there is no
    /// plex.tv token to ask with (a PIN user nobody entered here). The refusal stands.
    case refused
    /// plex.tv could not be asked. Nothing was learned, so nothing may be removed.
    case unavailable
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
    /// (spec 3) and stores it everywhere the profile is held. nil leaves a 401 as it came.
    var onServerTokenRejected: (@MainActor (_ token: String) async -> PlexTokenRefetch)?
    /// The remembered profile behind a user id, which `PlexSessionAuth.getCurrentUser` answers with.
    var rememberedProfile: (@MainActor (_ userID: String) -> UserProfile?)?
    /// One plex.tv round trip per refused token, however many requests hit the 401 at once.
    private var tokenRefetch: (token: String, task: Task<PlexTokenRefetch, Never>)?
    /// Refused token to the one plex.tv handed out for the same profile, so a request that was
    /// refused under the old token retries under its successor and under nothing else.
    private var renewals: [String: String] = [:]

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

    // MARK: Sending

    func send<T: Decodable & Sendable>(_ request: PlexRequest, as type: T.Type) async throws -> T {
        let data = try await perform(request)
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

    /// A 401 gets the server token fetched again and the request sent once more with it. Only a
    /// refusal that survives that, or one plex.tv confirms, comes back as `unauthorized`.
    private func perform(_ request: PlexRequest) async throws -> Data {
        let (data, response, sentToken) = try await sendOnce(request)
        guard response.statusCode == 401, let sentToken, let onServerTokenRejected else {
            return try Self.checked(data, response)
        }
        switch await refetchedToken(after: sentToken, using: onServerTokenRejected) {
        case .renewed(let fresh):
            // The client may speak for someone else by now (a profile switch, or a server switch
            // that emptied it). A request made for one profile is never re-sent under another's.
            let (retryData, retryResponse, _) = try await sendOnce(request, onlyWith: fresh)
            return try Self.checked(retryData, retryResponse)
        case .refused:
            throw APIError.unauthorized(message: nil)
        case .unavailable:
            throw APIError.serverUnreachable
        case nil:
            // Refused under an identity this client no longer holds: the request is superseded.
            throw CancellationError()
        }
    }

    /// `onlyWith` set: the request goes out with that token or not at all (a retry after a refetch).
    private func sendOnce(_ request: PlexRequest, onlyWith required: String? = nil) async throws -> (Data, HTTPURLResponse, String?) {
        // The token is read after the wait, when the request actually goes out.
        let base = try await admittedBaseURL()
        var headers = PlexClientHeaders.headers(deviceID: deviceID)
        headers["Accept"] = "application/json"
        headers.merge(request.headers) { _, new in new }
        let token = verifiedAccessToken
        if let required, token != required { throw CancellationError() }
        if let token { headers["X-Plex-Token"] = token }
        let endpoint = PlexEndpoint(
            path: request.path,
            method: request.method,
            queryItems: request.query.isEmpty ? nil : request.query,
            encodedBody: request.body
        )
        let (data, response) = try await httpClient.requestData(baseURL: base, endpoint: endpoint, headers: headers)
        return (data, response, token)
    }

    private func refetchedToken(
        after rejected: String, using hook: @escaping @MainActor (String) async -> PlexTokenRefetch
    ) async -> PlexTokenRefetch? {
        if accessToken != rejected {
            // Another request's refetch already renewed this profile's token, or the client was
            // pointed at another profile or emptied since the send: then nothing is asked.
            if let fresh = renewals[rejected], accessToken == fresh { return .renewed(fresh) }
            return nil
        }
        if let running = tokenRefetch, running.token == rejected { return await running.task.value }
        let task = Task { await hook(rejected) }
        tokenRefetch = (rejected, task)
        let outcome = await task.value
        if tokenRefetch?.token == rejected { tokenRefetch = nil }
        if case .renewed(let fresh) = outcome {
            renewals[rejected] = fresh
            if accessToken == rejected { accessToken = fresh }
        }
        return outcome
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
