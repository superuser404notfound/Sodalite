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
    /// picker of `pickerServerID` (the server a discovery row or a typed address named) when the
    /// import holds it, else of the first owned server, else of the first one.
    func importPlexAccount(token: PlexAccountToken, servers: [PlexResource], homeUsers: [PlexHomeUser],
                           pickerServerID: String? = nil) async throws {
        for resource in servers { resource.connections.map(PlexConnection.init).forEach(LogHostAliases.register) }
        let client = plexAccountClient()
        let previous = plexAccounts.load(token.accountID)
        let profileAccountID = PlexAccountRecord.profileAccountID(token.accountID)

        var records: [(server: JellyfinServer, resource: PlexResource)] = []
        for resource in servers {
            if let server = JellyfinServer(plexResource: resource) {
                records.append((server, resource))
            } else {
                sessionNote("plex.tv lists \(LogName.server(resource.clientIdentifier)) without a connection to try; not added.")
            }
        }

        // The account first: plex.tv lists it in `home/users` too (measured, also without a Home),
        // but a token whose account is missing there still gets its own profile.
        struct Person { let id, uuid, name: String; let thumb: URL?; let isProtected: Bool }
        var people = homeUsers.map { Person(id: $0.id, uuid: $0.uuid, name: $0.title, thumb: $0.thumb, isProtected: $0.protected) }
        if let index = people.firstIndex(where: { $0.id == token.accountID }) {
            people.insert(people.remove(at: index), at: 0)
        } else {
            var name = previous?.name
            if name == nil { name = try? await client.accountName(token: token.token) }
            let fallback = String(localized: "plex.account.fallbackName", defaultValue: "Plex account")
            people.insert(Person(id: token.accountID, uuid: "", name: name ?? fallback, thumb: nil, isProtected: false), at: 0)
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
                    sessionNote("could not switch to the Plex Home user \(CloudSyncAccountTransition.fingerprint(person.uuid)): \(error); left out.")
                }
            }
            members.append(member)
        }

        let record = PlexAccountRecord(
            accountID: token.accountID,
            name: people[0].name,
            token: token,
            members: members,
            ownedServerIDs: PlexAccountRecord.ownedServerIDs(in: servers))
        try plexAccounts.save(record)

        var endedActiveSession = false
        for (server, _) in records {
            try storeImportedPlexRecord(server)
            if storePlexProfiles(imported[server.id] ?? [], accountID: profileAccountID, serverID: server.id) {
                endedActiveSession = true
            }
            cloudSyncMarkServer(server.id)
        }
        refreshSessionRegistry()
        if endedActiveSession { requestSessionReroute() }
        sessionNote("signed in to plex.tv: \(records.count) server(s), \(people.count) Home user(s).")

        let picked = records.first { $0.server.id == pickerServerID }
            ?? records.first { $0.resource.owned == true } ?? records.first
        if let picked { appState?.pendingProfilePickerServerID = picked.server.id }
    }

    /// A server record from this import. A record already known (another account's import, or
    /// iCloud) is updated where it stands in the list: owned stays owned when either account owns
    /// it, so a second account that only has a share does not turn it into "Shared by".
    private func storeImportedPlexRecord(_ server: JellyfinServer) throws {
        guard let stored = listKnownServers().first(where: { $0.id == server.id }) else {
            try addServer(server)
            return
        }
        let owned = stored.owned == true || server.owned == true
        let merged = server.fillingEmptyURLSlots(from: stored).withPlexOwnership(
            owned: owned ? true : (server.owned ?? stored.owned),
            sourceTitle: owned ? nil : (server.sourceTitle ?? stored.sourceTitle))
        try updateKnownServer(merged)
        appState?.updateActiveServer(merged)
    }

    /// Replaces the account's profiles on one server with `profiles` and leaves every other
    /// account's alone. A session this device holds as one of them moves to the new token; one
    /// that names a profile the account no longer has here ends (true when that was the active
    /// session, so the caller reroutes).
    ///
    /// Two plex.tv accounts of one Plex Home both list every member. A member another signed-in
    /// account already holds here stays with that account (R16): its server token is the same
    /// Plex user's either way, and re-keying it would move it under the later sign-in, whose
    /// sign-out would then take it from the first. The importing account's own profile is the
    /// exception: it always becomes this account's.
    private func storePlexProfiles(_ profiles: [RememberedUser], accountID: String, serverID: String) -> Bool {
        let stored = listRememberedUsers(serverID: serverID)
        // The importing account's own profile is always its own, whoever held it before.
        let ownID = PlexAccountRecord.bareAccountID(of: accountID)
        let heldElsewhere = Set(stored.filter { user in
            guard user.accountID != accountID, user.id != ownID,
                  let other = PlexAccountRecord.bareAccountID(of: user.accountID) else { return false }
            return plexAccounts.load(other) != nil
        }.map(\.id))
        let fresh = profiles.filter { !heldElsewhere.contains($0.id) }.map { profile -> RememberedUser in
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
        else { return false }
        if let entry = fresh.first(where: { $0.id == slotUserID }) {
            // A PIN user keeps the session it entered with; everyone else moves to the new token.
            guard !entry.token.isEmpty else { return false }
            try? keychainService.save(entry.token, for: KeychainKeys.accessToken(serverID: serverID))
            if activeServer?.id == serverID { liveConnection.accessToken = entry.token }
            return false
        }
        return endPlexSlot(slotUserID, serverID: serverID)
    }

    /// Removes one Plex profile from one server, no tombstone. When it is this device's session
    /// there, the session goes with it: on the active server the profile is dropped like a
    /// signed-out one (true, the caller reroutes), elsewhere the slot is cleared.
    @discardableResult
    private func removePlexProfile(_ id: String, serverID: String) -> Bool {
        let slotUserID = try? keychainService.loadString(for: KeychainKeys.userID(serverID: serverID))
        guard slotUserID == id else {
            try? forgetUser(id: id, serverID: serverID, tombstone: false)
            return false
        }
        return endPlexSlot(id, serverID: serverID)
    }

    private func endPlexSlot(_ id: String, serverID: String) -> Bool {
        if activeServer?.id == serverID {
            dropActiveProfile(serverID: serverID, userID: id, tombstone: false)
            return true
        }
        try? forgetUser(id: id, serverID: serverID, tombstone: false)
        try? keychainService.delete(for: KeychainKeys.accessToken(serverID: serverID))
        try? keychainService.delete(for: KeychainKeys.userID(serverID: serverID))
        sessionRegistry.mute(serverID: serverID)
        return false
    }

    // MARK: - Entering a profile

    /// A Plex profile ready to be entered. One without a Home PIN is ready as it is; one with a PIN
    /// asks it every time and is entered with the token plex.tv hands out for it. nil when the
    /// viewer cancelled, or the user has no access to this server (the profile is then gone from
    /// it and `AppState.plexNoAccessProfileName` names it for the picker).
    func preparePlexProfile(_ user: RememberedUser, server: JellyfinServer) async -> RememberedUser? {
        let current = await refreshPlexPINState(user, server: server)
        guard current.asksServerPIN else { return current }
        let ref = ProfileRef(serverID: server.id, userID: user.id)
        let unlocked = await parentalGate.challengeServerPIN(for: ref, length: Self.plexHomePINLength) { [weak self] pin in
            guard let self else { return .failed }
            return await self.unlockPlexProfile(user.id, server: server, pin: pin)
        }
        guard unlocked else { return nil }
        return listRememberedUsers(serverID: server.id).first { $0.id == user.id }
    }

    /// A Plex Home PIN has four digits, so the pad submits by itself.
    static let plexHomePINLength = 4

    /// The profile with its PIN state read fresh from plex.tv, so a PIN set on plex.tv after the
    /// import is asked for here too (the Silo rule, SHELL-202). A user who got a PIN loses the
    /// server token stored without one; a user whose PIN was removed enters without it once a token
    /// from an earlier entry is there. A read that fails keeps the stored state, so nobody is locked
    /// out offline and nobody is let in either.
    func refreshPlexPINState(_ user: RememberedUser, server: JellyfinServer) async -> RememberedUser {
        guard let bareID = PlexAccountRecord.bareAccountID(of: user.accountID),
              let account = await validPlexAccount(bareID),
              let fresh = try? await plexAccountClient().homeUsers(token: account.token.token)
                .first(where: { $0.id == user.id }),
              var current = listRememberedUsers(serverID: server.id).first(where: { $0.id == user.id })
        else { return user }
        if fresh.protected, !current.asksServerPIN {
            sessionNote("\(LogName.profile(current.id, serverID: server.id)) has a PIN now; asking it.")
            current = current.withToken("")
            current.pinLocked = true
            try? storeAccountEntry(current)
        } else if !fresh.protected, current.asksServerPIN, !current.token.isEmpty {
            current.pinLocked = nil
            try? storeAccountEntry(current)
        }
        // Read again: another writer (an unlock, a refresh, a renewal) may have stored the record
        // while plex.tv answered, and only this member's PIN state is this call's to change.
        if var latest = plexAccounts.load(bareID),
           let index = latest.members.firstIndex(where: { $0.id == user.id }),
           latest.members[index].isProtected != fresh.protected {
            latest.members[index].isProtected = fresh.protected
            if fresh.protected, user.id != latest.accountID { latest.members[index].userToken = nil }
            try? plexAccounts.save(latest)
        }
        return current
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
                // The record as it is now, not as it was before plex.tv answered: only this
                // member's user token is the unlock's to write.
                if var latest = plexAccounts.load(bareID),
                   let index = latest.members.firstIndex(where: { $0.id == profileID }) {
                    latest.members[index].userToken = userToken
                    try? plexAccounts.save(latest)
                }
                return .unlocked
            case .wrong:
                return .wrong
            case .lockedOut(let retryAfter):
                let seconds = (retryAfter ?? .seconds(60)).components.seconds
                return .lockedOut(until: Date.now.addingTimeInterval(TimeInterval(seconds)))
            }
        } catch PlexAccessError.noAccessToServer {
            sessionNote("\(LogName.profile(entry.id, serverID: server.id)) has no access to \(LogName.server(server.id)); removing the profile there.")
            if removePlexProfile(profileID, serverID: server.id) { requestSessionReroute() }
            appState?.plexNoAccessProfileName = entry.name
            return .noAccess
        } catch PlexAccountError.ended {
            endPlexAccount(bareID, refused: true)
            return .failed
        } catch {
            sessionNote("plex.tv could not check the PIN of \(LogName.profile(entry.id, serverID: server.id)): \(error)")
            return .failed
        }
    }

    // MARK: - The server's token

    /// What a Plex connection asks the container: the remembered profile `getCurrentUser` answers
    /// with, and a renewed server token after a 401 (`plexServerTokenRejected`). Both are bound to
    /// the server the client was built for, never to whichever server is active when they fire: a
    /// late 401 on a client from before a server switch must not fetch the new server's token
    /// (review R17). The live connection is wired in `pointLive`, the others in `wireAccountHooks`.
    func wirePlexHooks(_ client: PlexClient, serverID: String) {
        client.rememberedProfile = { [weak self] userID in
            guard let self,
                  let entry = self.listRememberedUsers(serverID: serverID).first(where: { $0.id == userID })
            else { return nil }
            let account = PlexAccountRecord.bareAccountID(of: entry.accountID).flatMap { self.plexAccounts.load($0) }
            return UserProfile(id: entry.id, name: entry.name, serverID: serverID, hasPassword: nil,
                               avatar: entry.avatar,
                               permissions: Self.plexPermissions(of: entry, serverID: serverID, account: account))
        }
        client.rememberedToken = { [weak self] userID in
            guard let self,
                  let token = self.listRememberedUsers(serverID: serverID).first(where: { $0.id == userID })?.token,
                  !token.isEmpty else { return nil }
            return token
        }
        client.onServerTokenRejected = { [weak self, weak client] rejected in
            guard let self, let client else { return .superseded }
            return await self.plexServerTokenRejected(rejected, by: client, serverID: serverID)
        }
        client.isRenewal = { [weak self] older, newer in
            self?.isPlexTokenRenewal(of: older, to: newer, serverID: serverID) ?? false
        }
    }

    /// The account's own profile on a server that account's own `resources` list as owned may edit
    /// metadata and run Live TV. The server record's `owned` is not asked: it is true when any
    /// account on this device (or on another one, through iCloud) owns the server, which would hand a
    /// friend signed in next to the owner the editor. The server refuses a Home user, admin or not,
    /// and a friend with 403 (measured), so they keep nil, as every Plex profile did before.
    nonisolated static func plexPermissions(of entry: RememberedUser, serverID: String,
                                            account: PlexAccountRecord?) -> ProfilePermissions? {
        guard let account, entry.id == account.accountID,
              PlexAccountRecord.bareAccountID(of: entry.accountID) == account.accountID,
              account.owns(serverID) else { return nil }
        return ProfilePermissions(
            isAdministrator: true, canDeleteContent: false, canManageLiveTv: true,
            canTranscodeVideo: true, canTranscodeAudio: true, allFolders: true, maxParentalRating: nil,
            blockedTags: [], allowedTags: [], blocksUnrated: [], canEditMetadata: true)
    }

    /// Whether `newer` follows `older` through the renewal ledger of `serverID`, one or more
    /// refetches on. A renewal stays with the profile it was asked for, so this is the same profile.
    func isPlexTokenRenewal(of older: String, to newer: String, serverID: String) -> Bool {
        guard let renewals = plexTokenRenewals[serverID] else { return false }
        var token = older
        var seen: Set<String> = [older]
        while let next = renewals[token], seen.insert(next).inserted {
            if next == newer { return true }
            token = next
        }
        return false
    }

    /// `client` on `serverID` was refused `rejected`. Renewals live here, not in the clients: one
    /// plex.tv round trip per refused token, whichever client on the server hit the 401 first, and
    /// the renewal is written into every holder (`storeRenewedPlexToken`, plus `client` when it
    /// still holds the refused token). A client that renewed before another one's 401 came back
    /// no longer cancels that request: the other one retries with the renewal (R18).
    ///
    /// `.renewed` only while `client` holds the renewal of the very token it sent. A client pointed
    /// at another profile, or emptied by a server switch, gets `.superseded` and nothing is asked
    /// (R17).
    func plexServerTokenRejected(_ rejected: String, by client: PlexClient, serverID: String) async -> PlexTokenRefetch {
        if plexTokenRenewals[serverID]?[rejected] == nil {
            guard client.accessToken == rejected else { return .superseded }
            let key = "\(serverID)|\(rejected)"
            let task: Task<PlexTokenRefetch, Never>
            if let running = plexTokenRefetches[key] {
                task = running
            } else {
                task = Task { await self.refetchPlexServerToken(serverID: serverID, rejected: rejected) }
                plexTokenRefetches[key] = task
            }
            let outcome = await task.value
            plexTokenRefetches[key] = nil
            guard case .renewed = outcome else { return outcome }
        }
        guard let fresh = plexTokenRenewals[serverID]?[rejected] else { return .unavailable }
        if client.accessToken == rejected { client.accessToken = fresh }
        return client.accessToken == fresh ? .renewed(fresh) : .superseded
    }

    /// The server refused `rejected` (spec 3): plex.tv is asked for the profile's server token again,
    /// with that profile's own plex.tv token (the account's, or a Home user's stored switch token).
    /// A new one goes into the renewal ledger and onto the remembered profile, the session slot, the
    /// live connection and a Combine secondary that held the refused one. A PIN user nobody entered
    /// here has no plex.tv token to ask with, so the refusal stands and the picker asks the PIN again.
    /// Called only through `plexServerTokenRejected`, which runs one of these per refused token.
    func refetchPlexServerToken(serverID: String, rejected: String) async -> PlexTokenRefetch {
        // Only the profile that holds the refused token: anyone else's token would answer a request
        // made for another profile. The card may have lost its token while the session kept it (a
        // PIN set on plex.tv, the pad cancelled), so the slot's user counts when the slot holds it.
        let remembered = listRememberedUsers(serverID: serverID)
        let slotToken = try? keychainService.loadString(for: KeychainKeys.accessToken(serverID: serverID))
        let slotUserID = try? keychainService.loadString(for: KeychainKeys.userID(serverID: serverID))
        let holder = remembered.first(where: { $0.token == rejected })
            ?? (slotToken == rejected ? remembered.first(where: { $0.id == slotUserID }) : nil)
        guard let entry = holder,
              let bareID = PlexAccountRecord.bareAccountID(of: entry.accountID)
        else { return .unavailable }
        guard let account = await validPlexAccount(bareID) else { return .refused }
        guard let plexToken = account.plexToken(forProfile: entry.id) else {
            sessionNote("\(LogName.profile(entry.id, serverID: serverID)) was refused on \(serverID.prefix(8)) and has no plex.tv token here; the PIN brings a new one.")
            return .refused
        }
        let resources: [PlexResource]
        do {
            resources = try await plexAccountClient().servers(token: plexToken)
        } catch PlexAccountError.ended {
            return .refused
        } catch {
            sessionNote("\(LogName.profile(entry.id, serverID: serverID)) was refused on \(serverID.prefix(8)); plex.tv could not be asked for a new token: \(error)")
            return .unavailable
        }
        guard let resource = resources.first(where: { $0.clientIdentifier == serverID }),
              let fresh = resource.accessToken, !fresh.isEmpty
        else {
            sessionNote("plex.tv lists no token for \(LogName.profile(entry.id, serverID: serverID)) on \(serverID.prefix(8)); the refusal stands.")
            return .refused
        }
        // plex.tv still names the refused token: plex.tv and the server disagree, which proves
        // nothing about the profile, so it stays.
        guard fresh != rejected else {
            sessionNote("plex.tv repeats the refused token for \(LogName.profile(entry.id, serverID: serverID)) on \(serverID.prefix(8)); keeping the profile.")
            return .unavailable
        }
        LogSecrets.register(fresh)
        plexTokenRenewals[serverID, default: [:]][rejected] = fresh
        storeRenewedPlexToken(fresh, replacing: rejected, profileID: entry.id, serverID: serverID)
        storeRefreshedPlexConnections(resource.connections.map(PlexConnection.init), serverID: serverID)
        sessionNote("plex.tv handed out a new server token for \(LogName.profile(entry.id, serverID: serverID)) on \(serverID.prefix(8)).")
        return .renewed(fresh)
    }

    /// Writes a renewed server token everywhere the profile holds the refused one. The client that
    /// asked takes it in `plexServerTokenRejected` when it is none of these.
    private func storeRenewedPlexToken(_ fresh: String, replacing rejected: String, profileID: String, serverID: String) {
        if let entry = listRememberedUsers(serverID: serverID).first(where: { $0.id == profileID }) {
            try? storeAccountEntry(entry.withToken(fresh))
        }
        let slotUserID = try? keychainService.loadString(for: KeychainKeys.userID(serverID: serverID))
        if slotUserID == profileID {
            try? keychainService.save(fresh, for: KeychainKeys.accessToken(serverID: serverID))
        }
        let isActive = activeServer?.id == serverID
        if isActive, liveConnection.accessToken == rejected {
            liveConnection.accessToken = fresh
        }
        if let secondary = sessionRegistry.secondary(serverID: serverID), secondary.connection.accessToken == rejected {
            secondary.connection.accessToken = fresh
            sessionRegistry.adoptRefreshedToken(fresh, serverID: serverID)
        }
        if isActive, slotUserID == profileID, let server = activeServer, let url = mirroredSessionURL {
            rewriteSessionMirror(server: server, resolvedURL: url)
        }
    }

    /// A Home user with a PIN whose server token was refused for good: the session ends and the
    /// profile stays, without a token, so entering it asks the PIN and plex.tv hands out a new one.
    func endPlexPINSession(_ entry: RememberedUser, serverID: String) {
        stopSessionScopedMusic()
        try? storeAccountEntry(entry.withToken(""))
        try? keychainService.delete(for: KeychainKeys.accessToken(serverID: serverID))
        try? keychainService.delete(for: KeychainKeys.userID(serverID: serverID))
        try? keychainService.delete(for: KeychainKeys.activeUserName)
        try? keychainService.delete(for: KeychainKeys.activeUserImageTag)
        if activeServer?.id == serverID { liveConnection.accessToken = nil }
        SharedSessionMirror.clear()
        FilterCache.shared.evict(identity: CacheIdentity(serverID: serverID, userID: entry.id))
        ImageCache.shared.clear()
    }

    // MARK: - Refresh

    /// The account's record with a token that lives at least another day: a Plex JWT lives seven,
    /// and one inside its last day is renewed first. A refusal ends the account here and answers
    /// nil; a failure that says nothing about the account keeps the old token.
    func validPlexAccount(_ accountID: String, now: Date = .now) async -> PlexAccountRecord? {
        guard let record = plexAccounts.load(accountID) else { return nil }
        guard let expiresAt = record.token.expiresAt, expiresAt.timeIntervalSince(now) < 24 * 3600 else { return record }
        do {
            let renewed = try await plexAccountClient().refresh(record.token)
            // Only the token is the refresh's to write; members and ownership may have changed while
            // plex.tv answered. An account that ended meanwhile stays ended.
            guard var latest = plexAccounts.load(accountID) else { return nil }
            latest.token = renewed
            try? plexAccounts.save(latest)
            sessionNote("the plex.tv account \(LogHostAliases.saltedDigest(accountID)) renewed its sign-in.")
            return latest
        } catch PlexAccountError.ended {
            endPlexAccount(accountID, refused: true)
            return nil
        } catch {
            sessionNote("the plex.tv account \(LogHostAliases.saltedDigest(accountID)) could not renew its sign-in now: \(error)")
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
        // An answer without this server (a token whose user lost the share) says nothing about the
        // other profiles' tokens, so the next one is asked. plex.tv out of reach ends the search.
        var asked: Set<String> = []
        for profile in ordered {
            guard let bareID = PlexAccountRecord.bareAccountID(of: profile.accountID),
                  let account = await validPlexAccount(bareID)
            else { continue }
            let token = account.plexToken(forProfile: profile.id) ?? account.token.token
            guard asked.insert(token).inserted else { continue }
            guard let resources = try? await plexAccountClient().servers(token: token) else { return nil }
            if let listed = resources.first(where: { $0.clientIdentifier == server.id }) {
                return listed.connections.map(PlexConnection.init)
            }
        }
        return nil
    }

    /// Writes new connections onto a stored Plex record. They travel through iCloud like the rest
    /// of the record, so the record is marked. The live connection or a Combine secondary on that
    /// server adopts the record again, so `isLocal` (and with it the remote-play paywall) reads the
    /// new list. nil when nothing changed.
    @discardableResult
    func storeRefreshedPlexConnections(_ connections: [PlexConnection], serverID: String) -> JellyfinServer? {
        connections.forEach(LogHostAliases.register)
        guard !connections.isEmpty,
              let stored = listKnownServers().first(where: { $0.id == serverID }) ?? appState?.activeServer.flatMap({ $0.id == serverID ? $0 : nil }),
              stored.backend == .plex,
              stored.plexConnections != connections
        else { return nil }
        let updated = storePlexRecord(stored.withPlexConnections(connections))
        cloudSyncMarkServer(serverID)
        if activeServer?.id == serverID { liveConnection.adopt(updated) }
        sessionRegistry.secondary(serverID: serverID)?.connection.adopt(updated)
        return updated
    }

    /// At most every ten minutes on a foreground (spec 5.3): one `resources` per account, and every
    /// known Plex record it lists takes the connections plex.tv names now. A server only a Home user
    /// sees (a share to that user alone) is missing from the account's answer, so the stored Home
    /// users' own tokens are asked for those. A changed active record gets a new route pass.
    func refreshPlexConnectionsIfDue(now: Date = .now) async {
        if let last = lastPlexConnectionRefresh, now.timeIntervalSince(last) < 600 { return }
        lastPlexConnectionRefresh = now
        var activeChanged = false
        var answered: Set<String> = []
        func take(_ resources: [PlexResource]) {
            for resource in resources where !answered.contains(resource.clientIdentifier) {
                answered.insert(resource.clientIdentifier)
                let connections = resource.connections.map(PlexConnection.init)
                if storeRefreshedPlexConnections(connections, serverID: resource.clientIdentifier) != nil,
                   activeServer?.id == resource.clientIdentifier {
                    activeChanged = true
                }
            }
        }
        var homeTokens: [String] = []
        for accountID in plexAccounts.accountIDs {
            guard let account = await validPlexAccount(accountID, now: now) else { continue }
            if let resources = try? await plexAccountClient().servers(token: account.token.token) {
                take(resources)
                storePlexOwnership(PlexAccountRecord.ownedServerIDs(in: resources), accountID: accountID)
            }
            homeTokens += account.members.compactMap { $0.id == account.accountID ? nil : $0.userToken }
        }
        let missing = Set(listKnownServers().filter { $0.backend == .plex }.map(\.id)).subtracting(answered)
        for token in homeTokens where !missing.isSubset(of: answered) {
            guard let resources = try? await plexAccountClient().servers(token: token) else { continue }
            take(resources.filter { missing.contains($0.clientIdentifier) })
        }
        if activeChanged { scheduleRouteResolve() }
    }

    /// Re-read before the write, so a token renewal or a member change made meanwhile is kept. The
    /// active profile takes its new permissions at once from the same rule the session check reads
    /// (`plexPermissions`), so the Edit button follows without waiting for that check.
    func storePlexOwnership(_ owned: [String], accountID: String) {
        guard var record = plexAccounts.load(accountID), record.ownedServerIDs != owned else { return }
        record.ownedServerIDs = owned
        try? plexAccounts.save(record)
        guard let appState, let server = appState.activeServer, server.backend == .plex,
              let user = appState.activeUser, user.serverID == server.id,
              let entry = listRememberedUsers(serverID: server.id).first(where: { $0.id == user.id }),
              PlexAccountRecord.bareAccountID(of: entry.accountID) == accountID
        else { return }
        let permissions = Self.plexPermissions(of: entry, serverID: server.id, account: record)
        if user.permissions != permissions { appState.activeUser?.permissions = permissions }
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
    /// A Home member another signed-in account of the same Home lists is handed to that account
    /// instead, token and session kept (R16); the account's own profile always goes.
    /// `refused` says plex.tv ended it, which the picker then tells the viewer.
    func endPlexAccount(_ accountID: String, refused: Bool) {
        let profileAccountID = PlexAccountRecord.profileAccountID(accountID)
        let hadRecord = plexAccounts.load(accountID) != nil
        plexAccounts.remove(accountID)
        let remaining = plexAccounts.all()
        var reroute = false
        var removed = 0
        for server in listKnownServers() {
            var mine = listRememberedUsers(serverID: server.id).filter { $0.accountID == profileAccountID }
            for profile in mine where profile.id != accountID {
                guard let heir = remaining.first(where: { $0.member(profile.id) != nil }) else { continue }
                var handed = profile
                handed.accountID = heir.profileAccountID
                try? storeAccountEntry(handed)
            }
            mine = listRememberedUsers(serverID: server.id).filter { $0.accountID == profileAccountID }
            guard !mine.isEmpty else { continue }
            removed += mine.count
            let slotUserID = try? keychainService.loadString(for: KeychainKeys.userID(serverID: server.id))
            var endsSession = false
            for profile in mine where profile.id != slotUserID {
                try? forgetUser(id: profile.id, serverID: server.id, tombstone: false)
            }
            if let slotUserID, let profile = mine.first(where: { $0.id == slotUserID }),
               endPlexSlot(slotUserID, serverID: server.id) {
                if refused { appState?.rejectedProfileName = profile.name }
                endsSession = true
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
        sessionNote("the plex.tv account \(LogHostAliases.saltedDigest(accountID)) \(refused ? "was signed out by plex.tv" : "signed out"); removed \(removed) profile(s).")
        refreshSessionRegistry()
        if reroute { requestSessionReroute() }
    }
}
