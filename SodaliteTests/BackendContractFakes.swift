import Foundation
import Testing
@testable import Sodalite

// The servers the contract runs against on every test run. Both sit behind the real `HTTPClient`
// and the real services, so a fake answers on the wire, in the server's own JSON, and keeps the
// state a write changes.

nonisolated struct ContractRequest: Sendable {
    let method: String
    let path: String
    let query: [String: String]
    let headers: [String: String]
    let body: Data

    var json: [String: Any]? { (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] }
}

nonisolated struct ContractAnswer: Sendable {
    var status = 200
    var body = "{}"

    static func json(_ object: Any, status: Int = 200) -> ContractAnswer {
        let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
        return ContractAnswer(status: status, body: String(decoding: data, as: UTF8.self))
    }

    static let empty = ContractAnswer(status: 204, body: "")
}

nonisolated protocol ContractServer: AnyObject, Sendable {
    func answer(_ request: ContractRequest) -> ContractAnswer
}

/// Hands each request to the server registered for its host.
nonisolated final class ContractWireProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var servers: [String: any ContractServer] = [:]

    static func register(_ server: any ContractServer, host: String) {
        lock.withLock { servers[host] = server }
    }

    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ContractWireProtocol.self]
        config.urlCache = nil
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        let server = Self.lock.withLock { Self.servers[url.host ?? ""] }
        var query: [String: String] = [:]
        for item in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] where query[item.name] == nil {
            query[item.name] = item.value ?? ""
        }
        let sent = ContractRequest(method: request.httpMethod ?? "GET", path: url.path, query: query,
                                   headers: request.allHTTPHeaderFields ?? [:], body: Self.body(request))
        let answer = server?.answer(sent) ?? ContractAnswer(status: 404, body: "")
        let response = HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(answer.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    private static func body(_ request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open(); defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let n = stream.read(&buffer, maxLength: buffer.count)
            if n <= 0 { break }
            data.append(buffer, count: n)
        }
        return data
    }
}

// MARK: - Jellyfin and Emby

