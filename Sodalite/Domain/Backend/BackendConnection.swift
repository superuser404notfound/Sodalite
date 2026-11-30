import Foundation

/// The address, token and route gate a backend's requests go out with. The route resolve, the
/// gate's reset and every session write reach a server through this, whatever backend talks to it.
@MainActor
protocol BackendConnection: AnyObject {
    var baseURL: URL? { get set }
    var accessToken: String? { get set }
    /// Holds credentials back from a LAN address that has not proved it is this server (audit NET-201).
    var routeGate: RouteGate? { get set }
    /// `baseURL` once credentials may go there, nil before.
    var verifiedBaseURL: URL? { get }
    /// `accessToken` for a URL built on the spot, nil while the address has not proved itself.
    var verifiedAccessToken: String? { get }
    /// The address a request may go to now. Waits at the gate, and throws when it refuses.
    func admittedBaseURL() async throws -> URL
    /// Hands every token this connection receives to the log redactors.
    var onAccessTokenSet: ((String) -> Void)? { get set }
    /// What the session mirror and Combine read about this server. A backend copies whatever
    /// detail of the record it acts on (a dialect, say) here.
    func adopt(_ server: JellyfinServer)
    /// The rest of a session on a server where one account holds several profiles: which profile
    /// the requests speak for and what keeps the account signed in. Ignored where every user signs
    /// in alone.
    func adoptAccount(_ credentials: AccountCredentials)
    /// Fires after the connection renewed its account tokens by itself, so the container can store
    /// them. The connection already uses them; nobody should write them back into it.
    var onAccountTokensRefreshed: ((RefreshedAccountTokens) -> Void)? { get set }
    /// Fires when the server refused to renew them: the account's session is over.
    var onAccountSessionEnded: (() -> Void)? { get set }
}

extension BackendConnection {
    func adoptAccount(_ credentials: AccountCredentials) {}

    var onAccountTokensRefreshed: ((RefreshedAccountTokens) -> Void)? {
        get { nil }
        set {}
    }

    var onAccountSessionEnded: (() -> Void)? {
        get { nil }
        set {}
    }
}

/// See `BackendConnection.adoptAccount`. nil leaves nothing out: a profile without a PIN has no
/// profile token.
nonisolated struct AccountCredentials: Sendable, Equatable {
    var profileID: String?
    var profileToken: String?
    var refreshToken: String?
}

/// A renewed token pair.
nonisolated struct RefreshedAccountTokens: Sendable, Equatable {
    let accessToken: String
    let refreshToken: String
}
