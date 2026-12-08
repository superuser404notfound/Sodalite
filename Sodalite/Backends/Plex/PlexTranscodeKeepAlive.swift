import Foundation

/// Keeps a paused transcode alive: `GET /video/:/transcode/universal/ping?session=` every 30 s
/// while the player sits paused on it. The server lets an idle transcoder go after a while it does
/// not document; 30 s is our pick, Plezy pings too.
///
/// Driven by the session's own reports, so the player needs no Plex hook: a paused report starts the
/// pings, a playing report, the stop and the teardown's kill end them. The player reports a pause
/// every 10 s, so `quietLimit` pings without a report in between mean nobody holds the session any
/// more, and the pings end by themselves.
@MainActor
final class PlexTranscodeKeepAlive {
    typealias Sleep = @Sendable (Duration) async throws -> Void

    static let interval: Duration = .seconds(30)
    static let quietLimit = 10

    private let sleep: Sleep
    private var loops: [String: Loop] = [:]

    private struct Loop {
        let token: UUID
        let task: Task<Void, Never>
        var quietPings = 0
    }

    init(sleep: @escaping Sleep = { try await Task.sleep(for: $0) }) {
        self.sleep = sleep
    }

    /// A paused report for `session`. Starts the pings, or tells a running loop the session is
    /// still held.
    func paused(_ session: String, ping: @escaping @MainActor () async -> Void) {
        if loops[session] != nil {
            loops[session]?.quietPings = 0
            return
        }
        let token = UUID()
        let sleep = self.sleep
        let task = Task { [weak self] in
            while true {
                do { try await sleep(Self.interval) } catch { return }
                guard let self, !Task.isCancelled, self.loops[session]?.token == token else { return }
                self.loops[session]?.quietPings += 1
                await ping()
                guard self.loops[session]?.token == token else { return }
                if (self.loops[session]?.quietPings ?? 0) >= Self.quietLimit {
                    self.loops[session] = nil
                    return
                }
            }
        }
        loops[session] = Loop(token: token, task: task)
    }

    /// Playing again, stopped, or torn down.
    func end(_ session: String) {
        loops.removeValue(forKey: session)?.task.cancel()
    }

    func isPinging(_ session: String) -> Bool { loops[session] != nil }
}
