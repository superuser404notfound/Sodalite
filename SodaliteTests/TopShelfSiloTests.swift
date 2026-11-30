import Foundation
import Testing
@testable import Sodalite

/// The Top Shelf on a Silo server: the mirror that carries its session to the extension, the shelf
/// client that reads `home/sections`, and the cell artwork, whose signed links change while the
/// picture does not.
@Suite(.serialized)
struct TopShelfSiloTests {

    // MARK: - Mirror

    @Test func siloMirrorRoundTrips() throws {
        let data = try #require(SharedSessionMirror.encodedPayload(
            serverURL: URL(string: "http://silo.lan:8080")!, userID: "profile-1", accessToken: "access",
            isEmby: false, backend: .silo, profileToken: "pin-proof", deviceID: "device-1"))
        let session = try #require(SharedSession.decode(data))
        #expect(session.backend == .silo)
        #expect(session.userID == "profile-1")
        #expect(session.accessToken == "access")
        #expect(session.profileToken == "pin-proof")
        #expect(session.deviceID == "device-1")

        // The access token and the profile proof, never the refresh token.
        let keys = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any]).keys
        #expect(Set(keys) == ["serverURL", "userID", "accessToken", "backend", "profileToken", "deviceID"])

        // A profile without a PIN writes no proof at all.
        let open = try #require(SharedSessionMirror.encodedPayload(
            serverURL: URL(string: "http://silo.lan:8080")!, userID: "profile-2", accessToken: "access",
            isEmby: false, backend: .silo, profileToken: nil, deviceID: "device-1"))
        let openKeys = try #require(JSONSerialization.jsonObject(with: open) as? [String: Any]).keys
        #expect(!openKeys.contains("profileToken"))
        #expect(SharedSession.decode(open)?.profileToken == nil)

        let member = ShelfParticipants.Member(serverID: "s", serverURL: "http://silo.lan:8080", userID: "p",
                                              accessToken: "t", backend: "silo", deviceID: "device-1")
        let participants = try JSONDecoder().decode(
            ShelfParticipants.self,
            from: JSONEncoder().encode(ShelfParticipants(activeUserID: "profile-1", secondaries: [member])))
        let sessions = ShelfSessions(active: session, participants: participants)
        #expect(sessions.secondaries.first?.deviceID == "device-1")
        #expect(sessions.secondaries.first?.backend == .silo)
    }

    /// What 1.1.1 wrote, key for key. The encoder's key order changes per process, so the bytes
    /// are compared sorted.
    @Test func jellyfinMirrorBytesUnchanged() throws {
        let url = URL(string: "http://jf.lan:8096")!
        let jellyfin = try #require(SharedSessionMirror.encodedPayload(
            serverURL: url, userID: "u1", accessToken: "tok", isEmby: false, backend: .jellyfin))
        #expect(try Self.sorted(jellyfin) == #"{"accessToken":"tok","serverURL":"http:\/\/jf.lan:8096","userID":"u1"}"#)

        let emby = try #require(SharedSessionMirror.encodedPayload(
            serverURL: url, userID: "u1", accessToken: "tok", isEmby: true, backend: .jellyfin))
        #expect(try Self.sorted(emby) == #"{"accessToken":"tok","isEmby":true,"serverURL":"http:\/\/jf.lan:8096","userID":"u1"}"#)

        let member = ShelfParticipants.Member(serverID: "s2", serverURL: "http://b.lan:8096", userID: "u2", accessToken: "tok2")
        #expect(try Self.sorted(JSONEncoder().encode(member))
                == #"{"accessToken":"tok2","serverID":"s2","serverURL":"http:\/\/b.lan:8096","userID":"u2"}"#)
    }

    private static func sorted(_ data: Data) throws -> String {
        let object = try JSONSerialization.jsonObject(with: data)
        return String(decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self)
    }

    // MARK: - Shelf client

    private static let base = URL(string: "http://silo.lan:8080")!

    private static func siloSession(profileToken: String?) -> SharedSession {
        SharedSession(baseURL: base, userID: "b38d3867-53c3-4bbc-aa29-1dba1f49be3f", accessToken: "access",
                      backend: .silo, profileToken: profileToken, deviceID: "device-1")
    }

    @Test func siloShelfSendsProfileHeaders() async throws {
        ShelfStub.reset { _ in (200, SiloPlaybackTests.fixture("home-sections")) }
        let api = SiloShelfAPI(session: Self.siloSession(profileToken: "pin-proof"), urlSession: ShelfStub.session)
        let resume = try await api.resume()
        let nextUp = try await api.nextUp()

        let sent = ShelfStub.requests
        // One read of the sections serves both rows.
        #expect(sent.count == 1)
        let request = try #require(sent.first)
        #expect(request.url?.path == "/api/v2/home/sections")
        #expect(request.url?.query == "image_size=medium")
        let headers = request.allHTTPHeaderFields ?? [:]
        #expect(headers["Authorization"] == "Bearer access")
        #expect(headers["X-Profile-Id"] == "b38d3867-53c3-4bbc-aa29-1dba1f49be3f")
        #expect(headers["X-Profile-Token"] == "pin-proof")
        #expect(headers["X-Silo-Device-Id"] == "device-1")
        #expect(headers["X-Silo-Device-Name"] == ClientDevice.name)
        #expect(headers["X-Silo-Device-Platform"] == "tvOS")

        let movie = try #require(resume.first)
        #expect(resume.count == 1)
        #expect(movie.id == "local-69a27fd6f32d551dee8cf9dc9e25")
        #expect(movie.type == .movie)
        #expect(movie.userData?.playbackPositionTicks == 400_000_000)
        #expect(movie.runTimeTicks == 900_000_000)
        #expect(movie.topShelfProgress.map { abs($0 - 40.0 / 90.0) < 0.001 } == true)
        #expect(movie.userData?.lastPlayedDate == "2026-11-30T07:47:53.000Z")

        let episode = try #require(nextUp.first)
        #expect(nextUp.count == 1)
        #expect(episode.id == "154053035490868387")
        #expect(episode.type == .episode)
        #expect(episode.seriesName == "Test Show")
        #expect(episode.parentIndexNumber == 1)
        #expect(episode.indexNumber == 2)

        // The poster is a link relative to the server, signed in its query.
        let link = try #require(movie.topShelfImageURL(baseURL: Self.base, token: "access", artwork: .still))
        #expect(link.host == "silo.lan")
        #expect(link.path.hasPrefix("/api/v2/artwork/local/movies/local-69a27fd6f32d551dee8cf9dc9e25/"))
        #expect(link.query?.contains("sig=") == true)
        #expect(link.query?.contains("access") == false)
    }

    @Test func siloShelfWithoutPINSendsNoProfileToken() async throws {
        ShelfStub.reset { _ in (200, SiloPlaybackTests.fixture("home-sections")) }
        _ = try await SiloShelfAPI(session: Self.siloSession(profileToken: nil), urlSession: ShelfStub.session).resume()
        let headers = ShelfStub.requests.first?.allHTTPHeaderFields ?? [:]
        #expect(headers["X-Profile-Token"] == nil)
        #expect(headers["Authorization"] == "Bearer access")
    }

    @Test func unauthorizedKeepsCachedRows() async throws {
        ShelfStub.reset { _ in (401, #"{"type":"https://siloserver.org/docs/api/v2/problems/invalid_token","status":401}"#) }
        let session = Self.siloSession(profileToken: nil)
        let cachedMovie = Self.item(id: "cached-movie")
        let cachedEpisode = Self.item(id: "cached-episode")
        let cache = TopShelfCache(serverURL: Self.base.absoluteString, userID: session.userID,
                                  resume: [cachedMovie], nextUp: [cachedEpisode])
        let feed = await TopShelfFeed.load(sessions: ShelfSessions(active: session), hidden: nil,
                                           cache: { cache },
                                           api: { SiloShelfAPI(session: $0, urlSession: ShelfStub.session) })
        #expect(ShelfStub.requests.count >= 1)
        #expect(feed.usedCache)
        #expect(feed.resume.map(\.id) == ["cached-movie"])
        #expect(feed.nextUp.map(\.id) == ["cached-episode"])
        #expect(!feed.resumeFetched && !feed.nextUpFetched)
    }

    /// The shelf picks its client by the mirror's backend.
    @Test func backendPicksTheClient() {
        #expect(ShelfAPIs.make(for: Self.siloSession(profileToken: nil)) is SiloShelfAPI)
        let jellyfin = SharedSession(baseURL: URL(string: "http://jf.lan:8096")!, userID: "u", accessToken: "t")
        #expect(ShelfAPIs.make(for: jellyfin) is JellyfinShelfAPI)
    }

    // MARK: - Artwork

    /// The home screen caches by URL and Silo re-signs the link every day or every 15 minutes, so
    /// the file is named by the picture's path and never by its signature.
    @Test func siloCellFileIsNamedByPathNotSignature() {
        let first = URL(string: "http://silo.lan:8080/api/v2/artwork/local/movies/m1/d4bf75dd/poster/w500.abc.webp?exp=1&sig=one")!
        let resigned = URL(string: "http://silo.lan:8080/api/v2/artwork/local/movies/m1/d4bf75dd/poster/w500.abc.webp?exp=2&sig=two")!
        let other = URL(string: "http://silo.lan:8080/api/v2/artwork/local/movies/m1/d4bf75dd/backdrop/w780.def.webp?exp=1&sig=one")!
        let name = { (url: URL) in ResumeBarFile.name(itemID: "m1", remote: url, fraction: 0.44, accent: 0xFF0000) }
        #expect(name(first) == name(resigned))
        #expect(name(first) != name(other))
        #expect(!name(first).contains("sig"))
        #expect(name(first).contains("-44-"))

        #expect(SiloShelfArtwork.fileName(itemID: "m1", remote: first) == SiloShelfArtwork.fileName(itemID: "m1", remote: resigned))
        #expect(SiloShelfArtwork.fileName(itemID: "m1", remote: first) != SiloShelfArtwork.fileName(itemID: "m1", remote: other))
    }

    /// The extension cannot composite, but it can keep the bytes: a cell the app has not rendered
    /// yet gets a local file instead of a signed link that may be dead by the time the home screen
    /// asks for it.
    @Test func extensionKeepsSiloArtworkAsLocalFile() async throws {
        let image = "fake image bytes"
        ShelfStub.reset { request in
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            return (200, image)
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("silo-shelf-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let remote = URL(string: "http://silo.lan:8080/api/v2/artwork/local/movies/m1/d4bf75dd/poster/w500.abc.webp?exp=1&sig=one")!
        let cell = ResumeBarArtwork.Cell(itemID: "m1", remote: remote, fraction: 0.5)

        let files = await SiloShelfArtwork.localize([cell], directory: directory, urlSession: ShelfStub.session)
        let file = try #require(files["m1"])
        #expect(file.isFileURL)
        #expect(try Data(contentsOf: file) == Data(image.utf8))

        // A re-signed link finds the file it already has and asks nobody.
        ShelfStub.reset { _ in (500, "") }
        let resigned = ResumeBarArtwork.Cell(itemID: "m1", remote: URL(string: remote.absoluteString.replacingOccurrences(of: "sig=one", with: "sig=two"))!,
                                             fraction: 0.6)
        let again = await SiloShelfArtwork.localize([resigned], directory: directory, urlSession: ShelfStub.session)
        #expect(again["m1"] == file)
        #expect(ShelfStub.requests.isEmpty)
    }

    private static func item(id: String) -> TopShelfItem {
        TopShelfItem(id: id, name: id, type: .movie, seriesName: nil, seriesId: nil, parentIndexNumber: nil,
                     indexNumber: nil, imageTags: nil, backdropImageTags: nil, parentBackdropImageTags: nil,
                     parentThumbImageTag: nil, parentThumbItemId: nil, runTimeTicks: nil, userData: nil,
                     providerIds: nil)
    }
}

/// Answers every request of `session` from one handler and records what was sent.
nonisolated final class ShelfStub: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) -> (Int, String)

    private static let lock = NSLock()
    nonisolated(unsafe) private static var handler: Handler = { _ in (404, "") }
    nonisolated(unsafe) private static var sent: [URLRequest] = []

    static func reset(_ handler: @escaping Handler) {
        lock.withLock {
            self.handler = handler
            sent = []
        }
    }

    static var requests: [URLRequest] { lock.withLock { sent } }

    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ShelfStub.self]
        return URLSession(configuration: configuration)
    }()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let handler = Self.lock.withLock {
            Self.sent.append(request)
            return Self.handler
        }
        let (status, body) = handler(request)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
