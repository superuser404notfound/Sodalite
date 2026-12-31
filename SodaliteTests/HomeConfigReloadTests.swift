import Testing
import Foundation
@testable import Sodalite

/// Home used to latch a config change into `needsReload` and consume it in `onAppear`. That works
/// when Settings is a tab (tvOS: leaving it re-appears Home), but on iOS Settings is a sheet over the
/// TabView, and a sheet dismiss fires no `onAppear` on the view underneath (measured on iOS 26), so
/// the flag stayed pending until the app was relaunched. Reloading is now scheduled directly and
/// coalesced, because Home Customize posts one notification per toggle.
@MainActor
struct HomeConfigReloadTests {
    final class MockLibraryService: LibraryBackend, @unchecked Sendable {
        /// loadContent() always starts with getLibraries, so this counts reloads.
        var getLibrariesCalls = 0
        /// Held inside getLibraries, so a test can reschedule while a load is running.
        var librariesDelay: Duration = .zero

        /// Decoded on the MainActor by the test and handed over, because the model's Decodable
        /// conformance is actor-isolated and these protocol methods are not. nil makes getItems throw.
        var itemsResponse: Page<MediaItem>?

        struct Unused: Error {}

        /// Throws so loadContent skips reconciliation and leaves the test's rowConfigs alone.
        func getLibraries(userID: String) async throws -> [MediaLibrary] {
            getLibrariesCalls += 1
            if librariesDelay > .zero { try? await Task.sleep(for: librariesDelay) }
            throw Unused()
        }

        func getItems(userID: String, query: MediaQuery) async throws -> Page<MediaItem> {
            guard let itemsResponse else { throw Unused() }
            return itemsResponse
        }
        func getResumeItems(userID: String, mediaType: String, limit: Int) async throws -> Page<MediaItem> {
            throw Unused()
        }
        func getNextUp(userID: String, seriesID: String?, limit: Int, rewatching: Bool) async throws -> Page<MediaItem> {
            throw Unused()
        }
        func getLatestMedia(userID: String, parentID: String?, kinds: [MediaKind]?, limit: Int) async throws -> [MediaItem] {
            []
        }
        func getGenres(userID: String) async throws -> [NamedItem] { [] }
    }

    private func makeViewModel(service: MockLibraryService) -> HomeViewModel {
        let vm = HomeViewModel(
            libraryService: service,
            imageService: ArtworkService(baseURLProvider: { nil }),
            userID: "u1",
            serverID: "s1"
        )
        // Keep the coalescing window short so these tests stay fast.
        vm.configReloadDebounce = .milliseconds(30)
        return vm
    }

    /// Long enough for the debounce window plus the (service-stubbed) load to finish.
    private func waitForReload() async {
        try? await Task.sleep(for: .milliseconds(400))
    }

    @Test func configChangeTriggersAReloadWithoutAnyOnAppear() async {
        let service = MockLibraryService()
        let vm = makeViewModel(service: service)

        vm.scheduleConfigReload()
        await waitForReload()

        #expect(service.getLibrariesCalls == 1)
    }

    /// Home Customize posts one notification per toggle; flipping several rows must not fan out one
    /// full home reload per toggle.
    @Test func burstOfConfigChangesCoalescesIntoOneReload() async {
        let service = MockLibraryService()
        let vm = makeViewModel(service: service)

        for _ in 0..<5 {
            vm.scheduleConfigReload()
        }
        await waitForReload()

        #expect(service.getLibrariesCalls == 1)
    }

    /// A change arriving after the previous reload already ran must schedule a fresh one, not be
    /// swallowed as a duplicate.
    @Test func laterConfigChangeSchedulesAnotherReload() async {
        let service = MockLibraryService()
        let vm = makeViewModel(service: service)

        vm.scheduleConfigReload()
        await waitForReload()
        vm.scheduleConfigReload()
        await waitForReload()

        #expect(service.getLibrariesCalls == 2)
    }

    /// BRW-207: the offline progress sync posts one notification per item; Home must answer a burst
    /// with one load.
    @Test func burstOfProgressNotificationsCoalescesIntoOneReload() async {
        let service = MockLibraryService()
        let vm = makeViewModel(service: service)

        for index in 0..<5 {
            vm.scheduleReload(applying: PlaybackStop(itemID: "item-\(index)", position: Duration(jellyfinTicks: Int64(index))))
        }
        await waitForReload()

        #expect(service.getLibrariesCalls == 1)
    }

