import SwiftUI
import Combine
import AetherEngine
import SwiftAssRenderer
#if os(macOS)
import AppKit
#endif

/// Renders subtitle cues at the current playback time. Text cues draw as
/// a styled box; image cues (PGS/DVB/HDMV) draw as bitmaps at normalised
/// positions (multiple can overlap). When `assRenderer` is non-nil the cue
/// pipeline is bypassed entirely: swift-ass-renderer draws the frame with
/// authored fonts/colors/positioning, so user styling/offset prefs don't apply.
struct SubtitleOverlayView: View {
    let cues: [SubtitleCue]
    let currentTime: Double
    /// Walk-back bound for active-cue lookup: longest cue duration in `cues`.
    let maxCueDuration: Double
    /// Secondary companion track cues (issue #47), text-only, rendered ABOVE primary.
    let secondaryCues: [SubtitleCue]
    let secondaryMaxCueDuration: Double
    let fontSize: PlaybackPreferences.SubtitleFontSize
    /// Foreground colour for text cues; bitmap cues bake colour from source and ignore it.
    let textColor: PlaybackPreferences.SubtitleColor
    let background: PlaybackPreferences.SubtitleBackground
    /// 0...1 for text cues (glyphs with their outline or shadow) and for the box behind them.
    var textOpacity: Double = 1
    var boxOpacity: Double = 0.6
    /// The box style with a drop shadow on its text as well.
    var boxShadow: Bool = false
    /// Timing offset in seconds applied to both text and image cues. Positive = subs later.
    let delaySeconds: Double
    /// Vertical position. `default` preserves historical text baseline (height − 100) and
    /// source-baked bitmap position; other cases anchor to a fraction of overlay height
    /// from the bottom and shift bitmap cues by the same delta, so one dial works for both.
    let verticalPosition: PlaybackPreferences.SubtitleVerticalPosition
    /// Subtitle font; only affects text cues (bitmap cues are pre-rendered by source decoder).
    let font: PlaybackPreferences.SubtitleFont
    let weight: PlaybackPreferences.SubtitleWeight
    /// While player chrome is visible, text cues snap to a fixed clearance above the UI
    /// (user vertical position is overridden); bitmap cues keep source-baked layout.
    let controlsVisible: Bool
    /// Non-nil exactly while an embedded ASS/SSA track is active AND swift-ass-renderer initialized.
    let assRenderer: AssSubtitlesRenderer?
    /// Reload pre-announcements from the ASS coordinator (see `ASSFrameHostView`'s nil suppression).
    let assReloadSignal: PassthroughSubject<ASSRenderCoordinator.ReloadPhase, Never>
    /// Lowercased active subtitle codec ("ass"/"ssa"/"subrip"/...); drives the raw-event-line
    /// stripper for the fallback where an ASS track is active but the styled renderer bailed.
    let activeSubtitleCodec: String?
    /// Same gate for the secondary track: under `preserveASSMarkup` its ASS cues are raw event lines too.
    var secondarySubtitleCodec: String? = nil

    /// While a secondary track is selected, the primary renders through the plain-text overlay
    /// (not libass) so both lines stack without overlap; libass positions ASS primaries opaquely
    /// so the secondary cannot reliably go above it (issue #47). Full ASS styling returns when off.
    let hasSecondaryTrack: Bool
    /// The picture's presented shape (coded size with the pixel aspect applied); .zero falls back to
    /// full-bounds layout.
    var videoSize: CGSize = .zero
    /// Display-width multiplier of the source's pixels. A bitmap canvas is in the video's coded
    /// pixels (engine contract, AE#993), so it widens by the same factor the picture does.
    var pixelAspect: CGFloat = 1
    /// Which rectangle the picture actually occupies. `.fill` draws the video `.resizeAspectFill`,
    /// so the picture covers the surface and overflows it; cues placed against the picture have to
    /// follow it there instead of staying on the aspect-fit band the video would occupy in
    /// `.original` (#120).
    /// The part of the picture Fill zooms to cover the screen, nil for Original (Sodalite#118).
    var fillArea: CGRect? = nil
    /// Whether that area covers the screen (Fill) or fits it (Fit, Sodalite#271).
    var fillScaling: PictureScaling = .cover
    /// Which share of the cues this instance draws. A folded iPhone Duo splits them over two
    /// instances: everything bound to the picture stays on it, the plain text lines move below the fold.
    var role: Role = .all

    enum Role {
        /// Every cue, on the picture.
        case all
        /// Bitmaps, styled ASS and text cues that carry their own placement; the shared text stack is
        /// drawn by a `.textStackOnly` instance elsewhere.
        case pictureBound
        /// Only the shared bottom stack of plain text lines, centred in this view's frame.
        case textStackOnly
    }

    /// Fixed bottom inset for text cues while controls are visible, above the 300 pt gradient band.
    private static let controlsVisibleBottomInset: CGFloat = 280

    /// A primary text line to render: plain (user-pref colour) or coloured runs (#107 teletext).
    private enum RenderLine: Identifiable {
        case plain(id: Int, text: String)
        case rich(id: Int, runs: [SubtitleTextRun])
        var id: Int { switch self { case .plain(let id, _): return id; case .rich(let id, _): return id } }
    }

    private func color(_ c: SubtitleColor) -> Color {
        Color(red: Double(c.r) / 255, green: Double(c.g) / 255, blue: Double(c.b) / 255)
    }

