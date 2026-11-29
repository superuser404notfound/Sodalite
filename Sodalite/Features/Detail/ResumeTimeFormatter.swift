import Foundation

/// A compact resume label: "12:34" sub-hour, "1:02:45" past an hour. Language-neutral, so it's reused across all 26 locales without the catalog.
enum ResumeTimeFormatter {
    static func format(_ duration: Duration) -> String? {
        guard duration > .zero else { return nil }
        return duration.inSeconds.clockDisplay()
    }
}
