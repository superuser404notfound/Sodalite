import CryptoKit
import Foundation

/// How a log line names a server or a profile: never by the name its owner gave it, but by a short id
/// that stays the same, so two lines about one profile still read as one profile.
///
/// This happens where the line is written and not at the `LogTap` funnel. A name is ordinary text, and
/// a profile called "Home" would black out `[HomeRefresh]` in every line.
nonisolated enum LogName {

    static func server(_ id: String) -> String { "server \(id.prefix(8))" }

    /// The same fingerprint the `[ProfileSettings]` and `[Trakt]` lines carry.
    static func profile(_ userID: String, serverID: String) -> String {
        "profile \(ProfileKey(serverID: serverID, userID: userID).fingerprint)"
    }
}

/// Replaces the public host names of the user's own servers with an alias (`host-3f2a91bc`).
///
/// Hosts ride in every URL the app and the engine log, so unlike names they are replaced at the
/// `LogTap` funnel, by value. Only registered hosts are touched: `image.tmdb.org` or `plex.tv` say
/// nothing about the user and stay readable. LAN addresses stay as well, a connection bug is read
/// from them.
///
/// The alias is salted per install. Without the salt anyone could hash a guessed domain and compare.
nonisolated enum LogHostAliases {

    private struct Entry {
        let needle: [UInt8]
        let alias: [UInt8]
        let isIPv4: Bool
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var entries: [Entry] = []
    nonisolated(unsafe) private static var registered: Set<String> = []

    private static let saltKey = "logTap.hostSalt"
    private static let salt: String = {
        if let stored = UserDefaults.standard.string(forKey: saltKey) { return stored }
        let fresh = UUID().uuidString
        UserDefaults.standard.set(fresh, forKey: saltKey)
        return fresh
    }()

    static func alias(for host: String) -> String { "host-" + saltedDigest(host.lowercased()) }

    /// For a value short enough to guess, a domain or a numeric plex.tv account id.
    static func saltedDigest(_ value: String) -> String {
        SHA256.hash(data: Data((salt + value).utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
    }

    static func register(_ url: URL?) {
        guard let url, let host = url.host(), !host.isEmpty, !isLocal(url, host: host) else { return }
        // `192.168.1`, typed half way, would otherwise be taken out of every LAN address.
        let isNumeric = host.allSatisfy { $0.isNumber || $0 == "." }
        if isNumeric, host.split(separator: ".").count != 4 { return }
        lock.lock()
        defer { lock.unlock() }
        guard registered.insert(host).inserted else { return }
        let alias = Array(alias(for: host).utf8)
        // `LogRedaction` runs first and has already taken the hash out of a plex.direct host.
        let redacted = LogRedaction.redact("https://\(host)").dropFirst("https://".count)
        for form in Set([host, host.lowercased(), String(redacted)]) {
            entries.append(Entry(needle: Array(form.utf8), alias: alias, isIPv4: isNumeric))
        }
        // Longest first, so `tv.example.com` goes whole when `example.com` is registered too.
        entries.sort { $0.needle.count > $1.needle.count }
    }

    /// A redirect often leads to the login page of the user's own proxy, a sibling of the server's name
    /// that no record holds. Only siblings count: posters redirect to public image hosts, and those
    /// have to stay readable.
    static func registerRedirect(from: URL?, to: URL?) {
        guard let source = from?.host()?.lowercased(), let target = to?.host()?.lowercased() else { return }
        let parent = source.split(separator: ".").suffix(2).joined(separator: ".")
        guard parent.contains("."), target == parent || target.hasSuffix("." + parent) else { return }
        lock.lock()
        let isOurs = registered.contains { $0.lowercased() == source }
        lock.unlock()
        if isOurs { register(to) }
    }

    static func register(_ server: JellyfinServer) {
        register(server.internalURL)
        register(server.externalURL)
        for connection in server.plexConnections ?? [] { register(connection) }
    }

    static func register(_ connection: PlexConnection) {
        register(connection.uri)
        if let address = connection.address {
            register(URL(string: address.contains(":") ? "http://[\(address)]" : "http://\(address)"))
        }
    }

    static func apply(to line: String) -> String {
        lock.lock()
        let entries = entries
        lock.unlock()
        guard !entries.isEmpty else { return line }

        var bytes = Array(line.utf8)
        var changed = false
        for entry in entries {
            var from = 0
            while let hit = firstRange(of: entry.needle, in: bytes, from: from) {
                if continuesHost(hit, in: bytes, isIPv4: entry.isIPv4) {
                    from = hit.lowerBound + 1
                    continue
                }
                bytes.replaceSubrange(hit, with: entry.alias)
                changed = true
                from = hit.lowerBound + entry.alias.count
            }
        }
        return changed ? String(decoding: bytes, as: UTF8.self) : line
    }

    /// `192-168-1-5.<hash>.plex.direct` is a LAN address in a public name.
    private static func isLocal(_ url: URL, host: String) -> Bool {
        if ServerURLClassifier.isInternal(url) { return true }
        guard host.lowercased().hasSuffix(".plex.direct"), let label = host.split(separator: ".").first,
              let address = URL(string: "http://\(label.replacingOccurrences(of: "-", with: "."))"),
              address.host()?.split(separator: ".").count == 4
        else { return false }
        return ServerURLClassifier.isInternal(address)
    }

    private static func firstRange(of needle: [UInt8], in bytes: [UInt8], from: Int) -> Range<Int>? {
        bytes.withUnsafeBytes { haystack in
            guard let base = haystack.baseAddress, from < haystack.count,
                  let hit = memmem(base + from, haystack.count - from, needle, needle.count)
            else { return nil }
            let start = UnsafeRawPointer(hit) - base
            return start ..< start + needle.count
        }
    }

    /// Whether the match is a piece of a longer host: `example.com` in `notexample.com`, `81.2.3.4` in
    /// `81.2.3.45`. A name still matches behind a dot, `auth.example.com` gives the domain away too.
    private static func continuesHost(_ range: Range<Int>, in bytes: [UInt8], isIPv4: Bool) -> Bool {
        func byte(_ index: Int) -> UInt8? { bytes.indices.contains(index) ? bytes[index] : nil }
        func isAlphanumeric(_ byte: UInt8?) -> Bool {
            guard let byte else { return false }
            return (0x30 ... 0x39).contains(byte) || (0x41 ... 0x5A).contains(byte) || (0x61 ... 0x7A).contains(byte)
        }
        func joins(_ separator: UInt8?, _ beyond: UInt8?) -> Bool {
            guard isAlphanumeric(beyond) else { return false }
            return separator == UInt8(ascii: "-") || (isIPv4 && separator == UInt8(ascii: "."))
        }
        let start = range.lowerBound, end = range.upperBound
        // The `2F` of an escaped slash is not a part of the host behind it.
        let followsEscape = byte(start - 3) == UInt8(ascii: "%")
        if !followsEscape, isAlphanumeric(byte(start - 1)) || joins(byte(start - 1), byte(start - 2)) { return true }
        return isAlphanumeric(byte(end)) || joins(byte(end), byte(end + 1))
    }
}
