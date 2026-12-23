import AetherEngine
import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// Sodalite#223: Enhanced Upscaling on or off for the video that is playing, without touching the
/// setting. The chip exists only while the engine upscales this session or the viewer turned it off.
extension PlayerViewModel {
    enum UpscaleToggleState: Equatable {
        case on, off
    }

    /// Follows the setting, SD to 1080p alike. The player chip can only turn it off for this video, and
    /// turning it back on returns to the setting. Never for a channel tuned in a Multiview tile: up to four
    /// share one GPU, and a stage that overruns there stays off for that kind of channel until the app
    /// restarts. The channel the grid was opened from keeps the stage it has.
    var effectiveEnhancedUpscaling: Bool {
        #if os(tvOS)
        // The next episode in an open window: tvOS shows no Picture in Picture for the software path.
        let needsNativePath = player.pictureInPictureActive
        #else
        let needsNativePath = false
        #endif
        return Self.upscaleSwitch(preferences.enhancedUpscaling, override: upscalingOverride,
                                  isMultiviewTile: isMultiviewTile, needsNativePath: needsNativePath)
    }

    static func upscaleSwitch(
        _ setting: Bool, override: Bool?, isMultiviewTile: Bool = false, needsNativePath: Bool = false
    ) -> Bool {
        override == false || isMultiviewTile || needsNativePath ? false : setting
    }

    /// The override once a toggle's reload is done. The engine can answer "on" with the native path (the
    /// viewer picked a DD+ Atmos track meanwhile), and an override kept there would read On with nothing
    /// upscaled.
    static func overrideAfterReload(_ override: Bool?, backend: PlaybackBackend) -> Bool? {
        override == true && backend == .native ? nil : override
    }

    /// AetherEngine#1039: the scaler for this load. The line-art scaler only for drawn content, which the
    /// genres say. A Jellyfin episode carries none of its own, so its series' are read, once per series.
    func upscaleScalerForLoad() async -> UpscaleScaler {
        guard effectiveEnhancedUpscaling, preferences.lineArtUpscaling else { return .automatic }
        var genres = item.genres ?? []
        if genres.isEmpty, let seriesID = item.seriesId {
            if let cached = Self.seriesIsAnimation[seriesID] { return cached ? .lineArt : .automatic }
            if let itemService, let series = try? await itemService.getItemDetail(userID: userID, itemID: seriesID) {
                genres = series.genres ?? []
                Self.seriesIsAnimation[seriesID] = Self.isAnimation(genres: genres)
            }
        }
        let animated = Self.isAnimation(genres: genres)
        LogTap.shared.note("[Upscale] scaler \(animated ? "line art" : "automatic") (genres: \(genres.joined(separator: ", ")))")
        return animated ? .lineArt : .automatic
    }

    /// AetherEngine#1317: the Anime4K rung a line-art load asks for, the style from the setting and the size
    /// from the device. The engine steps a size down by itself where the device cannot keep up.
    var lineArtSettings: LineArtSettings {
        LineArtSettings(mode: preferences.animationStyle.lineArtMode, size: Self.lineArtSize)
    }

    /// Medium on a Mac and on an iPad with 8 GB or more (the M-chip ones), small everywhere else. A base M1
    /// runs Sharp medium on 1080p in 21.9 ms (the budget is 37.5 ms at 24 fps), an A15 Apple TV would
    /// need about 39 ms. An iPhone's screen is rarely larger than the 2x picture anyway.
    static let lineArtSize: LineArtSettings.Size = {
        #if os(macOS)
        return .medium
        #else
        return lineArtSize(
            isMac: ProcessInfo.processInfo.isiOSAppOnMac || ProcessInfo.processInfo.isMacCatalystApp,
            isPad: UIDevice.current.userInterfaceIdiom == .pad,
            physicalMemory: ProcessInfo.processInfo.physicalMemory)
        #endif
    }()

