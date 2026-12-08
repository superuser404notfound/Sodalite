import Foundation

/// plex.tv accounts on this device: the import after "Sign in with Plex", Home users and their
/// PINs, the token refresh, the connection refresh and signing an account out.
///
/// Several plex.tv accounts can hold profiles on one server, so everything here acts on one
/// account's profiles (`RememberedUser.accountID == "plex:<id>"`) and leaves the others alone.
/// Like a Silo account's, Plex profiles never sync and their removal writes no tombstone.
extension DependencyContainer {

    var plexAccounts: PlexAccountStore { PlexAccountStore(keychain: keychainService) }

    func plexAccountClient() -> PlexAccountClient {
        plexAccountClientOverride?() ?? makePlexAccountClient()
    }

    // MARK: - Import

    /// Stores the account, adds or updates a record for every server in `servers` (a record already
    /// known by its `machineIdentifier`, from iCloud too, is updated in place) and remembers the
    /// account's profiles on them:
    /// - the account itself on every server, with that server's `accessToken`;
    /// - a Home user without PIN on the servers its own `resources` answer lists, with its own token
    ///   for each (switched to without a PIN here);
    /// - a Home user with PIN on every server, locked and without a token. Entering it asks the PIN
    ///   and checks the server (`unlockPlexProfile`).
    /// Only this account's profiles on these servers are replaced. Ends by raising the who's-watching
    /// picker of the first owned server, else of the first one.
    func importPlexAccount(token: PlexAccountToken, servers: [PlexResource], homeUsers: [PlexHomeUser]) async throws {
        let client = plexAccountClient()
        let previous = plexAccounts.load(token.accountID)
        let profileAccountID = PlexAccountRecord.profileAccountID(token.accountID)

        var records: [(server: JellyfinServer, resource: PlexResource)] = []
        for resource in servers {
            if let server = JellyfinServer(plexResource: resource) {
                records.append((server, resource))
            } else {
                sessionNote("plex.tv lists \(resource.name) [\(resource.clientIdentifier.prefix(8))] without a connection to try; not added.")
            }
        }

        // The account first: plex.tv lists it in `home/users` too (measured, also without a Home),
        // but a token whose account is missing there still gets its own profile.
        struct Person { let id, uuid, name: String; let thumb: URL?; let isProtected: Bool }
        var people = homeUsers.map { Person(id: $0.id, uuid: $0.uuid, name: $0.title, thumb: $0.thumb, isProtected: $0.protected) }
        if let index = people.firstIndex(where: { $0.id == token.accountID }) {
            people.insert(people.remove(at: index), at: 0)
        } else {
            people.insert(Person(id: token.accountID, uuid: "", name: previous?.name ?? "Plex", thumb: nil, isProtected: false), at: 0)
        }

        var members: [PlexAccountRecord.Member] = []
        var imported: [String: [RememberedUser]] = [:]
        let now = Date.now
        for (offset, person) in people.enumerated() {
            var member = PlexAccountRecord.Member(id: person.id, uuid: person.uuid, name: person.name,
                                                  isProtected: person.isProtected,
                                                  userToken: previous?.member(person.id)?.userToken)
            func profile(_ token: String, on server: JellyfinServer) -> RememberedUser {
                RememberedUser(id: person.id, serverID: server.id, name: person.name,
                               imageTag: person.thumb?.absoluteString, token: token,
                               addedAt: now.addingTimeInterval(-Double(offset)),
                               accountID: profileAccountID, pinLocked: person.isProtected ? true : nil)
            }
            if person.isProtected {
                // Listed without asking the PIN; the first entry checks the access (spec 5.4).
                for record in records { imported[record.server.id, default: []].append(profile("", on: record.server)) }
            } else if person.id == token.accountID {
                member.userToken = nil
                for record in records {
                    guard let serverToken = record.resource.accessToken else { continue }
                    imported[record.server.id, default: []].append(profile(serverToken, on: record.server))
                }
            } else {
                do {
                    guard case .switched(let userToken) = try await client.switchUser(uuid: person.uuid, pin: nil, token: token.token)
                    else { throw PlexAccountError.unexpectedAnswer }
                    member.userToken = userToken
                    let own = try await client.servers(token: userToken)
                    for record in records {
                        guard let serverToken = own.first(where: { $0.clientIdentifier == record.server.id })?.accessToken
                        else { continue }
                        imported[record.server.id, default: []].append(profile(serverToken, on: record.server))
                    }
                } catch {
                    sessionNote("could not switch to the Plex Home user \(person.name): \(error); left out.")
                }
            }
            members.append(member)
        }

        let record = PlexAccountRecord(
            accountID: token.accountID,
            name: people.first?.name ?? previous?.name ?? "Plex",
            token: token,
            members: members)
        try plexAccounts.save(record)

        for (server, _) in records {
            try addServer(server)
            storePlexProfiles(imported[server.id] ?? [], accountID: profileAccountID, serverID: server.id)
            cloudSyncMarkServer(server.id)
        }
        refreshSessionRegistry()
        sessionNote("signed in to plex.tv: \(records.count) server(s), \(people.count) Home user(s).")

        let first = records.first { $0.resource.owned == true } ?? records.first
        if let first { appState?.pendingProfilePickerServerID = first.server.id }
    }

