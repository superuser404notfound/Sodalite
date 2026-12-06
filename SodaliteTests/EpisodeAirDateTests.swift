import Foundation
import Testing
@testable import Sodalite

/// The episode card's air date. Jellyfin stores it as UTC midnight, so the day has to come from the
/// written day, not from the instant shifted into the viewer's zone.
struct EpisodeAirDateTests {
    private let enUS = Locale(identifier: "en_US")

    @Test("the written day shows in a zone west of UTC")
    func dayStaysWestOfUTC() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let day = DateComponents(calendarDayOf: "2024-03-12T00:00:00.0000000Z")
        #expect(EpisodeAirDate.label(for: day, locale: enUS, calendar: calendar) == "Mar 12, 2024")
    }

    @Test("no day, no label")
    func missingDay() {
        #expect(EpisodeAirDate.label(for: nil, locale: enUS) == nil)
        #expect(EpisodeAirDate.label(for: DateComponents(year: 2024), locale: enUS) == nil)
    }

    @Test("runtime and day join with a dot, either alone stands alone")
    func detailLine() {
        #expect(EpisodeAirDate.detailLine(runtime: "45m", airDate: "Mar 12, 2024") == "45m · Mar 12, 2024")
        #expect(EpisodeAirDate.detailLine(runtime: "45m", airDate: nil) == "45m")
        #expect(EpisodeAirDate.detailLine(runtime: nil, airDate: "Mar 12, 2024") == "Mar 12, 2024")
        #expect(EpisodeAirDate.detailLine(runtime: nil, airDate: nil) == nil)
    }
}
