import Foundation

extension TimeInterval {
    /// The one spelling of a duration in the app, a runtime, a time remaining and a countdown alike:
    /// "52m" / "1h 48m" / "2h" (en), "1h 48min" (de), "1sa 48d" (tr) (Sodalite#165). CLDR's narrow
    /// units rather than suffixes of our own: those put German at 69.9pt against 51.1 and Polish at
    /// 74.5 against 51.1 on the resume label (Sodalite#99), and five languages never had theirs
    /// translated at all.
    ///
    /// Always rounded UP, so a time left never promises less than there is and "0m" cannot appear
    /// for anything longer than zero. A runtime takes the same rounding, or a film of 1h 47m 10s
    /// would list 1h 47m and show 1h 48m left five seconds in.
    var durationDisplay: String {
        Duration.seconds(Swift.max(0, self))
            .formatted(.units(allowed: [.hours, .minutes], width: .narrow,
                              fractionalPart: .hide(rounded: .up)))
    }
}

extension TimeInterval {
    /// A position on a clock, "5:03" or "1:02:45" (audit CMP-R201). `padMinutes` gives the player's
    /// "05:03" below an hour. Negative, NaN and infinite values read as zero rather than trapping.
    func clockDisplay(padMinutes: Bool = false) -> String {
        let total = isFinite ? Int(Swift.min(Swift.max(self, 0), 359_999_999)) : 0
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        let sec = s < 10 ? "0\(s)" : "\(s)"
        if h > 0 { return "\(h):\(m < 10 ? "0" : "")\(m):\(sec)" }
        return padMinutes && m < 10 ? "0\(m):\(sec)" : "\(m):\(sec)"
    }
}

extension Duration {
    /// `durationDisplay` for a runtime or a time left.
    var durationDisplay: String {
        inSeconds.durationDisplay
    }
}

extension Int64 {
    /// Jellyfin ticks (100ns units) as `durationDisplay`.
    var ticksToDurationDisplay: String {
        ticksToSeconds.durationDisplay
    }

    /// Convert Jellyfin ticks to TimeInterval (seconds)
    var ticksToSeconds: TimeInterval {
        TimeInterval(self) / 10_000_000
    }
}
