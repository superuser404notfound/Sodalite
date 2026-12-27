import Foundation
import Testing
@testable import Sodalite

/// 2.5x and 3x exist only where the engine decodes the picture itself.
@MainActor
struct PlayerSpeedLimitTests {
    @Test("the menu ends at what the path can play", arguments: [(Float(2), Float(2)), (3, 3), (2.7, 2.5), (0.1, 1)])
    func highestSpeed(limit: Float, highest: Float) {
        #expect(PlayerViewModel.speedOptions[PlayerViewModel.highestSpeedIndex(upTo: limit)] == highest)
    }

    @Test("a speed above the limit comes down with the badge, one below it stays")
    func lowersToTheLimit() throws {
        let item = try JSONDecoder().decodeJellyfinItem(from: Data(#"{"Id":"m1","Name":"Film","Type":"Movie"}"#.utf8))
        let vm = PlayerViewModel(
            item: item, startFromBeginning: false, playbackService: RecordingPlaybackService(), userID: "user",
            preferences: PlaybackPreferences(store: UserDefaults(suiteName: "test.speed.\(UUID())")!))
        // No session runs, so the engine answers 2x.
        #expect(vm.offeredSpeeds.last == 2)
        vm.activeSpeedIndex = 7
        // As during a rebuild: 3x stays listed and stays picked.
        #expect(vm.offeredSpeeds.last == 3)
        vm.selectSpeed(index: 7)
        #expect(vm.activeSpeedIndex == 7)
        vm.lowerSpeedToLimit()
        #expect(PlayerViewModel.speedOptions[vm.activeSpeedIndex] == 2)
        vm.activeSpeedIndex = 4
        vm.lowerSpeedToLimit()
        #expect(vm.activeSpeedIndex == 4)
        vm.selectSpeed(index: 7)
        #expect(PlayerViewModel.speedOptions[vm.activeSpeedIndex] == 2)
        vm.selectSpeed(index: 2)
    }

    @Test("a 2 GB device keeps half the source bytes in memory")
    func byteStoreBudget() {
        #expect(PlayerViewModel.sourceByteStoreMemoryBytes(physicalMemory: 2 << 30) == 32 << 20)
        #expect(PlayerViewModel.sourceByteStoreMemoryBytes(physicalMemory: 3 << 30) == nil)
    }
}
