import Foundation

/// How the guide, the channel list and the player's zap lineup page through `/LiveTv/Channels`.
///
/// There is no cap on the set. IPTV playlists run to tens of thousands of entries, and a cap of 2000
/// hid every channel past it from the guide, the search and the favourites button (one playlist kept
/// the channels its owner watches between numbers 14000 and 20000). Search and the zap neighbours
/// need the whole set anyway.
struct LiveChannelPaging {
    /// Small, so the first rows render as quickly as before.
    static let firstPageSize = 200
    /// The rest in bigger steps: 20000 channels are 20 requests instead of 100.
    static let pageSize = 1000
    /// Only a runaway guard for a server that never sends a short page. Far above any real playlist.
    static let ceiling = 200_000

    private(set) var startIndex = 0
    private(set) var isComplete = false
    private var seenIDs: Set<String> = []
    private var pagesWithNothingNew = 0

    /// The `Limit` for the next request.
    var limit: Int { startIndex == 0 ? Self.firstPageSize : Self.pageSize }

    /// Books a page that was requested with `limit` and returns the channels in it not seen before,
    /// which is what the caller appends. A channel can arrive twice when the server's list shifts
    /// between two requests, and a repeated id would give the guide two rows with one identity.
    ///
    /// A short page ends the set. So do two pages in a row that bring nothing new: a server that
    /// ignores `StartIndex` answers every request with the first page, and the loop would otherwise
    /// only stop at the ceiling. One such page is not enough, a list that shifted far enough between
    /// two requests can produce one and still has channels after it.
    mutating func record(_ page: LiveTvChannelsResponse, requestedLimit: Int) -> [JellyfinChannel] {
        startIndex += page.pageCount
        let fresh = page.items.filter { seenIDs.insert($0.id).inserted }
        if !page.items.isEmpty && fresh.isEmpty {
            pagesWithNothingNew += 1
        } else {
            pagesWithNothingNew = 0
        }
        if page.pageCount < requestedLimit || pagesWithNothingNew >= 2 || startIndex >= Self.ceiling {
            isComplete = true
        }
        return fresh
    }
}
