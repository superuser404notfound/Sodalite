import Foundation

nonisolated enum PlexAccessError: Error, Equatable {
    /// The Home user's PIN was right, but plex.tv does not list this server for them.
    case noAccessToServer
}

/// What entering a PIN-protected Plex Home user answered, with both tokens it produced.
nonisolated enum PlexUnlock: Sendable, Equatable {
    /// `serverToken` is this server's `accessToken` for the user, `userToken` their plex.tv token.
    case unlocked(serverToken: String, userToken: String)
    case wrong
    case lockedOut(retryAfter: Duration?)
}

/// Enters a Plex Home user on one server: plex.tv checks the Home PIN by switching to the user,
/// and the user's own `resources` answer says whether this server is theirs and with which token.
/// Talks to plex.tv only; the server token it hands back is the only thing that reaches the server.
@MainActor
final class PlexAuthService {
    let serverID: String
    private let accountClient: PlexAccountClient
    private let account: PlexAccountRecord

    init(serverID: String, accountClient: PlexAccountClient, account: PlexAccountRecord) {
        self.serverID = serverID
        self.accountClient = accountClient
        self.account = account
    }

    func unlock(profileID: String, pin: String) async throws -> PlexUnlock {
        // A profile the stored account does not list says nothing about access; nothing is removed.
        guard let member = account.member(profileID), !member.uuid.isEmpty else {
            throw PlexAccountError.unexpectedAnswer
        }
        switch try await accountClient.switchUser(uuid: member.uuid, pin: pin, token: account.token.token) {
        case .wrongPIN:
            return .wrong
        case .lockedOut(let retryAfter):
            return .lockedOut(retryAfter: retryAfter)
        case .switched(let userToken):
            let servers: [PlexResource]
            do {
                servers = try await accountClient.servers(token: userToken)
            } catch PlexAccountError.ended, PlexAccountError.expired {
                // Refused is the token plex.tv just made for this user, not the account's. Passed on as
                // `ended` it signed the whole account out and took every profile with it.
                throw PlexAccountError.unexpectedAnswer
            }
            guard let token = servers.first(where: { $0.clientIdentifier == serverID })?.accessToken else {
                throw PlexAccessError.noAccessToServer
            }
            return .unlocked(serverToken: token, userToken: userToken)
        }
    }
}
