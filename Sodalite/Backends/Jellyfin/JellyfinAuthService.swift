import Foundation

protocol JellyfinAuthServiceProtocol: Sendable {
    func login(username: String, password: String) async throws -> JellyfinAuthResponse
    func initiateQuickConnect() async throws -> QuickConnectInitResponse
    func checkQuickConnect(secret: String) async throws -> Bool
    func authenticateWithQuickConnect(secret: String) async throws -> JellyfinAuthResponse
    func getPublicUsers() async throws -> [UserProfile]
    /// `userID` is the profile the token belongs to. Jellyfin answers from the token alone; Emby has
    /// no /Users/Me and needs the id.
    func getCurrentUser(userID: String) async throws -> UserProfile
    /// The ids of every user the server knows. On Emby, where only an admin may list users, it is
    /// the subset of `candidateIDs` that still exists.
    func getAllUserIDs(candidateIDs: [String]) async throws -> [String]
    /// Ends the session the client's token belongs to, on the server. Sign out on all devices runs
    /// it on a backend of its own that carries the profile's token.
    func revokeCurrentSession() async throws
}

final class JellyfinAuthService: JellyfinAuthServiceProtocol {
    private let client: JellyfinClient

    init(client: JellyfinClient) {
        self.client = client
    }

    func login(username: String, password: String) async throws -> JellyfinAuthResponse {
        try await client.request(
            endpoint: JellyfinEndpoint.authenticateByName(username: username, password: password),
            responseType: JellyfinAuthResponse.self
        )
    }

    func initiateQuickConnect() async throws -> QuickConnectInitResponse {
        try await client.request(
            endpoint: JellyfinEndpoint.quickConnectInitiate,
            responseType: QuickConnectInitResponse.self
        )
    }

    func checkQuickConnect(secret: String) async throws -> Bool {
        let response = try await client.request(
            endpoint: JellyfinEndpoint.quickConnectCheck(secret: secret),
            responseType: QuickConnectCheckResponse.self
        )
        return response.authenticated
    }

    func authenticateWithQuickConnect(secret: String) async throws -> JellyfinAuthResponse {
        try await client.request(
            endpoint: JellyfinEndpoint.quickConnectAuthenticate(secret: secret),
            responseType: JellyfinAuthResponse.self
        )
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
            endpoint: client.serverKind == .emby ? JellyfinEndpoint.userByID(userID: userID) : JellyfinEndpoint.currentUser,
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
