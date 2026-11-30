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

    init(id: String, revision: Int, preparingSince: Date? = nil, packaged: Bool? = nil) {
        self.id = id
        self.revision = revision
        self.preparingSince = preparingSince
        self.packaged = packaged
    }

    private enum CodingKeys: String, CodingKey { case id, revision, preparingSince, packaged }

    /// Only the id is required, so a field a later build adds or reshapes never costs the download.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        revision = container.lenient(Int.self, forKey: .revision) ?? 1
        preparingSince = container.lenient(Date.self, forKey: .preparingSince)
        packaged = container.lenient(Bool.self, forKey: .packaged)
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

enum ServerDownloadTransfer: Sendable {
    case started, finished
}

/// A backend whose server registers and prepares downloads itself. Production is
/// `SiloDownloadBackend`.
@MainActor
protocol ManagedDownloadBackend: DownloadBackend {
    /// Asks the server afresh whether this account may download now.
    func downloadAvailability() async -> DownloadAvailability
    /// The one registration request. Never retried, here or by the caller: the server keeps no
    /// receipt of it, so a replay after an uncertain answer could register a second entry.
    func register(item: MediaItem, quality: StreamingQuality, versionID: String?) async throws -> ServerDownloadEntry
    /// The entry as the registry holds it now; nil when the registry no longer has it.
    func entry(id: String) async throws -> ServerDownloadEntry?
    /// The server cleaned up a prepared file the device still needs.
    func prepareAgain(id: String) async throws -> ServerDownloadEntry
    func package(id: String, base: MediaVersion) async throws -> ServerDownloadPackage
    func assetData(path: String) async throws -> Data
    /// The file request for the background session, nil until the address proved itself.
    func fileRequest(id: String) -> URLRequest?
    func report(_ transfer: ServerDownloadTransfer, ref: ServerDownloadRef, at date: Date) async
    func unregister(id: String) async
}
