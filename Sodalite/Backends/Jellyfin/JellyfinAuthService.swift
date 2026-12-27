import Foundation

final class JellyfinAuthService: AuthBackend {
    private let client: JellyfinClient

    init(client: JellyfinClient) {
        self.client = client
    }

    func login(username: String, password: String) async throws -> SignedInUser {
        try await client.request(
            endpoint: JellyfinEndpoint.authenticateByName(username: username, password: password),
            responseType: JellyfinAuthResponse.self
        ).signedInUser
    }

    func initiateQuickConnect() async throws -> QuickConnectCode {
        let response = try await client.request(
            endpoint: JellyfinEndpoint.quickConnectInitiate,
            responseType: QuickConnectInitResponse.self
        )
        return QuickConnectCode(
            secret: response.secret, code: response.code,
            scanURL: client.baseURL.flatMap { Self.quickConnectPage(server: $0, code: response.code) })
    }

    /// Jellyfin's web page that approves a code (Sodalite#297). It fills in `code` by itself, and asks for
    /// the sign-in first when the phone has none, which is where an SSO plugin comes in.
    static func quickConnectPage(server: URL, code: String) -> URL? {
        guard var parts = URLComponents(url: server, resolvingAgainstBaseURL: false) else { return nil }
        // Anyone in the room can scan it, so a proxy sign-in typed into the address stays out.
        parts.user = nil
        parts.password = nil
        parts.query = nil
        let base = parts.path.hasSuffix("/") ? String(parts.path.dropLast()) : parts.path
        parts.path = base + "/web/"
        parts.fragment = "/quickconnect?code=\(code)"
        return parts.url
    }

    func checkQuickConnect(secret: String) async throws -> Bool {
        let response = try await client.request(
            endpoint: JellyfinEndpoint.quickConnectCheck(secret: secret),
            responseType: QuickConnectCheckResponse.self
        )
        return response.authenticated
    }

    func authenticateWithQuickConnect(secret: String) async throws -> SignedInUser {
        try await client.request(
            endpoint: JellyfinEndpoint.quickConnectAuthenticate(secret: secret),
            responseType: JellyfinAuthResponse.self
        ).signedInUser
    }

    /// Login-screen user list; empty when "Show users on login screen" is off (or pre-10.x), callers fall back to a manual username field.
    func getPublicUsers() async throws -> [UserProfile] {
        try await client.request(
            endpoint: JellyfinEndpoint.publicUsers,
            responseType: [JellyfinUserDTO].self
        ).map { $0.toProfile() }
    }

    /// /Users/Me, preferred over /Users/{id} because it needs no admin permission, resolves to whoever the token represents.
    func getCurrentUser(userID: String) async throws -> UserProfile {
        try await client.request(
            endpoint: JellyfinEndpoint.signedInUser(userID: userID, kind: client.serverKind),
            responseType: JellyfinUserDTO.self
        ).toProfile()
    }

    func revokeCurrentSession() async throws {
        try await client.request(endpoint: JellyfinEndpoint.sessionLogout)
    }

    /// The server's full user table, the ground truth remembered profiles are reconciled against.
    /// Not /Users/Public: that one is a login-screen list, filtered by IsHidden, IsDisabled, device
    /// access and (from outside the local network) EnableRemoteAccess, so a profile missing from it
    /// says nothing about whether the account exists.
    func getAllUserIDs(candidateIDs: [String]) async throws -> [String] {
        guard client.serverKind == .emby else {
            return try await client.request(
                endpoint: JellyfinEndpoint.allUsers,
                responseType: [JellyfinUserDTO].self
            ).map(\.id)
        }
        // Measured on Emby 4.10.2: a non-admin token reads any user by id, an unknown id is 404.
        // Anything other than a 404 keeps the profile, so a hiccup never drops one.
        var present: [String] = []
        for id in candidateIDs {
            do {
                _ = try await client.request(endpoint: JellyfinEndpoint.userByID(userID: id), responseType: JellyfinUserDTO.self)
                present.append(id)
            } catch APIError.httpError(statusCode: 404, _) {
                continue
            }
        }
        return present
    }
}