/// A Jellyfin 10.10 (or, with `isEmby`, an Emby 4.10) with one movie library of five titles. The
/// first one has an intro and closing credits.
nonisolated final class JellyfinContractFake: ContractServer, @unchecked Sendable {
    nonisolated struct Report: Sendable {
        let path: String
        let itemID: String?
        let playSessionID: String?
        let positionTicks: Int64?
    }

    private struct UserData: Equatable {
        var played = false
        var favorite = false
        var positionTicks: Int64 = 0
    }

    static let host = "jellyfin-contract.example"
    private let lock = NSLock()
    nonisolated(unsafe) var isEmby = false
    private let movies = [("m1", "Alpha"), ("m2", "Bravo"), ("m3", "Charlie"), ("m4", "Delta"), ("m5", "Echo")]
    private var userData: [String: UserData] = [:]
    private var _reports: [Report] = []
    private var signedOut = false
    private var _unrouted: [String] = []

    init() {
        ContractWireProtocol.register(self, host: Self.host)
    }

    var reports: [Report] { lock.withLock { _reports } }
    /// Requests no route answered, for the test to name when a run fails.
    var unrouted: [String] { lock.withLock { _unrouted } }
    /// Every flag and resume point back where it started, and the session revoked.
    var isLeftAsFound: Bool { lock.withLock { userData.values.allSatisfy { $0 == UserData() } && signedOut } }

    @MainActor
    func backend(kind: ServerKind) -> any MediaBackend {
        let client = JellyfinClient(httpClient: HTTPClient(session: ContractWireProtocol.session()))
        client.baseURL = URL(string: "https://\(Self.host)")!
        client.serverKind = kind
        return JellyfinBackend(client: client)
    }

    func answer(_ request: ContractRequest) -> ContractAnswer {
        lock.withLock { route(request) }
    }

    private func route(_ request: ContractRequest) -> ContractAnswer {
        let parts = request.path.split(separator: "/").map(String.init)
        if request.path == "/Users/AuthenticateByName", request.method == "POST" {
            guard request.json?["Pw"] as? String == "secret" else { return ContractAnswer(status: 401, body: "") }
            return .json(["User": user, "AccessToken": "jf-token", "ServerId": "srv"])
        }
        guard !signedOut, request.headers["Authorization"]?.contains("Token=\"jf-token\"") == true else {
            return ContractAnswer(status: 401, body: "")
        }
        // A movie id in the path reads as `*`, so one case covers every title.
        let isMovie = { (part: String) in self.movies.contains { $0.0 == part } }
        let id = parts.first(where: isMovie) ?? ""
        let key = "\(request.method) /" + parts.map { isMovie($0) ? "*" : $0 }.joined(separator: "/")
        switch key {
        case "GET /Users/Me", "GET /Users/u1":
            return .json(user)
        case "POST /Sessions/Logout":
            signedOut = true
            return .empty
        case "GET /Users/u1/Views":
            return .json(["Items": [["Id": "lib-movies", "Name": "Movies", "Type": "CollectionFolder",
                                     "CollectionType": "movies"]], "TotalRecordCount": 1])
        case "GET /Users/u1/Items" where request.query["Ids"] != nil:
            // Emby reads the UserData record off a slim query before it writes it back.
            let ids = request.query["Ids"]!.split(separator: ",").map(String.init)
            return .json(["Items": ids.map(item), "TotalRecordCount": ids.count])
        case "GET /Users/u1/Items":
            guard request.query["ParentId"] == "lib-movies", request.query["IncludeItemTypes"] == "Movie" else {
                return .json(["Items": [], "TotalRecordCount": 0])
            }
            let start = Int(request.query["StartIndex"] ?? "") ?? 0
            let limit = Int(request.query["Limit"] ?? "") ?? movies.count
            let slice = movies.dropFirst(start).prefix(limit)
            return .json(["Items": slice.map { item($0.0) }, "TotalRecordCount": movies.count])
        case "GET /Users/u1/Items/*":
            return .json(item(id))
        case "POST /Users/u1/PlayedItems/*", "DELETE /Users/u1/PlayedItems/*":
            userData[id, default: UserData()].played = request.method == "POST"
            if request.method == "DELETE" { userData[id]?.positionTicks = 0 }
            return .json(userDataJSON(id))
        case "POST /Users/u1/FavoriteItems/*", "DELETE /Users/u1/FavoriteItems/*":
            userData[id, default: UserData()].favorite = request.method == "POST"
            return .json(userDataJSON(id))
        case "POST /UserItems/*/UserData":
            if let ticks = request.json?["PlaybackPositionTicks"] as? NSNumber {
                userData[id, default: UserData()].positionTicks = ticks.int64Value
            }
            return .json(userDataJSON(id))
        case "POST /Users/u1/Items/*/UserData":
            // Emby replaces the whole record.
            let body = request.json ?? [:]
            userData[id] = UserData(played: body["Played"] as? Bool ?? false,
                                    favorite: body["IsFavorite"] as? Bool ?? false,
                                    positionTicks: (body["PlaybackPositionTicks"] as? NSNumber)?.int64Value ?? 0)
            return .empty
        case "POST /Items/*/PlaybackInfo":
            return .json(["MediaSources": [["Id": "src-\(id)", "Name": "1080p", "Container": "mkv",
                                            "SupportsDirectPlay": true, "SupportsDirectStream": true,
                                            "SupportsTranscoding": true, "RunTimeTicks": 54_000_000_000,
                                            "MediaStreams": [["Type": "Video", "Codec": "h264", "Index": 0],
                                                             ["Type": "Audio", "Codec": "aac", "Index": 1,
                                                              "Language": "eng", "IsDefault": true]]]],
                          "PlaySessionId": "play-1"])
        case "POST /Sessions/Playing", "POST /Sessions/Playing/Progress",
             "POST /Sessions/Playing/Stopped":
            let body = request.json ?? [:]
            let ticks = (body["PositionTicks"] as? NSNumber)?.int64Value
            _reports.append(Report(path: request.path, itemID: body["ItemId"] as? String,
                                   playSessionID: body["PlaySessionId"] as? String, positionTicks: ticks))
            // A stop this early leaves no resume point, as on a real server (under 5 %).
            return .empty
        case "GET /MediaSegments/*" where !isEmby && id == "m1":
            return .json(["Items": [
                ["Id": "s1", "ItemId": "m1", "Type": "Intro", "StartTicks": 50_000_000, "EndTicks": 650_000_000],
                ["Id": "s2", "ItemId": "m1", "Type": "Outro", "StartTicks": 50_000_000_000, "EndTicks": 54_000_000_000],
            ], "TotalRecordCount": 2])
        case "GET /Items" where isEmby && request.query["Fields"]?.hasPrefix("Chapters") == true:
            let id = request.query["Ids"] ?? ""
            var chapters: [[String: Any]] = []
            if id == "m1" {
                chapters = [["Name": "Intro", "StartPositionTicks": 50_000_000, "MarkerType": "IntroStart"],
                            ["Name": "Story", "StartPositionTicks": 650_000_000, "MarkerType": "IntroEnd"]]
            }
            return .json(["Items": [["Id": id, "Name": "Alpha", "Type": "Movie", "RunTimeTicks": 54_000_000_000,
                                     "Chapters": chapters]], "TotalRecordCount": 1])
        default:
            _unrouted.append("\(key) \(request.query)")
            return ContractAnswer(status: 404, body: "")
        }
    }

    private var user: [String: Any] {
        ["Id": "u1", "Name": "alex", "ServerId": "srv", "HasPassword": true,
         "Policy": ["IsAdministrator": false, "EnableContentDeletion": false]]
    }

    private func userDataJSON(_ id: String) -> [String: Any] {
        let data = userData[id] ?? UserData()
        return ["Played": data.played, "IsFavorite": data.favorite, "PlaybackPositionTicks": data.positionTicks,
                "PlayCount": data.played ? 1 : 0]
    }

    private func item(_ id: String) -> [String: Any] {
        let name = movies.first { $0.0 == id }?.1 ?? id
        return ["Id": id, "Name": name, "Type": "Movie", "ServerId": "srv", "RunTimeTicks": 54_000_000_000,
                "ProductionYear": 2001, "DateCreated": "2026-01-01T00:00:00Z", "UserData": userDataJSON(id),
                "MediaSources": [["Id": "src-\(id)", "Container": "mkv", "SupportsDirectPlay": true]]]
    }
}