    nonisolated static func lineArtSize(isMac: Bool, isPad: Bool, physicalMemory: UInt64) -> LineArtSettings.Size {
        if isMac { return .medium }
        if isPad, physicalMemory >= 7 << 30 { return .medium }
        return .small
    }

    /// Sodalite#282: EWA Lanczos on every load, VOD and live. The engine runs it only where the ratio
    /// repeats (720p and 1080p to 4K) and keeps the separable Lanczos-3 elsewhere and after an overrun,
    /// so the host decides nothing. The same value on every load keeps the chip's reload allowed.
    static let ewaLanczos = EWALanczosSettings()

    /// The live paths have no series to ask: a programme's own genres decide.
    var liveUpscaleScaler: UpscaleScaler {
        effectiveEnhancedUpscaling && preferences.lineArtUpscaling && Self.isAnimation(genres: item.genres ?? [])
            ? .lineArt : .automatic
    }

    /// Server metadata names genres in the library's language, so the common translations of Animation and
    /// Anime count. Compared case and diacritic insensitively.
    static func isAnimation(genres: [String]) -> Bool {
        genres.contains { genre in
            let folded = genre.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            return animationGenreNames.contains(folded)
        }
    }

    static let animationGenreNames: Set<String> = [
        "animation", "anime", "animacion", "animacao", "animazione", "animatie", "animacja", "animace",
        "animacia", "animacio", "animasjon", "animering", "animaatio", "animasyon", "animasi", "animaatiot",
        "анимация", "мультфильм", "анімація", "аниме", "κινουμενα σχεδια", "アニメ", "アニメーション", "动画", "動畫",
        "动漫", "애니메이션", "애니", "אנימציה", "رسوم متحركة", "انیمیشن", "แอนิเมชัน", "hoạt hình",
    ]

    /// Per process: a series' genres do not change between its episodes.
    @MainActor static var seriesIsAnimation: [String: Bool] = [:]

    var upscaleToggleState: UpscaleToggleState? {
        Self.upscaleToggleState(
            isUpscaling: upscaleStatus != nil,
            stageDisabled: upscaleStatus?.disabledReason != nil,
            override: upscalingOverride)
    }

    /// A stage that switched itself off is latched for the session by the engine, so it offers
    /// nothing to undo. `override == true` keeps the chip up across the rebuild, before the first
    /// upscaled frame publishes a status again. A degraded stage still reads On: the viewer cannot
    /// pick or undo it, and Stats for Nerds already shows it.
    static func upscaleToggleState(
        isUpscaling: Bool, stageDisabled: Bool, override: Bool?
    ) -> UpscaleToggleState? {
        if override == false { return .off }
        if stageDisabled { return nil }
        if isUpscaling || override == true { return .on }
        return nil
    }

    func toggleUpscaling() {
        guard let state = upscaleToggleState, upscaleToggleTask == nil else { return }
        let enable = state == .off
        let previous = upscalingOverride
        upscalingOverride = enable
        upscaleToggleGeneration += 1
        let generation = upscaleToggleGeneration
        LogTap.shared.note("[Upscale] viewer turned it \(enable ? "on" : "off") for this video")
        upscaleToggleTask = Task { [weak self] in
            guard let self else { return }
            defer { if upscaleToggleGeneration == generation { upscaleToggleTask = nil } }
            do {
                let upscales = effectiveEnhancedUpscaling
                // A load made while upscaling was off asked for the automatic scaler.
                let scaler = isLiveSession ? liveUpscaleScaler : await upscaleScalerForLoad()
                try await player.reloadAtCurrentPosition {
                    if upscales { $0.upscaleScaler = scaler }
                    $0.upscalesLowResolutionVideo = upscales
                    $0.upscalesFullHDVideo = upscales
                }
                guard upscaleToggleGeneration == generation else { return }
                upscalingOverride = Self.overrideAfterReload(upscalingOverride, backend: player.playbackBackend)
            } catch AetherEngineError.sessionNotReloadable(.upscaleRouteNeedsFreshLoad) where isLiveSession {
                // A live source keeps its route on a rebuild; the load that decides it again is a retune.
                await retuneLiveStream()
                guard upscaleToggleGeneration == generation else { return }
                upscalingOverride = Self.overrideAfterReload(upscalingOverride, backend: player.playbackBackend)
            } catch is CancellationError {
            } catch {
                LogTap.shared.note("[Upscale] toggle refused: \(error)")
                guard upscaleToggleGeneration == generation else { return }
                upscalingOverride = previous
            }
        }
        scheduleControlsHide()
    }

