import Foundation

protocol ServerDiscoveryServiceProtocol: Sendable {
    func discoverServer(input: String) async -> ServerDiscoveryResult
    /// For a record whose backend is known (an address edit): only that backend is asked.
    func discoverServer(input: String, backend: BackendKind) async -> ServerDiscoveryResult
}

extension ServerDiscoveryServiceProtocol {
    func discoverServer(input: String, backend: BackendKind) async -> ServerDiscoveryResult {
        await discoverServer(input: input)
    }
}

enum ServerDiscoveryResult: Sendable {
    case success(url: URL, serverInfo: ServerDiscoveryInfo)
    case failure(APIError)

    /// Which backend answered, nil on a failure.
    var backend: BackendKind? {
        guard case .success(_, let info) = self else { return nil }
        return info.backend
    }
}

struct ServerDiscoveryInfo: Sendable {
    let id: String
    let serverName: String
    let version: String
    var kind: ServerKind = .jellyfin
    var backend: BackendKind = .jellyfin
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

    /// Silo first, then Jellyfin, for every candidate address.
    ///
    /// Both races start together, so a Jellyfin host pays nothing for the Silo question. A Silo
    /// that answers wins even where Jellyfin answered too, because a Silo host also runs a Jellyfin
    /// compat listener (8096 next to the native 8080, measured on the local server) that would
    /// otherwise turn it into a Jellyfin record. Once Jellyfin has its answer, the Silo race gets
    /// `priorityGrace` more and no longer: a Silo port nobody listens on behind a router that drops
    /// the SYN must not hold a Jellyfin sign-in for the ten second candidate cap.
    func discoverServer(input: String) async -> ServerDiscoveryResult {
        enum Leg: Sendable {
            case silo(Result<DiscoveredSilo, APIError>)
            case jellyfin(ServerDiscoveryResult)
            case graceExpired
        }
        return await withTaskGroup(of: Leg.self) { group in
            group.addTask { .silo(await self.discoverSilo(input: input)) }
            group.addTask { .jellyfin(await self.discoverJellyfin(input: input)) }
            var silo: Result<DiscoveredSilo, APIError>?
            var jellyfin: ServerDiscoveryResult?
            var graceRunning = false
            while let leg = await group.next() {
                switch leg {
                case .silo(.success(let found)):
                    group.cancelAll()
                    return Self.result(for: found)
                case .silo(let failure):
                    silo = failure
                case .jellyfin(let result):
                    jellyfin = result
                    if case .success = result, !graceRunning, silo == nil {
                        graceRunning = true
                        group.addTask {
                            try? await Task.sleep(for: DiscoveryProbeRace.priorityGrace)
                            return .graceExpired
                        }
                    }
                case .graceExpired:
                    if let jellyfin {
                        group.cancelAll()
                        return jellyfin
                    }
                }
                if let jellyfin, silo != nil {
                    group.cancelAll()
                    return Self.combined(jellyfin: jellyfin, silo: silo)
                }
            }
            return Self.combined(jellyfin: jellyfin ?? .failure(.serverUnreachable), silo: silo)
        }
    }

    /// The Silo-first race is for a host nobody knows yet. A saved record already says what it is,
    /// and a NAS that runs Jellyfin on 8096 and a Silo on 8080 must not turn a Jellyfin record's
    /// address edit into "another server".
    func discoverServer(input: String, backend: BackendKind) async -> ServerDiscoveryResult {
        switch backend {
        case .jellyfin:
            return await discoverJellyfin(input: input)
        case .silo:
            switch await discoverSilo(input: input) {
            case .success(let found): return Self.result(for: found)
            case .failure(let error): return .failure(error)
            }
        case .plex:
            // A Plex server is found through plex.tv, never by an address typed in.
            return .failure(.serverUnreachable)
        }
    }

    private static func result(for found: DiscoveredSilo) -> ServerDiscoveryResult {
        .success(url: found.baseURL, serverInfo: ServerDiscoveryInfo(
            id: found.serverID,
            serverName: found.name,
            version: found.version,
            backend: .silo
        ))
    }

    /// Jellyfin's verdict, unless only the Silo race met something the user can answer: a refused
    /// certificate or a denied Local Network permission. Jellyfin's errors read as before otherwise.
    private static func combined(
        jellyfin: ServerDiscoveryResult, silo: Result<DiscoveredSilo, APIError>?
    ) -> ServerDiscoveryResult {
        guard case .failure(let jellyfinError) = jellyfin, case .failure(let siloError)? = silo else { return jellyfin }
        switch (jellyfinError, siloError) {
        case (.localNetworkDenied, _), (.certificateUntrusted, _):
            return jellyfin
        case (_, .localNetworkDenied), (_, .certificateUntrusted):
            return .failure(siloError)
        default:
            return jellyfin
        }
    }

    private func discoverSilo(input: String) async -> Result<DiscoveredSilo, APIError> {
        let candidates = siloCandidateURLs(from: input)
        let started = ContinuousClock.now
        let verdicts = await DiscoveryProbeRace.run(candidates: candidates) { [httpClient] url in
            await DiscoveryProbeRace.attempt(
                label: "silo",
                url: url,
                describe: { (found: DiscoveredSilo) in "\(found.name) \(found.version) (silo)" }
            ) {
                try await SiloProbe.probe(url, httpClient: httpClient)
            }
        }
        for verdict in verdicts {
            guard case .success(let found) = verdict else { continue }
            LogTap.shared.note("[discovery] silo resolved \(found.baseURL.absoluteString) in \(DiscoveryProbeRace.elapsedText(since: started))")
            return .success(found)
        }
        DiscoveryProbeRace.logUnanswered(label: "silo", candidates: candidates, verdicts: verdicts, since: started)
        return .failure(DiscoveryProbeRace.aggregateError(verdicts))
    }

    private func discoverJellyfin(input: String) async -> ServerDiscoveryResult {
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
            return .success(url: found.url, serverInfo: found.info)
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

    /// The same text on Silo's ports: a bare host is tried on 8080 beside Jellyfin's 8096.
    func siloCandidateURLs(from input: String) -> [URL] {
        DiscoveryCandidates.build(from: input, ports: .silo)
    }
}
