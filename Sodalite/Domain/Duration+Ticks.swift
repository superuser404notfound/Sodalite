import Foundation

extension Duration {
    /// Whole 100 ns units, truncated toward zero. Every backend so far counts in them, and going
    /// through them keeps a value that came from one exact on the way back out.
    nonisolated var wholeHundredNanoseconds: Int64 {
        let parts = components
        return parts.seconds * 10_000_000 + parts.attoseconds / 100_000_000_000
    }

    /// Through whole 100 ns units, so a Jellyfin position comes back as Double(ticks) / 1e7 exactly.
    nonisolated var inSeconds: Double {
        Double(wholeHundredNanoseconds) / 1e7
    }

    /// `self` as a share of `total`, through whole 100 ns units, so a Jellyfin ratio comes out as
    /// Double(ticks) / Double(totalTicks) exactly.
    nonisolated func ratio(to total: Duration) -> Double {
        Double(wholeHundredNanoseconds) / Double(total.wholeHundredNanoseconds)
    }
}

extension Duration {
    /// A count of whole 100 ns units, exactly. The inverse of `wholeHundredNanoseconds`.
    nonisolated init(hundredNanoseconds units: Int64) {
        self.init(secondsComponent: units / 10_000_000, attosecondsComponent: (units % 10_000_000) * 100_000_000_000)
    }

    /// A playhead in seconds as a position to report. Truncated to whole 100 ns units first, the way
    /// every report computed `Int64(seconds * 10_000_000)` before, so the number on the wire stays.
    nonisolated static func playhead(seconds: Double) -> Duration {
        Duration(hundredNanoseconds: Int64(seconds * 10_000_000))
    }
}
