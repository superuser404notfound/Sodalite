import Foundation
import os

/// Picks the live URL for a server, and says whether it answered.
///
/// Both slots are probed in parallel; internal wins whenever it answers, external is the fallback,
/// and when neither answers the last-known route keeps the session on whatever worked before.
///
/// A single-slot server is probed too, which is the whole of Sodalite#122. With one slot there is
/// nothing to choose, so the probe used to be skipped as pointless work: the resolver was built to
/// answer *which of two*, and "neither" was not in its return type. But "does this address answer
/// from here" is the question the rest of the app actually needs, it is the only place the app asks
/// it cheaply (two seconds, capped, against an unauthenticated endpoint), and a LAN-only server is
/// exactly the configuration that goes dark off the home network. Skipping the probe there meant
/// the app rediscovered the answer one thirty second request timeout at a time, under a spinner.
///
/// `isReachable` never changes routing. An unreachable address is still returned, and still used;
/// only what the app is willing to say about it changes.
enum ServerRouteResolver {
    struct Resolved: Equatable, Sendable {
        let url: URL
        let route: ServerRoute
        /// Did `url` answer its probe? False on the both-slots-dead fallback, and on a single slot
        /// that did not respond.
        let isReachable: Bool
    }

    static func resolve(
        internalURL: URL?,
        externalURL: URL?,
        lastKnown: ServerRoute?,
        probe: @escaping @Sendable (URL) async -> Bool
    ) async -> Resolved? {
        switch (internalURL, externalURL) {
        case (nil, nil):
            return nil
        case (let internalURL?, nil):
            return Resolved(url: internalURL, route: .internal, isReachable: await probe(internalURL))
        case (nil, let externalURL?):
            return Resolved(url: externalURL, route: .external, isReachable: await probe(externalURL))
        case (let internalURL?, let externalURL?):
            async let externalReachable = probe(externalURL)
            if await probe(internalURL) {
                // externalReachable is left unawaited on purpose: scope exit cancels it, and the
                // internal route has already won. Awaiting it would put the external slot's full
                // probe cap in front of every launch on the home network.
                return Resolved(url: internalURL, route: .internal, isReachable: true)
            }
            if await externalReachable {
                return Resolved(url: externalURL, route: .external, isReachable: true)
            }
            let fallback = lastKnown ?? .internal
            return Resolved(
                url: fallback == .internal ? internalURL : externalURL,
                route: fallback,
                isReachable: false
            )
        }
    }

    /// A ranked list instead of two slots (Plex, whose server lists every way to reach it).
    ///
    /// Every candidate is probed at once, and the best-ranked one that answered wins, not the fastest:
    /// a relay that answers first must not beat the LAN. The pass returns as soon as every candidate
    /// ranked above an answered one has failed; the rest are cancelled. When nothing answers it falls
    /// back to `lastKnown` (or the first candidate), unreachable, like the two-slot resolve.
    ///
    /// `route` says which candidates count as internal; by default the same host rule the slots use.
    static func resolve(
        candidates: [URL],
        lastKnown: URL?,
        probe: @escaping @Sendable (URL) async -> Bool,
        route: (URL) -> ServerRoute = { ServerURLClassifier.isInternal($0) ? .internal : .external }
    ) async -> Resolved? {
        var unique: [URL] = []
        for url in candidates where !unique.contains(url) { unique.append(url) }
        guard let first = unique.first else { return nil }
        let winner: URL? = await withTaskGroup(of: (Int, Bool).self) { group in
            for (rank, url) in unique.enumerated() {
                group.addTask { (rank, await probe(url)) }
            }
            var answers = [Bool?](repeating: nil, count: unique.count)
            while let (rank, answered) = await group.next() {
                answers[rank] = answered
                // The best rank still open decides: an answer below it has to wait for it.
                for (index, answer) in answers.enumerated() {
                    guard let answer else { break }
                    if answer {
                        group.cancelAll()
                        return unique[index]
                    }
                }
            }
            return nil
        }
        if let winner {
            return Resolved(url: winner, route: route(winner), isReachable: true)
        }
        let fallback = lastKnown.flatMap { unique.contains($0) ? $0 : nil } ?? first
        return Resolved(url: fallback, route: route(fallback), isReachable: false)
    }

