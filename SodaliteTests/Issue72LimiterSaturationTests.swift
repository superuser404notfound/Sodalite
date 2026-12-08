import Foundation
import Testing
@testable import Sodalite

/// Sodalite#72, the measurement the issue asks for before a fix is chosen: "how often the limiter
/// is actually saturated at the moment of a tap".
///
/// This is a MODEL, not a field capture. It drives the real `AsyncSemaphore` at the real limit with
/// the concurrency the Home passes are documented to use (`precomputeProviderCounts` at 4,
/// `precomputeGenreCaches` at 4, `loadProviderBackdrops` at 6), with every permit held until the
/// test lets one go, as a Jellyfin round trip would. What it cannot model is how long those passes actually run against a real
/// server, so it answers "how bad is a tap that lands while they are running", not "how often does a
/// tap land there".
@Suite(.serialized, .timeLimit(.minutes(1)))
struct Issue72LimiterSaturationTests {

    private static let limit = 6
    private static let backgroundConcurrency = 4 + 4 + 6

    /// Returns once `count` waiters stand in the limiter's queue, so each test orders its waiters by
    /// the queue itself. The suite runs on the main actor with every other one that does, so a waiter
    /// can take longer than any fixed sleep to reach the line.
    private func waitForQueue(_ limiter: AsyncSemaphore, count: Int) async throws {
        while limiter.queuedCount < count { try await Task.sleep(for: .milliseconds(1)) }
    }

    /// The finding: the tap's wait tracked the HOLD, not the queue depth. Measured on the documented
    /// load, a tap used to wait one whole background request (64 ms behind a 60 ms hold, 3136 ms
    /// behind 3000 ms, see `AsyncSemaphore.signal()`). Pinned here by order, not by the clock: the
    /// passes hold every permit with more queued behind them, the tap arrives, and the first permit
    /// that frees is the tap's. A timed version of this compared the wait with half a hold and failed
    /// whenever the main actor was busy for 30 ms (61 ms behind a 60 ms hold, beside another suite).
    @Test("a tap arriving during the Home passes is served before them")
    func tapGoesAheadOfTheHomePasses() async throws {
        let limiter = AsyncSemaphore(limit: Self.limit)
        for _ in 0..<Self.limit { try await limiter.wait() }

        let order = OrderRecorder()
        let queued = Self.backgroundConcurrency - Self.limit
        var tasks: [Task<Void, Never>] = []
        for i in 0..<queued {
            // `.utility`, because that is what every Home precompute pass runs at
            // (HomeViewModel.swift:448/456/464, +Precompute.swift:45/118).
            tasks.append(Task(priority: .utility) {
                try? await limiter.wait()
                await order.record(i)
                limiter.signal()
            })
            try await waitForQueue(limiter, count: i + 1)
        }
        tasks.append(Task(priority: .userInitiated) {
            try? await limiter.wait()
            await order.record(99)
            limiter.signal()
        })
        try await waitForQueue(limiter, count: queued + 1)

        // One background request answers. The other passes keep their permits, so that one permit
        // walks the queue alone and the order it is handed on in is the order recorded.
        limiter.signal()
        for t in tasks { _ = await t.value }
        for _ in 1..<Self.limit { limiter.signal() }
        let seen = await order.values
        #expect(seen.first == 99, "the tap paid a whole background request: \(seen)")
        #expect(seen == [99] + Array(0..<queued), "background order must stay FIFO among itself")
    }

    /// The structural fact behind the number, and the one a priority lane would change: the queue is
    /// strictly FIFO, so a tap is served only after every request already waiting.
    @Test("the limiter serves strictly in arrival order, whoever is waiting")
    func servesInArrivalOrder() async throws {
        let limiter = AsyncSemaphore(limit: 1)
        try await limiter.wait()                      // hold the only permit

        let order = OrderRecorder()
        var tasks: [Task<Void, Never>] = []
        for i in 0..<5 {
            tasks.append(Task {
                try? await limiter.wait()
                await order.record(i)
                limiter.signal()
            })
            try await waitForQueue(limiter, count: i + 1)
        }
        limiter.signal()
        for t in tasks { _ = await t.value }
        let seen = await order.values
        #expect(seen == [0, 1, 2, 3, 4], "arrival order is what the queue honours today")
    }

    /// The lane itself. Background waiters queue first and an interactive one arrives last; it must
    /// still be served first, because the passes that hold the permits run at `.utility` and the
    /// tap does not. Within one class arrival order still decides, which `servesInArrivalOrder`
    /// above pins.
    @Test("an interactive waiter overtakes background ones already in the queue")
    func interactiveOvertakesBackground() async throws {
        let limiter = AsyncSemaphore(limit: 1)
        try await limiter.wait()                      // hold the only permit

        let order = OrderRecorder()
        var tasks: [Task<Void, Never>] = []
        for i in 0..<3 {
            tasks.append(Task(priority: .utility) {
                try? await limiter.wait()
                await order.record(i)
                limiter.signal()
            })
            try await waitForQueue(limiter, count: i + 1)
        }
        // Arrives last, at a priority a tap actually carries.
        tasks.append(Task(priority: .userInitiated) {
            try? await limiter.wait()
            await order.record(99)
            limiter.signal()
        })
        try await waitForQueue(limiter, count: 4)

        limiter.signal()
        for t in tasks { _ = await t.value }
        let seen = await order.values
        #expect(seen.first == 99, "the tap waited behind .utility work: \(seen)")
        #expect(seen == [99, 0, 1, 2], "background order must stay FIFO among itself")
    }
}

private actor OrderRecorder {
    private(set) var values: [Int] = []
    func record(_ value: Int) { values.append(value) }
}
