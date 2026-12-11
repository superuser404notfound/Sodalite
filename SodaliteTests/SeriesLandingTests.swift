import Foundation
import Testing
@testable import Sodalite

/// Which episode a series page lands on. Jellyfin's Next Up only looks past the highest played
/// episode, so a show started mid-season or a rewatch opened on the wrong card (TestFlight
/// feedback, 2026-12-11; Next Up answers measured on Jellyfin 12.2).
struct SeriesLandingTests {
    private func episode(
        _ id: String, index: Int, played: Bool = false, positionTicks: Int64 = 0, lastPlayed: String? = nil
    ) throws -> MediaItem {
        let date = lastPlayed.map { #","LastPlayedDate":"\#($0)""# } ?? ""
        let json = #"{"Id":"\#(id)","Name":"\#(id)","Type":"Episode","SeriesId":"show","SeasonId":"s1","IndexNumber":\#(index),"RunTimeTicks":10000000000,"UserData":{"Played":\#(played),"PlaybackPositionTicks":\#(positionTicks)\#(date)}}"#
        return try JSONDecoder().decodeJellyfinItem(from: Data(json.utf8))
    }

    @Test func nothingPlayedKeepsNextUp() async throws {
        let nextUp = try episode("e1", index: 1)
        let target = await SeriesLanding.target(nextUp: nextUp, lastPlayed: nil) { _ in nil }
        #expect(target?.id == "e1")
    }

    /// Started at E4 with nothing before it played: Jellyfin's Next Up says E1.
    @Test func anEpisodeInProgressWinsOverNextUp() async throws {
        let nextUp = try episode("e1", index: 1)
        let started = try episode("e4", index: 4, positionTicks: 2_000_000_000, lastPlayed: "2026-12-11T08:00:00Z")
        var asked = false
        let target = await SeriesLanding.target(nextUp: nextUp, lastPlayed: started) { _ in
            asked = true
            return nil
        }
        #expect(target?.id == "e4")
        #expect(!asked)
    }

    /// A rewatch keeps the episode played and writes a position next to it; it is still the one to resume.
    @Test func aRewatchInProgressCountsAsInProgress() async throws {
        let rewatch = try episode("e3", index: 3, played: true, positionTicks: 1_000_000_000, lastPlayed: "2026-12-11T08:00:00Z")
        let target = await SeriesLanding.target(nextUp: nil, lastPlayed: rewatch) { _ in nil }
        #expect(target?.id == "e3")
    }

    /// A finished show has no Next Up, and the page fell back to S1E1 during a rewatch.
    @Test func aFinishedEpisodeLandsOnTheOneAfterIt() async throws {
        let finished = try episode("e5", index: 5, played: true, lastPlayed: "2026-12-11T08:00:00Z")
        let after = try episode("e6", index: 6)
        let target = await SeriesLanding.target(nextUp: nil, lastPlayed: finished) { episode in
            episode.id == "e5" ? after : nil
        }
        #expect(target?.id == "e6")
    }

    @Test func theFinaleFallsBackToNextUpThenToItself() async throws {
        let finale = try episode("e10", index: 10, played: true, lastPlayed: "2026-12-11T08:00:00Z")
        let gap = try episode("e2", index: 2)
        #expect(await SeriesLanding.target(nextUp: gap, lastPlayed: finale) { _ in nil }?.id == "e2")
        #expect(await SeriesLanding.target(nextUp: nil, lastPlayed: finale) { _ in nil }?.id == "e10")
    }

    @Test func anEpisodeMarkedUnwatchedSinceDoesNotCount() async throws {
        let nextUp = try episode("e2", index: 2)
        let unmarked = try episode("e5", index: 5, lastPlayed: "2026-12-11T08:00:00Z")
        let after = try episode("e6", index: 6)
        let target = await SeriesLanding.target(nextUp: nextUp, lastPlayed: unmarked) { _ in after }
        #expect(target?.id == "e2")
    }

    @Test func jellyfinAsksForTheNewestPlayedEpisodeOfTheSeries() {
        let items = (JellyfinEndpoint.items(userID: "u", query: ItemQuery(JellyfinLibraryService.lastPlayedQuery(seriesID: "show"))).queryItems ?? [])
            .map { "\($0.name)=\($0.value ?? "<nil>")" }
        #expect(items.contains("ParentId=show"))
        #expect(items.contains("IncludeItemTypes=Episode"))
        #expect(items.contains("SortBy=DatePlayed"))
        #expect(items.contains("SortOrder=Descending"))
        #expect(items.contains("Limit=1"))
        #expect(items.contains("Recursive=true"))
        // No played filter: an episode in progress is not played and has to be found too.
        #expect(!items.contains { $0.hasPrefix("Filters=") })
    }
}
