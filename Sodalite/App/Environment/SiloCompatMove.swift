import Foundation

/// Where a server reached through Silo's Jellyfin compatibility layer answers natively.
nonisolated struct SiloMovePlan: Sendable, Equatable {
    let nativeURL: URL
    /// From `/api/v2/system/identity`, the id the Silo record is stored under.
    let nativeServerID: String
    let name: String
    let version: String

    /// The record the sign-in opens. Its id is the identity id, so the route gate proves exactly that
    /// server before any credential goes to the address.
    @MainActor func nativeRecord(replacing compat: JellyfinServer) -> JellyfinServer {
        JellyfinServer(id: nativeServerID, name: name.isEmpty ? compat.name : name, url: nativeURL,
                       version: version.isEmpty ? nil : version, backend: .silo)
    }
}

/// What one check of a Jellyfin record found.
nonisolated enum SiloCompatVerdict: Sendable, Equatable {
    /// A real Jellyfin (or Emby). Cached per record, so it is asked once ever.
    case notCompat
    case move(SiloMovePlan)
    /// Silo's compat layer, but its own API did not answer anywhere we looked. The record keeps
    /// working as Jellyfin.
    case nativeUnreachable
}

/// Finds out whether a Jellyfin record is really Silo's compatibility layer, and where its native
/// API is (spec 5.8). Every request here is anonymous.
///
/// The compat listener (8096 by default) gives itself away through a fixed `LoginDisclaimer` in
/// `/Branding/Configuration`, which no Silo setting changes. The native API is on its own port
/// (8080 by default), and its `/api/v1/health` reports the compat layer's server id, which is what
/// ties the two together. That id is only a pointer: the record's id comes from
/// `/api/v2/system/identity` (`SiloProbe`), as for every Silo. Measured on the local Silo f87aae6a.
nonisolated struct SiloCompatMove: Sendable {
    nonisolated struct NativeProfile: Sendable, Equatable {
        let id: String
        let name: String
        let hasPIN: Bool
    }

    static let disclaimerPrefix = "Silo provides Jellyfin-compatible app support"
    static let nativePort = 8080

    let http: any HTTPClientProtocol
    let adverts: @Sendable () async -> [URL]

    @MainActor init(http: any HTTPClientProtocol = SiloProbe.discoveryClient,
         adverts: @escaping @Sendable () async -> [URL] = SiloCompatMove.mdnsAddresses) {
        self.http = http
        self.adverts = adverts
    }

    /// The addresses `_silo._tcp` advertises, each already confirmed by its identity route.
    static let mdnsAddresses: @Sendable () async -> [URL] = {
        var found: [URL] = []
        let stream = await MainActor.run { SiloDiscovery().discover() }
        for await server in stream { found.append(server.address) }
        return found
    }

    private enum Endpoint: APIEndpoint {
        case branding
        case health

        var path: String {
            switch self {
            case .branding: "/Branding/Configuration"
            case .health: "/api/v1/health"
            }
        }

        var method: HTTPMethod { .get }
        var requiresAuth: Bool { false }
        var timeoutInterval: TimeInterval? { 3 }
    }

    private static let headers = ["Accept": "application/json"]

    // MARK: Detection

    /// nil when no address of the record answered the branding route: a server that is down is not
    /// a verdict, and must not be cached as one.
    func verdict(for server: JellyfinServer) async -> SiloCompatVerdict? {
        guard server.backend == .jellyfin else { return .notCompat }
        var branding: Data?
        for base in [server.internalURL, server.externalURL].compactMap({ $0 }) {
            if let (data, _) = try? await http.requestData(baseURL: base, endpoint: Endpoint.branding, headers: Self.headers) {
                branding = data
                break
            }
        }
        guard let branding else { return nil }
        guard Self.isCompatLayer(branding: branding) else { return .notCompat }
        if let plan = await findNative(for: server) { return .move(plan) }
        return .nativeUnreachable
    }

    func plan(for server: JellyfinServer) async -> SiloMovePlan? {
        guard case .move(let plan)? = await verdict(for: server) else { return nil }
        return plan
    }

    static func isCompatLayer(branding: Data) -> Bool {
        struct Branding: Decodable {
            let loginDisclaimer: String?
            enum CodingKeys: String, CodingKey { case loginDisclaimer = "LoginDisclaimer" }
        }
        guard let disclaimer = (try? JSONDecoder().decode(Branding.self, from: branding))?.loginDisclaimer else { return false }
        return disclaimer.hasPrefix(disclaimerPrefix)
    }

    // MARK: Finding the native API

    /// The same host on the native port first, mDNS only when that fails: a browse costs seconds
    /// and, on iOS, the Local Network question.
    private func findNative(for server: JellyfinServer) async -> SiloMovePlan? {
        var tried = Set<URL>()
        for candidate in Self.sameHostCandidates(for: server) where tried.insert(candidate).inserted {
            if let plan = await confirm(candidate, compatID: server.id) { return plan }
        }
        for candidate in await adverts() where tried.insert(candidate).inserted {
            if let plan = await confirm(candidate, compatID: server.id) { return plan }
        }
        return nil
    }

    static func sameHostCandidates(for server: JellyfinServer) -> [URL] {
        [server.internalURL, server.externalURL].compactMap { url in
            guard let url, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false), parts.host != nil else { return nil }
            parts.scheme = "http"
            parts.port = nativePort
            parts.path = ""
            parts.query = nil
            parts.fragment = nil
            return parts.url
        }
    }

    /// Health names the compat id; only then is the address asked who it is.
    private func confirm(_ candidate: URL, compatID: String) async -> SiloMovePlan? {
        struct Health: Decodable {
            let serverID: String?
            enum CodingKeys: String, CodingKey { case serverID = "server_id" }
        }
        guard let (data, _) = try? await http.requestData(baseURL: candidate, endpoint: Endpoint.health, headers: Self.headers),
              let reported = (try? JSONDecoder().decode(Health.self, from: data))?.serverID,
              Self.sameCompatID(reported, compatID)
        else { return nil }
        guard let found = try? await SiloProbe.probe(candidate, httpClient: http) else {
            LogTap.shared.note("[silo-move] \(candidate.host() ?? "?") names the compat id but did not say who it is")
            return nil
        }
        return SiloMovePlan(nativeURL: found.baseURL, nativeServerID: found.serverID, name: found.name, version: found.version)
    }

    /// Jellyfin writes a server id as 32 hex digits, Silo's health with dashes.
    static func sameCompatID(_ a: String, _ b: String) -> Bool {
        func normalized(_ id: String) -> String { id.replacingOccurrences(of: "-", with: "").lowercased() }
        return normalized(a) == normalized(b)
    }

    // MARK: Ids that carry over

    /// The compat layer packs a numeric Silo id into a UUID: a kind byte up front, the number big
    /// endian in the last eight bytes. Libraries are kind 1 (`01000000-0000-0000-0000-000000000001`
    /// is native library "1", measured). Anything else is not a compat library id and stays.
    static func nativeLibraryID(fromCompat id: String) -> String? {
        guard let uuid = UUID(uuidString: id) else { return nil }
        let bytes = withUnsafeBytes(of: uuid.uuid) { Array($0) }
        guard bytes[0] == 1, bytes[1..<8].allSatisfy({ $0 == 0 }) else { return nil }
        let number = bytes[8..<16].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        return String(number)
    }

    /// Which native profile a compat user was. The compat layer names a user `account#profile`, or
    /// the account alone when that is how the person signed in, which picks the profile named after
    /// the account, else the only one without a PIN.
    static func matchProfile(compatName: String, among profiles: [NativeProfile]) -> String? {
        func same(_ a: String, _ b: String) -> Bool {
            a.compare(b, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }
        if let hash = compatName.firstIndex(of: "#") {
            let profile = String(compatName[compatName.index(after: hash)...])
            return profiles.first { same($0.name, profile) }?.id
        }
        if let named = profiles.first(where: { same($0.name, compatName) }) { return named.id }
        let open = profiles.filter { !$0.hasPIN }
        return open.count == 1 ? open[0].id : nil
    }

    /// A profile's home values with the compat library ids turned into native ones. Dropped shows
    /// are item ids, which differ on the two APIs, so they stay behind.
    static func carriedHome(_ payload: ProfileHomePayload, from old: ProfileKey, to new: ProfileKey,
                            libraryID: (String) -> String?) -> ProfileHomePayload {
        func mapped(_ id: String) -> String { libraryID(id) ?? id }
        var result = payload
        result.droppedSeriesJSON = nil
        if let data = payload.configsJSON,
           var rows = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] {
            for index in rows.indices {
                if let id = rows[index]["libraryID"] as? String { rows[index]["libraryID"] = mapped(id) }
                if rows[index]["serverSectionOwner"] as? String == old.serverID { rows[index]["serverSectionOwner"] = new.serverID }
            }
            result.configsJSON = try? JSONSerialization.data(withJSONObject: rows)
        }
        result.librarySorts = Dictionary(payload.librarySorts.map { key, value in
            guard key.hasPrefix("library-") else { return (key, value) }
            return ("library-" + mapped(String(key.dropFirst("library-".count))), value)
        }, uniquingKeysWith: { first, _ in first })
        if let data = payload.libraryLayoutJSON, var layout = try? JSONDecoder().decode(LibraryLayout.self, from: data) {
            layout.entries = layout.entries.map { entry in
                guard entry.serverID == old.serverID else { return entry }
                return LibraryLayout.Entry(serverID: new.serverID, libraryID: mapped(entry.libraryID), isHidden: entry.isHidden)
            }
            result.libraryLayoutJSON = try? JSONEncoder().encode(layout)
        }
        result.heroExcludedLibraries = payload.heroExcludedLibraries?.map(mapped)
        return result
    }
}

