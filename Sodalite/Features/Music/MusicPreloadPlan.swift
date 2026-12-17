import Foundation
import Combine
import AetherEngine

/// Which queue entry the engine gets handed next (AetherEngine#1288). The queue has no repeat mode,
/// so it is always the following entry, and nothing past the last one.
enum MusicPreloadPlan {
    /// The queue index to preload after `current`, or nil at the end of the queue or when the
    /// stream-preload switch is off for that entry's server (Sodalite#277).
    static func nextIndex(current: Int, queueCount: Int, preloadsAllowed: (Int) -> Bool) -> Int? {
        let next = current + 1
        guard current >= 0, next < queueCount, preloadsAllowed(next) else { return nil }
        return next
    }
}

/// The engine calls the coordinator makes for a gapless handover, behind a protocol so tests can
/// spy on them and send the advance themselves.
@MainActor
protocol MusicPreloading: AnyObject {
    @discardableResult func preloadNext(_ item: PreloadItem) -> Bool
    @discardableResult func cancelPreloadedNext() -> Bool
    var didAdvanceToPreloaded: AnyPublisher<String, Never> { get }
    var didFailAdvanceToPreloaded: AnyPublisher<String, Never> { get }
}

extension AetherEngine: MusicPreloading {}
