import Foundation
import Testing
@testable import Sodalite

/// The neutral values readers take off a Jellyfin item, pinned against the JSON a server sends.
struct JellyfinItemNeutralTests {
    private func item(_ json: String) throws -> MediaItem {
        try jellyfinItem(json)
    }

    @Test func runtimeTicksBecomeDuration() throws {
        let movie = try item(#"{"Id":"m","Name":"M","Type":"Movie","RunTimeTicks":54000000000}"#)
        #expect(movie.runtime == .seconds(90 * 60))
    }

    @Test func missingRuntimeStaysNil() throws {
        let movie = try item(#"{"Id":"m","Name":"M","Type":"Movie"}"#)
        #expect(movie.runtime == nil)
        let zero = try item(#"{"Id":"m","Name":"M","Type":"Movie","RunTimeTicks":0}"#)
        #expect(zero.runtime == .zero)
    }

    @Test func premiereDateParsesLikeBefore() throws {
        func premiere(_ raw: String) throws -> Date? {
            try item(#"{"Id":"m","Name":"M","Type":"Movie","PremiereDate":"\#(raw)"}"#).premiere
        }
        let expected = Date(timeIntervalSince1970: 1_709_251_200)  // 2024-03-01T00:00:00Z
        #expect(try premiere("2024-03-01T00:00:00.0000000Z") == expected)
        #expect(try premiere("2024-03-01T00:00:00Z") == expected)
        #expect(try premiere("2024-03-01T02:00:00+02:00") == expected)
        #expect(try premiere("2024-03-01T00:00:00") == expected)
        #expect(try premiere("next spring") == nil)
        #expect(try premiere("2024-03-01") == nil)
        #expect(try premiere("2024-03-01") == ISODateParser.parse("2024-03-01"))
    }

    @Test func premiereDayIsTheWrittenDay() throws {
        let late = try item(#"{"Id":"e","Name":"E","Type":"Episode","PremiereDate":"2026-10-25T23:30:00.0000000Z"}"#)
        #expect(late.premiereDay == DateComponents(year: 2026, month: 10, day: 25))
        let dayOnly = try item(#"{"Id":"e","Name":"E","Type":"Episode","PremiereDate":"2026-10-25"}"#)
        #expect(dayOnly.premiereDay == DateComponents(year: 2026, month: 10, day: 25))
        let short = try item(#"{"Id":"e","Name":"E","Type":"Episode","PremiereDate":"2026-10"}"#)
        #expect(short.premiereDay == nil)
    }

    @Test func userDataMapsToUserState() throws {
        let movie = try item(#"""
        {"Id":"m","Name":"M","Type":"Movie","UserData":{"PlaybackPositionTicks":12345678,"PlayedPercentage":29,
         "PlayCount":3,"IsFavorite":true,"Played":true,"LastPlayedDate":"2026-10-01T20:00:00.0000000Z",
         "Rating":7.5,"UnplayedItemCount":4}}
        """#)
        let state = try #require(movie.userState)
        #expect(state.position == Duration(secondsComponent: 1, attosecondsComponent: 234_567_800_000_000_000))
        #expect(state.position.jellyfinTicks == 12_345_678)
        #expect(state.playedPercentage == 29)
        #expect(state.playCount == 3)
        #expect(state.favorite)
        #expect(state.played)
        #expect(state.lastPlayed == Date(timeIntervalSince1970: 1_790_884_800))
        #expect(state.rating == 7.5)
        #expect(state.unplayedCount == 4)
    }

    /// The last play leaves the app in two places that read the stamp their own way before: Trakt's
    /// watched_at (`TraktDate.parse`, three fractional digits) and a download's manifest
    /// (`JellyfinDate.parse`, whole seconds). Both must come out unchanged, including the .9999995
    /// band a full-precision parse rounds into the next second.
    @Test(arguments: [
        "2026-10-01T20:00:00.9999999Z", "2026-10-01T20:00:00.9999995Z", "2026-10-01T20:00:00.9995000Z",
        "2026-10-01T20:00:00.1230000Z", "2026-10-01T20:00:00.1234567Z", "2026-10-01T20:00:00Z",
        "2026-10-01T20:00:00.5Z", "2026-10-01T22:00:00.9999999+02:00",
    ])
    func lastPlayedLeavesTheAppAsBefore(stamp: String) throws {
        let movie = try item(#"{"Id":"m","Name":"M","Type":"Movie","UserData":{"LastPlayedDate":"\#(stamp)"}}"#)
        let lastPlayed = try #require(movie.userState?.lastPlayed)
        #expect(TraktDate.wire(lastPlayed) == TraktDate.wire(TraktDate.parse(stamp)))
        #expect(JellyfinDate.wholeSeconds(lastPlayed) == JellyfinDate.parse(stamp))
        #expect(movie.userState?.lastPlayedInstant == lastPlayed)
    }

    /// A stamp with no zone. Home still orders by it (read as UTC), but Trakt and the downloads
    /// always dropped it, so it never leaves the app as a moment.
    @Test(arguments: ["2026-10-01T20:00:00", "2026-10-01T20:00:00.1234567", "2026-10-01T20:00:00.5"])
    func aZonelessLastPlayedNeverLeavesTheApp(stamp: String) throws {
        let movie = try item(#"{"Id":"m","Name":"M","Type":"Movie","UserData":{"LastPlayedDate":"\#(stamp)"}}"#)
        let state = try #require(movie.userState)
        #expect(state.lastPlayed == ISODateParser.parseMilliseconds(stamp + "Z"))
        #expect(state.lastPlayedWithoutZone)
        #expect(state.lastPlayedInstant == nil)
        #expect(TraktDate.parse(stamp) == nil)
        #expect(JellyfinDate.parse(stamp) == nil)
    }

    @Test func missingUserDataIsNil() throws {
        let movie = try item(#"{"Id":"m","Name":"M","Type":"Movie"}"#)
        #expect(movie.userState == nil)
    }

    @Test func zeroPositionIsZeroNotNil() throws {
        let empty = try item(#"{"Id":"m","Name":"M","Type":"Movie","UserData":{}}"#)
        let state = try #require(empty.userState)
        #expect(state.position == .zero)
        #expect(!state.played)
        #expect(!state.favorite)
        #expect(state.playCount == 0)
        #expect(state.playedPercentage == nil)
        #expect(state.lastPlayed == nil)
    }

    @Test func everyItemTypeMapsToAKind() throws {
        let pairs: [(String, MediaKind)] = [
            ("Movie", .movie), ("Series", .series), ("Season", .season), ("Episode", .episode),
            ("MusicAlbum", .musicAlbum), ("Audio", .audio), ("BoxSet", .boxSet),
            ("CollectionFolder", .collectionFolder), ("Folder", .folder), ("Playlist", .playlist),
            ("TvChannel", .tvChannel), ("Video", .video), ("Trailer", .unknown),
        ]
        for (raw, kind) in pairs {
            #expect(try item(#"{"Id":"x","Name":"X","Type":"\#(raw)"}"#).kind == kind, "\(raw)")
        }
    }

    @Test func seriesStatusKeepsTheWord() throws {
        func status(_ raw: String) throws -> SeriesStatus? {
            try item(#"{"Id":"s","Name":"S","Type":"Series","Status":"\#(raw)"}"#).seriesStatus
        }
        #expect(try status("Continuing") == .continuing)
        #expect(try status("Ended") == .ended)
        #expect(try status("ended") == .other("ended"))
        #expect(try status("Unreleased") == .other("Unreleased"))
        #expect(try item(#"{"Id":"s","Name":"S","Type":"Series"}"#).seriesStatus == nil)
    }

    @Test func applyUserStatePatchesLikeTheStopPayload() throws {
        var movie = try item(#"""
        {"Id":"m","Name":"M","Type":"Movie","RunTimeTicks":1000,"UserData":{"PlaybackPositionTicks":100,
         "PlayedPercentage":10,"PlayCount":2,"IsFavorite":true,"LastPlayedDate":"2026-10-01T20:00:00.0000000Z","Rating":6}}
        """#)
        var state = try #require(movie.userState)
        state.position = Duration(jellyfinTicks: 290)
        state.playedPercentage = 29
        state.favorite = false
        state.rating = nil
        movie.applyUserState(state)
        let data = try #require(movie.userState)
        #expect(data.position.jellyfinTicks == 290)
        #expect(data.playedPercentage == 29)
        // Never part of a patch: these stay what the server sent.
        #expect(data.favorite == true)
        #expect(data.rating == 6)
        #expect(data.playCount == 2)
        #expect(data.lastPlayed == Date(timeIntervalSince1970: 1_790_884_800))
        #expect(data.played == false)

        state.played = true
        movie.applyUserState(state)
        #expect(movie.userState?.played == true)
    }

    @Test func setResumePositionGoesThroughTheSamePatch() throws {
        var bare = try item(#"{"Id":"m","Name":"M","Type":"Movie","RunTimeTicks":1000}"#)
        bare.setResumePosition(290)
        #expect(bare.userState == UserState(
            played: false, favorite: false, position: Duration(jellyfinTicks: 290),
            playedPercentage: Double(290) / Double(1000) * 100, playCount: 0, lastPlayed: nil, rating: nil))

        bare.setResumePosition(950)
        #expect(bare.userState?.position.jellyfinTicks == 0)
        #expect(bare.userState?.playedPercentage == 100)
        #expect(bare.userState?.played == true)
    }

    @Test func resumeRemainingNeedsARealPosition() throws {
        let hour = try item(#"{"Id":"m","Name":"M","Type":"Movie","RunTimeTicks":36000000000,"UserData":{"PlaybackPositionTicks":18000000000}}"#)
        #expect(hour.resumeRemaining == .seconds(1800))
        let album = try item(#"{"Id":"a","Name":"A","Type":"MusicAlbum","RunTimeTicks":36000000000,"UserData":{"PlayedPercentage":50}}"#)
        #expect(album.resumeRemaining == nil)
        let nearlyDone = try item(#"{"Id":"m","Name":"M","Type":"Movie","RunTimeTicks":36000000000,"UserData":{"PlaybackPositionTicks":35400000001}}"#)
        #expect(nearlyDone.resumeRemaining == nil)
    }

    @Test func ratioIsTheTickRatio() {
        let ticks: Int64 = 12_345_677
        let total: Int64 = 54_000_000_001
        #expect(Duration(jellyfinTicks: ticks).ratio(to: Duration(jellyfinTicks: total)) == Double(ticks) / Double(total))
    }

    @Test func fixtureRoundTripsNeutralValues() {
        let state = UserState(played: false, favorite: true, position: .seconds(30), playedPercentage: 5,
                              playCount: 1, lastPlayed: Date(timeIntervalSince1970: 1_790_884_800), rating: nil)
        let built = MediaItemFixture.item(id: "e1", kind: .episode, seriesID: "s", seasonNumber: 1, number: 2,
                                          runtime: .seconds(1800), userState: state,
                                          premiere: Date(timeIntervalSince1970: 1_709_251_200))
        #expect(built.kind == .episode)
        #expect(built.runtime == .seconds(1800))
        #expect(built.userState == state)
        #expect(built.premiere == Date(timeIntervalSince1970: 1_709_251_200))
        #expect(built.indexNumber == 2)
    }
}