/// What this device decided about compat records. Device-local on purpose: another device may still
/// be on the compat layer and has to make its own move.
@MainActor
final class SiloCompatMoveStore {
    private enum Keys {
        static let notCompat = "siloCompat.notCompat"
        static let moved = "siloCompat.moved"
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults) { self.defaults = defaults }

    /// Records that answered as a real Jellyfin, never asked again.
    var notCompatServerIDs: Set<String> {
        get { Set(defaults.stringArray(forKey: Keys.notCompat) ?? []) }
        set { defaults.set(newValue.sorted(), forKey: Keys.notCompat) }
    }

    /// Compat id to native id, for records this device moved off. iCloud still holds the compat
    /// record for devices that have not moved, and this device must not take it back.
    var movedServerIDs: [String: String] {
        get { (defaults.dictionary(forKey: Keys.moved) as? [String: String]) ?? [:] }
        set { defaults.set(newValue, forKey: Keys.moved) }
    }
}

/// A move the viewer started from the banner, finished by entering a profile of the native server.
struct PendingSiloMove {
    let compat: JellyfinServer
    let plan: SiloMovePlan
    /// The profile this device was signed in with on the compat record; it becomes the profile the
    /// viewer picks.
    let compatUserID: String?
    let compatProfiles: [RememberedUser]
}

