import Foundation

/// A grid page drawn from several servers at once: one cursor per server, a k-way merge in the
/// grid's sort order, the same title from two servers shown once (Sodalite#85). A server that
/// fails or misses its deadline drops out and the rest keep paging.
@MainActor
final class MergedPager {
    typealias Fetch = @MainActor @Sendable (_ startIndex: Int, _ limit: Int) async throws -> Page<MediaItem>

    struct Source {
        let serverID: String
        let isActive: Bool
        let fetch: Fetch
    }

    private struct Cursor {
        let source: Source
        var buffer: [MediaItem] = []
        var nextStart = 0
        var exhausted = false
        /// A page of this cursor has arrived once, so a later failure is a hiccup and not a dead server.
        var loaded = false
    }

    private var cursors: [Cursor]
    private let sort: LibrarySort
    private let pageSize: Int
    private let deadline: Duration
    private var emittedKeys = Set<String>()
    private(set) var failedServerIDs: [String] = []
    /// The last page ended early because the active server did not answer. Asking again at once would spin.
    private(set) var stalled = false

    init(sources: [Source], sort: LibrarySort, pageSize: Int, deadline: Duration = .seconds(4)) {
        self.cursors = sources.map { Cursor(source: $0) }
        self.sort = sort
        self.pageSize = pageSize
        self.deadline = deadline
    }

    var hasMore: Bool { cursors.contains { !$0.exhausted || !$0.buffer.isEmpty } }

    func nextPage() async -> [MediaItem] {
        var page: [MediaItem] = []
        stalled = false
        while page.count < pageSize {
            // The active server failing a later page ends this page early instead of letting the
            // grid continue on the secondaries alone and lose the active server for good (BRW-208).
            if await refill() {
                stalled = true
                break
            }
            guard let index = headIndex() else { break }
            let item = cursors[index].buffer.removeFirst()
            if let key = HomeMerger.dedupeKey(item), !emittedKeys.insert(key).inserted { continue }
            page.append(item)
        }
        return page
    }

    /// Every cursor that ran dry and is not exhausted fetches its next page, all at once, so the
    /// head comparison always sees one item from every server still in play. Returns true when the active server failed a page after its first one; it stays in play for a retry.
    private func refill() async -> Bool {
        let needy = cursors.indices.filter { cursors[$0].buffer.isEmpty && !cursors[$0].exhausted }
        guard !needy.isEmpty else { return false }
        let limit = pageSize
        let deadline = deadline
        let results = await withTaskGroup(of: (Int, Page<MediaItem>?).self) { group in
            for index in needy {
                let source = cursors[index].source
                let start = cursors[index].nextStart
                group.addTask {
                    let run: @MainActor @Sendable () async -> Page<MediaItem>? = { try? await source.fetch(start, limit) }
                    return (index, source.isActive ? await run() : await Deadline.race(deadline) { await run() } ?? nil)
                }
            }
            var collected: [Int: Page<MediaItem>?] = [:]
            for await (index, response) in group { collected[index] = response }
            return collected
        }
        var activeStalled = false
        for index in needy {
            guard let response = results[index] ?? nil else {
                if cursors[index].source.isActive, cursors[index].loaded {
                    activeStalled = true
                    continue
                }
                cursors[index].exhausted = true
                if !failedServerIDs.contains(cursors[index].source.serverID) {
                    failedServerIDs.append(cursors[index].source.serverID)
                }
                continue
            }
            let serverID = cursors[index].source.serverID
            cursors[index].buffer = response.items.map { item in
                var stamped = item
                if stamped.serverID == nil { stamped.serverID = serverID }
                return stamped
            }
            cursors[index].loaded = true
            cursors[index].nextStart += response.items.count
            if response.items.count < limit || response.total.map({ cursors[index].nextStart >= $0 }) == true {
                cursors[index].exhausted = true
            }
        }
        return activeStalled
    }

    private func headIndex() -> Int? {
        var best: Int?
        for index in cursors.indices where !cursors[index].buffer.isEmpty {
            guard let current = best else { best = index; continue }
            let candidate = cursors[index].buffer[0]
            let leader = cursors[current].buffer[0]
            if sort.orders(candidate, before: leader) == true { best = index }
        }
        return best
    }
}

extension MergedPager {
    /// One pager source per Home source, each running the grid's query with its own user.
    static func sources(from homeSources: [HomeSource], query: MediaQuery) -> [Source] {
        sources(from: homeSources) { _ in query }
    }

    /// Each server with a query of its own: a filter menu sends a genre or studio by id, and ids
    /// belong to one server (Sodalite#252). A server whose query is nil cannot match and is left out.
    static func sources(from homeSources: [HomeSource], query: (HomeSource) -> MediaQuery?) -> [Source] {
        homeSources.compactMap { source in
            guard let query = query(source) else { return nil }
            guard source.pagesByOffset else { return cursorSource(source, query: query) }
            return Source(serverID: source.serverID, isActive: source.isActive) { start, limit in
                var request = query
                request.page = .offset(start: start, limit: limit)
                return try await source.libraryService.getItems(userID: source.userID, query: request)
            }
        }
    }

    /// A server without offsets is asked by cursor. Each page that lands records the cursor of the
    /// start right after it, so a start answers the same page however often it is asked (a retry,
    /// a reload). A start no landed page led to is refused rather than guessed: two pages asked at
    /// once would otherwise both follow the newest cursor (final review F7). A page that named no
    /// cursor was the last one.
    private static func cursorSource(_ source: HomeSource, query: MediaQuery) -> Source {
        let carry = CursorCarry()
        return Source(serverID: source.serverID, isActive: source.isActive) { start, limit in
            var request = query
            if start == 0 {
                request.page = .cursor(nil, limit: limit)
            } else if let cursor = carry.cursors[start] {
                request.page = .cursor(cursor, limit: limit)
            } else if carry.ends.contains(start) {
                return Page(items: [], total: nil)
            } else {
                throw CursorCarry.UnknownStart(start: start)
            }
            let page = try await source.libraryService.getItems(userID: source.userID, query: request)
            let after = start + page.items.count
            if let next = page.nextCursor, !page.items.isEmpty {
                carry.cursors[after] = next
            } else {
                carry.ends.insert(after)
            }
            return page
        }
    }

    @MainActor
    private final class CursorCarry {
        /// The cursor that answers each start past 0.
        var cursors: [Int: String] = [:]
        /// Starts past the last page.
        var ends = Set<Int>()

        struct UnknownStart: LocalizedError {
            let start: Int
        }
    }
}
