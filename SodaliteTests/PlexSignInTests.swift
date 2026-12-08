import Foundation
import Testing
@testable import Sodalite

/// The "Sign in with Plex" screen's model: the code, its expiry, the server list and the import.
@Suite("Plex sign-in")
@MainActor
struct PlexSignInTests {
    typealias D = PlexTestData

    /// plex.tv as the screen sees it. Each `startSignIn` hands out the next code; a poll answers with
    /// the token once `enteredAfter` polls of that code went by.
    private final class Source: PlexSignInSource {
        var codes: [PlexSignInCode]
        var enteredAfter: Int?
        var resources: [PlexResource] = []
        var users: [PlexHomeUser] = []
        private(set) var started = 0
        private(set) var polls = 0

        init(codes: [PlexSignInCode], enteredAfter: Int? = nil) {
            self.codes = codes
            self.enteredAfter = enteredAfter
        }

        func startSignIn() async throws -> PlexSignInCode {
            defer { started += 1 }
            polls = 0
            return codes[min(started, codes.count - 1)]
        }

        func pollSignIn(_ code: PlexSignInCode) async throws -> PlexAccountToken? {
            polls += 1
            guard let enteredAfter, polls >= enteredAfter, code == codes.last else { return nil }
            return D.token(D.accountA)
        }

        func servers(token: String) async throws -> [PlexResource] { resources }
        func homeUsers(token: String) async throws -> [PlexHomeUser] { users }
    }

    private static let clock = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private static func code(_ text: String, id: Int, expiresIn: TimeInterval) -> PlexSignInCode {
        PlexSignInCode(id: id, code: text, qrURL: nil, expiresAt: clock.addingTimeInterval(expiresIn))
    }

    @Test func codeExpiryOffersNewCode() async throws {
        let stale = Self.code("S3S7", id: 1, expiresIn: -1)
        let fresh = Self.code("K9P2", id: 2, expiresIn: 900)
        let source = Source(codes: [stale, fresh], enteredAfter: 2)
        source.resources = [D.resource(id: D.serverOne, name: "One", token: "s1")]
        var imported: [PlexResource] = []
        let vm = PlexSignInViewModel(source: source, now: { Self.clock }, pollInterval: .zero) { _, servers, _ in
            imported = servers
        }

        await vm.start()
        #expect(vm.phase == .codeExpired)

        await vm.requestNewCode()
        #expect(source.started == 2)
        #expect(vm.phase == .choosingServers)
        #expect(vm.selectedIDs == [D.serverOne])

        await vm.continueImport()
        #expect(vm.phase == .finished)
        #expect(imported.map(\.clientIdentifier) == [D.serverOne])
    }

    @Test func serversListOwnedFirstThenSharedByOwner() async throws {
        let source = Source(codes: [Self.code("AAAA", id: 1, expiresIn: 900)], enteredAfter: 1)
        source.resources = [
            D.resource(id: "z", name: "Zeta", owned: false, sourceTitle: "Mara", token: "t"),
            D.resource(id: "b", name: "Beta", owned: false, sourceTitle: "Anna", token: "t"),
            D.resource(id: "m", name: "Mine", owned: true, token: "t"),
            D.resource(id: "x", name: "Off", owned: false, sourceTitle: "Anna", token: "t", reachable: false),
        ]
        let vm = PlexSignInViewModel(source: source, now: { Self.clock }, pollInterval: .zero) { _, _, _ in }
        await vm.start()

        #expect(vm.groups.map(\.sharedBy) == [nil, "Anna", "Mara"])
        #expect(vm.groups.first?.isOwned == true)
        #expect(vm.groups[1].rows.map(\.name) == ["Beta", "Off"])
        // Everything that can be added starts selected; the one without a connection cannot be.
        #expect(vm.selectedIDs == ["z", "b", "m"])
        vm.toggle("x")
        #expect(!vm.selectedIDs.contains("x"))
        vm.toggle("b")
        #expect(!vm.selectedIDs.contains("b"))
    }

    @Test func preselectedServerTheAccountCannotSeeIsNamed() async throws {
        let source = Source(codes: [Self.code("AAAA", id: 1, expiresIn: 900)], enteredAfter: 1)
        source.resources = [D.resource(id: D.serverOne, name: "One", token: "t")]
        let vm = PlexSignInViewModel(source: source, preselectServerID: "elsewhere", preselectServerName: "Attic",
                                     now: { Self.clock }, pollInterval: .zero) { _, _, _ in }
        await vm.start()
        // The simulator's language decides the wording; the server's name is in it either way.
        #expect(vm.noAccessMessage?.contains("Attic") == true)

        let seenSource = Source(codes: [Self.code("AAAA", id: 1, expiresIn: 900)], enteredAfter: 1)
        seenSource.resources = source.resources
        let seen = PlexSignInViewModel(source: seenSource, preselectServerID: D.serverOne,
                                       now: { Self.clock }, pollInterval: .zero) { _, _, _ in }
        await seen.start()
        #expect(seen.noAccessMessage == nil)
        #expect(seen.selectedIDs.contains(D.serverOne))
    }

    /// The QR opens the page plex.tv's own QR image encodes (decoded 2026-12-08).
    @Test func qrOpensTheLinkPageWithTheCode() {
        #expect(PlexSignInViewModel.linkURL(for: "S3S7").absoluteString == "https://www.plex.tv/link/?pin=S3S7")
    }

    /// Leaving the screen stops the loop, whether it calls `stop` or its task is cancelled.
    @Test func dismissedModelStopsPolling() async throws {
        for useStop in [true, false] {
            let source = Source(codes: [Self.code("AAAA", id: 1, expiresIn: 900)], enteredAfter: nil)
            let vm = PlexSignInViewModel(source: source, now: { Self.clock }, pollInterval: .milliseconds(5)) { _, _, _ in }
            let screen = Task { await vm.start() }
            try await Task.sleep(for: .milliseconds(60))
            #expect(source.polls > 0)
            if useStop { vm.stop() } else { screen.cancel() }
            await screen.value
            let polled = source.polls
            try await Task.sleep(for: .milliseconds(60))
            #expect(source.polls == polled)
        }
    }

    /// A new code replaces the running loop instead of adding a second one.
    @Test func newCodeReplacesTheRunningLoop() async throws {
        let source = Source(codes: [Self.code("AAAA", id: 1, expiresIn: 900), Self.code("BBBB", id: 2, expiresIn: 900)],
                            enteredAfter: 3)
        source.resources = [D.resource(id: D.serverOne, name: "One", token: "t")]
        let vm = PlexSignInViewModel(source: source, now: { Self.clock }, pollInterval: .milliseconds(5)) { _, _, _ in }
        let screen = Task { await vm.start() }
        try await Task.sleep(for: .milliseconds(20))
        await vm.requestNewCode()
        await screen.value
        #expect(vm.phase == .choosingServers)
        #expect(source.started == 2)
    }
}
