import Foundation
import Testing
@testable import Sodalite

/// The guided move off Silo's Jellyfin compatibility layer (spec 5.8). Ids and answers are the ones
/// the local Silo gave on 2026-11-30: compat id `b2d9e6c9-...` on 8096, which `/api/v1/health` on
/// 8080 repeats, and the native id `10ccca5f-...` from `/api/v2/system/identity`.
@Suite("Silo compat move", .serialized)
@MainActor
struct SiloCompatMoveTests {
    nonisolated static let compatID = "b2d9e6c9-1237-5add-a687-5dae547ece33"
    nonisolated static let nativeID = "10ccca5f-ccb4-4f5c-9120-4f4a4eb983ee"

    nonisolated struct Sent: Sendable {
        let url: URL
        let headers: [String: String]
    }

    /// Answers by host, port and path; an unknown address refuses the connection like a closed port.
    nonisolated final class ScriptedHTTP: HTTPClientProtocol, @unchecked Sendable {
        private let lock = NSLock()
        private var _sent: [Sent] = []
        private let routes: [String: (Int, String)]

        init(_ routes: [String: (Int, String)]) { self.routes = routes }

        var sent: [Sent] { lock.withLock { _sent } }

        func requestData(baseURL: URL, endpoint: APIEndpoint, headers: [String: String]) async throws -> (Data, HTTPURLResponse) {
            let url = baseURL.appendingPathComponent(endpoint.path)
            lock.withLock { _sent.append(Sent(url: url, headers: headers)) }
            let port = url.port ?? (url.scheme == "https" ? 443 : 80)
            let key = "\(url.host() ?? ""):\(port)\(url.path())"
            guard let (status, body) = routes[key] else { throw URLError(.cannotConnectToHost) }
            guard (200..<300).contains(status) else { throw APIError.httpError(statusCode: status, data: Data(body.utf8)) }
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
            return (Data(body.utf8), response)
        }

        func request<T: Decodable>(baseURL: URL, endpoint: APIEndpoint, headers: [String: String], responseType: T.Type) async throws -> T {
            fatalError("the move probes through requestData")
        }

        func request(baseURL: URL, endpoint: APIEndpoint, headers: [String: String]) async throws {
            fatalError("the move probes through requestData")
        }
    }

    nonisolated static func fixture(_ name: String) -> String {
        String(decoding: try! SiloItemMappingTests.data(name), as: UTF8.self)
    }

    nonisolated static let systemInfo = (200, #"{"server_version":"f87aae6a","api_major":2,"contract_digest":"d"}"#)

    private static func compatRecord(host: String = "10.0.0.5") -> JellyfinServer {
        JellyfinServer(id: compatID, name: "Silo", url: URL(string: "http://\(host):8096")!, version: "12.1.0")
    }

    /// The compat listener on 8096 and the native API on 8080 of one host, as the local Silo runs.
    private static func compatHost(_ host: String = "10.0.0.5", health: String? = nil,
                                   identity: (Int, String)? = nil) -> [String: (Int, String)] {
        [
            "\(host):8096/Branding/Configuration": (200, fixture("compat-branding")),
            "\(host):8080/api/v1/health": (200, health ?? fixture("native-health")),
            "\(host):8080/api/v2/system/info": systemInfo,
            "\(host):8080/api/v2/system/identity": identity ?? (200, fixture("system-identity")),
            "\(host):8080/api/v2/theme/branding": (200, fixture("branding")),
        ]
    }

    // MARK: Detection

    private static func probe(_ http: ScriptedHTTP, adverts: [URL] = [], asked: AdvertLatch? = nil) -> SiloCompatMove {
        SiloCompatMove(http: http, adverts: { asked?.mark(); return adverts })
    }

    nonisolated final class AdvertLatch: @unchecked Sendable {
        private let lock = NSLock()
        private var _asked = false
        var asked: Bool { lock.withLock { _asked } }
        func mark() { lock.withLock { _asked = true } }
    }

    private static let home = URL(string: "http://10.0.0.5:8096")!

    @Test func disclaimerDetectsCompatLayer() async throws {
        #expect(SiloCompatMove.isCompatLayer(branding: Data(Self.fixture("compat-branding").utf8)))
        // Jellyfin 12.2 on Vincent's test server, an empty disclaimer.
        #expect(!SiloCompatMove.isCompatLayer(branding: Data(Self.fixture("jellyfin-branding").utf8)))
        #expect(!SiloCompatMove.isCompatLayer(branding: Data(#"{"LoginDisclaimer":"Welcome to Silo night"}"#.utf8)))
        #expect(!SiloCompatMove.isCompatLayer(branding: Data("<html>".utf8)))

        // A real Jellyfin is answered once and never asked about health or identity.
        let jellyfin = ScriptedHTTP(["10.0.0.9:8096/Branding/Configuration": (200, Self.fixture("jellyfin-branding"))])
        let base = URL(string: "http://10.0.0.9:8096")!
        let record = JellyfinServer(id: "b7a237986e8d45b885ed28c657ae44cd", name: "jf", url: base)
        let verdict = await Self.probe(jellyfin).verdict(for: record, provedBase: base, onProvedHomeNetwork: true)
        #expect(verdict == .notCompat)
        #expect(jellyfin.sent.map(\.url.path) == ["/Branding/Configuration"])

        // No answer is no verdict: a Jellyfin that is down must not be cached as anything.
        let silent = ScriptedHTTP([:])
        #expect(await Self.probe(silent).verdict(for: record, provedBase: base, onProvedHomeNetwork: true) == nil)
    }

    @Test func unprovedCompatAddressIsNeverProbed() async throws {
        let http = ScriptedHTTP(Self.compatHost())
        let state = AppState()
        let container = DependencyContainer(keychainService: InMemoryKeychain(), defaults: scratch("unproved"))
        container.appState = state
        let record = Self.compatRecord()
        try container.addServer(record)
        container.siloCompatProbe = Self.probe(http)
        // The record's LAN address has not answered as this server (another Wi-Fi, a stranger there).
        container.siloCompatProvedBaseOverride = { _ in nil }
        await container.checkSiloCompatServers()
        #expect(http.sent.isEmpty)
        #expect(state.siloCompatVerdicts[record.id] == nil)

        // Once the route pass proved it, the same check runs.
        container.siloCompatProvedBaseOverride = { _ in Self.home }
        container.siloCompatOnHomeNetworkOverride = true
        await container.checkSiloCompatServers()
        guard case .move(let plan)? = state.siloCompatVerdicts[record.id] else {
            Issue.record("no plan"); return
        }
        #expect(plan.nativeServerID == Self.nativeID)
    }

    @Test func nativeCandidateNeedsHealthIDMatch() async throws {
        // Another Silo answers on the same host's 8080: its health names a different compat id.
        var routes = Self.compatHost(health: #"{"status":"ok","server_name":"Other","server_id":"00000000-1111-2222-3333-444444444444"}"#)
        let http1 = ScriptedHTTP(routes)
        #expect(await Self.probe(http1).verdict(for: Self.compatRecord(), provedBase: Self.home, onProvedHomeNetwork: true)
                == .nativeUnreachable)
        #expect(!http1.sent.contains { $0.url.path().hasSuffix("system/identity") })

        // The right one is found through mDNS on another address of the proved home network.
        for (key, value) in Self.compatHost("10.0.0.7") where key.contains(":8080") { routes[key] = value }
        let http2 = ScriptedHTTP(routes)
        let plan = await Self.probe(http2, adverts: [URL(string: "http://10.0.0.7:8080")!])
            .plan(for: Self.compatRecord(), provedBase: Self.home, onProvedHomeNetwork: true)
        #expect(plan?.nativeURL == URL(string: "http://10.0.0.7:8080"))
        #expect(plan?.internalURL == URL(string: "http://10.0.0.7:8080"))
        #expect(plan?.nativeServerID == Self.nativeID)

        // Jellyfin writes its id without dashes; the comparison does not care.
        #expect(SiloCompatMove.sameCompatID("B2D9E6C912375ADDA6877F1A375992DD", "b2d9e6c9-1237-5add-a687-7f1a375992dd"))
    }

    @Test func foreignNetworkMDNSCandidateIsIgnored() async throws {
        var routes = ["10.0.0.5:8096/Branding/Configuration": (200, Self.fixture("compat-branding"))]
        for (key, value) in Self.compatHost("10.0.0.7") where key.contains(":8080") { routes[key] = value }
        let http = ScriptedHTTP(routes)
        let latch = AdvertLatch()
        // Proved through the record's public address, so this is not the record's home network.
        let verdict = await Self.probe(http, adverts: [URL(string: "http://10.0.0.7:8080")!], asked: latch)
            .verdict(for: Self.compatRecord(), provedBase: Self.home, onProvedHomeNetwork: false)
        #expect(verdict == .nativeUnreachable)
        #expect(!latch.asked)
        #expect(!http.sent.contains { $0.url.host() == "10.0.0.7" })
    }

    @Test func identityConfirmedBeforeCredentials() async throws {
        let http = ScriptedHTTP(Self.compatHost())
        let plan = try #require(await Self.probe(http).plan(for: Self.compatRecord(), provedBase: Self.home,
                                                            onProvedHomeNetwork: true))