    /// Replaces the account's profiles on one server with `profiles` and leaves every other
    /// account's alone. A session this device holds as one of them moves to the new token; one
    /// that names a profile the account no longer has here is cleared.
    private func storePlexProfiles(_ profiles: [RememberedUser], accountID: String, serverID: String) {
        let stored = listRememberedUsers(serverID: serverID)
        let fresh = profiles.map { profile -> RememberedUser in
            // A PIN user unlocked here before keeps its token; it still asks every time.
            guard profile.token.isEmpty,
                  let earlier = stored.first(where: { $0.id == profile.id && $0.accountID == accountID }),
                  !earlier.token.isEmpty
            else { return profile }
            return profile.withToken(earlier.token)
        }
        var users = stored.filter { user in user.accountID != accountID && !fresh.contains { $0.id == user.id } }
        users.append(contentsOf: fresh)
        if users.isEmpty {
            try? keychainService.delete(for: KeychainKeys.rememberedUsers(serverID: serverID))
        } else if let data = try? JSONEncoder().encode(users) {
            try? keychainService.save(data, for: KeychainKeys.rememberedUsers(serverID: serverID))
        }
        var forgotten = listForgottenUsers(serverID: serverID)
        for profile in fresh { forgotten.removeValue(forKey: profile.id) }
        setForgottenUsers(forgotten, serverID: serverID)

        guard let slotUserID = try? keychainService.loadString(for: KeychainKeys.userID(serverID: serverID)),
              stored.contains(where: { $0.id == slotUserID && $0.accountID == accountID })
        else { return }
        if let entry = fresh.first(where: { $0.id == slotUserID }), !entry.token.isEmpty {
            try? keychainService.save(entry.token, for: KeychainKeys.accessToken(serverID: serverID))
            if activeServer?.id == serverID { liveConnection.accessToken = entry.token }
        } else if activeServer?.id != serverID {
            try? keychainService.delete(for: KeychainKeys.accessToken(serverID: serverID))
            try? keychainService.delete(for: KeychainKeys.userID(serverID: serverID))
        }
    }

    // MARK: - Entering a profile

    /// A Plex profile ready to be entered. One without a Home PIN is ready as it is; one with a PIN
    /// asks it every time and is entered with the token plex.tv hands out for it. nil when the
    /// viewer cancelled, or the user has no access to this server (the profile is then gone from
    /// it and `AppState.plexNoAccessProfileName` names it for the picker).
    func preparePlexProfile(_ user: RememberedUser, server: JellyfinServer) async -> RememberedUser? {
        guard user.asksServerPIN else { return user }
        let ref = ProfileRef(serverID: server.id, userID: user.id)
        let unlocked = await parentalGate.challengeServerPIN(for: ref) { [weak self] pin in
            guard let self else { return .failed }
            return await self.unlockPlexProfile(user.id, server: server, pin: pin)
        }
        guard unlocked else { return nil }
        return listRememberedUsers(serverID: server.id).first { $0.id == user.id }
    }

