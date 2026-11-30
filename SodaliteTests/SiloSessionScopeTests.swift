import Foundation
import Testing
@testable import Sodalite

/// What belongs to one Silo account and one Silo server stays there: a sign-out on all devices
/// revokes the login session even with an expired access token, no removal of an account profile
/// travels through iCloud, and another Silo server gets a backend of its own.
@Suite("Silo session scope", .serialized)
@MainActor
struct SiloSessionScopeTests {
    typealias Wire = SiloPlaybackTests.Wire

    private static let server = JellyfinServer(
        id: "silo-scope-1", name: "Living Room", url: URL(string: "https://silo.example.com")!, backend: .silo)
    private static let primaryID = "b38d3867-53c3-4bbc-aa29-1dba1f49be3f"
    private static let kidsID = "2d4225f1-5748-4aa2-bfa4-db83f74bb97d"
    private nonisolated static let notFound = #"{"type":"https://siloserver.org/docs/api/v2/problems/not_found","status":404}"#

    private func accountSession(_ wire: Wire) throws -> DependencyContainer {
        let container = DependencyContainer(
            keychainService: InMemoryKeychain(),
            httpClient: wire,
            defaults: UserDefaults(suiteName: "silo-scope-\(UUID().uuidString)")!
        )
        let dtos = try SiloClient.decoder.decode(
            SiloProfileCollectionDTO.self, from: Data(SiloAuthTests.fixture("profiles").utf8)).items
        let profiles = dtos.map { $0.toProfile(serverID: Self.server.id, account: nil) }
        let signedIn = SignedInUser(user: profiles[0], accessToken: "access-1",
                                    account: SignedInAccount(accountID: "2", refreshToken: "refresh-1"))
        try container.saveAccountSession(server: Self.server, signedIn: signedIn, profiles: profiles, enter: true)
        return container
    }

    private func kids(_ container: DependencyContainer) throws -> RememberedUser {
        try #require(container.listRememberedUsers(serverID: Self.server.id).first { $0.id == Self.kidsID })
    }

    // MARK: F1

    /// The remembered access token is past its 8 h life. The logout renews it with the refresh
    /// token and goes out again, rather than reading the 401 as "already revoked".
    @Test func signOutEverywhereRenewsAnExpiredAccountToken() async throws {
        let wire = Wire { method, path, attempt in
            switch (method, path) {
            case ("POST", "/api/v2/auth/logout"): attempt == 1 ? (401, #"{"status":401}"#) : (204, "")
            case ("POST", "/api/v2/auth/refresh"):
                (200, #"{"access_token":"access-2","refresh_token":"refresh-2","expires_in":28800}"#)
            default: (404, Self.notFound)
            }
        }
        let container = try accountSession(wire)

        let outcome = try await container.signOutEverywhere(try kids(container), server: Self.server)

        let refreshes = wire.sent("POST", "/api/v2/auth/refresh")
        #expect(refreshes.count == 1)
        #expect(refreshes.first?.json["refresh_token"] as? String == "refresh-1")
        let logouts = wire.sent("POST", "/api/v2/auth/logout")
        #expect(logouts.count == 2)
        #expect(logouts.last?.headers["Authorization"] == "Bearer access-2")
        #expect(outcome == .endedActiveSession)
        #expect(container.listRememberedUsers(serverID: Self.server.id).isEmpty)
    }

    /// Without a refresh token the 401 proves nothing: the login session may still be alive.
    @Test func anExpiredTokenWithoutRefreshTokenRevokesNothing() async throws {
        let wire = Wire { _, path, _ in
            path == "/api/v2/auth/logout" ? (401, #"{"status":401}"#) : (404, Self.notFound)
        }
        let container = try accountSession(wire)
        try container.keychainService.delete(for: KeychainKeys.siloRefreshToken(serverID: Self.server.id))
        let before = container.listRememberedUsers(serverID: Self.server.id).map(\.id)

        await #expect(throws: APIError.self) {
            try await container.signOutEverywhere(try kids(container), server: Self.server)
        }
        #expect(container.listRememberedUsers(serverID: Self.server.id).map(\.id) == before)
    }

    // MARK: F2

    /// Plain sign-out, forget and drop of a Silo profile write no tombstone, so another device
    /// signed in to the same account keeps its profiles.
    @Test func noSiloRemovalWritesATombstone() throws {
        let container = try accountSession(Wire { _, _, _ in (404, Self.notFound) })
        try container.forgetUser(id: Self.kidsID, serverID: Self.server.id)
        container.signOutOfActiveProfile()

        #expect(container.listForgottenUsers(serverID: Self.server.id).isEmpty)
        let payload = try #require(container.collectServerPayload(serverID: Self.server.id, stamp: .now))
        #expect(payload.forgottenUsers == nil)
    }

    /// A tombstone from another device (an older build) never takes a Silo profile here.
    @Test func aCloudTombstoneLeavesSiloProfilesAlone() throws {
        let container = try accountSession(Wire { _, _, _ in (404, Self.notFound) })
        var payload = try #require(container.collectServerPayload(serverID: Self.server.id, stamp: .now))
        payload.forgottenUsers = [Self.kidsID: Date.now.addingTimeInterval(3600)]

        container.applyServerPayload(payload)

        #expect(container.listRememberedUsers(serverID: Self.server.id).contains { $0.id == Self.kidsID })
        #expect(container.listForgottenUsers(serverID: Self.server.id)[Self.kidsID] == nil)
    }

    // MARK: F3

    /// A switch from one Silo server to another builds a backend for the second, so its profiles
    /// carry the second server's id.
    @Test func anotherSiloServerGetsABackendOfItsOwn() async throws {
        let wire = Wire { method, path, _ in
            switch (method, path) {
            case ("GET", "/api/v2/account/me"): (200, #"{"id":"2","username":"u"}"#)
            case ("GET", "/api/v2/profiles"): (200, SiloAuthTests.fixture("profiles"))
            default: (404, Self.notFound)
            }
        }
        let container = DependencyContainer(
            keychainService: InMemoryKeychain(), httpClient: wire,
            defaults: UserDefaults(suiteName: "silo-scope-\(UUID().uuidString)")!)
        let serverA = JellyfinServer(id: "silo-a", name: "A", url: URL(string: "https://a.example.com")!, backend: .silo)
        let serverB = JellyfinServer(id: "silo-b", name: "B", url: URL(string: "https://b.example.com")!, backend: .silo)
        for server in [serverA, serverB] {
            try container.addServer(server)
            try container.keychainService.save(server.id, for: KeychainKeys.activeServerID)
            container.pointLive(at: server, url: server.url, token: "access")
        }

        let user = try await container.jellyfinAuthService.getCurrentUser(userID: Self.primaryID)
        #expect(user.serverID == serverB.id)
        #expect(wire.sent.last?.baseURL == serverB.url)
    }
}
