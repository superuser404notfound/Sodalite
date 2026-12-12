import SwiftUI

struct AppearanceSettingsView: View {

    @Environment(\.dependencies) private var dependencies
    @Environment(\.appState) private var appState
    @State private var confirmHideReveals = false

    private var appearance: AppearancePreferences { dependencies.appearancePreferences }
    private var playback: PlaybackPreferences { dependencies.playbackPreferences }
    private var isSupporter: Bool { dependencies.storeKitService.isSupporter }
    private var effectiveTheme: ResolvedAppearanceTheme {
        appearance.resolvedTheme(isSupporter: isSupporter)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 32) {
                Text(String(
                    localized: "settings.appearance.title",
                    defaultValue: "Appearance"
                ))
                .font(.largeTitle)
                .fontWeight(.bold)
                .frame(maxWidth: .infinity)

                SettingsScopeCaption()
                    .frame(maxWidth: .infinity)

                header
                personalizationSection
                cardsSection
                detailPagesSection
                spoilersSection
                systemSection
            }
            .screenContentInset()
        }
        // Inline largeTitle only; floating nav-title otherwise sits behind scroll content. Matches PlaybackSettingsView.
        .hidesNavigationBarChrome()
        .alert(
            Text("settings.appearance.spoilerHideReveals.confirm.title", bundle: .main),
            isPresented: $confirmHideReveals
        ) {
            Button("settings.appearance.spoilerHideReveals.confirm.action", role: .destructive) {
                dependencies.spoilerRevealMemory.hideAll(userID: appState.activeUser?.id ?? "")
            }
            Button("common.cancel", role: .cancel) {}
        } message: {
            Text("settings.appearance.spoilerHideReveals.confirm.message", bundle: .main)
        }
    }

    // MARK: - Header

    private var header: some View {
        VStack(spacing: 12) {
            Image(systemName: "paintpalette.fill")
                .font(.system(size: 44))
                .foregroundStyle(.tint)

            Text(String(
                localized: "settings.appearance.subtitle",
                defaultValue: "Customize content, accent color, and background."
            ))
            .font(.body)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: 720)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Options (free for everyone)

    private var cardsSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            SettingsSectionHeader("settings.appearance.section.cards", topPadding: 0)

            ValuePickerRow(
                icon: "rectangle.on.rectangle.angled",
                title: "settings.appearance.cwImage",
                subtitle: "settings.appearance.cwImage.subtitle",
                options: AppearancePreferences.ContinueWatchingImage.allCases,
                selection: Binding(get: { appearance.continueWatchingImage },
                                   set: { appearance.continueWatchingImage = $0 }),
                label: { $0.title }
            )

            #if os(iOS)
            if UIDevice.current.userInterfaceIdiom == .phone {
                ValuePickerRow(
                    icon: "iphone",
                    title: "settings.appearance.uprightArtwork",
                    subtitle: "settings.appearance.uprightArtwork.subtitle",
                    options: AppearancePreferences.UprightArtwork.allCases,
                    selection: Binding(get: { appearance.uprightArtwork },
                                       set: { appearance.uprightArtwork = $0 }),
                    label: { $0.title }
                )
            }
            #endif

            boolRow(
                icon: "rectangle.expand.vertical",
                title: "settings.appearance.largeCards",
                subtitle: "settings.appearance.largeCards.subtitle",
                value: Binding(get: { appearance.largeCards },
                               set: { appearance.largeCards = $0 })
            )

            // Sodalite#136. Off by default: a poster is a title rather than the thing being
            // watched, and on a Favourites row, where most series are partly watched, a capsule
            // under every one of them is noise with nothing to resume. The episode card is not
            // affected, it always draws progress.
            boolRow(
                icon: "rectangle.bottomthird.inset.filled",
                title: "settings.appearance.posterProgress",
                subtitle: "settings.appearance.posterProgress.subtitle",
                value: Binding(get: { appearance.showPosterProgress },
                               set: { appearance.showPosterProgress = $0 })
            )

            // Sodalite#79. Off by default: the resolution pill is free, but filling in the picture
            // and sound pills costs a MediaStreams round trip per row.
            boolRow(
                icon: "4k.tv",
                title: "settings.appearance.posterBadges",
                subtitle: "settings.appearance.posterBadges.subtitle",
                value: Binding(get: { appearance.showPosterBadges },
                               set: { appearance.showPosterBadges = $0 })
            )

            // Sodalite#48. Off by default, see AppearancePreferences.showPosterRating.
            boolRow(
                icon: "star.circle",
                title: "settings.appearance.posterRating",
                subtitle: "settings.appearance.posterRating.subtitle",
                value: Binding(get: { appearance.showPosterRating },
                               set: { appearance.showPosterRating = $0 })
            )

            // Sodalite#84. Off by default: most library images have the library's name burnt in,
            // and ours on top makes two captions. On for viewers whose images carry no text.
            boolRow(
                icon: "textformat",
                title: "settings.appearance.libraryNames",
                subtitle: "settings.appearance.libraryNames.subtitle",
                value: Binding(get: { appearance.showLibraryNames },
                               set: { appearance.showLibraryNames = $0 })
            )
        }
    }

    /// Theme music is a playback preference, but what it changes is how a detail page behaves, so it
    /// is set here next to the page's other choices.
    private var detailPagesSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            SettingsSectionHeader("settings.playback.section.detailPages", topPadding: 0)

            boolRow(
                icon: "photo.on.rectangle",
                title: "settings.appearance.showLogos",
                subtitle: "settings.appearance.showLogos.subtitle",
                value: Binding(get: { appearance.showContentLogos },
                               set: { appearance.showContentLogos = $0 })
            )

            // Sodalite#145. On by default, unlike the poster corners above: a detail page already
            // holds the streams these read, so the pills cost no request.
            boolRow(
                icon: "tag",
                title: "settings.appearance.detailBadges",
                subtitle: "settings.appearance.detailBadges.subtitle",
                value: Binding(get: { appearance.showDetailBadges },
                               set: { appearance.showDetailBadges = $0 })
            )

            // Sodalite#127. On by default, one row per source: the star is a community average,
            // the percentage is the tomatometer, and a viewer can object to either alone.
            boolRow(
                icon: "star",
                title: "settings.appearance.communityRating",
                subtitle: "settings.appearance.communityRating.subtitle",
                value: Binding(get: { appearance.showCommunityRating },
                               set: { appearance.showCommunityRating = $0 })
            )

            boolRow(
                icon: "percent",
                title: "settings.appearance.criticRating",
                subtitle: "settings.appearance.criticRating.subtitle",
                value: Binding(get: { appearance.showCriticRating },
                               set: { appearance.showCriticRating = $0 })
            )

            // Sodalite#146 round 4. Next to the scores because it is the same kind of choice: a
            // line of scraped copy on a detail page that a viewer may not want there.
            boolRow(
                icon: "text.quote",
                title: "settings.appearance.tagline",
                subtitle: "settings.appearance.tagline.subtitle",
                value: Binding(get: { appearance.showTagline },
                               set: { appearance.showTagline = $0 })
            )

            ValuePickerRow(
                icon: "music.note",
                title: "settings.playback.themeSongs",
                subtitle: "settings.playback.themeSongs.subtitle",
                // Off plus the levels in one row, so the level never stands as a row of its own
                // that does nothing while theme songs are off. nil is Off.
                options: [nil] + ThemeSongVolume.allCases,
                selection: Binding<ThemeSongVolume?>(
                    get: { playback.playThemeSongs ? playback.themeSongVolume : nil },
                    set: { level in
                        let player = dependencies.themeSongPlayer
                        if let level {
                            playback.themeSongVolume = level
                            player.volumeDidChange()
                        }
                        playback.playThemeSongs = level != nil
                        player.evaluate()
                    }
                ),
                label: { level in
                    level.map { String(localized: $0.titleKey) }
                        ?? String(localized: "settings.playback.off", defaultValue: "Off")
                }
            )
        }
    }

    private var spoilersSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            SettingsSectionHeader("settings.appearance.section.spoilers", topPadding: 0)

            // Sodalite#50. The sub-rows stay visible while protection is off: this screen has
            // no conditional rows, and rows appearing under the focused one is a tvOS focus hazard.
            boolRow(
                icon: "eye.slash",
                title: "settings.appearance.spoiler",
                subtitle: "settings.appearance.spoiler.subtitle",
                value: Binding(get: { appearance.spoilerProtectionEnabled },
                               set: { appearance.spoilerProtectionEnabled = $0 })
            )

            boolRow(
                icon: "tv",
                title: "settings.appearance.spoilerEpisodes",
                subtitle: "settings.appearance.spoilerEpisodes.subtitle",
                value: Binding(get: { appearance.spoilerHideEpisodes },
                               set: { appearance.spoilerHideEpisodes = $0 })
            )

            boolRow(
                icon: "film",
                title: "settings.appearance.spoilerMovies",
                subtitle: "settings.appearance.spoilerMovies.subtitle",
                value: Binding(get: { appearance.spoilerHideMovies },
                               set: { appearance.spoilerHideMovies = $0 })
            )

            boolRow(
                icon: "textformat",
                title: "settings.appearance.spoilerEpisodeTitles",
                subtitle: "settings.appearance.spoilerEpisodeTitles.subtitle",
                value: Binding(get: { appearance.spoilerHideEpisodeTitles },
                               set: { appearance.spoilerHideEpisodeTitles = $0 })
            )

            hideRevealsRow
        }
    }

    /// Sodalite#222. Same shape as the clear row in Cached Data. Last in the section, so on tvOS a
    /// disabled row never leaves the section without a focus target.
    private var hideRevealsRow: some View {
        let prefix = "\(appState.activeUser?.id ?? "")|"
        let hasReveals = dependencies.spoilerRevealMemory.revealedKeys.contains { $0.hasPrefix(prefix) }
        return Button { confirmHideReveals = true } label: {
            HStack(spacing: 28) {
                Image(systemName: "eye.slash.circle")
                    .font(.title2)
                    .frame(width: 56, alignment: .center)
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text("settings.appearance.spoilerHideReveals", bundle: .main)
                        .font(.body)
                        .fontWeight(.medium)
                    Text("settings.appearance.spoilerHideReveals.subtitle", bundle: .main)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(20)
        }
        .buttonStyle(SettingsTileButtonStyle())
        .disabled(!hasReveals)
        .opacity(hasReveals ? 1 : 0.4)
    }

    /// Surfaces outside the app: the Top Shelf and the system's Now Playing.
    private var systemSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            SettingsSectionHeader("settings.appearance.section.system", topPadding: 0)

            #if os(tvOS)
            // The row can show another household member's Continue Watching, because the shelf
            // extension is stuck on the Default user (Apple bug, see TopShelfEnabled).
            boolRow(
                icon: "menubar.dock.rectangle",
                title: "settings.appearance.topShelf",
                subtitle: "settings.appearance.topShelf.subtitle",
                value: Binding(get: { appearance.showTopShelfRow },
                               set: { appearance.showTopShelfRow = $0 })
            )
            .settingsValueScope(.device)

            // Its own choice rather than a reader of the Continue Watching row above: a shelf cell
            // is around 800pt wide against a 360pt card, and an episode still is capped at the
            // server's image-extraction width, so the two surfaces do not want the same answer.
            ValuePickerRow(
                icon: "photo.on.rectangle",
                title: "settings.appearance.topShelfImage",
                subtitle: "settings.appearance.topShelfImage.subtitle",
                options: AppearancePreferences.ContinueWatchingImage.allCases,
                selection: Binding(get: { appearance.topShelfImage },
                                   set: { appearance.topShelfImage = $0 }),
                label: { $0.title }
            )
            .settingsValueScope(.device)
            #endif

            boolRow(
                icon: "music.note.tv",
                title: "settings.appearance.nowPlayingPoster",
                subtitle: "settings.appearance.nowPlayingPoster.subtitle",
                value: Binding(get: { appearance.nowPlayingUsesSeriesPoster },
                               set: { appearance.nowPlayingUsesSeriesPoster = $0 })
            )
        }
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

    private var personalizationSection: some View {
        VStack(spacing: 4) {
            NavigationLink {
                AccentColorPickerView(initialCategory: appearance.accentChoice.category)
                    .themedNavigationDestination()
            } label: {
                AppearanceNavigationRow(
                    icon: "paintpalette.fill",
                    title: String(localized: "appearance.accentPicker.title",
                                  defaultValue: "Accent Color"),
                    value: accentSummary
                ) {
                    Circle()
                        .fill(effectiveTheme.palette.control.color)
                        .frame(width: 36, height: 36)
                        .overlay(Circle().stroke(Color.Theme.hairline, lineWidth: 1))
                }
            }
            .buttonStyle(SettingsTileButtonStyle())

            NavigationLink {
                BackgroundPickerView()
                    .themedNavigationDestination()
            } label: {
                AppearanceNavigationRow(
                    icon: "rectangle.inset.filled",
                    title: String(localized: "appearance.backgroundPicker.title",
                                  defaultValue: "Background"),
                    value: backgroundSummary
                ) {
                    AppBackgroundView(
                        theme: effectiveTheme,
                        mode: .static
                    )
                    .frame(width: 52, height: 32)
                    .clipShape(RoundedRectangle(cornerRadius: 7))
                    .overlay {
                        RoundedRectangle(cornerRadius: 7)
                            .stroke(Color.Theme.hairline, lineWidth: 1)
                    }
                }
            }
            .buttonStyle(SettingsTileButtonStyle())
        }
    }

    private var accentSummary: String {
        "\(effectiveTheme.accent.category.title) · \(effectiveTheme.accent.title)"
    }

    private var backgroundSummary: String {
        let motionState: String
        switch effectiveTheme.background {
        case .graphiteGlass, .oledBlack:
            motionState = String(
                localized: "appearance.motion.static",
                defaultValue: "Static"
            )
        case .accentAurora, .cinemaNoir:
            motionState = String(
                localized: "appearance.motion.animated",
                defaultValue: "Animated"
            )
        }
        return "\(motionState) · \(effectiveTheme.background.title)"
    }
}

private struct AppearanceNavigationRow<Preview: View>: View {
    let icon: String
    let title: String
    let value: String
    @ViewBuilder let preview: () -> Preview

    var body: some View {
        HStack(spacing: 20) {
            Image(systemName: icon)
                .font(.title3)
                .frame(width: 34)
                .foregroundStyle(.tint)

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.body)
                    .fontWeight(.medium)
                Text(value)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()
            preview()
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
        }
        .padding(20)
        .contentShape(Rectangle())
    }
}
