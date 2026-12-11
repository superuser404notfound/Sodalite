import Testing
import Foundation
import AetherEngine
@testable import Sodalite

/// Dialogue Boost and Night Mode picked in the player belong to the title (per series for an
/// episode), the Settings values stay the default for everything else.
@MainActor
struct TitleAudioShapingTests {

    private func episode(_ id: String, series: String?) throws -> MediaItem {
        let seriesField = series.map { #","SeriesId":"\#($0)""# } ?? ""
        return try JSONDecoder().decodeJellyfinItem(
            from: Data(#"{"Id":"\#(id)","Name":"\#(id)","Type":"Episode"\#(seriesField),"RunTimeTicks":36000000000}"#.utf8))
    }

    private func makeViewModel(item: MediaItem, preferences: PlaybackPreferences,
                               memory: TrackSelectionMemory?) -> PlayerViewModel {
        PlayerViewModel(item: item, startFromBeginning: false,
                        playbackService: RecordingPlaybackService(), userID: "user",
                        preferences: preferences, trackMemory: memory)
    }

    private func fixtures(_ name: String) -> (PlaybackPreferences, TrackSelectionMemory) {
        (PlaybackPreferences(store: UserDefaults(suiteName: "test.titleaudio.prefs.\(name).\(UUID())")!),
         TrackSelectionMemory(store: UserDefaults(suiteName: "test.titleaudio.memory.\(name).\(UUID())")!))
    }

    @Test("turning night mode off in the player leaves the device setting and other titles alone")
    func nightModeOffStaysWithTheTitle() throws {
        let (preferences, memory) = fixtures(#function)
        preferences.nightMode = .on
        let film = makeViewModel(item: try episode("film", series: nil), preferences: preferences, memory: memory)

        film.setTitleNightMode(.off)

        #expect(preferences.nightMode == .on)
        #expect(film.effectiveAudioShapingSettings.nightMode == .off)
        #expect(film.effectiveAudioShaping().compressor == nil)

        let other = makeViewModel(item: try episode("other", series: nil), preferences: preferences, memory: memory)
        #expect(other.effectiveAudioShapingSettings.nightMode == .on)
        #expect(other.effectiveAudioShaping().compressor != nil)
    }

    @Test("an episode's pick carries to the rest of its series")
    func seriesSharesTheOverride() throws {
        let (preferences, memory) = fixtures(#function)
        let first = makeViewModel(item: try episode("e1", series: "show"), preferences: preferences, memory: memory)
        first.setTitleDialogueBoost(.high)

        let next = makeViewModel(item: try episode("e2", series: "show"), preferences: preferences, memory: memory)
        #expect(next.effectiveDialogueBoost == .high)
        #expect(preferences.dialogueBoost == .off)
    }

    @Test("stepping back onto the Settings value ends the exception")
    func matchingTheDeviceClears() throws {
        let (preferences, memory) = fixtures(#function)
        let vm = makeViewModel(item: try episode("film", series: nil), preferences: preferences, memory: memory)
        vm.setTitleDialogueBoost(.medium)
        vm.setTitleDialogueBoost(.off)
        #expect(vm.titleAudioEntry?.dialogueBoostOverride == nil)

        // A later change in Settings reaches the title again.
        preferences.dialogueBoost = .low
        #expect(vm.effectiveDialogueBoost == .low)
    }

    @Test("without a title memory the player still writes the device setting")
    func noMemoryWritesTheDevice() throws {
        let (preferences, _) = fixtures(#function)
        let vm = makeViewModel(item: try episode("film", series: nil), preferences: preferences, memory: nil)
        vm.setTitleNightMode(.on)
        #expect(preferences.nightMode == .on)
    }

    // MARK: - Storage

    @Test("a cleared override is stored as a marker, one never set stays absent")
    func clearedIsDistinguishable() {
        let memory = TrackSelectionMemory(store: UserDefaults(suiteName: "test.titleaudio.clear.\(UUID())")!)
        memory.recordNightMode(.off, for: "k", now: Date(timeIntervalSince1970: 10))
        memory.recordNightMode(nil, for: "k", now: Date(timeIntervalSince1970: 20))
        #expect(memory.entry(for: "k")?.nightMode == TrackSelectionMemory.followsDevice)
        #expect(memory.entry(for: "k")?.nightModeOverride == nil)

        memory.recordDialogueBoost(nil, for: "never", now: Date(timeIntervalSince1970: 30))
        #expect(memory.entry(for: "never")?.dialogueBoost == nil)
    }

    @Test("an entry without the fields encodes exactly as before")
    func absentFieldsStayOutOfTheJSON() throws {
        let entry = TrackMemoryEntry(subtitle: .off, audio: nil, updatedAt: Date(timeIntervalSince1970: 0))
        let json = String(decoding: try JSONEncoder().encode(entry), as: UTF8.self)
        #expect(!json.contains("dialogueBoost"))
        #expect(!json.contains("nightMode"))
    }

    @Test("a value a newer build adds reads as no override instead of failing the memory")
    func unknownValueReadsAsNone() throws {
        let json = #"{"updatedAt":0,"nightMode":"sunrise","dialogueBoost":"max"}"#
        let entry = try JSONDecoder().decode(TrackMemoryEntry.self, from: Data(json.utf8))
        #expect(entry.nightModeOverride == nil)
        #expect(entry.dialogueBoostOverride == nil)
    }

    @Test("a newer entry from an older build keeps the title's audio settings")
    func cloudMergeKeepsOverrides() throws {
        let old = TrackMemoryEntry(subtitle: nil, audio: nil, updatedAt: Date(timeIntervalSince1970: 3),
                                   dialogueBoost: "high", nightMode: "off")
        let newer = try JSONDecoder().decode(
            TrackMemoryEntry.self, from: Data(#"{"subtitle":{"off":{}},"updatedAt":800000000}"#.utf8))
        let local = TrackMemoryPayload(updatedAt: .distantPast, entries: ["k": old])
        let cloud = TrackMemoryPayload(updatedAt: .distantPast, entries: ["k": newer])
        for merged in [CloudSyncMerge.unionTrackMemory(local: local, cloud: cloud),
                       CloudSyncMerge.unionTrackMemory(local: cloud, cloud: local)] {
            #expect(merged.entries["k"]?.dialogueBoostOverride == .high)
            #expect(merged.entries["k"]?.nightModeOverride == NightMode.off)
            #expect(merged.entries["k"]?.subtitle == .off)
        }
    }
}
