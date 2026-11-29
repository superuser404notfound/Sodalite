import Foundation

/// The session a cached entry belongs to. Entries are items fetched under one server's token with one profile's library permissions and watched flags, so every read and write carries one: an unscoped key hands one session's results to the next, and a genre keyed by name ("Action") is literally the same file on two servers.
nonisolated struct CacheIdentity: Hashable, Sendable {
    let serverID: String
    let userID: String
}

/// A tile's cache key together with the session it belongs to. They travel as one value so a grid cannot be handed a key without the scope that makes it correct.
nonisolated struct FilterCacheScope: Hashable, Sendable {
    let key: String
    let identity: CacheIdentity
}

/// Persistent stale-while-revalidate cache for home + catalog filter-tile result sets plus Home's own row set (three slices: homeFilterItems, catalogPage, homeFeed), scoped per `CacheIdentity`. Backed by per-key JSON in `Library/Caches/FilterCache/`, NOT UserDefaults: tvOS caps CFPreferences at 1MB/domain and a populated provider tile (50+ item blobs) overflows it, SIGABRT inside `defaults.set` on first write. `nonisolated` + `@unchecked Sendable` (whole-file atomic IO, only the directory pointer is shared) so the trim can run off the main actor and precompute fan-outs can write without a hop; reads are synchronous so views can hydrate `@State` from `init()` in one render pass, while the shared instance queues its writes (see `writesAsynchronously`).
nonisolated final class FilterCache: @unchecked Sendable {
    static let shared = FilterCache()

    private let directory: URL

    /// Writes leave the caller's thread when set. Home and the library grids store their rows from
    /// MainActor, and the encode plus the atomic rename cost tens of milliseconds there on the first
    /// open of a tab (measured in a tvOS simulator trace). Off in tests that inspect the directory
    /// right after a write.
    private let writesAsynchronously: Bool
    /// One serial queue, so two writes to one file land in the order they were made.
    private let ioQueue = DispatchQueue(label: "de.superuser404.Sodalite.FilterCache", qos: .utility)
    /// Values queued for disk but not written yet. A read checks here first, so a caller that writes
    /// and reads back in one pass still sees its own value.
    private let pendingLock = NSLock()
    private var pending: [URL: (generation: Int, value: any Sendable)] = [:]
    private var generation = 0

    /// Filename layout marker: `<format>.<slice>.<serverID>.<userID>.<encoded key>.json`. Bumping it makes every older file unparseable, which is what `migrateAndTrim` deletes, so a format change needs neither a migration flag nor a version inside the JSON.
    /// Version 3 stores libraries as `MediaLibrary`, which a v2 home feed does not decode into.
    /// Version 4 stores items as `MediaItem`, the app's own shape instead of the Jellyfin one.
    /// Version 5 stores the item's tracks, versions, chapters and trickplay in their own shapes too.
    private static let format = "v5"
    private static let homeItemsSlice = "homeItems"
    private static let catalogSlice = "catalog"
    private static let homeFeedSlice = "homeFeed"
    /// The feed is one entry per identity rather than one per tile, so its key segment is a constant. It still travels through the same filename layout, which is what puts it under the identity trim and both evictions without a line of its own.
    private static let homeFeedKey = "rows"

    /// How many identities keep entries. Removing the bulk wipes means the directory grows per identity instead of being emptied on every switch; one identity is bounded (~20 genre tiles, ~32 provider tiles, a few library grids and catalog pages), so a bound on identities is a bound on the directory. The number is a starting point, not a measurement. A size bound, not an expiry policy: entries stay valid until overwritten.
    static let identityLimit = 10

    // No timestamps (no expiry policy; refresh replaces wholesale); decode tolerates old files carrying a dropped `lastFetched`.
    private struct HomeItemsEntry: Codable, Sendable {
        let items: [MediaItem]
    }

    private struct HomeFeedEntry: Codable, Sendable {
        let rows: [HomeRowData]
        /// Optional because entries written before the library list joined the feed carry no such
        /// key, and a required one would throw the whole shelf away on the first launch after an
        /// update, which is the one launch this cache exists for.
        let libraries: [MediaLibrary]?
    }

    struct CatalogEntry: Codable, Sendable {
        let items: [SeerrMedia]
        let totalPages: Int
    }

    convenience init() {
        let caches = FileManager.default.urls(
            for: .cachesDirectory, in: .userDomainMask
        ).first ?? URL(fileURLWithPath: NSTemporaryDirectory())
        self.init(
            directory: caches.appendingPathComponent("FilterCache", isDirectory: true),
            writesAsynchronously: true
        )
    }

    init(directory: URL, writesAsynchronously: Bool = false) {
        self.directory = directory
        self.writesAsynchronously = writesAsynchronously
        try? FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true
        )
    }

    // MARK: - Filenames

    private func fileURL(slice: String, key: String, identity: CacheIdentity) -> URL {
        // Only the caller's key is encoded, and "." is deliberately out of the allowed set: it separates the segments, and a genre name carrying one ("Marvel Studios 2.0") would otherwise be indistinguishable from an identity boundary. A "/" ("Action/Adventure") would become a path separator and the write would fail inside try? into a permanent silent cache miss, so encoding is required either way.
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let safeKey = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
        // Server and user ids are Jellyfin GUIDs: no separator, nothing to encode. A backend handing out ids that need encoding would break the parse below, not just the filename.
        let name = [Self.format, slice, identity.serverID, identity.userID, safeKey]
            .joined(separator: ".")
        return directory.appendingPathComponent(name).appendingPathExtension("json")
    }

    /// The identity a file belongs to, or nil when it predates the current filename format. The key is the only segment that may hold anything, and it is encoded without ".", so exactly four separators precede it.
    private static func identity(ofFileNamed name: String) -> CacheIdentity? {
        let stem = name.hasSuffix(".json") ? String(name.dropLast(5)) : name
        let parts = stem.split(separator: ".", maxSplits: 4, omittingEmptySubsequences: false)
        guard parts.count == 5, parts[0] == format,
              !parts[2].isEmpty, !parts[3].isEmpty
        else { return nil }
        return CacheIdentity(serverID: String(parts[2]), userID: String(parts[3]))
    }

    // MARK: - IO

    private func read<T: Decodable>(_ type: T.Type, slice: String, key: String, identity: CacheIdentity) -> T? {
        let url = fileURL(slice: slice, key: key, identity: identity)
        if let queued = pendingValue(for: url) as? T { return queued }
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    private func write<T: Encodable & Sendable>(_ value: T, slice: String, key: String, identity: CacheIdentity) {
        let url = fileURL(slice: slice, key: key, identity: identity)
        guard writesAsynchronously else {
            Self.store(value, at: url)
            return
        }
        pendingLock.lock()
        generation += 1
        let mine = generation
        pending[url] = (mine, value)
        pendingLock.unlock()
        ioQueue.async { [self] in
            Self.store(value, at: url)
            pendingLock.lock()
            if pending[url]?.generation == mine { pending[url] = nil }
            pendingLock.unlock()
        }
    }

    private static func store<T: Encodable>(_ value: T, at url: URL) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        // Atomic so a crash mid-flush keeps the prior file instead of a truncated blob that fails the next decode.
        try? data.write(to: url, options: .atomic)
    }

    private func pendingValue(for url: URL) -> (any Sendable)? {
        pendingLock.lock()
        defer { pendingLock.unlock() }
        return pending[url]?.value
    }

    /// Runs `body` after every queued write, and drops the queued values `dropping` matches so a
    /// read cannot bring back an entry that was just deleted.
    private func afterQueuedWrites<R>(dropping: (URL) -> Bool = { _ in false }, _ body: () -> R) -> R {
        ioQueue.sync {
            pendingLock.lock()
            pending = pending.filter { !dropping($0.key) }
            pendingLock.unlock()
            return body()
        }
    }

    /// Waits until every queued write is on disk.
    func flush() {
        ioQueue.sync {}
    }

    // MARK: - Home Smart Filter (resolved JellyfinItems)

    func homeFilterItems(filterKey: String, identity: CacheIdentity) -> [MediaItem]? {
        read(HomeItemsEntry.self, slice: Self.homeItemsSlice, key: filterKey, identity: identity)?.items
    }

    func setHomeFilterItems(_ items: [MediaItem], filterKey: String, identity: CacheIdentity) {
        write(HomeItemsEntry(items: items), slice: Self.homeItemsSlice, key: filterKey, identity: identity)
    }

    // MARK: - Home Feed (the row set Home paints)

    /// One identity's whole shelf: the fetched rows and the library list the My Media row offers.
    /// They travel together because they are painted together, and the list is the only part with
    /// no row of its own to carry it.
    nonisolated struct HomeFeed: Sendable {
        let rows: [HomeRowData]
        let libraries: [MediaLibrary]
    }

    /// What Home last showed this identity, so a launch or a switch onto this server paints its own
    /// shelf instead of a spinner (Sodalite#117). Sized by the row set, roughly 8 rows of 16 items,
    /// which is an order of magnitude under one populated provider tile; the library list adds a
    /// few hundred bytes.
    func homeFeed(identity: CacheIdentity) -> HomeFeed? {
        guard let entry = read(
            HomeFeedEntry.self, slice: Self.homeFeedSlice, key: Self.homeFeedKey, identity: identity
        ) else { return nil }
        return HomeFeed(rows: entry.rows, libraries: entry.libraries ?? [])
    }

    func setHomeFeed(_ rows: [HomeRowData], libraries: [MediaLibrary], identity: CacheIdentity) {
        write(
            HomeFeedEntry(rows: rows, libraries: libraries),
            slice: Self.homeFeedSlice, key: Self.homeFeedKey, identity: identity
        )
    }

    // MARK: - Catalog Filter Page 1

    func catalogPage(filterKey: String, identity: CacheIdentity) -> CatalogEntry? {
        read(CatalogEntry.self, slice: Self.catalogSlice, key: filterKey, identity: identity)
    }

    func setCatalogPage(_ items: [SeerrMedia], totalPages: Int, filterKey: String, identity: CacheIdentity) {
        write(
            CatalogEntry(items: items, totalPages: totalPages),
            slice: Self.catalogSlice, key: filterKey, identity: identity
        )
    }

    // MARK: - Invalidation

    /// Drops one profile's entries: the profile was removed, or its session ended.
    func evict(identity: CacheIdentity) {
        removeEntries { $0 == identity }
    }

    /// Drops every profile's entries for one server. Deleting an item is a server-wide fact, and removing a server takes its profiles with it.
    func evict(serverID: String) {
        removeEntries { $0.serverID == serverID }
    }

    /// Bytes these entries occupy, for the Settings screen that shows what Sodalite keeps on this
    /// device (Sodalite#117). Summed over the files rather than tracked as the cache is written,
    /// because a counter kept alongside the directory is a second source of truth that drifts the
    /// first time anything else touches it, the system's own cache eviction included.
    ///
    /// Synchronous file IO like everything else here, so call it off the main actor.
    func diskUsage() -> Int {
        afterQueuedWrites { diskUsageNow() }
    }

    private func diskUsageNow() -> Int {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles]
        ) else { return 0 }
        return entries.reduce(0) { total, url in
            total + ((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
    }

    /// Clears every entry regardless of identity; the factory reset.
    func clearAll() {
        afterQueuedWrites(dropping: { _ in true }) { clearAllNow() }
    }

    private func clearAllNow() {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil
        ) else { return }
        for url in entries {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func removeEntries(matching predicate: (CacheIdentity) -> Bool) {
        afterQueuedWrites(dropping: { url in
            Self.identity(ofFileNamed: url.lastPathComponent).map(predicate) ?? false
        }) {
            removeEntriesNow(matching: predicate)
        }
    }

    private func removeEntriesNow(matching predicate: (CacheIdentity) -> Bool) {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil
        ) else { return }
        for url in entries {
            guard let identity = Self.identity(ofFileNamed: url.lastPathComponent),
                  predicate(identity)
            else { continue }
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Deletes files written before the current filename format, then keeps the `identityLimit` most recently written identities. `survivor` is the identity being switched TO: it is about to be read, and its files can be older than the ones the session is leaving behind, so it always ranks first. Synchronous file IO, so call it off the main actor.
    func migrateAndTrim(keeping survivor: CacheIdentity?) {
        afterQueuedWrites { migrateAndTrimNow(keeping: survivor) }
    }

    private func migrateAndTrimNow(keeping survivor: CacheIdentity?) {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        var byIdentity: [CacheIdentity: (urls: [URL], newest: Date)] = [:]
        for url in entries {
            guard let identity = Self.identity(ofFileNamed: url.lastPathComponent) else {
                // Predates the current filename format, so no reader can reach it again.
                try? FileManager.default.removeItem(at: url)
                continue
            }
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? .distantPast
            var bucket = byIdentity[identity] ?? (urls: [], newest: .distantPast)
            bucket.urls.append(url)
            bucket.newest = max(bucket.newest, modified)
            byIdentity[identity] = bucket
        }

        guard byIdentity.count > Self.identityLimit else { return }

        var ranked = byIdentity
            .sorted { lhs, rhs in
                if lhs.value.newest != rhs.value.newest { return lhs.value.newest > rhs.value.newest }
                // Identities written within one mtime granule must still rank deterministically, else a trim depends on dictionary order.
                return (lhs.key.serverID, lhs.key.userID) > (rhs.key.serverID, rhs.key.userID)
            }
            .map(\.key)
        if let survivor, let index = ranked.firstIndex(of: survivor) {
            ranked.remove(at: index)
            ranked.insert(survivor, at: 0)
        }
        for identity in ranked.dropFirst(Self.identityLimit) {
            for url in byIdentity[identity]?.urls ?? [] {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }
}