    /// R-BROWSE-7: the positions handed to scheduleReload are on screen after the load (issue #24).
    @Test func positionsAreReappliedAfterTheDebouncedReload() async throws {
        let service = MockLibraryService()
        let vm = try await viewModelShowingOneFavoriteEpisode(service: service)
        vm.scheduleReload(applying: PlaybackStop(itemID: "e1", position: Duration(jellyfinTicks: 12_345)))
        await waitForReload()
        let item = try #require(vm.rows.first { $0.type == .favoriteEpisodes }?.items.first)
        #expect(item.userState?.position.jellyfinTicks == 12_345)
    }

    /// R-BROWSE-3: a request that lands while a scheduled load runs waits for it instead of cancelling it.
    @Test func aReloadAskedDuringARunningLoadFollowsIt() async {
        let service = MockLibraryService()
        service.librariesDelay = .milliseconds(300)
        let vm = makeViewModel(service: service)
        vm.scheduleReload()
        try? await Task.sleep(for: .milliseconds(150))
        #expect(service.getLibrariesCalls == 1)
        vm.scheduleReload()
        try? await Task.sleep(for: .milliseconds(1200))
        #expect(service.getLibrariesCalls == 2)
    }

    /// R-BROWSE-3: Home hidden when the debounce fires means no load, only a dirty mark.
    @Test func aHiddenHomeDoesNotReloadWhenTheDebounceFires() async {
        let service = MockLibraryService()
        let vm = makeViewModel(service: service)
        vm.isHidden = true
        vm.scheduleReload()
        await waitForReload()
        #expect(service.getLibrariesCalls == 0)
    }

    /// FR-BRW-4: a position queued for a skipped reload gives way to a newer one for the same item.
    @Test func aSkippedReloadKeepsTheNewestPositionPerItem() async {
        let vm = makeViewModel(service: MockLibraryService())
        vm.isHidden = true
        vm.scheduleReload(applying: PlaybackStop(itemID: "a", position: Duration(jellyfinTicks: 100)))
        await waitForReload()
        #expect(vm.pendingPositions["a"]?.position == Duration(jellyfinTicks: 100))
        vm.applyPlaybackPosition(itemID: "a", position: Duration(jellyfinTicks: 400))
        #expect(vm.pendingPositions["a"]?.position == Duration(jellyfinTicks: 400))
    }

    private func decodeResponse(_ json: String) throws -> Page<MediaItem> {
        try JSONDecoder().decodeJellyfinItemsResponse(from: Data(json.utf8))
    }

    private func viewModelShowingOneFavoriteEpisode(
        service: MockLibraryService
    ) async throws -> HomeViewModel {
        service.itemsResponse = try decodeResponse(
            #"{"Items":[{"Id":"e1","Name":"E1","Type":"Episode"}],"TotalRecordCount":1}"#)
        let vm = makeViewModel(service: service)
        vm.rowConfigs = [HomeRowConfig(type: .favoriteEpisodes, isEnabled: true, sortOrder: 0)]
        await vm.loadContent()
        #expect(vm.rows.contains { $0.type == .favoriteEpisodes })
        return vm
    }

    /// Unfavoriting the last episode: the server correctly returns zero items (verified on device),
    /// but the row kept its previous items because a successful-but-empty result hit the same
    /// `case .empty: break` as a failed fetch, so the stale card stayed until the app was relaunched.
    @Test func rowThatBecameEmptyIsRemoved() async throws {
        let service = MockLibraryService()
        let vm = try await viewModelShowingOneFavoriteEpisode(service: service)

        service.itemsResponse = try decodeResponse(#"{"Items":[],"TotalRecordCount":0}"#)
        await vm.loadContent()

        #expect(!vm.rows.contains { $0.type == .favoriteEpisodes })
    }

    /// The other half of the contract: a failed refresh must NOT wipe on-screen rows, so a transient
    /// CDN hiccup doesn't blank Home. This is why "empty" and "failed" have to stay distinguishable.
    @Test func rowSurvivesAFailedRefresh() async throws {
        let service = MockLibraryService()
        let vm = try await viewModelShowingOneFavoriteEpisode(service: service)

        service.itemsResponse = nil
        await vm.loadContent()

        #expect(vm.rows.contains { $0.type == .favoriteEpisodes })
        #expect(vm.rows.first { $0.type == .favoriteEpisodes }?.items.count == 1)
    }
}
