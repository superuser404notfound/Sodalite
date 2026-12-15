import Foundation
import AetherEngine

/// What one transport control says and shows, built in one place for every surface (Sodalite#279):
/// the tvOS chip's focus label (VOD and live), the iPhone/iPad VoiceOver label and the Mac tooltip.
/// The surfaces used to spell each control on their own, which is how Stats ended up with two names
/// and the Mac wrote "1,5×" where tvOS wrote "1.5×".
///
/// The label reads "Subject: value", the convention the menus under the chips already follow
/// ("Secondary: %@", "Timing: %@"). A control with no value (Restart, PiP) is just its name.
struct PlayerChipFace: Equatable, Sendable {
    let label: String
    let icon: String
    /// The control sits away from its usual state: a subtitle track on, a capped quality, a speed
    /// off 1x, Upscaling turned off, the Stats panel open. Chips show words only on focus, so this
    /// is what keeps such a state visible: the glyph is drawn in the accent.
    var isNoted: Bool = false

    // MARK: Controls with a value

    static func audio(trackName: String?) -> PlayerChipFace {
        PlayerChipFace(
            label: trackName.map {
                String(format: String(localized: "player.chip.audio", defaultValue: "Audio: %@"), $0)
            } ?? String(localized: "player.audio", defaultValue: "Audio"),
            icon: PlayerControl.audio.symbol)
    }

    static func subtitles(trackName: String?) -> PlayerChipFace {
        PlayerChipFace(
            label: trackName.map {
                String(format: String(localized: "player.chip.subtitles", defaultValue: "Subtitles: %@"), $0)
            } ?? String(localized: "player.chip.subtitles.off", defaultValue: "Subtitles: Off"),
            icon: PlayerControl.subtitles.symbol,
            isNoted: trackName != nil)
    }

    static func quality(_ quality: StreamingQuality) -> PlayerChipFace {
        PlayerChipFace(
            label: String(format: String(localized: "player.chip.quality", defaultValue: "Quality: %@"),
                          quality.shortLabel),
            icon: PlayerControl.quality.symbol,
            isNoted: quality != .original)
    }

    static func speed(_ rate: Float) -> PlayerChipFace {
        PlayerChipFace(
            label: String(format: String(localized: "player.chip.speed", defaultValue: "Speed: %@"),
                          speedValue(rate)),
            icon: PlayerControl.speed.symbol,
            isNoted: rate != 1)
    }

    /// The glyph already changes with the mode, so the mode reads without the accent.
    static func picture(_ mode: PlaybackPreferences.PictureMode) -> PlayerChipFace {
        PlayerChipFace(
            label: String(format: String(localized: "player.chip.picture", defaultValue: "Picture: %@"),
                          String(localized: String.LocalizationValue(mode.titleKey))),
            icon: pictureSymbol(mode))
    }

    /// Filled while the stage runs, outline once the viewer turned it off. Off is what gets the
    /// accent: it is the state the viewer chose against the setting, as a capped quality is.
    static func upscaling(_ state: PlayerViewModel.UpscaleToggleState?) -> PlayerChipFace {
        state == .off
            ? PlayerChipFace(label: String(localized: "player.chip.upscaling.off", defaultValue: "Upscaling: Off"),
                             icon: "wand.and.sparkles", isNoted: true)
            : PlayerChipFace(label: String(localized: "player.chip.upscaling.on", defaultValue: "Upscaling: On"),
                             icon: "wand.and.sparkles.inverse")
    }

    /// "Chapter: 3 / 12". The position only: a chapter name is unbounded and the chip sits in a row
    /// that must not grow off the screen. Names live in the menu rows, which have room for them.
    static func chapter(index: Int?, count: Int) -> PlayerChipFace {
        PlayerChipFace(
            label: index.map {
                String(format: String(localized: "player.chip.chapter", defaultValue: "Chapter: %@"),
                       "\($0 + 1) / \(count)")
            } ?? String(localized: "player.chapters", defaultValue: "Chapters"),
            icon: PlayerControl.chapters.symbol)
    }

    /// "Episode: S1, E5", the same trade as the chapter chip makes over the episode title.
    static func episode(token: String?) -> PlayerChipFace {
        PlayerChipFace(
            label: token.flatMap { $0.isEmpty ? nil : $0 }.map {
                String(format: String(localized: "player.chip.episode", defaultValue: "Episode: %@"), $0)
            } ?? String(localized: "player.episodes", defaultValue: "Episodes"),
            icon: PlayerControl.episodes.symbol)
    }

    // MARK: Controls with a name only

    static let restart = PlayerChipFace(label: String(localized: "player.restart", defaultValue: "Restart"),
                                        icon: PlayerControl.restart.symbol)