    /// Checks a Home PIN through plex.tv's switch, then whether the user's own `resources` list this
    /// server. Right PIN and access: the profile's token becomes the user's token for this server.
    /// Right PIN without access: the profile leaves this server only, without a tombstone.
    func unlockPlexProfile(_ profileID: String, server: JellyfinServer, pin: String) async -> ServerPINCheck {
        guard let entry = listRememberedUsers(serverID: server.id).first(where: { $0.id == profileID }),
              let bareID = PlexAccountRecord.bareAccountID(of: entry.accountID),
              let account = await validPlexAccount(bareID)
        else { return .failed }
        let service = PlexAuthService(serverID: server.id, accountClient: plexAccountClient(), account: account)
        do {
            switch try await service.unlock(profileID: profileID, pin: pin) {
            case .unlocked(let serverToken, let userToken):
                if let current = listRememberedUsers(serverID: server.id).first(where: { $0.id == profileID }) {
                    try? storeAccountEntry(current.withToken(serverToken))
                }
                var updated = account
                if let index = updated.members.firstIndex(where: { $0.id == profileID }) {
                    updated.members[index].userToken = userToken
                    try? plexAccounts.save(updated)
                }
                return .unlocked
            case .wrong:
                return .wrong
            case .lockedOut(let retryAfter):
                let seconds = (retryAfter ?? .seconds(60)).components.seconds
                return .lockedOut(until: Date.now.addingTimeInterval(TimeInterval(seconds)))
            }
        } catch PlexAccessError.noAccessToServer {
            sessionNote("the Plex Home user \(entry.name) has no access to \(server.name); removing the profile there.")
            try? forgetUser(id: profileID, serverID: server.id, tombstone: false)
            appState?.plexNoAccessProfileName = entry.name
            return .noAccess
        } catch PlexAccountError.ended {
            endPlexAccount(bareID, refused: true)
            return .failed
        } catch {
            return .failed
        }
    }

    // MARK: - Refresh

    /// The account's record with a token that lives at least another day: a Plex JWT lives seven,
    /// and one inside its last day is renewed first. A refusal ends the account here and answers
    /// nil; a failure that says nothing about the account keeps the old token.
    func validPlexAccount(_ accountID: String, now: Date = .now) async -> PlexAccountRecord? {
        guard var record = plexAccounts.load(accountID) else { return nil }
        guard let expiresAt = record.token.expiresAt, expiresAt.timeIntervalSince(now) < 24 * 3600 else { return record }
        do {
            record.token = try await plexAccountClient().refresh(record.token)
            try? plexAccounts.save(record)
            sessionNote("the plex.tv account \(accountID) renewed its sign-in.")
            return record
        } catch PlexAccountError.ended {
            endPlexAccount(accountID, refused: true)
            return nil
        } catch {
            sessionNote("the plex.tv account \(accountID) could not renew its sign-in now: \(error)")
            return record
        }
    }

    /// Every stored account whose token runs out within a day. At launch and on every foreground.
    func refreshPlexAccounts(now: Date = .now) async {
        for accountID in plexAccounts.accountIDs {
            _ = await validPlexAccount(accountID, now: now)
        }
    }

    /// The token refresh, then the connection refresh when it is due.
    func runPlexForegroundWork() async {
        guard !plexAccounts.accountIDs.isEmpty else { return }
        await refreshPlexAccounts()
        await refreshPlexConnectionsIfDue()
    }

    // MARK: - Connections

    /// What the route pass asks when none of a Plex record's connections answered: the test seam
    /// when it is set, else plex.tv.
    func refreshedPlexConnections(for server: JellyfinServer) async -> [PlexConnection]? {
        if let plexConnectionRefresh { return await plexConnectionRefresh(server) }
        return await plexConnectionsFromAccounts(for: server)
    }

    /// The server's connections as plex.tv lists them now, asked with the plex.tv token of the
    /// profile this device is signed in as there (a Home user's own token for a Home user), else of
    /// any account with a profile on it. Never a server token: those go to the server only.
    func plexConnectionsFromAccounts(for server: JellyfinServer) async -> [PlexConnection]? {
        guard server.backend == .plex else { return nil }
        let remembered = listRememberedUsers(serverID: server.id)
        let slotUserID = try? keychainService.loadString(for: KeychainKeys.userID(serverID: server.id))
        let ordered = remembered.filter { $0.id == slotUserID } + remembered.filter { $0.id != slotUserID }
        for profile in ordered {
            guard let bareID = PlexAccountRecord.bareAccountID(of: profile.accountID),
                  let account = await validPlexAccount(bareID)
            else { continue }
            let token = account.plexToken(forProfile: profile.id) ?? account.token.token
            guard let resources = try? await plexAccountClient().servers(token: token) else { return nil }
            return resources.first { $0.clientIdentifier == server.id }?.connections.map(PlexConnection.init)
        }
        return nil
    }