    var body: some View {
        // libass styling used ONLY without a secondary track; with one the primary
        // falls back to the plain-text overlay so both share one stack (issue #47).
        if role == .textStackOnly {
            if assRenderer == nil || hasSecondaryTrack {
                GeometryReader { geo in
                    textCues(in: geo.size, safeAreaInsets: EdgeInsets())
                }
                .allowsHitTesting(false)
            }
        } else if let assRenderer, !hasSecondaryTrack {
            // Same pin as the bitmap layer: AVKit's invisible chrome widens contentOverlayView's
            // safe-area insets around an audio-switch reload, and the libass canvas follows the
            // bounds, so every line was redrawn on a shorter canvas, mid-screen and resized.
            GeometryReader { geo in
                // libass scales PlayResX/Y onto its canvas per axis, so the canvas has to be the
                // picture, not the screen: on a portrait iPhone the screen-sized canvas stretched
                // every glyph tall and narrow and sat the lines under the bottom bar.
                let rect = Self.assCanvasRect(videoSize: videoSize, in: geo.size, fillArea: fillArea,
                                              scaling: fillScaling)
                ASSRenderedSubtitles(
                    renderer: assRenderer,
                    reloadSignal: assReloadSignal,
                    currentOffset: currentTime - delaySeconds
                )
                // The host binds its renderer once, at creation. An audio switch or the next
                // episode swaps the renderer without a nil in between, and the kept host went on
                // drawing the freed one while the new one never got a canvas (#234).
                .id(ObjectIdentifier(assRenderer))
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
        } else {
            cueOverlay
        }
    }

    private var cueOverlay: some View {
        ZStack {
            // Bitmap cues MUST lay out against a stable full-screen rect, not the
            // safe-area-inset rect: an audio-track switch reloads AVKit and transiently
            // grows safe-area insets, collapsing the GeometryReader height and squishing
            // the cue. `.ignoresSafeArea()` pins this layer to full screen; engine
            // normalized positions are plane-relative and map onto it correctly.
            GeometryReader { geo in
                Color.clear
                    .overlay(alignment: .topLeading) {
                        ForEach(activeCues(in: cues, maxDuration: maxCueDuration), id: \.id) { cue in
                            if case .image(let image) = cue.body {
                                imageOverlay(image, in: geo.size)
                            }
                        }
                    }
            }
            .ignoresSafeArea()

            // Text cues share ONE bottom-anchored stack so secondary sits above primary
            // regardless of wrap count (a fixed offset fails on a 2-line primary).
            #if os(tvOS)
            // Laid out inside the window's safe area, not the overlay's: AVKit's invisible chrome
            // widens contentOverlayView's insets around an audio-switch reload, which lifted every
            // line by that amount for a few seconds. The window's insets are the resting values,
            // so the settled position is unchanged.
            GeometryReader { geo in
                let insets = Self.windowSafeAreaInsets
                let size = CGSize(width: max(0, geo.size.width - insets.leading - insets.trailing),
                                  height: max(0, geo.size.height - insets.top - insets.bottom))
                textCues(in: size, safeAreaInsets: insets)
                    .frame(width: size.width, height: size.height)
                    .position(x: insets.leading + size.width / 2, y: insets.top + size.height / 2)
            }
            .ignoresSafeArea()
            #else
            GeometryReader { geo in
                textCues(in: geo.size, safeAreaInsets: geo.safeAreaInsets)
            }
            #endif
        }
        .allowsHitTesting(false)
    }

    #if os(tvOS)
    private static var windowSafeAreaInsets: EdgeInsets {
        let window = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
        let i = window?.safeAreaInsets ?? .zero
        return EdgeInsets(top: i.top, leading: i.left, bottom: i.bottom, trailing: i.right)
    }
    #endif

    private func textCues(in size: CGSize, safeAreaInsets: EdgeInsets) -> some View {
        Color.clear
            .overlay(alignment: .topLeading) {
                let activePrimary = activeCues(in: cues, maxDuration: maxCueDuration)
                // A cue that asks for its own spot (AetherEngine #233: teletext pages,
                // WebVTT cue settings, ASS `\an`/`\pos`) leaves the shared stack and is
                // drawn where it asked. That also keeps it clear of the secondary track
                // by construction, which is what the stack exists to guarantee (#47).
                let placedCues = activePrimary.filter { $0.placement != nil && renderLine(for: $0) != nil }
                let primaryRenderLines: [RenderLine] = activePrimary.compactMap { cue in
                    cue.placement == nil ? renderLine(for: cue) : nil
                }
                let secondaryLines: [String] = activeCues(in: secondaryCues, maxDuration: secondaryMaxCueDuration).compactMap { cue in
                    guard case .text(let raw) = cue.body else { return nil }
                    let display = isASSSecondaryActive ? strippedASSText(raw) : raw
                    return display.isEmpty ? nil : display
                }
                if role == .textStackOnly {
                    if !primaryRenderLines.isEmpty || !secondaryLines.isEmpty {
                        centredStack(primary: primaryRenderLines, secondary: secondaryLines, in: size)
                    }
                } else if role == .all, !primaryRenderLines.isEmpty || !secondaryLines.isEmpty {
                    stackedText(
                        primary: primaryRenderLines,
                        secondary: secondaryLines,
                        in: size,
                        safeAreaInsets: safeAreaInsets
                    )
                }
                if role != .textStackOnly {
                    ForEach(placedCues, id: \.id) { cue in
                        placedText(cue, in: size)
                    }
                }
            }
    }

    /// True while the selected stream is ASS/SSA. In the cue path (styled renderer nil) the
    /// cue text bodies are still RAW event lines (`ReadOrder,Layer,...,Text`), stripped before display.
    private var isASSTrackActive: Bool {
        activeSubtitleCodec == "ass" || activeSubtitleCodec == "ssa"
    }

    private var isASSSecondaryActive: Bool {
        secondarySubtitleCodec == "ass" || secondarySubtitleCodec == "ssa"
    }

    /// Fallback when the styled renderer is unavailable: raw event lines
    /// must never reach the screen. Mirrors the engine's cleanASSBody.
    private func strippedASSText(_ raw: String) -> String {
        var lines: [String] = []
        for line in raw.split(separator: "\n") {
            // ReadOrder,Layer,Style,Name,MarginL,MarginR,MarginV,Effect,Text
            // Integer ReadOrder gate so clean sidecar text with 8+ commas isn't truncated.
            let fields = line.split(separator: ",", maxSplits: 8, omittingEmptySubsequences: false)
            guard fields.count == 9, Int(fields[0]) != nil else { lines.append(String(line)); continue }
            var text = String(fields[8])
            text = text.replacingOccurrences(of: "\\N", with: "\n")
            text = text.replacingOccurrences(of: "\\n", with: "\n")
            text = text.replacingOccurrences(of: "\\h", with: " ")
            text = text.replacingOccurrences(of: "\\{[^}]*\\}", with: "", options: .regularExpression)
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { lines.append(trimmed) }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Text branch

    /// Point size and wrap width for text cues, shared by the stack and by placed cues so a cue
    /// does not change size depending on whether it carries a placement.
    private func textMetrics(in size: CGSize) -> (pointSize: CGFloat, maxWidth: CGFloat) {
        #if os(iOS)
        // 28pt is tuned for the ~1920pt-wide 10-foot tvOS screen; at iPhone/iPad sizes it reads far too
        // large (issue #14). /68 keeps the tvOS proportion (28/1920) at every width, so a wired external
        // display still lands on the cap and matches tvOS exactly, while phone/iPad shrink accordingly.
        // Floor is a hand-held legibility bound (portrait is far below the proportional size).
        let maxWidth = max(0, size.width - 120)
        let basePoints = min(28, max(12, size.width / 68))
        #else
        let maxWidth = max(0, size.width - 240)
        let basePoints: CGFloat = 28
        #endif
        return (basePoints * fontSize.scale, maxWidth)
    }

    /// Cue to renderable line, or nil when there is nothing to draw (empty body, bitmap cue).
    private func renderLine(for cue: SubtitleCue) -> RenderLine? {
        switch cue.body {
        case .richText(let runs):
            return runs.isEmpty ? nil : .rich(id: cue.id, runs: runs)
        case .text(let raw):
            let display = isASSTrackActive ? strippedASSText(raw) : raw
            return display.isEmpty ? nil : .plain(id: cue.id, text: display)
        case .image:
            return nil
        }
    }

    /// Render text cues as one bottom-anchored stack (secondary on top, primary below) so the
    /// secondary never overlaps a multi-line primary (the old fixed `pointSize * 2.4` lift did).
    private func stackedText(
        primary: [RenderLine],
        secondary: [String],
        in size: CGSize,
        safeAreaInsets: EdgeInsets
    ) -> some View {
        let (pointSize, maxWidth) = textMetrics(in: size)
        let placement = textBottomPlacement(in: size, safeAreaInsets: safeAreaInsets)
        return VStack(spacing: 10) {
            ForEach(Array(secondary.enumerated()), id: \.offset) { _, line in
                styledText(line, pointSize: pointSize)
            }
            ForEach(primary) { line in
                switch line {
                case .plain(_, let text): styledText(text, pointSize: pointSize)
                case .rich(_, let runs): styledRuns(runs, pointSize: pointSize)
                }
            }
        }
        .frame(maxWidth: maxWidth)
        .padding(.bottom, placement.padding)
        .frame(width: size.width, height: size.height, alignment: .bottom)
        .offset(y: placement.offsetBelowSafeArea)
        .transition(.opacity)
    }

    /// The stack as drawn below the fold of an iPhone Duo: the same lines and styling, centred in a
    /// band of its own instead of anchored above the picture's bottom edge.
    private func centredStack(primary: [RenderLine], secondary: [String], in size: CGSize) -> some View {
        let (pointSize, _) = textMetrics(in: size)
        return VStack(spacing: 6) {
            ForEach(Array(secondary.enumerated()), id: \.offset) { _, line in
                styledText(line, pointSize: pointSize)
            }
            ForEach(primary) { line in
                switch line {
                case .plain(_, let text): styledText(text, pointSize: pointSize)
                case .rich(_, let runs): styledRuns(runs, pointSize: pointSize)
                }
            }
        }
        .frame(maxWidth: max(0, size.width - 40))
        .frame(width: size.width, height: size.height)
        .transition(.opacity)
    }

    /// Bottom-of-text-block distance from screen bottom as `(padding, offsetBelowSafeArea)`.
    /// `size` is safe-area-reduced (~60 pt vertically), so positions near the screen bottom
    /// bleed past the safe area into the letterbox via `.offset(y:)`; higher ones use padding.
    /// Fractions are taken against FULL screen height (not `size.height`, which put "Bottom
    /// Edge" ~70 pt up, above the letterbox); default keeps the historical ~80 pt gap.
    private func textBottomPlacement(in size: CGSize, safeAreaInsets: EdgeInsets) -> (padding: CGFloat, offsetBelowSafeArea: CGFloat) {
        if controlsVisible {
            return (Self.controlsVisibleBottomInset, 0)
        }
        if let fraction = verticalPosition.fractionFromBottom {
            let fullScreenHeight = size.height + safeAreaInsets.top + safeAreaInsets.bottom
            let desiredAboveScreenBottom = fullScreenHeight * CGFloat(fraction)
            let safeBottom = safeAreaInsets.bottom
            if desiredAboveScreenBottom >= safeBottom {
                return (desiredAboveScreenBottom - safeBottom, 0)
            }
            return (0, safeBottom - desiredAboveScreenBottom)
        }
        return (80, 0)
    }

    /// A cue drawn where it asked to be (AetherEngine #233), instead of in the shared bottom
    /// stack. Positioned like a bitmap cue: against the aspect-fit video band rather than the
    /// screen, and carrying the same vertical-position delta the user's dial gives bitmaps. The
    /// styling is identical to the stack's, since placement is geometry and not appearance.
    @ViewBuilder
    private func placedText(_ cue: SubtitleCue, in size: CGSize) -> some View {
        if let placement = cue.placement, let line = renderLine(for: cue) {
            let (pointSize, maxWidth) = textMetrics(in: size)
            let offset = Self.placedOffset(
                placement: placement,
                in: Self.videoRect(videoSize: videoSize, in: size,
                                   fillArea: fillArea, scaling: fillScaling),
                container: size,
                margin: Self.placedMargin,
                verticalShift: bitmapVerticalShift(in: size),
                // Unlike a bitmap cue, a placed text cue still gets out of the chrome's way: on
                // teletext every cue carries a placement, so leaving them put would hide the
                // whole track behind the transport bar. Absent the chrome the limit is still the
                // bottom edge, since under `.fill` the picture runs past it (#120).
                bottomLimit: controlsVisible ? size.height - Self.controlsVisibleBottomInset : size.height,
                topLimit: 0)
            Group {
                switch line {
                case .plain(_, let text): styledText(text, pointSize: pointSize)
                case .rich(_, let runs): styledRuns(runs, pointSize: pointSize)
                }
            }
            .frame(maxWidth: maxWidth)
            .frame(width: size.width, height: size.height,
                   alignment: Self.placedAlignment(placement.alignment))
            .offset(x: offset.width, y: offset.height)
            .transition(.opacity)
        }
    }

    /// Edge inset for a placed cue with no `\pos`. Matches the stack's default bottom gap, so an
    /// `\an2` cue sits exactly where an unplaced one would.
    private static let placedMargin: CGFloat = 80

    /// Top-left origin for a text cue that carries its own placement (AetherEngine #233), in the
    /// coordinate space of `frame`. Mirrors `SubtitleFrameCompositor.blockOrigin` in the engine,
    /// translated to SwiftUI's top-down y axis, so the engine's compositor and this overlay put
    /// the same cue in the same spot.
    ///
    /// ASS numpad alignment: 1 to 3 bottom, 4 to 6 middle, 7 to 9 top, left to right within each
    /// row. With a `\pos` the point is the anchor and the alignment says which part of the block
    /// sits on it; without one the alignment picks a corner inset by `margin`. A missing or
    /// out-of-range alignment takes the ASS default of 2, which is exactly where unplaced cues
    /// sit, so a track carrying `\an` on only some of its cues does not make the text jump.
    ///
    /// An anchor outside the picture is ignored and the cue falls back to alignment-only, see
    /// `isDrawableAnchor`.
    ///
    /// `verticalShift` is the user's vertical-position dial, the same delta bitmap cues get.
    /// `bottomLimit` is the lowest the block may end, which lifts a low cue clear of the player
    /// chrome and leaves everything above it untouched. `topLimit` is the highest it may start,
    /// which holds a cue on screen when `.fill` pushes the picture past the top edge (#120); it
    /// wins over `bottomLimit`, since a block too tall for the gap is read from its first line.
    ///
    /// `placedOffset` calls this with a zero block size, because SwiftUI sizes the block itself
    /// there, so both limits act on the anchor rather than on the block's own edges.
    nonisolated static func placedOrigin(placement: SubtitleTextPlacement,
                                         blockSize: CGSize,
                                         in frame: CGRect,
                                         margin: CGFloat,
                                         verticalShift: CGFloat,
                                         bottomLimit: CGFloat,
                                         topLimit: CGFloat = -.infinity) -> CGPoint {
        let requested = placement.alignment ?? 2
        let an = (1...9).contains(requested) ? requested : 2
        let column = (an - 1) % 3     // 0 left, 1 centre, 2 right
        let row = (an - 1) / 3        // 0 bottom, 1 middle, 2 top

        let x: CGFloat
        let y: CGFloat
        if let position = placement.position, isDrawableAnchor(position) {
            let anchorX = frame.minX + position.x * frame.width
            let anchorY = frame.minY + position.y * frame.height
            x = column == 0 ? anchorX
                : column == 1 ? anchorX - blockSize.width / 2
                : anchorX - blockSize.width
            y = row == 0 ? anchorY - blockSize.height
                : row == 1 ? anchorY - blockSize.height / 2
                : anchorY
        } else {
            x = column == 0 ? frame.minX + margin
                : column == 1 ? frame.midX - blockSize.width / 2
                : frame.maxX - blockSize.width - margin
            y = row == 0 ? frame.maxY - blockSize.height - margin
                : row == 1 ? frame.midY - blockSize.height / 2
                : frame.minY + margin
        }
        return CGPoint(x: x, y: max(min(y + verticalShift, bottomLimit - blockSize.height), topLimit))
    }

    /// Whether an anchor is inside the picture and can therefore be drawn. `SubtitleTextPlacement`
    /// stopped promising a [0, 1] range in AetherEngine #261: a script may anchor outside the frame
    /// on purpose, so the engine passes the value through instead of clamping it, which also keeps
    /// a wrong normalization basis visible rather than absorbed. This overlay cannot draw
    /// off-picture, so it makes that call here and drops the anchor, leaving the cue in the corner
    /// its alignment asks for. A cue in the wrong corner is a visible defect; a cue drawn
    /// off-picture is indistinguishable from one that never arrived.
    ///
    /// Both axes go together: a wrong basis is wrong on both, so an in-range axis next to an
    /// out-of-range one is not evidence of anything and honouring it would only place the cue
    /// confidently wrong.
    nonisolated static func isDrawableAnchor(_ position: CGPoint) -> Bool {
        (0...1).contains(position.x) && (0...1).contains(position.y)
    }

    /// Which corner of the block the placement is measured from, as the SwiftUI alignment that
    /// puts that corner where the container's matching corner is. Same numpad reading and the
    /// same fallback to 2 as `placedOrigin`.
    nonisolated static func placedAlignment(_ alignment: Int?) -> Alignment {
        let requested = alignment ?? 2
        let an = (1...9).contains(requested) ? requested : 2
        switch ((an - 1) % 3, (an - 1) / 3) {
        case (0, 0): return .bottomLeading
        case (1, 0): return .bottom
        case (2, 0): return .bottomTrailing
        case (0, 1): return .leading
        case (1, 1): return .center
        case (2, 1): return .trailing
        case (0, 2): return .topLeading
        case (1, 2): return .top
        default:     return .topTrailing
        }
    }

    /// How far to move a block that SwiftUI has already aligned by `placedAlignment`, so that its
    /// reference corner lands on the placement's target.
    ///
    /// The block's size is unknown until it lays out, and this never needs it: aligning first
    /// makes the block's own corner the reference, so only the two container-space points have to
    /// be subtracted. `placedOrigin` evaluated with a zero block IS the target point, which keeps
    /// this and the engine's compositor on one formula.
    nonisolated static func placedOffset(placement: SubtitleTextPlacement,
                                         in frame: CGRect,
                                         container: CGSize,
                                         margin: CGFloat,
                                         verticalShift: CGFloat,
                                         bottomLimit: CGFloat,
                                         topLimit: CGFloat = -.infinity) -> CGSize {
        let target = placedOrigin(placement: placement, blockSize: .zero, in: frame,
                                  margin: margin, verticalShift: verticalShift,
                                  bottomLimit: bottomLimit, topLimit: topLimit)
        let requested = placement.alignment ?? 2
        let an = (1...9).contains(requested) ? requested : 2
        let column = (an - 1) % 3
        let row = (an - 1) / 3
        let anchorX: CGFloat = column == 0 ? 0 : column == 1 ? container.width / 2 : container.width
        let anchorY: CGFloat = row == 2 ? 0 : row == 1 ? container.height / 2 : container.height
        return CGSize(width: target.x - anchorX, height: target.y - anchorY)
    }

    /// Compose the text view: font + colour + background style. Outline stacks eight nudged
    /// black copies behind the text since tvOS has no per-character stroke modifier.
    @ViewBuilder
    private func styledText(_ text: String, pointSize: CGFloat) -> some View {
        let foreground = foregroundColor
        let baseFont = subtitleBaseFont(pointSize: pointSize)

        switch background {
        case .box:
            Text(text)
                .font(baseFont)
                .foregroundStyle(foreground)
                .multilineTextAlignment(.center)
                .modifier(SubtitleTextShadow(isOn: boxShadow))
                .opacity(clampedTextOpacity)
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
                .background(.black.opacity(clampedBoxOpacity), in: RoundedRectangle(cornerRadius: 8))
        case .outline:
            // Without the group each of the nine copies fades on its own and the black ones show
            // through the glyphs.
            ZStack {
                ForEach(Self.outlineOffsets, id: \.self) { offset in
                    Text(text)
                        .font(baseFont)
                        .foregroundStyle(.black)
                        .multilineTextAlignment(.center)
                        .offset(x: offset.x, y: offset.y)
                }
                Text(text)
                    .font(baseFont)
                    .foregroundStyle(foreground)
                    .multilineTextAlignment(.center)
            }
            .compositingGroup()
            .opacity(clampedTextOpacity)
            .padding(.horizontal, 20)
            .padding(.vertical, 6)
        case .shadow:
            Text(text)
                .font(baseFont)
                .foregroundStyle(foreground)
                .multilineTextAlignment(.center)
                .modifier(SubtitleTextShadow(isOn: true))
                .opacity(clampedTextOpacity)
                .padding(.horizontal, 20)
                .padding(.vertical, 6)
        case .none:
            Text(text)
                .font(baseFont)
                .foregroundStyle(foreground)
                .multilineTextAlignment(.center)
                .opacity(clampedTextOpacity)
                .padding(.horizontal, 20)
                .padding(.vertical, 6)
        }
    }

    /// richText variant of styledText: per-run colour and emphasis (the source wins per run;
    /// nil-colour runs use the user foreground pref). Outline draws the same attributed string in
    /// black for the eight copies, so emphasis cannot shift the outline off the glyphs.
    ///
    /// AetherEngine 5.26.0 also surfaces `fontName` and `fontSize` per run. Both are deliberately
    /// ignored here: the subtitle font and size are user preferences, and High Legibility is an
    /// accessibility choice, so a track is not allowed to override either.
    @ViewBuilder
    private func styledRuns(_ runs: [SubtitleTextRun], pointSize: CGFloat) -> some View {
        let attributed = attributedRuns(runs, pointSize: pointSize)
        let colored = Text(attributed)
        switch background {
        case .box:
            colored.multilineTextAlignment(.center)
                .modifier(SubtitleTextShadow(isOn: boxShadow))
                .opacity(clampedTextOpacity)
                .padding(.horizontal, 20).padding(.vertical, 10)
                .background(.black.opacity(clampedBoxOpacity), in: RoundedRectangle(cornerRadius: 8))
        case .outline:
            ZStack {
                ForEach(Self.outlineOffsets, id: \.self) { offset in
                    Text(attributedRuns(runs, pointSize: pointSize, forcedColor: .black))
                        .multilineTextAlignment(.center).offset(x: offset.x, y: offset.y)
                }
                colored.multilineTextAlignment(.center)
            }
            .compositingGroup()
            .opacity(clampedTextOpacity)
            .padding(.horizontal, 20).padding(.vertical, 6)
        case .shadow:
            colored.multilineTextAlignment(.center)
                .modifier(SubtitleTextShadow(isOn: true))
                .opacity(clampedTextOpacity)
                .padding(.horizontal, 20).padding(.vertical, 6)
        case .none:
            colored.multilineTextAlignment(.center)
                .opacity(clampedTextOpacity)
                .padding(.horizontal, 20).padding(.vertical, 6)
        }
    }

    /// One attributed string from a run sequence: the user's font as the base, the source's
    /// emphasis on top. `forcedColor` paints every run in one colour for the outline copies, which
    /// have to match the coloured layer glyph for glyph.
    private func attributedRuns(_ runs: [SubtitleTextRun], pointSize: CGFloat,
                                forcedColor: Color? = nil) -> AttributedString {
        let baseFont = subtitleBaseFont(pointSize: pointSize)
        return runs.reduce(into: AttributedString()) { acc, run in
            var piece = AttributedString(run.text)
            var runFont = baseFont
            if run.isBold { runFont = runFont.bold() }
            if run.isItalic { runFont = runFont.italic() }
            piece.font = runFont
            piece.foregroundColor = forcedColor ?? run.color.map(color) ?? foregroundColor
            if run.isUnderlined { piece.underlineStyle = .single }
            if run.isStruckThrough { piece.strikethroughStyle = .single }
            acc.append(piece)
        }
    }

    private var clampedTextOpacity: Double { min(max(textOpacity, 0), 1) }
    private var clampedBoxOpacity: Double { min(max(boxOpacity, 0), 1) }

    private var foregroundColor: Color {
        switch textColor {
        case .white: return .white
        case .yellow: return Color(red: 1.0, green: 0.86, blue: 0.0)
        case .gray: return Color(white: 0.85)
        }
    }

    /// Base font for the active font/weight prefs. SF Pro's heavy cut is `.semibold` not
    /// `.bold` (true bold reads as caption-pasted-on at player sizes); Atkinson Hyperlegible
    /// uses its bundled Regular/Bold PostScript faces (matching `UIAppFonts`).
    private func subtitleBaseFont(pointSize: CGFloat) -> Font {
        switch font {
        case .system:
            let systemWeight: Font.Weight = (weight == .bold) ? .semibold : .regular
            return Font.system(size: pointSize, weight: systemWeight)
        case .highLegibility:
            let postScriptName = (weight == .bold)
                ? "AtkinsonHyperlegible-Bold"
                : "AtkinsonHyperlegible-Regular"
            return Font.custom(postScriptName, size: pointSize)
        }
    }

    /// Eight-direction offsets for the outline background; 2 px reads as a solid edge at TV distance.
    private static let outlineOffsets: [CGPoint] = [
        CGPoint(x: -2, y: -2), CGPoint(x: 0, y: -2), CGPoint(x: 2, y: -2),
        CGPoint(x: -2, y:  0),                       CGPoint(x: 2, y:  0),
        CGPoint(x: -2, y:  2), CGPoint(x: 0, y:  2), CGPoint(x: 2, y:  2),
    ]

    // MARK: - Image branch

    private func imageOverlay(_ image: SubtitleImage, in size: CGSize) -> some View {
        let frame = Self.bitmapCueFrame(position: image.position,
                                        canvas: image.canvasSize,
                                        videoSize: videoSize,
                                        pixelAspect: pixelAspect,
                                        in: size,
                                        verticalShift: bitmapVerticalShift(in: size),
                                        fillArea: fillArea,
                                        fillScaling: fillScaling)
        return Image(decorative: image.cgImage, scale: 1, orientation: .up)
            .resizable()
            .interpolation(.high)
            .frame(width: frame.width, height: frame.height)
            .offset(x: frame.minX, y: frame.minY)
    }

    /// Screen frame for one bitmap cue. Positions are normalized to the subtitle CANVAS (the
    /// PGS/DVB composition plane, often 16:9 even when the video is cropped to scope), so the
    /// canvas maps onto the aspect-fit video rect, center-anchored, and the cue rides along.
    /// Cues land where the disc authored them, including the lower letterbox bar.
    nonisolated static func bitmapCueFrame(position: CGRect,
                                           canvas codedCanvas: CGSize,
                                           videoSize: CGSize,
                                           pixelAspect: CGFloat = 1,
                                           in bounds: CGSize,
                                           verticalShift: CGFloat = 0,
                                           fillArea: CGRect? = nil,
                                           fillScaling: PictureScaling = .cover) -> CGRect {
        let videoRect = videoRect(videoSize: videoSize, in: bounds, fillArea: fillArea, scaling: fillScaling)
        // The canvas is in coded pixels and `videoSize` is presented, so the canvas widens by the
        // pixel aspect first. Without it a 720x576 DVB plane on 16:9 SD covered a 1024x576 picture
        // as a 5:4 shape, 1.42x too tall, and every bottom line landed below the screen.
        let canvas = CGSize(width: codedCanvas.width * (pixelAspect > 0 ? pixelAspect : 1),
                            height: codedCanvas.height)
        let canvasRect: CGRect
        if videoRect.width > 0, canvas.width > 0, canvas.height > 0, videoSize.width > 0 {
            // Scale the canvas so it COVERS the video rect: the video is a crop of the plane
            // (scope cropped out of a 16:9 canvas) or a rescale of it, and either way its picture
            // fills the canvas. Scaling by coded video pixels instead assumed canvas and video
            // share a pixel grid, which a downscaled encode breaks: a 720p rip carrying the disc's
            // 1920x1080 PGS plane blew the canvas up 1.5x, so lines rendered 1.5x too wide and ran
            // off the bottom edge of the screen.
            let scale = max(videoRect.width / canvas.width, videoRect.height / canvas.height)
            let w = canvas.width * scale
            let h = canvas.height * scale
            canvasRect = CGRect(x: videoRect.midX - w / 2, y: videoRect.midY - h / 2,
                                width: w, height: h)
        } else {
            // Unknown dims (pre-load or an older engine cue): the historical full-bounds layout.
            canvasRect = CGRect(origin: .zero, size: bounds)
        }
        let frame = CGRect(x: canvasRect.minX + position.minX * canvasRect.width,
                           y: canvasRect.minY + position.minY * canvasRect.height + verticalShift,
                           width: position.width * canvasRect.width,
                           height: position.height * canvasRect.height)
        let held = frame.offsetBy(dx: 0, dy: verticalClamp(frame, in: bounds))
        return fillArea == nil ? held : horizontalFit(held, in: bounds)
    }

    /// A zoom that crops the sides (Fill 4:3 on a 16:9 file, Sodalite#118) widens a line past the
    /// screen. One that fits moves in; one wider than the screen shrinks to its width, keeping its
    /// bottom edge, since a line cut at both ends is as unreadable as a missing one.
    nonisolated static func horizontalFit(_ frame: CGRect, in bounds: CGSize) -> CGRect {
        guard bounds.width > 0, frame.width > 0 else { return frame }
        if frame.width > bounds.width {
            let height = frame.height * bounds.width / frame.width
            return CGRect(x: 0, y: frame.maxY - height, width: bounds.width, height: height)
        }
        let x = min(max(frame.minX, 0), bounds.width - frame.width)
        return CGRect(x: x, y: frame.minY, width: frame.width, height: frame.height)
    }

    /// Vertical delta that pulls `frame` back inside `bounds`, 0 when it already fits. Two
    /// situations push a cue off screen and neither is the cue being wrong:
    ///
    /// - The canvas legitimately overhangs the bounds. `bitmapCueFrame` scales the subtitle plane
    ///   to COVER the video rect so a scope line authored into the 16:9 letterbox bar stays in the
    ///   bar. On a 16:9 display that canvas is about screen-tall and the authored position lands.
    ///   On a display narrower than the plane it does not: 3840x1600 inside a 2318x1206 overlay
    ///   scales a 1920x1080 plane to 1304 pt, overhanging by 98 pt, and a line authored at 0.89 of
    ///   plane height ends 23 pt past the bottom edge (measured on an iPhone 16 Pro, #120).
    /// - `.fill` crops the picture, and a cue riding on the cropped part goes with it. On a 4:3
    ///   title that is most of the lower eighth, so the whole subtitle track would disappear.
    ///
    /// Clamping trades authored position for legibility, which is the right way round: a
    /// subtitle a few points off is readable, one off screen is indistinguishable from missing.
    /// Top wins when the cue is taller than the bounds, since text is read from the top.
    nonisolated static func verticalClamp(_ frame: CGRect, in bounds: CGSize) -> CGFloat {
        guard bounds.height > 0 else { return 0 }
        var dy: CGFloat = 0
        if frame.maxY > bounds.height { dy = bounds.height - frame.maxY }
        if frame.minY + dy < 0 { dy = -frame.minY }
        return dy
    }

    /// Rect the picture plane occupies on screen: aspect-fit for Original, and for Fill the plane after
    /// the zoom that makes `fillArea` cover the bounds (the full frame gives the old aspect fill, a
    /// letterbox band zooms past the bars, Sodalite#118). Cue geometry has to use this rather than the
    /// fit rect unconditionally, or every cue placed against the picture stays on a band the picture
    /// left (#120).
    nonisolated static func videoRect(videoSize: CGSize, in bounds: CGSize,
                                      fillArea: CGRect?, scaling: PictureScaling = .cover) -> CGRect {
        guard let fillArea else { return aspectFitRect(videoSize: videoSize, in: bounds) }
        guard videoSize.width > 0, videoSize.height > 0, bounds.width > 0, bounds.height > 0 else {
            return CGRect(origin: .zero, size: bounds)
        }
        return PictureFillGeometry.planeRect(presentationSize: videoSize, area: fillArea, bounds: bounds,
                                             scaling: scaling)
    }

    /// The libass canvas. Under a letterbox zoom the zoomed plane overhangs the screen, and libass has
    /// no per-line clamp, so dialogue authored in the bottom bar (most SRT-converted tracks) would
    /// draw below the screen. The canvas stays at the full-frame fill instead (the old aspect fill):
    /// every line readable, typeset signs a little off the zoomed picture (Sodalite#118). Fit's zoom
    /// pushes the painted bars past the screen the same way, so its canvas is the plain aspect fit,
    /// which is all of the frame on screen (Sodalite#271).
    nonisolated static func assCanvasRect(videoSize: CGSize, in bounds: CGSize, fillArea: CGRect?,
                                          scaling: PictureScaling = .cover) -> CGRect {
        let keepsFullFrame = fillArea == nil || scaling == .fit
        return videoRect(videoSize: videoSize, in: bounds,
                         fillArea: keepsFullFrame ? nil : CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    /// Aspect-fit rect of the video plane within the overlay bounds. Full bounds when the
    /// video dims are unknown (pre-load or older engine cues).
    nonisolated private static func aspectFitRect(videoSize: CGSize, in bounds: CGSize) -> CGRect {
        guard videoSize.width > 0, videoSize.height > 0, bounds.width > 0, bounds.height > 0 else {
            return CGRect(origin: .zero, size: bounds)
        }
        let videoAspect = videoSize.width / videoSize.height
        let boundsAspect = bounds.width / bounds.height
        if boundsAspect > videoAspect {
            let w = bounds.height * videoAspect
            return CGRect(x: (bounds.width - w) / 2, y: 0, width: w, height: bounds.height)
        } else {
            let h = bounds.width / videoAspect
            return CGRect(x: 0, y: (bounds.height - h) / 2, width: bounds.width, height: h)
        }
    }

    /// Vertical shift so the active vertical-position step also moves bitmap cues. `default`
    /// returns 0 (source layout preserved); non-default applies a uniform `-fraction * height`,
    /// matching the text branch's Y for that step (top-of-frame cues can clip; user opted in).
    private func bitmapVerticalShift(in size: CGSize) -> CGFloat {
        guard let fraction = verticalPosition.fractionFromBottom else { return 0 }
        return -CGFloat(fraction) * size.height
    }

    // MARK: - Active-cue lookup

    /// Every cue in `source` whose range contains `currentTime`. Cues are sorted by `startTime`,
    /// so binary-search the first cue starting after now and walk back collecting unexpired ones.
    private func activeCues(in source: [SubtitleCue], maxDuration: Double) -> [SubtitleCue] {
        guard !source.isEmpty else { return [] }
        // delay > 0 means subs appear LATER, so look up at (currentTime - delay).
        let lookupTime = currentTime - delaySeconds
        var lo = 0, hi = source.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if source[mid].startTime > lookupTime {
                hi = mid
            } else {
                lo = mid + 1
            }
        }
        var result: [SubtitleCue] = []
        var i = lo - 1
        // Bound the walk-back by `maxDuration` (data-derived: longest cue in track): every cue
        // before `lo` starts <= lookupTime, so without it the scan is O(n) per tick on a full
        // sidecar SRT. A fixed constant would silently hide cues longer than it.
        while i >= 0, source[i].startTime >= lookupTime - maxDuration {
            if source[i].endTime >= lookupTime {
                result.append(source[i])
            }
            i -= 1
        }
        return result.reversed()
    }
}

// MARK: - Styled ASS host (platform-split)

/// Hosts the styled ASS frame stream. A clone of swift-ass-renderer's `AssSubtitlesView`
/// (canvas sized in layout, frames drawn at `ProcessedImage.imageRect`) with ONE difference:
/// nil frames from the coordinator's `reloadTrack` are suppressed. The renderer publishes a
/// transient nil before the identical re-render lands, which blinked every visible sub; the
/// coordinator announces each reload's start and its landing via `reloadSignal`, and a nil in
/// between is held until the new track is parsed. A nil with no reload in flight is a real cue
/// end and hides instantly.
///
/// Frames are drawn into a `CALayer` (contents = `CGImage`) so the same host compiles on iOS
/// (UIView) and macOS (NSView). See `ASSFrameHostView` for the macOS geometry handling.
#if os(macOS)
private struct ASSRenderedSubtitles: NSViewRepresentable {
    let renderer: AssSubtitlesRenderer
    let reloadSignal: PassthroughSubject<ASSRenderCoordinator.ReloadPhase, Never>
    /// Playback offset (overlay's `currentTime`, a sourceTime mirror); frame view needs it for
    /// track-data queries since the renderer's own offset is not public here.
    let currentOffset: Double

    func makeNSView(context: Context) -> ASSFrameHostView {
        ASSFrameHostView(renderer: renderer, reloadSignal: reloadSignal)
    }

    func updateNSView(_ view: ASSFrameHostView, context: Context) {
        view.currentOffset = currentOffset
    }
}
#else
private struct ASSRenderedSubtitles: UIViewRepresentable {
    let renderer: AssSubtitlesRenderer
    let reloadSignal: PassthroughSubject<ASSRenderCoordinator.ReloadPhase, Never>
    /// Playback offset (overlay's `currentTime`, a sourceTime mirror); frame view needs it for
    /// track-data queries since the renderer's own offset is not public here.
    let currentOffset: Double

    func makeUIView(context: Context) -> ASSFrameHostView {
        ASSFrameHostView(renderer: renderer, reloadSignal: reloadSignal)
    }

    func updateUIView(_ view: ASSFrameHostView, context: Context) {
        view.currentOffset = currentOffset
    }
}
#endif

#if os(macOS)
typealias ASSHostBase = NSView
#else
typealias ASSHostBase = UIView
#endif

final class ASSFrameHostView: ASSHostBase {
    /// Playback offset fed by the representable on every SwiftUI update (~10 Hz).
    var currentOffset: Double = 0
    private let renderer: AssSubtitlesRenderer
    /// Frames are drawn as this layer's `contents` (a `CGImage`), positioned by `imageRect`.
    private let imageLayer = CALayer()
    private var lastRenderBounds = CGRect.zero
    private var cancellables = Set<AnyCancellable>()
    /// Reloads announced and not yet landed. A nil frame while this is above zero is the
    /// renderer's transient re-parse nil, not a cue end.
    private var reloadsInFlight = 0
    /// A nil arrived during a reload and the last image is being held for it.
    private var holdingThroughReload = false
    /// Hide check (end-watch poll or the stuck-reload fallback); cancelled by any published frame.
    private var hideWorkItem: DispatchWorkItem?
    /// Fallback in case a landing never arrives (renderer torn down mid-parse).
    private var reloadFallback: DispatchWorkItem?
    private static let reloadFallbackDelay: TimeInterval = 5

    init(renderer: AssSubtitlesRenderer, reloadSignal: PassthroughSubject<ASSRenderCoordinator.ReloadPhase, Never>) {
        self.renderer = renderer
        super.init(frame: .zero)
        imageLayer.contentsGravity = .resize
        #if os(macOS)
        // Layer-backed NSView. Flipping the backing layer's geometry (plus the matching
        // `isFlipped` override below) establishes a top-left origin world like iOS, so libass'
        // top-left `imageRect` applies directly to the sublayer and its CGImage contents render
        // upright.
        wantsLayer = true
        layer?.isGeometryFlipped = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.addSublayer(imageLayer)
        #else
        backgroundColor = .clear
        isUserInteractionEnabled = false
        layer.addSublayer(imageLayer)
        #endif
        // No receive(on:): synchronous main-actor delivery arms suppression before the renderer's
        // transient nil can arrive (coordinator sends right before reloadTrack).
        reloadSignal
            .sink { [weak self] phase in
                switch phase {
                case .began: self?.reloadBegan()
                case .landed: self?.reloadLanded()
                }
            }
            .store(in: &cancellables)
        renderer
            .framesPublisher()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.handleFrameChanged($0) }
            .store(in: &cancellables)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    /// Backing scale for the libass canvas. Read per layout so a window moved between displays
    /// with different backing factors re-renders at the correct scale.
    private var displayScale: CGFloat {
        #if os(macOS)
        return window?.backingScaleFactor ?? 2
        #else
        return UITraitCollection.current.displayScale
        #endif
    }

    #if os(macOS)
    override var isFlipped: Bool { true }
    /// Never swallow mouse events meant for the video / chrome beneath (iOS uses isUserInteractionEnabled).
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func layout() {
        super.layout()
        handleLayout()
    }
    #else
    override func layoutSubviews() {
        super.layoutSubviews()
        handleLayout()
    }
    #endif

    private func handleLayout() {
        // A zero-bounds pass must never reach the renderer: a 0x0 canvas renders every event as
        // nil, hiding the visible subtitle with no reload announced.
        guard !bounds.isEmpty else { return }
        if !lastRenderBounds.isEmpty, imageLayer.contents != nil, lastRenderBounds != bounds {
            let ratioX = bounds.width / lastRenderBounds.width
            let ratioY = bounds.height / lastRenderBounds.height
            let f = imageLayer.frame
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            imageLayer.frame = CGRect(
                x: f.origin.x * ratioX, y: f.origin.y * ratioY,
                width: f.width * ratioX, height: f.height * ratioY
            ).integral
            CATransaction.commit()
        }
        renderer.setCanvasSize(bounds.size, scale: displayScale)
    }

    // MARK: Frame application

    private func setFrame(_ image: ProcessedImage) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.frame = image.imageRect
        imageLayer.contents = image.image   // CGImage, cross-platform
        imageLayer.isHidden = false
        CATransaction.commit()
    }

    private func hideNow() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.isHidden = true
        imageLayer.contents = nil
        CATransaction.commit()
    }

    // MARK: Nil-frame suppression

    private func handleFrameChanged(_ image: ProcessedImage?) {
        if let image {
            hideWorkItem?.cancel()
            hideWorkItem = nil
            holdingThroughReload = false
            lastRenderBounds = bounds
            setFrame(image)
        } else if reloadsInFlight > 0 {
            // Reload in flight: keep the last image until the new track is parsed.
            holdingThroughReload = true
        } else {
            // Real cue end (no reload in flight): hide instantly.
            hideWorkItem?.cancel()
            hideWorkItem = nil
            holdingThroughReload = false
            hideNow()
        }
    }

    private func reloadBegan() {
        reloadsInFlight += 1
        reloadFallback?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.reloadFallback = nil
            self.reloadsInFlight = 0
            self.resolveHeldFrame()
        }
        reloadFallback = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.reloadFallbackDelay, execute: work)
    }

