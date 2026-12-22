import SwiftUI
import AetherEngine

/// Playback preferences UI; each row is a focusable left/right value cycler (no click), like native tvOS Settings.
struct PlaybackSettingsView: View {
    @Environment(\.dependencies) private var dependencies

    /// Read once per appearance, not per body pass: the DV row is inert on a display that has Dolby
    /// Vision of its own, and the capability read walks the screen's HDR modes.
    @State private var displayHasDolbyVision = false

    private var prefs: PlaybackPreferences { dependencies.playbackPreferences }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                header
                SettingsScopeCaption()
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 24)

                sectionHeader("settings.playback.section.languages")

                languageRow(
                    icon: "speaker.wave.2",
                    title: "settings.playback.preferredAudio",
                    subtitle: "settings.playback.preferredAudio.subtitle",
                    choices: PlaybackPreferences.audioLanguageChoices,
                    selection: Binding(
                        get: { prefs.preferredAudioLanguage },
                        set: { prefs.preferredAudioLanguage = $0 }
                    )
                )

                languageRow(
                    icon: "captions.bubble",
                    title: "settings.playback.preferredSubtitle",
                    subtitle: "settings.playback.preferredSubtitle.subtitle",
                    choices: PlaybackPreferences.subtitleLanguageChoices,
                    selection: Binding(
                        get: { prefs.preferredSubtitleLanguage },
                        set: { prefs.preferredSubtitleLanguage = $0 }
                    )
                )

                if prefs.preferredSubtitleLanguage != nil {
                    languageRow(
                        icon: "arrow.turn.down.right",
                        title: "settings.playback.fallbackSubtitle",
                        subtitle: "settings.playback.fallbackSubtitle.subtitle",
                        choices: PlaybackPreferences.fallbackSubtitleLanguageChoices(excluding: prefs.preferredSubtitleLanguage),
                        selection: Binding(
                            get: { prefs.fallbackSubtitleLanguage },
                            set: { prefs.fallbackSubtitleLanguage = $0 }
                        )
                    )
                }

                boolRow(
                    icon: "captions.bubble.fill",
                    title: "settings.playback.autoSubtitleForeign",
                    subtitle: "settings.playback.autoSubtitleForeign.subtitle",
                    value: Binding(
                        get: { prefs.autoSubtitleForForeignAudio },
                        set: { prefs.autoSubtitleForForeignAudio = $0 }
                    )
                )

                boolRow(
                    icon: "text.bubble.fill",
                    title: "settings.playback.autoForcedSubtitles",
                    subtitle: "settings.playback.autoForcedSubtitles.subtitle",
                    value: Binding(
                        get: { prefs.autoForcedSubtitles },
                        set: { prefs.autoForcedSubtitles = $0 }
                    )
                )

                boolRow(
                    icon: "bookmark",
                    title: "settings.playback.rememberTracks",
                    subtitle: "settings.playback.rememberTracks.subtitle",
                    value: Binding(
                        get: { prefs.rememberTrackSelections },
                        set: { prefs.rememberTrackSelections = $0 }
                    )
                )

                sectionHeader("settings.playback.section.episodes")

                boolRow(
                    icon: "play.square.stack",
                    title: "settings.playback.autoplayNextEp",
                    subtitle: "settings.playback.autoplayNextEp.subtitle",
                    value: Binding(
                        get: { prefs.autoplayNextEpisode },
                        set: { prefs.autoplayNextEpisode = $0 }
                    )
                )

                // Off never shows the card: autoplay then switches at the real end, without autoplay
                // the player closes there. The countdown below lives on the card, so it greys out too.
                boolRow(
                    icon: "rectangle.on.rectangle",
                    title: "settings.playback.nextEpisodeCard",
                    subtitle: "settings.playback.nextEpisodeCard.subtitle",
                    value: Binding(
                        get: { prefs.showNextEpisodeCard },
                        set: { prefs.showNextEpisodeCard = $0 }
                    )
                )

                // Off plays the episode out (credits, post-credit scenes) and switches at its real end
                // instead of counting down over the outro (Sodalite#67). Inert without autoplay, so it
                // greys out with it rather than offering a switch that cannot do anything.
                // Off is a value here, never "0 s" (Sodalite#133): a zero-second countdown on the credits
                // anchor would be an instant jump, and that is what auto-skip outro below already offers.
                ValuePickerRow(
                    icon: "timer",
                    title: "settings.playback.autoplayCountdown",
                    subtitle: "settings.playback.autoplayCountdown.subtitle",
                    options: PlaybackPreferences.nextEpisodeCountdownChoices,
                    selection: Binding(
                        get: { prefs.nextEpisodeCountdownLength },
                        set: { prefs.nextEpisodeCountdownLength = $0 }
                    ),
                    label: { seconds in
                        seconds == 0
                            ? String(localized: "settings.playback.off", defaultValue: "Off")
                            : "\(seconds) s"
                    }
                )
                .disabled(!countdownApplies)
                .opacity(countdownApplies ? 1 : 0.4)

                // Where that countdown sits (Sodalite#133). Greys out with the countdown itself: without
                // one there is no placement to make, the switch is at the end of the episode either way.
                ValuePickerRow(
                    icon: "arrow.right.to.line",
                    title: "settings.playback.countdownAnchor",
                    subtitle: "settings.playback.countdownAnchor.subtitle",
                    options: NextEpisodePolicy.CountdownAnchor.allCases,
                    selection: Binding(
                        get: { prefs.nextEpisodeCountdownAnchor },
                        set: { prefs.nextEpisodeCountdownAnchor = $0 }
                    ),
                    label: { anchor in
                        switch anchor {
                        case .outro:
                            String(localized: "settings.playback.countdownAnchor.outro",
                                   defaultValue: "At the Credits")
                        case .end:
                            String(localized: "settings.playback.countdownAnchor.end",
                                   defaultValue: "At the End")
                        }
                    }
                )
                .disabled(!countdownApplies || prefs.nextEpisodeCountdownLength == 0)
                .opacity(countdownApplies && prefs.nextEpisodeCountdownLength > 0 ? 1 : 0.4)

                boolRow(
                    icon: "film.stack",
                    title: "settings.playback.playPrerolls",
                    subtitle: "settings.playback.playPrerolls.subtitle",
                    value: Binding(
                        get: { prefs.playPrerolls },
                        set: { prefs.playPrerolls = $0 }
                    )
                )

                boolRow(
                    icon: "forward.end.fill",
                    title: "settings.playback.autoSkipIntro",
                    subtitle: "settings.playback.autoSkipIntro.subtitle",
                    value: Binding(
                        get: { prefs.autoSkipIntro },
                        set: { prefs.autoSkipIntro = $0 }
                    )
                )

                boolRow(
                    icon: "forward.frame.fill",
                    title: "settings.playback.autoSkipRecap",
                    subtitle: "settings.playback.autoSkipRecap.subtitle",
                    value: Binding(
                        get: { prefs.autoSkipRecap },
                        set: { prefs.autoSkipRecap = $0 }
                    )
                )

                boolRow(
                    icon: "forward.end.alt.fill",
                    title: "settings.playback.autoSkipOutro",
                    subtitle: "settings.playback.autoSkipOutro.subtitle",
                    value: Binding(
                        get: { prefs.autoSkipOutro },
                        set: { prefs.autoSkipOutro = $0 }
                    )
                )

                boolRow(
                    icon: "forward.fill",
                    title: "settings.playback.autoSkipCommercials",
                    subtitle: "settings.playback.autoSkipCommercials.subtitle",
                    value: Binding(
                        get: { prefs.autoSkipCommercials },
                        set: { prefs.autoSkipCommercials = $0 }
                    )
                )

                sectionHeader("settings.playback.section.movies")

                boolRow(
                    icon: "star",
                    title: "settings.playback.askForRating",
                    subtitle: "settings.playback.askForRating.subtitle",
                    value: Binding(
                        get: { prefs.askForRatingAfterMovie },
                        set: { prefs.askForRatingAfterMovie = $0 }
                    )
                )

                sectionHeader("settings.playback.section.controls")

                ValuePickerRow(
                    icon: "goforward",
                    title: "settings.playback.skipForward",
                    subtitle: "settings.playback.skipForward.subtitle",
                    options: PlaybackPreferences.skipIntervalChoices,
                    selection: Binding(
                        get: { prefs.skipForwardSeconds },
                        set: { prefs.skipForwardSeconds = $0 }
                    ),
                    label: { seconds in "\(seconds) s" }
                )

                ValuePickerRow(
                    icon: "gobackward",
                    title: "settings.playback.skipBackward",
                    subtitle: "settings.playback.skipBackward.subtitle",
                    options: PlaybackPreferences.skipIntervalChoices,
                    selection: Binding(
                        get: { prefs.skipBackwardSeconds },
                        set: { prefs.skipBackwardSeconds = $0 }
                    ),
                    label: { seconds in "\(seconds) s" }
                )

                boolRow(
                    icon: "gobackward",
                    title: "settings.playback.subtitlesOnSkipBack",
                    subtitle: "settings.playback.subtitlesOnSkipBack.subtitle",
                    value: Binding(
                        get: { prefs.subtitlesOnSkipBack },
                        set: { prefs.subtitlesOnSkipBack = $0 }
                    )
                )

                boolRow(
                    icon: "clock",
                    title: "settings.playback.showPlayerClock",
                    subtitle: "settings.playback.showPlayerClock.subtitle",
                    value: Binding(
                        get: { prefs.showPlayerClock },
                        set: { prefs.showPlayerClock = $0 }
                    )
                )

                #if os(tvOS)
                ValuePickerRow(
                    icon: "hand.draw",
                    title: "settings.playback.scrubGesture",
                    subtitle: "settings.playback.scrubGesture.subtitle",
                    options: PlaybackPreferences.TouchpadScrubGesture.allCases,
                    selection: Binding(
                        get: { prefs.touchpadScrubGesture },
                        set: { prefs.touchpadScrubGesture = $0 }
                    ),
                    label: { gesture in
                        switch gesture {
                        case .swipe:
                            String(localized: "settings.playback.scrubGesture.swipe", defaultValue: "Swipe")
                        case .ring:
                            String(localized: "settings.playback.scrubGesture.ring", defaultValue: "Circle the Ring")
                        case .off:
                            String(localized: "settings.playback.off", defaultValue: "Off")
                        }
                    }
                )
                #endif

                boolRow(
                    icon: "rectangle.center.inset.filled.badge.plus",
                    title: "settings.playback.scrubPreview",
                    subtitle: "settings.playback.scrubPreview.subtitle",
                    value: Binding(
                        get: { prefs.showScrubPreview },
                        set: { prefs.showScrubPreview = $0 }
                    )
                )

                if prefs.showScrubPreview {
                    boolRow(
                        icon: "square.grid.3x3.fill",
                        title: "settings.playback.serverTrickplay",
                        subtitle: "settings.playback.serverTrickplay.subtitle",
                        value: Binding(
                            get: { prefs.preferServerTrickplay },
                            set: { prefs.preferServerTrickplay = $0 }
                        )
                    )
                }

                sectionHeader("settings.playback.section.subtitleStyle")

                ValuePickerRow(
                    icon: "textformat",
                    title: "settings.playback.subtitle.font",
                    subtitle: "settings.playback.subtitle.font.subtitle",
                    options: PlaybackPreferences.SubtitleFont.allCases,
                    selection: Binding(
                        get: { prefs.subtitleFont },
                        set: { prefs.subtitleFont = $0 }
                    ),
                    label: { String(localized: String.LocalizationValue($0.titleKey)) }
                )

                ValuePickerRow(
                    icon: "bold",
                    title: "settings.playback.subtitle.weight",
                    subtitle: "settings.playback.subtitle.weight.subtitle",
                    options: PlaybackPreferences.SubtitleWeight.allCases,
                    selection: Binding(
                        get: { prefs.subtitleWeight },
                        set: { prefs.subtitleWeight = $0 }
                    ),
                    label: { String(localized: String.LocalizationValue($0.titleKey)) }
                )

                ValuePickerRow(
                    icon: "textformat.size",
                    title: "settings.playback.subtitle.size",
                    subtitle: "settings.playback.subtitle.size.subtitle",
                    options: PlaybackPreferences.SubtitleFontSize.allCases,
                    selection: Binding(
                        get: { prefs.subtitleFontSize },
                        set: { prefs.subtitleFontSize = $0 }
                    ),
                    label: { String(localized: String.LocalizationValue($0.titleKey)) }
                )

                ValuePickerRow(
                    icon: "paintpalette",
                    title: "settings.playback.subtitle.color",
                    subtitle: "settings.playback.subtitle.color.subtitle",
                    options: PlaybackPreferences.SubtitleColor.allCases,
                    selection: Binding(
                        get: { prefs.subtitleColor },
                        set: { prefs.subtitleColor = $0 }
                    ),
                    label: { String(localized: String.LocalizationValue($0.titleKey)) }
                )

                ValuePickerRow(
                    icon: "rectangle.fill",
                    title: "settings.playback.subtitle.background",
                    subtitle: "settings.playback.subtitle.background.subtitle",
                    options: PlaybackPreferences.SubtitleBackground.allCases,
                    selection: Binding(
                        get: { prefs.subtitleBackground },
                        set: { prefs.subtitleBackground = $0 }
                    ),
                    label: { String(localized: String.LocalizationValue($0.titleKey)) }
                )

                if prefs.subtitleBackground == .box {
                    ValuePickerRow(
                        icon: "square.fill.on.square",
                        title: "settings.playback.subtitle.boxOpacity",
                        subtitle: "settings.playback.subtitle.boxOpacity.subtitle",
                        options: PlaybackPreferences.subtitleBoxOpacityChoices,
                        selection: Binding(
                            get: { Self.nearest(prefs.subtitleBoxOpacity, in: PlaybackPreferences.subtitleBoxOpacityChoices) },
                            set: { prefs.subtitleBoxOpacity = $0 }
                        ),
                        label: Self.formatPercent
                    )

                    boolRow(
                        icon: "shadow",
                        title: "settings.playback.subtitle.boxShadow",
                        subtitle: "settings.playback.subtitle.boxShadow.subtitle",
                        value: Binding(
                            get: { prefs.subtitleBoxShadow },
                            set: { prefs.subtitleBoxShadow = $0 }
                        )
                    )
                }

                ValuePickerRow(
                    icon: "circle.lefthalf.filled",
                    title: "settings.playback.subtitle.textOpacity",
                    subtitle: "settings.playback.subtitle.textOpacity.subtitle",
                    options: PlaybackPreferences.subtitleTextOpacityChoices,
                    selection: Binding(
                        get: { Self.nearest(prefs.subtitleTextOpacity, in: PlaybackPreferences.subtitleTextOpacityChoices) },
                        set: { prefs.subtitleTextOpacity = $0 }
                    ),
                    label: Self.formatPercent
                )

                ValuePickerRow(
                    icon: "arrow.up.and.down",
                    title: "settings.playback.subtitle.position",
                    subtitle: "settings.playback.subtitle.position.subtitle",
                    options: PlaybackPreferences.SubtitleVerticalPosition.allCases,
                    selection: Binding(
                        get: { prefs.subtitleVerticalPosition },
                        set: { prefs.subtitleVerticalPosition = $0 }
                    ),
                    label: { $0.label }
                )

                ValuePickerRow(
                    icon: "metronome",
                    title: "settings.playback.subtitle.delay",
                    subtitle: "settings.playback.subtitle.delay.subtitle",
                    options: PlaybackPreferences.subtitleDelayChoices,
                    selection: Binding(
                        get: {
                            // Snap persisted value to nearest option so a stale value doesn't render as a no-op picker.
                            let stored = prefs.subtitleDelaySeconds
                            return PlaybackPreferences.subtitleDelayChoices
                                .min(by: { abs($0 - stored) < abs($1 - stored) })
                                ?? 0
                        },
                        set: { prefs.subtitleDelaySeconds = $0 }
                    ),
                    label: PlaybackSettingsView.formatSubtitleDelay
                )

                boolRow(
                    icon: "wand.and.stars",
                    title: "settings.playback.subtitle.styledASS",
                    subtitle: "settings.playback.subtitle.styledASS.subtitle",
                    value: Binding(
                        get: { prefs.styledASSSubtitles },
                        set: { prefs.styledASSSubtitles = $0 }
                    )
                )

                ValuePickerRow(
                    icon: "number.square",
                    title: "settings.playback.teletext.title",
                    subtitle: "settings.playback.teletext.subtitle",
                    options: PlaybackPreferences.LiveTeletextPage.allCases,
                    selection: Binding(
                        get: { prefs.liveTeletextPage },
                        set: { prefs.liveTeletextPage = $0 }
                    ),
                    label: { String(localized: String.LocalizationValue($0.titleKey)) }
                )
                .settingsValueScope(.device)

                sectionHeader("settings.playback.section.streaming")

                #if os(tvOS)
                ValuePickerRow(
                    icon: "dial.medium",
                    title: "settings.playback.quality",
                    subtitle: "settings.playback.quality.subtitle",
                    options: StreamingQuality.allCases,
                    selection: Binding(
                        get: { prefs.streamingQualityWifi },
                        set: { prefs.streamingQualityWifi = $0 }
                    ),
                    label: { String(localized: String.LocalizationValue($0.titleKey)) }
                )
                .settingsValueScope(.device)
                #else
                ValuePickerRow(
                    icon: "wifi",
                    title: "settings.playback.qualityWifi",
                    subtitle: "settings.playback.quality.subtitle",
                    options: StreamingQuality.allCases,
                    selection: Binding(
                        get: { prefs.streamingQualityWifi },
                        set: { prefs.streamingQualityWifi = $0 }
                    ),
                    label: { String(localized: String.LocalizationValue($0.titleKey)) }
                )
                .settingsValueScope(.device)

                ValuePickerRow(
                    icon: "antenna.radiowaves.left.and.right",
                    title: "settings.playback.qualityCellular",
                    subtitle: "settings.playback.quality.subtitle",
                    options: StreamingQuality.allCases,
                    selection: Binding(
                        get: { prefs.streamingQualityCellular },
                        set: { prefs.streamingQualityCellular = $0 }
                    ),
                    label: { String(localized: String.LocalizationValue($0.titleKey)) }
                )
                .settingsValueScope(.device)
                #endif

                ValuePickerRow(
                    icon: "square.stack.3d.up",
                    title: "settings.playback.versionOrder",
                    subtitle: "settings.playback.versionOrder.subtitle",
                    options: VersionOrder.allCases,
                    selection: Binding(
                        get: { prefs.versionOrder },
                        set: { prefs.versionOrder = $0 }
                    ),
                    label: { String(localized: String.LocalizationValue($0.titleKey)) }
                )

                ValuePickerRow(
                    icon: "arrow.down.circle",
                    title: "settings.playback.buffer",
                    subtitle: "settings.playback.buffer.subtitle",
                    options: PlaybackPreferences.NetworkBufferDepth.allCases,
                    selection: Binding(
                        get: { prefs.networkBufferDepth },
                        set: { prefs.networkBufferDepth = $0 }
                    ),
                    label: { String(localized: String.LocalizationValue($0.titleKey)) }
                )
                .settingsValueScope(.device)

                ValuePickerRow(
                    icon: "backward.circle",
                    title: "settings.playback.liveBuffer",
                    subtitle: "settings.playback.liveBuffer.subtitle",
                    options: PlaybackPreferences.LiveBufferDepth.allCases,
                    selection: Binding(
                        get: { prefs.liveBufferDepth },
                        set: { prefs.liveBufferDepth = $0 }
                    ),
                    label: { String(localized: String.LocalizationValue($0.titleKey)) }
                )
                .settingsValueScope(.device)

                ValuePickerRow(
                    icon: "clock.arrow.circlepath",
                    title: "settings.playback.liveDelay",
                    subtitle: "settings.playback.liveDelay.subtitle",
                    options: PlaybackPreferences.LiveDelay.allCases,
                    selection: Binding(
                        get: { prefs.liveDelay },
                        set: { prefs.liveDelay = $0 }
                    ),
                    label: { String(localized: String.LocalizationValue($0.titleKey)) }
                )
                .settingsValueScope(.device)

                sectionHeader("settings.playback.section.picture")

                ValuePickerRow(
                    icon: "rectangle.expand.vertical",
                    title: "settings.playback.picture",
                    subtitle: "settings.playback.picture.subtitle",
                    options: PlaybackPreferences.PictureMode.allCases,
                    selection: Binding(
                        get: { prefs.pictureMode },
                        set: { prefs.pictureMode = $0 }
                    ),
                    label: { String(localized: String.LocalizationValue($0.titleKey)) }
                )

                // AetherEngine#455: only a display without Dolby Vision of its own has anything to gain
                // here, so on one that has it the row greys out rather than offering a dead switch.
                // Sodalite#245: the third value lets a file's own HDR10+ win on an HDR10+ TV.
                ValuePickerRow(
                    icon: "sparkles.tv",
                    title: "settings.playback.forceDolbyVision",
                    subtitle: "settings.playback.forceDolbyVision.subtitle",
                    options: DolbyVisionOnHDR10Mode.allCases,
                    selection: Binding(
                        get: { prefs.dolbyVisionOnHDR10Mode },
                        set: { prefs.dolbyVisionOnHDR10Mode = $0 }
                    ),
                    label: { String(localized: String.LocalizationValue($0.titleKey)) }
                )
                .settingsValueScope(.device)
                .disabled(displayHasDolbyVision)
                .opacity(displayHasDolbyVision ? 0.4 : 1)

                // AetherEngine#846: sub-1080p 8-bit SDR only, the engine leaves everything else alone.
                // AetherEngine#1039: the third value adds the line-art scaler for animated titles.
                ValuePickerRow(
                    icon: "wand.and.sparkles",
                    title: "settings.playback.enhancedUpscaling",
                    subtitle: "settings.playback.enhancedUpscaling.subtitle",
                    options: EnhancedUpscalingMode.allCases,
                    selection: Binding(
                        get: { prefs.upscalingMode },
                        set: { prefs.upscalingMode = $0 }
                    ),
                    label: { String(localized: String.LocalizationValue($0.titleKey)) }
                )
                .settingsValueScope(.device)

                // AetherEngine#1317: three fixed looks for the line-art scaler. Only animated titles use it,
                // so the row means something only under "On + Animation".
                ValuePickerRow(
                    icon: "paintbrush.pointed",
                    title: "settings.playback.animationStyle",
                    subtitle: "settings.playback.animationStyle.subtitle",
                    options: AnimationUpscalingStyle.allCases,
                    selection: Binding(
                        get: { prefs.animationStyle },
                        set: { prefs.animationStyle = $0 }
                    ),
                    label: { String(localized: String.LocalizationValue($0.titleKey)) }
                )
                .settingsValueScope(.device)
                .disabled(prefs.upscalingMode != .withAnimation)
                .opacity(prefs.upscalingMode == .withAnimation ? 1 : 0.4)

                // The Apple TV scales 1080p to a 4K panel bilinearly; the engine's Lanczos keeps more detail.
                boolRow(
                    icon: "arrow.up.left.and.arrow.down.right",
                    title: "settings.playback.fullHDUpscaling",
                    subtitle: "settings.playback.fullHDUpscaling.subtitle",
                    value: Binding(
                        get: { prefs.fullHDUpscaling },
                        set: { prefs.fullHDUpscaling = $0 }
                    )
                )
                .settingsValueScope(.device)

                // AetherEngine#1230: on trial against bwdif, so it stays a switch of its own and off by default.
                boolRow(
                    icon: "line.3.horizontal",
                    title: "settings.playback.deinterlaceDecomb",
                    subtitle: "settings.playback.deinterlaceDecomb.subtitle",
                    value: Binding(
                        get: { prefs.deinterlaceDecomb },
                        set: { prefs.deinterlaceDecomb = $0 }
                    )
                )
                .settingsValueScope(.device)

                sectionHeader("settings.playback.section.audio")

                boolRow(
                    icon: "hifispeaker",
                    title: "settings.playback.preferLossless",
                    subtitle: "settings.playback.preferLossless.subtitle",
                    value: Binding(
                        get: { prefs.preferLosslessAudioBridge },
                        set: { prefs.preferLosslessAudioBridge = $0 }
                    )
                )
                .settingsValueScope(.device)

                ValuePickerRow(
                    icon: "hifispeaker.2",
                    title: "settings.playback.trueHDAtmos",
                    subtitle: "settings.playback.trueHDAtmos.subtitle",
                    options: [nil] + SpatialSpeakerLayout.allCases,
                    selection: Binding(
                        get: { prefs.heightChannelLayout },
                        set: { prefs.heightChannelLayout = $0 }
                    ),
                    label: { $0?.rawValue ?? String(localized: "common.off") }
                )
                .settingsValueScope(.device)

                #if os(tvOS)
                // AetherEngine: IEC 61937 bursts in PCM, the only way past tvOS's own decoder.
                ValuePickerRow(
                    icon: "cable.connector",
                    title: "settings.playback.bitstream",
                    subtitle: "settings.playback.bitstream.subtitle",
                    options: BitstreamPassthroughMode.allCases,
                    selection: Binding(
                        get: { prefs.bitstreamPassthrough },
                        set: { prefs.bitstreamPassthrough = $0 }
                    ),
                    label: { String(localized: String.LocalizationValue($0.titleKey)) }
                )
                .settingsValueScope(.device)

                if prefs.bitstreamPassthrough == .custom {
                    bitstreamCodecRows
                }
                #endif

                // AetherEngine#923: shaping decodes the audio, so it also takes a track off passthrough.
                ValuePickerRow(
                    icon: "speaker.wave.3",
                    title: "settings.playback.speakers",
                    subtitle: prefs.speakerLayout == .headphones
                        ? "settings.playback.speakers.headphones.subtitle" : "settings.playback.speakers.subtitle",
                    options: SpeakerLayout.allCases,
                    selection: Binding(
                        get: { prefs.speakerLayout },
                        set: { prefs.speakerLayout = $0 }
                    ),
                    label: { String(localized: String.LocalizationValue($0.titleKey)) }
                )
                .settingsValueScope(.device)

                if prefs.speakerLayout == .stereo {
                    boolRow(
                        icon: "speaker.wave.2.bubble",
                        title: "settings.playback.lfeInStereoDownmix",
                        subtitle: "settings.playback.lfeInStereoDownmix.subtitle",
                        value: Binding(
                            get: { prefs.lfeInStereoDownmix },
                            set: { prefs.lfeInStereoDownmix = $0 }
                        )
                    )
                    .settingsValueScope(.device)
                }

                ValuePickerRow(
                    icon: "person.wave.2",
                    title: "settings.playback.dialogueBoost",
                    subtitle: "settings.playback.dialogueBoost.subtitle",
                    options: DialogueBoost.allCases,
                    selection: Binding(
                        get: { prefs.dialogueBoost },
                        set: { prefs.dialogueBoost = $0 }
                    ),
                    label: { String(localized: String.LocalizationValue($0.titleKey)) }
                )
                .settingsValueScope(.device)

                ValuePickerRow(
                    icon: "moon.zzz",
                    title: "settings.playback.nightMode",
                    subtitle: "settings.playback.nightMode.subtitle",
                    options: NightMode.allCases,
                    selection: Binding(
                        get: { prefs.nightMode },
                        set: { prefs.nightMode = $0 }
                    ),
                    label: { String(localized: String.LocalizationValue($0.titleKey)) }
                )
                .settingsValueScope(.device)

                if prefs.nightMode == .scheduled {
                    ValuePickerRow(
                        icon: "clock",
                        title: "settings.playback.nightMode.start",
                        subtitle: "settings.playback.nightMode.start.subtitle",
                        options: Array(0...23),
                        selection: Binding(
                            get: { prefs.nightModeStartHour },
                            set: { prefs.nightModeStartHour = $0 }
                        ),
                        label: { AudioShapingSettings.hourLabel($0) }
                    )
                    .settingsValueScope(.device)

                    ValuePickerRow(
                        icon: "clock.badge.checkmark",
                        title: "settings.playback.nightMode.end",
                        subtitle: "settings.playback.nightMode.end.subtitle",
                        options: Array(0...23),
                        selection: Binding(
                            get: { prefs.nightModeEndHour },
                            set: { prefs.nightModeEndHour = $0 }
                        ),
                        label: { AudioShapingSettings.hourLabel($0) }
                    )
                    .settingsValueScope(.device)
                }

                // AetherEngine#464: the same device value the player's audio menu steps.
                ValuePickerRow(
                    icon: "metronome",
                    title: "settings.playback.audioDelay",
                    subtitle: "settings.playback.audioDelay.subtitle",
                    options: AudioDelay.choices,
                    selection: Binding(
                        get: { AudioDelay.stepped(prefs.audioDelayMilliseconds, by: 0) },
                        set: { prefs.audioDelayMilliseconds = $0 }
                    ),
                    label: AudioDelay.label
                )
                .settingsValueScope(.device)

                sectionHeader("settings.playback.section.music")

                // Sodalite#242: a track already playing follows the change at once.
                ValuePickerRow(
                    icon: "waveform.path",
                    title: "settings.playback.musicNormalization",
                    subtitle: "settings.playback.musicNormalization.subtitle",
                    options: MusicNormalization.allCases,
                    selection: Binding(
                        get: { prefs.musicNormalization },
                        set: {
                            prefs.musicNormalization = $0
                            dependencies.musicPlaybackCoordinator.normalizationSettingChanged()
                        }
                    ),
                    label: { String(localized: String.LocalizationValue($0.titleKey)) }
                )
            }
            .screenContentInset()
            .task { displayHasDolbyVision = AetherEngine.displayCapabilities.supportsDolbyVision }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity)
        .hidesShellTabBar()
        // Suppress floating tvOS nav-title; we show our own inline header (default sits behind scrolling content).
        .hidesNavigationBarChrome()
    }

    // MARK: - Header

    private var header: some View {
        Text("settings.playback.title")
            .font(.largeTitle)
            .fontWeight(.bold)
            .frame(maxWidth: .infinity)
    }

    private func sectionHeader(_ key: LocalizedStringKey) -> some View {
        SettingsSectionHeader(key)
    }

    // MARK: - Rows

    #if os(tvOS)
    /// One switch per format the receiver shows, for a sink that decodes some and not others.
    @ViewBuilder
    private var bitstreamCodecRows: some View {
        bitstreamCodecRow(icon: "speaker.wave.3", title: "settings.playback.bitstream.codec.dolby",
                          subtitle: "settings.playback.bitstream.codec.dolby.subtitle", \.dolby)
        bitstreamCodecRow(icon: "hifispeaker.2", title: "settings.playback.bitstream.codec.trueHD",
                          subtitle: "settings.playback.bitstream.codec.trueHD.subtitle", \.trueHD)
        bitstreamCodecRow(icon: "speaker.wave.2", title: "settings.playback.bitstream.codec.dts",
                          subtitle: "settings.playback.bitstream.codec.dts.subtitle", \.dts)
        bitstreamCodecRow(icon: "waveform", title: "settings.playback.bitstream.codec.dtsHD",
                          subtitle: "settings.playback.bitstream.codec.dtsHD.subtitle", \.dtsHD)
        if prefs.bitstreamCustom.dtsHD {
            bitstreamCodecRow(icon: "cable.connector.horizontal",
                              title: "settings.playback.bitstream.codec.dtsHDHighBitRate",
                              subtitle: "settings.playback.bitstream.codec.dtsHDHighBitRate.subtitle",
                              \.dtsHDHighBitRate)
        }
        if prefs.bitstreamCustom.dts || prefs.bitstreamCustom.dtsHD {
            bitstreamCodecRow(icon: "waveform.badge.magnifyingglass",
                              title: "settings.playback.bitstream.codec.decodesDTSX",
                              subtitle: "settings.playback.bitstream.codec.decodesDTSX.subtitle",
                              \.decodesDTSX)
        }
    }

    private func bitstreamCodecRow(
        icon: String,
        title: LocalizedStringKey,
        subtitle: LocalizedStringKey,
        _ path: WritableKeyPath<BitstreamCustomSelection, Bool>
    ) -> some View {
        boolRow(icon: icon, title: title, subtitle: subtitle, value: Binding(
            get: { prefs.bitstreamCustom[keyPath: path] },
            set: { prefs.bitstreamCustom[keyPath: path] = $0 }
        ))
        .settingsValueScope(.device)
    }
    #endif

    private var countdownApplies: Bool {
        prefs.autoplayNextEpisode && prefs.showNextEpisodeCard
    }

    private func boolRow(
        icon: String,
        title: LocalizedStringKey,
        subtitle: LocalizedStringKey,
        value: Binding<Bool>
    ) -> some View {
        ValuePickerRow(
            icon: icon,
            title: title,
            subtitle: subtitle,
            options: [false, true],
            selection: value,
            label: { on in
                on
                    ? String(localized: "settings.playback.on", defaultValue: "On")
                    : String(localized: "settings.playback.off", defaultValue: "Off")
            }
        )
    }

    static func formatPercent(_ percent: Int) -> String {
        (Double(percent) / 100).formatted(.percent.precision(.fractionLength(0)))
    }

    /// A value off the list (a synced record from a newer build) shows as the closest step.
    static func nearest(_ value: Int, in choices: [Int]) -> Int {
        choices.min(by: { abs($0 - value) < abs($1 - value) }) ?? value
    }

    /// Uses U+2212 minus (not hyphen) for parity with "+", and trims trailing zeroes.
    static func formatSubtitleDelay(_ seconds: Double) -> String {
        if seconds == 0 {
            return "0 s"
        }
        let abs = Swift.abs(seconds)
        let formatted: String
        if abs == abs.rounded() {
            formatted = "\(Int(abs))"
        } else {
            formatted = String(format: "%.2f", abs)
                .replacingOccurrences(of: #"0+$"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"\.$"#, with: "", options: .regularExpression)
        }
        let sign = seconds < 0 ? "\u{2212}" : "+"
        return "\(sign)\(formatted) s"
    }

    private func languageRow(
        icon: String,
        title: LocalizedStringKey,
        subtitle: LocalizedStringKey,
        choices: [PlaybackPreferences.LanguageChoice],
        selection: Binding<String?>
    ) -> some View {
        let choiceBinding = Binding<PlaybackPreferences.LanguageChoice>(
            get: { choices.first(where: { $0.code == selection.wrappedValue }) ?? choices[0] },
            set: { selection.wrappedValue = $0.code }
        )
        let labelFn: (PlaybackPreferences.LanguageChoice) -> String = { choice in
            String(localized: String.LocalizationValue(choice.titleKey))
        }
        return ValuePickerRow(
            icon: icon,
            title: title,
            subtitle: subtitle,
            options: choices,
            selection: choiceBinding,
            label: labelFn
        )
    }
}