    #if os(tvOS)
    /// Picture in Picture needs the native path on tvOS, so the title reloads without the upscaler first.
    /// Upscaling stays off for this video afterwards, and the chip turns it back on.
    func leaveUpscalingForPictureInPicture() {
        guard upscaleToggleTask == nil else { return }
        let previous = upscalingOverride
        upscalingOverride = false
        pipStartPending = true
        upscaleToggleGeneration += 1
        let generation = upscaleToggleGeneration
        LogTap.shared.note("[PiP] upscaled title: reloading without the upscaler first")
        upscaleToggleTask = Task { [weak self] in
            guard let self else { return }
            defer { if upscaleToggleGeneration == generation { upscaleToggleTask = nil } }
            do {
                if isLiveSession {
                    // A live source keeps the software path on a rebuild; only a new tune decides it again.
                    await retuneLiveStream()
                    guard upscaleToggleGeneration == generation else { return }
                    // The retune shows its own error (a busy tuner). The next tune upscales again.
                    guard player.playbackBackend == .native, !isTearingDown else {
                        pipStartPending = false
                        upscalingOverride = previous
                        return
                    }
                } else {
                    try await player.reloadAtCurrentPosition {
                        $0.upscalesLowResolutionVideo = false
                        $0.upscalesFullHDVideo = false
                    }
                }
                // AVKit reports that it can start a moment after the picture is up.
                for _ in 0..<50 where pipStartPending {
                    try await Task.sleep(for: .milliseconds(200))
                }
                guard upscaleToggleGeneration == generation, pipStartPending else { return }
                pipStartPending = false
                LogTap.shared.note("[PiP] not possible after the reload, giving up")
            } catch is CancellationError {
                // Another reload of this video took over (quality, audio track): the press is void.
                if upscaleToggleGeneration == generation { pipStartPending = false }
            } catch {
                LogTap.shared.note("[PiP] reload refused: \(error)")
                guard upscaleToggleGeneration == generation else { return }
                pipStartPending = false
                upscalingOverride = previous
            }
        }
    }

    /// The player closes or its channel moves into a grid: nothing may open a window afterwards.
    func cancelPendingPictureInPicture() {
        guard pipStartPending else { return }
        pipStartPending = false
        upscaleToggleTask?.cancel()
        upscaleToggleTask = nil
        upscaleToggleGeneration += 1
    }

    /// Whether AVKit's report starts the window that waits for the native path. Taken once.
    func takePendingPictureInPictureStart(possible: Bool) -> Bool {
        guard possible, pipStartPending else { return false }
        pipStartPending = false
        return true
    }
    #endif

    /// The next episode in an open window is loaded without the upscaler too. It keeps the Off, so the chip
    /// is there to turn upscaling on once the viewer is back in full screen.
    static func overrideForNextItem(_ override: Bool?, inPictureInPicture: Bool) -> Bool? {
        inPictureInPicture && override == false ? false : nil
    }

    func resetUpscaleOverride() {
        pipStartPending = false
        upscaleToggleTask?.cancel()
        upscaleToggleTask = nil
        upscaleToggleGeneration += 1
        #if os(tvOS)
        upscalingOverride = Self.overrideForNextItem(upscalingOverride, inPictureInPicture: player.pictureInPictureActive)
        #else
        upscalingOverride = nil
        #endif
        upscaleStatus = nil
    }
}
