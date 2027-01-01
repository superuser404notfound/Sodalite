import Foundation

/// Seerr has no batch status endpoint, so a status refresh refetches the shown pages and moves only
/// `mediaInfo` onto the cards already there: same order, so scroll position and tvOS focus hold.
enum SeerrMediaStatusMerge {
    /// nil when no badge changes, so an unchanged row is not reassigned. A title missing from
    /// `fresh` keeps its badge: dropping out of trending says nothing about its status.
    static func patched(_ items: [SeerrMedia], with fresh: [SeerrMedia]) -> [SeerrMedia]? {
        let latest = Dictionary(fresh.map { ($0.stableKey, $0.mediaInfo) }, uniquingKeysWith: { first, _ in first })
        var changed = false
        let result = items.map { media -> SeerrMedia in
            guard let info = latest[media.stableKey], info != media.mediaInfo else { return media }
            changed = true
            var patched = media
            patched.mediaInfo = info
            return patched
        }
        return changed ? result : nil
    }
}

enum CatalogStatusRefreshPolicy {
    static let staleSeconds = PageRefreshPolicy.staleSeconds
    static let rowsSeconds: TimeInterval = 3600

    static func rowsAreOld(loadedAt: Date?, now: Date) -> Bool {
        loadedAt.map { now.timeIntervalSince($0) > rowsSeconds } ?? false
    }

    /// Hidden wins, as in Home's gate: no fan-out next to a running player (Sodalite#12). Never
    /// synced means the first load is still in flight.
    static func shouldRefresh(syncedAt: Date?, dirty: Bool, hidden: Bool, now: Date) -> Bool {
        guard !hidden, let syncedAt else { return false }
        return dirty || now.timeIntervalSince(syncedAt) > staleSeconds
    }
}
