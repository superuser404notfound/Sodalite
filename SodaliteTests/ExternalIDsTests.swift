import Foundation
import Testing
@testable import Sodalite

@Suite("External ids")
@MainActor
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

    /// Two casings of one provider used to collapse by hash order, which changes between launches.
    @Test func twoCasingsPickTheCanonicalKeyAndKeepTheOther() throws {
        let ids = ExternalIDs(jellyfinProviderIDs: ["Tvdb": "111", "tvdb": "222"])
        #expect(ids.tvdb == "111")
        #expect(ids.others == ["tvdb": "222"])
        #expect(ids.value(forProviderIgnoringCase: "Tvdb") == "111")
        let item = try JSONDecoder().decodeJellyfinItem(
            from: Data(#"{"Id":"m","Name":"M","Type":"Movie","ProviderIds":{"Tvdb":"111","tvdb":"222"}}"#.utf8))
        #expect(item.tvdbID == 111)
        #expect(item.carriesProviderID("tvdb.111"))
        #expect(item.carriesProviderID("tvdb.222"))
    }

    @Test func anEmptyValueDoesNotHideAFilledOne() throws {
        let ids = ExternalIDs(jellyfinProviderIDs: ["Tmdb": "", "tmdb": "123"])
        #expect(ids.tmdb == "123")
        #expect(ids.value(forProviderIgnoringCase: "Tmdb") == "123")
        let item = try JSONDecoder().decodeJellyfinItem(
            from: Data(#"{"Id":"p","Name":"P","Type":"Movie","ProviderIds":{"Tmdb":"","tmdb":"123"}}"#.utf8))
        #expect(item.tmdbID == 123)
        #expect(item.carriesProviderID("tmdb.123"))
        #expect(PersonLibrary.matchPerson(in: [item], name: "Someone Else", tmdbID: 123)?.id == "p")
    }

    @Test func aSingleEmptyValueStaysAsItWas() {
        #expect(ExternalIDs(jellyfinProviderIDs: ["Tmdb": ""]).tmdb == "")
        #expect(ExternalIDs(jellyfinProviderIDs: ["Tvdb": ""]).tvdb == "")
        #expect(ExternalIDs(jellyfinProviderIDs: ["Tvdb": ""]).others.isEmpty)
    }
}
