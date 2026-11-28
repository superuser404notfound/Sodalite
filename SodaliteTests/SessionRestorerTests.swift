import Testing
import Foundation
@testable import Sodalite

/// In-memory SessionRestoreEnvironment: inputs are settable, writes are recorded, so restore()'s
/// routing + side effects can be asserted without the real keychain. rememberUser mirrors production
/// by persisting into the backing list so the subsequent re-read reflects it.
@MainActor
final class FakeRestoreEnv: SessionRestoreEnvironment {
    var defaultServerID: String?
    var launchBehavior: AuthPreferences.LaunchBehavior = .showPicker
    /// Pinned default profile per server id, mirroring the per-server store.
    var defaultUserIDByServer: [String: String] = [:]
    var activeServer: JellyfinServer?
    var knownServers: [JellyfinServer] = []
    var remembered: [RememberedUser] = []
    var activeServerIDStored: String?
    var userIDByServer: [String: String] = [:]
    var activeUserName: String?
    var activeUserImageTag: String?
    var accessTokenByServer: [String: String] = [:]
    var restoreSessionResult = false
    var parentalControlsActiveResult = false
    var protectedKeys: Set<String> = []

    private(set) var savedActiveServerIDs: [String] = []
    private(set) var savedActiveUserImageTags: [String] = []
    private(set) var clientBaseURLs: [URL] = []
    private(set) var rememberedAdded: [RememberedUser] = []
    private(set) var switched: [String] = []

    func defaultUserID(serverID: String) -> String? { defaultUserIDByServer[serverID] }
    func listKnownServers() -> [JellyfinServer] { knownServers }
    func listRememberedUsers(serverID: String) -> [RememberedUser] { remembered.filter { $0.serverID == serverID } }
    func preferredURL(for server: JellyfinServer) -> URL { server.url }  // single-slot fallback, matches production's server.url default
    func loadActiveServerID() -> String? { activeServerIDStored }
    func loadUserID(serverID: String) -> String? { userIDByServer[serverID] }
    func loadActiveUserName() -> String? { activeUserName }
    func loadActiveUserImageTag() -> String? { activeUserImageTag }
    func loadAccessToken(serverID: String) -> String? { accessTokenByServer[serverID] }
    func restoreSession() -> Bool { restoreSessionResult }
    func parentalControlsActive() -> Bool { parentalControlsActiveResult }
    func isProtected(serverID: String, userID: String) -> Bool { protectedKeys.contains("\(serverID)|\(userID)") }
    func saveActiveServerID(_ id: String) { savedActiveServerIDs.append(id); activeServerIDStored = id }
    func saveActiveUserImageTag(_ tag: String) { savedActiveUserImageTags.append(tag) }
    func setClientBaseURL(_ url: URL, kind: ServerKind) { clientBaseURLs.append(url) }
    func rememberUser(_ user: RememberedUser) throws {
        rememberedAdded.append(user)
        remembered.removeAll { $0.id == user.id && $0.serverID == user.serverID }  // upsert-by-id, as production
        remembered.append(user)
    }
    func switchToUser(_ user: RememberedUser, server: JellyfinServer) throws { switched.append(user.id) }
}

@MainActor
struct SessionRestorerTests {
    private func server(_ id: String = "A") -> JellyfinServer {
        JellyfinServer(id: id, name: "Server \(id)", url: URL(string: "https://\(id.lowercased()).example.com")!)
    }
    private func user(_ id: String, server: String = "A") -> RememberedUser {
        RememberedUser(id: id, serverID: server, name: "User \(id)", imageTag: nil, token: "tok-\(id)")
    }
    /// A fully restorable env: succeeded, server A active, user "U" globals present, no parental lock.
    private func restorable() -> FakeRestoreEnv {
        let env = FakeRestoreEnv()
        env.restoreSessionResult = true
        env.activeServer = server("A")
        env.userIDByServer["A"] = "U"
        env.activeUserName = "Main"
        return env
    }
    private func tagOf(_ o: RestoreOutcome) -> String {
        switch o {
        case .authenticated: "authenticated"
        case .picker: "picker"
        case .discovery: "discovery"
        }
    }

    @Test func noRestoreNoKnownServer_fallsToDiscovery() {
        let env = FakeRestoreEnv()
        #expect(tagOf(SessionRestorer(env: env).restore()) == "discovery")
    }

    @Test func noRestoreWithKnownServer_repairsPointerAndPicks() {
        let s = server("A")
        let env = FakeRestoreEnv()
        env.restoreSessionResult = false
        env.knownServers = [s]
        let outcome = SessionRestorer(env: env).restore()
        guard case .picker(let srv, let sync) = outcome else { Issue.record("expected picker, got \(tagOf(outcome))"); return }
        #expect(srv.id == "A")
        #expect(sync == false)
        #expect(env.savedActiveServerIDs == ["A"])   // pointer repair, not a full switch
        #expect(env.clientBaseURLs == [s.url])
    }

