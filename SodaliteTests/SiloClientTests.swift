import Foundation
import Testing
@testable import Sodalite

/// The Silo client core against a stubbed transport: headers per scope, the route gate, the shared
/// refresh and the problem documents.
@Suite("Silo client", .serialized)
@MainActor
struct SiloClientTests {
    nonisolated struct Sent: Sendable {
        let method: String
        let path: String
        let query: String?
        let headers: [String: String]
        let body: String
    }

    nonisolated struct Answer: Sendable {
        var status = 200
        var headers: [String: String] = [:]
        var body = "{}"
        /// Held back this long, so concurrent requests overlap with it.
        var delay: TimeInterval = 0
    }

    nonisolated final class Wire: @unchecked Sendable {
        static let shared = Wire()
        private let lock = NSLock()
        private var _sent: [Sent] = []
        private var _answer: @Sendable (Sent) -> Answer = { _ in Answer() }

        func reset(_ answer: @escaping @Sendable (Sent) -> Answer) {
            lock.withLock { _sent = []; _answer = answer }
        }
        var sent: [Sent] { lock.withLock { _sent } }
        func arrive(_ sent: Sent) -> Answer {
            lock.withLock {
                _sent.append(sent)
                return _answer(sent)
            }
        }
    }

    nonisolated final class StubProtocol: URLProtocol, @unchecked Sendable {
        private var loadingThread: Thread?
        private var answer = Answer()

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}

