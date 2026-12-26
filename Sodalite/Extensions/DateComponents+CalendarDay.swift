import Foundation

extension DateComponents {
    /// The calendar day a stamp is written for, read off its leading `yyyy-MM-dd` alone. An air date
    /// is a day, not an instant: Jellyfin stores it as UTC midnight and Seerr sends the bare day, and
    /// shifting either into the viewer's time zone would show it a day early west of UTC.
    nonisolated init?(calendarDayOf stamp: String?) {
        guard let stamp, stamp.count >= 10 else { return nil }
        let parts = stamp.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        self.init(year: parts[0], month: parts[1], day: parts[2])
    }

    /// Midnight of this day in `timeZone`. Servers write Gregorian days, so the device's own calendar
    /// must not read them: on the Buddhist one 2026 is a year five centuries back.
    nonisolated func gregorianDate(in timeZone: TimeZone) -> Date? {
        guard let year, let month, let day else { return nil }
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = timeZone
        return gregorian.date(from: DateComponents(year: year, month: month, day: day))
    }
}
