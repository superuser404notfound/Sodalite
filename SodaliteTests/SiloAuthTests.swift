import Foundation
import Testing
@testable import Sodalite

/// Silo sign-in against a stubbed transport, and what the container keeps of it: every profile of
/// the account remembered at once, one refresh token per server, PINs checked by the server.
@Suite("Silo sign-in", .serialized)
@MainActor
struct SiloAuthTests {
    nonisolated struct Sent: Sendable {
        let method: String
        let path: String
        let headers: [String: String]
        let body: String
    }

    nonisolated struct Answer: Sendable {
        var status = 200
        var headers: [String: String] = [:]
        var body = "{}"
    }

    nonisolated final class Wire: @unchecked Sendable {
        static let shared = Wire()
        private let lock = NSLock()
        private var _sent: [Sent] = []
        private var _answer: @Sendable (Sent) -> Answer = { _ in Answer() }

        func reset(_ answer: @escaping @Sendable (Sent) -> Answer) {
            lock.withLock { _sent = []; _answer = answer }
        }
        var sent: [Sent] { lock.withLock { _sent } }
        func arrive(_ sent: Sent) -> Answer {
            lock.withLock {
                _sent.append(sent)
                return _answer(sent)
            }
        }
    }

    nonisolated final class StubProtocol: URLProtocol, @unchecked Sendable {
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}