        // The id a Silo record is stored under comes from system/identity, never from health.
        #expect(plan.nativeServerID == Self.nativeID)
        #expect(plan.nativeURL == URL(string: "http://10.0.0.5:8080"))
        #expect(plan.name == "Silo")
        #expect(plan.signInHost == "10.0.0.5:8080")
        let paths = http.sent.map { $0.url.path() }
        let health = try #require(paths.firstIndex(of: "/api/v1/health"))
        let identity = try #require(paths.firstIndex(of: "/api/v2/system/identity"))
        #expect(health < identity)
        // Every probe is anonymous.
        let credentialHeaders = ["authorization", "x-emby-token", "x-emby-authorization", "x-profile-id", "x-profile-token"]
        for sent in http.sent {
            #expect(!sent.headers.keys.contains { credentialHeaders.contains($0.lowercased()) }, "\(sent.url)")
            #expect(!(sent.url.query() ?? "").lowercased().contains("api_key"))
        }

        // Health matches but the identity route does not answer: no plan, so no sign-in is offered.
        let silentIdentity = ScriptedHTTP(Self.compatHost(identity: (503, "{}")))
        #expect(await Self.probe(silentIdentity).plan(for: Self.compatRecord(), provedBase: Self.home,
                                                      onProvedHomeNetwork: true) == nil)

        // The sign-in record the banner opens carries the identity id and the Silo backend, so the
        // route gate proves that id before the password goes anywhere.
        let record = plan.nativeRecord(replacing: Self.compatRecord())
        #expect(record.id == Self.nativeID)
        #expect(record.backend == .silo)
        #expect(record.url == plan.nativeURL)
    }

    // MARK: URL slots

    private static let twoSlotRecord = JellyfinServer(
        id: compatID, name: "Silo", internalURL: URL(string: "http://10.0.0.5:8096")!,
        externalURL: URL(string: "https://media.example.com")!, version: "12.1.0")

    /// A reverse proxy that serves the compat layer and Silo's own API under one https origin.
    private static func publicOrigin() -> [String: (Int, String)] {
        [
            "media.example.com:443/Branding/Configuration": (200, fixture("compat-branding")),
            "media.example.com:443/api/v1/health": (200, fixture("native-health")),
            "media.example.com:443/api/v2/system/info": systemInfo,
            "media.example.com:443/api/v2/system/identity": (200, fixture("system-identity")),
            "media.example.com:443/api/v2/theme/branding": (200, fixture("branding")),
        ]
    }

    @Test func homeOnlyKeepsTheHomeSlot() async throws {
        // Proved at home; the public origin does not serve the native API.
        let http = ScriptedHTTP(Self.compatHost())
        let plan = try #require(await Self.probe(http).plan(for: Self.twoSlotRecord, provedBase: Self.home,
                                                            onProvedHomeNetwork: true))
        #expect(plan.internalURL == URL(string: "http://10.0.0.5:8080"))
        #expect(plan.externalURL == nil)
        #expect(plan.droppedSlot == .external)
        // Never plain http on the public host.
        #expect(!http.sent.contains { $0.url.host() == "media.example.com" && $0.url.scheme == "http" })
        let record = plan.nativeRecord(replacing: Self.twoSlotRecord)
        #expect(record.internalURL == URL(string: "http://10.0.0.5:8080"))
        #expect(record.externalURL == nil)
    }

    @Test func awayOnlyKeepsTheAwaySlotOverHTTPS() async throws {
        // Proved through the public origin; the LAN address does not answer from here.
        let http = ScriptedHTTP(Self.publicOrigin())
        let plan = try #require(await Self.probe(http).plan(
            for: Self.twoSlotRecord, provedBase: URL(string: "https://media.example.com")!, onProvedHomeNetwork: false))
        #expect(plan.externalURL == URL(string: "https://media.example.com"))
        #expect(plan.internalURL == nil)
        #expect(plan.droppedSlot == .internal)
        #expect(plan.signInHost == "media.example.com")
        #expect(!http.sent.contains { $0.url.host() == "media.example.com" && $0.url.scheme == "http" })
    }

    @Test func bothSlotsConfirmSeparately() async throws {
        var routes = Self.compatHost()
        for (key, value) in Self.publicOrigin() { routes[key] = value }
        let http = ScriptedHTTP(routes)
        let plan = try #require(await Self.probe(http).plan(for: Self.twoSlotRecord, provedBase: Self.home,
                                                            onProvedHomeNetwork: true))
        #expect(plan.internalURL == URL(string: "http://10.0.0.5:8080"))
        #expect(plan.externalURL == URL(string: "https://media.example.com"))
        #expect(plan.droppedSlot == nil)
        let record = plan.nativeRecord(replacing: Self.twoSlotRecord)
        #expect(record.internalURL == plan.internalURL && record.externalURL == plan.externalURL)

        // An away slot that answers as another Silo is dropped, not kept.
        var other = routes
        other["media.example.com:443/api/v2/system/identity"] = (200, #"{"server_id":"99999999-0000-0000-0000-000000000000"}"#)
        let mixed = try #require(await Self.probe(ScriptedHTTP(other)).plan(
            for: Self.twoSlotRecord, provedBase: Self.home, onProvedHomeNetwork: true))
        #expect(mixed.externalURL == nil)
        #expect(mixed.droppedSlot == .external)
    }

    @Test func unreachableNativeKeepsOldRecord() async throws {
        // The compat listener answers, the native port does not, and mDNS finds nothing.
        let http = ScriptedHTTP(["10.0.0.5:8096/Branding/Configuration": (200, Self.fixture("compat-branding"))])
        let probe = Self.probe(http)
        #expect(await probe.verdict(for: Self.compatRecord(), provedBase: Self.home, onProvedHomeNetwork: true)
                == .nativeUnreachable)

        let state = AppState()
        let defaults = scratch("unreachable")
        let container = DependencyContainer(keychainService: InMemoryKeychain(), defaults: defaults)
        container.appState = state
        let record = Self.compatRecord()
        try container.addServer(record)
        container.siloCompatProbe = probe
        container.siloCompatProvedBaseOverride = { _ in Self.home }
        container.siloCompatOnHomeNetworkOverride = true
        await container.checkSiloCompatServers()

        #expect(container.listKnownServers() == [record])
        #expect(container.listKnownServers().first?.backend == .jellyfin)
        #expect(state.siloCompatVerdicts[record.id] == .nativeUnreachable)

        // "Until it can": a later foreground asks again, and the port answering now offers the move.
        let asked = http.sent.count
        container.siloCompatRecheckInterval = .zero
        container.siloCompatProbe = Self.probe(ScriptedHTTP(Self.compatHost()))
        await container.checkSiloCompatServers()
        guard case .move? = state.siloCompatVerdicts[record.id] else { Issue.record("not re-asked"); return }
        #expect(asked > 0)
        // A found move is not asked again in this launch.
        let quiet = ScriptedHTTP(Self.compatHost())
        container.siloCompatProbe = Self.probe(quiet)
        await container.checkSiloCompatServers()
        #expect(quiet.sent.isEmpty)

        // The simulator may run in any language; the wording is pinned on the English catalog entry.
        let english = try #require(Bundle.main.path(forResource: "en", ofType: "lproj").flatMap(Bundle.init(path:)))
        func en(_ key: String) -> String { english.localizedString(forKey: key, value: nil, table: nil) }
        #expect(en("silo.move.unreachable")
                == "Silo's own port did not answer, so Sodalite keeps using the compatibility layer for now")
        #expect(en("silo.move.banner") == "This server now speaks Silo natively at %@. Sign in once to move.")
        #expect(SiloMoveBanner.message(for: .nativeUnreachable) == String(localized: "silo.move.unreachable"))
        let plan = SiloMovePlan(nativeURL: URL(string: "http://h:8080")!, nativeServerID: "n", name: "Silo", version: "")
        #expect(SiloMoveBanner.message(for: .move(plan))
                == String(format: String(localized: "silo.move.banner"), "h:8080"))
        #expect(container.pendingSiloMove == nil)
    }

    // MARK: Carry-over

    private func scratch(_ name: String) -> UserDefaults {
        let suite = "siloCompatMove.\(name)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    @Test func settingsCarryToNewProfileKey() throws {
        let defaults = scratch("carry")
        let compatServer = "compat-\(UUID().uuidString)"
        let nativeServer = "native-\(UUID().uuidString)"
        let old = ProfileKey(serverID: compatServer, userID: "0559a3e028565510b1c60ee1147187eb")
        let new = ProfileKey(serverID: nativeServer, userID: "b38d3867-53c3-4bbc-aa29-1dba1f49be3f")
        let registry = ProfileSettingsRegistry(defaults: defaults)
        var edits: [(ProfileKey, ProfileRecordKind)] = []
        registry.onLocalEdit = { edits.append(($0, $1)) }

        let oldSettings = registry.settings(for: old)
        oldSettings.playback.subtitleFontSize = .xlarge
        oldSettings.appearance.largeCards = true
        // A Latest row and a sort on the compat layer's library 1, which Silo natively calls "1".
        let compatMovies = "01000000-0000-0000-0000-000000000001"
        var section = HomeRowConfig(type: .serverSection, isEnabled: true, sortOrder: 3)
        section.serverSectionID = "s1"
        section.serverSectionOwner = compatServer
        let rows = [HomeRowConfig(type: .libraryLatest, isEnabled: true, sortOrder: 0, libraryID: compatMovies,
                                  libraryName: "Movies", collectionType: "movies"),
                    // A row whose id is not a compat library id has nothing to point at natively.
                    HomeRowConfig(type: .libraryLatest, isEnabled: true, sortOrder: 1, libraryID: "0f0f0f0f-aaaa-bbbb-cccc-000000000001",
                                  libraryName: "Collections", collectionType: "boxsets"),
                    HomeRowConfig(type: .genres, isEnabled: true, sortOrder: 2),
                    section]
        HomeRowConfig.setRawConfigData(try JSONEncoder().encode(rows), scope: old.storageScope)
        LibrarySortStore.applySorts(["library-\(compatMovies)": "dateAdded.descending",
                                     "library-0f0f0f0f-aaaa-bbbb-cccc-000000000001": "title.ascending",
                                     "genre-Drama": "rating.descending"], scope: old.storageScope)
        // A provisional copy the native profile got from somewhere else is overwritten.
        _ = registry.settings(for: new)
        edits.removeAll()

        registry.carrySettings(from: old, to: new, libraryID: SiloCompatMove.nativeLibraryID(fromCompat:))

        let carried = registry.settings(for: new)
        #expect(carried.playback.subtitleFontSize == .xlarge)
        #expect(carried.appearance.largeCards)
        let carriedRows = try JSONDecoder().decode([HomeRowConfig].self,
                                                   from: try #require(HomeRowConfig.rawConfigData(scope: new.storageScope)))
        // The mapped library row and the id-free genres row carry; the dead ones are dropped.
        #expect(carriedRows.map(\.type) == [.libraryLatest, .genres])
        #expect(carriedRows.first?.libraryID == "1")
        let sorts = LibrarySortStore.allSorts(scope: new.storageScope)
        #expect(sorts["library-1"] == "dateAdded.descending")
        #expect(sorts["genre-Drama"] == "rating.descending")
        #expect(!sorts.keys.contains { $0.contains("0f0f0f0f") })
        // Real settings of that person from now on: they upload, and are no longer a copy.
        #expect(ProfileRecordKind.allCases.allSatisfy { !registry.isProvisional(new, $0) })
        #expect(Set(edits.filter { $0.0 == new }.map(\.1)) == Set(ProfileRecordKind.allCases))
        #expect(SiloCompatMove.nativeLibraryID(fromCompat: "01000000-0000-0000-0000-00000000000c") == "12")
        #expect(SiloCompatMove.nativeLibraryID(fromCompat: "Movies") == nil)

        // Values the native profile already has of its own (another device moved first) stay.
        let other = ProfileKey(serverID: nativeServer, userID: "2d4225f1-5748-4aa2-bfa4-db83f74bb97d")
        registry.settings(for: other).playback.subtitleFontSize = .small
        registry.carrySettings(from: old, to: other, libraryID: SiloCompatMove.nativeLibraryID(fromCompat:))
        #expect(registry.settings(for: other).playback.subtitleFontSize == .small)
    }

    @Test func compatNamesMatchNativeProfiles() {
        let profiles = [SiloCompatMove.NativeProfile(id: "a", name: "Alex", hasPIN: false),
                        SiloCompatMove.NativeProfile(id: "k", name: "Kids", hasPIN: true)]
        #expect(SiloCompatMove.matchProfile(compatName: "sodalite-test#Kids", among: profiles) == "k")
        #expect(SiloCompatMove.matchProfile(compatName: "sodalite-test#kids", among: profiles) == "k")
        // Only a name counts. A bare account name with no namesake matches nothing, even when one
        // profile is the only one without a PIN: in a household that is usually Kids.
        #expect(SiloCompatMove.matchProfile(compatName: "sodalite-test", among: profiles) == nil)
        #expect(SiloCompatMove.matchProfile(compatName: "alex", among: profiles) == "a")
        #expect(SiloCompatMove.matchProfile(compatName: "acct#Nobody", among: profiles) == nil)
    }

    @Test func movedRecordReplacesTheCompatOne() throws {
        let state = AppState()
        let container = DependencyContainer(keychainService: InMemoryKeychain(), defaults: scratch("record"))
        container.appState = state
        let compat = Self.compatRecord()
        try container.addServer(compat)
        try container.saveSession(server: compat,
                                  user: UserProfile(id: "0559a3e028565510b1c60ee1147187eb", name: "sodalite-test",
                                                    serverID: compat.id, hasPassword: true, avatar: nil, permissions: nil),
                                  token: "compat-token")
        let plan = SiloMovePlan(nativeURL: URL(string: "http://10.0.0.5:8080")!, nativeServerID: Self.nativeID,
                                name: "Silo", version: "f87aae6a")
        let native = container.beginSiloMove(from: compat, plan: plan)
        #expect(container.pendingSiloMove != nil)

        // The account sign-in lands; the person enters the profile that is theirs.
        try container.addServer(native)
        let entry = RememberedUser(id: "b38d3867-53c3-4bbc-aa29-1dba1f49be3f", serverID: native.id, name: "Alex",
                                   imageTag: nil, token: "native-token", accountID: "acct")
        try container.rememberUser(entry)
        try container.switchToUser(entry, server: native)

        let servers = container.listKnownServers()
        #expect(servers.map(\.id) == [Self.nativeID])
        #expect(servers.first?.backend == .silo)
        #expect(container.pendingSiloMove == nil)
        // Device-local: the compat record is not deleted in iCloud, so another device keeps using it
        // until it moves, and this one ignores it from now on.
        #expect(container.authPreferences.forgottenServers[compat.id] == nil)
        #expect(container.siloCompatStore.movedServerIDs[compat.id] == Self.nativeID)
        let payload = ServerSyncPayload(updatedAt: .now, server: compat, rememberedUsers: [], seerrSessions: [])
        container.applyServerPayload(payload)
        #expect(container.listKnownServers().map(\.id) == [Self.nativeID])

        // The record that uploads names the backend; a Jellyfin one still does not.
        let siloJSON = String(decoding: try JSONEncoder().encode(servers[0]), as: UTF8.self)
        #expect(siloJSON.contains(#""backend":"silo""#))
        let jellyfinJSON = String(decoding: try JSONEncoder().encode(compat), as: UTF8.self)
        #expect(!jellyfinJSON.contains("backend"))
    }

    @Test func compatDownloadsMoveAndStopSyncing() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("SCM-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = DownloadStore(paths: DownloadPaths(root: root))
        let old = ProfileKey(serverID: Self.compatID, userID: "0559a3e028565510b1c60ee1147187eb")
        let new = ProfileKey(serverID: Self.nativeID, userID: "b38d3867-53c3-4bbc-aa29-1dba1f49be3f")
        store.activate(old)
        for (id, state) in [("done", DownloadState.complete), ("half", .queued)] {
            let item = try JSONDecoder().decode(JellyfinItemDTO.self, from: Data(#"{"Id":"\#(id)","Name":"x","Type":"Movie"}"#.utf8)).toMediaItem()
            let src = try JSONDecoder().decode(JellyfinMediaSourceDTO.self, from: Data(#"{"Id":"s"}"#.utf8)).toMediaVersion()
            try store.create(DownloadManifest(itemID: id, seriesID: nil, seasonID: nil, quality: .original, route: .original,
                                              mediaSourceID: "s", audioStreamIndex: nil, playSessionID: nil, state: state,
                                              createdAt: Date()),
                             snapshot: DownloadSnapshot(item: item, series: nil, season: nil, source: src))
        }

        let result = store.adoptCompatDownloads(from: old, to: new)
        #expect(result.unfinished == ["half"])
        store.activate(new)
        let moved = try #require(store.item("done"))
        // Still the compat server's item: progress has nowhere to go, so the sync skips it.
        #expect(moved.manifest.originServerID == Self.compatID)
        #expect(moved.manifest.originUserID == old.userID)
        #expect(moved.manifest.compatMoveNotice == true)
        #expect(store.item("half") == nil)

        // The row says it once.
        store.acknowledgeCompatMoveNotice(itemID: "done")
        store.activate(new)
        #expect(store.item("done")?.manifest.compatMoveNotice == nil)
    }

    private func download(_ id: String, in store: DownloadStore, profile: ProfileKey) throws {
        let item = try JSONDecoder().decode(JellyfinItemDTO.self, from: Data(#"{"Id":"\#(id)","Name":"x","Type":"Movie"}"#.utf8)).toMediaItem()
        let src = try JSONDecoder().decode(JellyfinMediaSourceDTO.self, from: Data(#"{"Id":"s"}"#.utf8)).toMediaVersion()
        try store.create(DownloadManifest(itemID: id, seriesID: nil, seasonID: nil, quality: .original, route: .original,
                                          mediaSourceID: "s", audioStreamIndex: nil, playSessionID: nil, state: .complete,
                                          createdAt: Date()),
                         snapshot: DownloadSnapshot(item: item, series: nil, season: nil, source: src), profile: profile)
    }

    private struct MoveFixture {
        let container: DependencyContainer
        let compatID: String
        let nativeID: String
        let native: JellyfinServer
    }

    /// A compat record signed in as `compatUser`, with `others` remembered too, a download per
    /// compat profile, and a move armed towards a native server holding `natives`.
    private func armedMove(_ name: String, state: AppState, compatUser: (id: String, name: String),
                           others: [(id: String, name: String)],
                           natives: [(user: RememberedUser, isChild: Bool)],
                           accountName: String? = nil, primary: String? = nil) throws -> MoveFixture {
        let container = DependencyContainer(keychainService: InMemoryKeychain(), defaults: scratch(name))
        container.appState = state
        let compatID = "compat-\(UUID().uuidString)", nativeID = "native-\(UUID().uuidString)"
        let compat = JellyfinServer(id: compatID, name: "Silo", url: URL(string: "http://10.0.0.5:8096")!)
        try container.addServer(compat)
        for other in others {
            try container.rememberUser(RememberedUser(id: other.id, serverID: compatID, name: other.name, imageTag: nil, token: "c"))
        }
        try container.saveSession(server: compat,
                                  user: UserProfile(id: compatUser.id, name: compatUser.name, serverID: compatID,
                                                    hasPassword: true, avatar: nil, permissions: nil),
                                  token: "compat-token")
        for user in [compatUser] + others {
            let key = ProfileKey(serverID: compatID, userID: user.id)
            container.profileSettings.settings(for: key).playback.subtitleFontSize = .xlarge
            try download("\(user.id)-film", in: container.downloadStore, profile: key)
        }
        let plan = SiloMovePlan(nativeURL: URL(string: "http://10.0.0.5:8080")!, nativeServerID: nativeID, name: "Silo", version: "")
        let native = container.beginSiloMove(from: compat, plan: plan)
        // What the native account sign-in hands over: every profile, child flag included.
        let profiles = natives.map { entry in
            var permissions = ProfilePermissions(isAdministrator: false, canDeleteContent: false, canManageLiveTv: false,
                                                 canTranscodeVideo: true, canTranscodeAudio: true, blockedTags: [],
                                                 allowedTags: [], blocksUnrated: [])
            permissions.isChild = entry.isChild
            permissions.isPrimary = entry.user.id == primary
            return UserProfile(id: entry.user.id, name: entry.user.name, serverID: nativeID,
                               hasPassword: entry.user.pinLocked, avatar: nil, permissions: permissions)
        }
        container.noteSiloMoveProfiles(profiles, accountName: accountName, serverID: nativeID)
        try container.addServer(native)
        for entry in natives {
            try container.rememberUser(RememberedUser(id: entry.user.id, serverID: nativeID, name: entry.user.name, imageTag: nil,
                                                      token: "t", accountID: "a", pinLocked: entry.user.pinLocked))
        }
        return MoveFixture(container: container, compatID: compatID, nativeID: nativeID, native: native)
    }

    private func cleanUp(_ fixture: MoveFixture) {
        try? fixture.container.downloadStore.deleteServer(serverID: fixture.compatID)
        try? fixture.container.downloadStore.deleteServer(serverID: fixture.nativeID)
    }

    private func native(_ id: String, _ name: String, pin: Bool = false) -> RememberedUser {
        RememberedUser(id: id, serverID: "", name: name, imageTag: nil, token: "t", accountID: "a", pinLocked: pin ? true : nil)
    }

    /// Dad was this device's compat profile, but a child taps Kids first in the native picker. Dad's
    /// settings and downloads go to Dad, Kids gets nothing of his, and Guest, with no native profile
    /// of that name, keeps its settings behind.
    @Test func profilesMatchByNameNotByWhoIsEnteredFirst() throws {
        let state = AppState()
        let f = try armedMove("names", state: state, compatUser: ("dad-c", "family#Dad"), others: [("guest-c", "family#Guest")],
                              natives: [(native("dad-n", "Dad"), false), (native("kids-n", "Kids"), true)])
        defer { cleanUp(f) }
        let kids = f.container.listRememberedUsers(serverID: f.nativeID).first { $0.id == "kids-n" }!
        try f.container.switchToUser(kids, server: f.native)

        let dadNew = ProfileKey(serverID: f.nativeID, userID: "dad-n")
        let kidsNew = ProfileKey(serverID: f.nativeID, userID: "kids-n")
        #expect(f.container.profileSettings.settings(for: dadNew).playback.subtitleFontSize == .xlarge)
        #expect(!f.container.profileSettings.hasValues(kidsNew)
                || f.container.profileSettings.settings(for: kidsNew).playback.subtitleFontSize != .xlarge)
        f.container.downloadStore.activate(kidsNew)
        #expect(f.container.downloadStore.items.isEmpty)
        f.container.downloadStore.activate(dadNew)
        #expect(f.container.downloadStore.item("dad-c-film")?.manifest.originServerID == f.compatID)
        #expect(f.container.downloadStore.item("guest-c-film") == nil)
    }

    /// A bare account name has no namesake among a PIN-protected parent and an open Kids profile.
    /// Nothing goes to Kids: not the settings, not the downloads.
    @Test func noNameMeansNothingForTheOpenProfile() throws {
        let state = AppState()
        let f = try armedMove("bare", state: state, compatUser: ("acct-c", "family"), others: [],
                              natives: [(native("parent-n", "Parent", pin: true), false), (native("kids-n", "Kids"), false)])
        defer { cleanUp(f) }
        let kids = f.container.listRememberedUsers(serverID: f.nativeID).first { $0.id == "kids-n" }!
        let parent = f.container.listRememberedUsers(serverID: f.nativeID).first { $0.id == "parent-n" }!
        // Entering Parent finishes the move; Kids is only looked at.
        try f.container.switchToUser(parent, server: f.native)
        let kidsNew = ProfileKey(serverID: f.nativeID, userID: kids.id)
        #expect(!f.container.profileSettings.hasValues(kidsNew)
                || f.container.profileSettings.settings(for: kidsNew).playback.subtitleFontSize != .xlarge)
        f.container.downloadStore.activate(kidsNew)
        #expect(f.container.downloadStore.items.isEmpty)
    }

    /// The compat layer signs in as the Silo account, so most compat profiles are named like the
    /// account. That name stands for the account's primary profile.
    @Test func accountNameCarriesToThePrimaryProfile() throws {
        let state = AppState()
        let f = try armedMove("primary", state: state, compatUser: ("acct-c", "Sodalite-Test"), others: [],
                              natives: [(native("alex-n", "Alex"), false), (native("kids-n", "Kids"), false)],
                              accountName: "sodalite-test", primary: "alex-n")
        defer { cleanUp(f) }
        let kids = f.container.listRememberedUsers(serverID: f.nativeID).first { $0.id == "kids-n" }!
        // Kids finishes the move; the account's settings and downloads still go to the primary.
        try f.container.switchToUser(kids, server: f.native)
        let alex = ProfileKey(serverID: f.nativeID, userID: "alex-n")
        #expect(f.container.profileSettings.settings(for: alex).playback.subtitleFontSize == .xlarge)
        f.container.downloadStore.activate(alex)
        #expect(f.container.downloadStore.item("acct-c-film") != nil)
        f.container.downloadStore.activate(ProfileKey(serverID: f.nativeID, userID: "kids-n"))
        #expect(f.container.downloadStore.items.isEmpty)
    }

    /// A primary profile that is a child's gets nothing through the account name.
    @Test func accountNameCarriesNothingToAChildPrimary() throws {
        let state = AppState()
        let f = try armedMove("childPrimary", state: state, compatUser: ("acct-c", "sodalite-test"), others: [],
                              natives: [(native("kid-n", "Kid"), true), (native("parent-n", "Parent", pin: true), false)],
                              accountName: "sodalite-test", primary: "kid-n")
        defer { cleanUp(f) }
        let parent = f.container.listRememberedUsers(serverID: f.nativeID).first { $0.id == "parent-n" }!
        try f.container.switchToUser(parent, server: f.native)
        let kid = ProfileKey(serverID: f.nativeID, userID: "kid-n")
        #expect(!f.container.profileSettings.hasValues(kid)
                || f.container.profileSettings.settings(for: kid).playback.subtitleFontSize != .xlarge)
        f.container.downloadStore.activate(kid)
        #expect(f.container.downloadStore.items.isEmpty)
        #expect(SiloCompatMove.target(compatName: "sodalite-test", among: [], accountName: "sodalite-test",
                                      primaryID: "kid-n", restricted: ["kid-n"]) == nil)
    }

    /// A native profile named exactly like the account wins over the primary.
    @Test func aRealNameMatchWinsOverThePrimary() {
        let natives = [SiloCompatMove.NativeProfile(id: "alex-n", name: "Alex", hasPIN: false),
                       SiloCompatMove.NativeProfile(id: "named-n", name: "Sodalite-Test", hasPIN: true)]
        #expect(SiloCompatMove.target(compatName: "sodalite-test", among: natives, accountName: "sodalite-test",
                                      primaryID: "alex-n", restricted: []) == "named-n")
        #expect(SiloCompatMove.target(compatName: "sodalite-test", among: [natives[0]], accountName: "sodalite-test",
                                      primaryID: "alex-n", restricted: []) == "alex-n")
        // A profile suffix is never the account rule.
        #expect(SiloCompatMove.target(compatName: "sodalite-test#Nobody", among: natives, accountName: "sodalite-test",
                                      primaryID: "alex-n", restricted: []) == nil)
        // Another bare name is not the account.
        #expect(SiloCompatMove.target(compatName: "guest", among: natives, accountName: "sodalite-test",
                                      primaryID: "alex-n", restricted: []) == nil)
    }

    /// Downloads of a compat profile without a namesake go to the profile that finished the move,
    /// and only to it.
    @Test func unmatchedDownloadsGoToTheMoverOnly() throws {
        let state = AppState()
        let f = try armedMove("mover", state: state, compatUser: ("acct-c", "family"), others: [],
                              natives: [(native("parent-n", "Parent"), false), (native("other-n", "Other"), false)])
        defer { cleanUp(f) }
        let parent = f.container.listRememberedUsers(serverID: f.nativeID).first { $0.id == "parent-n" }!
        try f.container.switchToUser(parent, server: f.native)

        f.container.downloadStore.activate(ProfileKey(serverID: f.nativeID, userID: "parent-n"))
        let film = try #require(f.container.downloadStore.item("acct-c-film"))
        #expect(film.manifest.originServerID == f.compatID)
        #expect(film.manifest.compatMoveNotice == true)
        f.container.downloadStore.activate(ProfileKey(serverID: f.nativeID, userID: "other-n"))
        #expect(f.container.downloadStore.items.isEmpty)
    }

    /// A Silo child profile, or one under Sodalite's own lock, that finishes the move does not get
    /// them either: they stay in a folder no profile lists until the server is removed.
    @Test func childMoverNeverListsUnmatchedDownloads() throws {
        let state = AppState()
        let f = try armedMove("child", state: state, compatUser: ("acct-c", "family"), others: [],
                              natives: [(native("kid-n", "Kid"), true), (native("parent-n", "Parent", pin: true), false)])
        defer { cleanUp(f) }
        let kid = f.container.listRememberedUsers(serverID: f.nativeID).first { $0.id == "kid-n" }!
        try f.container.switchToUser(kid, server: f.native)
        for id in ["kid-n", "parent-n"] {
            f.container.downloadStore.activate(ProfileKey(serverID: f.nativeID, userID: id))
            #expect(f.container.downloadStore.items.isEmpty, "\(id)")
        }
        // Still on disk, counted for the server, gone with it.
        #expect(f.container.downloadStore.usage(serverID: f.nativeID).items == 1)

        let locked = try armedMove("locked", state: AppState(), compatUser: ("acct-c", "family"), others: [],
                                   natives: [(native("teen-n", "Teen"), false)])
        defer { cleanUp(locked) }
        locked.container.setLockRole(.pinToLeave, for: ProfileRef(serverID: locked.nativeID, userID: "teen-n"))
        let teen = locked.container.listRememberedUsers(serverID: locked.nativeID).first { $0.id == "teen-n" }!
        try locked.container.switchToUser(teen, server: locked.native)
        locked.container.downloadStore.activate(ProfileKey(serverID: locked.nativeID, userID: "teen-n"))
        #expect(locked.container.downloadStore.items.isEmpty)
    }

    private func remembered(_ f: MoveFixture, _ id: String) -> RememberedUser {
        f.container.listRememberedUsers(serverID: f.nativeID).first { $0.id == id }!
    }

    /// Sodalite's own locks sit on the compat keys only. After the move the Kids profile still
    /// cannot be left without the Guardian PIN, and the parent still asks for it to be entered.
    @Test func compatLocksCarryToTheNativeProfiles() throws {
        let state = AppState()
        let f = try armedMove("locks", state: state, compatUser: ("kids-c", "family#Kids"), others: [("dad-c", "family#Dad")],
                              natives: [(native("kids-n", "Kids"), false), (native("dad-n", "Dad"), false)])
        defer { cleanUp(f) }
        let c = f.container
        try c.saveGuardianPIN("1234")
        c.setLockRole(.pinToLeave, for: ProfileRef(serverID: f.compatID, userID: "kids-c"))
        c.setLockRole(.pinToEnter, for: ProfileRef(serverID: f.compatID, userID: "dad-c"))
        try c.saveOwnPIN("4321", for: ProfileRef(serverID: f.compatID, userID: "dad-c"))

        try c.switchToUser(remembered(f, "kids-n"), server: f.native)

        let kids = ProfileRef(serverID: f.nativeID, userID: "kids-n")
        let dad = ProfileRef(serverID: f.nativeID, userID: "dad-n")
        #expect(c.parentalControlsPreferences.role(kids) == .pinToLeave)
        #expect(c.parentalControlsPreferences.role(dad) == .pinToEnter)
        #expect(c.hasOwnPIN(dad))
        #expect(c.verifyPIN("4321", for: .profile(dad)) == .success)
        // From Kids, entering Dad asks.
        #expect(c.parentalGateRequired(forActivatingUserID: "dad-n", serverID: f.nativeID))
    }

    /// The mover's compat profile was pin-to-leave: it gets no downloads of other compat profiles.
    @Test func aLockedMoverGetsNoOrphanedDownloads() throws {
        let state = AppState()
        let f = try armedMove("lockedMover", state: state, compatUser: ("me-c", "family#Me"), others: [("guest-c", "family#Guest")],
                              natives: [(native("me-n", "Me"), false), (native("other-n", "Other"), false)])
        defer { cleanUp(f) }
        f.container.setLockRole(.pinToLeave, for: ProfileRef(serverID: f.compatID, userID: "me-c"))
        try f.container.switchToUser(remembered(f, "me-n"), server: f.native)

        f.container.downloadStore.activate(ProfileKey(serverID: f.nativeID, userID: "me-n"))
        #expect(Set(f.container.downloadStore.items.keys) == ["me-c-film"])
        f.container.downloadStore.activate(ProfileKey(serverID: f.nativeID, userID: "other-n"))
        #expect(f.container.downloadStore.items.isEmpty)
        #expect(f.container.downloadStore.usage(serverID: f.nativeID).items == 2)
    }

    /// Two compat profiles both named Dad: the second finds its namesake taken, and its downloads
    /// go to nobody rather than to whoever finished the move.
    @Test func aTakenNamesakeSendsDownloadsToNobody() throws {
        let state = AppState()
        let f = try armedMove("collision", state: state, compatUser: ("mom-c", "family#Mom"),
                              others: [("dad1-c", "family#Dad"), ("dad2-c", "other#Dad")],
                              natives: [(native("mom-n", "Mom"), false), (native("dad-n", "Dad"), false)])
        defer { cleanUp(f) }
        try f.container.switchToUser(remembered(f, "mom-n"), server: f.native)

        f.container.downloadStore.activate(ProfileKey(serverID: f.nativeID, userID: "mom-n"))
        #expect(Set(f.container.downloadStore.items.keys) == ["mom-c-film"])
        f.container.downloadStore.activate(ProfileKey(serverID: f.nativeID, userID: "dad-n"))
        #expect(f.container.downloadStore.items.count == 1)
        #expect(f.container.downloadStore.usage(serverID: f.nativeID).items == 3)
    }

    /// A finished download that could not move is listed for its profile meanwhile, and moves on a
    /// later foreground; one that keeps failing is tried a bounded number of times.
    @Test func aFailedMoveIsRetriedAndListedMeanwhile() throws {
        let state = AppState()
        let f = try armedMove("retry", state: state, compatUser: ("dad-c", "family#Dad"), others: [],
                              natives: [(native("dad-n", "Dad"), false)])
        defer { cleanUp(f) }
        let store = f.container.downloadStore
        let blocked = store.paths.profileDirectory(serverID: f.nativeID, userID: "dad-n")
        try FileManager.default.createDirectory(at: blocked.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: blocked)

        try f.container.switchToUser(remembered(f, "dad-n"), server: f.native)
        let dad = ProfileKey(serverID: f.nativeID, userID: "dad-n")
        store.activate(dad)
        let waiting = try #require(store.item("dad-c-film"))
        #expect(waiting.manifest.originServerID == f.compatID)
        #expect(f.container.siloCompatStore.pendingDownloadMoves.count == 1)

        // Still blocked: counted, bounded.
        for _ in 0..<7 { f.container.retryCompatDownloadMoves() }
        #expect(f.container.siloCompatStore.pendingDownloadMoves.first?.attempts == SiloCompatMoveStore.maxAttempts)
        store.activate(dad)
        #expect(store.item("dad-c-film") != nil)

        // Unblocked: the next try moves it.
        try FileManager.default.removeItem(at: blocked)
        var entries = f.container.siloCompatStore.pendingDownloadMoves
        entries[0].attempts = 0
        f.container.siloCompatStore.pendingDownloadMoves = entries
        f.container.retryCompatDownloadMoves()
        #expect(f.container.siloCompatStore.pendingDownloadMoves.isEmpty)
        store.activate(dad)
        let moved = try #require(store.item("dad-c-film"))
        #expect(moved.directory.deletingLastPathComponent().lastPathComponent == "dad-n")
        #expect(moved.manifest.compatMoveNotice == true)
        #expect(!FileManager.default.fileExists(atPath: store.paths.profileDirectory(serverID: f.compatID, userID: "dad-c").path))
    }

    /// A finished download whose move failed stays where it was; only unfinished ones are wiped.
    @Test func aFailedMoveKeepsTheDownload() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("SCM-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = DownloadStore(paths: DownloadPaths(root: root))
        let old = ProfileKey(serverID: Self.compatID, userID: "u")
        let new = ProfileKey(serverID: Self.nativeID, userID: "p")
        try download("done", in: store, profile: old)
        store.activate(old)
        let item = try JSONDecoder().decode(JellyfinItemDTO.self, from: Data(#"{"Id":"half","Name":"x","Type":"Movie"}"#.utf8)).toMediaItem()
        let src = try JSONDecoder().decode(JellyfinMediaSourceDTO.self, from: Data(#"{"Id":"s"}"#.utf8)).toMediaVersion()
        try store.create(DownloadManifest(itemID: "half", seriesID: nil, seasonID: nil, quality: .original, route: .original,
                                          mediaSourceID: "s", audioStreamIndex: nil, playSessionID: nil, state: .queued,
                                          createdAt: Date()),
                         snapshot: DownloadSnapshot(item: item, series: nil, season: nil, source: src))
        // A file where the target folder should be makes the move fail.
        let blocked = store.paths.profileDirectory(serverID: new.serverID, userID: new.userID)
        try FileManager.default.createDirectory(at: blocked.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: blocked)

        let result = store.adoptCompatDownloads(from: old, toServer: new.serverID, profileID: new.userID)
        #expect(result.unfinished == ["half"])
        #expect(result.kept == ["done"])
        store.discardCompatLeftovers(compatServerID: old.serverID, adoptions: [old.userID: result])
        let exists = { (url: URL) in FileManager.default.fileExists(atPath: url.path) }
        #expect(exists(store.paths.itemDirectory(serverID: old.serverID, userID: old.userID, itemID: "done")))
        #expect(!exists(store.paths.itemDirectory(serverID: old.serverID, userID: old.userID, itemID: "half")))
    }

    @Test func tvOSBannerHasASlotOnAnEmptyHome() {
        #expect(SiloMoveBanner.slot(sectionCount: 0, isLoading: false, isTV: true) == .top)
        #expect(SiloMoveBanner.slot(sectionCount: 3, isLoading: false, isTV: true) == .afterFirstRow)
        #expect(SiloMoveBanner.slot(sectionCount: 0, isLoading: false, isTV: false) == .top)
        #expect(SiloMoveBanner.slot(sectionCount: 3, isLoading: false, isTV: false) == .top)
    }
}

/// The move against the local Silo's compat listener. Off unless it is named:
///
///     TEST_RUNNER_SODALITE_SILO_COMPAT_URL=http://127.0.0.1:8096 \
///     TEST_RUNNER_SODALITE_SILO_USER=… TEST_RUNNER_SODALITE_SILO_PASSWORD=… \
///     xcodebuild test … -only-testing:SodaliteTests/SiloCompatMoveLiveTests
///
/// Signs in once through the compat layer and once natively, and signs both out again.
@Suite("Silo compat move, live", .serialized,
       .enabled(if: ProcessInfo.processInfo.environment["SODALITE_SILO_COMPAT_URL"] != nil))
@MainActor
struct SiloCompatMoveLiveTests {
    private static func json(_ request: URLRequest) async throws -> Any {
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw APIError.httpError(statusCode: status, data: data) }
        return data.isEmpty ? [:] as [String: Any] : try JSONSerialization.jsonObject(with: data)
    }

    @Test func compatRecordFindsItsNativeServer() async throws {
        let env = ProcessInfo.processInfo.environment
        let compatURL = try #require(env["SODALITE_SILO_COMPAT_URL"].flatMap(URL.init(string:)))
        let user = try #require(env["SODALITE_SILO_USER"]), password = try #require(env["SODALITE_SILO_PASSWORD"])

        // The record as a compat sign-in stored it: the compat listener's own id and address.
        var info = URLRequest(url: compatURL.appending(path: "System/Info/Public"))
        info.timeoutInterval = 5
        let compatID = try #require((try await Self.json(info) as? [String: Any])?["Id"] as? String)
        let record = JellyfinServer(id: compatID, name: "Silo", url: compatURL)

        // The route pass proves this address for the record before the move asks anything.
        let plan = try #require(await SiloCompatMove(adverts: { [] }).plan(for: record, provedBase: compatURL,
                                                                           onProvedHomeNetwork: true))
        #expect(plan.nativeURL.port == SiloCompatMove.nativePort)
        #expect(!SiloCompatMove.sameCompatID(plan.nativeServerID, compatID))
        LogTap.shared.note("[silo-move] live: compat \(compatID) -> native \(plan.nativeServerID) at \(plan.nativeURL)")

        // Compat sign-in: the user's name and its libraries.
        let header = #"MediaBrowser Client="Sodalite", Device="Test", DeviceId="silo-move-live", Version="1.2""#
        var login = URLRequest(url: compatURL.appending(path: "Users/AuthenticateByName"))
        login.httpMethod = "POST"
        login.setValue("application/json", forHTTPHeaderField: "Content-Type")
        login.setValue(header, forHTTPHeaderField: "X-Emby-Authorization")
        login.httpBody = try JSONSerialization.data(withJSONObject: ["Username": user, "Pw": password])
        let compat = try #require(try await Self.json(login) as? [String: Any])
        let token = try #require(compat["AccessToken"] as? String)
        let compatUser = try #require(compat["User"] as? [String: Any])
        let compatUserID = try #require(compatUser["Id"] as? String), compatName = try #require(compatUser["Name"] as? String)
        var views = URLRequest(url: compatURL.appending(path: "Users/\(compatUserID)/Views"))
        views.setValue(token, forHTTPHeaderField: "X-Emby-Token")
        let compatLibraries = ((try await Self.json(views) as? [String: Any])?["Items"] as? [[String: Any]] ?? [])
            .compactMap { $0["Id"] as? String }
        var logout = URLRequest(url: compatURL.appending(path: "Sessions/Logout"))
        logout.httpMethod = "POST"
        logout.setValue(token, forHTTPHeaderField: "X-Emby-Token")
        _ = try? await Self.json(logout)

        // Native sign-in on the address the plan found, through the app's own Silo client.
        let client = SiloClient()
        client.baseURL = plan.nativeURL
        let auth = SiloAuthService(client: client, serverID: plan.nativeServerID)
        let signedIn = try await auth.login(username: user, password: password)
        let profiles = try await auth.listProfiles()
        let natives = profiles.map { SiloCompatMove.NativeProfile(id: $0.id, name: $0.name, hasPIN: $0.hasPassword == true) }
        // The test account signs in by its bare account name, which stands for the primary profile.
        let primary = profiles.first { $0.permissions?.isPrimary == true }
        let restricted = Set(profiles.filter { $0.permissions?.isChild == true }.map(\.id))
        let match = SiloCompatMove.target(compatName: compatName, among: natives, accountName: user,
                                          primaryID: primary?.id, restricted: restricted)
        #expect(primary?.name == "Alex")
        #expect(match == primary?.id)
        client.profileID = signedIn.user.id
        let backend = SiloBackend(client: client, serverID: plan.nativeServerID)
        let nativeLibraries = Set(try await backend.library.getLibraries(userID: signedIn.user.id).map(\.id))
        let mapped = compatLibraries.compactMap(SiloCompatMove.nativeLibraryID(fromCompat:))
        #expect(mapped.count == compatLibraries.count)
        #expect(Set(mapped) == nativeLibraries)
        LogTap.shared.note("[silo-move] live: \(compatName) -> profile \(match ?? "none"), libraries \(compatLibraries) -> \(mapped)")
        try? await auth.revokeCurrentSession()
    }
}

