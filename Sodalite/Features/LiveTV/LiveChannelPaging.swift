import Foundation

/// How the guide, the channel list and the player's zap lineup page through `/LiveTv/Channels`.
///
/// There is no cap on the set. IPTV playlists run to tens of thousands of entries, and a cap of 2000
/// hid every channel past it from the guide, the search and the favourites button (one playlist kept
/// the channels its owner watches between numbers 14000 and 20000). Search and the zap neighbours
/// need the whole set anyway.
struct LiveChannelPaging {
    /// Every page is this size. Jellyfin looks up the current program of each channel in a page
    /// (`AddCurrentProgram`), and on a 20k-channel playlist the pages of 1000 this used to ask for
    /// stopped loading after a few hundred channels.
    static let pageSize = 200
    /// A failed page is asked again at half the size, down to this.
    static let smallestPageSize = 50
    /// Failed attempts in a row before the loop gives up and reports the error.
    static let attemptsPerPage = 3
    /// Only a runaway guard for a server that never sends a short page. Far above any real playlist.
    static let ceiling = 200_000

    private(set) var startIndex = 0
    private(set) var isComplete = false
    /// The `Limit` for the next request. Halved after a failed request and kept there: a server that
    /// was too slow for one page is as slow for the next.
    private(set) var limit = Self.pageSize
    private var seenIDs: Set<String> = []
    private var pagesWithNothingNew = 0
    private var failuresInARow = 0

    /// Books a page that was requested with `limit` and returns the channels in it not seen before,
    /// which is what the caller appends. A channel can arrive twice when the server's list shifts
    /// between two requests, and a repeated id would give the guide two rows with one identity.
    ///
    /// A short page ends the set, unless the server's `TotalRecordCount` says more channels follow:
    /// a server that hands out fewer than asked for must not end it early. The total never ends the
    /// set on its own, since a total that is too small would cut the tail off without an error. An
    /// empty page always ends it. So do two pages in a row that bring nothing new: a server that
    /// ignores `StartIndex` answers every request with the first page, and the loop would otherwise
    /// only stop at the ceiling. One such page is not enough, a list that shifted far enough between
    /// two requests can produce one and still has channels after it.
    mutating func record(_ page: ChannelPage, requestedLimit: Int) -> [Channel] {
        failuresInARow = 0
        startIndex += page.pageCount
        let fresh = page.items.filter { seenIDs.insert($0.id).inserted }
        if !page.items.isEmpty && fresh.isEmpty {
            pagesWithNothingNew += 1
        } else {
            pagesWithNothingNew = 0
        }
        let moreToCome = page.totalRecordCount.map { startIndex < $0 } ?? false
        let reachedEnd = page.pageCount < requestedLimit && !moreToCome
        if reachedEnd || page.pageCount == 0 || pagesWithNothingNew >= 2 || startIndex >= Self.ceiling {
            isComplete = true
        }
        return fresh
    }

    /// Books a failed request. True when the caller should ask for the same page again (at half the
    /// size), false when it should stop and show the error. The count starts over after a success
    /// and after giving up, so the user's own retry gets the same attempts.
    ///
    /// Only a server that already answered a page is retried, and only for a failure that can pass
    /// (timeout, dropped connection, 5xx). A server that is down or refuses the token shows its
    /// error after the first attempt, as before, instead of after three.
    mutating func recordFailure(_ error: Error) -> Bool {
        guard startIndex > 0, Self.isTransient(error) else { return false }
        failuresInARow += 1
        guard failuresInARow < Self.attemptsPerPage else {
            failuresInARow = 0
            return false
        }
        limit = max(Self.smallestPageSize, limit / 2)
        return true
    }

    static func isTransient(_ error: Error) -> Bool {
        switch error {
        case let urlError as URLError:
            return [.timedOut, .networkConnectionLost].contains(urlError.code)
        case APIError.timeout:
            return true
        case APIError.httpError(let status, _):
            return (500..<600).contains(status)
        case APIError.networkError(let underlying):
            return isTransient(underlying)
        default:
            return false
        }
    }
}