        override func startLoading() {
            let url = request.url!
            let answer = Wire.shared.arrive(Sent(
                method: request.httpMethod ?? "GET", path: url.path,
                headers: request.allHTTPHeaderFields ?? [:], body: Self.bodyText(request)))
            let response = HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: nil,
                                           headerFields: answer.headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(answer.body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }

        private static func bodyText(_ request: URLRequest) -> String {
            if let body = request.httpBody { return String(decoding: body, as: UTF8.self) }
            guard let stream = request.httpBodyStream else { return "" }
            stream.open(); defer { stream.close() }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&buffer, maxLength: buffer.count)
                if n <= 0 { break }
                data.append(buffer, count: n)
            }
            return String(decoding: data, as: UTF8.self)
        }
    }

    private nonisolated final class BundleToken {}

    nonisolated static func fixture(_ name: String) -> String {
        let url = Bundle(for: BundleToken.self).url(forResource: name, withExtension: "json")!
        return try! String(contentsOf: url, encoding: .utf8)
    }

    private static let base = URL(string: "https://silo.example.com")!
    private static let server = JellyfinServer(
        id: "10ccca5f-ccb4-4f5c-9120-4f4a4eb983ee", name: "Living Room", url: base, backend: .silo)
    private nonisolated static let accountJSON =
        #"{"id":"2","username":"sodalite-test","email":"t@example.invalid","role":"user","permissions":["marker_edit"],"download_allowed":true,"password_change_required":false}"#
    private nonisolated static let tokenPair =
        #"{"access_token":"access-1","refresh_token":"refresh-1","expires_in":28800,"user":\#(accountJSON)}"#
    private nonisolated static let primaryID = "b38d3867-53c3-4bbc-aa29-1dba1f49be3f"
    private nonisolated static let kidsID = "2d4225f1-5748-4aa2-bfa4-db83f74bb97d"

    private func auth(_ answer: @escaping @Sendable (Sent) -> Answer) -> (SiloAuthService, SiloClient) {
        Wire.shared.reset(answer)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        config.urlCache = nil
        let client = SiloClient(httpClient: HTTPClient(session: URLSession(configuration: config)), deviceID: "device-1")
        client.baseURL = Self.base
        return (SiloAuthService(client: client, serverID: Self.server.id), client)
    }

    /// The local Silo's routes as the sign-in walks them.
    private nonisolated static func siloAnswers(_ sent: Sent) -> Answer {
        switch sent.path {
        case "/api/v2/auth/login": Answer(body: tokenPair)
        case "/api/v2/profiles": Answer(body: fixture("profiles"))
        case "/api/v2/account/me": Answer(body: accountJSON)
        default: Answer(status: 404, body: #"{"type":"https://siloserver.org/problems/not_found","status":404}"#)
        }
    }

    // MARK: Password sign-in

    @Test func passwordLoginImportsEveryProfile() async throws {
        let (auth, client) = auth(Self.siloAnswers)
        let signedIn = try await auth.login(username: "sodalite-test", password: "pw")
        let profiles = try await auth.listProfiles()

        // The login itself carries no bearer; the profile list after it carries the fresh one.
        let sent = Wire.shared.sent
        #expect(sent.map(\.path) == ["/api/v2/auth/login", "/api/v2/profiles", "/api/v2/profiles"])
        #expect(sent[0].headers["Authorization"] == nil)
        #expect(sent[1].headers["Authorization"] == "Bearer access-1")
        #expect(client.refreshToken == "refresh-1")
        #expect(signedIn.user.id == Self.primaryID)
        #expect(signedIn.account == SignedInAccount(accountID: "2", refreshToken: "refresh-1", username: "sodalite-test"))

        let keychain = InMemoryKeychain()
        let container = DependencyContainer(keychainService: keychain)
        try container.saveAccountSession(server: Self.server, signedIn: signedIn, profiles: profiles,
                                         enter: LoginViewModel.entersProfile(signedIn, approved: false))

        let remembered = container.listRememberedUsers(serverID: Self.server.id)
        #expect(remembered.count == 3)
        #expect(Set(remembered.map(\.token)) == ["access-1"])
        #expect(Set(remembered.compactMap(\.accountID)) == ["2"])
        #expect(remembered.first?.name == "Alex")
        #expect(remembered.first { $0.id == Self.kidsID }?.asksServerPIN == true)
        #expect(remembered.first { $0.name == "Guest" }?.asksServerPIN == false)
        #expect(remembered.first { $0.name == "Alex" }?.avatar == .url(URL(string: "/avatars/presets/fox.png")!, expires: nil))
        #expect(try keychain.loadString(for: KeychainKeys.siloRefreshToken(serverID: Self.server.id)) == "refresh-1")
        // A password sign-in ends on the who's-watching picker: no profile is entered yet (spec 5.5).
        #expect((try? keychain.loadString(for: KeychainKeys.userID(serverID: Self.server.id))) == nil)
        #expect((try? keychain.loadString(for: KeychainKeys.accessToken(serverID: Self.server.id))) == nil)
        #expect(container.listKnownServers().map(\.id) == [Self.server.id])
        #expect(container.activeServer == nil)
    }

    /// A sign-in of a second account on the same server takes the first account's profiles with it.
    @Test func anotherAccountReplacesTheFirst() async throws {
        let container = DependencyContainer(keychainService: InMemoryKeychain())
        let first = SignedInUser(user: profile("p-old", "Old"), accessToken: "a-old",
                                 account: SignedInAccount(accountID: "1", refreshToken: "r-old"))
        try container.saveAccountSession(server: Self.server, signedIn: first, profiles: [first.user], enter: true)
        let second = SignedInUser(user: profile("p-new", "New"), accessToken: "a-new",
                                  account: SignedInAccount(accountID: "2", refreshToken: "r-new"))
        try container.saveAccountSession(server: Self.server, signedIn: second, profiles: [second.user], enter: true)

        #expect(container.listRememberedUsers(serverID: Self.server.id).map(\.id) == ["p-new"])
        // The first account may be signed in on another device; its profiles leave only here.
        #expect(container.listForgottenUsers(serverID: Self.server.id).isEmpty)
    }

    // MARK: Device sign-in

    nonisolated final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func next() -> Int { lock.withLock { value += 1; return value } }
        var count: Int { lock.withLock { value } }
    }

    @Test func deviceLoginHandsTokensOutOnce() async throws {
        let polls = Counter()
        let (auth, client) = auth { sent in
            switch sent.path {
            case "/api/v2/auth/device/start":
                return Answer(status: 201, body: #"{"device_code":"dc-1","user_code":"7818-4749","match_code":"soft lamb","verification_uri":"https://silo.example.com/activate","verification_uri_complete":"https://silo.example.com/activate?code=78184749","expires_at":"2026-11-30T01:03:41.790Z","expires_in":900,"interval":1,"device_name":"Apple TV","device_platform":"tvOS","client_purpose":"device_login","temporary":false}"#)
            case "/api/v2/auth/device/poll":
                if polls.next() == 1 {
                    return Answer(body: #"{"status":"pending","poll_after":1,"opened":false,"profile_id":"","profile_token":"","temporary":false}"#)
                }
                return Answer(body: #"{"status":"approved","poll_after":1,"opened":true,"tokens":\#(Self.tokenPair),"profile_id":"\#(Self.kidsID)","profile_token":"pt-kids","temporary":false}"#)
            default:
                return Self.siloAnswers(sent)
            }
        }

        let code = try await auth.initiateQuickConnect()
        #expect(code.secret == "dc-1")
        #expect(code.displayCode == "7818 4749")
        #expect(code.verificationURL == URL(string: "https://silo.example.com/activate?code=78184749"))
        #expect(code.pollInterval == .seconds(1))
        let start = try #require(Wire.shared.sent.first)
        #expect(start.body.contains(#""device_platform":"\#(SiloDeviceHeaders.platform)""#))
        #expect(start.headers["Authorization"] == nil)

        #expect(try await auth.checkQuickConnect(secret: "dc-1") == false)
        #expect(try await auth.checkQuickConnect(secret: "dc-1") == true)
        // The tokens are already here; asking again sends nothing.
        #expect(try await auth.checkQuickConnect(secret: "dc-1") == true)
        #expect(Wire.shared.sent.filter { $0.path == "/api/v2/auth/device/poll" }.count == 2)

        let signedIn = try await auth.authenticateWithQuickConnect(secret: "dc-1")
        #expect(signedIn.user.id == Self.kidsID)
        #expect(signedIn.accessToken == "access-1")
        #expect(signedIn.account?.profileToken == "pt-kids")
        #expect(client.profileID == Self.kidsID)
        #expect(client.profileToken == "pt-kids")
        // The approver entered the PIN, so the device login goes straight into that profile.
        #expect(LoginViewModel.entersProfile(signedIn, approved: true))

        await #expect(throws: APIError.self) {
            _ = try await auth.authenticateWithQuickConnect(secret: "dc-1")
        }
    }

    @Test func displayCodeGroupsFourAndFour() {
        #expect(SiloProfileMapping.displayCode("7818-4749") == "7818 4749")
        #expect(SiloProfileMapping.displayCode("78184749") == "7818 4749")
        // Not eight digits: shown as the server sent it.
        #expect(SiloProfileMapping.displayCode("ABC-123") == "ABC-123")
        // Jellyfin's code stays as it is.
        #expect(QuickConnectCode(secret: "s", code: "123456").displayCode == "123456")
    }

    @Test func expiredDeviceCodeReadsAsGone() async throws {
        let (auth, _) = auth { _ in
            Answer(body: #"{"status":"expired","poll_after":1,"opened":false,"profile_id":"","profile_token":"","temporary":false}"#)
        }
        do {
            _ = try await auth.checkQuickConnect(secret: "dc-1")
            Issue.record("an expired code must end the polling")
        } catch let error as APIError {
            #expect(error.isNotFound)
        }
    }

    // MARK: PINs

    @Test func wrongPinIsNotAnError() async throws {
        let (auth, client) = auth { _ in Answer(body: #"{"valid":false,"expires_at":null}"#) }
        client.accessToken = "access-1"
        let answer = try await auth.verifyPIN(profileID: Self.kidsID, pin: "0000")

        #expect(answer == .wrong)
        let sent = try #require(Wire.shared.sent.first)
        #expect(sent.path == "/api/v2/profiles/\(Self.kidsID)/verify-pin")
        #expect(sent.body == #"{"pin":"0000"}"#)
        #expect(sent.headers["Authorization"] == "Bearer access-1")
    }

    @Test func rightPinCarriesTheProfileToken() async throws {
        let (auth, client) = auth { _ in Answer(body: #"{"valid":true,"profile_token":"pt-1","expires_at":null}"#) }
        client.accessToken = "access-1"
        #expect(try await auth.verifyPIN(profileID: Self.kidsID, pin: "4321") == .unlocked(token: "pt-1", expires: nil))
    }

    @Test func lockedPinCarriesRetryAfter() async throws {
        let (auth, client) = auth { _ in
            Answer(status: 429, headers: ["Retry-After": "300"],
                   body: #"{"type":"https://siloserver.org/problems/rate_limited","status":429}"#)
        }
        client.accessToken = "access-1"
        #expect(try await auth.verifyPIN(profileID: Self.kidsID, pin: "1111") == .lockedOut(retryAfter: .seconds(300)))
    }

    /// The pad stores the proof on the remembered profile, so the session that enters it next has it.
    @Test func unlockedPinIsKeptOnTheProfile() async throws {
        let container = try accountSession()
        let (auth, client) = auth { _ in Answer(body: #"{"valid":true,"profile_token":"pt-kids","expires_at":null}"#) }
        client.accessToken = "access-1"
        _ = auth
        let backend = SiloBackend(client: client, serverID: Self.server.id)

        let answer = await container.unlockAccountProfile(Self.kidsID, server: Self.server, pin: "4321", backend: backend)

        #expect(answer == .unlocked)
        #expect(container.listRememberedUsers(serverID: Self.server.id).first { $0.id == Self.kidsID }?.profileToken == "pt-kids")
    }

    // MARK: Refresh and sign-out

    @Test func refreshRewritesEveryRememberedProfile() throws {
        let keychain = InMemoryKeychain()
        let container = try accountSession(keychain: keychain)
        let live = try #require(container.liveConnection as? SiloClient)

        let fresh = RefreshedAccountTokens(accessToken: "access-2", refreshToken: "refresh-2")
        live.accessToken = "access-2"
        container.siloTokensRefreshed(serverID: Self.server.id, tokens: fresh, source: live)

        let remembered = container.listRememberedUsers(serverID: Self.server.id)
        #expect(remembered.count == 3)
        #expect(Set(remembered.map(\.token)) == ["access-2"])
        #expect(try keychain.loadString(for: KeychainKeys.siloRefreshToken(serverID: Self.server.id)) == "refresh-2")
        #expect(try keychain.loadString(for: KeychainKeys.accessToken(serverID: Self.server.id)) == "access-2")
        // The connection that refreshed is not written again: that would move its session and
        // drop the retry waiting on the refresh.
        #expect(live.refreshToken == "refresh-1")
    }

    @Test func refreshOnAnotherConnectionUpdatesTheLiveOne() throws {
        let container = try accountSession()
        let live = try #require(container.liveConnection as? SiloClient)
        let other = SiloClient()

        container.siloTokensRefreshed(
            serverID: Self.server.id, tokens: RefreshedAccountTokens(accessToken: "access-3", refreshToken: "refresh-3"),
            source: other)

        #expect(live.accessToken == "access-3")
        #expect(live.refreshToken == "refresh-3")
        #expect(live.profileID == Self.primaryID)
    }

    /// Six requests failing on the same refused refresh report six times; the session ends once.
    @Test func refusedRefreshEndsTheSessionOnce() throws {
        let container = try accountSession()
        let appState = AppState()
        container.appState = appState

        for _ in 0..<6 { container.siloSessionEnded(serverID: Self.server.id) }

        #expect(container.listRememberedUsers(serverID: Self.server.id).isEmpty)
        #expect(container.activeUserID == nil)
        #expect(appState.serverDidSwitch == 1)
        #expect(appState.rejectedProfileName == "Alex")
    }

    @Test func refusedRefreshReportsOnceToTheHook() async throws {
        let ended = Counter()
        let (_, client) = auth { sent in
            if sent.path == "/api/v2/auth/refresh" {
                return Answer(status: 401, body: #"{"type":"https://siloserver.org/problems/invalid_token","status":401}"#)
            }
            return Answer(status: 401, body: #"{"type":"https://siloserver.org/problems/invalid_token","status":401}"#)
        }
        client.accessToken = "access-1"
        client.refreshToken = "refresh-1"
        client.profileID = Self.primaryID
        client.onAccountSessionEnded = { _ = ended.next() }

        let requests = (0..<6).map { _ in
            Task { _ = try? await client.send(SiloRequest("catalog", scope: .profile), as: SiloProfileCollectionDTO.self) }
        }
        for request in requests { await request.value }
        #expect(ended.count == 1)
        #expect(Wire.shared.sent.filter { $0.path == "/api/v2/auth/refresh" }.count == 1)
    }

    // MARK: Capabilities and storage

    @Test func siloCapabilitiesHideRecordingsMusicDeletion() {
        let caps = SiloCapabilities.value
        #expect(caps.liveTV)
        #expect(!caps.liveRecordings)
        #expect(!caps.music)
        #expect(!caps.mediaDeletion)
        #expect(!caps.playlists)
        #expect(!caps.prerolls)
        #expect(!caps.offsetPaging)
        #expect(!caps.letterIndex)
        #expect(caps.quickSignIn)
        #expect(caps.skipSegments == [.intro, .recap])
        #expect(JellyfinCapabilities.for(.jellyfin).playlists)
        #expect(JellyfinCapabilities.for(.emby).playlists)

        let backend = BackendFactory.make(server: Self.server, baseURL: Self.base, httpClient: HTTPClient(),
                                          routeGate: nil, token: "t")
        #expect(backend.kind == .silo)
        #expect(backend.liveTV != nil)
        #expect(backend.music == nil)
        #expect(backend.imageAuthorization() == nil)
        #expect(backend.artworkURL(.url(URL(string: "/avatars/presets/fox.png")!, expires: nil), maxWidth: nil, maxHeight: nil)
                == URL(string: "https://silo.example.com/avatars/presets/fox.png"))
    }

    @Test func siloProfilesNeverReachCloudSync() throws {
        let container = try accountSession()
        let payload = try #require(container.collectServerPayload(serverID: Self.server.id, stamp: .now))
        #expect(payload.rememberedUsers.isEmpty)
    }

    /// A PIN profile without its proof never joins a combined Home or resumes on a server switch.
    @Test func pinProfileWithoutProofIsNotResumed() throws {
        let container = try accountSession()
        let kids = try #require(container.listRememberedUsers(serverID: Self.server.id).first { $0.id == Self.kidsID })
        try container.switchToUser(kids, server: Self.server)

        #expect(container.secondaryCredential(serverID: Self.server.id) == nil)
    }

    // MARK: Review round 1

    /// A server switch back to a Silo PIN profile on this device's own slot asks its PIN (I1).
    @Test func switchToSiloPinProfileAsksPIN() throws {
        let container = try accountSession(onlyKids: true, kidsProof: "pt-kids")
        #expect(throws: DependencyContainer.ServerSwitchError.self) { try container.switchServer(to: Self.server.id) }
        // Nothing was written on the way out.
        #expect(container.activeUserID == Self.kidsID)
    }

    @Test func switchToPinlessSiloProfileStillResumes() throws {
        let container = try accountSession()
        try container.switchServer(to: Self.server.id)
        #expect(container.activeUserID == Self.primaryID)
    }

    /// A cold launch on a Silo PIN profile lands on the picker, whatever proof it holds (I1).
    @Test func coldRestoreOfSiloPinProfileAsksPIN() throws {
        let container = try accountSession(onlyKids: true, kidsProof: "pt-kids")
        guard case .picker(let server, _) = SessionRestorer(env: container).restore() else {
            Issue.record("a Silo PIN profile must not be entered on launch without its PIN")
            return
        }
        #expect(server.id == Self.server.id)
    }

    /// Signing out of or losing a Silo account here leaves the same account's profiles alone on
    /// another device: nothing travels in the iCloud record (I2).
    @Test func siloSignOutWritesNoSyncedTombstone() throws {
        let container = try accountSession()
        container.endAccountSession(serverID: Self.server.id, refused: false)
        #expect(container.listForgottenUsers(serverID: Self.server.id).isEmpty)

        let refused = try accountSession()
        refused.siloSessionEnded(serverID: Self.server.id)
        #expect(refused.listForgottenUsers(serverID: Self.server.id).isEmpty)
        try refused.addServer(Self.server)
        let payload = try #require(refused.collectServerPayload(serverID: Self.server.id, stamp: .now))
        #expect(payload.forgottenUsers == nil)
        #expect(payload.rememberedUsers.isEmpty)
    }

    /// Removing one Silo profile stays on this device too: the account's profiles are device-local
    /// like its tokens, so no removal of them travels (final review F2).
    @Test func removingOneSiloProfileStaysLocal() throws {
        let container = try accountSession()
        try container.forgetUser(id: Self.kidsID, serverID: Self.server.id)
        #expect(container.listForgottenUsers(serverID: Self.server.id)[Self.kidsID] == nil)
    }

    /// A new login session voids the proofs of the old one, so none is kept (M1).
    @Test func newSignInDropsOldProfileTokens() throws {
        let container = try accountSession(kidsProof: nil)
        let kids = try #require(container.listRememberedUsers(serverID: Self.server.id).first { $0.id == Self.kidsID })
        var unlocked = kids
        unlocked.profileToken = "pt-old"
        try container.rememberUser(unlocked)
        #expect(container.listRememberedUsers(serverID: Self.server.id).first { $0.id == Self.kidsID }?.profileToken == "pt-old")

        let profiles = container.listRememberedUsers(serverID: Self.server.id).map {
            UserProfile(id: $0.id, name: $0.name, serverID: Self.server.id, hasPassword: $0.asksServerPIN,
                        avatar: nil, permissions: nil)
        }
        let again = SignedInUser(user: profiles[0], accessToken: "access-9",
                                 account: SignedInAccount(accountID: "2", refreshToken: "refresh-9"))
        try container.saveAccountSession(server: Self.server, signedIn: again, profiles: profiles, enter: false)

        let after = container.listRememberedUsers(serverID: Self.server.id)
        #expect(after.allSatisfy { $0.profileToken == nil })
        #expect(Set(after.map(\.token)) == ["access-9"])
        // The session this device held moved to the new login.
        let live = try #require(container.liveConnection as? SiloClient)
        #expect(live.accessToken == "access-9")
        #expect(live.refreshToken == "refresh-9")
        #expect(live.profileToken == nil)
    }

    /// A Silo PIN profile never joins a combined Home on another server, not even with a stored
    /// proof: nobody entered its PIN there (review N1). A PIN-less profile still joins.
    @Test func combineNeverAdmitsSiloPinProfile() throws {
        let jellyfin = JellyfinServer(id: "jf-1", name: "Home", url: URL(string: "https://jf.example.com")!)
        let viewer = UserProfile(id: "u-jf", name: "Vincent", serverID: "jf-1", hasPassword: nil, avatar: nil, permissions: nil)

        let locked = try accountSession(onlyKids: true, kidsProof: "pt-kids")
        try locked.saveSession(server: jellyfin, user: viewer, token: "jf-token")
        locked.setCombiningServers(true)
        #expect(locked.secondaryCredential(serverID: Self.server.id) == nil)
        #expect(locked.sessionRegistry.secondary(serverID: Self.server.id) == nil)
        #expect(locked.combinedServerStatus(Self.server) == .pinLocked(userName: "Kids"))

        let open = try accountSession()
        try open.saveSession(server: jellyfin, user: viewer, token: "jf-token")
        open.setCombiningServers(true)
        #expect(open.secondaryCredential(serverID: Self.server.id)?.userID == Self.primaryID)
        #expect(open.combinedServerStatus(Self.server) == .contributes(userName: "Alex"))
    }

    /// Only the slot's profile speaks for a Silo server in the Combine list; the pinned-or-only-card
    /// fallback is Plex's, so a Silo server whose slot names nobody still reads as not signed in.
    @Test func siloStatusReadsOnlyTheSlot() throws {
        let jellyfin = JellyfinServer(id: "jf-1", name: "Home", url: URL(string: "https://jf.example.com")!)
        let viewer = UserProfile(id: "u-jf", name: "Vincent", serverID: "jf-1", hasPassword: nil, avatar: nil, permissions: nil)
        let container = try accountSession(onlyKids: true)
        try container.saveSession(server: jellyfin, user: viewer, token: "jf-token")
        container.setCombiningServers(true)
        #expect(container.combinedServerStatus(Self.server) == .pinLocked(userName: "Kids"))
        try container.keychainService.delete(for: KeychainKeys.userID(serverID: Self.server.id))
        #expect(container.combinedServerStatus(Self.server) == .noSession)
    }

    @Test func passwordSignInNeverEntersAProfile() {
        let user = UserProfile(id: "p", name: "P", serverID: "s", hasPassword: false, avatar: nil, permissions: nil)
        let locked = UserProfile(id: "k", name: "K", serverID: "s", hasPassword: true, avatar: nil, permissions: nil)
        let account = SignedInAccount(accountID: "2", refreshToken: "r")
        #expect(!LoginViewModel.entersProfile(SignedInUser(user: user, accessToken: "a", account: account), approved: false))
        #expect(LoginViewModel.entersProfile(SignedInUser(user: user, accessToken: "a", account: account), approved: true))
        // An approved PIN profile without its proof ends on the picker, which asks.
        #expect(!LoginViewModel.entersProfile(SignedInUser(user: locked, accessToken: "a", account: account), approved: true))
    }

    // MARK: -

    private func profile(_ id: String, _ name: String, pin: Bool = false) -> UserProfile {
        UserProfile(id: id, name: name, serverID: Self.server.id, hasPassword: pin, avatar: nil, permissions: nil)
    }

    private func accountSession(keychain: InMemoryKeychain = InMemoryKeychain(), onlyKids: Bool = false,
                                kidsProof: String? = nil) throws -> DependencyContainer {
        let container = DependencyContainer(keychainService: keychain)
        let dtos = try SiloClient.decoder.decode(SiloProfileCollectionDTO.self, from: Data(Self.fixture("profiles").utf8)).items
        var profiles = dtos.map { $0.toProfile(serverID: Self.server.id, account: nil) }
        if onlyKids { profiles = profiles.filter { $0.id == Self.kidsID } }
        let signedIn = SignedInUser(user: profiles[0], accessToken: "access-1",
                                    account: SignedInAccount(accountID: "2", refreshToken: "refresh-1",
                                                             profileToken: kidsProof))
        try container.saveAccountSession(server: Self.server, signedIn: signedIn, profiles: profiles, enter: true)
        return container
    }
}
