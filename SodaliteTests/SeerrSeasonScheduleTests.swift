import Foundation
import Testing
@testable import Sodalite

/// What a series page adds from Seerr: seasons the library does not hold, slotted in by number,
/// and unaired episodes of a held season. Aired gaps in a held season stay out.
@MainActor
struct SeerrSeasonScheduleTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return calendar
    }
    /// 2026-12-06 12:00 in Berlin.
    private let now = Date(timeIntervalSince1970: 1_796_554_800)

    private func season(_ number: Int, id: String? = nil) -> MediaItem {
        MediaItem(id: id ?? "s\(number)", name: number == 0 ? "Specials" : "Season \(number)",
                  kind: .season, indexNumber: number)
    }

    private func seerrSeason(_ number: Int, episodes: Int = 10, name: String? = nil) -> SeerrSeason {
        SeerrSeason(id: 100 + number, seasonNumber: number, name: name ?? "Season \(number)",
                    overview: nil, episodeCount: episodes, airDate: nil, posterPath: nil)
    }

    private func episode(_ number: Int) -> MediaItem {
        MediaItem(id: "e\(number)", name: "E\(number)", kind: .episode, indexNumber: number)
    }

    private func seerrEpisode(_ number: Int, airs: String?) -> SeerrEpisode {
        SeerrEpisode(id: 500 + number, episodeNumber: number, seasonNumber: 2, name: "E\(number)",
                     overview: nil, stillPath: nil, airDate: airs, voteAverage: nil, runtime: nil)
    }

    @Test("a season only Seerr knows is slotted in by number, specials stay where they were")
    func tabsSlotInByNumber() {
        let tabs = SeerrSeasonSchedule.tabs(
            library: [season(0), season(1), season(3)],
            seerr: [seerrSeason(0), seerrSeason(1), seerrSeason(2), seerrSeason(3), seerrSeason(4)]
        )
        #expect(tabs.map(\.id) == ["s0", "s1", "seerr-season:2", "s3", "seerr-season:4"])
        #expect(tabs.map(\.isAnnounced) == [false, false, true, false, true])
    }

    @Test("a Seerr season without episodes listed yet gets no tab")
    func emptySeasonLeftOut() {
        let tabs = SeerrSeasonSchedule.tabs(library: [season(1)], seerr: [seerrSeason(1), seerrSeason(2, episodes: 0)])
        #expect(tabs.map(\.id) == ["s1"])
    }

    @Test("without Seerr the bar is the library's")
    func noSeerr() {
        #expect(SeerrSeasonSchedule.tabs(library: [season(1), season(2)], seerr: []).map(\.id) == ["s1", "s2"])
    }

    @Test("a held season gains its unaired episodes, not its aired gaps")
    func heldSeasonExtras() {
        let seerr = [
            seerrEpisode(1, airs: "2026-11-01"),
            seerrEpisode(2, airs: "2026-11-08"),  // aired, not in the library: a gap, left out
            seerrEpisode(3, airs: "2026-12-06"),  // today
            seerrEpisode(4, airs: "2026-12-13"),
            seerrEpisode(5, airs: nil),           // no date yet
        ]
        let extras = SeerrSeasonSchedule.extraEpisodes(
            seerr: seerr, library: [episode(1)], isAnnouncedSeason: false, now: now, calendar: calendar)
        #expect(extras.map(\.episodeNumber) == [3, 4, 5])
    }

    @Test("a season only Seerr knows lists every episode, aired ones too")
    func announcedSeasonExtras() {
        let seerr = [seerrEpisode(2, airs: "2026-11-08"), seerrEpisode(1, airs: "2026-11-01")]
        let extras = SeerrSeasonSchedule.extraEpisodes(
            seerr: seerr, library: [], isAnnouncedSeason: true, now: now, calendar: calendar)
        #expect(extras.map(\.episodeNumber) == [1, 2])
    }

    @Test("a Seerr episode becomes a virtual card with its day, length and a namespaced id")
    func cardItem() {
        let series = MediaItem(id: "series1", name: "Show", kind: .series)
        let source = SeerrEpisode(id: 9, episodeNumber: 4, seasonNumber: 2, name: "Four", overview: "Text",
                                  stillPath: "/still.jpg", airDate: "2026-12-13", voteAverage: nil, runtime: 42)
        let card = SeerrSeasonSchedule.item(for: source, seasonNumber: 2, series: series)
        #expect(card.id == "seerr-episode:series1:2:4")
        #expect(card.isVirtual)
        #expect(card.runtime == .seconds(42 * 60))
        #expect(card.premiereDay == DateComponents(year: 2026, month: 12, day: 13))
        #expect(SeerrSeasonSchedule.isUpcoming(card, now: now, calendar: calendar))
        #expect(SeerrSeasonSchedule.stillURL(for: source)?.absoluteString == "https://image.tmdb.org/t/p/w780/still.jpg")
    }

    @Test("Seerr's available reads as deleted when the library holds none of the season")
    func requestStatus() {
        #expect(SeerrSeasonSchedule.requestStatus(seerr: .available, libraryHoldsSeason: false) == .deleted)
        #expect(SeerrSeasonSchedule.requestStatus(seerr: .partiallyAvailable, libraryHoldsSeason: false) == .deleted)
        #expect(SeerrSeasonSchedule.requestStatus(seerr: .available, libraryHoldsSeason: true) == .available)
        #expect(SeerrSeasonSchedule.requestStatus(seerr: .pending, libraryHoldsSeason: false) == .pending)
        #expect(SeerrSeasonSchedule.requestStatus(seerr: nil, libraryHoldsSeason: false) == nil)
    }
}