        override func startLoading() {
            loadingThread = Thread.current
            let url = request.url!
            answer = Wire.shared.arrive(Sent(
                method: request.httpMethod ?? "GET", path: url.path, query: url.query,
                headers: request.allHTTPHeaderFields ?? [:], body: Self.bodyText(request)))
            if answer.delay > 0 {
                let thread = loadingThread!
                DispatchQueue.global().asyncAfter(deadline: .now() + answer.delay) { [self] in
                    perform(#selector(answerNow), on: thread, with: nil, waitUntilDone: false)
                }
            } else {
                answerNow()
            }
        }

        @objc func answerNow() {
            let response = HTTPURLResponse(url: request.url!, statusCode: answer.status,
                                           httpVersion: nil, headerFields: answer.headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(answer.body.utf8))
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

    private nonisolated struct OK: Decodable, Sendable { let ok: Bool }
    private nonisolated struct PickBody: Encodable, Sendable { let profileName: String }

    private nonisolated static let problemBase = "https://silo.example/problems/"
    private static let base = URL(string: "https://silo.example.com")!

    private func client(
        base: URL = SiloClientTests.base,
        gate: RouteGate? = nil,
        _ answer: @escaping @Sendable (Sent) -> Answer
    ) -> SiloClient {
        Wire.shared.reset(answer)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        config.urlCache = nil
        let client = SiloClient(httpClient: HTTPClient(session: URLSession(configuration: config)),
                                deviceID: "device-1")
        client.routeGate = gate
        client.baseURL = base
        client.accessToken = "access-old"
        client.refreshToken = "refresh-old"
        client.profileID = "profile-1"
        return client
    }

    private nonisolated static func problem(_ status: Int, _ code: String, headers: [String: String] = [:]) -> Answer {
        Answer(status: status, headers: headers,
               body: #"{"type":"\#(problemBase)\#(code)","title":"\#(code)","status":\#(status)}"#)
    }

    private nonisolated static let freshTokens = Answer(
        body: #"{"access_token":"access-new","refresh_token":"refresh-new","expires_in":28800}"#)

    // MARK: Headers

    @Test func profileScopeSendsAllHeaders() async throws {
        let client = client { _ in Answer(body: #"{"ok":true}"#) }
        client.profileToken = "pin-token"
        _ = try await client.send(
            SiloRequest(.post, "watch/abc/pick", body: PickBody(profileName: "Kid"), scope: .profile), as: OK.self)

        let sent = try #require(Wire.shared.sent.first)
        #expect(sent.method == "POST")
        #expect(sent.path == "/api/v2/watch/abc/pick")
        let credentials = sent.headers.filter { $0.key.hasPrefix("X-") || $0.key == "Authorization" }
        #expect(credentials == [
            "Authorization": "Bearer access-old",
            "X-Profile-Id": "profile-1",
            "X-Profile-Token": "pin-token",
            "X-Silo-Device-Id": "device-1",
            "X-Silo-Device-Name": ClientDevice.name,
            "X-Silo-Device-Platform": "tvOS",
        ])
        #expect(sent.headers["Content-Type"] == "application/json")
        #expect(sent.body == #"{"profile_name":"Kid"}"#)

        // A profile without a PIN has no token, and the header stays out.
        client.profileToken = nil
        try await client.send(SiloRequest("catalog", scope: .profile))
        let second = try #require(Wire.shared.sent.last)
        #expect(second.headers["X-Profile-Id"] == "profile-1")
        #expect(second.headers["X-Profile-Token"] == nil)
        #expect(second.headers["Content-Type"] == nil)

        // Account scope: the bearer, no profile.
        try await client.send(SiloRequest("profiles", scope: .account))
        let third = try #require(Wire.shared.sent.last)
        #expect(third.headers["Authorization"] == "Bearer access-old")
        #expect(third.headers["X-Profile-Id"] == nil)
    }

    @Test func publicScopeSendsNoCredentials() async throws {
        let client = client { _ in Answer() }
        client.profileToken = "pin-token"
        try await client.send(SiloRequest(.post, "auth/device/start", body: PickBody(profileName: "x"), scope: .public))

        let sent = try #require(Wire.shared.sent.first)
        #expect(sent.headers["Authorization"] == nil)
        #expect(sent.headers["X-Profile-Id"] == nil)
        #expect(sent.headers["X-Profile-Token"] == nil)
        #expect(sent.headers["X-Silo-Device-Id"] == "device-1")
        #expect(sent.headers["X-Silo-Device-Platform"] == "tvOS")
    }

    // MARK: Route gate

    @Test func noRequestBeforeGateAdmits() async throws {
        let lan = URL(string: "http://192.168.178.30:8080")!
        let gate = RouteGate(isEnforced: true)
        gate.reset()
        let client = client(base: lan, gate: gate) { _ in Answer(body: #"{"ok":true}"#) }

        let request = Task { try await client.send(SiloRequest("catalog", scope: .profile), as: OK.self) }
        try await Task.sleep(for: .milliseconds(200))
        #expect(Wire.shared.sent.isEmpty)
        #expect(client.verifiedAccessToken == nil)
        #expect(client.verifiedBaseURL == nil)

        gate.record(lan, identity: .matches, epoch: gate.epoch)
        let answer = try await request.value
        #expect(answer.ok)
        #expect(Wire.shared.sent.count == 1)
        #expect(Wire.shared.sent.first?.headers["Authorization"] == "Bearer access-old")
        #expect(client.verifiedAccessToken == "access-old")

        // A public request waits too: a login carries the password.
        gate.reset()
        let login = Task { try await client.send(SiloRequest(.post, "auth/login", scope: .public)) }
        try await Task.sleep(for: .milliseconds(200))
        #expect(Wire.shared.sent.count == 1)
        gate.settle(epoch: gate.epoch)
        await #expect(throws: APIError.self) { try await login.value }
        #expect(Wire.shared.sent.count == 1)
    }

    // MARK: Refresh

    @Test func concurrentUnauthorizedRequestsShareOneRefresh() async throws {
        let client = client { sent in
            if sent.path == "/api/v2/auth/refresh" {
                var answer = SiloClientTests.freshTokens
                answer.delay = 0.3
                return answer
            }
            if sent.headers["Authorization"] == "Bearer access-old" {
                return SiloClientTests.problem(401, "invalid_token")
            }
            return Answer(body: #"{"ok":true}"#)
        }
        var refreshed: [SiloTokens] = []
        client.onTokensRefreshed = { refreshed.append($0) }

        let requests = (0..<6).map { index in
            Task { try await client.send(SiloRequest("home/row\(index)", scope: .profile), as: OK.self).ok }
        }
        var results: [Bool] = []
        for request in requests { results.append(try await request.value) }

        #expect(results == Array(repeating: true, count: 6))
        let sent = Wire.shared.sent
        let refreshes = sent.filter { $0.path == "/api/v2/auth/refresh" }
        #expect(refreshes.count == 1)
        #expect(refreshes.first?.body == #"{"refresh_token":"refresh-old"}"#)
        #expect(refreshes.first?.headers["Authorization"] == nil)
        let rows = sent.filter { $0.path.hasPrefix("/api/v2/home/") }
        #expect(rows.filter { $0.headers["Authorization"] == "Bearer access-old" }.count == 6)
        #expect(rows.filter { $0.headers["Authorization"] == "Bearer access-new" }.count == 6)
        #expect(client.accessToken == "access-new")
        #expect(client.refreshToken == "refresh-new")
        #expect(refreshed == [SiloTokens(accessToken: "access-new", refreshToken: "refresh-new", expiresIn: 28800)])
    }

    @Test func refreshFailureSignsOutOnlyOn401() async throws {
        // The refresh route could not check: tokens stay, the caller sees the transient error.
        let unavailable = client { sent in
            if sent.path == "/api/v2/auth/refresh" {
                return SiloClientTests.problem(503, "dependency_unavailable", headers: ["Retry-After": "5"])
            }
            return SiloClientTests.problem(401, "token_refresh_required")
        }
        do {
            try await unavailable.send(SiloRequest("catalog", scope: .profile))
            Issue.record("expected a throw")
        } catch let error as APIError {
            guard case .serverUnreachable = error else { Issue.record("expected serverUnreachable, got \(error)"); return }
        }
        #expect(unavailable.accessToken == "access-old")
        #expect(unavailable.refreshToken == "refresh-old")

        // The refresh itself is refused: the session is gone.
        let refused = client { sent in
            if sent.path == "/api/v2/auth/refresh" { return SiloClientTests.problem(401, "invalid_token") }
            return SiloClientTests.problem(401, "session_expired")
        }
        refused.profileToken = "pin-token"
        do {
            try await refused.send(SiloRequest("catalog", scope: .profile))
            Issue.record("expected a throw")
        } catch let error as APIError {
            guard case .unauthorized = error else { Issue.record("expected unauthorized, got \(error)"); return }
        }
        #expect(refused.accessToken == nil)
        #expect(refused.refreshToken == nil)
        #expect(refused.profileToken == nil)

        // A 503 on an ordinary route never touches the tokens and never refreshes.
        let busy = client { _ in SiloClientTests.problem(503, "dependency_unavailable") }
        do {
            try await busy.send(SiloRequest("catalog", scope: .profile))
            Issue.record("expected a throw")
        } catch let error as APIError {
            guard case .serverUnreachable = error else { Issue.record("expected serverUnreachable, got \(error)"); return }
        }
        #expect(busy.accessToken == "access-old")
        #expect(Wire.shared.sent.count == 1)
    }

    // MARK: Problems and query

    @Test func problemDetailsCodeIsLastTypeSegment() async throws {
        let client = client { _ in
            SiloClientTests.problem(429, "rate_limited", headers: ["Retry-After": "30"])
        }
        do {
            try await client.send(SiloRequest(.post, "profiles/p1/verify-pin", scope: .account))
            Issue.record("expected a throw")
        } catch let problem as SiloProblem {
            #expect(problem.status == 429)
            #expect(problem.code == "rate_limited")
            #expect(problem.retryAfter == .seconds(30))
        }
        // A 401 the refresh cannot cure is the problem itself, no refresh.
        #expect(!Wire.shared.sent.contains { $0.path == "/api/v2/auth/refresh" })

        #expect(SiloProblem.code(fromType: "https://silo.example/problems/unknown_parameter") == "unknown_parameter")
        #expect(SiloProblem.code(fromType: "/problems/validation_failed") == "validation_failed")
        #expect(SiloProblem.code(fromType: "about:blank") == nil)

        let now = try #require(ISODateParser.parse("2026-11-30T00:00:00Z"))
        #expect(SiloProblem.retryAfter("Mon, 30 Nov 2026 00:00:30 GMT", now: now) == .seconds(30))
        #expect(SiloProblem.retryAfter("soon", now: now) == nil)
    }

    @Test func retryAfterGoodRefreshThat401sKeepsTokens() async throws {
        let client = client { sent in
            if sent.path == "/api/v2/auth/refresh" { return SiloClientTests.freshTokens }
            return SiloClientTests.problem(401, "invalid_token")
        }
        do {
            try await client.send(SiloRequest("catalog", scope: .profile))
            Issue.record("expected a throw")
        } catch let problem as SiloProblem {
            #expect(problem.status == 401)
            #expect(problem.code == "invalid_token")
        }
        let sent = Wire.shared.sent
        #expect(sent.filter { $0.path == "/api/v2/auth/refresh" }.count == 1)
        #expect(sent.filter { $0.path == "/api/v2/catalog" }.map { $0.headers["Authorization"] }
            == ["Bearer access-old", "Bearer access-new"])
        #expect(client.accessToken == "access-new")
        #expect(client.refreshToken == "refresh-new")
    }

    /// One request's 401 arrives only after the refresh another one started has finished. Its
    /// token was replaced meanwhile, so it retries without a second refresh.
    @Test func lateUnauthorizedAfterFinishedRefreshRetriesWithoutRefreshing() async throws {
        let client = client { sent in
            if sent.path == "/api/v2/auth/refresh" {
                var answer = SiloClientTests.freshTokens
                answer.delay = 0.1
                return answer
            }
            if sent.headers["Authorization"] == "Bearer access-old" {
                var answer = SiloClientTests.problem(401, "invalid_token")
                if sent.path == "/api/v2/home/slow" { answer.delay = 0.5 }
                return answer
            }
            return Answer(body: #"{"ok":true}"#)
        }
        let slow = Task { try await client.send(SiloRequest("home/slow", scope: .profile), as: OK.self).ok }
        try await Task.sleep(for: .milliseconds(50))
        let fast = try await client.send(SiloRequest("home/fast", scope: .profile), as: OK.self).ok
        #expect(fast)
        #expect(try await slow.value)
        #expect(Wire.shared.sent.filter { $0.path == "/api/v2/auth/refresh" }.count == 1)
    }

    @Test(arguments: [false, true])
    func lateRefreshDoesNotTouchANewIdentity(refreshIsRefused: Bool) async throws {
        let client = client { sent in
            if sent.path == "/api/v2/auth/refresh" {
                var answer = refreshIsRefused ? SiloClientTests.problem(401, "invalid_token") : SiloClientTests.freshTokens
                answer.delay = 0.3
                return answer
            }
            if sent.headers["Authorization"] == "Bearer access-old" {
                return SiloClientTests.problem(401, "session_expired")
            }
            return Answer(body: #"{"ok":true}"#)
        }
        var refreshed: [SiloTokens] = []
        client.onTokensRefreshed = { refreshed.append($0) }

        let request = Task { try await client.send(SiloRequest("catalog", scope: .profile)) }
        try await Task.sleep(for: .milliseconds(100))
        // Signed out and into another account while the old session's refresh is out.
        client.accessToken = "other-access"
        client.refreshToken = "other-refresh"
        client.profileID = "profile-2"

        do {
            try await request.value
            Issue.record("expected a throw")
        } catch let problem as SiloProblem {
            #expect(problem.status == 401)
            #expect(problem.code == "session_expired")
        }
        #expect(client.accessToken == "other-access")
        #expect(client.refreshToken == "other-refresh")
        #expect(client.profileID == "profile-2")
        #expect(refreshed.isEmpty)
        // No retry went out under the new session.
        #expect(Wire.shared.sent.filter { $0.path == "/api/v2/catalog" }.count == 1)

        // A request of the new session does not join the old refresh either.
        try await client.send(SiloRequest("catalog", scope: .profile))
        #expect(Wire.shared.sent.last?.headers["Authorization"] == "Bearer other-access")
    }

    @Test func arraysAreRepeatedKeys() async throws {
        let client = client { _ in Answer(body: #"{"ok":true}"#) }
        let query = SiloRequest.repeated("genre", ["Drama", "Sci-Fi"]) + [URLQueryItem(name: "limit", value: "20")]
        _ = try await client.send(SiloRequest("catalog", query: query, scope: .profile), as: OK.self)
        #expect(Wire.shared.sent.first?.query == "genre=Drama&genre=Sci-Fi&limit=20")
    }

    @Test func decodesSnakeCaseAndISODates() async throws {
        nonisolated struct Row: Decodable, Sendable { let serverName: String; let updatedAt: Date }
        let client = client { _ in
            Answer(body: #"{"server_name":"Living Room","updated_at":"2026-11-29T10:00:00.123456Z"}"#)
        }
        let row = try await client.send(SiloRequest("theme/branding", scope: .public), as: Row.self)
        #expect(row.serverName == "Living Room")
        #expect(row.updatedAt == ISODateParser.parse("2026-11-29T10:00:00.123456Z"))
    }

    @Test func everyTokenReachesTheRedactor() {
        var registered: [String] = []
        let client = SiloClient(httpClient: HTTPClient(), deviceID: "d")
        client.onAccessTokenSet = { registered.append($0) }
        client.accessToken = "a"
        client.refreshToken = "r"
        client.profileToken = "p"
        #expect(registered == ["a", "r", "p"])
    }
}
