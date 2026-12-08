import Foundation

protocol HTTPClientProtocol: Sendable {
    func request<T: Decodable>(
        baseURL: URL,
        endpoint: APIEndpoint,
        headers: [String: String],
        responseType: T.Type
    ) async throws -> T

    func request(
        baseURL: URL,
        endpoint: APIEndpoint,
        headers: [String: String]
    ) async throws

    func requestData(
        baseURL: URL,
        endpoint: APIEndpoint,
        headers: [String: String]
    ) async throws -> (Data, HTTPURLResponse)
}

final class HTTPClient: HTTPClientProtocol, @unchecked Sendable {
    private let session: URLSession
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    // MARK: - Response cache

    /// Bytes the response cache holds on disk, for the Settings screen that shows it
    /// (Sodalite#117).
    ///
    /// Read from ONE client, never summed across them: every client this app builds passes the same
    /// `diskPath`, so they are handles on one store and adding their figures would count the same
    /// bytes twice. Clearing does walk every client, because the memory half is per instance.
    nonisolated var cacheDiskUsage: Int {
        session.configuration.urlCache?.currentDiskUsage ?? 0
    }

    /// Drops every cached response this client can reach, on disk and in memory.
    nonisolated func clearCache() {
        session.configuration.urlCache?.removeAllCachedResponses()
    }

    /// Caps in-flight requests: unthrottled Home fan-out (60-90 reqs) trips a CDN/WAF in front of Jellyfin into tarpitting + timeout-nil rows (Sodalite#12/#14). 6 = browser-like per-host; per-client so Jellyfin/Seerr don't share a budget.
    private let inFlightLimiter = AsyncSemaphore(limit: 6)

    /// Optional per-request transport timing, already rendered to text. Only the discovery client
    /// sets it (see `HTTPClient.discovery()`); nil keeps the delegate out of every other request.
    private let transportTiming: (@Sendable (URL, String) -> Void)?

    /// Told whenever a request does not get served, so the app can re-measure a server verdict that
    /// may have gone stale (Sodalite#126).
    ///
    /// This is the only evidence that exists when a server dies on an UNCHANGED network. Every other
    /// re-probe trigger is an event about the DEVICE, a path change, a foreground, a server switch,
    /// and none of them fires when a NAS goes to sleep behind an Apple TV that never leaves its
    /// network, which is the only outage an Apple TV can have. Set by the composition root on the
    /// Jellyfin client alone; a Seerr timeout says nothing about which Jellyfin address answers.
    ///
    /// Two ways not to be served, and the second one produces no transport error to notice it by: a
    /// server that answers 5xx is refusing to serve, and behind a reverse proxy that stays up while
    /// the origin restarts it is the ONLY symptom there is.
    ///
    /// A cancelled request never reaches it: cancellation is answered above, and a request the app
    /// itself called off is not news about a server.
    ///
    /// Carries the base URL the request went to: Combine secondaries share this client, and a
    /// friend's dead server says nothing about the active one (audit NET-208).
    nonisolated(unsafe) var onServerDidNotServe: (@Sendable (URL) -> Void)?

    nonisolated init(
        session: URLSession? = nil,
        transportTiming: (@Sendable (URL, String) -> Void)? = nil
    ) {
        self.transportTiming = transportTiming
        // Cookies disabled: clients set auth manually (Seerr connect.sid, Jellyfin header). Auto-persisted cookies would reattach a stale connect.sid to the fresh /auth/jellyfin POST and earn a 401.
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.default
            config.httpCookieAcceptPolicy = .never
            config.httpShouldSetCookies = false
            config.httpCookieStorage = nil

            // .reloadRevalidatingCacheData: conditional GET (If-None-Match) every request, so freshness == no-cache (server always authoritative) but unchanged metadata returns a 304 stub instead of multi-MB payload (Sodalite#12). 10MB mem (hot home rows) / 50MB disk (survives restart for cheap cold-launch revalidate). Images cache separately (AsyncCachedImage).
            config.urlCache = URLCache(
                memoryCapacity: 10 * 1024 * 1024,
                diskCapacity: 50 * 1024 * 1024,
                diskPath: "sodalite-http-cache"
            )
            config.requestCachePolicy = .reloadRevalidatingCacheData
            // Belt to inFlightLimiter: transport pool shouldn't exceed what the limiter admits.
            config.httpMaximumConnectionsPerHost = 6
            // AE#495 / certificate trust: every session this app owns answers a server-trust
            // challenge from the same pin store, so the app and the engine agree about one origin.
            self.session = URLSession(
                configuration: config, delegate: ServerTrustDelegate.shared, delegateQueue: nil)
        }

