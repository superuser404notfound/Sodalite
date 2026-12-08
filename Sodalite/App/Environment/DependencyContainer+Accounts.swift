import Foundation

/// Sessions on a server where one account holds several profiles (Silo). Every profile of the
/// account is a remembered user of that server; all of them carry the account's access token, the
/// refresh token lives once per server (`KeychainKeys.siloRefreshToken`), and a PIN profile adds
/// the proof it was last unlocked with. Only this file and the session writes it calls read or
/// write those items.
extension DependencyContainer {

    // MARK: - Credentials

    /// What a connection to `server` needs besides the access token, nil for a server where every
    /// user signs in alone. `userID` defaults to this device's session pointer for the server.
    func accountCredentials(for server: JellyfinServer, userID: String? = nil) -> AccountCredentials? {
        guard server.backend == .silo else { return nil }
        let profileID = userID ?? (try? keychainService.loadString(for: KeychainKeys.userID(serverID: server.id)))
        let entry = profileID.flatMap { id in listRememberedUsers(serverID: server.id).first { $0.id == id } }
        return AccountCredentials(
            profileID: profileID,
            profileToken: entry?.profileToken,
            refreshToken: try? keychainService.loadString(for: KeychainKeys.siloRefreshToken(serverID: server.id))
        )
    }

    /// Listens for the tokens a connection renews and for the end of its account session. `serverID`
    /// nil is the live connection, which belongs to whichever server is active when it reports.
    func wireAccountHooks(_ connection: any BackendConnection, serverID: String?) {
        connection.onAccountTokensRefreshed = { [weak self, weak connection] tokens in
            guard let self, let id = serverID ?? self.activeServer?.id else { return }
            self.siloTokensRefreshed(serverID: id, tokens: tokens, source: connection)
        }
        connection.onAccountSessionEnded = { [weak self] in
            guard let self, let id = serverID ?? self.activeServer?.id else { return }
            self.siloSessionEnded(serverID: id)
        }
        // The live connection's Plex hooks are bound to its server in `pointLive`.
        if let plex = connection as? PlexClient, let serverID { wirePlexHooks(plex, serverID: serverID) }
    }

    /// A connection on `serverID` renewed the account's tokens. Every place that holds them takes
    /// the new pair: the keychain, every remembered profile of the account, the live connection
    /// and a Combine secondary on that server, and the Top Shelf mirror. `source` already uses
    /// them and is left alone, because writing its own token back would move its session and drop
    /// the retry that is waiting for this refresh.
    func siloTokensRefreshed(serverID: String, tokens: RefreshedAccountTokens, source: (any BackendConnection)? = nil) {
        try? keychainService.save(tokens.refreshToken, for: KeychainKeys.siloRefreshToken(serverID: serverID))
        if (try? keychainService.loadString(for: KeychainKeys.accessToken(serverID: serverID))) != nil {
            try? keychainService.save(tokens.accessToken, for: KeychainKeys.accessToken(serverID: serverID))
        }
        let remembered = listRememberedUsers(serverID: serverID)
        let rewritten = remembered.map { $0.isAccountProfile ? $0.withToken(tokens.accessToken) : $0 }
        if rewritten != remembered, let data = try? JSONEncoder().encode(rewritten) {
            try? keychainService.save(data, for: KeychainKeys.rememberedUsers(serverID: serverID))
        }

        let isActive = activeServer?.id == serverID
        if isActive, liveConnection !== source {
            liveConnection.accessToken = tokens.accessToken
            if let server = activeServer, let account = accountCredentials(for: server) {
                liveConnection.adoptAccount(account)
            }
        }
        if let secondary = sessionRegistry.secondary(serverID: serverID) {
            if secondary.connection !== source, let server = secondary.server {
                secondary.connection.accessToken = tokens.accessToken
                if let account = accountCredentials(for: server, userID: secondary.userID) {
                    secondary.connection.adoptAccount(account)
                }
            }
            sessionRegistry.adoptRefreshedToken(tokens.accessToken, serverID: serverID)
        }
        // The extension sends the mirror's token, so it follows the renewal. Only a mirror this
        // session already wrote, for an address that proved itself.
        if isActive, let server = activeServer, let url = mirroredSessionURL {
            rewriteSessionMirror(server: server, resolvedURL: url)
        }
        sessionNote("the account on \(serverID.prefix(8)) renewed its sign-in.")
    }

    /// The server refused to renew the account's session, so every profile of it is signed out
    /// here. Up to six requests can fail on the same refused refresh at once, so this acts on the
    /// first report and finds nothing left to do on the others.
    func siloSessionEnded(serverID: String) {
        endAccountSession(serverID: serverID, refused: true)
    }

