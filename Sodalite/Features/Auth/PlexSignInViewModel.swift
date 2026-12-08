import Foundation
import Observation

/// What the sign-in screen asks plex.tv. `PlexAccountClient` in the app, a stub in tests.
@MainActor
protocol PlexSignInSource: AnyObject {
    func startSignIn() async throws -> PlexSignInCode
    func pollSignIn(_ code: PlexSignInCode) async throws -> PlexAccountToken?
    func servers(token: String) async throws -> [PlexResource]
    func homeUsers(token: String) async throws -> [PlexHomeUser]
}

extension PlexAccountClient: PlexSignInSource {}

/// "Sign in with Plex": a code for plex.tv/link, polled every two seconds until somebody entered it,
/// then every server the account can see, owned ones first and shared ones grouped by owner, all
/// selected. Continue imports the selection through `importer`.
@Observable
@MainActor
final class PlexSignInViewModel {
    enum Phase: Equatable {
        case requestingCode
        case code(PlexSignInCode)
        /// The code ran out before anyone entered it; the screen offers a new one.
        case codeExpired
        case loadingServers
        case choosingServers
        case importing
        case finished
        case failed(String)
    }

    struct ServerRow: Identifiable, Equatable {
        let resource: PlexResource
        /// plex.tv lists no connection this app would try, so it cannot be added.
        let isReachable: Bool
        var id: String { resource.clientIdentifier }
        var name: String { resource.name }
    }

    struct ServerGroup: Identifiable, Equatable {
        /// nil for the account's own servers, else the owner's name ("Shared by Anna").
        let sharedBy: String?
        let isOwned: Bool
        let rows: [ServerRow]
        var id: String { isOwned ? "owned" : "shared:" + (sharedBy ?? "") }
    }

    private(set) var phase: Phase = .requestingCode
    private(set) var groups: [ServerGroup] = []
    var selectedIDs: Set<String> = []
    /// Set when the screen was opened for one server the account turns out not to see.
    private(set) var noAccessMessage: String?

    var canContinue: Bool { phase == .choosingServers && !selectedIDs.isEmpty }

    let preselectServerID: String?
    let preselectServerName: String?

    private let source: PlexSignInSource
    private let importer: @MainActor (PlexAccountToken, [PlexResource], [PlexHomeUser]) async throws -> Void
    private let now: () -> Date
    private let pollInterval: Duration
    private var token: PlexAccountToken?
    private var homeUsers: [PlexHomeUser] = []
    /// The code request and its polling. The model owns it, so a button that asks for a new code
    /// and the screen's own task end up on one loop, and leaving the screen stops it (`stop`).
    private var pollTask: Task<Void, Never>?

    init(
        source: PlexSignInSource,
        preselectServerID: String? = nil,
        preselectServerName: String? = nil,
        now: @escaping () -> Date = Date.init,
        pollInterval: Duration = .seconds(2),
        importer: @escaping @MainActor (PlexAccountToken, [PlexResource], [PlexHomeUser]) async throws -> Void
    ) {
        self.source = source
        self.preselectServerID = preselectServerID
        self.preselectServerName = preselectServerName
        self.now = now
        self.pollInterval = pollInterval
        self.importer = importer
    }

    /// Asks for a code and polls it until it is entered, runs out or the task is cancelled. Once the
    /// servers are listed it does nothing, so a screen that reappears keeps its list.
    func start() async {
        switch phase {
        case .choosingServers, .importing, .finished, .loadingServers: return
        default: await runPolling()
        }
    }

    func requestNewCode() async {
        await runPolling()
    }

    /// Ends the code request and its polling, for a screen that went away.
    func stop() {
        pollTask?.cancel()
        pollTask = nil
    }

