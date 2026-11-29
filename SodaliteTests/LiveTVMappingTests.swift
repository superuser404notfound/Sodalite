import Foundation
import Testing
@testable import Sodalite

@Suite("Live TV mapping", .serialized)
@MainActor
struct LiveTVMappingTests {

    // MARK: - Wire

    nonisolated final class Wire: @unchecked Sendable {
        struct Sent: Equatable, Sendable {
            let method: String
            let path: String
            let query: String?
            let body: String
        }
        static let shared = Wire()
        private let lock = NSLock()
        private var _sent: [Sent] = []
        private var _answers: [String: String] = [:]

        func reset(answers: [String: String]) {
            lock.lock(); defer { lock.unlock() }
            _sent = []; _answers = answers
        }
        var sent: [Sent] { lock.lock(); defer { lock.unlock() }; return _sent }
        func arrive(_ sent: Sent) -> String? {
            lock.lock(); defer { lock.unlock() }
            _sent.append(sent)
            return _answers["\(sent.method) \(sent.path)"]
        }
    }

    nonisolated final class StubProtocol: URLProtocol, @unchecked Sendable {
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}

        override func startLoading() {
            let url = request.url!
            let answer = Wire.shared.arrive(.init(
                method: request.httpMethod ?? "GET", path: url.path, query: url.query,
                body: Self.bodyText(request)))
            let response = HTTPURLResponse(url: url, statusCode: answer == nil ? 204 : 200,
                                           httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data((answer ?? "").utf8))
            client?.urlProtocolDidFinishLoading(self)
        }

