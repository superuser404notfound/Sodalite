import Foundation
import Network

/// One mDNS answer for `_silo._tcp`, resolved to an address.
nonisolated struct SiloAdvert: Sendable, Equatable {
    /// TXT `id`, the server's native id as the advert claims it. Nil when the TXT record has none.
    let txtID: String?
    /// The instance name. Not unique: a second process on the same name advertises `Silo (2)`.
    let name: String
    let address: URL
}

/// Where adverts come from, a seam so the grouping and the identity check run without a network.
protocol SiloAdvertBrowsing: Sendable {
    func browse() -> AsyncStream<SiloAdvert>
}

/// Finds Silo servers on the local network.
///
/// Silo advertises one entry per API process and per interface, all with the same TXT `id`, so
/// adverts are grouped by that id and each group yields at most one server. An advert is only a
/// claim: an address is listed only after `SiloProbe.detect` asked it and `/system/identity`
/// named the same id the TXT record did. Silo does not answer Jellyfin's UDP 7359 broadcast, so
/// a Silo host never shows up twice.
nonisolated final class SiloDiscovery: JellyfinServerDiscoveryProtocol {
    typealias Detect = @Sendable (URL) async -> DiscoveredSilo?

    /// One confirmation's ceiling, the identity probe's patience. The discovery client has no
    /// request timeout of its own (URLSession's 60 s), and the list only says "nothing found" once
    /// the last confirmation returns, so a Silo whose HTTP side hangs held the scan for a minute.
    static let confirmationCap: Duration = .seconds(ServerProbe.identityPatience)

    private let browser: any SiloAdvertBrowsing
    private let detect: Detect
    private let cap: Duration

    init(browser: any SiloAdvertBrowsing = BonjourSiloBrowser(), detect: Detect? = nil,
         confirmationCap: Duration = SiloDiscovery.confirmationCap) {
        self.browser = browser
        self.detect = detect ?? { await SiloProbe.detect($0) }
        self.cap = confirmationCap
    }

    /// `detect`, or nil once `cap` has passed. The stalled probe is cancelled.
    private static func capped(_ detect: @escaping Detect, _ url: URL, cap: Duration) async -> DiscoveredSilo? {
        await withTaskGroup(of: DiscoveredSilo?.self) { group in
            group.addTask { await detect(url) }
            group.addTask {
                try? await Task.sleep(for: cap)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    func discover() -> AsyncStream<DiscoveredServer> {
        let browser = self.browser, cap = self.cap
        let detect: Detect = { [detect = self.detect] url in await Self.capped(detect, url, cap: cap) }
        return AsyncStream { continuation in
            let task = Task {
                let book = AdvertBook()
                await withTaskGroup(of: Void.self) { group in
                    for await advert in browser.browse() {
                        guard let id = advert.txtID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                              !id.isEmpty
                        else { continue }
                        guard await book.offer(advert.address, id: id) else { continue }
                        group.addTask {
                            while let url = await book.next(id: id) {
                                guard let found = await detect(url) else { continue }
                                guard ServerProbe.isSameServer(found.serverID, id, backend: .silo) else {
                                    LogTap.shared.note("[discovery] silo advert at \(url.host() ?? "?") claims \(id.prefix(8)), answers as \(found.serverID.prefix(8)); not listed")
                                    continue
                                }
                                await book.confirm(id)
                                continuation.yield(DiscoveredServer(
                                    id: found.serverID, name: found.name, address: found.baseURL, backend: .silo))
                                return
                            }
                        }
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// Which addresses each advertised id still has to try. One worker per id at a time, so two
/// interfaces of one server are not probed in parallel and listed twice.
private actor AdvertBook {
    private var queued: [String: [URL]] = [:]
    private var tried: [String: Set<URL>] = [:]
    private var working: Set<String> = []
    private var confirmed: Set<String> = []

    /// Queues `url` for `id`; true when nobody works on `id` yet and the caller should start.
    func offer(_ url: URL, id: String) -> Bool {
        guard !confirmed.contains(id), !tried[id, default: []].contains(url) else { return false }
        tried[id, default: []].insert(url)
        queued[id, default: []].append(url)
        return working.insert(id).inserted
    }

    func next(id: String) -> URL? {
        guard !confirmed.contains(id), var urls = queued[id], !urls.isEmpty else {
            working.remove(id)
            queued[id] = nil
            return nil
        }
        let url = urls.removeFirst()
        queued[id] = urls
        return url
    }

    func confirm(_ id: String) {
        confirmed.insert(id)
        queued[id] = nil
    }
}

/// `NWBrowser` over `_silo._tcp` in `local.`, each result resolved to an IPv4 address per
/// interface by a short TCP connect. Plain http on the API port, as Silo advertises it.
nonisolated final class BonjourSiloBrowser: SiloAdvertBrowsing {
    static let serviceType = "_silo._tcp"
    private let scanDuration: TimeInterval
    private let resolveTimeout: TimeInterval

    init(scanDuration: TimeInterval = 4, resolveTimeout: TimeInterval = 3) {
        self.scanDuration = scanDuration
        self.resolveTimeout = resolveTimeout
    }

    func browse() -> AsyncStream<SiloAdvert> {
        let scan = scanDuration, resolve = resolveTimeout
        return AsyncStream { continuation in
            let session = BrowseSession(continuation: continuation, scanDuration: scan, resolveTimeout: resolve)
            continuation.onTermination = { _ in session.cancel() }
            session.start()
        }
    }
}

/// Every field is touched on `queue` only.
private nonisolated final class BrowseSession: @unchecked Sendable {
    private let queue = DispatchQueue(label: "de.superuser404.Sodalite.silo-browse")
    private let continuation: AsyncStream<SiloAdvert>.Continuation
    private let scanDuration: TimeInterval
    private let resolveTimeout: TimeInterval
    private var browser: NWBrowser?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var seen: Set<String> = []
    private var scanEnded = false
    private var finished = false

    init(continuation: AsyncStream<SiloAdvert>.Continuation, scanDuration: TimeInterval, resolveTimeout: TimeInterval) {
        self.continuation = continuation
        self.scanDuration = scanDuration
        self.resolveTimeout = resolveTimeout
    }

    func start() {
        queue.async { [self] in
            let browser = NWBrowser(
                for: .bonjourWithTXTRecord(type: BonjourSiloBrowser.serviceType, domain: "local."),
                using: .tcp)
            browser.browseResultsChangedHandler = { [weak self] _, changes in
                self?.handle(changes)
            }
            browser.stateUpdateHandler = { [weak self] state in
                if case .failed(let error) = state {
                    LogTap.shared.note("[discovery] silo browse failed: \(error)")
                    self?.endScan()
                }
            }
            self.browser = browser
            browser.start(queue: queue)
            queue.asyncAfter(deadline: .now() + scanDuration) { [weak self] in self?.endScan() }
        }
    }

    func cancel() {
        queue.async { [self] in
            scanEnded = true
            browser?.cancel()
            browser = nil
            for connection in connections.values { connection.cancel() }
            connections.removeAll()
            finishIfIdle()
        }
    }

    private func handle(_ changes: Set<NWBrowser.Result.Change>) {
        guard !scanEnded else { return }
        for change in changes {
            let result: NWBrowser.Result
            switch change {
            case .added(let added): result = added
            case .changed(_, let new, _): result = new
            default: continue
            }
            guard case .service(let name, _, _, _) = result.endpoint else { continue }
            var txtID: String?
            if case .bonjour(let txt) = result.metadata { txtID = txt["id"] }
            let interfaces: [NWInterface?] = result.interfaces.isEmpty ? [nil] : result.interfaces
            for interface in interfaces {
                let key = "\(name)|\(interface?.name ?? "")|\(txtID ?? "")"
                guard seen.insert(key).inserted else { continue }
                resolve(result.endpoint, name: name, txtID: txtID, interface: interface)
            }
        }
    }

    private func resolve(_ endpoint: NWEndpoint, name: String, txtID: String?, interface: NWInterface?) {
        let parameters = NWParameters.tcp
        // An IPv6 answer is usually link-local, which needs a zone a URL cannot carry well.
        if let ip = parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
            ip.version = .v4
        }
        parameters.requiredInterface = interface
        let connection = NWConnection(to: endpoint, using: parameters)
        let key = ObjectIdentifier(connection)
        connections[key] = connection
        let complete: @Sendable (URL?) -> Void = { [weak self] url in
            guard let self, self.connections.removeValue(forKey: key) != nil else { return }
            connection.cancel()
            if let url, !self.finished {
                self.continuation.yield(SiloAdvert(txtID: txtID, name: name, address: url))
            }
            self.finishIfIdle()
        }
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready: complete(Self.httpURL(connection.currentPath?.remoteEndpoint))
            case .failed, .waiting, .cancelled: complete(nil)
            default: break
            }
        }
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + resolveTimeout) { complete(nil) }
    }

    private func endScan() {
        guard !scanEnded else { return }
        scanEnded = true
        browser?.cancel()
        browser = nil
        finishIfIdle()
    }

    private func finishIfIdle() {
        guard scanEnded, connections.isEmpty, !finished else { return }
        finished = true
        continuation.finish()
    }

    private static func httpURL(_ endpoint: NWEndpoint?) -> URL? {
        guard case .hostPort(let host, let port)? = endpoint else { return nil }
        let text: String
        switch host {
        case .ipv4(let address):
            // The description can carry an interface scope ("192.168.1.5%en0").
            text = String("\(address)".split(separator: "%").first ?? "")
        case .name(let name, _):
            text = name
        default:
            return nil
        }
        guard !text.isEmpty else { return nil }
        return URL(string: "http://\(text):\(port.rawValue)")
    }
}
