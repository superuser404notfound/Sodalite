import Foundation

/// One report about a playback session, in the app's own terms. The backend turns it into its own
/// request body. Stream indices are not part of it, because no report has ever sent one.
nonisolated struct PlaybackEvent: Sendable, Equatable {
    let itemID: String
    let versionID: String?
    let session: PlaybackSessionHandle?
    let position: Duration
    let isPaused: Bool
    let method: PlayMethod?
    /// The tuner a live session holds, so the server can release it with the stop.
    let liveTuner: LiveTunerHandle?
}

/// A report the server refused because the session is already over on its side.
nonisolated enum PlaybackSessionEnded: Error, Equatable, Sendable {
    /// The session stayed paused longer than the server allows. The player leaves with its own notice.
    case expired
    /// Somebody ended it on the server. The player leaves, with the server's words when it sent any.
    case ended(message: String?)
    /// The server no longer knows the session (it restarted, or let an idle one go). A new session at
    /// the same position picks up.
    case lost
}

/// Where the reports of a session go. Each backend answers with a reporter bound to one account,
/// which is the whole point of handing one around instead of asking the live session when a report
/// is sent (audit LTM-201).
protocol PlaybackReporting: Sendable {
    func reportStart(_ event: PlaybackEvent) async throws
    func reportProgress(_ event: PlaybackEvent) async throws
    func reportStop(_ event: PlaybackEvent) async throws
    /// Kills the transcode a session left running. A lost stop report otherwise keeps the server
    /// encoding into a file that only grows.
    func stopTranscode(_ session: PlaybackSessionHandle) async throws
}

/// One playback session as the server knows it. It holds the item, the version, the handle the
/// server gave out, and how to reach the reporter its reports belong to.
///
/// `reporter` is asked at the moment a report is made, never later, because which account a report
/// lands in is decided then. A path that sends from a task that outlives the screen pins the
/// reporter first (`pinned()`, `pinned(to:)`).
@MainActor
final class PlaybackSession {
    let itemID: String
    let versionID: String?
    let handle: PlaybackSessionHandle?
    private let reporter: @MainActor () -> (any PlaybackReporting)?

    init(itemID: String, versionID: String?, handle: PlaybackSessionHandle?,
         reporter: @escaping @MainActor () -> (any PlaybackReporting)?) {
        self.itemID = itemID
        self.versionID = versionID
        self.handle = handle
        self.reporter = reporter
    }

    /// Whether this session describes the same server session as these values.
    func describes(itemID: String, versionID: String?, handle: PlaybackSessionHandle?) -> Bool {
        self.itemID == itemID && self.versionID == versionID && self.handle == handle
    }

    /// This session with its reporter resolved now. nil when there is none to report to.
    func pinned() -> PlaybackSession? {
        guard let resolved = reporter() else { return nil }
        return pinned(to: resolved)
    }

    /// This session reporting through `reporter`, whatever this one would have asked.
    func pinned(to reporter: any PlaybackReporting) -> PlaybackSession {
        PlaybackSession(itemID: itemID, versionID: versionID, handle: handle, reporter: { reporter })
    }

    func event(at position: Duration, isPaused: Bool = false, method: PlayMethod?,
               liveTuner: LiveTunerHandle? = nil) -> PlaybackEvent {
        PlaybackEvent(itemID: itemID, versionID: versionID, session: handle, position: position,
                      isPaused: isPaused, method: method, liveTuner: liveTuner)
    }

    func start(at position: Duration, method: PlayMethod?) async throws {
        guard let reporter = reporter() else { return }
        try await reporter.reportStart(event(at: position, method: method))
    }

    func progress(at position: Duration, isPaused: Bool, method: PlayMethod?) async throws {
        guard let reporter = reporter() else { return }
        try await reporter.reportProgress(event(at: position, isPaused: isPaused, method: method))
    }

    func stop(at position: Duration, method: PlayMethod?, liveTuner: LiveTunerHandle?) async throws {
        guard let reporter = reporter() else { return }
        try await reporter.reportStop(event(at: position, method: method, liveTuner: liveTuner))
    }

    /// Kills the transcode this session left running, through the same reporter as its stop.
    func stopTranscode() async throws {
        guard let handle, let reporter = reporter() else { return }
        try await reporter.stopTranscode(handle)
    }
}
