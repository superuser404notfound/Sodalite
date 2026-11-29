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
}