    /// Replaces any running loop with a new code and waits for it. Cancelling the caller (the
    /// screen's `.task`) cancels the loop too.
    private func runPolling() async {
        pollTask?.cancel()
        let task = Task { await self.requestCode() }
        pollTask = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// The page the QR code opens: plex.tv's own QR (`pins/qr/<code>`) encodes this link with the
    /// code filled in (measured 2026-12-08), so the phone lands on the form ready to confirm.
    nonisolated static func linkURL(for code: String) -> URL {
        var parts = URLComponents(string: "https://www.plex.tv/link/")!
        parts.queryItems = [URLQueryItem(name: "pin", value: code)]
        return parts.url!
    }

    func toggle(_ id: String) {
        guard groups.contains(where: { $0.rows.contains { $0.id == id && $0.isReachable } }) else { return }
        if selectedIDs.contains(id) { selectedIDs.remove(id) } else { selectedIDs.insert(id) }
    }

    func continueImport() async {
        guard canContinue, let token else { return }
        let chosen = groups.flatMap(\.rows).filter { selectedIDs.contains($0.id) && $0.isReachable }.map(\.resource)
        phase = .importing
        do {
            try await importer(token, chosen, homeUsers)
            phase = .finished
        } catch {
            phase = .failed(ErrorText.user(for: error))
        }
    }

    // MARK: -

    private func requestCode() async {
        phase = .requestingCode
        do {
            let code = try await source.startSignIn()
            // A loop that was replaced or stopped while its code was on the way shows nothing.
            guard !Task.isCancelled else { return }
            phase = .code(code)
            await poll(code)
        } catch is CancellationError {
            return
        } catch {
            phase = .failed(ErrorText.user(for: error))
        }
    }

    private func poll(_ code: PlexSignInCode) async {
        while phase == .code(code), !Task.isCancelled {
            if let expiresAt = code.expiresAt, now() >= expiresAt {
                phase = .codeExpired
                return
            }
            do {
                try await Task.sleep(for: pollInterval)
            } catch {
                return
            }
            guard phase == .code(code) else { return }
            do {
                guard let token = try await source.pollSignIn(code) else { continue }
                await loadServers(token)
                return
            } catch PlexAccountError.codeExpired {
                phase = .codeExpired
                return
            } catch PlexAccountError.ended, PlexAccountError.unexpectedAnswer {
                phase = .failed(String(localized: "plex.signIn.failed",
                                       defaultValue: "plex.tv did not accept the sign-in. Try again."))
                return
            } catch {
                // A dropped request: the next poll asks again.
            }
        }
    }

    private func loadServers(_ token: PlexAccountToken) async {
        phase = .loadingServers
        do {
            let resources = try await source.servers(token: token.token)
            let members = try await source.homeUsers(token: token.token)
            self.token = token
            homeUsers = members
            groups = Self.group(resources)
            selectedIDs = Set(groups.flatMap(\.rows).filter(\.isReachable).map(\.id))
            if let preselectServerID, !resources.contains(where: { $0.clientIdentifier == preselectServerID }) {
                noAccessMessage = String(
                    format: String(localized: "plex.signIn.noAccess %@",
                                   defaultValue: "This Plex account has no access to %@."),
                    preselectServerName ?? preselectServerID)
            }
            phase = .choosingServers
        } catch {
            phase = .failed(ErrorText.user(for: error))
        }
    }

    /// Owned servers first, then the shared ones in one group per owner, owners and servers by name.
    static func group(_ resources: [PlexResource]) -> [ServerGroup] {
        func rows(_ list: [PlexResource]) -> [ServerRow] {
            list.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                .map { ServerRow(resource: $0, isReachable: JellyfinServer(plexResource: $0) != nil) }
        }
        var result: [ServerGroup] = []
        let owned = resources.filter { $0.owned == true }
        if !owned.isEmpty { result.append(ServerGroup(sharedBy: nil, isOwned: true, rows: rows(owned))) }
        let shared = Dictionary(grouping: resources.filter { $0.owned != true }) { $0.sourceTitle ?? "" }
        for owner in shared.keys.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
            result.append(ServerGroup(sharedBy: owner.isEmpty ? nil : owner, isOwned: false, rows: rows(shared[owner] ?? [])))
        }
        return result
    }
}
