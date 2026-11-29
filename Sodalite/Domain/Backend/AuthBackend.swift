import Foundation

protocol AuthBackend: Sendable {
    func login(username: String, password: String) async throws -> SignedInUser
    func initiateQuickConnect() async throws -> QuickConnectCode
    func checkQuickConnect(secret: String) async throws -> Bool
    func authenticateWithQuickConnect(secret: String) async throws -> SignedInUser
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

/// What a sign-in answers with. That is the profile that signed in and the token its requests carry.
nonisolated struct SignedInUser: Sendable {
    let user: UserProfile
    let accessToken: String
}

/// A Quick Connect start. It holds the code the person types on another device, and the secret this
/// device polls with until that device approves it.
nonisolated struct QuickConnectCode: Sendable {
    let secret: String
    let code: String
}