        private static func bodyText(_ request: URLRequest) -> String {
            if let body = request.httpBody { return String(decoding: body, as: UTF8.self) }
            guard let stream = request.httpBodyStream else { return "" }
            stream.open(); defer { stream.close() }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&buffer, maxLength: buffer.count)
                if n <= 0 { break }
                data.append(buffer, count: n)
            }
            return String(decoding: data, as: UTF8.self)
        }
    }

    private func service(answers: [String: String]) -> JellyfinLiveTvService {
        Wire.shared.reset(answers: answers)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        config.urlCache = nil
        let client = JellyfinClient(httpClient: HTTPClient(session: URLSession(configuration: config)))
        client.baseURL = URL(string: "https://jf.example.com")
        client.accessToken = "tok"
        return JellyfinLiveTvService(client: client)
    }

    // MARK: - Channels and programs

    @Test func channelMapsNumberNameArtworkAndFavorite() throws {
        let json = #"""
        {"Id":"c1","Name":"Food &amp; TV","ChannelNumber":"7.1","ServerId":"srv","ChannelType":"Radio",
         "ImageTags":{"Primary":"tagP","Thumb":"tagT"},"UserData":{"IsFavorite":true},
         "CurrentProgram":{"Id":"p1","Name":"News","ChannelId":"c1"}}
        """#
        let channel = try JSONDecoder.jellyfinLiveTv.decode(JellyfinChannelDTO.self, from: Data(json.utf8)).toChannel()
        #expect(channel.id == "c1")
        #expect(channel.name == "Food & TV")
        #expect(channel.channelNumber == "7.1")
        #expect(channel.serverID == "srv")
        #expect(channel.kind == .radio)
        #expect(channel.isFavorite)
        #expect(channel.currentProgram?.id == "p1")
        #expect(channel.artwork.primary == .item(id: "c1", slot: .primary, index: nil, tag: "tagP"))
        #expect(channel.artwork.thumb == .item(id: "c1", slot: .thumb, index: nil, tag: "tagT"))

        // The logo URL the guide asked for before, tag and all.
        let base = URL(string: "https://jf.example.com")!
        let logo = JellyfinArtworkResolver.url(for: try #require(channel.artwork.primary), base: base, token: nil,
                                               maxWidth: nil, maxHeight: 120)
        #expect(logo?.absoluteString == "https://jf.example.com/Items/c1/Images/Primary?tag=tagP&maxHeight=120&quality=90")

        // No tags, no UserData, no type: a TV channel whose logo is still asked for by id alone.
        let bare = try JSONDecoder.jellyfinLiveTv.decode(
            JellyfinChannelDTO.self, from: Data(#"{"Id":"c2","Name":"Bare","ChannelType":"Something"}"#.utf8)).toChannel()
        #expect(!bare.isFavorite)
        #expect(bare.kind == .tv)
        #expect(bare.artwork.primary == .item(id: "c2", slot: .primary, index: nil, tag: nil))
        let bareLogo = JellyfinArtworkResolver.url(for: try #require(bare.artwork.primary), base: base, token: nil,
                                                   maxWidth: nil, maxHeight: 120)
        #expect(bareLogo?.absoluteString == "https://jf.example.com/Items/c2/Images/Primary?maxHeight=120&quality=90")
    }

    @Test func programMapsTimesAsDates() throws {
        let json = #"""
        {"Id":"p1","Name":"Match","ChannelId":"c1","StartDate":"2026-11-29T20:00:00.0000000Z",
         "EndDate":"2026-11-29T22:30:00+01:00","IsSports":true,"ImageTags":{"Primary":"pt"},
         "TimerId":"t1","SeriesTimerId":"s1","ProductionYear":1999,"IsMovie":true}
        """#
        let program = try JSONDecoder.jellyfinLiveTv.decode(JellyfinProgramDTO.self, from: Data(json.utf8)).toProgram()
        #expect(program.startDate == Date(timeIntervalSince1970: 1_795_982_400))
        #expect(program.endDate == Date(timeIntervalSince1970: 1_795_982_400 + 5_400))
        #expect(program.isSports == true)
        #expect(program.timerId == "t1")
        #expect(program.seriesTimerId == "s1")
        #expect(program.movieYear == 1999)
        #expect(program.artwork.primary == .item(id: "p1", slot: .primary, index: nil, tag: "pt"))
        #expect(!program.isSynthesized)

        // A missing date stays nil, never a substituted one.
        let open = try JSONDecoder.jellyfinLiveTv.decode(
            JellyfinProgramDTO.self, from: Data(#"{"Id":"p2","Name":"Open"}"#.utf8)).toProgram()
        #expect(open.startDate == nil)
        #expect(open.endDate == nil)
        #expect(!open.isAiring(at: Date()))

        // An unreadable date costs the program its place, as before, and the page counts it.
        let page = try JSONDecoder.jellyfinLiveTv.decode(LiveTvProgramsResponseDTO.self, from: Data(#"""
        {"Items":[{"Id":"a","Name":"A","StartDate":"not a date"},{"Id":"b","Name":"B"}],"TotalRecordCount":2}
        """#.utf8))
        #expect(page.items.map { $0.toProgram().id } == ["b"])
        #expect(page.pageCount == 2)
    }

    @Test func guideInfoMapsToARange() throws {
        let info = try JSONDecoder.jellyfinLiveTv.decode(JellyfinGuideInfoDTO.self, from: Data(
            #"{"StartDate":"2026-11-29T00:00:00Z","EndDate":"2026-12-13T00:00:00.1234567Z"}"#.utf8))
        #expect(info.range.startDate == Date(timeIntervalSince1970: 1_795_910_400))
        let end = try #require(info.range.endDate)
        #expect(abs(end.timeIntervalSince1970 - 1_797_120_000.1234567) < 0.001)
        let empty = try JSONDecoder.jellyfinLiveTv.decode(JellyfinGuideInfoDTO.self, from: Data("{}".utf8))
        #expect(empty.range == GuideRange(startDate: nil, endDate: nil))
    }

    @Test func liveIdConventionStaysInTheBackend() throws {
        // The wire reading keeps the old rule: a "live-" id is never a server program.
        let wire = try JSONDecoder.jellyfinLiveTv.decode(
            JellyfinProgramDTO.self, from: Data(#"{"Id":"live-c1","Name":"x"}"#.utf8)).toProgram()
        #expect(wire.isSynthesized)

        // The Domain reads no meaning into an id.
        #expect(!Program(id: "live-c1", name: "x").isSynthesized)

        // The guide's placeholders carry the flag, not an id shape.
        let channel = Channel(id: "c1", name: "One")
        let start = Date(timeIntervalSince1970: 1_795_982_400)
        let gap = Program.guideGap(on: channel, range: GuideTimeRange(start: start, end: start.addingTimeInterval(1800)))
        let placeholder = Program.guidePlaceholder(for: channel, now: start)
        for program in [gap, placeholder] {
            #expect(program.isSynthesized)
            #expect(!program.id.hasPrefix("live-"))
            #expect(program.channelId == "c1")
            #expect(program.channelName == "One")
        }
        #expect(gap.id != placeholder.id)
        #expect(gap.startDate == start)
        #expect(placeholder.isLive == true)
        #expect(placeholder.name == "One")
        #expect(placeholder.startDate == start.addingTimeInterval(-1))
        #expect(placeholder.endDate == start.addingTimeInterval(3600))
    }

    // MARK: - Timers and series rules

    /// One key per object, so the bytes do not depend on dictionary order.
    static let orderedDefaults = #"{"Timer":{"Days":["Monday",0,1.5,true,null,"/rec/x",{"KeepUntil":"UntilDeleted"}]}}"#
    /// What the service POSTed for `orderedDefaults` before the Domain types, captured from the old code.
    static let orderedBody = #"{"Timer":{"Days":["Monday",0,1.5,true,null,"\/rec\/x",{"KeepUntil":"UntilDeleted"}]}}"#
    /// A TimerInfoDto as the server sends it. Key order in the body follows a Swift dictionary, so
    /// this one is compared as JSON, not as bytes.
    static let realisticDefaults = #"""
    {"ChannelId":"c1","ProgramId":"p1","PrePaddingSeconds":60,"PostPaddingSeconds":0,"IsPrePaddingRequired":false,
     "Priority":0,"KeepUntil":"UntilDeleted","StartDate":"2026-11-29T20:00:00.0000000Z","Name":"News",
     "Days":["Monday"],"ServiceName":null,"Ratio":1.5,"Path":"/rec/x"}
    """#

    @Test func timerAndSeriesRuleRoundTripThroughTheService() async throws {
        let live = service(answers: [
            "GET /LiveTv/Timers": #"""
            {"Items":[{"Id":"t1","ProgramId":"p1","ChannelId":"c1","Name":"News","ChannelName":"One",
                       "StartDate":"2026-11-29T20:00:00.0000000Z","EndDate":"2026-11-29T21:00:00Z",
                       "SeriesTimerId":"s1","Status":"InProgress"},
                      {"Id":"t2","Status":"Cancelled"},{"Id":"t3","Status":"SomethingNew"},{"Id":"t4"}]}
            """#,
            "GET /LiveTv/SeriesTimers": #"{"Items":[{"Id":"s1","Name":"News","ChannelName":"One","Overview":"Daily"}]}"#,
            "GET /LiveTv/Timers/Defaults": Self.orderedDefaults,
        ])

        let timers = try await live.getTimers()
        #expect(timers.map(\.id) == ["t1", "t2", "t3", "t4"])
        #expect(timers[0] == RecordingTimer(
            id: "t1", programId: "p1", channelId: "c1", name: "News", channelName: "One",
            startDate: Date(timeIntervalSince1970: 1_795_982_400),
            endDate: Date(timeIntervalSince1970: 1_795_986_000), seriesTimerId: "s1", status: .inProgress))
        #expect(timers.map(\.status) == [.inProgress, .cancelled, .unknown, nil])

        let rules = try await live.getSeriesTimers()
        #expect(rules == [SeriesRecordingRule(id: "s1", name: "News", channelName: "One", overview: "Daily")])

        try await live.createTimer(programID: "p1")
        try await live.cancelTimer(timerID: timers[0].id)
        try await live.createSeriesTimer(programID: "p2")
        try await live.cancelSeriesTimer(timerID: rules[0].id)

        let writes = Wire.shared.sent.dropFirst(2)
        #expect(Array(writes) == [
            .init(method: "GET", path: "/LiveTv/Timers/Defaults", query: "programId=p1", body: ""),
            .init(method: "POST", path: "/LiveTv/Timers", query: nil, body: Self.orderedBody),
            .init(method: "DELETE", path: "/LiveTv/Timers/t1", query: nil, body: ""),
            .init(method: "GET", path: "/LiveTv/Timers/Defaults", query: "programId=p2", body: ""),
            .init(method: "POST", path: "/LiveTv/SeriesTimers", query: nil, body: Self.orderedBody),
            .init(method: "DELETE", path: "/LiveTv/SeriesTimers/s1", query: nil, body: ""),
        ])
    }

    @Test func aRealisticDefaultsBodyGoesBackUnchanged() async throws {
        let live = service(answers: ["GET /LiveTv/Timers/Defaults": Self.realisticDefaults])
        try await live.createTimer(programID: "p1")
        try await live.createSeriesTimer(programID: "p1")
        let posts = Wire.shared.sent.filter { $0.method == "POST" }
        #expect(posts.map(\.path) == ["/LiveTv/Timers", "/LiveTv/SeriesTimers"])
        let expected = try JSONSerialization.jsonObject(with: Data(Self.realisticDefaults.utf8)) as? NSDictionary
        // NSDictionary equality reads false and 0 as the same value, so the typed decode below is
        // what catches a bool that went out as a number.
        let typedExpected = try JSONDecoder().decode(JSONValue.self, from: Data(Self.realisticDefaults.utf8))
        for post in posts {
            let sent = try JSONSerialization.jsonObject(with: Data(post.body.utf8)) as? NSDictionary
            #expect(sent == expected)
            #expect(try JSONDecoder().decode(JSONValue.self, from: Data(post.body.utf8)) == typedExpected)
        }
    }
}