    /// The slots a Seerr route may choose between.
    ///
    /// Seerr has no endpoint that names one installation (`api/v1/status` reports a version), so an
    /// answer at its LAN address cannot be checked the way a Jellyfin one is, and on another network
    /// whatever sits there would win the route and be sent the session cookie (audit NETWORK-2). Its
    /// internal slot is therefore trusted only while Jellyfin's identity-checked internal address
    /// answers: that is the proof of being on the home network. A single slot is left alone, there
    /// is no choice to make.
    static func seerrSlots(
        internalURL: URL?, externalURL: URL?, onVerifiedHomeNetwork: Bool
    ) -> (internalURL: URL?, externalURL: URL?) {
        guard internalURL != nil, externalURL != nil, !onVerifiedHomeNetwork else {
            return (internalURL, externalURL)
        }
        return (nil, externalURL)
    }
}

/// Reachability probes against unauthenticated status endpoints. Per-request ephemeral session,
/// invalidated after use (long-lived sessions retain response data, see the URLSession task-pool
/// leak note in project memory).
enum ServerProbe {
    static let timeout: TimeInterval = 2

    /// Whether this status counts as the server answering FOR THIS SESSION.
    ///
    /// It used to be "any HTTP response at all", which is the right rule for picking between two
    /// addresses (both may sit behind the same proxy, and a 401 from the right host still says the
    /// host is there) and the wrong one for the question the app now asks of it. Measured on
    /// 2026-09-06: a Jellyfin that is still booting answers every request with a 503 and its own
    /// "Jellyfin Startup" page for the better part of a minute. The probe called that reachable, the
    /// app cleared its error screen, reloaded everything into 503s and painted the screen straight
    /// back, and the watch had already stopped because the verdict said all was well. The user saw
    /// the interface flash once and then had to press Try Again by hand.
    ///
    /// So 5xx is not an answer: it is the server saying it cannot serve. Everything else stays one,
    /// 401 and 404 included, because those come from a server that is up and merely disagreeing.
    static func answers(statusCode: Int) -> Bool {
        !(500...599).contains(statusCode)
    }

    /// The endpoint whose answer means a session can run, and it is deliberately NOT
    /// `System/Info/Public` (Sodalite#126).
    ///
    /// Measured on 2026-09-06, Jellyfin 10.11.11, from a log: while the server is booting, its
    /// startup page answers 503 for the API but `System/Info/Public` is served normally, which is
    /// reasonable of it (a client asking who you are should get an answer before you are ready to
    /// work). The consequence here was that the probe asked the one endpoint that cannot show the
    /// condition it was meant to detect: it reported reachable, the app cleared its error screen,
    /// every real request came back 503, and the recheck watch stopped because the verdict said all
    /// was well. Even the 5xx trigger could not save it, because the re-measure it kicked off asked
    /// the same forgiving endpoint again.
    ///
    /// `Users/Public` is the login screen's own endpoint. It is unauthenticated, present on every
    /// Jellyfin, and behind the startup gate, so its answer means what this probe claims to mean. A
    /// server that hides its user list answers 403 or an empty list, and both still count.
    ///
    /// Server DISCOVERY still asks `System/Info/Public`, and should: identifying a host is exactly
    /// what that endpoint is for, and it is a different question from whether the host is ready.
    static let jellyfinReadinessPath = "Users/Public"

    /// Where a backend says who it is. Jellyfin's is the one discovery reads too; Silo's is the
    /// native deployment id, NOT `/api/v1/health`, which echoes the compat layer's id and differs
    /// from it (measured on the local server, Silo `f87aae6a`).
    static func identityPath(for backend: BackendKind) -> String {
        switch backend {
        case .jellyfin: "System/Info/Public"
        case .silo: "api/v2/system/identity"
        case .plex: "identity"
        }
    }

    /// Where a backend says it can serve. Silo's `system/info` answers only once the API is up, and
    /// its `api_major` must be 2 (an older alpha answers 404 there).
    static func readinessPath(for backend: BackendKind) -> String {
        switch backend {
        case .jellyfin: jellyfinReadinessPath
        case .silo: "api/v2/system/info"
        case .plex: "identity"
        }
    }

    /// Readiness alone, for a caller that already knows who is there (the player's outage watch).
    static func ready(_ base: URL, backend: BackendKind) async -> Bool {
        readinessFailure(await liveFetch(for: backend)(base.appending(path: readinessPath(for: backend)), timeout), backend: backend) == nil
    }

    /// What one address said about itself, in two halves that answer different questions.
    struct Answer: Sendable, Equatable {
        /// Is this the server the session belongs to? The only half that decides whether
        /// credentials may go there (`RouteGate`, audit review R-ROUTE-1).
        let identity: Identity
        /// Readiness as well: the half that picks a route and feeds the verdict.
        let isReady: Bool

        static let ready = Answer(identity: .matches, isReady: true)
        static let silent = Answer(identity: .noAnswer, isReady: false)
    }

