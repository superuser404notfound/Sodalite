import Testing
import Foundation
@testable import Sodalite

/// The channel pages have no cap any more: a playlist of 20000 entries used to end at 2000, and the
/// channels past that never reached the guide, the search or the favourites button.
@MainActor
struct LiveChannelPagingTests {

    /// Pages of 1000 stopped loading on a 20k-channel playlist, so every page is 200 again.
    @Test func everyPageIsTwoHundred() {
        var paging = LiveChannelPaging()
        #expect(paging.limit == 200)
        _ = paging.record(Self.page(from: 0, count: 200), requestedLimit: 200)
        #expect(paging.limit == 200)
        #expect(paging.startIndex == 200)
        #expect(!paging.isComplete)
    }

    @Test func aShortPageEndsTheSetWithoutATotal() {
        var paging = LiveChannelPaging()
        _ = paging.record(Self.page(from: 0, count: 120), requestedLimit: 200)
        #expect(paging.isComplete)
    }

    /// A server that hands out fewer channels than asked for must not end the set early.
    @Test func aShortPageDoesNotEndTheSetWhileTheTotalSaysMore() {
        var paging = LiveChannelPaging()
        _ = paging.record(Self.page(from: 0, count: 150, total: 1000), requestedLimit: 200)
        #expect(!paging.isComplete)
        #expect(paging.startIndex == 150)
    }

    @Test func aShortPageThatReachesTheTotalEndsTheSet() {
        var paging = LiveChannelPaging()
        _ = paging.record(Self.page(from: 0, count: 200, total: 350), requestedLimit: 200)
        #expect(!paging.isComplete)
        _ = paging.record(Self.page(from: 200, count: 150, total: 350), requestedLimit: 200)
        #expect(paging.isComplete)
    }

    /// A total that is too small must not cut the tail off without an error.
    @Test func aTotalThatIsTooSmallDoesNotEndTheSet() {
        var paging = LiveChannelPaging()
        _ = paging.record(Self.page(from: 0, count: 200, total: 100), requestedLimit: 200)
        #expect(!paging.isComplete)
    }

    @Test func anEmptyPageEndsTheSetEvenWhenTheTotalSaysMore() {
        var paging = LiveChannelPaging()
        _ = paging.record(Self.page(from: 0, count: 0, total: 1000), requestedLimit: 200)
        #expect(paging.isComplete)
    }

    /// A server that ignores StartIndex sends the first page again and again.
    @Test func twoRepeatedPagesEndTheSet() {
        var paging = LiveChannelPaging()
        _ = paging.record(Self.page(from: 0, count: 200), requestedLimit: 200)
        let again = paging.record(Self.page(from: 0, count: 200), requestedLimit: 200)
        #expect(again.isEmpty)
        #expect(!paging.isComplete)
        _ = paging.record(Self.page(from: 0, count: 200), requestedLimit: 200)
        #expect(paging.isComplete)
    }

    /// A list that shifted between two requests can hand back one page of channels already seen.
    @Test func oneRepeatedPageDoesNotCutTheTailOff() {
        var paging = LiveChannelPaging()
        _ = paging.record(Self.page(from: 0, count: 200), requestedLimit: 200)
        _ = paging.record(Self.page(from: 0, count: 200), requestedLimit: 200)
        let tail = paging.record(Self.page(from: 200, count: 200), requestedLimit: 200)
        #expect(tail.count == 200)
        #expect(!paging.isComplete)
    }

    @Test func aFailedPageIsAskedAgainAtHalfTheSizeThenGivenUp() {
        var paging = LiveChannelPaging()
        _ = paging.record(Self.page(from: 0, count: 200), requestedLimit: 200)
        let first = paging.recordFailure(URLError(.timedOut))
        #expect(first)
        #expect(paging.limit == 100)
        let second = paging.recordFailure(APIError.httpError(statusCode: 503, data: nil))
        #expect(second)
        #expect(paging.limit == 50)
        let third = paging.recordFailure(APIError.timeout)
        #expect(!third)
        // The user's own retry gets the same attempts again, and the size never drops below 50.
        let again = paging.recordFailure(APIError.networkError(URLError(.networkConnectionLost)))
        #expect(again)
        #expect(paging.limit == 50)
    }

    /// A server that is down or refuses the token shows its error after one attempt, not three.
    @Test func onlyATransientFailureAfterTheFirstPageIsRetried() {
        var fresh = LiveChannelPaging()
        let firstPage = fresh.recordFailure(URLError(.timedOut))
        #expect(!firstPage)

        var paging = LiveChannelPaging()
        _ = paging.record(Self.page(from: 0, count: 200), requestedLimit: 200)
        let unauthorized = paging.recordFailure(APIError.unauthorized(message: nil))
        let notFound = paging.recordFailure(APIError.httpError(statusCode: 404, data: nil))
        let unreachable = paging.recordFailure(APIError.serverUnreachable)
        let cancelled = paging.recordFailure(CancellationError())
        #expect(!unauthorized && !notFound && !unreachable && !cancelled)
        #expect(paging.limit == 200)
    }

    /// One timeout used to end the loading for good and leave the guide at the channels it had.
    @Test func aTimedOutPageIsRetriedWithoutAnError() async {
        let service = LargeLineupStub(total: 3_000, failingRequests: [3])
        let model = GuideViewModel(service: service, userID: "u",
                                   timers: LiveTimerStore(service: service, userID: "u"), metrics: .tv)
        await model.load()
        #expect(model.loadError == nil)
        #expect(!model.stoppedPartway)
        #expect(model.channelsComplete)
        #expect(model.channels.count == 3_000)
        #expect(Array(service.limits.prefix(4)) == [200, 200, 200, 100])
        #expect(service.startIndices[3] == 400)
    }