extension DependencyContainer {

    /// Once per launch per record, off the launch path, from AppRouter's foreground work. A record
    /// that answered as Jellyfin once is never asked again, so a real Jellyfin user pays one
    /// anonymous request ever.
    func checkSiloCompatServers() async {
        for server in listKnownServers() where server.backend == .jellyfin {
            guard !siloCompatChecked.contains(server.id), !siloCompatStore.notCompatServerIDs.contains(server.id) else { continue }
            siloCompatChecked.insert(server.id)
            guard let verdict = await siloCompatProbe.verdict(for: server) else { continue }
            switch verdict {
            case .notCompat:
                siloCompatStore.notCompatServerIDs.insert(server.id)
                appState?.siloCompatVerdicts[server.id] = nil
            case .move(let plan):
                sessionNote("\(server.name) [\(server.id.prefix(8))] is Silo's compat layer; native at \(plan.nativeURL.host() ?? "?") as \(plan.nativeServerID.prefix(8)).")
                appState?.siloCompatVerdicts[server.id] = verdict
            case .nativeUnreachable:
                sessionNote("\(server.name) [\(server.id.prefix(8))] is Silo's compat layer; its native port did not answer, staying on compat.")
                appState?.siloCompatVerdicts[server.id] = verdict
            }
        }
    }

    /// The banner's Sign In. Returns the record the sign-in screen opens.
    func beginSiloMove(from compat: JellyfinServer, plan: SiloMovePlan) -> JellyfinServer {
        let slotUserID = try? keychainService.loadString(for: KeychainKeys.userID(serverID: compat.id))
        pendingSiloMove = PendingSiloMove(compat: compat, plan: plan, compatUserID: slotUserID,
                                          compatProfiles: listRememberedUsers(serverID: compat.id))
        sessionNote("move off the compat layer of \(compat.id.prefix(8)) started.")
        return plan.nativeRecord(replacing: compat)
    }

