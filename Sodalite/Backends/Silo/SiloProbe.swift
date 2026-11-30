import Foundation

/// What a Silo address says about itself before anybody signs in.
nonisolated struct DiscoveredSilo: Sendable, Equatable {
    /// The native deployment id from `/system/identity`, the id a Silo record is stored under.
    let serverID: String
    /// `server_name` from the branding route.
    let name: String
    /// `server_version`, a build hash on the servers measured so far (`f87aae6a`).
    let version: String
    let contractDigest: String
    /// Where it answered, after the one http to https hop discovery adopts.
    let baseURL: URL
}

/// The three unauthenticated routes that identify a Silo.
enum SiloPublicEndpoint: APIEndpoint {
    case systemInfo
    case identity
    case branding

    var path: String {
        switch self {
        case .systemInfo: "/api/v2/system/info"
        case .identity: "/api/v2/system/identity"
        case .branding: "/api/v2/theme/branding"
        }
    }

    var method: HTTPMethod { .get }
    var requiresAuth: Bool { false }
}

/// Asks an address whether it is a Silo, and which one.
///
/// `system/info` decides it: only a Silo answers it with `api_major` 2, and it is asked first
/// because a Silo's Jellyfin compat listener answers `/System/Info/Public` too, under a different
/// id (measured on the local server, the compat id equals the one `/api/v1/health` reports). The
/// id comes from `system/identity` only.
enum SiloProbe {
    private struct SystemInfoDTO: Decodable {
        let serverVersion: String?
        let apiMajor: Int
        let contractDigest: String?

        enum CodingKeys: String, CodingKey {
            case serverVersion = "server_version"
            case apiMajor = "api_major"
            case contractDigest = "contract_digest"
        }
    }

    private struct IdentityDTO: Decodable {
        let serverID: String
        enum CodingKeys: String, CodingKey { case serverID = "server_id" }
    }

    private struct BrandingDTO: Decodable {
        let serverName: String?
        enum CodingKeys: String, CodingKey { case serverName = "server_name" }
    }

    /// Discovery's own client: ephemeral, no cache, the trust delegate.
    static let discoveryClient: any HTTPClientProtocol = HTTPClient.discovery()

    static func detect(_ base: URL, httpClient: (any HTTPClientProtocol)? = nil) async -> DiscoveredSilo? {
        try? await probe(base, httpClient: httpClient ?? discoveryClient)
    }

    /// Throws the transport or protocol failure, so manual entry can tell a refused certificate
    /// from a host that is not a Silo.
    static func probe(_ base: URL, httpClient: any HTTPClientProtocol) async throws -> DiscoveredSilo {
        let headers = ["Accept": "application/json"]
        let (infoData, infoResponse) = try await httpClient.requestData(
            baseURL: base, endpoint: SiloPublicEndpoint.systemInfo, headers: headers)
        let info: SystemInfoDTO
        do {
            info = try JSONDecoder().decode(SystemInfoDTO.self, from: infoData)
        } catch {
            throw APIError.decodingError(error)
        }
        guard info.apiMajor == 2 else { throw APIError.invalidResponse }

        let resolved = DiscoveryCandidates.upgradedBaseURL(
            candidate: base, finalURL: infoResponse.url, endpointPath: SiloPublicEndpoint.systemInfo.path)

        async let branding = try? httpClient.requestData(
            baseURL: resolved, endpoint: SiloPublicEndpoint.branding, headers: headers)
        let (identityData, _) = try await httpClient.requestData(
            baseURL: resolved, endpoint: SiloPublicEndpoint.identity, headers: headers)
        let identity: IdentityDTO
        do {
            identity = try JSONDecoder().decode(IdentityDTO.self, from: identityData)
        } catch {
            throw APIError.decodingError(error)
        }
        guard !identity.serverID.isEmpty else { throw APIError.invalidResponse }

        // Branding only names the server; a Silo that cannot say its name is still a Silo.
        let name = await branding
            .flatMap { try? JSONDecoder().decode(BrandingDTO.self, from: $0.0) }?
            .serverName
            .flatMap { $0.isEmpty ? nil : $0 } ?? "Silo"

        return DiscoveredSilo(
            serverID: identity.serverID,
            name: name,
            version: info.serverVersion ?? "",
            contractDigest: info.contractDigest ?? "",
            baseURL: resolved
        )
    }
}