        self.encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601

        self.decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
    }

    func request<T: Decodable>(
        baseURL: URL,
        endpoint: APIEndpoint,
        headers: [String: String],
        responseType: T.Type
    ) async throws -> T {
        let (data, response) = try await requestData(baseURL: baseURL, endpoint: endpoint, headers: headers)

        do {
            return try await Self.decodeValue(from: data, using: decoder)
        } catch {
            if let url = response.url {
                LogTap.shared.note(
                    HTTPDiagnostics.decode(method: endpoint.method.rawValue, url: url, type: T.self, error: error)
                )
            }
            throw APIError.decodingError(error)
        }
    }

    /// The decoded value itself, for the callers outside this class (audit NET-204).
    static func decodeValue<T: Decodable>(from data: Data, using decoder: JSONDecoder) async throws -> T {
        let decoded: DecodedResponse<T> = try await decode(from: data, using: decoder)
        return decoded.value
    }

    /// Off the main thread. This client is MainActor, so decoding in `request` put every Jellyfin
    /// response on it: 15 ms for one 145 KB Home row on an Apple TV 4K (2022), about 30 ms for the
    /// rows of one Home load, more for a library grid. The value comes back in `DecodedResponse` so
    /// the response types need not all be Sendable.
    @concurrent nonisolated private static func decode<T: Decodable>(
        from data: Data, using decoder: JSONDecoder
    ) async throws -> DecodedResponse<T> {
        DecodedResponse(value: try decoder.decode(T.self, from: data))
    }

    func request(
        baseURL: URL,
        endpoint: APIEndpoint,
        headers: [String: String]
    ) async throws {
        let _ = try await requestData(baseURL: baseURL, endpoint: endpoint, headers: headers)
    }

    func requestData(
        baseURL: URL,
        endpoint: APIEndpoint,
        headers: [String: String]
    ) async throws -> (Data, HTTPURLResponse) {
        let urlRequest = try buildRequest(baseURL: baseURL, endpoint: endpoint, headers: headers)

        // wait() suspends without starting the request's timeout clock; permit balanced by the defer below on every exit path.
        try await inFlightLimiter.wait()
        defer { inFlightLimiter.signal() }

        let data: Data
        let response: URLResponse
        do {
            if let transportTiming {
                let requestURL = urlRequest.url ?? baseURL
                (data, response) = try await session.data(
                    for: urlRequest,
                    delegate: TransportTimingDelegate(url: requestURL, sink: transportTiming)
                )
            } else {
                (data, response) = try await session.data(for: urlRequest)
            }
        } catch let error as URLError where error.code == .cancelled {
            // URLSession surfaces task cancellation as URLError(.cancelled); rethrow as CancellationError so callers ignore it instead of painting "Network connection failed".
            throw CancellationError()
        } catch let error as CancellationError {
            throw error
        } catch {
            if let url = urlRequest.url {
                LogTap.shared.note(
                    HTTPDiagnostics.transport(method: endpoint.method.rawValue, url: url, error: error)
                )
            }
            onServerDidNotServe?(baseURL)
            throw await Self.transportFailure(error, url: urlRequest.url)
        }

        // The policy keeps a stored answer from being read; URLSession still stores the new one,
        // which must not sit on disk for the next profile either.
        if endpoint.bypassesResponseCache {
            session.configuration.urlCache?.removeCachedResponse(for: urlRequest)
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            throw APIError.invalidResponse
        }

        switch httpResponse.statusCode {
        case 200...299:
            #if os(iOS)
            // Evidence that this app is reaching something, which is what keeps a denial measured on
            // one address from covering a session another address is serving fine (Sodalite#92).
            LocalNetworkAccess.noteReachableServer()
            #endif
            return (data, httpResponse)
        default:
            if (500...599).contains(httpResponse.statusCode) { onServerDidNotServe?(baseURL) }
            if let url = httpResponse.url {
                LogTap.shared.note(
                    HTTPDiagnostics.status(
                        method: endpoint.method.rawValue,
                        url: url,
                        statusCode: httpResponse.statusCode,
                        body: data
                    )
                )
            }
            if endpoint.returnsErrorResponses { return (data, httpResponse) }
            if httpResponse.statusCode == 401 {
                throw APIError.unauthorized(message: APIError.extractErrorMessage(from: data))
            }
            throw APIError.httpError(statusCode: httpResponse.statusCode, data: data)
        }
    }

    /// The `APIError` a transport failure maps to. Cancellation never reaches here: it is answered
    /// above, before the failure log, because a cancelled request is not a failure to report.
    ///
    /// A denied Local Network permission is checked before the code table, because it arrives
    /// wearing `.notConnectedToInternet` and would otherwise be filed as an unreachable server
    /// (Sodalite#92). The pre-filter runs first so the probe costs nothing on the ordinary failures:
    /// only a LAN address that failed with that exact sentence gets as far as asking the system.
    private static func transportFailure(_ error: Error, url: URL?) async -> APIError {
        // Asked before the URLError cast and before the code switch: a refused certificate can
        // arrive wrapped, and the code that says so is often not the one on top.
        if let refused = CertificateTrustFailure.apiError(
            for: error, url: url, store: ServerTrustDelegate.shared.store) {
            return refused
        }
        guard let urlError = error as? URLError else { return .networkError(error) }
        #if os(iOS)
        if let url, LocalNetworkAccess.couldBeDenial(urlError, url: url),
           await LocalNetworkAccess.isDenied(for: url) {
            return .localNetworkDenied
        }
        #endif
        switch urlError.code {
        case .timedOut:
            return .timeout
        case .notConnectedToInternet, .cannotConnectToHost:
            return .serverUnreachable
        default:
            return .networkError(error)
        }
    }

    func buildRequest(
        baseURL: URL,
        endpoint: APIEndpoint,
        headers: [String: String]
    ) throws -> URLRequest {
        var components: URLComponents?
        if let encodedPath = endpoint.percentEncodedPath {
            components = URLComponents(url: baseURL, resolvingAgainstBaseURL: true)
            let basePath = baseURL.path
            let trimmedBase = basePath.hasSuffix("/") ? String(basePath.dropLast()) : basePath
            components?.percentEncodedPath = trimmedBase + encodedPath
        } else {
            components = URLComponents(url: baseURL.appendingPathComponent(endpoint.path), resolvingAgainstBaseURL: true)
        }
        components?.percentEncodedQueryItems = Self.percentEncoded(endpoint.queryItems)
        // Only Plex's recording template sets a prefix. One that is not a valid encoded query is
        // refused rather than left out, since the request would mean something else without it.
        if let prefix = endpoint.percentEncodedQueryPrefix {
            guard Self.isPercentEncodedQuery(prefix) else { throw APIError.invalidURL }
            let rest = components?.percentEncodedQuery
            components?.percentEncodedQuery = [prefix, rest]
                .compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: "&")
        }

        guard let url = components?.url, !Self.navigatesUpward(url) else {
            throw APIError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = endpoint.method.rawValue
        if endpoint.bypassesResponseCache { request.cachePolicy = .reloadIgnoringLocalCacheData }
        // Endpoints may override the 30s default (e.g. fire-and-forget session-progress writes surviving a slow CDN hiccup, Sodalite#12).
        request.timeoutInterval = endpoint.timeoutInterval ?? 30

        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }

        if let encoded = endpoint.encodedBody {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = encoded
        } else if let body = endpoint.body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try encoder.encode(AnyEncodable(body))
        }

        return request
    }

    /// RFC 3986 unreserved characters, the only ones a query value is sent with literally.
    nonisolated static let queryValueAllowed = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    /// Query items with every name and value encoded against the unreserved set.
    ///
    /// `URLComponents.queryItems` leaves the sub-delimiters literal (`' : ( ) ! * , ; @ $ / ?` and
    /// `+`). Seerr's request validator rejects a query value holding any of them with a 400, so a
    /// search for "Grey's Anatomy" or "Mission: Impossible" came back empty (audit NETWORK-1), and a
    /// literal `+` reads as a space to ASP.NET and Express alike. Jellyfin decodes the escaped form
    /// before it splits a comma list, so `Fields=a%2Cb` binds as `Fields=a,b` did.
    nonisolated static func percentEncoded(_ items: [URLQueryItem]?) -> [URLQueryItem]? {
        items?.map { item in
            URLQueryItem(
                name: item.name.addingPercentEncoding(withAllowedCharacters: queryValueAllowed) ?? item.name,
                value: item.value.map { $0.addingPercentEncoding(withAllowedCharacters: queryValueAllowed) ?? $0 }
            )
        }
    }

    /// Whether `query` can go into `URLComponents.percentEncodedQuery` as it is: only query
    /// characters and well-formed escapes. The setter traps on anything else.
    nonisolated static func isPercentEncodedQuery(_ query: String) -> Bool {
        guard query.removingPercentEncoding != nil else { return false }
        let allowed = CharacterSet.urlQueryAllowed.union(CharacterSet(charactersIn: "%"))
        return query.unicodeScalars.allSatisfy(allowed.contains)
    }

    /// Does this path still contain a `.` or `..` segment the server would resolve away?
    ///
    /// Every endpoint path in this app is a literal with ids interpolated into it, so a navigating
    /// segment can only have arrived inside one of those ids, and it retargets the request while the
    /// auth header rides along unchanged. Checked at the funnel rather than at each endpoint, so an
    /// endpoint written tomorrow is covered without anyone remembering this.
    ///
    /// `standardized` is what resolves those segments, so the comparison asks the same question the
    /// server will. Trailing slashes, empty paths and `//` are left alone by it, which is why this
    /// does not fire on the legitimate shapes.
    static func navigatesUpward(_ url: URL) -> Bool {
        url.standardized.path != url.path
    }
}