// MARK: - Silo

/// A Silo `f87aae6a` with one movie library of five titles, shaped like the answers the local server
/// gave the live contract run. The first title has an intro marker; playback plays the original file.
nonisolated final class SiloContractStub: ContractServer, @unchecked Sendable {
    nonisolated struct Progress: Sendable {
        let sequence: Int
        let position: Double
    }

    nonisolated struct Stop: Sendable {
        let sequence: Int
        let position: Double
        let stopID: String
    }

    private struct UserState: Equatable {
        var played = false
        var favorite = false
        var position: Double?
    }

    static let host = "silo-contract.example"
    static let movieIDs = ["movie-alpha", "movie-bravo", "movie-charlie", "movie-delta", "movie-echo"]
    /// The session id of the recorded `playback-start-direct.json`.
    static let sessionID = "5c5c8370-c57d-4dd9-9ddb-c7f5f498328d"
    private static let profileID = "b38d3867-53c3-4bbc-aa29-1dba1f49be3f"
    private let lock = NSLock()
    private var states: [String: UserState] = [:]
    private var history: Set<String> = []
    private var _starts = 0
    private var _progress: [Progress] = []
    private var _stop: Stop?
    private var signedOut = false
    private var _unrouted: [String] = []

    init() {
        ContractWireProtocol.register(self, host: Self.host)
    }

    var starts: Int { lock.withLock { _starts } }
    var unrouted: [String] { lock.withLock { _unrouted } }
    var progress: [Progress] { lock.withLock { _progress } }
    var stop: Stop? { lock.withLock { _stop } }
    var isLeftAsFound: Bool {
        lock.withLock { states.values.allSatisfy { $0 == UserState() } && history.isEmpty && signedOut }
    }

    @MainActor
    func backend() -> any MediaBackend {
        let client = SiloClient(httpClient: HTTPClient(session: ContractWireProtocol.session()), deviceID: "contract-device")
        client.baseURL = URL(string: "https://\(Self.host)")!
        return SiloBackend(client: client, serverID: "silo-contract")
    }

    func answer(_ request: ContractRequest) -> ContractAnswer {
        lock.withLock { route(request) }
    }

    private func route(_ request: ContractRequest) -> ContractAnswer {
        guard request.path.hasPrefix("/api/v2/") else { return Self.problem(404, "not_found") }
        let parts = request.path.dropFirst("/api/v2/".count).split(separator: "/").map(String.init)
        if request.method == "POST", parts == ["auth", "login"] {
            guard request.json?["password"] as? String == "secret" else { return Self.problem(401, "invalid_credentials") }
            return .json(["access_token": "silo-access", "refresh_token": "silo-refresh", "expires_in": 28800,
                          "user": account])
        }
        guard !signedOut, request.headers["Authorization"] == "Bearer silo-access" else {
            return Self.problem(401, "invalid_token")
        }
        let id = parts.first { Self.movieIDs.contains($0) } ?? ""
        let key = "\(request.method) " + parts.map { Self.movieIDs.contains($0) ? "*" : $0 }.joined(separator: "/")
        switch key {
        case "GET profiles":
            return .json(["items": [["id": Self.profileID, "name": "Alex", "has_pin": false, "is_child": false,
                                     "is_primary": true, "avatar": "", "avatar_source": "none"]],
                          "max_profiles": 5])
        case "GET account/me":
            return .json(account)
        case "POST auth/logout":
            signedOut = true
            return .empty
        case "GET user/libraries":
            return .json(["items": [["id": "1", "name": "Movies", "type": "movies", "sort_order": 1]]])
        case "POST catalog/query":
            let body = request.json ?? [:]
            guard body["library_id"] as? String == "1", body["type"] as? String == "movie" else {
                return .json(["items": [], "page": ["has_more": false], "total": 0])
            }
            // The cursor carries where the next page starts and how long it is, the way Silo's does.
            let (start, limit): (Int, Int) = {
                if let cursor = body["cursor"] as? String {
                    let numbers = cursor.split(separator: ":").compactMap { Int($0) }
                    return (numbers.first ?? 0, numbers.last ?? 2)
                }
                return (0, (body["limit"] as? Int) ?? 50)
            }()
            let slice = Self.movieIDs.dropFirst(start).prefix(limit)
            let end = start + slice.count
            var page: [String: Any] = ["has_more": end < Self.movieIDs.count]
            if end < Self.movieIDs.count { page["next_cursor"] = "\(end):\(limit)" }
            return .json(["items": slice.map(card), "page": page, "total": Self.movieIDs.count, "total_exact": true])
        case "GET catalog/items/*":
            var detail = card(id)
            detail["user_data"] = rollup(id)
            return .json(detail)
        case "GET watch/*":
            return .json(watch(id))
        case "POST watched/*", "DELETE watched/*":
            states[id, default: UserState()].played = request.method == "POST"
            if request.method == "POST" { history.insert(id) }
            return .empty
        case "PUT favorites/*", "DELETE favorites/*":
            states[id, default: UserState()].favorite = request.method == "PUT"
            return .empty
        case "DELETE progress/*/position":
            states[id, default: UserState()].position = nil
            return .empty
        case "GET history":
            return .json(["items": history.sorted().map { ["watch": ["media_item_id": $0]] }, "page": ["has_more": false]])
        case "POST history/remove":
            let targets = request.json?["targets"] as? [[String: Any]] ?? []
            for target in targets { if let content = target["content_id"] as? String { history.remove(content) } }
            return .empty
        case "GET subtitles/f-movie-alpha", "GET subtitles/f-movie-bravo":
            return .json(["subtitles": []])
        case "GET playback/capabilities":
            return Self.fixture("playback-capabilities")
        case "POST playback/start":
            guard request.json?["file_id"] as? String == "f-movie-alpha",
                  request.json?["profile_id"] as? String == Self.profileID else { return Self.problem(422, "validation_failed") }
            _starts += 1
            return ContractAnswer(status: 201, body: Self.fixture("playback-start-direct").body)
        case "POST playback/\(Self.sessionID)/progress":
            let body = request.json ?? [:]
            let sample = Progress(sequence: body["sequence"] as? Int ?? -1, position: body["position"] as? Double ?? -1)
            _progress.append(sample)
            states["movie-alpha", default: UserState()].position = sample.position
            return .json(["outcome": "applied", "accepted": body])
        case "DELETE playback/\(Self.sessionID)":
            let body = request.json ?? [:]
            let stop = Stop(sequence: body["sequence"] as? Int ?? -1, position: body["position"] as? Double ?? -1,
                            stopID: body["stop_id"] as? String ?? "")
            _stop = stop
            history.insert("movie-alpha")
            return .json(["outcome": "stopped", "accepted": ["sequence": stop.sequence, "position": stop.position],
                          "stop_id": stop.stopID, "history_id": "df666e37-5252-5bbf-a475-1b4e88c8730a"])
        default:
            _unrouted.append(key)
            return Self.problem(404, "not_found")
        }
    }

    private var account: [String: Any] {
        ["id": "2", "username": "alex", "role": "user", "permissions": [], "download_allowed": true,
         "password_change_required": false]
    }

    private func title(_ id: String) -> String {
        id.dropFirst("movie-".count).capitalized
    }

    private func card(_ id: String) -> [String: Any] {
        let state = states[id] ?? UserState()
        var card: [String: Any] = [
            "content_id": id, "play_content_id": id, "type": "movie", "title": title(id), "year": 2021,
            "genres": ["Drama"], "keywords": [], "status": "matched", "added_at": "2026-11-28T18:19:10.925Z",
            "user_state": ["played": state.played, "is_favorite": state.favorite],
        ]
        if let position = state.position { card["position_seconds"] = position }
        return card
    }

    private func rollup(_ id: String) -> [String: Any] {
        let state = states[id] ?? UserState()
        var rollup: [String: Any] = ["played": state.played, "duration_seconds": 90, "last_file_id": "f-\(id)"]
        if let position = state.position { rollup["position_seconds"] = position }
        return rollup
    }

    private func watch(_ id: String) -> [String: Any] {
        let markers: [[String: Any]] = id == "movie-alpha" ? [["kind": "intro", "start_seconds": 5, "end_seconds": 65]] : []
        let version: [String: Any] = [
            "file_id": "f-\(id)", "resolution": "720p", "codec_video": "h264", "codec_audio": "aac", "hdr": false,
            "container": "mkv", "file_size": 13_373_090, "duration_seconds": 90, "bitrate": 1188,
            "video_tracks": [["codec": "h264", "width": 1280, "height": 720, "video_range_type": "SDR"]],
            "audio_tracks": [["language": "en", "codec": "aac", "channels": 2, "default": true]],
            "subtitle_tracks": [["index": 3, "language": "en", "codec": "subrip", "forced": false, "default": false,
                                 "external": false]],
            "chapters": [], "marker_segments": markers, "trickplay_available": false,
        ]
        return ["content_id": id, "type": "movie", "title": title(id), "versions": [version], "user_data": rollup(id)]
    }

    private static func problem(_ status: Int, _ code: String) -> ContractAnswer {
        .json(["type": "https://siloserver.org/problems/\(code)", "status": status], status: status)
    }

    private static func fixture(_ name: String) -> ContractAnswer {
        ContractAnswer(status: 200, body: String(decoding: (try? SiloItemMappingTests.data(name)) ?? Data(), as: UTF8.self))
    }
}

