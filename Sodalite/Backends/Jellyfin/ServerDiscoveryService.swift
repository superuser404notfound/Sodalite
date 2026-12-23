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

    /// Silo first, then Plex, then Jellyfin, for every candidate address.
    ///
    /// All three races start together, so a Jellyfin host pays nothing for the other questions. A
    /// Silo that answers wins even where Jellyfin answered too, because a Silo host also runs a
    /// Jellyfin compat listener (8096 next to the native 8080, measured on the local server) that
    /// would otherwise turn it into a Jellyfin record. A Plex that answers `/identity` beats
    /// Jellyfin the same way (a box can run both, and the user typed the Plex port or a proxy in
    /// front of it), and loses to a Silo on the same host whichever answers first. A lower rank that
    /// has its answer gives the higher races `priorityGrace` more and no longer: a port nobody
    /// listens on behind a router that drops the SYN must not hold a sign-in for the ten second
    /// candidate cap.
    func discoverServer(input: String) async -> ServerDiscoveryResult {
        enum Leg: Sendable {
            case silo(Result<DiscoveredSilo, APIError>)
            case plex(Result<DiscoveredPlex, APIError>)
            case jellyfin(ServerDiscoveryResult)
            case graceExpired
        }
        return await withTaskGroup(of: Leg.self) { group in
            group.addTask { .silo(await self.discoverSilo(input: input)) }
            group.addTask { .plex(await self.discoverPlex(input: input)) }
            group.addTask { .jellyfin(await self.discoverJellyfin(input: input)) }
            var silo: Result<DiscoveredSilo, APIError>?
            var plex: Result<DiscoveredPlex, APIError>?
            var plexFound: DiscoveredPlex?
            var jellyfin: ServerDiscoveryResult?
            var graceRunning = false
            func startGrace() {
                guard !graceRunning else { return }
                graceRunning = true
                group.addTask {
                    try? await Task.sleep(for: DiscoveryProbeRace.priorityGrace)
                    return .graceExpired
                }
            }
            while let leg = await group.next() {
                switch leg {
                case .silo(.success(let found)):
                    group.cancelAll()
                    return Self.result(for: found)
                case .silo(let failure):
                    silo = failure
                    if let plexFound {
                        group.cancelAll()
                        return Self.result(for: plexFound)
                    }
                case .plex(.success(let found)):
                    plex = .success(found)
                    // Silo outranks Plex: a host running both must not turn on which answered first.
                    if silo != nil {
                        group.cancelAll()
                        return Self.result(for: found)
                    }
                    plexFound = found
                    startGrace()
                case .plex(let failure):
                    plex = failure
                case .jellyfin(let result):
                    jellyfin = result
                    if case .success = result, silo == nil || plex == nil { startGrace() }
                case .graceExpired:
                    if let plexFound {
                        group.cancelAll()
                        return Self.result(for: plexFound)
                    }
                    if let jellyfin {
                        group.cancelAll()
                        return jellyfin
                    }
                }
                if let jellyfin, silo != nil, plex != nil {
                    group.cancelAll()
                    return Self.combined(jellyfin: jellyfin, others: [silo?.failure, plex?.failure])
                }
            }
            return Self.combined(jellyfin: jellyfin ?? .failure(.serverUnreachable), others: [silo?.failure, plex?.failure])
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
            switch await discoverPlex(input: input) {
            case .success(let found): return Self.result(for: found)
            case .failure(let error): return .failure(error)
            }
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

    private static func result(for found: DiscoveredPlex) -> ServerDiscoveryResult {
        // `/identity` carries no name; the sign-in lists the server under its own name.
        .success(url: found.baseURL, serverInfo: ServerDiscoveryInfo(
            id: found.machineIdentifier,
            serverName: "Plex",
            version: found.version,
            backend: .plex
        ))
    }

    /// Jellyfin's verdict, unless only another race met something the user can answer: a refused
    /// certificate or a denied Local Network permission. Jellyfin's errors read as before otherwise.
    private static func combined(
        jellyfin: ServerDiscoveryResult, others: [APIError?]
    ) -> ServerDiscoveryResult {
        guard case .failure(let jellyfinError) = jellyfin else { return jellyfin }
        switch jellyfinError {
        case .localNetworkDenied, .certificateUntrusted:
            return jellyfin
        default:
            for case let error? in others {
                switch error {
                case .localNetworkDenied, .certificateUntrusted: return .failure(error)
                default: continue
                }
            }
            return jellyfin
        }
    }

    private func discoverPlex(input: String) async -> Result<DiscoveredPlex, APIError> {
        let candidates = DiscoveryCandidates.build(from: input, ports: .plex)
        let started = ContinuousClock.now
        let verdicts = await DiscoveryProbeRace.run(candidates: candidates) { [httpClient] url in
            await DiscoveryProbeRace.attempt(
                label: "plex",
                url: url,
                describe: { (found: DiscoveredPlex) in "\(found.machineIdentifier.prefix(8)) \(found.version) (plex)" }
            ) {
                try await PlexProbe.probe(url, httpClient: httpClient)
            }
        }
        for verdict in verdicts {
            guard case .success(let found) = verdict else { continue }
            LogTap.shared.note("[discovery] plex resolved \(found.baseURL.absoluteString) in \(DiscoveryProbeRace.elapsedText(since: started))")
            return .success(found)
        }
        DiscoveryProbeRace.logUnanswered(label: "plex", candidates: candidates, verdicts: verdicts, since: started)
        return .failure(DiscoveryProbeRace.aggregateError(verdicts))
    }

    private func discoverSilo(input: String) async -> Result<DiscoveredSilo, APIError> {
        let candidates = siloCandidateURLs(from: input)
        let started = ContinuousClock.now
        let verdicts = await DiscoveryProbeRace.run(candidates: candidates) { [httpClient] url in
            await DiscoveryProbeRace.attempt(
                label: "silo",
                url: url,
                describe: { (found: DiscoveredSilo) in "\(found.serverID.prefix(8)) \(found.version) (silo)" }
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
                describe: { (found: DiscoveredJellyfin) in "\(found.info.id.prefix(8)) v\(found.info.version) (\(found.info.kind.rawValue))" }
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

private extension Result {
    var failure: Failure? {
        if case .failure(let error) = self { return error }
        return nil
    }
}
