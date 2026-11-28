import Foundation

/// Where Silo's Jellyfin compatibility layer answers differently from Jellyfin (Sodalite#51),
/// measured against a Silo build of 2026-11-28. The services branch on `client.serverKind == .silo`
/// and call into here; nothing in this file runs for a Jellyfin or an Emby server.
enum SiloDialect {
    /// Silo maps `SortBy=DatePlayed` to the date added, so the watched rows came back newest-added
    /// first. Asked with this many items instead, then ordered by `UserData.LastPlayedDate` here.
    /// A title watched recently but added long before can still fall outside the window.
    static let lastPlayedWindow = 300

    static func sortsByLastPlayed(_ query: ItemQuery) -> Bool {
        guard let first = query.sortBy?.split(separator: ",").first else { return false }
        guard first.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare("DatePlayed") == .orderedSame else {
            return false
        }
        // A later page cannot be rebuilt from one window, and an unbounded or oldest-first list would
        // come back capped and in the wrong order, so only a bounded newest-first first page is.
        guard query.sortOrder?.lowercased().hasPrefix("descending") == true else { return false }
        guard let limit = query.limit, limit > 0, limit <= lastPlayedWindow else { return false }
        return (query.startIndex ?? 0) == 0
    }

    /// Newest play first (ISO-8601 in UTC, so the strings sort as dates); items without a play last,
    /// in the server's order. Trimmed back to what the caller asked for.
    static func lastPlayedFirst(_ response: JellyfinItemsResponse, limit: Int?) -> JellyfinItemsResponse {
        let ordered = response.items.enumerated().sorted { lhs, rhs in
            let left = lhs.element.userData?.lastPlayedDate ?? ""
            let right = rhs.element.userData?.lastPlayedDate ?? ""
            if left != right { return left > right }
            return lhs.offset < rhs.offset
        }.map(\.element)
        let kept = limit.map { Array(ordered.prefix($0)) } ?? ordered
        return JellyfinItemsResponse(items: kept, totalRecordCount: response.totalRecordCount)
    }

    /// Lowercased studio name to Silo's id. The first spelling wins, like the filter menu's.
    static func studioDirectory(_ studios: [NamedItem]) -> [String: String] {
        Dictionary(studios.map { ($0.name.lowercased(), $0.id) }, uniquingKeysWith: { first, _ in first })
    }

    /// By base URL. Home asks once per provider tile, and the list changes only with a scan.
    static var studioCache: [String: (ids: [String: String], fetchedAt: Date)] = [:]
    static let studioCacheLifetime: TimeInterval = 10 * 60

    /// Silo serves a text subtitle as `srt`, `vtt`, `ass` or `js` and answers 400 to anything else,
    /// `ssa` included (measured). An ASS or SSA track goes out as `ass`, which keeps its styling,
    /// the other text codecs as `vtt`, which Silo converts a text track to. Picture subtitles keep
    /// their name: Silo serves none of them as a file, and a `vtt` URL would only hide that.
    static func subtitleRouteFormat(forCodec codec: String) -> String {
        switch codec.lowercased() {
        case "subrip", "srt": "srt"
        case "ass", "ssa": "ass"
        case "webvtt", "vtt", "mov_text", "text", "tx3g", "microdvd", "subviewer", "sami", "smi", "ttml", "realtext":
            "vtt"
        default: codec
        }
    }
}
