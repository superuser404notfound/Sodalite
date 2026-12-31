import Foundation
import SwiftUI
import Testing
@testable import Sodalite

/// The banner's Play always said "Play", whatever the viewer had watched, and Discover never asked the server
/// about its titles again (DerPicknicker, Discord, 2026-12-29).
@MainActor
struct HomeHeroProgressTests {
    private func item(_ id: String, position: Duration = .zero, played: Bool = false) -> MediaItem {
        var item = MediaItem(id: id, name: id, kind: .movie, runtime: .seconds(6000))
        var state = UserState.none
        state.position = position
        state.played = played
        item.userState = state
        return item
    }

    @Test func aStartedMovieResumes() {
        let started = item("a", position: .seconds(1500))
        #expect(HomeHeroCarousel.playTitle(for: started) == "detail.resume")
        #expect(HomeHeroCarousel.playProgress(for: started) == 0.25)
        #expect(HomeHeroCarousel.playTitle(for: item("b")) == "detail.play")
        #expect(HomeHeroCarousel.playProgress(for: item("b")) == nil)
        #expect(HomeHeroCarousel.playTitle(for: item("c", played: true)) == "detail.playAgain")
    }

    @Test func aShowKeepsPlay() {
        var show = MediaItem(seriesStub: "s", name: "s")
        var state = UserState.none
        state.played = true
        show.userState = state
        #expect(HomeHeroCarousel.playTitle(for: show) == "detail.play")
    }

    @Test func discoverKeepsItsPicksWithFreshPositions() {
        let shown = [item("c"), item("a"), item("b")]
        let answered = [item("a", position: .seconds(60)), item("c", played: true)]

        let picks = HomeViewModel.refreshedPicks(shown, with: answered)

        // c was watched, b got no answer, a brings its position.
        #expect(picks.map(\.id) == ["a", "b"])
        #expect(picks.first?.userState?.position == .seconds(60))
    }

    @Test func aRewatchStays() {
        let again = item("a", position: .seconds(60), played: true)
        #expect(HomeViewModel.refreshedPicks([item("a")], with: [again]).map(\.id) == ["a"])
    }

    @Test func aStopReachesTheBannerTitle() {
        let items = HomeViewModel.withStops([PlaybackStop(itemID: "a", position: .seconds(600))], in: [item("a"), item("b")])
        #expect(items[0].userState?.position == .seconds(600))
        #expect(items[1].userState?.position == .zero)
    }

    /// Plex ids repeat across servers.
    @Test func aStopStaysOnItsServer() {
        let onA = item("1234").stamped(serverID: "A"), onB = item("1234").stamped(serverID: "B")
        let stop = PlaybackStop(itemID: "1234", position: .seconds(600), serverID: "A")

        let items = HomeViewModel.withStops([stop], in: [onA, onB])

        #expect(items.map { $0.userState?.position } == [.seconds(600), .zero])
        #expect(PlaybackStop(itemID: "1234", position: .zero).concerns(onB))
    }

    @Test func aWatchedPickMakesRoom() {
        let filled = HomeViewModel.toppedUp([item("a"), item("b")], from: [item("b"), item("x"), item("y")], limit: 3)
        #expect(filled.map(\.id) == ["a", "b", "x"])
    }
}