/// The move banner's Not now and where the banner sits while Home loads.
@Suite("Silo move banner")
@MainActor
struct SiloMoveBannerTests {
    private func store() -> SiloCompatMoveStore {
        SiloCompatMoveStore(defaults: UserDefaults(suiteName: "silo-banner-\(UUID().uuidString)")!)
    }

    @Test func notNowHoldsTheBannerForAWeek() {
        let store = store()
        let now = Date(timeIntervalSince1970: 1_000_000)
        #expect(!store.isMoveDismissed(serverID: "compat", now: now))
        store.dismissMove(serverID: "compat", now: now)
        #expect(store.isMoveDismissed(serverID: "compat", now: now.addingTimeInterval(6 * 86_400)))
        #expect(!store.isMoveDismissed(serverID: "compat", now: now.addingTimeInterval(7 * 86_400 + 1)))
        #expect(!store.isMoveDismissed(serverID: "other", now: now))
    }

    @Test func tvHoldsTheBannerUntilHomeHasLoaded() {
        #expect(SiloMoveBanner.slot(sectionCount: 0, isLoading: true, isTV: true) == .hidden)
        #expect(SiloMoveBanner.slot(sectionCount: 0, isLoading: false, isTV: true) == .top)
        #expect(SiloMoveBanner.slot(sectionCount: 3, isLoading: true, isTV: true) == .afterFirstRow)
    }

    @Test func otherPlatformsKeepItOnTop() {
        #expect(SiloMoveBanner.slot(sectionCount: 0, isLoading: true, isTV: false) == .top)
        #expect(SiloMoveBanner.slot(sectionCount: 3, isLoading: false, isTV: false) == .top)
    }
}
