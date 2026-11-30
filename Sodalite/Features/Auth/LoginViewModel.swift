import Foundation
import Observation

@Observable
final class LoginViewModel {
    var username = ""
    var password = ""
    var isLoading = false
    var errorMessage: String?
    var loginSucceeded = false

    var quickConnectCode: String?
    /// Where the person approves a device sign-in, when the server names a page for it (Silo).
    var quickConnectVerificationURL: URL?
    /// The approval page as the screen spells it: without the code, which is shown on its own.
    var quickConnectVerificationText: String? {
        guard let url = quickConnectVerificationURL,
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        parts.query = nil
        parts.fragment = nil
        return parts.string
    }
    var isPollingQuickConnect = false

    // savedPassword set only for regular (non-Quick-Connect) logins; cached in keychain so Seerr can reuse it.
    var authResult: (server: JellyfinServer, user: UserProfile, token: String, savedPassword: String?)?
    /// An account sign-in (Silo): the account and every profile it holds, all remembered at once.
    private var accountResult: (signedIn: SignedInUser, profiles: [UserProfile])?

    let server: JellyfinServer
    /// This sign-in's own backend (see `DependencyContainer.makeSignInBackend`); never the live one.
    let signInBackend: any MediaBackend

    private let keychainService: KeychainServiceProtocol
    private let dependencies: DependencyContainer
    /// Kept to backfill `avatar` from `/Users/Public`: some Jellyfin omit the tag on the auth response, else the avatar disappears after login.
    private let preSelectedUser: UserProfile?
    private var quickConnectSecret: String?
    private var quickConnectInterval: Duration = .seconds(3)
    private var quickConnectTask: Task<Void, Never>?

    init(
        server: JellyfinServer,
        preSelectedUser: UserProfile? = nil,
        dependencies: DependencyContainer
    ) {
        self.server = server
        self.signInBackend = dependencies.makeSignInBackend(for: server)
        self.keychainService = dependencies.keychainService
        self.dependencies = dependencies
        self.preSelectedUser = preSelectedUser
        // Pre-fill username when picked from `/Users/Public`, leaving only the password to enter.
        if let preSelectedUser {
            self.username = preSelectedUser.name
        }
    }

    func login() async {
        guard !username.trimmingCharacters(in: .whitespaces).isEmpty else { return }

        isLoading = true
        errorMessage = nil

        do {
            let response = try await signInBackend.auth.login(username: username, password: password)
            if response.account != nil {
                // The account's refresh token keeps it signed in, so the password is not kept.
                try await finishAccountSignIn(response)
                return
            }
            authResult = (server, enriched(response.user), response.accessToken, password)
            isLoading = false
            loginSucceeded = true
        } catch {
            errorMessage = ErrorText.user(for: error)
            isLoading = false
        }
    }

    /// Backfills `avatar` from the picker's user, but only when the IDs match so we never mislabel an avatar.
    private func enriched(_ user: UserProfile) -> UserProfile {
        guard user.avatar == nil,
              let preSelectedUser,
              preSelectedUser.id == user.id,
              let avatar = preSelectedUser.avatar
        else { return user }
        return UserProfile(
            id: user.id,
            name: user.name,
            serverID: user.serverID,
            hasPassword: user.hasPassword,
            avatar: avatar,
            permissions: user.permissions
        )
    }

    func startQuickConnect() async {
        errorMessage = nil

        do {
            let response = try await signInBackend.auth.initiateQuickConnect()
            quickConnectCode = response.displayCode
            quickConnectVerificationURL = response.verificationURL
            quickConnectInterval = response.pollInterval ?? .seconds(3)
            quickConnectSecret = response.secret
            isPollingQuickConnect = true
            startPolling()
        } catch {
            errorMessage = ErrorText.user(for: error)
        }
    }

