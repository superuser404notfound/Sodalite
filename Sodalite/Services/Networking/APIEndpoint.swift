import Foundation

protocol APIEndpoint: Sendable {
    var path: String { get }
    var method: HTTPMethod { get }
    var queryItems: [URLQueryItem]? { get }
    var body: (any Encodable & Sendable)? { get }
    var requiresAuth: Bool { get }
    /// Non-nil = already-percent-encoded path used verbatim, bypassing `appendingPathComponent` which double-encodes `%` (e.g. subtitle id containing `/`). Must start with "/" and exclude the base URL path prefix.
    var percentEncodedPath: String? { get }
    /// Per-endpoint timeout override; nil = HTTPClient default (30s). Raise for fire-and-forget writes surviving a slow CDN hiccup.
    var timeoutInterval: TimeInterval? { get }
    /// A body already encoded as JSON, sent instead of `body`. Silo writes its members in
    /// snake_case, which the shared encoder does not.
    var encodedBody: Data? { get }
    /// Hands a 4xx or 5xx back as data instead of throwing, for a client that reads the error
    /// document itself (Silo's Problem Details: a 401 says whether a refresh will help). Logging
    /// and the not-served signal stay the same.
    var returnsErrorResponses: Bool { get }
    /// Neither read from nor left in the shared response cache. That cache keys by URL alone, and a
    /// server that scopes an answer by header (Silo's `X-Profile-Id`) would hand one profile's
    /// cached answer and `ETag` to another.
    var bypassesResponseCache: Bool { get }
    /// A query already percent-encoded, sent byte for byte in front of `queryItems`. For a server
    /// that hands out its own query to send back (a Plex recording template). nil for everyone else.
    var percentEncodedQueryPrefix: String? { get }
}

extension APIEndpoint {
    var queryItems: [URLQueryItem]? { nil }
    var percentEncodedPath: String? { nil }
    var percentEncodedQueryPrefix: String? { nil }
    var body: (any Encodable & Sendable)? { nil }
    var requiresAuth: Bool { true }
    var timeoutInterval: TimeInterval? { nil }
    var encodedBody: Data? { nil }
    var returnsErrorResponses: Bool { false }
    var bypassesResponseCache: Bool { false }
}
