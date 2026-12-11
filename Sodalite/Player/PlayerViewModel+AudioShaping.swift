import Foundation
import AetherEngine

/// One row of the in-player audio menu: a track, one of the three shaping settings
/// (AetherEngine#923) or the audio delay (AetherEngine#464), the settings stepped with left/right
/// like the subtitle timing row. Dialogue boost and night mode change for this title only, speakers
/// and delay for the device.
enum AudioMenuRow: Equatable {
    case track(id: Int)
    case speakers
    case dialogue
    case nightMode
    case delay
}

extension PlayerViewModel {

    /// Row order of the in-player audio menu, read by both transport bars, the iOS panel, the
    /// highlight navigation and the Select commit.
    var audioMenuRows: [AudioMenuRow] {
        var rows = displayAudioTracks.map { AudioMenuRow.track(id: $0.id) }
        if supportsAudioShaping { rows += [.speakers, .dialogue, .nightMode, .delay] }
        return rows
    }

    /// AVPlayer owns the audio of a server transcode (the remote-HLS route), so there is no PCM for
    /// the engine to shape and no timestamps for it to move, and the rows would do nothing.
    var supportsAudioShaping: Bool {
        player.videoRoute != .remoteBypass && !displayAudioTracks.isEmpty
    }

    func audioMenuLabel(for row: AudioMenuRow) -> String {
        switch row {
        case .track(let id):
            return displayAudioTracks.first(where: { $0.id == id }).map(TrackDisplayFormatter.audioDisplayName(for:)) ?? ""
        case .speakers:
            return Self.speakersLabel(preferences.speakerLayout)
        case .dialogue:
            return Self.dialogueLabel(effectiveDialogueBoost, perTitle: titleAudioEntry?.dialogueBoostOverride != nil)
        case .nightMode:
            let settings = effectiveAudioShapingSettings
            let active = settings.nightMode == .scheduled ? settings.nightModeActive(at: Date()) : nil
            return Self.nightModeLabel(settings.nightMode, scheduledActive: active,
                                       perTitle: titleAudioEntry?.nightModeOverride != nil)
        case .delay:
            return Self.delayLabel(preferences.audioDelayMilliseconds)
        }
    }

    /// Every label a setting row can show, so the menu can reserve the widest and keep its width
    /// while a value is stepped.
    static var audioSettingLabelCandidates: [String] {
        SpeakerLayout.allCases.map(speakersLabel)
            + DialogueBoost.allCases.map { dialogueLabel($0, perTitle: true) }
            + NightMode.allCases.flatMap { mode in
                mode == .scheduled ? [true, false].map { nightModeLabel(mode, scheduledActive: $0, perTitle: true) }
                                   : [nightModeLabel(mode, scheduledActive: nil, perTitle: true)]
            }
            + [delayLabel(-AudioDelay.limit)]
    }

    private static func localizedValue(_ key: String) -> String { String(localized: String.LocalizationValue(key)) }

    private static func speakersLabel(_ value: SpeakerLayout) -> String {
        String(format: String(localized: "player.audio.speakers.value", defaultValue: "Speakers: %@"),
               localizedValue(value.titleKey))
    }

    private static func dialogueLabel(_ value: DialogueBoost, perTitle: Bool) -> String {
        String(format: String(localized: "player.audio.dialogue.value", defaultValue: "Dialogue boost: %@"),
               localizedValue(value.titleKey) + perTitleSuffix(perTitle))
    }

    private static func perTitleSuffix(_ perTitle: Bool) -> String {
        perTitle ? " \u{00B7} " + String(localized: "player.audio.perTitle", defaultValue: "this title") : ""
    }

    static func delayLabel(_ milliseconds: Int) -> String {
        String(format: String(localized: "player.audio.delay.value", defaultValue: "Audio delay: %@"),
               AudioDelay.label(milliseconds))
    }

    private static func nightModeLabel(_ value: NightMode, scheduledActive: Bool?, perTitle: Bool) -> String {
        var label = localizedValue(value.titleKey)
        if let scheduledActive {
            label += " (" + String(localized: scheduledActive ? "player.audio.nightMode.activeNow" : "player.audio.nightMode.inactiveNow") + ")"
        }
        label += perTitleSuffix(perTitle)
        return String(format: String(localized: "player.audio.nightMode.value", defaultValue: "Night mode: %@"), label)
    }

    /// While the audio menu is open a setting change only moves its label: the engine rebuild waits
    /// for the menu to close. Rebuilding per step put the session's spinner up, which hides the
    /// transport and with it the still-open menu, so the next Select landed on an invisible row.
    var isAudioMenuOpen: Bool {
        if case .audio = trackDropdown { return true }
        return audioPanelOpen
    }

    /// Called when either audio menu closes.
    func applyAudioShapingAfterMenu() {
        guard !isAudioMenuOpen else { return }
        applyAudioShaping()
        applyAudioDelay()
    }

    /// Left/right on a setting row. Clamped at both ends, the way the subtitle timing row is.
    func stepAudioSetting(_ row: AudioMenuRow, by steps: Int) {
        func stepped<T: CaseIterable & Equatable>(_ value: T) -> T where T.AllCases == [T] {
            let all = T.allCases
            let index = all.firstIndex(of: value) ?? 0
            return all[max(0, min(all.count - 1, index + steps))]
        }
        switch row {
        case .track: return
        case .speakers: preferences.speakerLayout = stepped(preferences.speakerLayout)
        case .dialogue: setTitleDialogueBoost(stepped(effectiveDialogueBoost))
        case .nightMode: setTitleNightMode(stepped(effectiveAudioShapingSettings.nightMode))
        case .delay:
            preferences.audioDelayMilliseconds = AudioDelay.stepped(preferences.audioDelayMilliseconds, by: steps)
            applyAudioDelay()
            return
        }
        applyAudioShaping()
    }

