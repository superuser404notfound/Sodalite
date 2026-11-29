import Testing
import Foundation
@testable import Sodalite

/// The channel pages have no cap any more: a playlist of 20000 entries used to end at 2000, and the
/// channels past that never reached the guide, the search or the favourites button.
@MainActor
struct LiveChannelPagingTests {

    @Test func theFirstPageIsSmallAndTheRestComeInBigSteps() {
        var paging = LiveChannelPaging()
        #expect(paging.limit == 200)
        _ = paging.record(Self.page(from: 0, count: 200), requestedLimit: 200)
        #expect(paging.limit == 1000)
        #expect(paging.startIndex == 200)
        #expect(!paging.isComplete)
    }

    @Test func aShortPageEndsTheSet() {
        var paging = LiveChannelPaging()
        _ = paging.record(Self.page(from: 0, count: 120), requestedLimit: 200)
        #expect(paging.isComplete)
    }

    /// A server that ignores StartIndex sends the first page again and again.
    @Test func twoRepeatedPagesEndTheSet() {
        var paging = LiveChannelPaging()
        _ = paging.record(Self.page(from: 0, count: 1000), requestedLimit: 1000)
        let again = paging.record(Self.page(from: 0, count: 1000), requestedLimit: 1000)
        #expect(again.isEmpty)
        #expect(!paging.isComplete)
        _ = paging.record(Self.page(from: 0, count: 1000), requestedLimit: 1000)
        #expect(paging.isComplete)
    }

    /// A list that shifted between two requests can hand back one page of channels already seen.
    @Test func oneRepeatedPageDoesNotCutTheTailOff() {
        var paging = LiveChannelPaging()
        _ = paging.record(Self.page(from: 0, count: 1000), requestedLimit: 1000)
        _ = paging.record(Self.page(from: 0, count: 1000), requestedLimit: 1000)
        let tail = paging.record(Self.page(from: 1000, count: 1000), requestedLimit: 1000)
        #expect(tail.count == 1000)
        #expect(!paging.isComplete)
    }

    /// A failed page used to resume at the number of channels kept, which falls behind the server's
    /// offset once a duplicate was dropped.
    @Test func aRetryResumesAtTheServerOffset() async {
        let service = LargeLineupStub(total: 3_000, duplicateFirstChannelOnSecondPage: true, failThirdRequest: true)
        let model = GuideViewModel(service: service, userID: "u",
                                   timers: LiveTimerStore(service: service, userID: "u"), metrics: .tv)
        await model.load()
        #expect(model.loadError != nil)
        await model.recover()
        #expect(model.loadError == nil)
        #expect(model.channelsComplete)
        #expect(service.startIndices.last == 2200)
        #expect(model.channels.count == 3_000)
    }

    @Test func theGuideLoadsChannelsPastTwoThousand() async {
        let service = LargeLineupStub(total: 20_000)
        let model = GuideViewModel(service: service, userID: "u",
                                   timers: LiveTimerStore(service: service, userID: "u"), metrics: .tv)
        await model.load()
        #expect(model.channels.count == 20_000)
        #expect(model.channelsComplete)
        #expect(service.limits.first == 200)
        #expect(service.limits.count == 21)
    }

    @Test func searchFindsAChannelPastTwoThousand() async {
        let service = LargeLineupStub(total: 20_000)
        let model = GuideViewModel(service: service, userID: "u",
                                   timers: LiveTimerStore(service: service, userID: "u"), metrics: .tv)
        await model.load()
        model.apply(searchText: "c14500")
        #expect(model.channels.map(\.id) == ["c14500"])
    }

    @Test func theZapLineupReachesPastTwoThousand() async throws {
        let service = LargeLineupStub(total: 5_000)
        let lineup = try await PlayerViewModel.fetchLineup(
            service: service, userID: "u", filter: .default).get()
        #expect(lineup.channels.count == 5_000)
        #expect(lineup.contains("c4999"))
    }

