import Foundation
import Observation

/// The on-disk truth of the downloads (Sodalite#81). Everything offline reads this and nothing else.
/// `items` holds the ACTIVE profile only, so a profile never sees another profile's downloads.
@MainActor @Observable
final class DownloadStore {
    let paths: DownloadPaths
    private(set) var activeProfile: ProfileKey?
    private(set) var items: [String: DownloadedItem] = [:]
    /// Compat profile folders whose finished downloads did not move yet, listed for the native
    /// profile they are meant for (`DependencyContainer.retryCompatDownloadMoves`).
    @ObservationIgnored private var compatRedirects: [ProfileKey: [ProfileKey]] = [:]

    @ObservationIgnored private let fileManager = FileManager.default

    init(paths: DownloadPaths) {
        self.paths = paths
    }

    func activate(_ profile: ProfileKey?) {
        activeProfile = profile
        items = profile.map(loadItems(of:)) ?? [:]
    }

    func item(_ itemID: String) -> DownloadedItem? { items[itemID] }

    func completedItem(_ itemID: String) -> DownloadedItem? {
        guard let item = items[itemID], item.manifest.state == .complete || item.manifest.state == .missingOnServer,
              let media = item.mediaURL, fileManager.fileExists(atPath: media.path) else { return nil }
        return item
    }

    /// Writes into `profile`'s directory, the active profile when nil. A download the server already
    /// registered is written even when another profile took over meanwhile, so its entry is not lost.
    @discardableResult
    func create(_ manifest: DownloadManifest, snapshot: DownloadSnapshot, profile: ProfileKey? = nil) throws -> DownloadedItem {
        guard let profile = profile ?? activeProfile else { throw CocoaError(.fileWriteNoPermission) }
        try ensureRoot()
        let directory = paths.itemDirectory(serverID: profile.serverID, userID: profile.userID, itemID: manifest.itemID)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(snapshot).write(to: directory.appendingPathComponent(DownloadPaths.snapshotName), options: .atomic)
        try write(manifest, to: directory)
        let item = DownloadedItem(manifest: manifest, snapshot: snapshot, directory: directory)
        if profile == activeProfile { items[manifest.itemID] = item }
        return item
    }

    /// The one rewrite a server-managed download's snapshot gets, once its file is prepared. By path,
    /// like `updateManifest`.
    func replaceSnapshot(serverID: String, userID: String, itemID: String, with snapshot: DownloadSnapshot) throws {
        let dir = paths.itemDirectory(serverID: serverID, userID: userID, itemID: itemID)
        guard fileManager.fileExists(atPath: dir.appendingPathComponent(DownloadPaths.manifestName).path) else { return }
        try JSONEncoder().encode(snapshot).write(to: dir.appendingPathComponent(DownloadPaths.snapshotName), options: .atomic)
        if activeProfile?.serverID == serverID, activeProfile?.userID == userID, var item = items[itemID] {
            item.snapshot = snapshot
            items[itemID] = item
        }
    }

    func update(itemID: String, _ mutate: (inout DownloadManifest) -> Void) throws {
        guard var item = items[itemID] else { return }
        mutate(&item.manifest)
        try write(item.manifest, to: item.directory)
        items[itemID] = item
    }

    /// The profile folders under a server, by folder name.
    func profileIDs(serverID: String) -> [String] {
        children(of: paths.serverDirectory(serverID: serverID)).map(\.lastPathComponent)
    }

    /// What one compat profile's move left in its folder.
    struct CompatAdoption: Equatable, Sendable {
        var unfinished: [String] = []
        /// Finished downloads that stayed: the move failed, or the target already held the item.
        var kept: [String] = []
    }

