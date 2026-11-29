import Foundation

/// The request-level differences between Emby and Jellyfin that hold for every endpoint
/// (Sodalite#51). `JellyfinClient` passes each request through `adapt` when it talks to Emby, so a
/// screen never has to know which server it is on for these.
///
/// What stays out of here: differences that need logic (Next Up, UserData, filters, markers). Those
/// branch in their service.
enum EmbyDialect {
    /// Emby leaves these off list rows unless `Fields` names them; Jellyfin sends them regardless.
    /// `UserDataLastPlayedDate` is Emby's own token for `UserData.LastPlayedDate` on a list row.
    static let listRowFields = ["ProductionYear", "OfficialRating", "PremiereDate", "DateCreated", "UserDataLastPlayedDate"]

    static func adapt(_ endpoint: any APIEndpoint) -> any APIEndpoint {
        guard let items = endpoint.queryItems,
              items.contains(where: { $0.name == "Fields" })
        else { return endpoint }
        return Adapted(base: endpoint, queryItems: adaptedQuery(items))
    }

    static func adaptedQuery(_ items: [URLQueryItem]) -> [URLQueryItem] {
        items.map { item in
            guard item.name == "Fields" else { return item }
            var fields = (item.value ?? "").split(separator: ",").map(String.init).filter { !$0.isEmpty }
            for extra in listRowFields where !fields.contains(extra) {
                fields.append(extra)
            }
            return URLQueryItem(name: "Fields", value: fields.joined(separator: ","))
        }
    }

    private struct Adapted: APIEndpoint {
        let base: any APIEndpoint
        let queryItems: [URLQueryItem]?

        var path: String { base.path }
        var method: HTTPMethod { base.method }
        var body: (any Encodable & Sendable)? { base.body }
        var requiresAuth: Bool { base.requiresAuth }
        var percentEncodedPath: String? { base.percentEncodedPath }
        var timeoutInterval: TimeInterval? { base.timeoutInterval }
    }
}
