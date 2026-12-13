import Foundation

/// Servers this device never reads video from before Play (Sodalite#277). A server that emulates
/// the Jellyfin API and fetches each stream on demand can spend an indexer grab or a download quota
/// on the few megabytes a detail page warms.
///
/// Device-local, like the server list's other switches. Kept when a server is removed, so adding it
/// again does not warm once before the viewer gets to switch it off.
final class StreamPreloadPreferences {
    private static let key = "streamPreloadOffServers"
    private let defaults: UserDefaults

    init(defaults: UserDefaults) { self.defaults = defaults }

    /// True unless switched off for this server. An unknown server preloads, as before.
    func preloads(serverID: String?) -> Bool {
        guard let serverID else { return true }
        return !offServerIDs.contains(serverID)
    }

    func setPreloads(_ preloads: Bool, serverID: String) {
        var ids = offServerIDs
        if preloads { ids.remove(serverID) } else { ids.insert(serverID) }
        defaults.set(ids.sorted(), forKey: Self.key)
    }

    private var offServerIDs: Set<String> {
        Set(defaults.stringArray(forKey: Self.key) ?? [])
    }
}