    @Test func restoreOkButActiveServerNil_fallsToDiscovery() {
        let env = FakeRestoreEnv()
        env.restoreSessionResult = true
        env.activeServer = nil
        #expect(tagOf(SessionRestorer(env: env).restore()) == "discovery")
    }

    @Test func restoreOkButLostUserGlobals_picksWithoutSeerrSync() {
        let env = FakeRestoreEnv()
        env.restoreSessionResult = true
        env.activeServer = server("A")
        // userID + name absent
        let outcome = SessionRestorer(env: env).restore()
        guard case .picker(_, let sync) = outcome else { Issue.record("expected picker, got \(tagOf(outcome))"); return }
        #expect(sync == false)
    }

    // SECURITY: a set PIN + any unprotected profile must force the picker even when useDefault would auto-enter.
    @Test func parentalLockForcesPicker_overridingUseDefault() {
        let env = restorable()
        env.remembered = [user("U")]            // unprotected (not in protectedKeys)
        env.parentalControlsActiveResult = true
        env.launchBehavior = .useDefault
        env.defaultUserIDByServer["A"] = "U"                 // would otherwise auto-enter
        let outcome = SessionRestorer(env: env).restore()
        guard case .picker(let srv, let sync) = outcome else { Issue.record("SECURITY REGRESSION: lock bypassed, got \(tagOf(outcome))"); return }
        #expect(srv.id == "A")
        #expect(sync == true)
        #expect(env.switched.isEmpty)           // must not silently switch into the unprotected profile
    }

    // The override only fires when an unprotected profile exists; all-protected falls through to normal routing.
    @Test func parentalLockWithAllProtected_doesNotForcePicker() {
        let env = restorable()
        env.remembered = [user("U")]
        env.parentalControlsActiveResult = true
        env.protectedKeys = ["A|U"]
        let outcome = SessionRestorer(env: env).restore()
        guard case .authenticated(_, let u) = outcome else { Issue.record("expected authenticated, got \(tagOf(outcome))"); return }
        #expect(u.id == "U")
    }

    /// #105: an entry-locked profile is simply "not leave-locked" to the restorer, so the existing
    /// rule already forces the picker for it. Pinned so a later refactor of that rule cannot let a
    /// cold start walk past an entry lock.
    @Test func entryLockedProfileStillForcesPicker() {
        let env = restorable()
        env.remembered = [user("dad"), user("kid")]
        env.parentalControlsActiveResult = true
        env.protectedKeys = ["A|kid"]           // "dad" carries the entry lock, which this fake models as unprotected
        env.launchBehavior = .useDefault
        env.defaultUserIDByServer["A"] = "dad"  // would otherwise auto-enter the entry-locked profile
        let outcome = SessionRestorer(env: env).restore()
        guard case .picker = outcome else {
            Issue.record("SECURITY REGRESSION: cold start walked past an entry lock, got \(tagOf(outcome))")
            return
        }
        #expect(env.switched.isEmpty)
    }

    // The imageTag re-stamp fallback: no canonical tag but the remembered blob carries one -> lift it and re-save.
    @Test func imageTagFallback_liftsFromRememberedBlobAndReStamps() {
        let env = restorable()
        env.activeUserImageTag = nil
        env.remembered = [RememberedUser(id: "U", serverID: "A", name: "Main", imageTag: "tag-xyz", token: "t")]
        let outcome = SessionRestorer(env: env).restore()
        #expect(env.savedActiveUserImageTags == ["tag-xyz"])
        guard case .authenticated(_, let u) = outcome else { Issue.record("expected authenticated, got \(tagOf(outcome))"); return }
        #expect(u.primaryImageTag == "tag-xyz")
    }

    @Test func useDefaultDifferentFromActive_authenticatesTargetAndSwitches() {
        let env = restorable()
        env.remembered = [user("U"), user("B")]
        env.launchBehavior = .useDefault
        env.defaultUserIDByServer["A"] = "B"
        let outcome = SessionRestorer(env: env).restore()
        guard case .authenticated(_, let u) = outcome else { Issue.record("expected authenticated, got \(tagOf(outcome))"); return }
        #expect(u.id == "B")
        #expect(env.switched == ["B"])
    }

    @Test func useDefaultEqualsActive_authenticatesWithoutSwitching() {
        let env = restorable()
        env.remembered = [user("U"), user("B")]
        env.launchBehavior = .useDefault
        env.defaultUserIDByServer["A"] = "U"
        let outcome = SessionRestorer(env: env).restore()
        guard case .authenticated(_, let u) = outcome else { Issue.record("expected authenticated, got \(tagOf(outcome))"); return }
        #expect(u.id == "U")
        #expect(env.switched.isEmpty)
    }

    @Test func multipleProfilesNoDefault_picksWithSeerrSync() {
        let env = restorable()
        env.remembered = [user("U"), user("B")]
        env.launchBehavior = .showPicker
        let outcome = SessionRestorer(env: env).restore()
        guard case .picker(_, let sync) = outcome else { Issue.record("expected picker, got \(tagOf(outcome))"); return }
        #expect(sync == true)
    }

