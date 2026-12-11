import Foundation

/// Which episode a series page lands on: the one its Play button starts, its ring marks and its
/// episode row opens at.
///
/// Next Up alone answered that wrong whenever the viewer had not watched in order. Jellyfin counts
/// only the highest played episode, so a show started at E4 opened on E1, and a rewatch of a
/// finished show opened on S1E1 because Next Up was empty (TestFlight feedback, 2026-12-11). The
/// episode played last says what the viewer is actually doing.
nonisolated enum SeriesLanding {
    /// A position means the viewer stopped inside the episode, also on a rewatch, where the server
    /// keeps the episode played and writes a position next to it.
    static func isInProgress(_ episode: MediaItem) -> Bool {
        (episode.userState?.position ?? .zero) > .zero
    }

    /// - Parameters:
    ///   - nextUp: the server's own answer.
    ///   - lastPlayed: the episode with the newest play date, nil when nothing was played or the
    ///     server's Next Up already accounts for it.
    ///   - successor: the episode after `lastPlayed` in disc order, asked only when it was finished.
    static func target(
        nextUp: MediaItem?,
        lastPlayed: MediaItem?,
        successor: (MediaItem) async -> MediaItem?
    ) async -> MediaItem? {
        guard let lastPlayed else { return nextUp }
        if isInProgress(lastPlayed) { return lastPlayed }
        // Neither started nor finished: marked unwatched since, which can leave its play date behind.
        guard lastPlayed.userState?.played == true else { return nextUp }
        if let next = await successor(lastPlayed) { return next }
        // The last episode there is: Next Up has nothing better unless the viewer left a gap
        // earlier on, and otherwise the page offers Play Again on the finale.
        return nextUp ?? lastPlayed
    }
}
