import Foundation

/// Which credential an image request may carry. Matched against each participating server's
/// base URL (scheme, host, port and path), longest first, so neither a second server on the same
/// box nor one behind the same reverse proxy under another path receives the first one's token
/// (Sodalite#85). A value, so a detached prefetch can take it along.
nonisolated struct ImageAuth: Sendable {
    private let entries: [(prefix: String, authorization: ImageAuthorization)]

    init(_ authorizations: [ImageAuthorization]) {
        entries = authorizations.compactMap { authorization in
            Self.normalized(authorization.baseURL).map { ($0, authorization) }
        }.sorted { $0.prefix.count > $1.prefix.count }
    }

    func authorization(for url: URL) -> ImageAuthorization? {
        guard let target = Self.normalized(url) else { return nil }
        return entries.first { target == $0.prefix || target.hasPrefix($0.prefix + "/") }?.authorization
    }

    /// `scheme://host:port/path` with an explicit port and no trailing slash.
    private static func normalized(_ url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased() else { return nil }
        let port = url.port ?? (scheme == "https" ? 443 : 80)
        var path = url.path
        while path.hasSuffix("/") { path.removeLast() }
        return "\(scheme)://\(host):\(port)\(path)"
    }

    /// Each backend hands out only a verified address and token, so a server whose LAN address has
    /// not proved itself yet contributes nothing (audit NET-201).
    @MainActor
    static func snapshot(_ registry: ServerSessionRegistry) -> ImageAuth {
        ImageAuth(registry.participants.compactMap { $0.backend.imageAuthorization() })
    }
}
