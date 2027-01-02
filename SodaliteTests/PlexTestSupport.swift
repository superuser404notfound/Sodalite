import Foundation
@testable import Sodalite

/// plex.tv for the account tests: answers by route (`"POST home/users/abc/switch"`,
/// `"GET resources"`) and writes down every request with the token it carried.
nonisolated final class PlexTVStub: HTTPClientProtocol, @unchecked Sendable {
    struct Sent: Sendable {
        let method: String
        let path: String
        let query: [URLQueryItem]
        let token: String?
        var headers: [String: String] = [:]
        /// `APIEndpoint.percentEncodedQueryPrefix`, as it would go out in front of `query`.
        var rawQuery: String?

        var route: String { "\(method) \(path)" }
    }

    struct Answer: Sendable {
        var status: Int = 200
        var body: Data = Data()
    }

    private let lock = NSLock()
    private var asked: [Sent] = []
    private let answer: @Sendable (Sent) -> Answer
    private var waiters: [UUID: (until: @Sendable ([Sent]) -> Bool, continuation: CheckedContinuation<Void, Never>)] = [:]

    init(_ answer: @escaping @Sendable (Sent) -> Answer) {
        self.answer = answer
    }

    var sent: [Sent] { lock.withLock { asked } }

    /// This stub's answer alone, for a stub that changes one route of it.
    func reply(to request: Sent) -> Answer { answer(request) }

    /// Returns once the requests sent so far satisfy `condition`, checked again on every request,
    /// so a test waits for the request it needs instead of polling against a clock. A cancelled wait
    /// returns at once (a test's time limit cancels it). `condition` runs under the stub's lock, so
    /// it must only read the list it is given, never the stub.
    func waitForSent(_ condition: @escaping @Sendable ([Sent]) -> Bool) async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let done = lock.withLock { () -> Bool in
                    if condition(asked) || Task.isCancelled { return true }
                    waiters[id] = (condition, continuation)
                    return false
                }
                if done { continuation.resume() }
            }
        } onCancel: {
            lock.withLock { waiters.removeValue(forKey: id) }?.continuation.resume()
        }
    }

    func request<T: Decodable>(
        baseURL: URL, endpoint: APIEndpoint, headers: [String: String], responseType: T.Type
    ) async throws -> T { throw APIError.invalidResponse }

    func request(baseURL: URL, endpoint: APIEndpoint, headers: [String: String]) async throws {}

    func requestData(
        baseURL: URL, endpoint: APIEndpoint, headers: [String: String]
    ) async throws -> (Data, HTTPURLResponse) {
        let request = Sent(method: endpoint.method.rawValue, path: endpoint.path,
                           query: endpoint.queryItems ?? [], token: headers["X-Plex-Token"], headers: headers,
                           rawQuery: endpoint.percentEncodedQueryPrefix)
        let satisfied = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            asked.append(request)
            let ready = waiters.filter { $0.value.until(asked) }
            for id in ready.keys { waiters.removeValue(forKey: id) }
            return ready.values.map(\.continuation)
        }
        for continuation in satisfied { continuation.resume() }
        let reply = answer(request)
        let url = baseURL.appendingPathComponent(endpoint.path)
        return (reply.body, HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: nil, headerFields: nil)!)
    }
}

nonisolated final class PlexTestKeyStore: PlexDeviceKeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Data?
    func loadKey() -> Data? { lock.withLock { stored } }
    func saveKey(_ data: Data) { lock.withLock { stored = data } }
}

/// Server, Home user and token values in the shapes plex.tv answers with.
nonisolated enum PlexTestData {
    static let accountA = "910126640"
    static let accountB = "910126737"
    static let serverOne = "c5b5b46d3741cb6dfd0e5aafcbbd95003b2fac6b"
    static let serverTwo = "0f1e2d3c4b5a69788796a5b4c3d2e1f00f1e2d3c"

    static func json(_ object: Any) -> Data {
        try! JSONSerialization.data(withJSONObject: object)
    }

    static func resourceObject(id: String, name: String, owned: Bool, sourceTitle: String? = nil,
                               token: String, reachable: Bool = true) -> [String: Any] {
        var object: [String: Any] = [
            "name": name, "clientIdentifier": id, "provides": "server", "owned": owned,
            "accessToken": token, "productVersion": "1.43.6",
            "connections": reachable ? [[
                "protocol": "https", "address": "10.20.20.219", "port": 32400,
                "uri": "https://10-20-20-219.\(id.prefix(8)).plex.direct:32400",
                "local": true, "relay": false, "IPv6": false,
            ]] : [],
        ]
        if let sourceTitle { object["sourceTitle"] = sourceTitle }
        return object
    }

    static func resource(id: String, name: String, owned: Bool = true, sourceTitle: String? = nil,
                         token: String, reachable: Bool = true) -> PlexResource {
        let data = json(resourceObject(id: id, name: name, owned: owned, sourceTitle: sourceTitle,
                                       token: token, reachable: reachable))
        return try! JSONDecoder().decode(PlexResource.self, from: data)
    }

    static func homeUserObject(id: String, uuid: String, title: String, protected: Bool = false,
                               admin: Bool = false) -> [String: Any] {
        ["id": Int(id) ?? id, "uuid": uuid, "title": title, "protected": protected, "admin": admin,
         "restricted": !admin, "thumb": "https://plex.tv/users/\(uuid)/avatar"]
    }

    static func homeUser(id: String, uuid: String, title: String, protected: Bool = false,
                         admin: Bool = false) -> PlexHomeUser {
        let data = json(homeUserObject(id: id, uuid: uuid, title: title, protected: protected, admin: admin))
        return try! JSONDecoder().decode(PlexHomeUser.self, from: data)
    }

    static func token(_ accountID: String, expiresIn: TimeInterval? = 7 * 24 * 3600, now: Date = .now) -> PlexAccountToken {
        PlexAccountToken(accountID: accountID, token: "plextv-\(accountID)", expiresAt: expiresIn.map { now.addingTimeInterval($0) })
    }
}
