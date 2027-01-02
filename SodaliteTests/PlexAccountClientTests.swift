import CryptoKit
import Foundation
import Testing
@testable import Sodalite

/// The plex.tv side: the install's device key, the code sign-in, the refresh, the server list and
/// Home users. Every answer here is either a recorded fixture or the shape plex.tv gave on
/// 2026-12-07 (see the Task 2 report).
@Suite("Plex account client", .serialized)
@MainActor
struct PlexAccountClientTests {

    // MARK: Stubs

    /// Answers by route (`"GET pins/7"`, `"POST auth/token"`) and writes down every request.
    private nonisolated final class RouteStub: HTTPClientProtocol, @unchecked Sendable {
        struct Sent: Sendable {
            let method: String
            let path: String
            let query: [URLQueryItem]
            let headers: [String: String]
            let body: Data?

            func value(_ name: String) -> String? { query.first { $0.name == name }?.value }
        }

        struct Answer: Sendable {
            var status: Int = 200
            var body: Data = Data()
            var headers: [String: String] = [:]
        }

        private let lock = NSLock()
        private var asked: [Sent] = []
        private let answer: @Sendable (Sent, Int) -> Answer

        /// `answer` gets the request and how many times its route was asked before.
        init(_ answer: @escaping @Sendable (Sent, Int) -> Answer) {
            self.answer = answer
        }

        var sent: [Sent] { lock.withLock { asked } }

        func request<T: Decodable>(
            baseURL: URL, endpoint: APIEndpoint, headers: [String: String], responseType: T.Type
        ) async throws -> T { throw APIError.invalidResponse }

        func request(baseURL: URL, endpoint: APIEndpoint, headers: [String: String]) async throws {}

        func requestData(
            baseURL: URL, endpoint: APIEndpoint, headers: [String: String]
        ) async throws -> (Data, HTTPURLResponse) {
            let request = Sent(
                method: endpoint.method.rawValue, path: endpoint.path,
                query: endpoint.queryItems ?? [], headers: headers, body: endpoint.encodedBody
            )
            let earlier = lock.withLock { () -> Int in
                let count = asked.filter { $0.method == request.method && $0.path == request.path }.count
                asked.append(request)
                return count
            }
            let reply = answer(request, earlier)
            let url = baseURL.appendingPathComponent(endpoint.path)
            return (reply.body, HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: nil, headerFields: reply.headers)!)
        }
    }

    private nonisolated final class MemoryKeyStore: PlexDeviceKeyStore, @unchecked Sendable {
        struct Failure: Error {}
        private let lock = NSLock()
        private var stored: Data?
        private var readFails = false
        private var writeFails = false
        init(stored: Data? = nil, readFails: Bool = false, writeFails: Bool = false) {
            self.stored = stored
            self.readFails = readFails
            self.writeFails = writeFails
        }
        var data: Data? { lock.withLock { stored } }
        func loadKey() throws -> Data? {
            try lock.withLock { if readFails { throw Failure() }; return stored }
        }
        func saveKey(_ data: Data) throws {
            try lock.withLock { if writeFails { throw Failure() }; stored = data }
        }
    }

    private nonisolated static let deviceID = "4C1D9A55-7E21-4F0B-9C3E-2B8A0D6F1E77"

    private func client(_ stub: RouteStub, store: MemoryKeyStore = MemoryKeyStore(), now: Date = Date()) -> PlexAccountClient {
        PlexAccountClient(httpClient: stub, deviceID: Self.deviceID, keyStore: store, now: { now })
    }

    private nonisolated static func json(_ object: Any) -> Data {
        try! JSONSerialization.data(withJSONObject: object)
    }

    private nonisolated static func fixture(_ name: String, token: String? = nil) throws -> Data {
        let data = try ServerProbeBackendTests.fixture(name)
        guard let token else { return data }
        return Data(String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\"TOKEN\"", with: "\"\(token)\"").utf8)
    }

    /// A Plex JWT the way plex.tv hands one out: its own key signs it, `user.id` names the account
    /// and `exp` is seven days on. The signature is never checked here.
    private nonisolated static func plexJWT(userID: Int = 910126640, exp: Int = 1_797_285_898) -> String {
        let header = PlexJWT.base64URL(json(["kid": "plex-key", "typ": "JWT", "alg": "EdDSA"]))
        let claims = PlexJWT.base64URL(json([
            "iss": "plex.tv", "aud": ["plex.tv", deviceID], "iat": exp - 604_800, "exp": exp,
            "user": ["id": userID, "uuid": "2757cd9c160c8c01"],
        ]))
        return header + "." + claims + "." + PlexJWT.base64URL(Data(repeating: 7, count: 64))
    }

    private static func body<T>(of sent: RouteStub.Sent, as type: T.Type) throws -> T {
        let data = try #require(sent.body)
        return try #require(try JSONSerialization.jsonObject(with: data) as? T)
    }

    private static func decodedPart(_ jwt: String, _ index: Int) throws -> [String: Any] {
        let parts = jwt.split(separator: ".").map(String.init)
        let data = try #require(PlexJWT.base64URLDecode(parts[index]))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // MARK: Sign-in

    @Test func pinCarriesDeviceJWK() async throws {
        let stub = RouteStub { _, _ in .init(status: 201, body: try! Self.fixture("plex-pin-new")) }
        let store = MemoryKeyStore()
        let code = try await client(stub, store: store).startSignIn()

        #expect(code.id == 2083245232)
        #expect(code.code == "S3S7")
        #expect(code.qrURL == URL(string: "https://plex.tv/api/v2/pins/qr/S3S7"))
        #expect(code.expiresAt == ISO8601DateFormatter().date(from: "2026-12-07T21:15:23Z"))

        let sent = try #require(stub.sent.first)
        #expect(sent.method == "POST")
        #expect(sent.path == "pins")
        // No `strong`: plex.tv then gives the 4-character code for plex.tv/link.
        #expect(sent.value("strong") == nil)
        #expect(sent.headers["X-Plex-Client-Identifier"] == Self.deviceID)
        #expect(sent.headers["X-Plex-Product"] == "Sodalite")
        #expect(sent.headers["Accept"] == "application/json")
        #expect(sent.headers["X-Plex-Token"] == nil)

        let body = try Self.body(of: sent, as: [String: Any].self)
        let jwk = try #require(body["jwk"] as? [String: String])
        #expect(body["strong"] == nil)
        #expect(jwk["kty"] == "OKP")
        #expect(jwk["crv"] == "Ed25519")
        #expect(jwk["alg"] == "EdDSA")
        #expect(jwk["use"] == "sig")
        #expect(jwk["d"] == nil)
        let key = try PlexDeviceKey.loadOrCreate(store: store)
        #expect(jwk["x"] == PlexJWT.base64URL(key.publicKey.rawRepresentation))
        // RFC 7638: SHA-256 over the required members in lexical order, no whitespace.
        let thumbprintInput = "{\"crv\":\"Ed25519\",\"kty\":\"OKP\",\"x\":\"\(jwk["x"]!)\"}"
        #expect(jwk["kid"] == PlexJWT.base64URL(Data(SHA256.hash(data: Data(thumbprintInput.utf8)))))
    }

    @Test func pollReturnsNilUntilLinked() async throws {
        let unlinked = try Self.fixture("plex-pin-new")
        let jwt = Self.plexJWT()
        var linked = try #require(try JSONSerialization.jsonObject(with: unlinked) as? [String: Any])
        linked["authToken"] = jwt
        let linkedData = Self.json(linked)
        let stub = RouteStub { _, earlier in .init(body: earlier == 0 ? unlinked : linkedData) }
        let client = client(stub)
        let code = PlexSignInCode(id: 2083245232, code: "S3S7", qrURL: nil, expiresAt: nil)

        #expect(try await client.pollSignIn(code) == nil)
        let token = try #require(try await client.pollSignIn(code))
        #expect(token.token == jwt)
        #expect(token.accountID == "910126640")
        #expect(token.expiresAt == Date(timeIntervalSince1970: 1_797_285_898))
        // The account id came out of the token, so nothing asked `user`.
        #expect(stub.sent.allSatisfy { $0.path == "pins/2083245232" })
    }

    @Test func expiredCodeSaysSo() async throws {
        let stub = RouteStub { _, _ in .init(status: 404) }
        await #expect(throws: PlexAccountError.codeExpired) {
            _ = try await client(stub).pollSignIn(PlexSignInCode(id: 1, code: "ABCD", qrURL: nil, expiresAt: nil))
        }
    }

    @Test func pollSignsWithInstallKey() async throws {
        let now = Date(timeIntervalSince1970: 1_796_681_098)
        let stub = RouteStub { _, _ in .init(body: try! Self.fixture("plex-pin-new")) }
        let store = MemoryKeyStore()
        _ = try await client(stub, store: store, now: now)
            .pollSignIn(PlexSignInCode(id: 2083245232, code: "S3S7", qrURL: nil, expiresAt: nil))

        let deviceJWT = try #require(stub.sent.first?.value("deviceJWT"))
        let parts = deviceJWT.split(separator: ".").map(String.init)
        #expect(parts.count == 3)

        let key = try PlexDeviceKey.loadOrCreate(store: store)
        let signature = try #require(PlexJWT.base64URLDecode(parts[2]))
        #expect(key.publicKey.isValidSignature(signature, for: Data((parts[0] + "." + parts[1]).utf8)))

        let header = try Self.decodedPart(deviceJWT, 0)
        #expect(header["alg"] as? String == "EdDSA")
        #expect(header["typ"] as? String == "JWT")
        #expect(header["kid"] as? String == key.jwk.kid)

        let claims = try Self.decodedPart(deviceJWT, 1)
        #expect(claims["aud"] as? String == "plex.tv")
        #expect(claims["iss"] as? String == Self.deviceID)
        #expect(claims["iat"] as? Int == 1_796_681_098)
        #expect(claims["exp"] as? Int == 1_796_681_098 + 300)
        #expect(claims["nonce"] == nil)
    }

    @Test func legacyTokenAsksUserForTheAccount() async throws {
        // Measured: a poll without deviceJWT hands out a 20-character legacy token. Should plex.tv
        // ever answer that way, the account id comes from `user` and the token has no expiry.
        var pin = try #require(try JSONSerialization.jsonObject(with: try Self.fixture("plex-pin-new")) as? [String: Any])
        pin["authToken"] = "kQ3vN8xRz2LmWp5TdY7a"
        let pinData = Self.json(pin)
        let stub = RouteStub { sent, _ in
            sent.path == "user" ? .init(body: try! Self.fixture("plex-user")) : .init(body: pinData)
        }
        let token = try #require(try await client(stub).pollSignIn(PlexSignInCode(id: 2083245232, code: "S3S7", qrURL: nil, expiresAt: nil)))
        #expect(token.accountID == "910126640")
        #expect(token.expiresAt == nil)
        #expect(stub.sent.last?.headers["X-Plex-Token"] == "kQ3vN8xRz2LmWp5TdY7a")
    }

    // MARK: Refresh

    @Test func refreshUsesFreshNonce() async throws {
        let nonces = ["3efebecd-247c-4e1c-8950-a857d4c0b137", "11d248bc-e4df-4219-8e57-c86f338da96e"]
        let fresh = Self.plexJWT(exp: 1_797_900_000)
        let stub = RouteStub { sent, earlier in
            switch sent.path {
            case "auth/nonce": .init(body: Self.json(["nonce": nonces[earlier]]))
            case "auth/token": .init(body: Self.json(["auth_token": fresh]))
            default: .init(status: 500)
            }
        }
        let store = MemoryKeyStore()
        let client = client(stub, store: store)
        let old = PlexAccountToken(accountID: "910126640", token: Self.plexJWT(), expiresAt: Date(timeIntervalSince1970: 1_797_285_898))

        let first = try await client.refresh(old)
        _ = try await client.refresh(first)

        #expect(first.token == fresh)
        #expect(first.accountID == "910126640")
        #expect(first.expiresAt == Date(timeIntervalSince1970: 1_797_900_000))

        let exchanges = stub.sent.filter { $0.path == "auth/token" }
        #expect(stub.sent.map(\.path) == ["auth/nonce", "auth/token", "auth/nonce", "auth/token"])
        #expect(stub.sent.allSatisfy { $0.headers["X-Plex-Token"] == nil })
        let key = try PlexDeviceKey.loadOrCreate(store: store)
        for (index, exchange) in exchanges.enumerated() {
            #expect(exchange.method == "POST")
            let body = try Self.body(of: exchange, as: [String: String].self)
            let jwt = try #require(body["jwt"])
            let claims = try Self.decodedPart(jwt, 1)
            #expect(claims["nonce"] as? String == nonces[index])
            #expect(claims["iss"] as? String == Self.deviceID)
            let parts = jwt.split(separator: ".").map(String.init)
            #expect(key.publicKey.isValidSignature(try #require(PlexJWT.base64URLDecode(parts[2])), for: Data((parts[0] + "." + parts[1]).utf8)))
        }
    }

    @Test(arguments: [401, 498])
    func refreshRefusalEndsAccount(status: Int) async throws {
        let stub = RouteStub { sent, _ in
            sent.path == "auth/nonce" ? .init(body: Self.json(["nonce": "n-1"])) : .init(status: status)
        }
        let old = PlexAccountToken(accountID: "910126640", token: Self.plexJWT(), expiresAt: nil)
        await #expect(throws: PlexAccountError.ended) { _ = try await client(stub).refresh(old) }
    }

    @Test func refreshRegistersAKeyPlexDoesNotKnow() async throws {
        // Measured: an unknown key answers 422 {"errors":[{"code":1097,"message":"JWK not found"}]}.
        let fresh = Self.plexJWT(exp: 1_797_900_000)
        let notFound = Self.json(["errors": [["code": 1097, "message": "JWK not found", "status": 422]]])
        let stub = RouteStub { sent, earlier in
            switch sent.path {
            case "auth/nonce": .init(body: Self.json(["nonce": "n-\(earlier)"]))
            case "auth/token": earlier == 0 ? .init(status: 422, body: notFound) : .init(body: Self.json(["auth_token": fresh]))
            case "auth/jwk": .init(status: 201)
            default: .init(status: 500)
            }
        }
        let old = PlexAccountToken(accountID: "910126640", token: "old-jwt", expiresAt: nil)
        let refreshed = try await client(stub).refresh(old)

        #expect(refreshed.token == fresh)
        #expect(stub.sent.map(\.path) == ["auth/nonce", "auth/token", "auth/jwk", "auth/nonce", "auth/token"])
        let register = stub.sent[2]
        #expect(register.method == "POST")
        #expect(register.headers["X-Plex-Token"] == "old-jwt")
        let body = try Self.body(of: register, as: [String: Any].self)
        #expect((body["jwk"] as? [String: String])?["kty"] == "OKP")
    }

    @Test func refreshEndsWhenTheKeyStaysRefused() async throws {
        let stub = RouteStub { sent, _ in
            switch sent.path {
            case "auth/nonce": .init(body: Self.json(["nonce": "n"]))
            case "auth/jwk": .init(status: 422)
            default: .init(status: 422)
            }
        }
        let old = PlexAccountToken(accountID: "910126640", token: "old-jwt", expiresAt: nil)
        await #expect(throws: PlexAccountError.ended) { _ = try await client(stub).refresh(old) }
        // One registration and one retry, never a loop.
        #expect(stub.sent.filter { $0.path == "auth/token" }.count == 2)
    }

    @Test func rateLimitIsTransient() async throws {
        let stub = RouteStub { _, _ in .init(status: 429, headers: ["Retry-After": "30"]) }
        let old = PlexAccountToken(accountID: "910126640", token: "t", expiresAt: nil)
        do {
            _ = try await client(stub).refresh(old)
            Issue.record("a 429 must throw")
        } catch APIError.serverUnreachable {
        } catch {
            Issue.record("expected serverUnreachable, got \(error)")
        }
    }

    // MARK: Servers

    @Test func resourcesKeepOnlyServers() async throws {
        var list = try #require(try JSONSerialization.jsonObject(with: try Self.fixture("plex-resources-owner")) as? [[String: Any]])
        list.append(["name": "Living Room", "clientIdentifier": "player-1", "provides": "client,player", "connections": []])
        list.append(["name": "Garage NAS", "clientIdentifier": "nas-2", "provides": "server,player", "owned": "1",
                     "accessToken": "nas-token", "connections": []])
        list.append(["provides": "server", "name": "no id"])
        let data = Self.json(list)
        let stub = RouteStub { _, _ in .init(body: data) }
        let servers = try await client(stub).servers(token: "account-token")

        #expect(servers.map(\.clientIdentifier) == ["c5b5b46d3741cb6dfd0e5aafcbbd95003b2fac6b", "nas-2"])
        let sent = try #require(stub.sent.first)
        #expect(sent.path == "resources")
        #expect(sent.value("includeHttps") == "1")
        #expect(sent.value("includeRelay") == "1")
        #expect(sent.value("includeIPv6") == "1")
        #expect(sent.headers["X-Plex-Token"] == "account-token")

        let test = servers[0]
        #expect(test.name == "Sodalite Plex Test")
        #expect(test.owned == true)
        #expect(test.productVersion == "1.43.6.11212-fa660d0cd")
        let connection = try #require(test.connections.first)
        #expect(connection.uri == URL(string: "https://10-20-20-219.HASH.plex.direct:32400"))
        #expect(connection.scheme == "https")
        #expect(connection.address == "10.20.20.219")
        #expect(connection.port == 32400)
        #expect(connection.local == true)
        #expect(connection.relay == false)
        #expect(connection.ipv6 == false)
        #expect(servers[1].owned == true)
    }

    @Test func sharedServerKeepsItsOwnToken() async throws {
        let data = try Self.fixture("plex-resources-friend", token: "friend-server-token")
        let stub = RouteStub { _, _ in .init(body: data) }
        let servers = try await client(stub).servers(token: "friend-account-token")

        let shared = try #require(servers.first)
        #expect(shared.owned == false)
        #expect(shared.sourceTitle == "sodaliteplexa")
        #expect(shared.ownerID == "910126640")
        #expect(shared.accessToken == "friend-server-token")
    }

    // MARK: Home

    @Test func homeUsersMapProtectedAndRestricted() async throws {
        let stub = RouteStub { _, _ in .init(body: try! Self.fixture("plex-home-users")) }
        let users = try await client(stub).homeUsers(token: "account-token")

        #expect(stub.sent.first?.path == "home/users")
        #expect(stub.sent.first?.headers["X-Plex-Token"] == "account-token")
        #expect(users.count == 2)
        let owner = users[0]
        #expect(owner.id == "910126640")
        #expect(owner.uuid == "2757cd9c160c8c01")
        #expect(owner.title == "sodaliteplexa")
        #expect(owner.admin)
        #expect(!owner.protected)
        #expect(!owner.restricted)
        let kids = users[1]
        #expect(kids.id == "910148789")
        #expect(kids.uuid == "ca3f1c7f9bacea4a")
        #expect(kids.title == "Kids")
        #expect(kids.thumb == URL(string: "https://plex.tv/users/ca3f1c7f9bacea4a/avatar?c=1796677152"))
        #expect(kids.protected)
        #expect(kids.restricted)
        #expect(!kids.admin)
    }

    @Test func switchReturnsTheUsersToken() async throws {
        let stub = RouteStub { _, _ in .init(status: 201, body: try! Self.fixture("plex-switch-kids", token: "kids-plex-token")) }
        let result = try await client(stub).switchUser(uuid: "ca3f1c7f9bacea4a", pin: "4321", token: "account-token")

        #expect(result == .switched(userToken: "kids-plex-token"))
        let sent = try #require(stub.sent.first)
        #expect(sent.method == "POST")
        #expect(sent.path == "home/users/ca3f1c7f9bacea4a/switch")
        #expect(sent.value("pin") == "4321")
        #expect(sent.headers["X-Plex-Token"] == "account-token")
    }

    /// plex.tv refuses an adult's switch token when it was issued to the identifier that registered
    /// the device key, so only the switch goes out under another one.
    @Test func switchGoesOutUnderItsOwnClientIdentifier() async throws {
        let stub = RouteStub { sent, _ in
            sent.method == "POST"
                ? .init(status: 201, body: try! Self.fixture("plex-switch-kids", token: "t"))
                : .init(status: 200, body: Data("[]".utf8))
        }
        let client = client(stub)
        _ = try await client.switchUser(uuid: "ca3f1c7f9bacea4a", pin: "4321", token: "account-token")
        _ = try await client.servers(token: "t")
        #expect(stub.sent.map { $0.headers["X-Plex-Client-Identifier"] } == [client.deviceID + "-home", client.deviceID])
    }

    @Test func switchWithoutPINSendsNone() async throws {
        let stub = RouteStub { _, _ in .init(status: 201, body: try! Self.fixture("plex-switch-kids", token: "t")) }
        _ = try await client(stub).switchUser(uuid: "ca3f1c7f9bacea4a", pin: nil, token: "account-token")
        #expect(stub.sent.first?.value("pin") == nil)
    }

    @Test func wrongPinIsAnAnswerNotAnError() async throws {
        // plex-switch-wrong-pin.json records the status and body plex.tv gave (R4).
        let recorded = try #require(try JSONSerialization.jsonObject(with: try Self.fixture("plex-switch-wrong-pin")) as? [String: Any])
        let status = try #require(recorded["status"] as? Int)
        let body = Data(try #require(recorded["body"] as? String).utf8)
        let stub = RouteStub { _, _ in .init(status: status, body: body) }
        let result = try await client(stub).switchUser(uuid: "ca3f1c7f9bacea4a", pin: "0000", token: "account-token")
        #expect(result == .wrongPIN)
    }

    @Test func otherForbiddenIsNotAWrongPIN() async throws {
        let body = Self.json(["errors": [["code": 1068, "message": "This action is not available for this device.", "status": 403]]])
        let stub = RouteStub { _, _ in .init(status: 403, body: body) }
        do {
            _ = try await client(stub).switchUser(uuid: "ca3f1c7f9bacea4a", pin: "0000", token: "account-token")
            Issue.record("a 403 without code 1041 must throw")
        } catch APIError.httpError(let status, _) {
            #expect(status == 403)
        } catch {
            Issue.record("expected httpError(403), got \(error)")
        }
    }

    @Test func tooManyPINsLocksOut() async throws {
        let stub = RouteStub { _, _ in .init(status: 429, headers: ["Retry-After": "120"]) }
        let result = try await client(stub).switchUser(uuid: "ca3f1c7f9bacea4a", pin: "0000", token: "account-token")
        #expect(result == .lockedOut(retryAfter: .seconds(120)))
    }

    @Test func lockoutReadsAnHTTPDateRetryAfter() async throws {
        let now = Date(timeIntervalSince1970: 1_796_681_098)
        let later = now.addingTimeInterval(90)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        let stub = RouteStub { _, _ in .init(status: 429, headers: ["Retry-After": formatter.string(from: later)]) }
        let result = try await client(stub, now: now).switchUser(uuid: "ca3f1c7f9bacea4a", pin: "0000", token: "account-token")
        #expect(result == .lockedOut(retryAfter: .seconds(90)))
    }

    // MARK: Device key

    @Test func deviceKeySurvivesRelaunch() async throws {
        let store = MemoryKeyStore()
        let stub = RouteStub { _, _ in .init(status: 201, body: try! Self.fixture("plex-pin-new")) }
        _ = try await client(stub, store: store).startSignIn()
        let stored = try #require(store.data)
        _ = try await client(stub, store: store).startSignIn()

        #expect(store.data == stored)
        let jwks = try stub.sent.map { sent -> [String: String] in
            let body = try Self.body(of: sent, as: [String: Any].self)
            return try #require(body["jwk"] as? [String: String])
        }
        #expect(jwks.count == 2)
        #expect(jwks[0] == jwks[1])
    }

    @Test func keychainStoreUsesTheDeviceKeyItem() throws {
        let keychain = MockKeychainForPlex()
        let store = KeychainPlexDeviceKeyStore(keychain: keychain)
        let key = try PlexDeviceKey.loadOrCreate(store: store)
        #expect(keychain.items[KeychainKeys.plexDeviceKey] == key.privateKeyData)
        #expect(try PlexDeviceKey.loadOrCreate(store: store).jwk == key.jwk)
        // Keyed by the bare plex.tv user id, the same value as `PlexAccountToken.accountID`.
        #expect(KeychainKeys.plexAccount(accountID: "910126640") == "plexAccount_910126640")
    }

    @Test func readFailureDoesNotReplaceKey() async throws {
        let original = Curve25519.Signing.PrivateKey().rawRepresentation
        let store = MemoryKeyStore(stored: original, readFails: true)
        let stub = RouteStub { _, _ in .init(status: 201, body: try! Self.fixture("plex-pin-new")) }
        await #expect(throws: (any Error).self) { _ = try await client(stub, store: store).startSignIn() }
        #expect(store.data == original)
        #expect(stub.sent.isEmpty)
    }

    @Test func saveFailureFailsSignIn() async throws {
        let store = MemoryKeyStore(writeFails: true)
        let stub = RouteStub { _, _ in .init(status: 201, body: try! Self.fixture("plex-pin-new")) }
        await #expect(throws: (any Error).self) { _ = try await client(stub, store: store).startSignIn() }
        #expect(store.data == nil)
        #expect(stub.sent.isEmpty)
    }

    @Test func bytesThatAreNotAKeyAreRefused() {
        #expect(PlexDeviceKey(privateKeyData: Data([1, 2, 3])) == nil)
    }
}

private nonisolated final class MockKeychainForPlex: KeychainServiceProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String: Data] = [:]
    var items: [String: Data] { lock.withLock { stored } }
    func save(_ data: Data, for key: String) throws { lock.withLock { stored[key] = data } }
    func save(_ string: String, for key: String) throws { try save(Data(string.utf8), for: key) }
    func loadData(for key: String) throws -> Data? { lock.withLock { stored[key] } }
    func loadString(for key: String) throws -> String? { try loadData(for: key).map { String(decoding: $0, as: UTF8.self) } }
    func delete(for key: String) throws { lock.withLock { stored[key] = nil } }
    func deleteAll() throws { lock.withLock { stored = [:] } }
}