    @Test func aServerThatIgnoresStartIndexStillStops() async {
        let service = LargeLineupStub(total: 20_000, ignoresStartIndex: true)
        let model = GuideViewModel(service: service, userID: "u",
                                   timers: LiveTimerStore(service: service, userID: "u"), metrics: .tv)
        await model.load()
        // The second answer (c0 to c999) still brings c200 onwards, the next two bring nothing new.
        #expect(model.channelsComplete)
        #expect(service.limits.count == 4)
        #expect(model.channels.count == 1000)
        #expect(Set(model.channels.map(\.id)).count == model.channels.count)
    }

    fileprivate static func page(from start: Int, count: Int) -> LiveTvChannelsResponse {
        LiveTvChannelsResponse(
            items: (start..<(start + count)).map {
                JellyfinChannel(id: "c\($0)", name: "c\($0)", channelNumber: "\($0)",
                                imageTags: nil, currentProgram: nil, userData: nil)
            },
            totalRecordCount: nil)
    }
}

private final class LargeLineupStub: JellyfinLiveTvServiceProtocol, @unchecked Sendable {
    let total: Int
    let ignoresStartIndex: Bool
    let duplicateFirstChannelOnSecondPage: Bool
    var failThirdRequest: Bool
    private(set) var limits: [Int] = []
    private(set) var startIndices: [Int] = []

    init(total: Int, ignoresStartIndex: Bool = false,
         duplicateFirstChannelOnSecondPage: Bool = false, failThirdRequest: Bool = false) {
        self.total = total
        self.ignoresStartIndex = ignoresStartIndex
        self.duplicateFirstChannelOnSecondPage = duplicateFirstChannelOnSecondPage
        self.failThirdRequest = failThirdRequest
    }

    func getChannels(userID: String, startIndex: Int, limit: Int,
                     filter: GuideFilter) async throws -> LiveTvChannelsResponse {
        // The radio probe asks for one item and is not part of the paging.
        if limit == 1 { return LiveTvChannelsResponse(items: [], totalRecordCount: 0) }
        limits.append(limit)
        startIndices.append(startIndex)
        if failThirdRequest, limits.count == 3 {
            failThirdRequest = false
            throw URLError(.timedOut)
        }
        // After the shift every later offset is one further along in the server's list.
        let shift = duplicateFirstChannelOnSecondPage && limits.count > 2 ? 1 : 0
        let start = ignoresStartIndex ? 0 : startIndex - shift
        let page = LiveChannelPagingTests.page(from: start, count: max(0, min(limit, total - start)))
        // The server's list shifted by one: the second page opens with a channel the first one had.
        guard duplicateFirstChannelOnSecondPage, limits.count == 2 else { return page }
        let first = LiveChannelPagingTests.page(from: 0, count: 1).items
        return LiveTvChannelsResponse(items: first + page.items.dropLast(), totalRecordCount: nil)
    }

    func getPrograms(channelIDs: [String], userID: String, start: Date, end: Date) async throws -> [JellyfinProgram] { [] }
    func getGuideInfo() async throws -> JellyfinGuideInfo { JellyfinGuideInfo(startDate: nil, endDate: nil) }
    func getRecommendedPrograms(userID: String, category: LiveProgramCategory, limit: Int) async throws -> [JellyfinProgram] { [] }
    func getProgramIndex(userID: String, window: GuideProgramWindow, genres: String?, category: GuideFilter.Category?, cap: Int) async throws -> [JellyfinProgram] { [] }
    func setFavorite(userID: String, channelID: String, isFavorite: Bool) async throws {}
    func getRecordings(userID: String, isInProgress: Bool?) async throws -> [JellyfinItem] { [] }
    func getTimers() async throws -> [LiveTvTimer] { [] }
    func getSeriesTimers() async throws -> [LiveTvSeriesTimer] { [] }
    func createTimer(programID: String) async throws {}
    func cancelTimer(timerID: String) async throws {}
    func createSeriesTimer(programID: String) async throws {}
    func cancelSeriesTimer(timerID: String) async throws {}
}
