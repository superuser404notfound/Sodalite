import Foundation

/// Which slice of a list to fetch. A server with offsets takes `.offset`; one that only hands out
/// a token for the next page takes `.cursor`, nil for the first page.
nonisolated enum PageRequest: Sendable, Hashable {
    /// A nil start or limit leaves the value out of the request, so the server's own default
    /// applies. That is not the same request as an explicit 0 on every server, so the two stay apart.
    case offset(start: Int?, limit: Int?)
    case cursor(String?, limit: Int?)

    /// Neither a start nor a limit: the server decides.
    static let unbounded = PageRequest.offset(start: nil, limit: nil)

    static func first(_ limit: Int?) -> PageRequest { .offset(start: nil, limit: limit) }

    var limit: Int? {
        switch self {
        case .offset(_, let limit), .cursor(_, let limit): limit
        }
    }
}

/// One page of a list. `total` is nil when the server does not count; `nextCursor` is nil when
/// there is no page after this one, or when the server pages by offset.
nonisolated struct Page<Element: Sendable>: Sendable {
    var items: [Element]
    var total: Int?
    var nextCursor: String?

    init(items: [Element], total: Int?, nextCursor: String? = nil) {
        self.items = items
        self.total = total
        self.nextCursor = nextCursor
    }
}