extension HTTPClient {
    /// Client for server-discovery probes.
    ///
    /// Its own ephemeral session, for three reasons. A probe the user is watching a spinner for must
    /// not queue behind the app's own traffic on a shared in-flight budget. A reachability answer
    /// must come off the wire, never out of the shared response cache. And the transport timing
    /// below belongs on discovery only: stamping a timing line on every Jellyfin and Seerr request
    /// would bury the diagnostic log it exists for.
    nonisolated static func discovery() -> HTTPClient {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.waitsForConnectivity = false
        return HTTPClient(
            session: URLSession(
                configuration: config, delegate: ServerTrustDelegate.shared, delegateQueue: nil),
            transportTiming: { url, timing in
                LogTap.shared.note("[discovery] timing \(url.absoluteString) -> \(timing)")
            }
        )
    }
}

/// Per-task delegate that renders `URLSessionTaskMetrics` into one line and hands it on.
///
/// It exists for the probe that ran into its cap: measured on macOS 26, metrics are still delivered
/// for a CANCELLED task, and they separate the two failures a discovery log could not tell apart.
/// A dropped SYN (a router refusing traffic from outside) stamps no phase at all, while a host that
/// accepted the connection and then said nothing stamps name lookup and connect and leaves the first
/// byte unfinished. Without this the cap could only report that ten seconds had passed.
///
/// The metrics object is not Sendable, so it is rendered here, on the delegate's own queue, and only
/// the text crosses over.
private nonisolated final class TransportTimingDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let url: URL
    private let sink: @Sendable (URL, String) -> Void

    init(url: URL, sink: @escaping @Sendable (URL, String) -> Void) {
        self.url = url
        self.sink = sink
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didFinishCollecting metrics: URLSessionTaskMetrics
    ) {
        sink(url, Self.describe(metrics))
    }

    private static func describe(_ metrics: URLSessionTaskMetrics) -> String {
        let total = String(format: "%.1fs", metrics.taskInterval.duration)
        guard let transaction = metrics.transactionMetrics.last else {
            return "total \(total), no transaction"
        }
        func phase(_ start: Date?, _ end: Date?) -> String {
            guard let start else { return "none" }
            guard let end else { return "unfinished" }
            return String(format: "%.2fs", end.timeIntervalSince(start))
        }
        let dns = phase(transaction.domainLookupStartDate, transaction.domainLookupEndDate)
        let connect = phase(transaction.connectStartDate, transaction.connectEndDate)
        let tls = phase(transaction.secureConnectionStartDate, transaction.secureConnectionEndDate)
        let firstByte = phase(transaction.requestStartDate, transaction.responseStartDate)
        return "total \(total), dns \(dns), connect \(connect), tls \(tls), first byte \(firstByte)"
    }
}

private struct AnyEncodable: Encodable {
    private let _encode: (Encoder) throws -> Void

    init(_ value: any Encodable) {
        _encode = { encoder in
            try value.encode(to: encoder)
        }
    }

    func encode(to encoder: Encoder) throws {
        try _encode(encoder)
    }
}

/// Carries a freshly decoded response from the decode thread back to the caller. Unchecked because
/// the value is created there, handed over once and never touched by the decode side again.
private nonisolated struct DecodedResponse<T>: @unchecked Sendable {
    let value: T
}
