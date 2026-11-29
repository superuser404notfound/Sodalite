import Foundation
import Testing
@testable import Sodalite

/// The player finds the backend its playback service belongs to, so its images come from the same
/// address and token as its stream.
@MainActor
struct BackendServingLookupTests {
    @Test func theLookupFindsTheSessionThatOwnsThePlaybackService() throws {
        let container = DependencyContainer(keychainService: InMemoryKeychain())
        container.verifiesServerIdentity = false
        let home = JellyfinServer(id: "a", name: "A", internalURL: URL(string: "http://nas:8096"), externalURL: nil)
        container.sessionRegistry.apply(
            active: (home, "u-a"),
            secondaries: [ParticipantCandidate(
                server: JellyfinServer(id: "b", name: "B", internalURL: URL(string: "http://nas:8097"), externalURL: nil),
                credential: SessionCredential(userID: "u-b", token: "tok-b"))],
            baseURL: { $0.url })

        let active = try #require(container.backend(serving: container.jellyfinPlaybackService))
        #expect(active === container.sessionRegistry.active.backend)

        let secondary = try #require(container.sessionRegistry.secondary(serverID: "b"))
        let found = try #require(container.backend(serving: secondary.backend.playback))
        #expect(found === secondary.backend)
        #expect(found !== active)

        #expect(container.backend(serving: RecordingPlaybackService()) == nil)
    }
}
