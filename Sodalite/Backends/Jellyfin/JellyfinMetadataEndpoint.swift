import Foundation

/// The admin routes behind the metadata editor. Jellyfin and Emby share all four; both put them
/// behind the administrator check.
enum JellyfinMetadataEndpoint: APIEndpoint {
    /// GET /Users/{u}/Items/{id} without `Fields`: the server then answers with every field, which
    /// is what a full write needs to send back.
    case item(userID: String, itemID: String)
    /// POST /Items/{id}: replaces the item's metadata with the body. A field the body leaves out or
    /// sends as null is cleared, so the body is always the whole item as just read.
    case update(itemID: String, payload: JSONValue)
    /// POST /Items/RemoteSearch/{Movie|Series}.
    case remoteSearch(type: String, payload: JSONValue)
    /// POST /Items/RemoteSearch/Apply/{id}: the server matches, then refreshes, before it answers.
    case applyMatch(itemID: String, replaceAllImages: Bool, payload: JSONValue)
    /// POST /Items/{id}/Refresh: queued, answers 204 at once.
    case refresh(itemID: String, replaceAllMetadata: Bool)

    var path: String {
        switch self {
        case .item(let userID, let itemID): "/Users/\(userID)/Items/\(itemID)"
        case .update(let itemID, _): "/Items/\(itemID)"
        case .remoteSearch(let type, _): "/Items/RemoteSearch/\(type)"
        case .applyMatch(let itemID, _, _): "/Items/RemoteSearch/Apply/\(itemID)"
        case .refresh(let itemID, _): "/Items/\(itemID)/Refresh"
        }
    }

    var method: HTTPMethod {
        switch self {
        case .item: .get
        case .update, .remoteSearch, .applyMatch, .refresh: .post
        }
    }

    var queryItems: [URLQueryItem]? {
        switch self {
        case .item, .update, .remoteSearch:
            nil
        case .applyMatch(_, let replaceAllImages, _):
            [URLQueryItem(name: "ReplaceAllImages", value: replaceAllImages ? "true" : "false")]
        case .refresh(_, let replaceAllMetadata):
            // What the web client sends for "Search for missing metadata" and, with
            // ReplaceAllMetadata, for "Replace all metadata". Images stay unless they are missing.
            [
                URLQueryItem(name: "MetadataRefreshMode", value: "FullRefresh"),
                URLQueryItem(name: "ImageRefreshMode", value: "FullRefresh"),
                URLQueryItem(name: "ReplaceAllMetadata", value: replaceAllMetadata ? "true" : "false"),
                URLQueryItem(name: "ReplaceAllImages", value: "false"),
            ]
        }
    }

    var body: (any Encodable & Sendable)? {
        switch self {
        case .item, .refresh: nil
        case .update(_, let payload), .remoteSearch(_, let payload), .applyMatch(_, _, let payload): payload
        }
    }

    /// The editor must open on what the server holds now, not on a cached copy from before the
    /// last save.
    var bypassesResponseCache: Bool { true }

    /// Search asks every provider, so it can outlast the default 30 s. Apply waits for the full
    /// refresh behind it, which on a show with many seasons and new artwork takes minutes.
    var timeoutInterval: TimeInterval? {
        switch self {
        case .remoteSearch: 90
        case .applyMatch: 300
        default: nil
        }
    }
}