    enum Identity: Sendable, Equatable {
        case matches
        /// Answered its identity route as some other server: whoever is there now is not ours.
        case otherServer
        /// No usable answer in time. Says nothing about who is there, so it takes no proof back.
        case noAnswer
    }

    /// The identity half has more patience than the route half: a LAN server that is slow to
    /// answer (busy with a scan, Wi-Fi still associating) must not lose its requests to the cap
    /// that is there to pick between two slots quickly.
    nonisolated static let identityPatience: TimeInterval = 8

    /// One GET with a cap. A seam so the requests each backend sends can be pinned without a network.
    typealias Fetch = @Sendable (URL, TimeInterval) async -> ProbeOutcome

    /// The real network fetch. The backend only decides the request's headers (`probeRequest`).
    static func liveFetch(for backend: BackendKind) -> Fetch {
        { await outcome(at: $0, timeout: $1, backend: backend) }
    }

    /// A Plex server answers its identity as XML unless asked for JSON; the other backends' probes
    /// stay exactly as they were.
    static func probeRequest(_ url: URL, backend: BackendKind) -> URLRequest {
        var request = URLRequest(url: url)
        if backend == .plex { request.setValue("application/json", forHTTPHeaderField: "Accept") }
        return request
    }

    /// Readiness plus identity, for a probe whose winner becomes the session's address.
    ///
    /// Readiness alone crowned any host that answered, 401 and 404 included, so on another network
    /// whatever sat at the LAN address (a router page, someone else's Jellyfin) won the route and
    /// was sent the access token, the `api_key` URLs and the Top Shelf mirror (audit NETWORK-2). A
    /// slot now only counts when the backend's identity route names the server this session
    /// belongs to. A server stored without an id (discovery tolerates one) has nothing to compare
    /// against.
    static func answer(
        _ base: URL, backend: BackendKind, expectedServerID: String, fetch: Fetch? = nil
    ) async -> Answer {
        let fetch = fetch ?? liveFetch(for: backend)
        let readinessPath = readinessPath(for: backend)
        let identityPath = identityPath(for: backend)
        async let ready = fetch(base.appending(path: readinessPath), timeout)
        var identity = Identity.matches
        var failure: String?
        if !expectedServerID.isEmpty {
            // Plex answers both questions from one route, so one request serves both.
            let identityOutcome = readinessPath == identityPath
                ? await ready
                : await fetch(base.appending(path: identityPath), timeout)
            let judged = judge(identityOutcome, backend: backend, expectedServerID: expectedServerID)
            identity = judged.0
            failure = judged.1
        }
        if failure == nil, identity == .matches, let reason = readinessFailure(await ready, backend: backend) {
            failure = "\(readinessPath) \(reason)"
        }
        noteProbeFailure(failure, host: base.host() ?? "?")
        return Answer(identity: identity, isReady: identity == .matches && failure == nil)
    }

    /// The identity half alone, with `timeout` instead of the route probe's two second cap.
    static func identity(
        _ base: URL, backend: BackendKind, expectedServerID: String,
        timeout: TimeInterval = identityPatience, fetch: Fetch? = nil
    ) async -> Identity {
        guard !expectedServerID.isEmpty else { return .matches }
        let fetch = fetch ?? liveFetch(for: backend)
        let judged = judge(
            await fetch(base.appending(path: identityPath(for: backend)), timeout),
            backend: backend, expectedServerID: expectedServerID)
        let identity = judged.0
        if let failure = judged.1 { LogTap.shared.note("[network] identity check of \(base.host() ?? "?") failed: \(failure)") }
        return identity
    }

    /// Nil when the readiness answer means a session can run, else why not.
    private static func readinessFailure(_ outcome: ProbeOutcome, backend: BackendKind) -> String? {
        switch outcome {
        case .failed(let reason):
            return reason
        case .answered(_, let response) where !answers(statusCode: response.statusCode):
            return "HTTP \(response.statusCode)"
        case .answered(let data, let response):
            if backend == .plex { return (200...299).contains(response.statusCode) ? nil : "HTTP \(response.statusCode)" }
            guard backend == .silo else { return nil }
            guard (200...299).contains(response.statusCode) else { return "HTTP \(response.statusCode)" }
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            guard let major = object?["api_major"] as? Int else { return "no api_major" }
            return major == 2 ? nil : "api_major \(major)"
        }
    }

