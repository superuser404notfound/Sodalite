import Foundation
import Testing
@testable import Sodalite

nonisolated struct SiloLiveConfig: Sendable {
    let url: URL
    let user: String
    let password: String
    /// A profile PIN to check, optional.
    let pin: String?

    static var current: SiloLiveConfig? {
        let env = ProcessInfo.processInfo.environment
        guard let raw = env["SODALITE_SILO_URL"], let url = URL(string: raw),
              let user = env["SODALITE_SILO_USER"], let password = env["SODALITE_SILO_PASSWORD"] else { return nil }
        return SiloLiveConfig(url: url, user: user, password: password, pin: env["SODALITE_SILO_PIN"])
    }
}

/// The sign-in against a real Silo (`/api/v2`). Off unless a server is named:
///
///     TEST_RUNNER_SODALITE_SILO_URL=http://127.0.0.1:8080 \
///     TEST_RUNNER_SODALITE_SILO_USER=… TEST_RUNNER_SODALITE_SILO_PASSWORD=… \
///     TEST_RUNNER_SODALITE_SILO_PIN=… \
///     xcodebuild test … -only-testing:SodaliteTests/SiloLiveServerTests
///
/// The account needs two profiles, one of them with a PIN. It signs in and out once; a wrong PIN
/// is tried once, which counts against the profile's five tries.
@Suite("Silo live server", .serialized, .enabled(if: SiloLiveConfig.current != nil))
@MainActor
struct SiloLiveServerTests {
    @Test func signInListsProfiles() async throws {
        let config = try #require(SiloLiveConfig.current)
        let client = SiloClient()
        client.baseURL = config.url
        let auth = SiloAuthService(client: client, serverID: "live")

        let signedIn = try await auth.login(username: config.user, password: config.password)
        let account = try #require(signedIn.account)
        #expect(!account.refreshToken.isEmpty)
        #expect(!signedIn.accessToken.isEmpty)

        let profiles = try await auth.listProfiles()
        #expect(profiles.count >= 2)
        #expect(profiles.contains { $0.id == signedIn.user.id })
        #expect(profiles.contains { $0.hasPassword == true })
        // The profile a password sign-in enters has no PIN when the account has one without.
        #expect(signedIn.user.hasPassword != true)

        let current = try await auth.getCurrentUser(userID: signedIn.user.id)
        #expect(current.id == signedIn.user.id)
        #expect(try await auth.getAllUserIDs(candidateIDs: []).count == profiles.count)

        let locked = try #require(profiles.first { $0.hasPassword == true })
        #expect(try await auth.verifyPIN(profileID: locked.id, pin: "0000") == .wrong || config.pin == "0000")
        if let pin = config.pin {
            guard case .unlocked(let token, _) = try await auth.verifyPIN(profileID: locked.id, pin: pin) else {
                Issue.record("the right PIN did not unlock \(locked.name)")
                return
            }
            #expect(token?.isEmpty == false)
        }

        let code = try await auth.initiateQuickConnect()
        #expect(code.displayCode.count == 9)
        #expect(code.verificationURL != nil)
        #expect(try await auth.checkQuickConnect(secret: code.secret) == false)

        try await auth.revokeCurrentSession()
        await #expect(throws: (any Error).self) {
            _ = try await SiloAuthService(client: client, serverID: "live").getCurrentUser(userID: signedIn.user.id)
        }
    }
}