    /// Writes new connections onto a stored Plex record. They travel through iCloud like the rest
    /// of the record, so the record is marked. nil when nothing changed.
    @discardableResult
    func storeRefreshedPlexConnections(_ connections: [PlexConnection], serverID: String) -> JellyfinServer? {
        guard !connections.isEmpty,
              let stored = listKnownServers().first(where: { $0.id == serverID }) ?? appState?.activeServer.flatMap({ $0.id == serverID ? $0 : nil }),
              stored.backend == .plex,
              stored.plexConnections != connections
        else { return nil }
        let updated = storePlexRecord(stored.withPlexConnections(connections))
        cloudSyncMarkServer(serverID)
        return updated
    }

    /// At most every ten minutes on a foreground (spec 5.3): one `resources` per account, and every
    /// known Plex record it lists takes the connections plex.tv names now. A changed active record
    /// gets a new route pass.
    func refreshPlexConnectionsIfDue(now: Date = .now) async {
        if let last = lastPlexConnectionRefresh, now.timeIntervalSince(last) < 600 { return }
        lastPlexConnectionRefresh = now
        var activeChanged = false
        for accountID in plexAccounts.accountIDs {
            guard let account = await validPlexAccount(accountID, now: now),
                  let resources = try? await plexAccountClient().servers(token: account.token.token)
            else { continue }
            for resource in resources {
                let connections = resource.connections.map(PlexConnection.init)
                if storeRefreshedPlexConnections(connections, serverID: resource.clientIdentifier) != nil,
                   activeServer?.id == resource.clientIdentifier {
                    activeChanged = true
                }
            }
        }
        if activeChanged { scheduleRouteResolve() }
    }

    // MARK: - Signing out

    /// Sign Out of one plex.tv account in Settings: its profiles leave every server, then the
    /// account itself; a server left without any profile goes too. Other accounts keep theirs.
    func signOutPlexAccount(_ accountID: String) {
        endPlexAccount(accountID, refused: false)
    }

    /// Removes everything of one plex.tv account on this device, once: every profile on every
    /// server (no tombstone, the account may be signed in elsewhere), the session when it is one of
    /// them, the keychain item, and each server this leaves without a profile (on this device only).
    /// `refused` says plex.tv ended it, which the picker then tells the viewer.
    func endPlexAccount(_ accountID: String, refused: Bool) {
        let profileAccountID = PlexAccountRecord.profileAccountID(accountID)
        let hadRecord = plexAccounts.load(accountID) != nil
        plexAccounts.remove(accountID)
        var reroute = false
        var removed = 0
        for server in listKnownServers() {
            let mine = listRememberedUsers(serverID: server.id).filter { $0.accountID == profileAccountID }
            guard !mine.isEmpty else { continue }
            removed += mine.count
            let slotUserID = try? keychainService.loadString(for: KeychainKeys.userID(serverID: server.id))
            let isActive = activeServer?.id == server.id
            var endsSession = false
            for profile in mine where profile.id != slotUserID {
                try? forgetUser(id: profile.id, serverID: server.id, tombstone: false)
            }
            if let slotUserID, let profile = mine.first(where: { $0.id == slotUserID }) {
                if isActive {
                    dropActiveProfile(serverID: server.id, userID: slotUserID, tombstone: false)
                    if refused { appState?.rejectedProfileName = profile.name }
                    endsSession = true
                } else {
                    try? forgetUser(id: profile.id, serverID: server.id, tombstone: false)
                    try? keychainService.delete(for: KeychainKeys.accessToken(serverID: server.id))
                    try? keychainService.delete(for: KeychainKeys.userID(serverID: server.id))
                    sessionRegistry.mute(serverID: server.id)
                }
            }
            if listRememberedUsers(serverID: server.id).isEmpty {
                // On this device only: another device may hold another account's profiles there.
                // Removing the active server routes by itself.
                try? removeServer(id: server.id, publishesRemoval: false)
            } else if endsSession {
                reroute = true
            }
        }
        guard hadRecord || removed > 0 else { return }
        sessionNote("the plex.tv account \(accountID) \(refused ? "was signed out by plex.tv" : "signed out"); removed \(removed) profile(s).")
        refreshSessionRegistry()
        if reroute { requestSessionReroute() }
    }
}
