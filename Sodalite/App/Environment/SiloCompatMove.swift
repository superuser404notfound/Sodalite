import Foundation

/// Where a server reached through Silo's Jellyfin compatibility layer answers natively.
nonisolated struct SiloMovePlan: Sendable, Equatable {
    /// The native address found from the compat address the route pass proved; the banner names it.
    let nativeURL: URL
    /// From `/api/v2/system/identity`, the id the Silo record is stored under.
    let nativeServerID: String
    let name: String
    let version: String
    /// The native address per slot of the compat record, each confirmed by its identity route.
    var internalURL: URL?
    var externalURL: URL?
    /// A slot the compat record had whose native address did not confirm. The new record leaves it
    /// empty, and the sign-in offers the add-a-second-address sheet on iOS as for any new server.
    var droppedSlot: ServerRoute?

    init(nativeURL: URL, nativeServerID: String, name: String, version: String,
         internalURL: URL? = nil, externalURL: URL? = nil, droppedSlot: ServerRoute? = nil) {
        self.nativeURL = nativeURL
        self.nativeServerID = nativeServerID
        self.name = name
        self.version = version
        self.internalURL = internalURL
        self.externalURL = externalURL
        self.droppedSlot = droppedSlot
    }

    /// `host` or `host:port`, the address the sign-in goes to first.
    var signInHost: String {
        let host = nativeURL.host() ?? nativeURL.absoluteString
        return nativeURL.port.map { "\(host):\($0)" } ?? host
    }

    /// The record the sign-in opens. Its id is the identity id, so the route gate proves exactly that
    /// server before any credential goes to the address.
    @MainActor func nativeRecord(replacing compat: JellyfinServer) -> JellyfinServer {
        let name = name.isEmpty ? compat.name : name
        let version = version.isEmpty ? nil : version
        if internalURL != nil || externalURL != nil {
            return JellyfinServer(id: nativeServerID, name: name, internalURL: internalURL, externalURL: externalURL,
                                  version: version, backend: .silo)
        }
        return JellyfinServer(id: nativeServerID, name: name, url: nativeURL, version: version, backend: .silo)
    }
}

/// What one check of a Jellyfin record found.
nonisolated enum SiloCompatVerdict: Sendable, Equatable {
    /// A real Jellyfin (or Emby). Cached per record, so it is asked once ever.
    case notCompat
    case move(SiloMovePlan)
    /// Silo's compat layer, but its own API did not answer anywhere we looked. The record keeps
    /// working as Jellyfin, and a later foreground asks again.
    case nativeUnreachable
}