    func stopQuickConnect() {
        quickConnectTask?.cancel()
        quickConnectTask = nil
        isPollingQuickConnect = false
        quickConnectCode = nil
        quickConnectVerificationURL = nil
        quickConnectSecret = nil
    }

    private func startPolling() {
        quickConnectTask?.cancel()
        quickConnectTask = Task { [weak self] in
            guard let self, let secret = self.quickConnectSecret else { return }

            // Hard cap for servers that keep answering "not authorized" without ever invalidating the secret, so the UI can't show a dead code forever.
            let deadline = Date().addingTimeInterval(6 * 60)

            while !Task.isCancelled && self.isPollingQuickConnect {
                guard Date() < deadline else {
                    self.expireQuickConnect()
                    return
                }
                try? await Task.sleep(for: self.quickConnectInterval)
                guard !Task.isCancelled else { return }

                do {
                    let isAuthorized = try await self.signInBackend.auth.checkQuickConnect(secret: secret)
                    if isAuthorized {
                        self.isPollingQuickConnect = false
                        await self.authenticateQuickConnect()
                        return
                    }
                } catch let error as APIError where error.isNotFound || error.isUnauthorized {
                    // Server no longer knows the secret (expired/consumed); polling can't succeed, so surface it.
                    self.expireQuickConnect()
                    return
                } catch {
                    // Transient network error: keep polling.
                }
            }
        }
    }

    private func expireQuickConnect() {
        stopQuickConnect()
        errorMessage = String(
            localized: "login.quickConnect.expired",
            defaultValue: "The code expired. Request a new one."
        )
    }

    private func authenticateQuickConnect() async {
        guard let secret = quickConnectSecret else { return }

        isLoading = true
        errorMessage = nil

        do {
            let response = try await signInBackend.auth.authenticateWithQuickConnect(secret: secret)
            if response.account != nil {
                try await finishAccountSignIn(response)
                return
            }
            authResult = (server, enriched(response.user), response.accessToken, String?.none)
            isLoading = false
            loginSucceeded = true
        } catch {
            errorMessage = ErrorText.user(for: error)
            isLoading = false
        }
    }

    /// An account sign-in imports every profile of the account. The profile it enters asks its PIN
    /// first when it has one and no approver entered it already; a cancel leaves the sign-in screen
    /// as it was.
    private func finishAccountSignIn(_ response: SignedInUser) async throws {
        let profiles = try await signInBackend.auth.listProfiles()
        var signedIn = response
        if response.user.hasPassword == true, response.account?.profileToken == nil {
            let proof = ProofBox()
            let backend = signInBackend
            let profileID = response.user.id
            let unlocked = await dependencies.parentalGate.challengeServerPIN(
                for: ProfileRef(serverID: server.id, userID: profileID)
            ) { pin in
                do {
                    switch try await backend.auth.verifyPIN(profileID: profileID, pin: pin) {
                    case .unlocked(let token, _):
                        proof.token = token
                        return .unlocked
                    case .wrong: return .wrong
                    case .lockedOut(let retryAfter):
                        return .lockedOut(until: Date.now.addingTimeInterval(TimeInterval(retryAfter.components.seconds)))
                    }
                } catch {
                    return .failed
                }
            }
            guard unlocked else {
                isLoading = false
                return
            }
            signedIn.account?.profileToken = proof.token
        }
        accountResult = (signedIn, profiles)
        authResult = (server, signedIn.user, signedIn.accessToken, String?.none)
        isLoading = false
        loginSucceeded = true
    }

    func finalizeAuth() throws {
        if let account = accountResult {
            try dependencies.saveAccountSession(server: server, signedIn: account.signedIn, profiles: account.profiles)
            return
        }
        guard let result = authResult else { return }
        try dependencies.saveSession(
            server: result.server,
            user: result.user,
            token: result.token,
            password: result.savedPassword
        )
    }
}

/// Carries the profile token out of the PIN check's closure.
@MainActor
private final class ProofBox {
    var token: String?
}
