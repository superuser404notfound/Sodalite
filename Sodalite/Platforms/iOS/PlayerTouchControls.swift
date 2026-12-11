import SwiftUI
import AetherEngine

/// Purpose-built touch controls for the iOS/iPadOS player. Custom, tinted, matching the tvOS look,
/// but designed for touch (no focus model): top bar (close + title), a bottom block with a drag
/// scrubber, a centered play/pause, and a tinted icon row whose items open compact tinted pickers.
/// Drives the shared PlayerViewModel directly; the screen gestures live in PlayerGestureCatcher below.
struct PlayerTouchControls: View {
    let viewModel: PlayerViewModel
    let onDismiss: () -> Void
    let tintColor: Color
    var episodeImageURL: (MediaItem) -> URL? = { _ in nil }
    var chapterThumbnail: (Int) async -> CGImage? = { _ in nil }
    /// Drawn between the top bar and the bottom block. Only the folded iPhone Duo panel fills it (with
    /// the subtitle lines); over the picture that space stays empty so the picture shows through.
    var centerContent: AnyView? = nil

    @State private var activePicker: PickerKind?
    @Environment(\.horizontalSizeClass) private var hSizeClass
    private var isPad: Bool { hSizeClass == .regular }

    private enum PickerKind: Identifiable {
        case audio, subtitle, secondarySubtitle, quality, speed, picture, episodes, chapters
        var id: Int { hashValue }
    }

    private var tint: Color { tintColor }

    /// Window-safe content width minus the given horizontal margin per side; UIKit truth, immune to
    /// the corrupt SwiftUI safe rect (see the fixed-width comment in body). nil (no window yet) lets
    /// .frame(width:) fall through to flexible layout.
    static func chromeContentWidth(margin: CGFloat) -> CGFloat? {
        let window = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
            ?? UIApplication.shared.connectedScenes
                .compactMap { ($0 as? UIWindowScene)?.windows.first }
                .first
        guard let window else { return nil }
        let insets = window.safeAreaInsets
        return max(0, window.bounds.width - insets.left - insets.right - margin * 2)
    }

    var body: some View {
        // No safe-area-aware constructs anywhere in here: this subtree sits in controlsOverlay's
        // absolute-geometry wrapper, which applies the window insets as plain padding, because the
        // AVKit hosting pipeline serves corrupt insets in portrait (Sodalite#15 portrait clip). The
        // bottom scrim lives in that wrapper for the same reason (it needs to full-bleed).
        ZStack {
            VStack(spacing: 0) {
                topBar
                if let centerContent {
                    centerContent
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    Spacer()
                }
                bottomBlock
            }
            // FIXED width instead of horizontal padding (Sodalite#15 portrait clip): inside AVKit,
            // flexible children balloon symmetrically into a corrupt safe rect for the first seconds
            // after open/rotation in portrait, regardless of node type (measured at every level).
            // The balloon stays centered on the screen, so a fixed-width child computed from UIKit
            // truth lands correctly in both the corrupt and the healthy state.
            .frame(width: Self.chromeContentWidth(margin: isPad ? 40 : 20))
            .padding(.vertical, isPad ? 28 : 14)

            if let picker = activePicker {
                // Tap-catching scrim that closes only the picker.
                Color.black.opacity(0.001)
                    .onTapGesture { activePicker = nil }
                pickerPanel(picker)
            }
        }
        .tint(tint)
        .foregroundStyle(.white)
        // Keep the controls up while a picker is open; re-arm the auto-hide when it closes.
        .onChange(of: activePicker) { _, newValue in
            viewModel.audioPanelOpen = newValue == .audio
            if newValue == nil { viewModel.scheduleControlsHide() }
            else { viewModel.cancelControlsHide() }
        }
        // The subtitle-delete confirmation dialog + error alert live on PlayerOverlayView's root, NOT
        // here: presentation modifiers are safe-area-aware, and any such node in this subtree re-applies
        // the corrupt portrait insets AVKit's hosting serves (Sodalite#15 portrait clip).
    }

    // MARK: - Top bar

