import Testing
import Foundation
import AetherEngine
@testable import Sodalite

/// Sodalite#277: a server that fetches every stream on demand counted the detail page's warm as a
/// grab. The switch in Settings → Servers keeps the file unread until Play.
@Suite("Preload Video switch (Sodalite#277)")
struct StreamPreloadTests {
    private func store() -> StreamPreloadPreferences {
        StreamPreloadPreferences(defaults: UserDefaults(suiteName: "StreamPreloadTests.\(UUID().uuidString)")!)
    }

    @Test func everyServerPreloadsUntilSwitchedOff() {
        let preferences = store()
        #expect(preferences.preloads(serverID: "a"))
        #expect(preferences.preloads(serverID: nil))

        preferences.setPreloads(false, serverID: "a")
        #expect(!preferences.preloads(serverID: "a"))
        #expect(preferences.preloads(serverID: "b"), "the switch is per server")

        preferences.setPreloads(true, serverID: "a")
        #expect(preferences.preloads(serverID: "a"))
    }

    @Test func aSwitchedOffServerIsNotWarmed() async throws {
        let info = JellyfinPlaybackRoute.offer(
            from: try JSONDecoder().decode(PlaybackInfoResponse.self, from: Data(
                #"{"MediaSources":[{"Id":"src277","Container":"mkv","SupportsDirectPlay":true}],"PlaySessionId":"ps"}"#.utf8)),
            itemID: "item277")
        let service = PlaybackStreamSelectionTests.MockService()
        let source = try #require(PlaybackStreamSelection.defaultSource(in: info))
        let route = try #require(service.route(for: source))
        #expect(route.isWarmable, "the guard under test, not the transcode rule, has to be what stops it")

        await PlaybackStreamSelection.warm(source, using: service, preloads: false, vodSegmentDuration: nil)

        #expect(!AetherEngine.isPrewarmed(url: route.url))
    }

    @Test @MainActor func onlySiloOffersNoSwitch() {
        #expect(JellyfinCapabilities.for(.jellyfin).streamPreload)
        #expect(JellyfinCapabilities.for(.emby).streamPreload)
        #expect(PlexCapabilities.value.streamPreload)
        #expect(!SiloCapabilities.value.streamPreload)

        let silo = JellyfinServer(id: "s", name: "S", internalURL: URL(string: "http://s.lan:8080"), externalURL: nil, backend: .silo)
        let emby = JellyfinServer(id: "e", name: "E", internalURL: URL(string: "http://e.lan:8096"), externalURL: nil, kind: .emby)
        #expect(!BackendFactory.capabilities(of: silo).streamPreload)
        #expect(BackendFactory.capabilities(of: emby).streamPreload)
    }
}
