import Foundation

protocol ServerDiscoveryServiceProtocol: Sendable {
    func discoverServer(input: String) async -> ServerDiscoveryResult
}

enum ServerDiscoveryResult: Sendable {
    case success(url: URL, serverInfo: ServerDiscoveryInfo)
    case failure(APIError)
}

struct ServerDiscoveryInfo: Sendable {
    let id: String
    let serverName: String
    let version: String
    var kind: ServerKind = .jellyfin
}

private struct DiscoveredJellyfin: Sendable {
    let info: ServerDiscoveryInfo
    let url: URL
}

final class ServerDiscoveryService: ServerDiscoveryServiceProtocol {
    private let httpClient: HTTPClientProtocol

    nonisolated init(httpClient: HTTPClientProtocol = HTTPClient()) {
        self.httpClient = httpClient
    }

    /// Silo is only told apart from Jellyfin here (see `ServerKind.refined`). A failure reads as no
    /// disclaimer, so a Jellyfin that does not answer stays Jellyfin.
    private func loginDisclaimer(at url: URL) async -> String? {
        guard let (data, _) = try? await httpClient.requestData(
            baseURL: url,
            endpoint: JellyfinEndpoint.brandingConfiguration,
            headers: ["Accept": "application/json"]
        ) else { return nil }
        let config: JellyfinBrandingConfiguration? = try? await HTTPClient.decodeValue(from: data, using: JSONDecoder())
        return config?.loginDisclaimer
    }

    func discoverServer(input: String) async -> ServerDiscoveryResult {
        let candidates = buildCandidateURLs(from: input)
        let started = ContinuousClock.now
        let infoPath = JellyfinEndpoint.publicInfo.path

        let verdicts = await DiscoveryProbeRace.run(candidates: candidates) { [httpClient] url in
            await DiscoveryProbeRace.attempt(
                label: "jellyfin",
                url: url,
                describe: { (found: DiscoveredJellyfin) in "\(found.info.serverName) v\(found.info.version) (\(found.info.kind.rawValue))" }
            ) {
                let (data, response) = try await httpClient.requestData(
                    baseURL: url,
                    endpoint: JellyfinEndpoint.publicInfo,
                    headers: ["Accept": "application/json"]
                )
                let serverInfo: JellyfinPublicServerInfo
                do {
                    serverInfo = try JSONDecoder().decode(JellyfinPublicServerInfo.self, from: data)
                } catch {
                    throw APIError.decodingError(error)
                }
                // Only a decodable connection gates discovery; missing optional metadata must not.
                let info = ServerDiscoveryInfo(
                    id: serverInfo.id ?? "",
                    serverName: serverInfo.serverName ?? "Jellyfin",
                    version: serverInfo.version ?? "",
                    kind: serverInfo.kind
                )
                return DiscoveredJellyfin(
                    info: info,
                    url: DiscoveryCandidates.upgradedBaseURL(candidate: url, finalURL: response.url, endpointPath: infoPath)
                )
            }
        }

        for verdict in verdicts {
            guard case .success(let found) = verdict else { continue }
            LogTap.shared.note("[discovery] jellyfin resolved \(found.url.absoluteString) in \(DiscoveryProbeRace.elapsedText(since: started))")
            var info = found.info
            if info.kind == .jellyfin {
                info.kind = ServerKind.refined(info.kind, loginDisclaimer: await loginDisclaimer(at: found.url))
                if info.kind == .silo { LogTap.shared.note("[discovery] \(found.url.absoluteString) is Silo (branding disclaimer)") }
            }
            return .success(url: found.url, serverInfo: info)
        }

        DiscoveryProbeRace.logUnanswered(
            label: "jellyfin",
            candidates: candidates,
            verdicts: verdicts,
            since: started
        )
        LogTap.shared.note("[discovery] jellyfin failed after \(DiscoveryProbeRace.elapsedText(since: started)) over \(candidates.count) candidate(s)")
        return .failure(DiscoveryProbeRace.aggregateError(verdicts))
    }

    // Widened from private to internal so SodaliteTests can exercise the URL-candidate branches directly.
    func buildCandidateURLs(from input: String) -> [URL] {
        DiscoveryCandidates.build(from: input, ports: .jellyfin)
    }
}

nonisolated struct JellyfinBrandingConfiguration: Decodable, Sendable {
    let loginDisclaimer: String?
    enum CodingKeys: String, CodingKey { case loginDisclaimer = "LoginDisclaimer" }
}
