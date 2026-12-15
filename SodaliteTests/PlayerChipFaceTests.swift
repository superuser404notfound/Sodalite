import Testing
import Foundation
import AetherEngine
@testable import Sodalite

/// Sodalite#279: every surface (tvOS chips, touch VoiceOver, Mac tooltips) reads a control's words
/// from `PlayerChipFace`, so the "Subject: value" form and the accent rule are pinned here once.
@MainActor
struct PlayerChipFaceTests {

    /// The test host runs in whatever language the simulator has, so the expectations go through
    /// the same catalog keys rather than hard-coding the English words.
    private func chip(_ key: String.LocalizationValue, _ value: String) -> String {
        String(format: String(localized: key), value)
    }

    @Test("a control with a value reads Subject: value")
    func subjectValue() {
        #expect(PlayerChipFace.audio(trackName: "English").label == chip("player.chip.audio", "English"))
        #expect(PlayerChipFace.subtitles(trackName: "English").label == chip("player.chip.subtitles", "English"))
        #expect(PlayerChipFace.quality(.mbps10).label
                == chip("player.chip.quality", StreamingQuality.mbps10.shortLabel))
        #expect(PlayerChipFace.speed(1.5).label == chip("player.chip.speed", PlayerChipFace.speedValue(1.5)))
        #expect(PlayerChipFace.chapter(index: 2, count: 12).label == chip("player.chip.chapter", "3 / 12"))
        #expect(PlayerChipFace.episode(token: "S1, E5").label == chip("player.chip.episode", "S1, E5"))
        #expect(PlayerChipFace.upscaling(.off).label == String(localized: "player.chip.upscaling.off"))
    }

    /// Subtitles Off gets its own key: the menu row's bare "Off" says nothing on a chip.
    @Test("Off names its subject")
    func subtitlesOff() {
        let label = PlayerChipFace.subtitles(trackName: nil).label
        #expect(label == String(localized: "player.chip.subtitles.off"))
        #expect(label != String(localized: "player.subtitles.off"))
    }

    @Test("no value falls back to the control's name")
    func nameOnly() {
        #expect(PlayerChipFace.audio(trackName: nil).label == String(localized: "player.audio"))
        #expect(PlayerChipFace.chapter(index: nil, count: 0).label == String(localized: "player.chapters"))
        #expect(PlayerChipFace.episode(token: "").label == String(localized: "player.episodes"))
        #expect(PlayerChipFace.stats(isOpen: false).label == String(localized: "player.stats"))
    }

    /// Chips carry words only on focus, so a state off the usual one has to show in the glyph.
    @Test("the accent marks a switch that is on and a picker away from its usual state")
    func noted() {
        #expect(PlayerChipFace.subtitles(trackName: "English").isNoted)
        #expect(!PlayerChipFace.subtitles(trackName: nil).isNoted)
        #expect(PlayerChipFace.quality(.mbps10).isNoted)
        #expect(!PlayerChipFace.quality(.original).isNoted)
        #expect(PlayerChipFace.speed(1.25).isNoted)
        #expect(!PlayerChipFace.speed(1).isNoted)
        #expect(PlayerChipFace.upscaling(.on).isNoted)
        #expect(!PlayerChipFace.upscaling(.off).isNoted)
        #expect(!PlayerChipFace.upscaling(nil).isNoted)
        #expect(PlayerChipFace.stats(isOpen: true).isNoted)
        #expect(!PlayerChipFace.audio(trackName: "English").isNoted)
        #expect(!PlayerChipFace.picture(.fill).isNoted)
    }

    @Test("the speed value follows the locale's decimal mark")
    func speedValue() {
        let expected = "\(Float(1.5).formatted(.number.precision(.fractionLength(0...2))))×"
        #expect(PlayerChipFace.speedValue(1.5) == expected)
        #expect(PlayerChipFace.speedValue(1) == "1×")
        #expect(PlayerChipFace.speedValue(index: -3) == PlayerChipFace.speedValue(PlayerViewModel.speedOptions[0]))
    }

    @Test("picture and upscaling swap their glyph with the state")
    func icons() {
        #expect(PlayerChipFace.picture(.original).icon == PlayerControl.picture.symbol)
        #expect(PlayerChipFace.picture(.fill).icon != PlayerChipFace.picture(.original).icon)
        #expect(PlayerChipFace.upscaling(.off).icon == PlayerControl.upscaling.symbol)
        #expect(PlayerChipFace.upscaling(.on).icon != PlayerChipFace.upscaling(.off).icon)
    }

    // MARK: - The shared subtitle menu

    private func stream(_ index: Int, codec: String = "subrip") -> MediaTrack {
        MediaTrack(index: index, kind: .subtitle, codec: codec, language: "en",
                   displayTitle: nil, title: nil, isDefault: nil, isForced: nil,
                   isExternal: false, height: nil, width: nil, channels: nil,
                   dynamicRange: nil, averageFrameRate: nil,
                   realFrameRate: nil, profile: nil, bitRate: nil, dvProfile: nil)
    }

    private func makeViewModel() throws -> PlayerViewModel {
        let item = try JSONDecoder().decodeJellyfinItem(
            from: Data(#"{"Id":"chip-1","Name":"Movie","Type":"Movie","RunTimeTicks":36000000000}"#.utf8))
        return PlayerViewModel(
            item: item, startFromBeginning: false, playbackService: RecordingPlaybackService(), userID: "u",
            preferences: PlaybackPreferences(store: UserDefaults(suiteName: "test.chip.\(UUID().uuidString)")!))
    }

    /// The touch picker hid Secondary with nothing to pick and tvOS showed it anyway; the shared
    /// layout now follows the touch picker everywhere.
    @Test("Secondary shows only with a second text track to pick")
    func secondaryNeedsACandidate() throws {
        let vm = try makeViewModel()
        defer { vm.stopPlayback() }
        vm.subtitleStreams = [stream(3)]
        vm.activeSubtitleIndex = 3
        #expect(!vm.subtitleMenuRows.contains(.secondaryHeader), "the only text track is the primary")

        vm.subtitleStreams = [stream(3), stream(4, codec: "hdmv_pgs_subtitle")]
        #expect(!vm.subtitleMenuRows.contains(.secondaryHeader), "a bitmap track cannot be the secondary")

        vm.subtitleStreams = [stream(3), stream(4)]
        #expect(vm.subtitleMenuRows.contains(.secondaryHeader))
    }

    /// The remote's highlight is a row index, so a Secondary row appearing or vanishing above it
    /// under an open menu would make Select act on the neighbouring row (#279 review).
    @Test("an open subtitle menu keeps its rows when the active track changes under it")
    func openMenuKeepsItsRows() throws {
        let vm = try makeViewModel()
        defer { vm.stopPlayback() }
        vm.subtitleStreams = [stream(3)]
        vm.openSubtitleDropdown()
        let opened = vm.subtitleMenuRows
        #expect(opened.first == .secondaryHeader, "Off leaves the only text track free as a secondary")
        #expect(vm.trackDropdown == .subtitle(highlighted: 1), "opens on Off")

        vm.activeSubtitleIndex = 3   // a launch pick lands while the menu is open
        #expect(vm.subtitleMenuRows.prefix(3) == opened.prefix(3))

        vm.trackDropdown = .none
        #expect(!vm.subtitleMenuRows.contains(.secondaryHeader), "closed, the menu follows the track again")
    }

    @Test("the chip face reads the view model's own state")
    func chipFaceFromViewModel() throws {
        let vm = try makeViewModel()
        defer { vm.stopPlayback() }
        vm.subtitleStreams = [stream(3)]
        #expect(vm.chipFace(for: .subtitles)?.label == String(localized: "player.chip.subtitles.off"))
        vm.activeSubtitleIndex = 3
        #expect(vm.chipFace(for: .subtitles)?.isNoted == true)
        // An index with no stream behind it is Off, never a track.
        vm.activeSubtitleIndex = 9
        #expect(vm.chipFace(for: .subtitles)?.label == String(localized: "player.chip.subtitles.off"))
        #expect(vm.chipFace(for: .airPlay) == nil)
    }
}