// MARK: - Plex

/// A Plex Media Server on the wire: one movie section, the viewer's played mark and resume point,
/// and `:/timeline`, which keeps a resume point only from 60 s on (measured on PMS 1.43). Sign-in is
/// plex.tv's, so the run starts with the server token already on the connection.
nonisolated final class PlexContractStub: ContractServer, @unchecked Sendable {
    nonisolated struct Timeline: Sendable {
        let state: String
        let time: Int
        let duration: Int?
        let sessionID: String?
    }

    private struct UserState: Equatable {
        var played = false
        var offset: Int?
    }

    static let host = "plex-contract.example"
    static let token = "plex-contract-token"
    static let movieIDs = ["11", "12", "13", "14", "15"]
    static let serverID = "plex-contract-machine"
    private let lock = NSLock()
    private var states: [String: UserState] = [:]
    private var _timelines: [Timeline] = []
    private var _unrouted: [String] = []

    init() {
        ContractWireProtocol.register(self, host: Self.host)
    }

    var unrouted: [String] { lock.withLock { _unrouted } }
    var timelines: [Timeline] { lock.withLock { _timelines } }
    var isLeftAsFound: Bool { lock.withLock { states.values.allSatisfy { $0 == UserState() } } }

    @MainActor
    func backend() -> any MediaBackend {
        let client = PlexClient(httpClient: HTTPClient(session: ContractWireProtocol.session()), deviceID: "contract-device")
        client.baseURL = URL(string: "https://\(Self.host)")!
        client.rememberedProfile = { UserProfile(id: $0, name: "Contract", serverID: Self.serverID,
                                                 hasPassword: nil, avatar: nil, permissions: nil) }
        return PlexBackend(client: client, serverID: Self.serverID)
    }

    func answer(_ request: ContractRequest) -> ContractAnswer {
        lock.withLock { route(request) }
    }

    private func route(_ request: ContractRequest) -> ContractAnswer {
        guard request.headers["X-Plex-Token"] == Self.token, request.headers["Accept"] == "application/json" else {
            return ContractAnswer(status: 401, body: "")
        }
        let path = request.path
        switch (request.method, path) {
        case ("GET", "/library/sections"):
            return .json(["MediaContainer": ["size": 1, "Directory": [["key": "1", "type": "movie", "title": "Movies"]]]])
        case ("GET", "/library/sections/1/all"):
            let start = Int(request.query["X-Plex-Container-Start"] ?? "0") ?? 0
            let size = Int(request.query["X-Plex-Container-Size"] ?? "50") ?? 50
            let page = Self.movieIDs.dropFirst(start).prefix(size).map { metadata($0, detail: false) }
            return .json(["MediaContainer": ["size": page.count, "totalSize": Self.movieIDs.count, "offset": start,
                                             "Metadata": Array(page)]])
        case ("GET", "/:/scrobble"), ("GET", "/:/unscrobble"):
            guard let id = request.query["key"], Self.movieIDs.contains(id),
                  request.query["identifier"] == "com.plexapp.plugins.library" else { break }
            if path == "/:/scrobble" {
                states[id, default: UserState()].played = true
            } else {
                states[id] = UserState()
            }
            return .json(["MediaContainer": ["size": 0]])
        case ("GET", "/:/timeline"):
            guard let id = request.query["ratingKey"], Self.movieIDs.contains(id),
                  request.query["key"] == "/library/metadata/\(id)",
                  let state = request.query["state"], let time = request.query["time"].flatMap(Int.init) else { break }
            _timelines.append(Timeline(state: state, time: time, duration: request.query["duration"].flatMap(Int.init),
                                       sessionID: request.headers["X-Plex-Session-Identifier"]))
            if time >= 60_000 { states[id, default: UserState()].offset = time }
            return .json(["MediaContainer": ["size": 0]])
        default:
            if request.method == "GET", path.hasPrefix("/library/metadata/") {
                let id = String(path.dropFirst("/library/metadata/".count))
                guard Self.movieIDs.contains(id) else { return ContractAnswer(status: 404, body: "") }
                return .json(["MediaContainer": ["size": 1, "Metadata": [metadata(id, detail: request.query["includeMarkers"] == "1")]]])
            }
        }
        _unrouted.append("\(request.method) \(path)")
        return ContractAnswer(status: 404, body: "")
    }

    private func metadata(_ id: String, detail: Bool) -> [String: Any] {
        let state = states[id] ?? UserState()
        var item: [String: Any] = [
            "ratingKey": id, "key": "/library/metadata/\(id)", "type": "movie", "title": "Movie \(id)",
            "duration": 5_400_000, "year": 2020,
            "Media": [[
                "id": Int(id)! * 10, "duration": 5_400_000, "container": "mkv", "videoCodec": "hevc", "audioCodec": "eac3",
                "videoResolution": "1080",
                "Part": [[
                    "id": Int(id)! * 100, "key": "/library/parts/\(Int(id)! * 100)/1700000000/file.mkv",
                    "duration": 5_400_000, "container": "mkv", "size": 4_000_000_000,
                    "Stream": [["id": 1, "streamType": 1, "codec": "hevc", "index": 0],
                               ["id": 2, "streamType": 2, "codec": "eac3", "index": 1, "selected": true]],
                ]],
            ]],
        ]
        if state.played { item["viewCount"] = 1 }
        if let offset = state.offset { item["viewOffset"] = offset }
        if detail {
            item["Marker"] = [["id": 1, "type": "intro", "startTimeOffset": 5_000, "endTimeOffset": 65_000],
                              ["id": 2, "type": "credits", "startTimeOffset": 5_000_000, "endTimeOffset": 5_400_000]]
            item["Chapter"] = []
        }
        return item
    }
}