    static let pip = PlayerChipFace(label: String(localized: "player.pip", defaultValue: "Picture in Picture"),
                                    icon: PlayerControl.pip.symbol)

    static func multiview(returnsToGrid: Bool) -> PlayerChipFace {
        PlayerChipFace(
            label: returnsToGrid
                ? String(localized: "multiview.backToGrid", defaultValue: "Back to Multiview")
                : String(localized: "multiview.button", defaultValue: "Multiview"),
            icon: PlayerControl.multiview.symbol)
    }

    static func stats(isOpen: Bool) -> PlayerChipFace {
        PlayerChipFace(label: String(localized: "player.stats", defaultValue: "Stats"),
                       icon: PlayerControl.stats.symbol, isNoted: isOpen)
    }

    // MARK: Values

    /// "1×", "1.5×", with the locale's decimal mark ("1,5×" in German), like every other number
    /// the app shows. tvOS and the Mac used to disagree on this.
    static func speedValue(_ rate: Float) -> String {
        "\(rate.formatted(.number.precision(.fractionLength(0...2))))×"
    }

    static func speedValue(index: Int) -> String {
        let options = PlayerViewModel.speedOptions
        return speedValue(options[max(0, min(options.count - 1, index))])
    }

    static func pictureSymbol(_ mode: PlaybackPreferences.PictureMode) -> String {
        switch mode {
        case .original: "rectangle.ratio.16.to.9"
        case .fit: "arrow.left.and.right.square"
        case .fill: "rectangle.expand.vertical"
        }
    }
}

extension PlayerControl {
    /// The control's glyph wherever it is drawn: the transport rows, the Mac menus and the Player
    /// Controls settings screen. Picture and Upscaling swap theirs with their state in the player
    /// (`PlayerChipFace`); this is the resting one the settings list shows.
    var symbol: String {
        switch self {
        case .restart: "arrow.counterclockwise"
        case .episodes: "list.bullet"
        case .chapters: "rectangle.split.3x1"
        case .audio: "speaker.wave.2"
        case .subtitles: "captions.bubble"
        case .quality: "dial.medium"
        case .speed: "gauge.with.needle"
        case .picture: "rectangle.ratio.16.to.9"
        case .upscaling: "wand.and.sparkles"
        case .pip: "pip.enter"
        case .multiview: "rectangle.split.2x2"
        case .stats: "info.circle"
        case .rotationLock: "lock.rotation"
        case .childLock: "lock.fill"
        case .airPlay: "airplayvideo"
        case .brightnessSwipe: "sun.max.fill"
        case .volumeSwipe: "speaker.wave.2.fill"
        }
    }
}

extension PlayerViewModel {
    /// The face of a control from the view model's own state, for the surfaces that have no state of
    /// their own to build it from (the live bar, the touch row, the Mac). The tvOS VOD bar builds its
    /// chapter face from the scrub position instead, so the chip follows the knob while scrubbing.
    func chipFace(for control: PlayerControl) -> PlayerChipFace? {
        switch control {
        case .restart: return .restart
        case .episodes:
            let active = seasonEpisodes.first(where: { $0.id == item.id })
            return .episode(token: active.map {
                EpisodeMetadataFormatter.seasonEpisode(season: $0.parentIndexNumber, episode: $0.indexNumber)
            })
        case .chapters: return .chapter(index: activeChapterIndex, count: chapters.count)
        case .audio:
            return .audio(trackName: displayAudioTracks.first(where: { $0.id == activeAudioIndex })
                .map(TrackDisplayFormatter.shortName(for:)))
        case .subtitles: return .subtitles(trackName: activeSubtitleShortName)
        case .quality: return .quality(displayedStreamingQuality)
        case .speed:
            let options = Self.speedOptions
            return .speed(options[max(0, min(options.count - 1, activeSpeedIndex))])
        case .picture: return .picture(pictureMode)
        case .upscaling: return .upscaling(upscaleToggleState)
        case .pip: return .pip
        case .multiview: return .multiview(returnsToGrid: multiviewReturnsToGrid)
        case .stats: return .stats(isOpen: showStatsOverlay)
        case .rotationLock, .childLock, .airPlay, .brightnessSwipe, .volumeSwipe: return nil
        }
    }

    /// Keyed on the resolved stream, not the index: an index with no stream behind it is Off, and a
    /// chip calling that a track would be a lie.
    var activeSubtitleShortName: String? {
        guard let idx = activeSubtitleIndex,
              let stream = displaySubtitleStreams.first(where: { $0.index == idx }) else { return nil }
        return TrackDisplayFormatter.subtitleShortName(for: stream)
    }
}
