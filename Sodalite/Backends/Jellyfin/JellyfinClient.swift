import Foundation

@MainActor
final class JellyfinClient {
    let httpClient: HTTPClientProtocol
    /// Stable per-install device id (auth header + stream URLs). Exposed because /Videos/ActiveEncodings kills transcodes by (DeviceId, PlaySessionId).
    private(set) var deviceID: String
    private let appVersion: String

    var baseURL: URL?
    /// Set with `baseURL` from the server it points at. The services read it where Emby's API
    /// differs from Jellyfin's (Sodalite#51).
    var serverKind: ServerKind = .jellyfin
    var accessToken: String? {
        didSet { if let accessToken { onAccessTokenSet?(accessToken) } }
    }
    /// Hands every token this client receives to the log redactors.
    var onAccessTokenSet: ((String) -> Void)?
    /// Holds requests back from a LAN address that has not proved it is this session's server
    /// (audit NET-201). Every client the app builds carries one, sign-in clients included.
    var routeGate: RouteGate?
    /// Set on a client that reports for a session that may already be over (a stop, a track's
    /// progress): the address follows this source instead of `baseURL`, and the request is dropped
    /// when the check says the session is no longer the live one. The token it carries is its own.
    var baseURLSource: (() -> URL?)?
    var sessionIsStillCurrent: (() -> Bool)?

    /// `accessToken` for a URL built on the spot (image `api_key`, a download's header), or nil
    /// while the address has not proved itself, so such a URL goes out without it.
    var verifiedAccessToken: String? {
        guard let baseURL, routeGate?.allows(baseURL) ?? true else { return nil }
        return accessToken
    }

    /// `baseURL` once credentials may go there, nil before.
    var verifiedBaseURL: URL? {
        guard let baseURL, routeGate?.allows(baseURL) ?? true else { return nil }
        return baseURL
    }

    init(httpClient: HTTPClientProtocol = HTTPClient()) {
        self.httpClient = httpClient
        self.deviceID = Self.getOrCreateDeviceID()
        self.appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
    }

    func request<T: Decodable>(
        endpoint: APIEndpoint,
        responseType: T.Type
    ) async throws -> T {
        let baseURL = try await admittedBaseURL()
        let headers = buildHeaders(requiresAuth: endpoint.requiresAuth)
        return try await httpClient.request(
            baseURL: baseURL,
            endpoint: dialect(endpoint),
            headers: headers,
            responseType: responseType
        )
    }

    /// Variant with a caller-supplied decoder, needed for Live TV whose date format the shared `.iso8601` decoder can't parse.
    func request<T: Decodable>(
        endpoint: APIEndpoint,
        responseType: T.Type,
        decoder: JSONDecoder
    ) async throws -> T {
        let baseURL = try await admittedBaseURL()
        let headers = buildHeaders(requiresAuth: endpoint.requiresAuth)
        let (data, _) = try await httpClient.requestData(
            baseURL: baseURL, endpoint: dialect(endpoint), headers: headers)
        do {
            // Off the main actor, like HTTPClient.request (audit NET-204).
            return try await HTTPClient.decodeValue(from: data, using: decoder)
        } catch {
            // Mirror HTTPClient.request: localized message instead of raw DecodingError.
            throw APIError.decodingError(error)
        }
    }

    func request(endpoint: APIEndpoint) async throws {
        let baseURL = try await admittedBaseURL()
        let headers = buildHeaders(requiresAuth: endpoint.requiresAuth)
        try await httpClient.request(
            baseURL: baseURL,
            endpoint: dialect(endpoint),
            headers: headers
        )
    }

    /// The endpoint as this server wants it: unchanged for Jellyfin, through `EmbyDialect` for Emby.
    func dialect(_ endpoint: any APIEndpoint) -> any APIEndpoint {
        serverKind == .emby ? EmbyDialect.adapt(endpoint) : endpoint
    }

    /// Every request waits here, the unauthenticated ones included: the stored-password login is one
    /// of them.
    func admittedBaseURL() async throws -> URL {
        let current: () -> URL? = { self.baseURLSource?() ?? self.baseURL }
        let url: URL
        if let routeGate {
            url = try await routeGate.admit(current)
        } else {
            guard let baseURL = current() else { throw APIError.invalidURL }
            url = baseURL
        }
        if let sessionIsStillCurrent, !sessionIsStillCurrent() { throw CancellationError() }
        return url
    }

    /// The header for a request built on the spot, like `verifiedAccessToken` it carries the token
    /// only while the address has proved itself (audit final review FR-NET-5).
    var verifiedAuthHeader: String {
        buildMediaBrowserHeader(includeToken: verifiedAccessToken != nil)
    }

    func buildAuthHeader() -> String {
        buildMediaBrowserHeader(includeToken: true)
    }

    /// Single owner of the MediaBrowser header so client/device/version can't drift between the engine device profile and per-request headers.
    private func buildMediaBrowserHeader(includeToken: Bool) -> String {
        var authParts = [
            "Client=\"Sodalite\"",
            "Device=\"\(ClientDevice.name)\"",
            "DeviceId=\"\(deviceID)\"",
            "Version=\"\(appVersion)\"",
        ]
        if includeToken, let token = accessToken {
            authParts.append("Token=\"\(token)\"")
        }
        return "MediaBrowser \(authParts.joined(separator: ", "))"
    }

    private func buildHeaders(requiresAuth: Bool) -> [String: String] {
        [
            "Authorization": buildMediaBrowserHeader(includeToken: requiresAuth),
            "Accept": "application/json",
        ]
    }

    /// The per-install id. Silo sends the same one as `X-Silo-Device-Id`, so one box is one
    /// device to every server it talks to.
    static func getOrCreateDeviceID() -> String {
        let key = "Sodalite_DeviceID"
        if let existing = UserDefaults.standard.string(forKey: key) {
            return existing
        }
        let newID = UUID().uuidString
        UserDefaults.standard.set(newID, forKey: key)
        return newID
    }
}

extension JellyfinClient: BackendConnection {
    /// The services read the kind where Emby's API differs from Jellyfin's (Sodalite#51).
    func adopt(_ server: JellyfinServer) {
        serverKind = server.kind
    }
}