    /// Moves a compat profile's finished downloads to the native server it became (spec 5.8): under
    /// `profileID`, or with nil into a holding folder under the server that no profile lists. They
    /// keep playing offline. Their item ids are the compat layer's, which the native API does not
    /// know, so the compat server stays their origin: with no session for it, the progress sync and
    /// the server recheck skip them.
    @discardableResult
    func adoptCompatDownloads(from old: ProfileKey, toServer serverID: String, profileID: String?) -> CompatAdoption {
        let source = paths.profileDirectory(serverID: old.serverID, userID: old.userID)
        let targetRoot = profileID.map { paths.profileDirectory(serverID: serverID, userID: $0) }
            ?? paths.compatHoldingDirectory(serverID: serverID, compatUserID: old.userID)
        var result = CompatAdoption()
        for child in children(of: source) {
            let itemID = child.lastPathComponent
            guard var manifest = manifest(serverID: old.serverID, userID: old.userID, itemID: itemID) else { continue }
            guard manifest.state == .complete || manifest.state == .missingOnServer else {
                result.unfinished.append(manifest.itemID)
                continue
            }
            let target = targetRoot.appendingPathComponent(DownloadPaths.component(manifest.itemID), isDirectory: true)
            guard !fileManager.fileExists(atPath: target.path) else {
                result.kept.append(manifest.itemID)
                continue
            }
            do {
                try fileManager.createDirectory(at: targetRoot, withIntermediateDirectories: true)
                try fileManager.moveItem(at: child, to: target)
            } catch {
                result.kept.append(manifest.itemID)
                LogTap.shared.note("[downloads] \(manifest.itemID) could not move off the compat layer: \(Self.describe(error))")
                continue
            }
            if manifest.originServerID == nil {
                manifest.originServerID = old.serverID
                manifest.originUserID = old.userID
            }
            manifest.compatMoveNotice = true
            try? write(manifest, to: target)
        }
        if let active = activeProfile, active.serverID == serverID { items = loadItems(of: active) }
        return result
    }

    /// After the move: unfinished downloads go, and the compat server's folder goes once nothing
    /// finished is left in it.
    func discardCompatLeftovers(compatServerID: String, adoptions: [String: CompatAdoption]) {
        for (userID, adoption) in adoptions {
            for itemID in adoption.unfinished {
                try? removeIfPresent(paths.itemDirectory(serverID: compatServerID, userID: userID, itemID: itemID))
            }
        }
        if adoptions.values.allSatisfy({ $0.kept.isEmpty }) {
            try? removeIfPresent(paths.serverDirectory(serverID: compatServerID))
        }
    }

    @discardableResult
    func adoptCompatDownloads(from old: ProfileKey, to new: ProfileKey) -> CompatAdoption {
        adoptCompatDownloads(from: old, toServer: new.serverID, profileID: new.userID)
    }

    func setCompatRedirects(_ redirects: [ProfileKey: [ProfileKey]]) {
        guard redirects != compatRedirects else { return }
        compatRedirects = redirects
        if let active = activeProfile { items = loadItems(of: active) }
    }

    /// A compat profile folder whose finished downloads all moved: what is left is unfinished.
    /// The compat server's folder goes with its last profile.
    func discardCompatProfile(_ old: ProfileKey) {
        try? removeIfPresent(paths.profileDirectory(serverID: old.serverID, userID: old.userID))
        let server = paths.serverDirectory(serverID: old.serverID)
        if children(of: server).isEmpty { try? removeIfPresent(server) }
    }

    /// The row has said it once.
    func acknowledgeCompatMoveNotice(itemID: String) {
        guard items[itemID]?.manifest.compatMoveNotice != nil else { return }
        try? update(itemID: itemID) { $0.compatMoveNotice = nil }
    }

    /// The manifest of any profile's item, read from disk. Background session events arrive for
    /// whichever profile started the task, and often while no profile is active at all (a relaunch
    /// in the background has no scene), so they resolve by path, never through `items`.
    func manifest(serverID: String, userID: String, itemID: String) -> DownloadManifest? {
        let dir = paths.itemDirectory(serverID: serverID, userID: userID, itemID: itemID)
        guard let data = try? Data(contentsOf: dir.appendingPathComponent(DownloadPaths.manifestName)) else { return nil }
        return try? JSONDecoder().decode(DownloadManifest.self, from: data)
    }

