import SwiftUI
import Observation

@Observable
@MainActor
final class RecordingsViewModel {
    private(set) var recordings: [MediaItem] = []
    private(set) var timers: [RecordingTimer] = []
    private(set) var seriesTimers: [SeriesRecordingRule] = []
    /// Ids the server reports currently being written (IsInProgress=true). Drives the "Läuft" badge;
    /// item fields can't (BaseItemDto.Status stays empty on recording items).
    private(set) var inProgressIDs: Set<String> = []
    private(set) var isLoading = false
    @ObservationIgnored private var isFetching = false
    var errorMessage: String?

    func isInProgress(_ item: MediaItem) -> Bool {
        inProgressIDs.contains(item.id)
    }

    private let liveTvService: LiveTVBackend
    private let itemService: ItemsBackend
    private let userID: String

    init(liveTvService: LiveTVBackend,
         itemService: ItemsBackend,
         userID: String) {
        self.liveTvService = liveTvService
        self.itemService = itemService
        self.userID = userID
    }

    /// Fetch all three sections concurrently; errors degrade per section (empty timers == failed by
    /// design; only a recordings failure surfaces the alert).
    ///
    /// `quietly` is the page refreshing itself: a failed read then keeps what is shown, without an alert.
    func load(quietly: Bool = false) async {
        guard !isFetching else { return }
        isFetching = true
        // Quietly the empty lists keep their sentence instead of blinking.
        isLoading = !quietly
        // Owned by the model, not by the view's task: leaving the segment mid-load cancelled the
        // requests, and the cancellation was stored as "Something went wrong" for the next visit
        // (audit LTM-204, same fix as the Overview and the guide in e9fe0a11).
        await Task { await performLoad(quietly: quietly) }.value
        isLoading = false
        isFetching = false
    }

    private func performLoad(quietly: Bool) async {
        async let recs = liveTvService.getRecordings(userID: userID, isInProgress: nil)
        // Active recordings via the IsInProgress filter, as jellyfin-web builds its "Active Recordings" row.
        async let active = liveTvService.getRecordings(userID: userID, isInProgress: true)
        async let tims = liveTvService.getTimers()
        async let series = liveTvService.getSeriesTimers()
        do { recordings = try await recs } catch { if !quietly { errorMessage = ErrorText.user(for: error) } }
        if let active = try? await active { inProgressIDs = Set(active.map(\.id)) } else if !quietly { inProgressIDs = [] }
        // Server returns cancelled series-spawned entries; drop them so only actionable timers appear
        // (mirrors EPGGuideViewModel.reconcileTimers).
        if let tims = try? await tims {
            timers = tims.filter { $0.status != .cancelled }
                .sorted { ($0.startDate ?? .distantFuture) < ($1.startDate ?? .distantFuture) }
        } else if !quietly { timers = [] }
        if let series = try? await series { seriesTimers = series } else if !quietly { seriesTimers = [] }
    }

    func deleteRecording(_ item: MediaItem) async {
        do {
            try await itemService.deleteItem(itemID: item.id)
            recordings.removeAll { $0.id == item.id }
        } catch { errorMessage = ErrorText.user(for: error) }
    }

    func cancelTimer(_ timer: RecordingTimer) async {
        do {
            try await liveTvService.cancelTimer(timerID: timer.id)
            timers.removeAll { $0.id == timer.id }
        } catch { errorMessage = ErrorText.user(for: error) }
    }

    func cancelSeriesTimer(_ timer: SeriesRecordingRule) async {
        do {
            try await liveTvService.cancelSeriesTimer(timerID: timer.id)
            seriesTimers.removeAll { $0.id == timer.id }
            // Spawned episode timers die with the rule.
            timers.removeAll { $0.seriesTimerId == timer.id }
        } catch { errorMessage = ErrorText.user(for: error) }
    }
}
