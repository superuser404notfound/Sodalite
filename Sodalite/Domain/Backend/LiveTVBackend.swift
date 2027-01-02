import Foundation

protocol LiveTVBackend: LivePlaybackServing {
    func getChannels(userID: String, startIndex: Int, limit: Int,
                     filter: GuideFilter) async throws -> ChannelPage
    func getPrograms(channelIDs: [String], userID: String, start: Date, end: Date) async throws -> [Program]
    /// Programs across the whole line-up in `window`, narrowed to `genres` (names joined by `|`,
    /// any one matches) and to `category`'s program flag when given. Paged internally up to `cap`.
    func getProgramIndex(userID: String, window: GuideProgramWindow, genres: String?,
                         category: GuideFilter.Category?, cap: Int) async throws -> [Program]
    func getGuideInfo() async throws -> GuideRange
    /// A channel is a favourite like any item.
    func setFavorite(userID: String, channelID: String, isFavorite: Bool) async throws
    /// `isInProgress` nil = everything; true/false filters server-side (active-recording detection).
    func getRecordings(userID: String, isInProgress: Bool?) async throws -> [MediaItem]
    func getTimers() async throws -> [RecordingTimer]
    func getSeriesTimers() async throws -> [SeriesRecordingRule]
    func createTimer(programID: String) async throws
    func cancelTimer(timerID: String) async throws
    func createSeriesTimer(programID: String) async throws
    func cancelSeriesTimer(timerID: String) async throws
    func getRecommendedPrograms(userID: String, category: LiveProgramCategory, limit: Int) async throws -> [Program]
    /// The description of one program, for a server whose guide leaves it out. nil where the guide
    /// already carries it.
    func programOverview(programID: String) async throws -> String?
}

extension LiveTVBackend {
    func programOverview(programID: String) async throws -> String? { nil }
}
