import Foundation
import Testing
@testable import Sodalite

/// Remove Show History on Home: a request cancelled under it raises no alert.
@MainActor
struct HomeHistoryRemovalTests {
    @Test func cancelledLoadShowsNoError() {
        #expect(HomeView.historyRemovalMessage(for: CancellationError()) == nil)
        #expect(HomeView.historyRemovalMessage(for: URLError(.cancelled)) == nil)
        #expect(HomeView.historyRemovalMessage(for: URLError(.timedOut)) != nil)
    }
}