    private var topBar: some View {
        HStack(alignment: .top, spacing: 12) {
            // Defer to the next runloop: dismissing the presenting modal synchronously from inside
            // this SwiftUI button (a child of that modal) leaves it half-closed (stream stops, modal
            // stays). Deferring lets the tap handler return first, then the dismiss completes.
            Button { DispatchQueue.main.async { onDismiss() } } label: {
                Image(systemName: "xmark")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(11)
                    .background(.ultraThinMaterial, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 3) {
                Text(titleText)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if let sub = subtitleText {
                    Text(sub)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.7))
                        .lineLimit(1)
                }
            }
            Spacer()
            // Right column: action buttons up top, format badge right-aligned underneath them (echoes
            // tvOS's free-floating top-right badge). Kept out of both the button row and the title's
            // metadata line, each of which the fixed-width badge starved on a narrow phone (it always
            // won its row and crushed whatever shared it).
            VStack(alignment: .trailing, spacing: 8) {
                HStack(spacing: 12) {
                    // The viewer's arrangement (Sodalite#194); the iPad has no rotation lock to show.
                    ForEach(controls.visibleControls(in: .topBar), id: \.self) { control in
                        topBarButton(control)
                    }
                }
                if viewModel.preferences.showPlayerClock || viewModel.videoFormat != .sdr {
                    HStack(spacing: 8) {
                        // Sodalite#251. The player hides the status bar, so this is the only clock. Under the
                        // buttons rather than beside them: there, a phone in portrait cut the title to a word.
                        if viewModel.preferences.showPlayerClock {
                            PlayerClockText()
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                                .fixedSize()
                        }
                        if viewModel.videoFormat != .sdr {
                            VideoFormatBadge(format: viewModel.videoFormat, compact: true)
                        }
                    }
                }
            }
        }
    }

    private var controls: PlayerControlsLayout { viewModel.preferences.playerControls }

    @ViewBuilder
    private func topBarButton(_ control: PlayerControl) -> some View {
        switch control {
        case .rotationLock where PlayerOrientation.isPhone:
            rotationLockButton
        case .childLock:
            childLockButton
        case .airPlay:
            // Auto-PiP (swipe-Home) is AVKit's own; no manual button (a custom AVPictureInPictureController
            // breaks AVKit's auto-PiP and can't survive backgrounding). AirPlay button for discoverability.
            AirPlayRouteButton(tint: .white)
                .frame(width: 44, height: 44)
                .background(.ultraThinMaterial, in: Circle())
        default:
            EmptyView()
        }
    }

    /// System-rotation-lock style toggle: open = follow device rotation, closed = pin the orientation
    /// the user is holding. Remembered across sessions (PlaybackPreferences.playerRotationLocked).
    /// The engaged lock fills the circle with the tint (Control Center pattern); the two padlock
    /// glyphs alone are too similar to read as an on/off state.
    private var rotationLockButton: some View {
        let locked = viewModel.preferences.playerRotationLocked
        return Button {
            if locked {
                viewModel.preferences.playerRotationLocked = false
                PlayerOrientation.follow()
            } else {
                viewModel.preferences.playerRotationLocked = true
                PlayerOrientation.lockToCurrent()
            }
        } label: {
            Image(systemName: locked ? "lock.rotation" : "lock.open.rotation")
                .font(.headline.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(
                    Circle().fill(locked ? AnyShapeStyle(tint) : AnyShapeStyle(.ultraThinMaterial))
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
    }

    /// Child lock: one tap disables all touch input (PlayerLockOverlay takes over). A plain lock.fill
    /// padlock; the rotation lock beside it is lock.rotation (with the circular arrow), so the two
    /// stay distinguishable. Released only by the hold-to-unlock control in the overlay.
    private var childLockButton: some View {
        Button {
            viewModel.lockInput()
        } label: {
            Image(systemName: "lock.fill")
                .font(.headline.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(Circle().fill(.ultraThinMaterial))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("player.lock.engage"))
    }

    private var titleLines: PlayerTitleLines { PlayerTitleLines(item: viewModel.item, spoilerPolicy: viewModel.spoilerPolicy) }

    private var titleText: String { titleLines.header }

    private var subtitleText: String? { titleLines.subtitle }

    // MARK: - Bottom block

    private var bottomBlock: some View {
        VStack(spacing: 14) {
            if viewModel.isScrubbing, let image = viewModel.scrubPreview.previewImage {
                Image(decorative: image, scale: 1.0)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(height: isPad ? 150 : 110)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.Theme.hairline, lineWidth: 1))
            }

            iconRow

            // A pre-roll plays under the movie's item: its scrubber and times would be the movie's (Sodalite#244).
            if !viewModel.isPlayingPreroll {
                scrubber
            }

            // Sodalite#104: the same programme framing the ten-foot bar carries, in the type scale
            // this one already gives its two time slots. Both read one implementation.
            if viewModel.isLiveSession {
                LiveRailLabels(viewModel: viewModel)
                LiveNextUpLine(viewModel: viewModel)
            }

            HStack {
                // A live session has no elapsed time worth reading and no remaining time at all,
                // so the two slots carry the live vocabulary the tvOS bar uses: the distance from
                // the edge on the left, the LIVE pill on the right. They used to print seconds
                // since the tune and a permanent -00:00 (Sodalite#104).
                Text(viewModel.isLiveSession ? viewModel.livePositionLabel : viewModel.currentTime)
                    .font(.caption).monospacedDigit().foregroundStyle(.white.opacity(0.75))
                    .opacity(viewModel.isPlayingPreroll ? 0 : 1)
                Spacer()
                Button { viewModel.togglePlayPause() } label: {
                    Image(systemName: viewModel.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 30, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 60, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Spacer()
                if viewModel.isLiveSession {
                    liveBadge
                } else {
                    Text(viewModel.remainingTime)
                        .font(.caption).monospacedDigit().foregroundStyle(.white.opacity(0.75))
                        .opacity(viewModel.isPlayingPreroll ? 0 : 1)
                }
            }

            // Sodalite#251: its own line under the remaining time. Beside it, the wider right label
            // would push the play button off centre. The line holds its room while there is no
            // estimate (a pre-roll, the last second), so the controls above it do not jump.
            if viewModel.preferences.showPlayerClock, !viewModel.isLiveSession {
                HStack {
                    Spacer()
                    PlayerEndTimeText(viewModel: viewModel, reservesSpace: true)
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.6))
                }
                .padding(.top, -10)
            }
        }
    }

    // MARK: - Icon row

    // FlowLayout, not HStack: eight fixed 44pt targets with 20pt gaps need 492pt and the portrait
    // chrome is 362pt, so the row clipped at both edges. Balanced so a wrap never leaves one lonely
    // icon under a full row. Landscape and iPad still measure to a single row.
    private var iconRow: some View {
        FlowLayout(alignment: .center, spacing: isPad ? 28 : 20, balanced: true) {
            // The prompts lead, outside the viewer's arrangement, as on tvOS (Sodalite#194).
            if viewModel.isLiveSession && !viewModel.isAtLiveEdge {
                returnToLiveButton
            }
            if viewModel.activeSkipSegment != nil {
                iconButton("forward.end.fill") { viewModel.skipActiveSegment() }
            }
            // One list for both session kinds: the touch bar has never had a live row of its own.
            // None of them during a pre-roll: tracks, chapters, quality and Restart all act on the movie.
            if !viewModel.isPlayingPreroll {
                ForEach(controls.visibleControls(in: .transport), id: \.self) { control in
                    iconRowButton(control)
                }
            }
        }
    }

    @ViewBuilder
    private func iconRowButton(_ control: PlayerControl) -> some View {
        switch control {
        case .restart where !viewModel.isLiveSession:
            iconButton("arrow.counterclockwise") { viewModel.restartFromBeginning() }
                .accessibilityLabel(Text("player.restart"))
        case .episodes where viewModel.seasonEpisodes.count > 1:
            iconButton("list.bullet") { activePicker = .episodes }
        // Gated on chapter data alone (it used to vanish on any series episode), and on a split-bar
        // glyph so it never reads as the episode list it can now stand next to.
        case .chapters where viewModel.chapters.count > 1:
            iconButton("rectangle.split.3x1") { activePicker = .chapters }
        case .audio where !viewModel.displayAudioTracks.isEmpty:
            iconButton("speaker.wave.2") { activePicker = .audio }
        case .subtitles where !viewModel.displaySubtitleStreams.isEmpty || viewModel.supportsSubtitleSearch:
            iconButton("captions.bubble") { activePicker = .subtitle }
        case .quality where viewModel.supportsQualityChoice:
            iconButton("dial.medium") { activePicker = .quality }
        case .speed:
            iconButton("gauge.with.needle") { activePicker = .speed }
        // Sodalite#156: picture mode sets videoGravity on this device's layer, which nobody is
        // looking at while the picture plays on a receiver or an external display.
        case .picture where ExternalPlaybackPresentation.localPictureControlsApply(
            destination: viewModel.externalPlaybackDestination):
            iconButton(pictureIcon) { activePicker = .picture }
        case .upscaling where viewModel.upscaleToggleState != nil:
            iconButton(viewModel.upscaleChipIcon, active: viewModel.upscaleToggleState != .off) {
                viewModel.toggleUpscaling()
            }
            .accessibilityLabel(Text(viewModel.upscaleChipLabel))
        case .stats:
            iconButton("info.circle", active: viewModel.showStatsOverlay) {
                viewModel.showStatsOverlay.toggle()
            }
        default:
            EmptyView()
        }
    }

    private func iconButton(_ systemImage: String, active: Bool = false, action: @escaping () -> Void) -> some View {
        Button { action(); viewModel.showControlsTemporarily() } label: {
            Image(systemName: systemImage)
                .font(.title3)
                .foregroundStyle(active ? tint : .white)
                .frame(width: 44, height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// The same pill the tvOS bar carries, in this bar's metrics.
    private var liveBadge: some View {
        LiveBadge(isAtLiveEdge: viewModel.isAtLiveEdge, horizontalPadding: 10, verticalPadding: 5)
    }

    /// The affordance tvOS offers as a focusable pill, with its label: a bare glyph in a row of
    /// eight is not something anyone finds while the channel sits thirty seconds behind live.
    private var returnToLiveButton: some View {
        Button {
            viewModel.returnToLiveEdge()
            viewModel.showControlsTemporarily()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "forward.end.alt.fill")
                    .font(.subheadline)
                Text("livetv.returnToLive")
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .frame(height: 40)
            .background(Capsule().fill(.tint))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private var pictureIcon: String {
        switch viewModel.pictureMode {
        case .original: return "rectangle.ratio.16.to.9"
        case .fit: return "arrow.left.and.right.square"
        case .fill: return "rectangle.expand.vertical"
        }
    }

    // MARK: - Scrubber

    private var scrubber: some View {
        GeometryReader { geo in
            let width = geo.size.width
            // Sodalite#104: on live the rail is a FIXED span of time ending at the live edge, and
            // what this session actually holds is drawn on it rather than used as its scale. Both
            // numbers come from the view model, so this bar and the tvOS one cannot drift apart.
            let live = viewModel.isLiveSession
            let frac = CGFloat(live ? viewModel.liveDisplayedProgress : viewModel.displayedProgress)
            let knobX = max(0, min(width, width * frac))
            let bufferedX = max(0, min(width, width * CGFloat(viewModel.bufferedProgress)))
            let rail = viewModel.liveRail
            let availableX = max(0, min(width, width * CGFloat(rail.availableFrom)))
            let edgeX = max(0, min(width, width * CGFloat(rail.liveEdge)))
            let fillFrom = live ? availableX : 0
            ZStack(alignment: .leading) {
                Capsule().fill(live ? Color.Theme.trackOnScrim : .white.opacity(0.25))
                    .frame(height: 6)
                if live {
                    // Before the recording starts: darkened, because a translucent white over the
                    // track composites brighter and would say the opposite of "you do not have this".
                    if availableX > 0 {
                        Capsule().fill(.black.opacity(0.55)).frame(width: availableX, height: 6)
                    }
                    // Recorded and not yet watched.
                    if edgeX > knobX {
                        Capsule().fill(.white.opacity(0.4))
                            .frame(width: edgeX - knobX, height: 6)
                            .offset(x: knobX)
                    }
                } else if bufferedX > knobX {
                    Capsule().fill(.white.opacity(0.4)).frame(width: bufferedX, height: 6)
                }
                if live {
                    // Quarter-hour marks, above the track and below the watched fill so they melt
                    // into the tint behind the playhead, as the chapter ticks do on a stored title.
                    ForEach(viewModel.liveRailBlock.quarterHourFractions, id: \.self) { fraction in
                        Capsule().fill(.white.opacity(0.55))
                            .frame(width: 2, height: 10)
                            .offset(x: width * CGFloat(fraction) - 1)
                    }
                }
                Capsule().fill(tint)
                    .frame(width: max(0, knobX - fillFrom), height: 6)
                    .offset(x: fillFrom)
                if live {
                    // The live edge where it actually is inside the block.
                    Capsule().fill(tint).frame(width: 3, height: 14)
                        .offset(x: min(edgeX, width - 3))
                }
                Circle().fill(tint)
                    .frame(width: viewModel.isScrubbing ? 22 : 16, height: viewModel.isScrubbing ? 22 : 16)
                    .offset(x: knobX - (viewModel.isScrubbing ? 11 : 8))
                    .shadow(color: .black.opacity(0.4), radius: 3, y: 1)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        viewModel.scrub(toFraction: Float(max(0, min(1, value.location.x / max(width, 1)))))
                    }
                    .onEnded { _ in viewModel.commitScrub() }
            )
            .animation(.easeInOut(duration: 0.15), value: viewModel.isScrubbing)
        }
        .frame(height: 28)
    }

    // MARK: - Picker panel

    private func pickerPanel(_ picker: PickerKind) -> some View {
        let panelRows = rows(for: picker)
        let hasThumbs = panelRows.contains { $0.imageURL != nil || $0.chapterIndex != nil }
        let rowHeight: CGFloat = hasThumbs ? 56 : 44
        return VStack {
            Spacer()
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(panelRows.enumerated()), id: \.offset) { _, row in
                        if let step = row.stepper {
                            stepperRow(row, step: step, height: rowHeight)
                        } else {
                            HStack(spacing: 0) {
                                Button {
                                    if let submenu = row.opensSubmenu {
                                        activePicker = submenu
                                    } else {
                                        row.action()
                                        activePicker = nil
                                    }
                                } label: {
                                    HStack(spacing: 12) {
                                        thumbnail(for: row)
                                        Text(row.label)
                                            .foregroundStyle(row.isActive ? tint : .white)
                                            .lineLimit(1)
                                        Spacer()
                                        if row.isActive {
                                            Image(systemName: "checkmark").foregroundStyle(tint)
                                        }
                                    }
                                    .padding(.horizontal, 14)
                                    .frame(height: rowHeight)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .disabled(!row.isEnabled)
                                .opacity(row.isEnabled ? 1 : 0.4)

                                if let deleteIndex = row.deleteStreamIndex {
                                    Button {
                                        activePicker = nil
                                        viewModel.requestSubtitleDeletion(streamIndex: deleteIndex)
                                    } label: {
                                        Image(systemName: "trash")
                                            .foregroundStyle(Color.Theme.destructive)
                                            .frame(width: 44, height: rowHeight)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
            }
            // Size to content (capped) so a 2-track audio menu is not a tall empty panel.
            .frame(maxHeight: min(CGFloat(panelRows.count) * rowHeight, 280))
            .frame(maxWidth: hasThumbs ? (isPad ? 520 : 420) : (isPad ? 420 : 320))
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.Theme.panelEdge, lineWidth: 1))
            .padding(.bottom, isPad ? 150 : 120)
        }
        .transition(.opacity)
    }

    private func stepperRow(_ row: PickerRow, step: @escaping (Int) -> Void, height: CGFloat) -> some View {
        HStack(spacing: 0) {
            stepButton("minus", steps: -1, step: step, height: height)
            Button(action: row.action) {
                Text(row.label)
                    .foregroundStyle(.white)
                    .monospacedDigit()
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, minHeight: height)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            stepButton("plus", steps: 1, step: step, height: height)
        }
    }

    private func stepButton(_ symbol: String, steps: Int, step: @escaping (Int) -> Void,
                            height: CGFloat) -> some View {
        Button { step(steps) } label: {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .frame(width: 52, height: height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func thumbnail(for row: PickerRow) -> some View {
        if let url = row.imageURL {
            AsyncCachedImage(url: url) { image in
                image.resizable().aspectRatio(contentMode: .fill)
            } placeholder: {
                Color.white.opacity(0.1)
            }
            .frame(width: 64, height: 38)
            .clipShape(RoundedRectangle(cornerRadius: 6))
        } else if let idx = row.chapterIndex {
            ChapterThumb(index: idx, load: chapterThumbnail)
                .frame(width: 64, height: 38)
                .clipShape(RoundedRectangle(cornerRadius: 6))
        }
    }

    private struct PickerRow {
        let label: String
        let isActive: Bool
        var imageURL: URL? = nil
        var chapterIndex: Int? = nil
        var opensSubmenu: PickerKind? = nil
        /// Non-nil on a deletable (external/downloaded) subtitle row: shows a trailing trash button.
        var deleteStreamIndex: Int? = nil
        /// A stepper row (subtitle timing, the audio shaping settings): minus and plus call this with
        /// -1 / +1, the label runs `action`, the panel stays.
        var stepper: ((Int) -> Void)? = nil
        /// Shown dimmed and untappable (Fill (Auto) where it would change nothing, Sodalite#118).
        var isEnabled = true
        let action: () -> Void
    }

    private func rows(for picker: PickerKind) -> [PickerRow] {
        switch picker {
        case .audio:
            return viewModel.audioMenuRows.map { row in
                switch row {
                case .track(let id):
                    return PickerRow(label: viewModel.audioMenuLabel(for: row),
                                     isActive: id == viewModel.activeAudioIndex) {
                        viewModel.selectAudioTrack(id: id, userInitiated: true)
                    }
                case .speakers, .dialogue, .nightMode, .delay:
                    return PickerRow(label: viewModel.audioMenuLabel(for: row), isActive: false,
                                     stepper: { viewModel.stepAudioSetting(row, by: $0) }) {
                        viewModel.cycleAudioSetting(row)
                    }
                }
            }
        case .subtitle:
            var rows: [PickerRow] = []
            // Secondary entry at the top, matching the tvOS dropdown header.
            if !viewModel.secondarySubtitleCandidates.isEmpty {
                let secondaryLabel: String
                if let sidx = viewModel.activeSecondarySubtitleIndex,
                   let stream = viewModel.secondarySubtitleCandidates.first(where: { $0.index == sidx }) {
                    secondaryLabel = String(format: String(localized: "player.subtitle.secondary.value", defaultValue: "Secondary: %@"),
                                            TrackDisplayFormatter.subtitleStreamDisplayName(for: stream))
                } else {
                    secondaryLabel = String(localized: "player.subtitle.secondary.none", defaultValue: "Secondary: Off")
                }
                rows.append(PickerRow(label: secondaryLabel,
                                      isActive: viewModel.activeSecondarySubtitleIndex != nil,
                                      opensSubmenu: .secondarySubtitle) {})
            }
            rows.append(PickerRow(label: String(localized: "player.subtitles.off", defaultValue: "Off"),
                                  isActive: viewModel.activeSubtitleIndex == nil) {
                viewModel.selectSubtitleTrack(id: nil, userInitiated: true)
            })
            rows += viewModel.displaySubtitleStreams.map { stream in
                PickerRow(label: TrackDisplayFormatter.subtitleStreamDisplayName(for: stream),
                          isActive: stream.index == viewModel.activeSubtitleIndex,
                          deleteStreamIndex: stream.isExternal == true ? stream.index : nil) {
                    viewModel.selectSubtitleTrack(id: stream.index, userInitiated: true)
                }
            }
            if viewModel.supportsSubtitleOffset {
                rows.append(PickerRow(
                    label: String(format: String(localized: "player.subtitle.offset.value", defaultValue: "Timing: %@"),
                                  PlaybackSettingsView.formatSubtitleDelay(viewModel.itemSubtitleOffset)),
                    isActive: false,
                    stepper: { viewModel.stepSubtitleOffset(by: $0) }) {
                    viewModel.setSubtitleOffset(0)
                })
            }
            if viewModel.supportsSubtitleSearch {
                rows.append(PickerRow(label: String(localized: "player.subtitle.searchOnline", defaultValue: "Search online..."), isActive: false) {
                    viewModel.presentSubtitleSearch()
                })
            }
            return rows
        case .secondarySubtitle:
            var rows: [PickerRow] = [
                PickerRow(label: String(localized: "player.subtitles.off", defaultValue: "Off"),
                          isActive: viewModel.activeSecondarySubtitleIndex == nil) {
                    viewModel.selectSecondarySubtitleTrack(id: nil)
                }
            ]
            rows += viewModel.secondarySubtitleCandidates.map { stream in
                PickerRow(label: TrackDisplayFormatter.subtitleStreamDisplayName(for: stream),
                          isActive: stream.index == viewModel.activeSecondarySubtitleIndex) {
                    viewModel.selectSecondarySubtitleTrack(id: stream.index)
                }
            }
            return rows
        case .quality:
            return viewModel.pickerQualities.map { quality in
                let title = String(localized: String.LocalizationValue(quality.titleKey))
                let label = viewModel.qualityPickerHint(quality).map { "\(title) · \($0)" } ?? title
                return PickerRow(label: label, isActive: quality == viewModel.displayedStreamingQuality) {
                    viewModel.selectStreamingQuality(quality)
                }
            }
        case .speed:
            return PlayerViewModel.speedOptions.indices.map { idx in
                PickerRow(label: TransportBar.speedLabel(for: idx),
                          isActive: idx == viewModel.activeSpeedIndex) {
                    viewModel.selectSpeed(index: idx)
                }
            }
        case .picture:
            // Greyed out, like tvOS and the Mac. The active row stays tappable so the panel can close on it.
            return PictureChoice.all.map { choice in
                let isActive = choice == viewModel.activePictureChoice
                return PickerRow(label: viewModel.pictureChoiceTitle(choice), isActive: isActive,
                                 isEnabled: isActive || viewModel.isPictureChoiceEnabled(choice)) {
                    viewModel.selectPictureChoice(choice)
                }
            }
        case .episodes:
            return viewModel.seasonEpisodes.enumerated().map { idx, ep in
                PickerRow(label: viewModel.spoilerPolicy.displayName(of: ep), isActive: ep.id == viewModel.item.id, imageURL: episodeImageURL(ep)) {
                    Task { await viewModel.selectEpisode(at: idx) }
                }
            }
        case .chapters:
            let active = viewModel.activeChapterIndex
            return viewModel.chapters.enumerated().map { idx, chapter in
                let name = chapter.name.flatMap { $0.isEmpty ? nil : $0 }
                    ?? String(localized: "player.chapter.fallback", defaultValue: "Chapter \(idx + 1)")
                return PickerRow(label: name, isActive: idx == active, chapterIndex: idx) {
                    viewModel.selectChapter(at: idx)
                }
            }
        }
    }
}

/// Lazily loads a chapter thumbnail (async CGImage from the session FrameExtractor) for a picker row.
private struct ChapterThumb: View {
    let index: Int
    let load: (Int) async -> CGImage?
    @State private var image: CGImage?

    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 1.0).resizable().aspectRatio(contentMode: .fill)
            } else {
                Color.white.opacity(0.1)
            }
        }
        .task(id: index) { image = await load(index) }
    }
}