    private static func judge(_ outcome: ProbeOutcome, backend: BackendKind, expectedServerID: String) -> (Identity, String?) {
        let path = identityPath(for: backend)
        switch outcome {
        case .failed(let reason):
            return (.noAnswer, "\(path) \(reason)")
        case .answered(_, let response) where !(200...299).contains(response.statusCode):
            return (.noAnswer, "\(path) HTTP \(response.statusCode)")
        case .answered(let data, _) where !identifies(data, as: expectedServerID, backend: backend):
            return (.otherServer, "answers as server \(answeredID(data, backend: backend)), session expects \(expectedServerID.prefix(8))")
        case .answered:
            return (.matches, nil)
        }
    }

    /// Why the last identity probe of each host failed, so a failure that keeps repeating is logged
    /// once (Sodalite#199). The verdict line names only the host, and a working server that the
    /// strip calls unreachable leaves three suspects that look the same from outside: an identity
    /// that does not match, a readiness endpoint answering 5xx, and the two second cap.
    private static let lastFailures = OSAllocatedUnfairLock(initialState: [String: String]())

    private static func noteProbeFailure(_ failure: String?, host: String) {
        let isNew = lastFailures.withLock { failures in
            defer { failures[host] = failure }
            return failure != nil && failures[host] != failure
        }
        if isNew, let failure {
            LogTap.shared.note("[network] probe of \(host) failed: \(failure)")
        }
    }

    private static func idKey(for backend: BackendKind) -> String {
        switch backend {
        case .jellyfin: "Id"
        case .silo: "server_id"
        case .plex: "machineIdentifier"
        }
    }

    /// Plex wraps every answer in `MediaContainer`; the others answer at the top level.
    private static func identityObject(_ body: Data, backend: BackendKind) -> [String: Any]? {
        let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
        return backend == .plex ? object?["MediaContainer"] as? [String: Any] : object
    }

    private static func answeredID(_ body: Data, backend: BackendKind) -> String {
        let object = identityObject(body, backend: backend)
        return (object?[idKey(for: backend)] as? String).map { String($0.prefix(8)) } ?? "(no \(idKey(for: backend)))"
    }

    /// Whether an identity body names this server. Jellyfin writes the id as 32 hex digits;
    /// compared without case or dashes so a server that formats it as a UUID still matches. Silo's
    /// `server_id` is a UUID, compared without case.
    static func identifies(_ body: Data, as expectedServerID: String, backend: BackendKind = .jellyfin) -> Bool {
        guard let object = identityObject(body, backend: backend),
              let id = object[idKey(for: backend)] as? String
        else { return false }
        return isSameServer(id, expectedServerID, backend: backend)
    }

    nonisolated static func isSameServer(_ id: String, _ other: String, backend: BackendKind = .jellyfin) -> Bool {
        switch backend {
        case .jellyfin: normalizedServerID(id) == normalizedServerID(other)
        case .silo, .plex: id.lowercased() == other.lowercased()
        }
    }

    nonisolated private static func normalizedServerID(_ id: String) -> String {
        id.replacingOccurrences(of: "-", with: "").lowercased()
    }

    static func seerr(_ base: URL) async -> Bool {
        await responds(at: base.appending(path: "api/v1/status"))
    }

    private static func responds(at url: URL) async -> Bool {
        guard let (_, response) = await fetch(url) else { return false }
        return answers(statusCode: response.statusCode)
    }

    private static func fetch(_ url: URL) async -> (Data, HTTPURLResponse)? {
        guard case .answered(let data, let response) = await outcome(at: url) else { return nil }
        return (data, response)
    }

    /// Not an `Error`: the reason is a log line, never a viewer's.
    enum ProbeOutcome: Sendable {
        case answered(Data, HTTPURLResponse)
        case failed(String)
    }

    private static func outcome(at url: URL, timeout: TimeInterval = timeout, backend: BackendKind = .jellyfin) async -> ProbeOutcome {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        config.waitsForConnectivity = false
        let session = URLSession(
            configuration: config, delegate: ServerTrustDelegate.shared, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            let (data, response) = try await session.data(for: Self.probeRequest(url, backend: backend))
            guard let http = response as? HTTPURLResponse else {
                return .failed("no HTTP response")
            }
            return .answered(data, http)
        } catch let error as URLError {
            return .failed("no answer (URLError \(error.code.rawValue))")
        } catch {
            return .failed("no answer (\(type(of: error)))")
        }
    }
}

/// Last route that worked per server id; seeds the synchronous client setup
/// on launch and the both-probes-dead fallback.
struct ServerRouteStore {
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func lastRoute(serverID: String) -> ServerRoute? {
        defaults.string(forKey: key(serverID)).flatMap(ServerRoute.init(rawValue:))
    }

    func setLastRoute(_ route: ServerRoute, serverID: String) {
        defaults.set(route.rawValue, forKey: key(serverID))
    }

    private func key(_ serverID: String) -> String { "serverRoute.\(serverID)" }
}
