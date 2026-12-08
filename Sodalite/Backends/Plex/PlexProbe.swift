import Foundation

/// What a Plex address says about itself before anybody signs in.
nonisolated struct DiscoveredPlex: Sendable, Equatable {
    /// The PMS `machineIdentifier`, the id a Plex record is stored under.
    let machineIdentifier: String
    let version: String
    let baseURL: URL
}

/// `GET /identity` needs no token and says only who the server is, not what it is called.
enum PlexPublicEndpoint: APIEndpoint {
    case identity

    var path: String { "/identity" }
    var method: HTTPMethod { .get }
    var requiresAuth: Bool { false }
}

/// Asks an address whether it is a Plex Media Server, and which one. No token goes out.
enum PlexProbe {
    private nonisolated struct IdentityDTO: Decodable, Sendable {
        let machineIdentifier: String?
        let version: String?
    }

    /// Discovery's own client: ephemeral, no cache, the trust delegate.
    static let discoveryClient: any HTTPClientProtocol = HTTPClient.discovery()

    static func detect(_ base: URL, httpClient: (any HTTPClientProtocol)? = nil) async -> DiscoveredPlex? {
        try? await probe(base, httpClient: httpClient ?? discoveryClient)
    }

    /// Throws the transport or protocol failure, so manual entry can tell a refused certificate
    /// from a host that is not a Plex server.
    static func probe(_ base: URL, httpClient: any HTTPClientProtocol) async throws -> DiscoveredPlex {
        // Without this header a PMS answers XML.
        let (data, response) = try await httpClient.requestData(
            baseURL: base, endpoint: PlexPublicEndpoint.identity, headers: ["Accept": "application/json"])
        let container: PlexContainer<IdentityDTO>
        do {
            container = try JSONDecoder().decode(PlexContainer<IdentityDTO>.self, from: data)
        } catch {
            throw APIError.decodingError(error)
        }
        guard let id = container.mediaContainer.machineIdentifier, !id.isEmpty else {
            throw APIError.invalidResponse
        }
        return DiscoveredPlex(
            machineIdentifier: id,
            version: container.mediaContainer.version ?? "",
            baseURL: DiscoveryCandidates.upgradedBaseURL(
                candidate: base, finalURL: response.url, endpointPath: PlexPublicEndpoint.identity.path))
    }
}
