import Foundation
import Darwin

/// One datagram that came back to the GDM question, with the address it came from.
nonisolated struct PlexGDMAnswer: Sendable, Equatable {
    let data: Data
    let sender: String
}

/// Where GDM answers come from, a seam so parsing and the identity check run without a network.
protocol PlexGDMTransport: Sendable {
    func receive() -> AsyncStream<PlexGDMAnswer>
}

/// Finds Plex servers on the local network with GDM, Plex's multicast "who is there".
///
/// An answer is only a claim. The address is the datagram's sender plus the announced port, and it
/// is listed only after `PlexProbe.detect` asked it and `/identity` named the same
/// `Resource-Identifier`. A row opens the Plex sign-in, never a record: GDM carries no token.
nonisolated final class PlexDiscovery: JellyfinServerDiscoveryProtocol {
    typealias Detect = @Sendable (URL) async -> DiscoveredPlex?

    struct Entry: Equatable {
        let id: String
        let name: String
        let address: URL
    }

    /// One confirmation's ceiling, the same patience as Silo's.
    static let confirmationCap: Duration = .seconds(ServerProbe.identityPatience)

    private let transport: any PlexGDMTransport
    private let detect: Detect
    private let cap: Duration

    init(transport: any PlexGDMTransport = UDPPlexGDMTransport(), detect: Detect? = nil,
         confirmationCap: Duration = PlexDiscovery.confirmationCap) {
        self.transport = transport
        self.detect = detect ?? { await PlexProbe.detect($0) }
        self.cap = confirmationCap
    }

    /// Reads one `HTTP/1.0 200 OK` answer. Header names are case blind, and only
    /// `Content-Type: plex/media-server` with an id and a port counts.
    static func parse(_ data: Data, sender: String) -> Entry? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        var lines = text.components(separatedBy: "\r\n").flatMap { $0.components(separatedBy: "\n") }
        guard let status = lines.first, status.hasPrefix("HTTP/1."), status.contains(" 200") else { return nil }
        lines.removeFirst()
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            headers[key] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        guard headers["content-type"]?.lowercased() == "plex/media-server",
              let id = headers["resource-identifier"], !id.isEmpty,
              let port = headers["port"].flatMap({ Int($0) }), (1...65535).contains(port),
              !sender.isEmpty,
              let address = URL(string: "http://\(sender):\(port)")
        else { return nil }
        let name = headers["name"].flatMap { $0.isEmpty ? nil : $0 } ?? "Plex"
        return Entry(id: id, name: name, address: address)
    }

    private static func capped(_ detect: @escaping Detect, _ url: URL, cap: Duration) async -> DiscoveredPlex? {
        await withTaskGroup(of: DiscoveredPlex?.self) { group in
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
        let transport = self.transport, cap = self.cap
        let detect: Detect = { [detect = self.detect] url in await Self.capped(detect, url, cap: cap) }
        return AsyncStream { continuation in
            let task = Task {
                let seen = SeenEntries()
                await withTaskGroup(of: Void.self) { group in
                    for await answer in transport.receive() {
                        guard let entry = Self.parse(answer.data, sender: answer.sender),
                              await seen.insert(entry.address)
                        else { continue }
                        group.addTask {
                            guard let found = await detect(entry.address) else { return }
                            guard ServerProbe.isSameServer(found.machineIdentifier, entry.id, backend: .plex) else {
                                LogTap.shared.note("[discovery] plex answer at \(entry.address.host() ?? "?") claims \(entry.id.prefix(8)), answers as \(found.machineIdentifier.prefix(8)); not listed")
                                return
                            }
                            continuation.yield(DiscoveredServer(
                                id: entry.id, name: entry.name, address: found.baseURL, backend: .plex))
                        }
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// GDM is sent more than once and a multihomed server answers per interface, so each address is
/// probed once.
private actor SeenEntries {
    private var addresses: Set<URL> = []

    func insert(_ address: URL) -> Bool {
        addresses.insert(address).inserted
    }
}

/// The real transport: `M-SEARCH * HTTP/1.0` to 239.0.0.250:32414, answers for a few seconds,
/// the question repeated every second since UDP drops.
nonisolated final class UDPPlexGDMTransport: PlexGDMTransport {
    static let group = "239.0.0.250"
    static let port: UInt16 = 32414
    private let scanDuration: TimeInterval

    init(scanDuration: TimeInterval = 4) {
        self.scanDuration = scanDuration
    }

    private final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        var isCancelled: Bool { lock.withLock { cancelled } }
        func cancel() { lock.withLock { cancelled = true } }
    }

    func receive() -> AsyncStream<PlexGDMAnswer> {
        let duration = scanDuration
        let state = State()
        return AsyncStream { continuation in
            continuation.onTermination = { _ in state.cancel() }
            DispatchQueue.global(qos: .utility).async {
                Self.run(duration: duration, state: state, continuation: continuation)
            }
        }
    }

    private static func run(duration: TimeInterval, state: State, continuation: AsyncStream<PlexGDMAnswer>.Continuation) {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { continuation.finish(); return }
        defer { close(fd); continuation.finish() }

        var ttl: UInt8 = 2
        _ = setsockopt(fd, IPPROTO_IP, IP_MULTICAST_TTL, &ttl, socklen_t(MemoryLayout<UInt8>.size))
        var timeout = timeval(tv_sec: 1, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var dest = sockaddr_in()
        dest.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        dest.sin_family = sa_family_t(AF_INET)
        dest.sin_port = port.bigEndian
        dest.sin_addr.s_addr = inet_addr(group)
        let payload = Array("M-SEARCH * HTTP/1.0\r\n\r\n".utf8)

        let deadline = Date().addingTimeInterval(duration)
        var nextSend = Date.distantPast
        var buffer = [UInt8](repeating: 0, count: 4096)
        while Date() < deadline, !state.isCancelled {
            if Date() >= nextSend {
                withUnsafePointer(to: &dest) { pointer in
                    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                        _ = payload.withUnsafeBytes {
                            sendto(fd, $0.baseAddress, $0.count, 0, address, socklen_t(MemoryLayout<sockaddr_in>.size))
                        }
                    }
                }
                nextSend = Date().addingTimeInterval(1)
            }
            var from = sockaddr_in()
            var fromLength = socklen_t(MemoryLayout<sockaddr_in>.size)
            let count = buffer.withUnsafeMutableBytes { raw in
                withUnsafeMutablePointer(to: &from) { pointer in
                    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        recvfrom(fd, raw.baseAddress, raw.count, 0, $0, &fromLength)
                    }
                }
            }
            guard count > 0 else { continue }
            var address = from.sin_addr
            var text = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            guard inet_ntop(AF_INET, &address, &text, socklen_t(INET_ADDRSTRLEN)) != nil else { continue }
            continuation.yield(PlexGDMAnswer(data: Data(buffer.prefix(count)), sender: String(cString: text)))
        }
    }
}
