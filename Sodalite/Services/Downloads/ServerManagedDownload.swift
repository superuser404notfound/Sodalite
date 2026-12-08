import Foundation

/// A download the server keeps in a registry of its own and prepares the file for (Silo's managed
/// downloads). The manifest stores this right after the server registered it, so a relaunch polls
/// the same entry again and never registers the title a second time.
struct ServerDownloadRef: Codable, Sendable, Equatable {
    let id: String
    var revision: Int
    /// When the current preparation began, so the 30 minute cap holds across a relaunch.
    var preparingSince: Date?
    /// The offline package (tracks, sidecars, artwork) landed and the snapshot was rewritten from it.
    /// Set once per download; a second preparation (an expired file) does not repeat it.
    var packaged: Bool?
    /// When a finished download was last compared with the registry (at most once a day).
    var checkedAt: Date?
    /// The server replaced the file (a new revision). The old file plays until the new one landed.
    var pendingRevision: Int?
    /// An administrator revoked the entry and the server leaves the copy to the device: it keeps
    /// playing and the row says so.
    var revoked: Bool?
    /// The server still holds a copy that goes once the file landed (Plex's queue item), and removing
    /// it has not succeeded yet. Retried with the registry check; nil for every other server.
    var cleanupPending: Bool?

    init(id: String, revision: Int, preparingSince: Date? = nil, packaged: Bool? = nil) {
        self.id = id
        self.revision = revision
        self.preparingSince = preparingSince
        self.packaged = packaged
    }

    private enum CodingKeys: String, CodingKey {
        case id, revision, preparingSince, packaged, checkedAt, pendingRevision, revoked, cleanupPending
    }

    /// Only the id is required, so a field a later build adds or reshapes never costs the download.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        revision = container.lenient(Int.self, forKey: .revision) ?? 1
        preparingSince = container.lenient(Date.self, forKey: .preparingSince)
        packaged = container.lenient(Bool.self, forKey: .packaged)
        checkedAt = container.lenient(Date.self, forKey: .checkedAt)
        pendingRevision = container.lenient(Int.self, forKey: .pendingRevision)
        revoked = container.lenient(Bool.self, forKey: .revoked)
        cleanupPending = container.lenient(Bool.self, forKey: .cleanupPending)
    }
}

enum ServerDownloadStatus: Sendable, Equatable {
    case preparing, ready, downloading, completed, failed, revoked, unknown

    /// The file can be fetched now.
    var isServable: Bool { self == .ready || self == .downloading || self == .completed }
}

/// One registry entry as the server answers it.
struct ServerDownloadEntry: Sendable, Equatable {
    let id: String
    let revision: Int
    let status: ServerDownloadStatus
    /// An estimate while the file is still being prepared.
    let fileSize: Int64?
    let versionID: String?
}

/// A subtitle the server hands out next to the file, fetched once and stored as a sidecar.
struct ServerDownloadSidecar: Sendable, Equatable {
    let track: MediaTrack
    /// Relative to the server's API root.
    let path: String
    let fileExtension: String
}

/// What the server says about the file it prepared: its tracks as they land on the device, the
/// sidecars and the artwork to fetch.
struct ServerDownloadPackage: Sendable {
    /// `base` is the version the catalog showed. An original keeps it; a remux or transcode is
    /// described by the server's own manifest instead.
    let source: MediaVersion
    let sidecars: [ServerDownloadSidecar]
    let artwork: [DownloadArtwork: String]
    let fileSize: Int64?
}

/// What a finished download leaves on its server, and how to remove it as the profile that
/// downloaded it, whichever server and profile are active when the file lands.
enum ServerCopyCleanup {
    /// The server keeps no copy to remove (Jellyfin, Silo), so the backend's own report runs.
    case notNeeded
    /// It keeps one, but that server or profile cannot be reached now. The next check tries again.
    case later
    /// Remove it now; true once the server no longer holds it.
    case now(@MainActor (ServerDownloadRef) async -> Bool)
}

enum ServerDownloadTransfer: Sendable {
    case started, finished
}

/// A backend whose server registers and prepares downloads itself. Production is
/// `SiloDownloadBackend` and `PlexDownloadBackend`.
@MainActor
protocol ManagedDownloadBackend: DownloadBackend {
    /// Asks the server afresh whether this account may download now.
    func downloadAvailability() async -> DownloadAvailability
    /// The one registration request. Never retried, here or by the caller: the server keeps no
    /// receipt of it, so a replay after an uncertain answer could register a second entry.
    func register(item: MediaItem, quality: StreamingQuality, versionID: String?) async throws -> ServerDownloadEntry
    /// Every entry of this device and profile in the registry.
    func entries() async throws -> [ServerDownloadEntry]
    /// One entry as the registry holds it now; nil when the registry no longer has it. The default
    /// reads `entries()`; a server that answers one item on its own route asks only that.
    func entry(id: String) async throws -> ServerDownloadEntry?
    /// The server cleaned up a prepared file the device still needs.
    func prepareAgain(id: String) async throws -> ServerDownloadEntry
    func package(id: String, base: MediaVersion) async throws -> ServerDownloadPackage
    func assetData(path: String) async throws -> Data
    /// The file request for the background session, nil until the address proved itself.
    func fileRequest(id: String) -> URLRequest?
    /// The same, after one authenticated call, so a token that expired while the app was away is
    /// refreshed before the background session sends it.
    func freshFileRequest(id: String) async -> URLRequest?
    /// A revoked entry asks the device to delete its copy (`revoked_removes_local`).
    var revokedRemovesLocal: Bool { get }
    /// File statuses that mean "not ready yet, ask the entry again" instead of a failure.
    var fileNotReadyStatuses: Set<Int> { get }
    func report(_ transfer: ServerDownloadTransfer, ref: ServerDownloadRef, at date: Date) async
    func unregister(id: String) async
}

extension ManagedDownloadBackend {
    func entry(id: String) async throws -> ServerDownloadEntry? {
        try await entries().first { $0.id == id }
    }

    var fileNotReadyStatuses: Set<Int> { [] }
}
