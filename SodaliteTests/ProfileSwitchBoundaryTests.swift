import Foundation
import Testing
@testable import Sodalite

/// Audit 2026-09-25, SESSION-3 and SESSION-4. A same-server profile switch cancels nothing, so work
/// that was started for profile A and comes back after the switch to B must see that A is no longer
/// active before it touches the session. Each test switches inside the round trip.
@Suite("Session work that outlives a profile switch", .serialized)
@MainActor
struct ProfileSwitchBoundaryTests {
    private let server = JellyfinServer(
        id: "srv-bnd", name: "Home", internalURL: URL(string: "http://10.0.0.3:8096"), externalURL: nil
    )
    private let seerrServer = SeerrServer(
        id: "seerr-bnd", internalURL: URL(string: "http://10.0.0.3:5055"), externalURL: nil
    )

    private func user(_ id: String, _ name: String) throws -> UserProfile {
        try JSONDecoder().decode(
            UserProfile.self,
            from: Data(#"{"Id":"\#(id)","Name":"\#(name)","ServerId":"srv-bnd"}"#.utf8)
        )
    }

    private var profileB: RememberedUser {
        RememberedUser(id: "user-b", serverID: server.id, name: "Kid", imageTag: nil, token: "token-b")
    }

    /// Signed in as A, with B remembered beside it.
    private func session(http: HookedHTTPClient, passwordForA: String?) throws -> DependencyContainer {
        let container = DependencyContainer(keychainService: InMemoryKeychain(), httpClient: http)
        try container.saveSession(
            server: server, user: try user("user-a", "Parent"), token: "token-a", password: passwordForA
        )
        try container.rememberUser(profileB)
        return container
    }

    private func activeUserSlot(_ container: DependencyContainer) -> String? {
        try? container.keychainService.loadString(for: KeychainKeys.userID(serverID: server.id))
    }

    private func isUnreachable(_ check: DependencyContainer.SessionCheck) -> Bool {
        if case .unreachable = check { return true }
        return false
    }

    // MARK: SESSION-4

    /// The stored password would mint A a fresh token, and saving it used to put A back in charge
    /// of the session while the screen showed B.
    @Test func aRefusalForTheLastProfileDoesNotSignItBackIn() async throws {
        let http = HookedHTTPClient()
        http.responses["/Users/AuthenticateByName"] = Data(#"""
        {"User":{"Id":"user-a","Name":"Parent","ServerId":"srv-bnd"},
         "AccessToken":"fresh-a","ServerId":"srv-bnd"}
        """#.utf8)
        let container = try session(http: http, passwordForA: "hunter2")
        http.onRequest["/Users/Me"] = { try? container.switchToUser(profileB, server: server) }

        let check = await container.checkActiveSession()

        #expect(isUnreachable(check))
        #expect(activeUserSlot(container) == "user-b")
        #expect(container.liveConnection.accessToken == "token-b")
    }

    /// Same, with the switch landing while the re-login is in flight.
    @Test func aSwitchDuringTheReloginKeepsTheNewProfile() async throws {
        let http = HookedHTTPClient()
        http.responses["/Users/AuthenticateByName"] = Data(#"""
        {"User":{"Id":"user-a","Name":"Parent","ServerId":"srv-bnd"},
         "AccessToken":"fresh-a","ServerId":"srv-bnd"}
        """#.utf8)
        let container = try session(http: http, passwordForA: "hunter2")
        http.onRequest["/Users/AuthenticateByName"] = { try? container.switchToUser(profileB, server: server) }

        let check = await container.checkActiveSession()

        #expect(isUnreachable(check))
        #expect(activeUserSlot(container) == "user-b")
        #expect(container.liveConnection.accessToken == "token-b")
        #expect(container.listRememberedUsers(serverID: server.id).map(\.id).sorted() == ["user-a", "user-b"])
    }

    /// Without a password the refusal drops the profile, and the slots it deleted were B's by then.
    @Test func aRefusalForTheLastProfileDoesNotEndTheNewOne() async throws {
        let http = HookedHTTPClient()
        let container = try session(http: http, passwordForA: nil)
        let appState = AppState()
        container.appState = appState
        http.onRequest["/Users/Me"] = { try? container.switchToUser(profileB, server: server) }

        let check = await container.checkActiveSession()

        #expect(isUnreachable(check))
        #expect(activeUserSlot(container) == "user-b")
        #expect(container.liveConnection.accessToken == "token-b")
        #expect(appState.rejectedProfileName == nil)
    }

    // MARK: SESSION-3

    private func seerrSession(
        auth: HookedSeerrAuth, seerr: SeerrServer? = nil
    ) throws -> (DependencyContainer, AppState) {
        let container = try session(http: HookedHTTPClient(), passwordForA: nil)
        container.serverProbe = { _, _, _ in true }
        container.seerrProbe = { _ in true }
        container.seerrAuthService = auth
        container.seerrClient.sessionCookie = "cookie-a"
        _ = try container.saveSeerrSession(
            server: seerr ?? seerrServer, forJellyfinUserID: "user-a", jellyfinServerID: server.id
        )
        let appState = AppState()
        container.appState = appState
        appState.setAuthenticated(server: server, user: try user("user-a", "Parent"))
        return (container, appState)
    }

    private func switchToB(_ container: DependencyContainer, _ appState: AppState) {
        try? container.switchToUser(profileB, server: server)
        appState.setAuthenticated(server: server, user: try! user("user-b", "Kid"))
    }

    /// B has no Seerr. A's late answer used to connect B's Catalog as A's Seerr user.
    @Test func aLateConnectionForTheLastProfileIsDropped() async throws {
        let auth = HookedSeerrAuth(result: .success(SeerrUser.stub(id: 1)))
        let (container, appState) = try seerrSession(auth: auth)
        auth.onCurrentUser = { switchToB(container, appState) }

        await container.applySeerrSession(forJellyfinUserID: "user-a", jellyfinServerID: server.id)

        #expect(appState.activeSeerrUser == nil)
    }

    /// B is connected. A's late transport failure used to disconnect it.
    @Test func aLateFailureForTheLastProfileLeavesTheNewConnection() async throws {
        let auth = HookedSeerrAuth(result: .failure(URLError(.timedOut)))
        let (container, appState) = try seerrSession(auth: auth)
        auth.onCurrentUser = {
            switchToB(container, appState)
            appState.setSeerrConnected(server: seerrServer, user: SeerrUser.stub(id: 2), for: container.activeProfileRef())
        }

        await container.applySeerrSession(forJellyfinUserID: "user-a", jellyfinServerID: server.id)

        #expect(appState.activeSeerrUser?.id == 2)
    }

    /// Nothing changed during the round trip: the outcome lands as before.
    @Test func anAnswerForTheStillActiveProfileIsApplied() async throws {
        let auth = HookedSeerrAuth(result: .success(SeerrUser.stub(id: 1)))
        let (container, appState) = try seerrSession(auth: auth)

        await container.applySeerrSession(forJellyfinUserID: "user-a", jellyfinServerID: server.id)

        #expect(appState.activeSeerrUser?.id == 1)
        #expect(container.myRequestsSeerrUserID == 1)
    }

    /// Until B's own Seerr sync lands, A's Seerr user is still connected. Its requests are not B's.
    @Test func theLastProfilesSeerrUserOwnsNoRequestsOfTheNextOne() async throws {
        let auth = HookedSeerrAuth(result: .success(SeerrUser.stub(id: 1)))
        let (container, appState) = try seerrSession(auth: auth)
        await container.applySeerrSession(forJellyfinUserID: "user-a", jellyfinServerID: server.id)

        switchToB(container, appState)

        #expect(appState.activeSeerrUser?.id == 1)
        #expect(container.myRequestsSeerrUserID == nil)
    }

    // MARK: Why Seerr is not connected

    /// The Catalog offered "Set up Seerr" to a profile whose Seerr was only out of reach.
    @Test func anUnansweredSeerrIsUnreachableNotUnconfigured() async throws {
        let auth = HookedSeerrAuth(result: .failure(URLError(.timedOut)))
        let (container, appState) = try seerrSession(auth: auth)
        auth.onCurrentUser = { #expect(appState.seerrLink == .checking) }

        await container.applySeerrSession(
            forJellyfinUserID: "user-a", jellyfinServerID: server.id, disconnectUnlessConnected: false
        )
        #expect(appState.seerrLink == .unreachable)

        container.seerrAuthService = HookedSeerrAuth(result: .success(SeerrUser.stub(id: 1)))
        await container.retrySeerrConnection()
        #expect(appState.isSeerrConnected)
    }

    /// Last used away from home, now at home behind a router that cannot reach its own public
    /// address: Retry has to find the LAN address instead of asking the public one again.
    @Test func aRetryFindsSeerrAtItsOtherAddress() async throws {
        let lan = URL(string: "http://10.0.0.3:5055")!
        let seerr = SeerrServer(
            id: "seerr-bnd-two-slots", internalURL: lan, externalURL: URL(string: "https://seerr.example.com")
        )
        let auth = HookedSeerrAuth(result: .failure(URLError(.timedOut)))
        let (container, appState) = try seerrSession(auth: auth, seerr: seerr)
        container.seerrProbe = { $0 == lan }
        container.serverRouteStore.setLastRoute(.external, serverID: container.seerrRouteKey(seerr.id))
        await container.applySeerrSession(
            forJellyfinUserID: "user-a", jellyfinServerID: server.id, disconnectUnlessConnected: false
        )
        #expect(appState.seerrLink == .unreachable)

        let retried = HookedSeerrAuth(result: .success(SeerrUser.stub(id: 1)))
        var asked: URL?
        retried.onCurrentUser = { asked = container.seerrClient.baseURL }
        container.seerrAuthService = retried
        await container.retrySeerrConnection()

        #expect(asked == lan)
        #expect(appState.isSeerrConnected)
    }

    /// Out of the house with the public address down: the next launch at home still starts on the LAN one.
    @Test func anUnansweredSeerrKeepsItsLastRoute() async throws {
        let seerr = SeerrServer(
            id: "seerr-bnd-keeps-route", internalURL: URL(string: "http://10.0.0.3:5055"),
            externalURL: URL(string: "https://seerr.example.com")
        )
        let (container, _) = try seerrSession(
            auth: HookedSeerrAuth(result: .failure(URLError(.timedOut))), seerr: seerr)
        container.seerrProbe = { _ in false }
        let key = container.seerrRouteKey(seerr.id)
        container.serverRouteStore.setLastRoute(.internal, serverID: key)
        container.currentPathReading = { nil }
        container.serverProbe = { _, _, _ in false }

        await container.resolveRoutesToTheEnd()

        #expect(container.serverRouteStore.lastRoute(serverID: key) == .internal)
    }

    /// Coming home finds the address that works; the Catalog must not wait for Retry to say so.
    @Test func aRoutePassThatFindsSeerrConnectsIt() async throws {
        let auth = HookedSeerrAuth(result: .success(SeerrUser.stub(id: 1)))
        let (container, appState) = try seerrSession(auth: auth)
        appState.seerrLink = .unreachable

        await container.resolveRoutesToTheEnd()
        for _ in 0..<200 where !appState.isSeerrConnected { try await Task.sleep(for: .milliseconds(10)) }

        #expect(appState.isSeerrConnected)
    }

    /// The switch path disconnects the previous profile's Seerr and still has to say why.
    @Test func aSwitchToAnUnreachableSeerrDisconnectsAndSaysSo() async throws {
        let auth = HookedSeerrAuth(result: .failure(URLError(.timedOut)))
        let (container, appState) = try seerrSession(auth: auth)
        appState.setSeerrConnected(server: seerrServer, user: SeerrUser.stub(id: 2), for: nil)

        await container.applySeerrSession(forJellyfinUserID: "user-a", jellyfinServerID: server.id)

        #expect(!appState.isSeerrConnected)
        #expect(appState.seerrLink == .unreachable)
    }

    @Test func aProfileWithoutSeerrIsUnconfigured() async throws {
        let auth = HookedSeerrAuth(result: .failure(URLError(.timedOut)))
        let (container, appState) = try seerrSession(auth: auth)
        appState.seerrLink = .unreachable
        switchToB(container, appState)

        await container.applySeerrSession(forJellyfinUserID: "user-b", jellyfinServerID: server.id)

        #expect(appState.seerrLink == .notConfigured)
    }

    /// The next profile's Seerr has not been asked yet, so nothing may say it is out of reach.
    @Test func aSwitchForgetsThatThePreviousSeerrDidNotAnswer() throws {
        let (_, appState) = try seerrSession(auth: HookedSeerrAuth(result: .failure(URLError(.timedOut))))
        appState.seerrLink = .unreachable
        appState.setAuthenticated(server: server, user: try user("user-a", "Parent"))
        #expect(appState.seerrLink == .unreachable)
        appState.setAuthenticated(server: server, user: try user("user-b", "Child"))
        #expect(appState.seerrLink == .notConfigured)
    }

    @Test func theCatalogWaitsOnlyWhileTheAnswerIsOpen() {
        #expect(SeerrLink.checking.blockingState(jellyfin: .unknown) == nil)
        #expect(SeerrLink.checking.blockingState(jellyfin: .reachable) == nil)
        #expect(SeerrLink.checking.blockingState(jellyfin: .offNetwork) == .unreachable)
        #expect(SeerrLink.unreachable.blockingState(jellyfin: .reachable) == .unreachable)
        #expect(SeerrLink.unreachable.blockingState(jellyfin: .noNetwork) == .noNetwork)
        #expect(SeerrLink.notConfigured.blockingState(jellyfin: .unreachable) == nil)
    }

    // MARK: Stubs

    /// Paths without a canned response answer 401. A hook runs once, on the main actor, while the
    /// request for its path is in flight.
    final class HookedHTTPClient: HTTPClientProtocol, @unchecked Sendable {
        var responses: [String: Data] = [:]
        var onRequest: [String: @MainActor @Sendable () -> Void] = [:]

        private func runHook(_ path: String) async {
            if let hook = onRequest.removeValue(forKey: path) { await MainActor.run { hook() } }
        }

        func request<T: Decodable>(
            baseURL: URL,
            endpoint: APIEndpoint,
            headers: [String: String],
            responseType: T.Type
        ) async throws -> T {
            await runHook(endpoint.path)
            guard let data = responses[endpoint.path] else { throw APIError.unauthorized(message: nil) }
            return try JSONDecoder().decode(T.self, from: data)
        }

        func request(baseURL: URL, endpoint: APIEndpoint, headers: [String: String]) async throws {
            await runHook(endpoint.path)
        }

        func requestData(
            baseURL: URL,
            endpoint: APIEndpoint,
            headers: [String: String]
        ) async throws -> (Data, HTTPURLResponse) {
            await runHook(endpoint.path)
            throw APIError.unauthorized(message: nil)
        }
    }

    final class HookedSeerrAuth: SeerrAuthServiceProtocol, @unchecked Sendable {
        let result: Result<SeerrUser, any Error>
        var onCurrentUser: (@MainActor @Sendable () -> Void)?

        init(result: Result<SeerrUser, any Error>) { self.result = result }

        func currentUser() async throws -> SeerrUser {
            if let hook = onCurrentUser {
                onCurrentUser = nil
                await MainActor.run { hook() }
            }
            return try result.get()
        }

        func loginWithJellyfin(username: String, password: String) async throws -> SeerrUser {
            throw APIError.unauthorized(message: nil)
        }

        func loginWithLocal(email: String, password: String) async throws -> SeerrUser {
            throw APIError.unauthorized(message: nil)
        }

        func publicSettings() async throws -> SeerrPublicSettings {
            throw APIError.unauthorized(message: nil)
        }

        func logout() async throws {}
    }
}

private extension SeerrUser {
    static func stub(id: Int) -> SeerrUser {
        try! JSONDecoder().decode(SeerrUser.self, from: Data(#"{"id":\#(id)}"#.utf8))
    }
}