/// Finds out whether a Jellyfin record is really Silo's compatibility layer, and where its native
/// API is (spec 5.8). Every request here is anonymous.
///
/// The compat listener (8096 by default) gives itself away through a fixed `LoginDisclaimer` in
/// `/Branding/Configuration`, which no Silo setting changes. The native API is on its own port
/// (8080 by default), and its `/api/v1/health` reports the compat layer's server id, which is what
/// ties the two together. That id is public (any server can repeat it), so the whole check starts
/// only from a compat address the route pass already proved for this record, and looks for the
/// native API on that same host, or over mDNS only while on the proved home network. The record's
/// id then comes from `/api/v2/system/identity` (`SiloProbe`), as for every Silo. Measured on the
/// local Silo f87aae6a.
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

    /// `provedBase` is the record's address whose identity the route pass matched; nothing else of
    /// the record is asked first. nil when it did not answer the branding route: a server that is
    /// down is not a verdict, and must not be cached as one.
    func verdict(for server: JellyfinServer, provedBase: URL, onProvedHomeNetwork: Bool) async -> SiloCompatVerdict? {
        guard server.backend == .jellyfin else { return .notCompat }
        guard let (branding, _) = try? await http.requestData(baseURL: provedBase, endpoint: Endpoint.branding,
                                                              headers: Self.headers) else { return nil }
        guard Self.isCompatLayer(branding: branding) else { return .notCompat }
        if let plan = await findNative(for: server, provedBase: provedBase, onProvedHomeNetwork: onProvedHomeNetwork) {
            return .move(plan)
        }
        return .nativeUnreachable
    }

    func plan(for server: JellyfinServer, provedBase: URL, onProvedHomeNetwork: Bool) async -> SiloMovePlan? {
        guard case .move(let plan)? = await verdict(for: server, provedBase: provedBase,
                                                    onProvedHomeNetwork: onProvedHomeNetwork) else { return nil }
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

    /// The proved slot first: its host on the native port, then its own origin (a reverse proxy that
    /// serves both), each tied by health to the compat id. mDNS only on the proved home network, since
    /// an advert elsewhere could be anybody's. Then the record's other slot, kept only when its
    /// identity names the same native server.
    private func findNative(for server: JellyfinServer, provedBase: URL, onProvedHomeNetwork: Bool) async -> SiloMovePlan? {
        let provedSlot = Self.slot(of: provedBase, in: server)
        var found: DiscoveredSilo?
        var tried = Set<URL>()
        for candidate in Self.candidates(from: provedBase) where tried.insert(candidate).inserted {
            if let silo = await confirmByHealth(candidate, compatID: server.id) { found = silo; break }
        }
        if found == nil, onProvedHomeNetwork {
            for candidate in await adverts() where tried.insert(candidate).inserted {
                if let silo = await confirmByHealth(candidate, compatID: server.id) { found = silo; break }
            }
        }
        guard let found else { return nil }

        var plan = SiloMovePlan(nativeURL: found.baseURL, nativeServerID: found.serverID, name: found.name,
                                version: found.version)
        let otherSlot: ServerRoute = provedSlot == .internal ? .external : .internal
        let otherURL = otherSlot == .internal ? server.internalURL : server.externalURL
        var other: URL?
        if let otherURL { other = await confirmByIdentity(from: otherURL, nativeID: found.serverID) }
        switch provedSlot {
        case .internal:
            plan.internalURL = found.baseURL
            plan.externalURL = other
        case .external:
            plan.externalURL = found.baseURL
            plan.internalURL = other
        }
        if otherURL != nil, other == nil {
            plan.droppedSlot = otherSlot
            LogTap.shared.note("[silo-move] the \(otherSlot) address of \(server.id.prefix(8)) did not answer as Silo \(found.serverID.prefix(8)); left empty")
        }
        return plan
    }

    /// Which slot of the record `base` is; an address in neither slot is read by its shape.
    static func slot(of base: URL, in server: JellyfinServer) -> ServerRoute {
        func same(_ a: URL?, _ b: URL) -> Bool {
            guard let a else { return false }
            return a.absoluteString.trimmingCharacters(in: ["/"]) == b.absoluteString.trimmingCharacters(in: ["/"])
        }
        if same(server.internalURL, base) { return .internal }
        if same(server.externalURL, base) { return .external }
        return ServerURLClassifier.isInternal(base) ? .internal : .external
    }

    /// The same scheme and host on the native port, then the same origin. The scheme is never
    /// changed, so an https address is never asked over plain http.
    static func candidates(from base: URL) -> [URL] {
        guard var parts = URLComponents(url: base, resolvingAgainstBaseURL: false), parts.host != nil else { return [] }
        parts.path = ""
        parts.query = nil
        parts.fragment = nil
        let origin = parts.url
        parts.port = nativePort
        return [parts.url, origin].compactMap { $0 }
    }

    /// Health names the compat id; only then is the address asked who it is.
    private func confirmByHealth(_ candidate: URL, compatID: String) async -> DiscoveredSilo? {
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
        return found
    }

    /// The record's other slot: its native address counts when it says it is the server the proved
    /// slot found.
    private func confirmByIdentity(from slotURL: URL, nativeID: String) async -> URL? {
        for candidate in Self.candidates(from: slotURL) {
            if let found = try? await SiloProbe.probe(candidate, httpClient: http), found.serverID == nativeID {
                return found.baseURL
            }
        }
        return nil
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

    /// Which native profile a compat user was, by name only. The compat layer names a user
    /// `account#profile`, or the account alone. A bare account name matches only a profile of that
    /// name. The compat layer itself falls back to the only profile without a PIN, but in a
    /// household where the parents carry PINs that is Kids, so the move does not.
    static func matchProfile(compatName: String, among profiles: [NativeProfile]) -> String? {
        func same(_ a: String, _ b: String) -> Bool {
            a.compare(b, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }
        let name = compatName.firstIndex(of: "#").map { String(compatName[compatName.index(after: $0)...]) } ?? compatName
        return profiles.first { same($0.name, name) }?.id
    }

    /// The native profile a compat profile carries to. A name match first. Then the account rule:
    /// the compat layer signs in as the Silo account, so a bare compat name equal to the account's
    /// username stands for the account's primary profile, unless that profile is restricted (a
    /// child's, or under Sodalite's pin-to-leave lock), when nothing carries.
    static func target(compatName: String, among profiles: [NativeProfile], accountName: String?,
                       primaryID: String?, restricted: Set<String>) -> String? {
        if let named = matchProfile(compatName: compatName, among: profiles) { return named }
        guard !compatName.contains("#"), let accountName, let primaryID, !restricted.contains(primaryID),
              compatName.compare(accountName, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        else { return nil }
        return primaryID
    }

    /// A profile's home values on the native server. Compat library ids become native ones; a row,
    /// sort, layout entry or banner exclusion whose library id does not map (and the compat layer's
    /// own sections) is dropped rather than carried as a row that points at nothing. Dropped shows
    /// are item ids, which differ on the two APIs, so they stay behind.
    static func carriedHome(_ payload: ProfileHomePayload, from old: ProfileKey, to new: ProfileKey,
                            libraryID: (String) -> String?) -> ProfileHomePayload {
        // A dashed UUID is the compat layer's id shape; another server's ids in a combined Home
        // (Jellyfin's 32 hex digits) are not, and stay as they are.
        func carried(_ id: String) -> String? {
            if let native = libraryID(id) { return native }
            return UUID(uuidString: id) == nil ? id : nil
        }
        var result = payload
        result.droppedSeriesJSON = nil
        if let data = payload.configsJSON,
           let rows = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] {
            let kept: [[String: Any]] = rows.compactMap { row in
                var row = row
                if row["serverSectionOwner"] as? String == old.serverID { return nil }
                if let id = row["libraryID"] as? String {
                    guard let native = carried(id) else { return nil }
                    row["libraryID"] = native
                }
                return row
            }
            result.configsJSON = try? JSONSerialization.data(withJSONObject: kept)
        }
        var sorts: [String: String] = [:]
        for (key, value) in payload.librarySorts {
            guard key.hasPrefix("library-") else { sorts[key] = value; continue }
            guard let native = carried(String(key.dropFirst("library-".count))) else { continue }
            sorts["library-" + native] = value
        }
        result.librarySorts = sorts
        if let data = payload.libraryLayoutJSON, var layout = try? JSONDecoder().decode(LibraryLayout.self, from: data) {
            layout.entries = layout.entries.compactMap { entry in
                guard entry.serverID == old.serverID else { return entry }
                guard let native = libraryID(entry.libraryID) else { return nil }
                return LibraryLayout.Entry(serverID: new.serverID, libraryID: native, isHidden: entry.isHidden)
            }
            result.libraryLayoutJSON = try? JSONEncoder().encode(layout)
        }
        result.heroExcludedLibraries = payload.heroExcludedLibraries?.compactMap(carried)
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
        static let pendingDownloads = "siloCompat.pendingDownloadMoves"
        static let dismissed = "siloCompat.dismissedUntil"
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults) { self.defaults = defaults }

    /// Records that answered as a real Jellyfin, never asked again.
    var notCompatServerIDs: Set<String> {
        get { Set(defaults.stringArray(forKey: Keys.notCompat) ?? []) }
        set { defaults.set(newValue.sorted(), forKey: Keys.notCompat) }
    }

    /// A compat profile's finished downloads that did not move yet (the move failed, or the target
    /// already held the item). Retried on later foregrounds, at most `maxAttempts` times, and listed
    /// for their target profile meanwhile.
    struct PendingDownloadMove: Codable, Equatable, Sendable {
        let compatServerID: String
        let compatUserID: String
        let nativeServerID: String
        /// nil for the holding folder no profile lists.
        let targetProfileID: String?
        var attempts: Int
    }

    static let maxAttempts = 5

    var pendingDownloadMoves: [PendingDownloadMove] {
        get {
            (defaults.data(forKey: Keys.pendingDownloads))
                .flatMap { try? JSONDecoder().decode([PendingDownloadMove].self, from: $0) } ?? []
        }
        set { defaults.set(try? JSONEncoder().encode(newValue), forKey: Keys.pendingDownloads) }
    }

    /// How long "Not now" on the move banner keeps it away for that server.
    static let dismissal: TimeInterval = 7 * 24 * 60 * 60

    /// Compat id to the moment the banner may show again.
    private var dismissedUntil: [String: Date] {
        get { (defaults.dictionary(forKey: Keys.dismissed) as? [String: Date]) ?? [:] }
        set { defaults.set(newValue, forKey: Keys.dismissed) }
    }

    func dismissMove(serverID: String, now: Date = Date()) {
        var until = dismissedUntil.filter { $0.value > now }
        until[serverID] = now.addingTimeInterval(Self.dismissal)
        dismissedUntil = until
    }

    func isMoveDismissed(serverID: String, now: Date = Date()) -> Bool {
        (dismissedUntil[serverID]).map { $0 > now } ?? false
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
    /// Every compat profile this device knows a name for, the signed-in one included.
    let compatProfiles: [(id: String, name: String)]
    /// The compat profile this device was signed in with, the one who starts the move.
    var compatSlotUserID: String?
    /// Native profiles the server marks as a child's, from the native sign-in.
    var childProfileIDs: Set<String> = []
    /// The account's username and primary profile, from the native sign-in.
    var accountName: String?
    var primaryProfileID: String?
}

extension DependencyContainer {

    /// The compat record's address the route pass proved as this record, nil before. Only the active
    /// server has a route pass, so only it is checked.
    func provedCompatBase(for server: JellyfinServer) -> URL? {
        if let override = siloCompatProvedBaseOverride { return override(server) }
        guard activeServer?.id == server.id, let base = liveConnection.baseURL,
              liveConnection.routeGate?.hasVerified(base) == true else { return nil }
        return base
    }

    /// From AppRouter's foreground work and from every route pass that proved the active address.
    /// Asks only from a proved address. A record that answered as Jellyfin once is never asked
    /// again, so a real Jellyfin user pays one anonymous request ever; a found move is kept for the
    /// launch; a native port that did not answer is asked again a minute later at the earliest.
    func checkSiloCompatServers() async {
        for server in listKnownServers() where server.backend == .jellyfin {
            guard !siloCompatChecked.contains(server.id), !siloCompatStore.notCompatServerIDs.contains(server.id),
                  !siloCompatStore.isMoveDismissed(serverID: server.id),
                  let base = provedCompatBase(for: server) else { continue }
            let now = ContinuousClock.now
            if let last = siloCompatLastAsked[server.id], now - last < siloCompatRecheckInterval { continue }
            siloCompatLastAsked[server.id] = now
            let home = siloCompatOnHomeNetworkOverride ?? isOnVerifiedHomeNetwork
            guard let verdict = await siloCompatProbe.verdict(for: server, provedBase: base, onProvedHomeNetwork: home) else { continue }
            switch verdict {
            case .notCompat:
                siloCompatStore.notCompatServerIDs.insert(server.id)
                appState?.siloCompatVerdicts[server.id] = nil
            case .move(let plan):
                siloCompatChecked.insert(server.id)
                sessionNote("\(server.name) [\(server.id.prefix(8))] is Silo's compat layer; native at \(plan.signInHost) as \(plan.nativeServerID.prefix(8)).")
                appState?.siloCompatVerdicts[server.id] = verdict
            case .nativeUnreachable:
                sessionNote("\(server.name) [\(server.id.prefix(8))] is Silo's compat layer; its native port did not answer, staying on compat.")
                appState?.siloCompatVerdicts[server.id] = verdict
            }
        }
    }

    /// The banner's Not now: gone for this server for a week, then the next check offers it again.
    func dismissSiloMove(serverID: String) {
        siloCompatStore.dismissMove(serverID: serverID)
        appState?.siloCompatVerdicts[serverID] = nil
    }

    /// The banner's Sign In. Returns the record the sign-in screen opens.
    func beginSiloMove(from compat: JellyfinServer, plan: SiloMovePlan) -> JellyfinServer {
        var profiles = listRememberedUsers(serverID: compat.id).map { (id: $0.id, name: $0.name) }
        let slot = try? keychainService.loadString(for: KeychainKeys.userID(serverID: compat.id))
        if let slot, !profiles.contains(where: { $0.id == slot }), activeServer?.id == compat.id,
           let name = try? keychainService.loadString(for: KeychainKeys.activeUserName) {
            profiles.append((id: slot, name: name))
        }
        pendingSiloMove = PendingSiloMove(compat: compat, plan: plan, compatProfiles: profiles, compatSlotUserID: slot)
        sessionNote("move off the compat layer of \(compat.id.prefix(8)) started.")
        return plan.nativeRecord(replacing: compat)
    }

    /// The native sign-in lists every profile of the account; the move needs to know which are a
    /// child's before one of them is entered.
    func noteSiloMoveProfiles(_ profiles: [UserProfile], accountName: String?, serverID: String) {
        guard pendingSiloMove?.plan.nativeServerID == serverID else { return }
        pendingSiloMove?.childProfileIDs = Set(profiles.filter { $0.permissions?.isChild == true }.map(\.id))
        pendingSiloMove?.accountName = accountName
        pendingSiloMove?.primaryProfileID = profiles.first { $0.permissions?.isPrimary == true }?.id
    }

    /// Runs when a profile of the native server is entered (`saveSession`, `switchToUser`), before
    /// anything reads that profile's settings. Every compat profile is matched by name, never by
    /// who is entered first: a child tapping their own profile must not get a parent's settings and
    /// downloads. A compat profile without a native namesake keeps its settings behind; its finished
    /// downloads stay listed under the native server for every profile of it.
    func finishSiloMoveIfPending(enteringServerID serverID: String, profileID: String) {
        guard let pending = pendingSiloMove, pending.plan.nativeServerID == serverID else { return }
        pendingSiloMove = nil
        let compatID = pending.compat.id
        let natives = listRememberedUsers(serverID: serverID).map {
            SiloCompatMove.NativeProfile(id: $0.id, name: $0.name, hasPIN: $0.pinLocked == true)
        }
        let locks = parentalControlsPreferences
        func leaveLocked(_ serverID: String, _ userID: String) -> Bool {
            locks.role(ProfileRef(serverID: serverID, userID: userID)) == .pinToLeave
        }
        // A native profile the account rule must not hand anything to: a child's, or one under
        // Sodalite's pin-to-leave lock.
        let restrictedNatives = pending.childProfileIDs.union(natives.map(\.id).filter { leaveLocked(serverID, $0) })
        var pairs: [(old: ProfileKey, new: ProfileKey)] = []
        // Compat profiles whose namesake another compat profile already took. Their downloads go to
        // nobody rather than to the mover.
        var collided: Set<String> = []
        // Name matches first, so a profile named like the account outranks the account rule.
        let named = pending.compatProfiles.filter { SiloCompatMove.matchProfile(compatName: $0.name, among: natives) != nil }
        let ordered = named + pending.compatProfiles.filter { user in !named.contains { $0.id == user.id } }
        for user in ordered {
            // The compat profile's own lock counts too: the native profile is new and unlocked.
            var restricted = restrictedNatives
            if leaveLocked(compatID, user.id), let primary = pending.primaryProfileID { restricted.insert(primary) }
            guard let match = SiloCompatMove.target(compatName: user.name, among: natives, accountName: pending.accountName,
                                                    primaryID: pending.primaryProfileID, restricted: restricted) else { continue }
            guard !pairs.contains(where: { $0.new.userID == match }) else {
                collided.insert(user.id)
                continue
            }
            pairs.append((ProfileKey(serverID: compatID, userID: user.id), ProfileKey(serverID: serverID, userID: match)))
        }

        for (old, new) in pairs {
            carryProfileSettings(from: old, to: new)
            carryCombineSettings(from: old, to: new)
            carryProfileLock(from: ProfileRef(serverID: old.serverID, userID: old.userID),
                             to: ProfileRef(serverID: new.serverID, userID: new.userID))
        }
        // Downloads by directory, so a compat profile this device no longer names keeps its files too.
        // One without a namesake goes to the profile that finished the move, the one who signed in
        // with the compat credentials here, unless that is a child's profile (Silo's mark, or
        // Sodalite's pin-to-leave lock on the native profile or on the compat profile it was):
        // then into a folder no profile lists, counted for the server and removed with it.
        let moverMayHaveThem = !pending.childProfileIDs.contains(profileID)
            && !leaveLocked(serverID, profileID)
            && !(pending.compatSlotUserID.map { leaveLocked(compatID, $0) } ?? false)
        var adoptions: [String: DownloadStore.CompatAdoption] = [:]
        var retries: [SiloCompatMoveStore.PendingDownloadMove] = []
        for userID in downloadStore.profileIDs(serverID: compatID) {
            let old = ProfileKey(serverID: compatID, userID: userID)
            let target = pairs.first { $0.old == old }?.new.userID
                ?? (moverMayHaveThem && !collided.contains(userID) ? profileID : nil)
            let adoption = downloadStore.adoptCompatDownloads(from: old, toServer: serverID, profileID: target)
            adoptions[userID] = adoption
            if !adoption.kept.isEmpty {
                retries.append(.init(compatServerID: compatID, compatUserID: userID, nativeServerID: serverID,
                                     targetProfileID: target, attempts: 0))
            }
        }
        if !retries.isEmpty {
            siloCompatStore.pendingDownloadMoves += retries
            refreshCompatDownloadRedirects()
        }
        if !adoptions.isEmpty {
            // Unfinished ones cannot finish: the compat record and its token are going. A finished
            // one that failed to move keeps its folder.
            Task { [weak self] in
                await self?.downloadManager?.cancelTasks(serverID: compatID, userID: nil)
                self?.downloadStore.discardCompatLeftovers(compatServerID: compatID, adoptions: adoptions)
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
        let left = pending.compatProfiles.count - pairs.count
        sessionNote("moved \(compatID.prefix(8)) to Silo \(serverID.prefix(8)): \(pairs.count) profile(s) carried, \(left) without a native namesake left behind.")
    }

    /// Downloads still waiting in a compat folder are listed for the profile they are meant for.
    func refreshCompatDownloadRedirects() {
        var redirects: [ProfileKey: [ProfileKey]] = [:]
        for entry in siloCompatStore.pendingDownloadMoves {
            guard let target = entry.targetProfileID else { continue }
            redirects[ProfileKey(serverID: entry.nativeServerID, userID: target), default: []]
                .append(ProfileKey(serverID: entry.compatServerID, userID: entry.compatUserID))
        }
        downloadStore.setCompatRedirects(redirects)
    }

    /// From the foreground work: tries the moves that failed again, a bounded number of times. A
    /// folder that moved completely leaves; one that keeps failing stays listed for its target.
    func retryCompatDownloadMoves() {
        var entries = siloCompatStore.pendingDownloadMoves
        guard !entries.isEmpty else { return }
        for index in entries.indices.reversed() where entries[index].attempts < SiloCompatMoveStore.maxAttempts {
            let entry = entries[index]
            let old = ProfileKey(serverID: entry.compatServerID, userID: entry.compatUserID)
            let result = downloadStore.adoptCompatDownloads(from: old, toServer: entry.nativeServerID,
                                                            profileID: entry.targetProfileID)
            if result.kept.isEmpty {
                entries.remove(at: index)
                downloadStore.discardCompatProfile(old)
            } else {
                entries[index].attempts += 1
                sessionNote("\(result.kept.count) download(s) of \(entry.compatServerID.prefix(8)) still not moved, attempt \(entries[index].attempts).")
            }
        }
        siloCompatStore.pendingDownloadMoves = entries
        refreshCompatDownloadRedirects()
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
