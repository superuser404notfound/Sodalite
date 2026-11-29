import Foundation

/// Parses the ISO 8601 shapes Jellyfin and Seerr send: `...T10:00:00Z` with no fraction or with 1 to 7
/// fractional digits, with a `Z` or a `+02:00` offset. Four immutable parse styles shared by every
/// decode, where the old decoder built a DateFormatter per date: 152 ms against 3 ms for a 500-program
/// page (audit NET-203). Lives with the Top Shelf so the shelf orders its rows by the same instants
/// Home does.
nonisolated enum ISODateParser {
    private static let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let plain = Date.ISO8601FormatStyle()
    // "+02:00" offsets, which the two above do not read.
    private static let fractionalColon = Date.ISO8601FormatStyle(timeZoneSeparator: .colon, includingFractionalSeconds: true)
    private static let plainColon = Date.ISO8601FormatStyle(timeZoneSeparator: .colon)

    static func parse(_ raw: String) -> Date? {
        parseZoned(raw) ?? (hasZone(raw) ? nil : parseZoned(raw + "Z"))
    }

    /// A last-played stamp, read at the three fractional digits the Trakt and download paths always
    /// read it at. Jellyfin writes seven, and a full parse rounds .9999995 up into the next second.
    /// Home and the Top Shelf both order Continue Watching by this, so they agree on every tie.
    static func parseMilliseconds(_ raw: String) -> Date? {
        parse(millisecondStamp(raw))
    }

    static func millisecondStamp(_ raw: String) -> String {
        guard let dot = raw.firstIndex(of: ".") else { return raw }
        let zone = raw[dot...].firstIndex(where: { $0 == "Z" || $0 == "z" || $0 == "+" || $0 == "-" }) ?? raw.endIndex
        let digits = raw[raw.index(after: dot)..<zone]
        guard digits.count > 3 else { return raw }
        return raw[..<dot] + "." + digits.prefix(3) + raw[zone...]
    }

    private static func parseZoned(_ raw: String) -> Date? {
        if let date = try? fractional.parse(raw) { return date }
        if let date = try? plain.parse(raw) { return date }
        if let date = try? fractionalColon.parse(raw) { return date }
        return try? plainColon.parse(raw)
    }

    /// Zone designator after the time part: `Z`, `+hh:mm`, `-hhmm`. The old Live TV parser read a
    /// zoneless stamp as UTC, so that shape gets a "Z" (audit FR-DAT-2). A stamp with no time part
    /// counts as zoned, so it is never given one.
    static func hasZone(_ raw: String) -> Bool {
        guard let t = raw.firstIndex(where: { $0 == "T" || $0 == "t" }) else { return true }
        return raw[t...].contains(where: { $0 == "Z" || $0 == "z" || $0 == "+" || $0 == "-" })
    }
}
