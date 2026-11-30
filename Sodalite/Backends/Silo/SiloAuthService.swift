import Foundation

/// Silo sign-in: password login, device login (Silo's Quick Connect), the account's profiles and
/// their PINs. A sign-in writes the tokens it receives into this backend's own client, so the
/// profile list that follows goes out with them.
final class SiloAuthService: AuthBackend {
    private let client: SiloClient
    private let serverID: String
    /// The account behind the client's token, once a request has named it.
    private var account: SiloAccountDTO?
    /// Approved device logins whose tokens were not handed out yet, keyed by device code. Silo
    /// sends them exactly once, in the poll that says `approved`.
    private var approved: [String: SiloDevicePollDTO] = [:]
    /// The earliest moment the next poll of a device code is welcome (`poll_after`).
    private var nextPoll: [String: ContinuousClock.Instant] = [:]
    private let clock = ContinuousClock()

    init(client: SiloClient, serverID: String) {
        self.client = client
        self.serverID = serverID
    }

    func login(username: String, password: String) async throws -> SignedInUser {
        let pair = try await client.send(
            SiloRequest(.post, "auth/login", body: SiloLoginBody(username: username, password: password), scope: .public),
            as: SiloTokenPairDTO.self)
        return try await signIn(with: pair, profileID: nil, profileToken: nil)
    }

    func initiateQuickConnect() async throws -> QuickConnectCode {
        let start = try await client.send(
            SiloRequest(.post, "auth/device/start",
                        body: SiloDeviceStartBody(deviceName: ClientDevice.name, devicePlatform: SiloDeviceHeaders.platform),
                        scope: .public),
            as: SiloDeviceStartDTO.self)
        let page = (start.verificationUriComplete ?? start.verificationUri).flatMap(URL.init(string:))
        return QuickConnectCode(
            secret: start.deviceCode,
            code: start.userCode,
            verificationURL: page,
            displayCode: SiloProfileMapping.displayCode(start.userCode),
            pollInterval: start.interval.map { .seconds(max(1, $0)) }
        )
    }

    func checkQuickConnect(secret: String) async throws -> Bool {
        if approved[secret] != nil { return true }
        if let due = nextPoll[secret], due > clock.now { try await clock.sleep(until: due) }
        let poll: SiloDevicePollDTO
        do {
            poll = try await client.send(
                SiloRequest(.post, "auth/device/poll", body: SiloDevicePollBody(deviceCode: secret), scope: .public),
                as: SiloDevicePollDTO.self)
        } catch let problem as SiloProblem where problem.status == 404 || problem.status == 410 {
            throw APIError.httpError(statusCode: 404, data: nil)
        }
        if let after = poll.pollAfter { nextPoll[secret] = clock.now + .seconds(max(1, after)) }
        switch poll.status {
        case .pending, .unknown:
            return false
        case .approved:
            guard poll.tokens != nil else { throw APIError.invalidResponse }
            approved[secret] = poll
            return true
        case .denied:
            throw APIError.unauthorized(message: nil)
        case .consumed, .canceled, .expired:
            // The login screen reads a 404 as "the code is gone, ask for a new one".
            throw APIError.httpError(statusCode: 404, data: nil)
        }
    }

    /// Hands out the tokens an approved poll kept, once. A second call finds nothing.
    func authenticateWithQuickConnect(secret: String) async throws -> SignedInUser {
        guard let poll = approved.removeValue(forKey: secret), let pair = poll.tokens else {
            throw APIError.unauthorized(message: nil)
        }
        nextPoll[secret] = nil
        return try await signIn(with: pair, profileID: poll.approvedProfileID, profileToken: poll.approvedProfileToken)
    }

    /// Silo has no public user list; its profiles need the account's token.
    func getPublicUsers() async throws -> [UserProfile] { [] }

    func listProfiles() async throws -> [UserProfile] {
        let profiles = try await fetchProfiles()
        return profiles.map { $0.toProfile(serverID: serverID, account: account) }
    }

    func verifyPIN(profileID: String, pin: String) async throws -> ProfileUnlock {
        do {
            let answer = try await client.send(
                SiloRequest(.post, "profiles/\(profileID)/verify-pin", body: SiloPINBody(pin: pin), scope: .account),
                as: SiloPINVerificationDTO.self)
            guard answer.valid else { return .wrong }
            return .unlocked(token: answer.profileToken.flatMap { $0.isEmpty ? nil : $0 }, expires: answer.expiresAt)
        } catch let problem as SiloProblem where problem.status == 429 {
            // Five wrong PINs in five minutes lock the profile for five minutes.
            return .lockedOut(retryAfter: problem.retryAfter ?? .seconds(300))
        }
    }

    func getCurrentUser(userID: String) async throws -> UserProfile {
        let account = try await client.send(SiloRequest("account/me", scope: .account), as: SiloAccountDTO.self)
        self.account = account
        guard let profile = try await fetchProfiles().first(where: { $0.id == userID }) else {
            throw APIError.httpError(statusCode: 404, data: nil)
        }
        return profile.toProfile(serverID: serverID, account: account)
    }

    /// The account's profiles stand in for a server's user table.
    func getAllUserIDs(candidateIDs: [String]) async throws -> [String] {
        try await fetchProfiles().map(\.id)
    }

    func revokeCurrentSession() async throws {
        try await client.send(SiloRequest(.post, "auth/logout", scope: .account))
    }

    // MARK: -

    private func fetchProfiles() async throws -> [SiloProfileDTO] {
        try await client.send(SiloRequest("profiles", scope: .account), as: SiloProfileCollectionDTO.self).items
    }

    /// Takes a fresh token pair into the client and answers with the profile it enters: the one an
    /// approver picked, else `SiloProfileMapping.entryProfile`.
    private func signIn(with pair: SiloTokenPairDTO, profileID: String?, profileToken: String?) async throws -> SignedInUser {
        client.accessToken = pair.accessToken
        client.refreshToken = pair.refreshToken
        account = pair.user
        let profiles = try await fetchProfiles()
        let entered = profileID.flatMap { id in profiles.first { $0.id == id } } ?? SiloProfileMapping.entryProfile(profiles)
        guard let entered, let accountID = pair.user?.id ?? account?.id else {
            throw APIError.invalidResponse
        }
        client.profileID = entered.id
        client.profileToken = entered.id == profileID ? profileToken : nil
        return SignedInUser(
            user: entered.toProfile(serverID: serverID, account: account),
            accessToken: pair.accessToken,
            account: SignedInAccount(
                accountID: accountID,
                refreshToken: pair.refreshToken,
                profileToken: entered.id == profileID ? profileToken : nil,
                username: pair.user?.username ?? account?.username
            )
        )
    }
}