    /// Read-modify-write of any profile's manifest on disk; the in-memory copy follows when that
    /// profile is the active one.
    func updateManifest(serverID: String, userID: String, itemID: String, _ mutate: (inout DownloadManifest) -> Void) throws {
        let dir = paths.itemDirectory(serverID: serverID, userID: userID, itemID: itemID)
        guard var manifest = manifest(serverID: serverID, userID: userID, itemID: itemID) else { return }
        mutate(&manifest)
        try write(manifest, to: dir)
        if activeProfile?.serverID == serverID, activeProfile?.userID == userID, var item = items[itemID] {
            item.manifest = manifest
            items[itemID] = item
        }
    }

    /// The finished media file of an item, whatever its extension, if it arrived.
    func mediaFile(serverID: String, userID: String, itemID: String) -> URL? {
        let dir = paths.itemDirectory(serverID: serverID, userID: userID, itemID: itemID)
        let children = (try? fileManager.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return children.first { $0.deletingPathExtension().lastPathComponent == "media" }
    }

    func delete(itemID: String) throws {
        guard let item = items.removeValue(forKey: itemID) else { return }
        try removeIfPresent(item.directory)
    }

    func deleteProfile(serverID: String, userID: String) throws {
        try removeIfPresent(paths.profileDirectory(serverID: serverID, userID: userID))
        if activeProfile?.serverID == serverID, activeProfile?.userID == userID { items = [:] }
    }

    func deleteServer(serverID: String) throws {
        try removeIfPresent(paths.serverDirectory(serverID: serverID))
        if activeProfile?.serverID == serverID { items = [:] }
    }

    func deleteAll() throws {
        try removeIfPresent(paths.root)
        items = [:]
    }

    /// An item on disk under whichever profile downloaded it.
    nonisolated struct StoredItem: Hashable, Sendable {
        let serverID: String
        let userID: String
        let itemID: String
    }

    /// Items of any profile that came from `serverID` through a combined Home (Sodalite#202). They
    /// live under the profile that downloaded them, so the server's own directory does not hold them.
    func originItems(serverID: String) -> [StoredItem] {
        var result: [StoredItem] = []
        for server in children(of: paths.root) {
            for profile in children(of: server) {
                for item in children(of: profile) {
                    guard let data = try? Data(contentsOf: item.appendingPathComponent(DownloadPaths.manifestName)),
                          let manifest = try? JSONDecoder().decode(DownloadManifest.self, from: data),
                          manifest.originServerID == serverID else { continue }
                    result.append(StoredItem(serverID: server.lastPathComponent, userID: profile.lastPathComponent,
                                             itemID: manifest.itemID))
                }
            }
        }
        return result
    }

    func delete(_ stored: [StoredItem]) {
        for item in stored {
            try? removeIfPresent(paths.itemDirectory(serverID: item.serverID, userID: item.userID, itemID: item.itemID))
            if activeProfile?.serverID == item.serverID, activeProfile?.userID == item.userID {
                items[item.itemID] = nil
            }
        }
    }

    func usage(of stored: [StoredItem]) -> Usage {
        stored.reduce(Usage(items: 0, bytes: 0)) { total, item in
            let one = measure(paths.itemDirectory(serverID: item.serverID, userID: item.userID, itemID: item.itemID), depth: 0)
            return Usage(items: total.items + one.items, bytes: total.bytes + one.bytes)
        }
    }

    struct Usage: Equatable, Sendable {
        var items: Int
        var bytes: Int64
    }

    func usage(serverID: String, userID: String) -> Usage {
        measure(paths.profileDirectory(serverID: serverID, userID: userID), depth: 1)
    }

    func usage(serverID: String) -> Usage {
        measure(paths.serverDirectory(serverID: serverID), depth: 2)
    }

    func totalUsage() -> Usage {
        measure(paths.root, depth: 3)
    }

    // MARK: - Private

    private func loadItems(of profile: ProfileKey) -> [String: DownloadedItem] {
        let dir = paths.profileDirectory(serverID: profile.serverID, userID: profile.userID)
        var result: [String: DownloadedItem] = [:]
        // Waiting compat folders first, so the profile's own copy of an item wins.
        let waiting = (compatRedirects[profile] ?? []).flatMap { compat in
            children(of: paths.profileDirectory(serverID: compat.serverID, userID: compat.userID)).map { ($0, Optional(compat)) }
        }
        for (child, compat) in waiting + children(of: dir).map({ ($0, ProfileKey?.none) }) {
            // A directory holding neither file is not a download (a stray folder, a half-made one).
            guard let manifestData = try? Data(contentsOf: child.appendingPathComponent(DownloadPaths.manifestName)),
                  let snapshotData = try? Data(contentsOf: child.appendingPathComponent(DownloadPaths.snapshotName))
            else { continue }
            // Files that do not decode leave the download out of the list while its bytes still
            // count as used, so the log has to say which one and why.
            var manifest: DownloadManifest
            let snapshot: DownloadSnapshot
            do {
                manifest = try JSONDecoder().decode(DownloadManifest.self, from: manifestData)
            } catch {
                LogTap.shared.note("[downloads] manifest of \(child.lastPathComponent) unreadable: \(Self.describe(error))")
                continue
            }
            if let compat {
                // Only finished ones are waiting to move, and they belong to the compat server: the
                // native API does not know their ids, so nothing syncs them.
                guard manifest.state == .complete || manifest.state == .missingOnServer else { continue }
                if manifest.originServerID == nil {
                    manifest.originServerID = compat.serverID
                    manifest.originUserID = compat.userID
                }
            }
            do {
                snapshot = try JSONDecoder().decode(DownloadSnapshot.self, from: snapshotData)
            } catch {
                LogTap.shared.note("[downloads] snapshot of \(manifest.itemID) unreadable: \(Self.describe(error))")
                continue
            }
            result[manifest.itemID] = DownloadedItem(manifest: manifest, snapshot: snapshot, directory: child)
        }
        return result
    }

    /// The error's kind and the field path, never a value from the file.
    private static func describe(_ error: Error) -> String {
        guard let decoding = error as? DecodingError else { return String(describing: type(of: error)) }
        let (kind, context): (String, DecodingError.Context?) = switch decoding {
        case .keyNotFound(let key, let context): ("keyNotFound \(key.stringValue)", context)
        case .typeMismatch(_, let context): ("typeMismatch", context)
        case .valueNotFound(_, let context): ("valueNotFound", context)
        case .dataCorrupted(let context): ("dataCorrupted", context)
        @unknown default: ("DecodingError", nil)
        }
        let path = context?.codingPath.map { $0.intValue.map(String.init) ?? $0.stringValue }.joined(separator: ".") ?? ""
        return path.isEmpty ? "DecodingError.\(kind)" : "DecodingError.\(kind) at \(path)"
    }

    private func children(of url: URL) -> [URL] {
        (try? fileManager.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
    }

    private func write(_ manifest: DownloadManifest, to directory: URL) throws {
        try JSONEncoder().encode(manifest).write(to: directory.appendingPathComponent(DownloadPaths.manifestName), options: .atomic)
    }

    private func ensureRoot() throws {
        var root = paths.root
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try root.setResourceValues(values)
    }

    private func removeIfPresent(_ url: URL) throws {
        guard fileManager.fileExists(atPath: url.path) else { return }
        try fileManager.removeItem(at: url)
    }

    /// Items are the directories `depth` levels below `url` that hold a manifest.
    private func measure(_ url: URL, depth: Int) -> Usage {
        var usage = Usage(items: 0, bytes: 0)
        guard let walker = fileManager.enumerator(at: url, includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey]) else { return usage }
        for case let file as URL in walker {
            let values = try? file.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey])
            guard values?.isRegularFile == true else { continue }
            usage.bytes += Int64(values?.totalFileAllocatedSize ?? 0)
            if file.lastPathComponent == DownloadPaths.manifestName,
               walker.level == depth + 1 { usage.items += 1 }
        }
        return usage
    }
}