    /// Select on a setting row: the next value, wrapping, so a remote without left/right in the menu
    /// (and a tap on iOS) still reaches every value. The delay has 41 values, so there Select resets
    /// it to 0, the way it resets the subtitle timing.
    func cycleAudioSetting(_ row: AudioMenuRow) {
        func next<T: CaseIterable & Equatable>(_ value: T) -> T where T.AllCases == [T] {
            let all = T.allCases
            return all[((all.firstIndex(of: value) ?? 0) + 1) % all.count]
        }
        switch row {
        case .track: return
        case .speakers: preferences.speakerLayout = next(preferences.speakerLayout)
        case .dialogue: setTitleDialogueBoost(next(effectiveDialogueBoost))
        case .nightMode: setTitleNightMode(next(effectiveAudioShapingSettings.nightMode))
        case .delay:
            preferences.audioDelayMilliseconds = 0
            applyAudioDelay()
            return
        }
        applyAudioShaping()
    }

    /// Hands the engine what the settings resolve to now. A no-op when that is already in force, so
    /// the schedule check can call it on every tick: only a real change costs the engine a rebuild.
    /// Deferred while the audio menu is open, see `isAudioMenuOpen`.
    func applyAudioShaping(at date: Date = Date()) {
        guard !isTearingDown, !isAudioMenuOpen else { return }
        let next = effectiveAudioShaping(at: date).clamped
        guard next != player.audioShaping else { return }
        LogTap.shared.note("[Audio] shaping \(next.summary) (was \(player.audioShaping.summary))")
        player.setAudioShaping(next)
    }

    // MARK: - Per title

    /// Dialogue boost and night mode set in the player belong to the title, not the device: a film
    /// that sounds wrong with night mode should not turn it off for everything else. Per series like
    /// the audio pick, and not behind `rememberTrackSelections`, since the viewer set it on purpose.
    /// Live has no title to keep it for, so there the rows still write the device setting.
    var audioShapingKey: String? {
        guard trackMemory != nil, !isLiveSession else { return nil }
        return TrackSelectionMemory.scopeKey(userID: userID, itemID: item.id, seriesID: item.seriesId)
    }

    var titleAudioEntry: TrackMemoryEntry? {
        audioShapingKey.flatMap { trackMemory?.entry(for: $0) }
    }

    var effectiveDialogueBoost: DialogueBoost {
        titleAudioEntry?.dialogueBoostOverride ?? preferences.dialogueBoost
    }

    /// The device's shaping with this title's dialogue boost and night mode laid over it.
    var effectiveAudioShapingSettings: AudioShapingSettings {
        var settings = preferences.device.audioShapingSettings
        settings.dialogue = effectiveDialogueBoost
        settings.nightMode = titleAudioEntry?.nightModeOverride ?? settings.nightMode
        return settings
    }

    func effectiveAudioShaping(at date: Date = Date()) -> AudioShaping {
        effectiveAudioShapingSettings.shaping(at: date)
    }

    /// Stepping back onto the device value drops the override, so a later change in Settings
    /// reaches this title again.
    func setTitleDialogueBoost(_ value: DialogueBoost) {
        guard let key = audioShapingKey else { preferences.dialogueBoost = value; return }
        trackMemory?.recordDialogueBoost(value == preferences.dialogueBoost ? nil : value, for: key)
    }

    func setTitleNightMode(_ value: NightMode) {
        guard let key = audioShapingKey else { preferences.nightMode = value; return }
        trackMemory?.recordNightMode(value == preferences.nightMode ? nil : value, for: key)
    }

    /// The device's audio delay, handed to the engine when it differs from the session's. On the
    /// loopback route a change replaces the player item (about 0.3 s of held picture), so it waits for
    /// the audio menu to close like the shaping does. Run after `applyAudioShaping`: a shaping change
    /// starts its rebuild first, and the engine delivers a delay set during a rebuild with that load.
    func applyAudioDelay() {
        guard !isTearingDown, !isAudioMenuOpen else { return }
        let next = preferences.audioDelaySeconds
        guard next != player.audioDelaySeconds else { return }
        LogTap.shared.note("[Audio] delay \(AudioDelay.label(preferences.audioDelayMilliseconds)) "
                           + "(was \(Int((player.audioDelaySeconds * 1000).rounded())) ms)")
        player.setAudioDelay(next)
    }
}

#if !os(macOS)
extension PlayerViewModel {
    /// The audio menu as dropdown rows, shared by the VOD and the live transport bar. The setting rows
    /// are pinned under the track list, the first behind a separator.
    func audioDropdownItems(highlighted: Int) -> [DropdownItem] {
        let widest = Self.audioSettingLabelCandidates
        return audioMenuRows.enumerated().map { index, row in
            let isHighlighted = index == highlighted
            switch row {
            case .track(let id):
                return DropdownItem(title: audioMenuLabel(for: row), isActive: id == activeAudioIndex,
                                    isHighlighted: isHighlighted)
            case .speakers, .dialogue, .nightMode, .delay:
                return DropdownItem(title: audioMenuLabel(for: row), isActive: false,
                                    isHighlighted: isHighlighted,
                                    hint: "\u{2039} \u{203A}",
                                    isPinnedFooter: true,
                                    separatorAbove: row == .speakers,
                                    widthCandidates: widest)
            }
        }
    }
}
#endif
