import Foundation
import Testing
@testable import Sodalite

struct ProviderIDPickTests {
    /// TMDB goes by the fixed order Tmdb, tmdb, TMDB before any sorted key, so the uppercase
    /// spelling no longer wins over the lowercase one just because it sorts first.
    @Test func tmdbPriorityWithTwoCasings() {
        #expect(ProviderIDPick.value(in: ["tmdb": "1", "TMDB": "2"], provider: "Tmdb") == "1")
        #expect(ProviderIDPick.value(in: ["TMDB": "2", "Tmdb": "3"], provider: "Tmdb") == "3")
        #expect(ExternalIDs(jellyfinProviderIDs: ["tmdb": "1", "TMDB": "2"]).tmdb == "1")
        #expect(ExternalIDs(jellyfinProviderIDs: ["TMDB": "2", "Tmdb": "3"]).tmdb == "3")
    }

    @Test func anEmptyTmdbValueStillGivesWayToAFilledOne() {
        #expect(ProviderIDPick.value(in: ["Tmdb": "", "tmdb": "", "TMDB": "7"], provider: "Tmdb") == "7")
    }

    @Test func otherProvidersKeepTheCanonicalThenSortedOrder() {
        #expect(ProviderIDPick.value(in: ["tvdb": "1", "TVDB": "2"], provider: "Tvdb") == "2")
        #expect(ProviderIDPick.value(in: ["tvdb": "1", "Tvdb": "3"], provider: "Tvdb") == "3")
    }
}
