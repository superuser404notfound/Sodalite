import Foundation

protocol AuthBackend: Sendable {
    func login(username: String, password: String) async throws -> SignedInUser
    func initiateQuickConnect() async throws -> QuickConnectCode
    func checkQuickConnect(secret: String) async throws -> Bool
    func authenticateWithQuickConnect(secret: String) async throws -> SignedInUser
    func getPublicUsers() async throws -> [UserProfile]
    /// The profiles a sign-in may enter. On a server where every user signs in alone this is the
    /// login screen's user list; on a server where one account holds several profiles it is that
    /// account's profiles, and it needs the account's token.
    func listProfiles() async throws -> [UserProfile]
    /// Checks a profile's own server-side PIN. A wrong PIN is an answer, not an error.
    func verifyPIN(profileID: String, pin: String) async throws -> ProfileUnlock
    /// `userID` is the profile the token belongs to. Some servers answer from the token alone,
    /// others need the id.
    func getCurrentUser(userID: String) async throws -> UserProfile
    /// The ids of every user the server knows. On Emby, where only an admin may list users, it is
    /// the subset of `candidateIDs` that still exists.
    func getAllUserIDs(candidateIDs: [String]) async throws -> [String]
    /// Ends the session the client's token belongs to, on the server. Sign out on all devices runs
    /// it on a backend of its own that carries the profile's token.
    func revokeCurrentSession() async throws
}

extension AuthBackend {
    func listProfiles() async throws -> [UserProfile] { try await getPublicUsers() }

    /// A server without profile PINs has nothing to check.
    func verifyPIN(profileID: String, pin: String) async throws -> ProfileUnlock {
        throw BackendFeatureUnavailable()
    }
}

/// What a server answered a profile PIN with.
nonisolated enum ProfileUnlock: Sendable, Equatable {
    /// `token` is the proof the profile's requests carry from now on, nil when the server needs none.
    case unlocked(token: String?, expires: Date?)
    case wrong
    /// Too many wrong PINs. The server takes no more until `retryAfter` has passed.
    case lockedOut(retryAfter: Duration)
}

/// What a sign-in answers with. That is the profile that signed in and the token its requests carry.
nonisolated struct SignedInUser: Sendable {
    let user: UserProfile
    let accessToken: String
    /// The account behind the profile, on a server where one account holds several profiles.
    /// nil where every user signs in alone.
    var account: SignedInAccount? = nil
}

/// An account that holds several profiles, and what keeps its session alive.
nonisolated struct SignedInAccount: Sendable, Equatable {
    let accountID: String
    let refreshToken: String
    /// The proof for `SignedInUser.user` when an approver already entered its PIN, nil otherwise.
    var profileToken: String? = nil
    /// The account's own sign-in name, when the server has one apart from its profiles.
    var username: String? = nil
}

/// A Quick Connect start. It holds the code the person types on another device, and the secret this
/// device polls with until that device approves it.
nonisolated struct QuickConnectCode: Sendable {
    let secret: String
    let code: String
    /// Where the person approves the sign-in, when the server names a page for it.
    var verificationURL: URL? = nil
    /// The page a scanned QR code opens, with the code filled in.
    var scanURL: URL?
    /// The code as the screen shows it.
    var displayCode: String
    /// How often the server wants to be asked, nil when it does not say.
    var pollInterval: Duration?

    init(secret: String, code: String, verificationURL: URL? = nil, scanURL: URL? = nil,
         displayCode: String? = nil, pollInterval: Duration? = nil) {
        self.secret = secret
        self.code = code
        self.verificationURL = verificationURL
        self.scanURL = scanURL ?? verificationURL
        self.displayCode = displayCode ?? code
        self.pollInterval = pollInterval
    }
}

/// A backend asked for something it does not offer (yet). Screens show it like any other failure.
nonisolated struct BackendFeatureUnavailable: LocalizedError, Sendable, Equatable {
    var errorDescription: String? {
        String(localized: "error.backendFeatureUnavailable",
               defaultValue: "This server does not offer that yet.")
    }
}