    /// Runs when a profile of the native server is entered (`saveSession`, `switchToUser`), before
    /// anything reads that profile's settings. The entered profile is the one the viewer picked as
    /// theirs; the other compat profiles find theirs by name.
    func finishSiloMoveIfPending(enteringServerID serverID: String, profileID: String) {
        guard let pending = pendingSiloMove, pending.plan.nativeServerID == serverID else { return }
        pendingSiloMove = nil
        let compatID = pending.compat.id
        let natives = listRememberedUsers(serverID: serverID).map {
            SiloCompatMove.NativeProfile(id: $0.id, name: $0.name, hasPIN: $0.pinLocked == true)
        }
        var pairs: [(old: ProfileKey, new: ProfileKey)] = []
        if let picked = pending.compatUserID {
            pairs.append((ProfileKey(serverID: compatID, userID: picked), ProfileKey(serverID: serverID, userID: profileID)))
        }
        for user in pending.compatProfiles where user.id != pending.compatUserID {
            guard let match = SiloCompatMove.matchProfile(compatName: user.name, among: natives),
                  !pairs.contains(where: { $0.new.userID == match }) else { continue }
            pairs.append((ProfileKey(serverID: compatID, userID: user.id), ProfileKey(serverID: serverID, userID: match)))
        }

        for (old, new) in pairs {
            carryProfileSettings(from: old, to: new)
            carryCombineSettings(from: old, to: new)
            let left = downloadStore.adoptCompatDownloads(from: old, to: new)
            if !left.isEmpty {
                // Unfinished ones cannot finish: the compat record and its token are going.
                Task { [weak self] in
                    await self?.downloadManager?.cancelTasks(serverID: old.serverID, userID: old.userID)
                    try? self?.downloadStore.deleteProfile(serverID: old.serverID, userID: old.userID)
                }
            }
        }
        renameServerInCombineSettings(from: compatID, to: serverID)
        // The pre-profile rows of the server scope seed a native profile this device meets later.
        if HomeRowConfig.rawConfigData(scope: serverID) == nil {
            let carried = SiloCompatMove.carriedHome(
                ProfileHomeStore.collect(scope: compatID, stamp: .distantPast),
                from: ProfileKey(serverID: compatID, userID: "_"), to: ProfileKey(serverID: serverID, userID: "_"),
                libraryID: SiloCompatMove.nativeLibraryID(fromCompat:))
            ProfileHomeStore.apply(carried, scope: serverID)
        }

        let wasDefault = authPreferences.defaultServerID == compatID
        siloCompatStore.movedServerIDs[compatID] = serverID
        try? removeServer(id: compatID, publishesRemoval: false)
        if wasDefault { authPreferences.defaultServerID = serverID }
        // The verdict stays until the next launch. Home shows it only for the active server, which is
        // not this record any more once the sign-in lands, and clearing it now would pull the banner,
        // and the sign-in cover on it, out from under the sign-in's success screen.
        sessionNote("moved \(compatID.prefix(8)) to Silo \(serverID.prefix(8)): \(pairs.count) profile(s) carried.")
    }

    /// Combine's switches belong to a profile scope and name servers by id.
    private func carryCombineSettings(from old: ProfileKey, to new: ProfileKey) {
        let oldScope = old.storageScope, newScope = new.storageScope
        guard !combinedServers.isEnabled(scope: newScope), combinedServers.excludedServerIDs(scope: newScope).isEmpty else { return }
        combinedServers.setEnabled(combinedServers.isEnabled(scope: oldScope), scope: newScope)
        combinedServers.setExcluded(combinedServers.excludedServerIDs(scope: oldScope), scope: newScope)
        if let id = combinedServers.liveTVServerID(scope: oldScope) { combinedServers.setLiveTVServerID(id, scope: newScope) }
        if let id = combinedServers.musicServerID(scope: oldScope) { combinedServers.setMusicServerID(id, scope: newScope) }
    }

    /// Other profiles may have left the compat server out of their combined Home, or picked it for
    /// Live TV or Music.
    private func renameServerInCombineSettings(from compatID: String, to nativeID: String) {
        for key in profileKeysOnThisDevice() {
            let scope = key.storageScope
            var excluded = combinedServers.excludedServerIDs(scope: scope)
            if excluded.remove(compatID) != nil {
                excluded.insert(nativeID)
                combinedServers.setExcluded(excluded, scope: scope)
            }
            if combinedServers.liveTVServerID(scope: scope) == compatID { combinedServers.setLiveTVServerID(nativeID, scope: scope) }
            if combinedServers.musicServerID(scope: scope) == compatID { combinedServers.setMusicServerID(nativeID, scope: scope) }
        }
    }
}
