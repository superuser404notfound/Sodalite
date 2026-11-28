import Foundation
import Testing
@testable import Sodalite

/// The rules that make Emby answer like Jellyfin (Sodalite#51). The JSON shapes are copied from a
/// local Emby 4.10.2.0, which is where every "measured" in the Emby code was measured.
@Suite("Emby dialect")
@MainActor
struct EmbyDialectTests {

    // MARK: Detection

    @Test("a server is Emby by name, by RemoteAddresses, or by its four-part 4.x version")
    func detection() {
        #expect(ServerKind.detect(productName: "Jellyfin Server", version: "10.11.2", hasRemoteAddresses: false) == .jellyfin)
        #expect(ServerKind.detect(productName: nil, version: "4.10.2.0", hasRemoteAddresses: true) == .emby)
        #expect(ServerKind.detect(productName: nil, version: "4.9.5.0", hasRemoteAddresses: false) == .emby)
        #expect(ServerKind.detect(productName: "Emby Server", version: nil, hasRemoteAddresses: false) == .emby)
        // A fork or proxy that names nothing stays Jellyfin, which every server was before.
        #expect(ServerKind.detect(productName: nil, version: "12.2.0", hasRemoteAddresses: false) == .jellyfin)
        #expect(ServerKind.detect(productName: nil, version: nil, hasRemoteAddresses: false) == .jellyfin)
    }

    @Test("Emby's public info decodes to .emby")
    func publicInfo() throws {
        let json = #"{"LocalAddresses":[],"RemoteAddresses":[],"ServerName":"Box","Version":"4.10.2.0","Id":"b81c3de4c477469a92136cc5d1aa0c77"}"#
        let info = try JSONDecoder().decode(JellyfinPublicServerInfo.self, from: Data(json.utf8))
        #expect(info.kind == .emby)
    }

    @Test("a stored server without a kind decodes as Jellyfin, an Emby one keeps it")
    func storedServerKind() throws {
        let legacy = #"{"id":"a","name":"Home","internalURL":"http://10.0.0.2:8096","url":"http://10.0.0.2:8096"}"#
        #expect(try JSONDecoder().decode(JellyfinServer.self, from: Data(legacy.utf8)).kind == .jellyfin)

        let emby = JellyfinServer(id: "b", name: "Emby", internalURL: URL(string: "http://10.0.0.3:8096"), externalURL: nil, kind: .emby)
        let round = try JSONDecoder().decode(JellyfinServer.self, from: JSONEncoder().encode(emby))
        #expect(round.kind == .emby)

        // The kind a device detected outlives a record from a build that writes none.
        #expect(emby.with(kind: .jellyfin).kind == .jellyfin)
        #expect(emby.with(kind: .emby).internalURL == emby.internalURL)

        let future = #"{"id":"c","name":"X","externalURL":"https://x.example","url":"https://x.example","kind":"plex"}"#
        #expect(try JSONDecoder().decode(JellyfinServer.self, from: Data(future.utf8)).kind == .jellyfin)
    }

    // MARK: Requests

    @Test("Emby gets the list-row fields Jellyfin sends unasked, once each")
    func listRowFields() {
        let adapted = EmbyDialect.adaptedQuery([
            URLQueryItem(name: "Limit", value: "5"),
            URLQueryItem(name: "Fields", value: "ImageTags,DateCreated"),
        ])
        let fields = adapted.first { $0.name == "Fields" }?.value?.split(separator: ",").map(String.init) ?? []
        #expect(fields.filter { $0 == "DateCreated" }.count == 1)
        #expect(fields.contains("UserDataLastPlayedDate"))
        #expect(fields.contains("ProductionYear"))
        #expect(adapted.first { $0.name == "Limit" }?.value == "5")
    }

    @Test("Jellyfin requests leave the client untouched")
    func jellyfinUnchanged() {
        let client = JellyfinClient()
        let endpoint = JellyfinEndpoint.nextUp(userID: "u", seriesID: nil, limit: 3, rewatching: false)
        #expect(client.dialect(endpoint).queryItems == endpoint.queryItems)
    }

    @Test("a report without a play session gets a stable id on Emby only")
    func fallbackSessionID() {
        let id = JellyfinPlaybackService.embyFallbackSessionID(deviceID: "ABCDEF12-3456", itemID: "17", start: "a1b2")
        #expect(id == "sodalite-abcdef12-17-a1b2")
        // A replay gets another start suffix, so the server sees a new session.
        #expect(id != JellyfinPlaybackService.embyFallbackSessionID(deviceID: "ABCDEF12-3456", itemID: "17", start: "c3d4"))
    }

