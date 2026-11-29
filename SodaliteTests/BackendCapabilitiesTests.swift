import Foundation
import Testing
@testable import Sodalite

@MainActor
struct BackendCapabilitiesTests {
    @Test func jellyfinOffersEverything() {
        let caps = JellyfinCapabilities.for(.jellyfin)
        #expect(caps.userRating)
        #expect(caps.quickSignIn)
        #expect(caps.rewatchingNextUp)
        #expect(caps.runtimeSort)
        #expect(caps.filterSupport == .full)
        #expect(caps.liveTV)
        #expect(caps.music)
        #expect(caps.remoteSubtitleSearch)
        #expect(caps.mediaDeletion)
        #expect(caps.prerolls)
        #expect(caps.serverTrickplay)
        #expect(caps.skipSegments == [.intro, .recap, .commercial])
    }

    @Test("Emby has no personal rating to show")
    func embyHasNoRatingNoQuickConnectNoTrickplay() {
        let caps = JellyfinCapabilities.for(.emby)
        #expect(!caps.userRating)
        #expect(!caps.quickSignIn)
        #expect(!caps.serverTrickplay)
        #expect(caps.skipSegments == [.intro])
        #expect(caps.rewatchingNextUp)
        #expect(caps.runtimeSort)
        #expect(caps.filterSupport == .full)
        #expect(caps.liveTV)
        #expect(caps.music)
        #expect(caps.remoteSubtitleSearch)
        #expect(caps.mediaDeletion)
        #expect(caps.prerolls)
    }

    @Test func sessionExposesItsServersCapabilities() {
        let candidate = ParticipantCandidate(
            server: JellyfinServer(id: "e", name: "E", internalURL: URL(string: "http://e.lan:8096"),
                                   externalURL: nil, kind: .emby),
            credential: SessionCredential(userID: "u", token: "t"))
        let session = ServerSession.secondary(candidate, baseURL: URL(string: "http://e.lan:8096")!, httpClient: HTTPClient())
        #expect(session.capabilities.userRating == false)
        (session.backend as? JellyfinBackend)?.client.serverKind = .jellyfin
        #expect(session.capabilities.userRating)
    }
}
