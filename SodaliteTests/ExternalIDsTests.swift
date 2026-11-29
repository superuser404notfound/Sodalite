import Foundation
import Testing
@testable import Sodalite

@Suite("External ids")
struct ExternalIDsTests {
    @Test func externalIDsMatchKeysLikeBefore() {
        #expect(ExternalIDs(jellyfinProviderIDs: ["Tmdb": "603"]).tmdb == "603")
        #expect(ExternalIDs(jellyfinProviderIDs: ["tmdb": "55"]).tmdb == "55")
        #expect(ExternalIDs(jellyfinProviderIDs: ["TMDB": "7"]).tmdb == "7")
        #expect(ExternalIDs(jellyfinProviderIDs: ["Imdb": "tt0133093"]).imdb == "tt0133093")
        #expect(ExternalIDs(jellyfinProviderIDs: ["IMDB": "tt1"]).imdb == "tt1")
        #expect(ExternalIDs(jellyfinProviderIDs: ["tvdb": "42"]).tvdb == "42")
        #expect(ExternalIDs(jellyfinProviderIDs: ["Tvdb": "42", "Zap2It": "x"]).others == ["Zap2It": "x"])
        #expect(ExternalIDs(jellyfinProviderIDs: nil) == .none)
    }

    /// The TMDB helper only knew three spellings, Home's merge compared any casing. Both stay.
    @Test func tmdbKeepsItsThreeSpellingsAndHomeKeepsAnyCasing() {
        let odd = ExternalIDs(jellyfinProviderIDs: ["TmDb": "9"])
        #expect(odd.tmdb == nil)
        #expect(odd.value(forProviderIgnoringCase: "Tmdb") == "9")
        #expect(ExternalIDs(jellyfinProviderIDs: ["tmdb": "9"]).value(forProviderIgnoringCase: "Tmdb") == "9")
        #expect(ExternalIDs(jellyfinProviderIDs: ["IMDB": "tt1"]).value(forProviderIgnoringCase: "Imdb") == "tt1")
    }
}