    // MARK: Next Up and Resume

    @Test("Next Up follows the most recently watched series, one each, in that order")
    func nextUpSeriesOrder() {
        let episodes = [episode("1", series: "s2"), episode("2", series: "s1"), episode("3", series: "s2"), episode("4", series: nil)]
        #expect(EmbyNextUp.seriesOrder(episodes, limit: 10) == ["s2", "s1"])
        #expect(EmbyNextUp.seriesOrder(episodes, limit: 1) == ["s2"])
        #expect(EmbyNextUp.assemble([(1, episode("b", series: "s1")), (0, episode("a", series: "s2")), (2, nil)]).map(\.id) == ["a", "b"])
    }

    @Test("an episode in progress stays out of Next Up and is all Resume keeps")
    func inProgressSplit() {
        let response = JellyfinItemsResponse(items: [
            episode("started", series: "s", position: 250_000_000),
            episode("fresh", series: "s", position: 0),
            episode("none", series: "s", position: nil),
        ], totalRecordCount: 3)
        #expect(EmbyNextUp.dropInProgress(response).items.map(\.id) == ["fresh", "none"])
        #expect(EmbyNextUp.resumableOnly(response).items.map(\.id) == ["started"])
        #expect(EmbyNextUp.resumableOnly(response).totalRecordCount == 1)
    }

    // MARK: UserData

    @Test("a UserData write keeps every field it does not change")
    func userDataMerge() {
        let current: [String: JSONValue] = [
            "PlaybackPositionTicks": .number(0), "PlayCount": .number(2),
            "IsFavorite": .bool(true), "Played": .bool(true), "PlayedPercentage": .number(12),
        ]
        guard case .object(let merged) = EmbyItemUserData.merged(current, patch: ["PlaybackPositionTicks": .number(420)]) else {
            Issue.record("not an object"); return
        }
        #expect(merged["IsFavorite"] == .bool(true))
        #expect(merged["Played"] == .bool(true))
        #expect(merged["PlayCount"] == .number(2))
        #expect(merged["PlaybackPositionTicks"] == .number(420))
        #expect(merged["PlayedPercentage"] == nil)
    }

    @Test("Emby has no personal rating to show")
    func rating() {
        #expect(ServerKind.jellyfin.supportsUserRating)
        #expect(!ServerKind.emby.supportsUserRating)
    }

    // MARK: Markers and chapters

    @Test("intro and credits markers become skip segments")
    func markers() throws {
        let chapters = try decodeChapters(Self.markerChapters)
        let segments = EpisodeSegments(embyChapters: chapters, runTimeTicks: 900_230_000)
        #expect(segments.intro?.startTicks == 50_000_000)
        #expect(segments.intro?.endTicks == 200_000_000)
        #expect(segments.outro?.startTicks == 800_000_000)
        #expect(segments.outro?.endTicks == 900_230_000)
        #expect(segments.recap == nil)
    }