    /// A failed page used to resume at the number of channels kept, which falls behind the server's
    /// offset once a duplicate was dropped.
    @Test func aRetryResumesAtTheServerOffset() async {
        let service = LargeLineupStub(total: 3_000, duplicateFirstChannelOnSecondPage: true,
                                      failingRequests: [3, 4, 5])
        let model = GuideViewModel(service: service, userID: "u",
                                   timers: LiveTimerStore(service: service, userID: "u"), metrics: .tv)
        await model.load()
        #expect(model.loadError != nil)
        #expect(model.stoppedPartway)
        await model.recover()
        #expect(model.loadError == nil)
        #expect(!model.stoppedPartway)
        #expect(model.channelsComplete)
        #expect(service.startIndices[5] == 400)
        #expect(model.channels.count == 3_000)
    }

    @Test func theGuideLoadsChannelsPastTwoThousand() async {
        let service = LargeLineupStub(total: 20_000)
        let model = GuideViewModel(service: service, userID: "u",
                                   timers: LiveTimerStore(service: service, userID: "u"), metrics: .tv)
        await model.load()
        #expect(model.channels.count == 20_000)
        #expect(model.channelsComplete)
        #expect(Set(service.limits) == [200])
        // A full last page cannot end the set, so one empty page follows it.
        #expect(service.limits.count == 101)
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

    @Test func theZapLineupRetriesATimedOutPage() async throws {
        let service = LargeLineupStub(total: 1_000, failingRequests: [2])
        let lineup = try await PlayerViewModel.fetchLineup(
            service: service, userID: "u", filter: .default).get()
        #expect(lineup.channels.count == 1_000)
    }

    @Test func aServerThatIgnoresStartIndexStillStops() async {
        let service = LargeLineupStub(total: 20_000, ignoresStartIndex: true)
        let model = GuideViewModel(service: service, userID: "u",
                                   timers: LiveTimerStore(service: service, userID: "u"), metrics: .tv)
        await model.load()
        // The first answer brings c0 to c199, the next two bring nothing new.
        #expect(model.channelsComplete)
        #expect(service.limits.count == 3)
        #expect(model.channels.count == 200)
        #expect(Set(model.channels.map(\.id)).count == model.channels.count)
    }

    fileprivate static func page(from start: Int, count: Int, total: Int? = nil) -> ChannelPage {
        ChannelPage(
            items: (start..<(start + count)).map {
                Channel(id: "c\($0)", name: "c\($0)", channelNumber: "\($0)",
                                currentProgram: nil)
            },
            totalRecordCount: total)
    }
}

private final class LargeLineupStub: LiveTVBackend, @unchecked Sendable {
    let total: Int
    let ignoresStartIndex: Bool
    let duplicateFirstChannelOnSecondPage: Bool
    /// 1-based request numbers that time out.
    let failingRequests: Set<Int>
    private(set) var limits: [Int] = []
    private(set) var startIndices: [Int] = []

    init(total: Int, ignoresStartIndex: Bool = false,
         duplicateFirstChannelOnSecondPage: Bool = false, failingRequests: Set<Int> = []) {
        self.total = total
        self.ignoresStartIndex = ignoresStartIndex
        self.duplicateFirstChannelOnSecondPage = duplicateFirstChannelOnSecondPage
        self.failingRequests = failingRequests
    }

    func getChannels(userID: String, startIndex: Int, limit: Int,
                     filter: GuideFilter) async throws -> ChannelPage {
        // The radio probe asks for one item and is not part of the paging.
        if limit == 1 { return ChannelPage(items: [], totalRecordCount: 0) }
        limits.append(limit)
        startIndices.append(startIndex)
        if failingRequests.contains(limits.count) { throw URLError(.timedOut) }
        // After the shift every later offset is one further along in the server's list.
        let shift = duplicateFirstChannelOnSecondPage && limits.count > 2 ? 1 : 0
        let start = ignoresStartIndex ? 0 : startIndex - shift
        // A list that shifted by one holds one entry more, and the server's total says so.
        let reported = duplicateFirstChannelOnSecondPage && limits.count >= 2 ? total + 1 : total
        let page = LiveChannelPagingTests.page(from: start, count: max(0, min(limit, total - start)),
                                               total: reported)
        // The server's list shifted by one: the second page opens with a channel the first one had.
        guard duplicateFirstChannelOnSecondPage, limits.count == 2 else { return page }
        let first = LiveChannelPagingTests.page(from: 0, count: 1).items
        return ChannelPage(items: first + page.items.dropLast(), totalRecordCount: reported)
    }

    func getPrograms(channelIDs: [String], userID: String, start: Date, end: Date) async throws -> [Program] { [] }
    func getGuideInfo() async throws -> GuideRange { GuideRange(startDate: nil, endDate: nil) }
    func getRecommendedPrograms(userID: String, category: LiveProgramCategory, limit: Int) async throws -> [Program] { [] }
    func getProgramIndex(userID: String, window: GuideProgramWindow, genres: String?, category: GuideFilter.Category?, cap: Int) async throws -> [Program] { [] }
    func setFavorite(userID: String, channelID: String, isFavorite: Bool) async throws {}
    func getRecordings(userID: String, isInProgress: Bool?) async throws -> [MediaItem] { [] }
    func getTimers() async throws -> [RecordingTimer] { [] }
    func getSeriesTimers() async throws -> [SeriesRecordingRule] { [] }
    func createTimer(programID: String) async throws {}
    func cancelTimer(timerID: String) async throws {}
    func createSeriesTimer(programID: String) async throws {}
    func cancelSeriesTimer(timerID: String) async throws {}
}