    /// Everything of the account on `serverID` leaves this device: its refresh token, every profile,
    /// and the session when it was signed in as one of them. `refused` says the server ended it,
    /// which the picker then tells the viewer; a deliberate sign-out says nothing.
    func endAccountSession(serverID: String, refused: Bool) {
        let accountProfiles = listRememberedUsers(serverID: serverID).filter(\.isAccountProfile)
        let hasRefreshToken = (try? keychainService.loadString(for: KeychainKeys.siloRefreshToken(serverID: serverID))) != nil
        guard hasRefreshToken || !accountProfiles.isEmpty else { return }
        try? keychainService.delete(for: KeychainKeys.siloRefreshToken(serverID: serverID))

        let activeUserID = activeServer?.id == serverID
            ? (try? keychainService.loadString(for: KeychainKeys.userID(serverID: serverID)))
            : nil
        let activeName = accountProfiles.first { $0.id == activeUserID }?.name
        sessionNote("the account on \(serverID.prefix(8)) \(refused ? "was signed out by the server" : "signed out"); removing its \(accountProfiles.count) profile(s).")
        // No tombstones: the same account signed in on another device keeps its profiles (review I2).
        for profile in accountProfiles where profile.id != activeUserID {
            try? forgetUser(id: profile.id, serverID: serverID, tombstone: false)
        }
        if let activeUserID {
            dropActiveProfile(serverID: serverID, userID: activeUserID, tombstone: false)
            if refused { appState?.rejectedProfileName = activeName }
            requestSessionReroute()
        } else {
            // This device's own slot for the server holds the same dead account token.
            try? keychainService.delete(for: KeychainKeys.accessToken(serverID: serverID))
            try? keychainService.delete(for: KeychainKeys.userID(serverID: serverID))
            sessionRegistry.mute(serverID: serverID)
            refreshSessionRegistry()
        }
    }

    // MARK: - Sign-in

    /// Finishes an account sign-in. Every profile of the account becomes a remembered user of the
    /// server at once, all on the account's token. One account per server per device, so the
    /// profiles of another account on this server leave first (without a tombstone: that account
    /// may be signed in on another device).
    ///
    /// `enter` true makes `signedIn.user` the session, which a device login does with the profile its
    /// approver picked. False leaves the session alone, and the caller shows the server's
    /// who's-watching picker, which is how a password sign-in ends (spec 5.5).
    ///
    /// A new login session voids every profile token of the earlier one, so only a proof issued with
    /// this sign-in is kept (review M1).
    func saveAccountSession(server: JellyfinServer, signedIn: SignedInUser, profiles: [UserProfile], enter: Bool) throws {
        guard let account = signedIn.account else {
            try saveSession(server: server, user: signedIn.user, token: signedIn.accessToken)
            return
        }
        // Several plex.tv accounts may hold profiles on one Plex server (spec 5.4); only Silo keeps
        // one account per server.
        for other in listRememberedUsers(serverID: server.id)
        where server.backend != .plex && other.isAccountProfile && other.accountID != account.accountID {
            try? forgetUser(id: other.id, serverID: server.id, tombstone: false)
        }
        noteSiloMoveProfiles(profiles + [signedIn.user], accountName: account.username, serverID: server.id)
        try addServer(server)
        try keychainService.save(account.refreshToken, for: KeychainKeys.siloRefreshToken(serverID: server.id))

        var all = profiles
        if !all.contains(where: { $0.id == signedIn.user.id }) { all.append(signedIn.user) }
        let now = Date.now
        let imported = all.enumerated().map { offset, profile in
            RememberedUser(
                id: profile.id,
                serverID: server.id,
                name: profile.name,
                imageTag: Self.storedAvatar(profile.avatar),
                token: signedIn.accessToken,
                // Signing in is the deliberate act that outranks an earlier removal, and the
                // server's order stays: first on top, the picker sorts newest first.
                addedAt: now.addingTimeInterval(-Double(offset)),
                profileToken: enter && profile.id == signedIn.user.id ? account.profileToken : nil,
                accountID: account.accountID,
                pinLocked: profile.hasPassword == true ? true : nil
            )
        }
        var users = listRememberedUsers(serverID: server.id).filter { user in !imported.contains { $0.id == user.id } }
        users.append(contentsOf: imported)
        try keychainService.save(try JSONEncoder().encode(users), for: KeychainKeys.rememberedUsers(serverID: server.id))
        var forgotten = listForgottenUsers(serverID: server.id)
        for profile in imported { forgotten.removeValue(forKey: profile.id) }
        setForgottenUsers(forgotten, serverID: server.id)

        if enter {
            try saveSession(server: server, user: signedIn.user, token: signedIn.accessToken)
            return
        }
        // A session this device already holds on the server moves to the new login: its own
        // tokens and proof belong to the old one. A slot naming a profile the account no longer
        // has is cleared.
        if let slotUserID = try? keychainService.loadString(for: KeychainKeys.userID(serverID: server.id)) {
            if imported.contains(where: { $0.id == slotUserID }) {
                siloTokensRefreshed(serverID: server.id,
                                    tokens: RefreshedAccountTokens(accessToken: signedIn.accessToken,
                                                                   refreshToken: account.refreshToken))
            } else {
                try? keychainService.delete(for: KeychainKeys.accessToken(serverID: server.id))
                try? keychainService.delete(for: KeychainKeys.userID(serverID: server.id))
            }
        }
        refreshSessionRegistry()
        cloudSyncMarkServer(server.id)
    }