    @Test func singleProfile_authenticatesDirectly() {
        let env = restorable()
        env.remembered = [user("U")]
        let outcome = SessionRestorer(env: env).restore()
        guard case .authenticated(_, let u) = outcome else { Issue.record("expected authenticated, got \(tagOf(outcome))"); return }
        #expect(u.id == "U")
        #expect(u.name == "User U")   // per-server remembered entry, not the global name
    }

    // The globals are not server-scoped: switching servers moves the per-server userID pointer but leaves
    // activeUserName describing the previous server's profile. The remembered entry for this exact
    // (server, userID) must win, else the header shows another server's profile name.
    @Test func globalNameFromAnotherServer_losesToPerServerRememberedName() {
        let env = restorable()
        env.activeUserName = "demo"   // stale: belongs to the server we switched away from
        env.remembered = [RememberedUser(id: "U", serverID: "A", name: "Vince", imageTag: nil, token: "t")]
        let outcome = SessionRestorer(env: env).restore()
        guard case .authenticated(_, let u) = outcome else { Issue.record("expected authenticated, got \(tagOf(outcome))"); return }
        #expect(u.name == "Vince")
    }

    // Same desync on the avatar side: a tag left behind by another server must not be pinned onto a
    // profile that has no avatar of its own.
    @Test func globalImageTagFromAnotherServer_doesNotLeakOntoTaglessProfile() {
        let env = restorable()
        env.activeUserImageTag = "tag-from-other-server"
        env.remembered = [RememberedUser(id: "U", serverID: "A", name: "Vince", imageTag: nil, token: "t")]
        let outcome = SessionRestorer(env: env).restore()
        guard case .authenticated(_, let u) = outcome else { Issue.record("expected authenticated, got \(tagOf(outcome))"); return }
        #expect(u.primaryImageTag == nil)
    }

    // The remembered entry is authoritative, so a lost global name is no longer a reason to drop to the picker.
    @Test func missingGlobalNameWithRememberedEntry_stillAuthenticates() {
        let env = restorable()
        env.activeUserName = nil
        env.remembered = [user("U")]
        let outcome = SessionRestorer(env: env).restore()
        guard case .authenticated(_, let u) = outcome else { Issue.record("expected authenticated, got \(tagOf(outcome))"); return }
        #expect(u.name == "User U")
    }

    // Legacy installs (pre-0.3.0) have no remembered entry yet; the globals stay the fallback there.
    @Test func noRememberedEntry_fallsBackToGlobals() {
        let env = restorable()
        env.activeUserImageTag = "legacy-tag"
        env.remembered = []
        let outcome = SessionRestorer(env: env).restore()
        guard case .authenticated(_, let u) = outcome else { Issue.record("expected authenticated, got \(tagOf(outcome))"); return }
        #expect(u.name == "Main")
        #expect(u.primaryImageTag == "legacy-tag")
    }

    @Test func pre030Session_migratesIntoRememberedUsers() {
        let env = restorable()
        env.accessTokenByServer["A"] = "token123"
        env.remembered = []   // active user not yet remembered
        let outcome = SessionRestorer(env: env).restore()
        #expect(env.rememberedAdded.map(\.id) == ["U"])
        #expect(tagOf(outcome) == "authenticated")   // single profile after migration
    }

    @Test func defaultServerPromotion_writesPointerBeforeRestore() {
        let env = FakeRestoreEnv()
        env.defaultServerID = "B"
        env.knownServers = [server("A"), server("B")]
        env.activeServerIDStored = "A"   // current pointer differs from the pinned default
        _ = SessionRestorer(env: env).restore()
        #expect(env.savedActiveServerIDs.first == "B")
    }

    // The pin is per server: another server's default profile must never auto-enter this one.
    @Test func defaultUserIDPinnedOnAnotherServer_doesNotAutoEnter() {
        let env = restorable()
        env.remembered = [user("U"), user("B")]
        env.launchBehavior = .useDefault
        env.defaultUserIDByServer["OTHER"] = "B"
        let outcome = SessionRestorer(env: env).restore()
        guard case .picker(_, let sync) = outcome else { Issue.record("expected picker, got \(tagOf(outcome))"); return }
        #expect(sync == true)
        #expect(env.switched.isEmpty)
    }

    // useDefault set but the pinned default is no longer remembered: documented "silently falls back to the picker".
    @Test func useDefaultPointingAtRemovedProfile_fallsBackToPicker() {
        let env = restorable()
        env.remembered = [user("U"), user("B")]
        env.launchBehavior = .useDefault
        env.defaultUserIDByServer["A"] = "GHOST"
        let outcome = SessionRestorer(env: env).restore()
        guard case .picker(_, let sync) = outcome else { Issue.record("expected picker fallback, got \(tagOf(outcome))"); return }
        #expect(sync == true)
        #expect(env.switched.isEmpty)
    }
}