    @Test("no intro without both ends, no credits without a runtime")
    func incompleteMarkers() throws {
        let chapters = try decodeChapters(#"[{"StartPositionTicks":50000000,"MarkerType":"IntroStart","ChapterIndex":0},{"StartPositionTicks":800000000,"MarkerType":"CreditsStart","ChapterIndex":1}]"#)
        let segments = EpisodeSegments(embyChapters: chapters, runTimeTicks: nil)
        #expect(segments.intro == nil)
        #expect(segments.outro == nil)
    }

    @Test("markers stay out of the chapter menu and images keep Emby's index")
    func chapterMenu() throws {
        let chapters = try decodeChapters(Self.markerChapters)
        let ordered = PlayerViewModel.orderedChapters(from: chapters)
        #expect(ordered.chapters.map(\.name) == ["Intro", "Main"])
        #expect(ordered.imageIndices == [0, 1])

        // Jellyfin sends neither field: positions as before.
        let jellyfin = [ChapterInfo(startPositionTicks: 20, name: "B", imageTag: nil), ChapterInfo(startPositionTicks: 10, name: "A", imageTag: nil)]
        #expect(PlayerViewModel.orderedChapters(from: jellyfin).imageIndices == [1, 0])
    }

    // MARK: HDR

    @Test("Emby's extended video types read as Jellyfin's range types")
    func hdrMapping() {
        #expect(EmbyVideoRange.rangeType(extendedType: "Hdr10", subType: "Hdr10") == "HDR10")
        #expect(EmbyVideoRange.rangeType(extendedType: "Hdr10Plus", subType: "Hdr10Plus0") == "HDR10Plus")
        #expect(EmbyVideoRange.rangeType(extendedType: "HyperLogGamma", subType: nil) == "HLG")
        #expect(EmbyVideoRange.rangeType(extendedType: "DolbyVision", subType: "DoviProfile81") == "DOVIWithHDR10")
        #expect(EmbyVideoRange.rangeType(extendedType: "DolbyVision", subType: "DoviProfile84") == "DOVIWithHLG")
        #expect(EmbyVideoRange.rangeType(extendedType: "DolbyVision", subType: "DoviProfile82") == "DOVIWithSDR")
        #expect(EmbyVideoRange.rangeType(extendedType: "DolbyVision", subType: "DoviProfile76") == "DOVIWithEL")
        #expect(EmbyVideoRange.rangeType(extendedType: "DolbyVision", subType: "DoviProfile50") == "DOVI")
        #expect(EmbyVideoRange.rangeType(extendedType: "None", subType: "None") == nil)
        #expect(EmbyVideoRange.dolbyVisionProfile(subType: "DoviProfile81") == 8)
        #expect(EmbyVideoRange.dolbyVisionProfile(subType: "Hdr10") == nil)
    }

    @Test("a stream decodes Emby's fields, and Jellyfin's win when both are there")
    func streamDecoding() throws {
        let emby = #"{"Index":0,"Type":"Video","Codec":"hevc","VideoRange":"HDR","ExtendedVideoType":"DolbyVision","ExtendedVideoSubType":"DoviProfile81"}"#
        let stream = try JSONDecoder().decode(MediaStream.self, from: Data(emby.utf8))
        #expect(stream.videoRangeType == "DOVIWithHDR10")
        #expect(stream.dvProfile == 8)

        let jellyfin = #"{"Index":0,"Type":"Video","VideoRangeType":"HDR10Plus","DvProfile":5,"ExtendedVideoType":"Hdr10"}"#
        let both = try JSONDecoder().decode(MediaStream.self, from: Data(jellyfin.utf8))
        #expect(both.videoRangeType == "HDR10Plus")
        #expect(both.dvProfile == 5)
    }

    // MARK: Filters

    @Test("facets map names to ids, years to numbers, language codes to names")
    func facets() {
        let facets = EmbyFacetAssembly.facets(
            genres: [EmbyNamedEntry(name: "Drama", id: "20")],
            tags: [EmbyNamedEntry(name: "testtag", id: "23")],
            officialRatings: [EmbyNamedEntry(name: "PG-13")],
            years: [EmbyNamedEntry(name: "2021"), EmbyNamedEntry(name: "2023")],
            studios: [EmbyNamedEntry(name: "Test Studio", id: "22")],
            audioLanguages: [EmbyNamedEntry(name: "ger")],
            subtitleLanguages: []
        )
        #expect(facets.genreIDs == ["drama": "20"])
        #expect(facets.studioIDs == ["test studio": "22"])
        #expect(facets.years == [2023, 2021])
        #expect(facets.officialRatings == ["PG-13"])
        #expect(facets.audioLanguages.first?.value == "ger")
        #expect(facets.audioLanguages.first?.name.isEmpty == false)
    }

    // MARK: Helpers

    static let markerChapters = #"[{"StartPositionTicks":0,"Name":"Intro","MarkerType":"Chapter","ChapterIndex":0},{"StartPositionTicks":200000000,"Name":"Main","MarkerType":"Chapter","ChapterIndex":1},{"StartPositionTicks":50000000,"Name":"Intro","MarkerType":"IntroStart","ChapterIndex":2},{"StartPositionTicks":200000000,"Name":"Intro End","MarkerType":"IntroEnd","ChapterIndex":3},{"StartPositionTicks":800000000,"Name":"Credits","MarkerType":"CreditsStart","ChapterIndex":4}]"#

    private func decodeChapters(_ json: String) throws -> [ChapterInfo] {
        try JSONDecoder().decode([ChapterInfo].self, from: Data(json.utf8))
    }

    private func episode(_ id: String, series: String?, position: Int64? = nil) -> JellyfinItem {
        var json = #"{"Id":"\#(id)","Name":"E\#(id)","Type":"Episode""#
        if let series { json += #","SeriesId":"\#(series)""# }
        if let position { json += #","UserData":{"PlaybackPositionTicks":\#(position)}"# }
        json += "}"
        return try! JSONDecoder().decode(JellyfinItem.self, from: Data(json.utf8))
    }
}
