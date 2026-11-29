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

    /// A Combine secondary is rebuilt when its address changes, and the lookup by playback service
    /// finds nothing for the old one. A player the launcher handed its session's backend keeps
    /// drawing its pictures through it; only a player left to the lookup loses them.
    @Test func aPlayerGivenItsBackendKeepsItAfterTheSessionWasRebuilt() throws {
        let container = DependencyContainer(keychainService: InMemoryKeychain())
        container.verifiesServerIdentity = false
        let home = JellyfinServer(id: "a", name: "A", internalURL: URL(string: "http://nas:8096"), externalURL: nil)
        func apply(_ port: Int) {
            container.sessionRegistry.apply(
                active: (home, "u-a"),
                secondaries: [ParticipantCandidate(
                    server: JellyfinServer(id: "b", name: "B", internalURL: URL(string: "http://nas:\(port)"), externalURL: nil),
                    credential: SessionCredential(userID: "u-b", token: "tok-b"))],
                baseURL: { $0.url })
        }
        apply(8097)
        let secondary = try #require(container.sessionRegistry.secondary(serverID: "b"))
        let item = try JSONDecoder().decodeJellyfinItem(from: Data(#"{"Id":"ep-1","Name":"Episode","Type":"Movie"}"#.utf8))
        let preferences = PlaybackPreferences(store: UserDefaults(suiteName: "test.backend.lookup.\(UUID().uuidString)")!)
        func player(backend: (any MediaBackend)?) -> PlayerViewModel {
            PlayerViewModel(item: item, startFromBeginning: true, playbackService: secondary.backend.playback,
                            mediaBackend: backend, userID: "u-b", preferences: preferences, container: container)
        }
        let given = player(backend: secondary.backend)

        apply(8098)
        let rebuilt = try #require(container.sessionRegistry.secondary(serverID: "b"))
        #expect(rebuilt.backend !== secondary.backend, "the address change must rebuild the session")
        #expect(container.backend(serving: secondary.backend.playback) == nil)

        #expect(given.mediaBackend === secondary.backend)
        let chapter = given.mediaBackend?.artworkURL(.chapter(itemID: "ep-1", index: 0, tag: "t"), maxWidth: 320, maxHeight: nil)
        #expect(chapter?.host() == "nas")
        #expect(chapter?.port == 8097)
        #expect(player(backend: nil).mediaBackend == nil)
    }
}