    private func reloadLanded() {
        reloadsInFlight = max(0, reloadsInFlight - 1)
        guard reloadsInFlight == 0 else { return }
        reloadFallback?.cancel()
        reloadFallback = nil
        resolveHeldFrame()
    }

    /// The new track is in place and no frame followed the held nil. libass skips the publish
    /// when the re-render is identical (the subject stays parked on nil), so ask the track data:
    /// an active event means the held image is still right; none means the reload met a cue end.
    private func resolveHeldFrame() {
        guard holdingThroughReload else { return }
        holdingThroughReload = false
        if renderer.dialogues(at: currentOffset).isEmpty {
            hideNow()
        } else {
            // The real cue end will be a nil-after-nil that the duplicate filter swallows, so
            // watch the track data for it until the next published frame.
            scheduleEndWatch()
        }
    }

    /// Poll track data while holding a manually-kept frame; hide once no event is active.
    /// Cancelled by any freshly published frame (handleFrameChanged cancels `hideWorkItem`).
    private func scheduleEndWatch() {
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.hideWorkItem = nil
            // Mid-parse the track is empty, which would read as a cue end; hold it for the landing.
            if self.reloadsInFlight > 0 {
                self.holdingThroughReload = true
            } else if self.renderer.dialogues(at: self.currentOffset).isEmpty {
                self.hideNow()
            } else {
                self.scheduleEndWatch()
            }
        }
        hideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: work)
    }
}

/// The shadow style's drop shadow, shared with the box when its shadow is on. The group makes a
/// faded line fade as one, or the shadow shows through the glyphs.
private struct SubtitleTextShadow: ViewModifier {
    let isOn: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if isOn {
            content
                .shadow(color: .black.opacity(0.85), radius: 3, x: 0, y: 1)
                .compositingGroup()
        } else {
            content
        }
    }
}