    // MARK: - Entering a profile

    /// A backend for an account profile on its own connection, for the account-wide reads the
    /// picker makes before the profile is entered. It renews tokens like any other.
    func makeAccountBackend(for server: JellyfinServer, user: RememberedUser) -> any MediaBackend {
        let backend = makeSignInBackend(for: server, token: user.token)
        if let account = accountCredentials(for: server, userID: user.id) {
            backend.connection.adoptAccount(account)
        }
        wireAccountHooks(backend.connection, serverID: server.id)
        return backend
    }

    /// The remembered account profile ready to be entered: its PIN asked and its proof stored when
    /// the server wants one. nil when the viewer cancelled the PIN or the server could not be asked.
    /// The PIN state is read fresh, so a PIN set on another device is asked for here too.
    func prepareAccountProfile(_ user: RememberedUser, server: JellyfinServer) async -> RememberedUser? {
        guard user.isAccountProfile else { return user }
        // A Plex Home user: plex.tv checks the PIN, and the server's token comes from plex.tv.
        if server.backend == .plex { return await preparePlexProfile(user, server: server) }
        let backend = makeAccountBackend(for: server, user: user)
        await resolveSignInRoute(for: server, backend: backend)
        var current = user
        if let fresh = try? await backend.auth.listProfiles().first(where: { $0.id == user.id }) {
            current.pinLocked = fresh.hasPassword == true ? true : nil
            if !current.asksServerPIN { current.profileToken = nil }
            if current != user { try? storeAccountEntry(current) }
        }
        guard current.asksServerPIN else { return current }
        let ref = ProfileRef(serverID: server.id, userID: user.id)
        let unlocked = await parentalGate.challengeServerPIN(for: ref) { [weak self] pin in
            guard let self else { return .failed }
            return await self.unlockAccountProfile(user.id, server: server, pin: pin, backend: backend)
        }
        guard unlocked else { return nil }
        return listRememberedUsers(serverID: server.id).first { $0.id == user.id }
    }

    /// Checks a profile's server PIN and keeps the proof it answers with on the remembered entry.
    func unlockAccountProfile(_ profileID: String, server: JellyfinServer, pin: String,
                              backend: any MediaBackend) async -> ServerPINCheck {
        do {
            switch try await backend.auth.verifyPIN(profileID: profileID, pin: pin) {
            case .unlocked(let token, _):
                if var entry = listRememberedUsers(serverID: server.id).first(where: { $0.id == profileID }) {
                    entry.profileToken = token
                    try? storeAccountEntry(entry)
                }
                return .unlocked
            case .wrong:
                return .wrong
            case .lockedOut(let retryAfter):
                return .lockedOut(until: Date.now.addingTimeInterval(TimeInterval(retryAfter.components.seconds)))
            }
        } catch {
            return .failed
        }
    }

    /// Rewrites one remembered entry in place, without the sign-in side effects of `rememberUser`.
    func storeAccountEntry(_ entry: RememberedUser) throws {
        var users = listRememberedUsers(serverID: entry.serverID)
        guard let index = users.firstIndex(where: { $0.id == entry.id }) else { return }
        users[index] = entry
        try keychainService.save(try JSONEncoder().encode(users), for: KeychainKeys.rememberedUsers(serverID: entry.serverID))
    }
}

/// What the server said about a PIN typed at a server-side profile lock.
enum ServerPINCheck: Equatable {
    case unlocked
    case wrong
    case lockedOut(until: Date)
    /// The server could not be asked; nothing was decided.
    case failed
    /// The PIN was right, but the profile has no access to this server, so it was removed there.
    /// The pad closes and the picker says why.
    case noAccess
}
