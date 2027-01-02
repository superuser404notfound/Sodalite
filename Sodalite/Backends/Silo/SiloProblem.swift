import Foundation

/// A Silo error answer. Silo sends RFC 9457 Problem Details, and the part to branch on is the last
/// path segment of `type` (`.../problems/invalid_token` is `invalid_token`).
nonisolated struct SiloProblem: Error, LocalizedError, Sendable, Equatable {
    let status: Int
    /// Nil when the body was not a problem document (a proxy's HTML page, an empty 502).
    let code: String?
    /// `errors[0].code`, which tells apart what one `type` covers (a live channel's stream limit).
    let errorCode: String?
    let retryAfter: Duration?
    let detail: String?

    var errorDescription: String? {
        if let detail, !detail.isEmpty { return detail }
        if let code { return "HTTP \(status) · \(code)" }
        return "HTTP \(status)"
    }

    /// The three 401s a refresh can cure. `token_refresh_required` follows a role change by an
    /// admin; the other two are an expired or revoked access token.
    static let refreshCodes: Set<String> = ["token_refresh_required", "invalid_token", "session_expired"]

    /// A 401 the client answers with one refresh. A 401 without a readable code counts too: a
    /// proxy in front of Silo may have replaced the body.
    var asksForRefresh: Bool {
        guard status == 401 else { return false }
        guard let code else { return true }
        return Self.refreshCodes.contains(code)
    }

    init(status: Int, code: String?, errorCode: String? = nil, retryAfter: Duration? = nil, detail: String? = nil) {
        self.status = status
        self.code = code
        self.errorCode = errorCode
        self.retryAfter = retryAfter
        self.detail = detail
    }

    init(response: HTTPURLResponse, data: Data, now: Date = Date()) {
        let document = try? JSONDecoder().decode(Document.self, from: data)
        self.init(
            status: response.statusCode,
            code: document?.type.flatMap(Self.code(fromType:)),
            errorCode: document?.errors?.first?.code,
            retryAfter: response.value(forHTTPHeaderField: "Retry-After")
                .flatMap { Self.retryAfter($0, now: now) },
            detail: document?.detail ?? document?.title
        )
    }

    static func code(fromType type: String) -> String? {
        let path = type.split(whereSeparator: { $0 == "?" || $0 == "#" }).first.map(String.init) ?? type
        guard let last = path.split(separator: "/").last.map(String.init),
              !last.isEmpty, last != "about:blank" else { return nil }
        return last
    }

    /// Seconds, or an HTTP date (RFC 9110 allows both).
    static func retryAfter(_ raw: String, now: Date) -> Duration? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        if let seconds = Int(trimmed), seconds >= 0 { return .seconds(seconds) }
        guard let date = try? Date(trimmed, strategy: httpDate) else { return nil }
        return .seconds(max(0, Int(date.timeIntervalSince(now).rounded(.up))))
    }

    /// IMF-fixdate, `Mon, 30 Nov 2026 00:00:30 GMT`. One immutable strategy, not a formatter per
    /// call (the NET-203 rule).
    private static let httpDate = Date.ParseStrategy(
        format: "\(weekday: .abbreviated), \(day: .twoDigits) \(month: .abbreviated) \(year: .padded(4)) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits) GMT",
        locale: Locale(identifier: "en_US_POSIX"),
        timeZone: TimeZone(identifier: "GMT")!
    )

    private struct Document: Decodable {
        let type: String?
        let title: String?
        let detail: String?
        let errors: [Entry]?

        struct Entry: Decodable { let code: String? }

        enum CodingKeys: String, CodingKey { case type, title, detail, errors }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            type = try? fields.decode(String.self, forKey: .type)
            title = try? fields.decode(String.self, forKey: .title)
            detail = try? fields.decode(String.self, forKey: .detail)
            // Its shape must never cost the code above.
            errors = try? fields.decode([Entry].self, forKey: .errors)
        }
    }
}
