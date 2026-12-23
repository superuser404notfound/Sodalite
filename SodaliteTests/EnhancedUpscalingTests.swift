import CoreGraphics
import Foundation
import AetherEngine
import Testing
@testable import Sodalite

@Suite("Enhanced Upscaling (AetherEngine#846)", .serialized)
@MainActor
struct EnhancedUpscalingTests {
    private func scratch(_ name: String) -> UserDefaults {
        let suite = "enhancedUpscaling.\(name)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    /// On by default since 1.2, animation included; a switch turned off by hand stays off.
    @Test func defaultsToOnAndPersistsAsADeviceValue() {
        let defaults = scratch("persist")
        let device = DevicePreferences(store: defaults)
        #expect(device.enhancedUpscaling)
        #expect(device.lineArtUpscaling)

        let alice = PlaybackPreferences(store: defaults, scope: "s:alice", device: device)
        alice.enhancedUpscaling = false

        #expect(defaults.object(forKey: "playback.enhancedUpscaling") as? Bool == false)
        #expect(!PlaybackPreferences(store: defaults, scope: "s:bob", device: device).enhancedUpscaling)
        #expect(!DevicePreferences(store: defaults).enhancedUpscaling)
    }

    /// Lossless audio is on by default in 1.2, matching the height channels; both need a multichannel-PCM
    /// sink, and a stored false (an ARC soundbar) stays off.
    @Test func losslessAudioAndHeightsDefaultOn() {
        let defaults = scratch("lossless")
        let device = DevicePreferences(store: defaults)
        #expect(device.preferLosslessAudioBridge && device.trueHDAtmosHeights)
        #expect(PlaybackPreferences(store: defaults, scope: "s:alice", device: device).audioBridgeMode == AudioBridgeMode.lossless)
        device.preferLosslessAudioBridge = false
        #expect(!DevicePreferences(store: defaults).preferLosslessAudioBridge)
    }

    /// Decomb (AetherEngine#1230) is on by default in 1.2; a stored false stays off.
    @Test func decombDefaultsOnAndAStoredOffStays() {
        let defaults = scratch("decomb")
        let device = DevicePreferences(store: defaults)
        #expect(device.deinterlaceDecomb)
        #expect(PlaybackPreferences(store: defaults, scope: "s:alice", device: device).deinterlaceDecomb)
        device.deinterlaceDecomb = false
        #expect(defaults.object(forKey: "playback.deinterlaceDecomb") as? Bool == false)
        #expect(!DevicePreferences(store: defaults).deinterlaceDecomb)
    }

    @Test func statsLabelNamesTheStagesThatRun() {
        let sd = CGSize(width: 720, height: 480)
        #expect(StatsOverlayView.upscaleLabel(
            sourceSize: sd, mlScale: 2, targetSize: CGSize(width: 2880, height: 2160),
            degraded: false, disabledReason: nil) == "720×480 → ML 2x → Lanczos → 2880×2160")
        #expect(StatsOverlayView.upscaleLabel(
            sourceSize: sd, mlScale: 2, targetSize: CGSize(width: 1440, height: 960),
            degraded: true, disabledReason: nil) == "720×480 → ML 2x → 1440×960")
        #expect(StatsOverlayView.upscaleLabel(
            sourceSize: sd, mlScale: 2, targetSize: CGSize(width: 1440, height: 960),
            degraded: false, disabledReason: nil) == "720×480 → ML 2x → 1440×960")
        #expect(StatsOverlayView.upscaleLabel(
            sourceSize: CGSize(width: 1280, height: 720), mlScale: nil, targetSize: CGSize(width: 3840, height: 2160),
            degraded: false, disabledReason: nil) == "1280×720 → Lanczos → 3840×2160")
        #expect(StatsOverlayView.upscaleLabel(
            sourceSize: CGSize(width: 1280, height: 720), mlScale: nil, targetSize: CGSize(width: 1280, height: 720),
            degraded: true, disabledReason: nil) == "1280×720 → 1280×720")
        #expect(StatsOverlayView.upscaleLabel(
            sourceSize: sd, mlScale: 2, targetSize: CGSize(width: 2880, height: 2160),
            degraded: false, disabledReason: "frame budget overrun") == "off (frame budget overrun)")
    }

    @Test func lanczosLabelIsOnePassToTheTarget() {
        #expect(StatsOverlayView.upscaleLabel(
            sourceSize: CGSize(width: 1920, height: 1080), mlScale: nil, targetSize: CGSize(width: 3840, height: 2160),
            degraded: false, disabledReason: nil, lanczos: true) == "1920×1080 → Lanczos → 3840×2160")
        #expect(StatsOverlayView.upscaleLabel(
            sourceSize: CGSize(width: 1280, height: 720), mlScale: nil, targetSize: CGSize(width: 3840, height: 2160),
            degraded: false, disabledReason: nil, lanczos: true, ewa: true) == "1280×720 → EWA Lanczos → 3840×2160")
        #expect(StatsOverlayView.upscaleLabel(
            sourceSize: CGSize(width: 1920, height: 1080), mlScale: nil, targetSize: CGSize(width: 3840, height: 2160),
            degraded: true, disabledReason: nil, lanczos: true) == "1920×1080 → Lanczos (fallback) → 3840×2160")
    }

    /// Sodalite#286: the separate 1080p switch folds into Enhanced Upscaling. Only Off with 1080p on changes
    /// its value, to On, and the old key is gone afterwards.
    @Test(arguments: [
        (nil, nil, true, EnhancedUpscalingMode.withAnimation), (nil, nil, false, .withAnimation),
        (true, false, true, .on), (true, false, false, .on),
        (false, false, false, .off), (false, true, true, .on), (false, nil, true, .on),
    ] as [(Bool?, Bool?, Bool, EnhancedUpscalingMode)])
    func theRetired1080pSwitchFolds(enhanced: Bool?, lineArt: Bool?, fullHD: Bool, expected: EnhancedUpscalingMode) {
        let defaults = scratch("fold")
        if let enhanced { defaults.set(enhanced, forKey: "playback.enhancedUpscaling") }
        if let lineArt { defaults.set(lineArt, forKey: "playback.lineArtUpscaling") }
        defaults.set(fullHD, forKey: "playback.fullHDUpscaling")
        for _ in 0..<2 {
            let prefs = PlaybackPreferences(store: defaults, scope: "s:alice", device: DevicePreferences(store: defaults))
            #expect(prefs.upscalingMode == expected)
        }
        #expect(defaults.object(forKey: "playback.fullHDUpscaling") == nil)
    }

    /// The chip turns the setting off for one video and back to what it names, never past it.
    @Test func chipReturnsToTheSetting() {
        #expect(PlayerViewModel.upscaleSwitch(false, override: true) == false)
        #expect(PlayerViewModel.upscaleSwitch(true, override: true) == true)
        #expect(PlayerViewModel.upscaleSwitch(true, override: nil) == true)
        #expect(PlayerViewModel.upscaleSwitch(true, override: false) == false)
        #expect(PlayerViewModel.upscaleSwitch(true, override: nil, isMultiviewTile: true) == false)
        #expect(PlayerViewModel.upscaleSwitch(true, override: nil, needsNativePath: true) == false)
    }

    /// The Off that Picture in Picture set goes along to the next episode in the window, and only there.
    @Test func theOffFollowsTheWindowToTheNextEpisode() {
        #expect(PlayerViewModel.overrideForNextItem(false, inPictureInPicture: true) == false)
        #expect(PlayerViewModel.overrideForNextItem(false, inPictureInPicture: false) == nil)
        #expect(PlayerViewModel.overrideForNextItem(nil, inPictureInPicture: true) == nil)
        #expect(PlayerViewModel.overrideForNextItem(true, inPictureInPicture: true) == nil)
    }

    /// Turned back on, but the engine kept the title native: the chip goes instead of reading On.
    @Test func chipDoesNotClaimAnUpscaleTheEngineRefused() {
        #expect(PlayerViewModel.overrideAfterReload(true, backend: .native) == nil)
        #expect(PlayerViewModel.overrideAfterReload(true, backend: .software) == true)
        #expect(PlayerViewModel.overrideAfterReload(false, backend: .native) == false)
    }

    @Test func lineArtLabelNamesTheResampleOnlyWhenTwoTimesMisses() {
        #expect(StatsOverlayView.upscaleLabel(
            sourceSize: CGSize(width: 1920, height: 1080), mlScale: nil, targetSize: CGSize(width: 3840, height: 2160),
            degraded: false, disabledReason: nil, lineArt: true) == "1920×1080 → Restore → Line Art 2x → 3840×2160")
        #expect(StatsOverlayView.upscaleLabel(
            sourceSize: CGSize(width: 1920, height: 1080), mlScale: nil, targetSize: CGSize(width: 3840, height: 2160),
            degraded: true, disabledReason: nil, lineArt: true) == "1920×1080 → Line Art 2x → 3840×2160")
        #expect(StatsOverlayView.upscaleLabel(
            sourceSize: CGSize(width: 1280, height: 720), mlScale: nil, targetSize: CGSize(width: 3840, height: 2160),
            degraded: false, disabledReason: nil, lineArt: true) == "1280×720 → Restore → Line Art 2x → Bilinear → 3840×2160")
    }

    /// AetherEngine#1317: the label names the rung the engine runs, and follows it down after an overrun.
    @Test func lineArtLabelNamesTheRung() {
        let fullHD = CGSize(width: 1920, height: 1080), uhd = CGSize(width: 3840, height: 2160)
        #expect(StatsOverlayView.upscaleLabel(
            sourceSize: fullHD, mlScale: nil, targetSize: uhd, degraded: false, disabledReason: nil, lineArt: true,
            lineArtRung: LineArtSettings()) == "1920×1080 → Restore S → Line Art 2x S → 3840×2160")
        #expect(StatsOverlayView.upscaleLabel(
            sourceSize: fullHD, mlScale: nil, targetSize: uhd, degraded: false, disabledReason: nil, lineArt: true,
            lineArtRung: LineArtSettings(mode: .restoreSoft, size: .medium))
            == "1920×1080 → Restore Soft M → Line Art 2x M → 3840×2160")
        #expect(StatsOverlayView.upscaleLabel(
            sourceSize: fullHD, mlScale: nil, targetSize: uhd, degraded: true, disabledReason: nil, lineArt: true,
            lineArtRung: LineArtSettings(mode: .upscaleOnly)) == "1920×1080 → Line Art 2x S → 3840×2160")
    }

    /// AetherEngine#1317: Sharp by default (the mode the scaler ran before), a device value, and each style
    /// asks the engine for its Anime4K mode.
    @Test func animationStyleDefaultsToSharpAndMapsToTheEngineModes() {
        let defaults = scratch("style")
        let device = DevicePreferences(store: defaults)
        #expect(device.animationStyle == .sharp)
        let alice = PlaybackPreferences(store: defaults, scope: "s:alice", device: device)
        alice.animationStyle = .natural
        #expect(defaults.string(forKey: "playback.animationStyle") == "natural")
        #expect(PlaybackPreferences(store: defaults, scope: "s:bob", device: device).animationStyle == .natural)
        #expect(DevicePreferences(store: defaults).animationStyle == .natural)
        #expect(AnimationUpscalingStyle.sharp.lineArtMode == .restore)
        #expect(AnimationUpscalingStyle.soft.lineArtMode == .restoreSoft)
        #expect(AnimationUpscalingStyle.natural.lineArtMode == .upscaleOnly)
    }

    /// AetherEngine#1317: the larger networks only where the GPU has room, and the engine steps down anyway.
    @Test func lineArtSizeFollowsTheDevice() {
        let gib: UInt64 = 1 << 30
        #expect(PlayerViewModel.lineArtSize(isMac: true, isPad: false, physicalMemory: 8 * gib) == .medium)
        #expect(PlayerViewModel.lineArtSize(isMac: false, isPad: true, physicalMemory: 8 * gib) == .medium)
        #expect(PlayerViewModel.lineArtSize(isMac: false, isPad: true, physicalMemory: 6 * gib) == .small)
        #expect(PlayerViewModel.lineArtSize(isMac: false, isPad: false, physicalMemory: 8 * gib) == .small)
        #expect(PlayerViewModel.lineArtSize(isMac: false, isPad: false, physicalMemory: 4 * gib) == .small)
    }

    /// AetherEngine#1039: the picker is two device switches, and the line-art one means nothing while
    /// upscaling is off.
    @Test func pickerMapsOntoTheTwoSwitches() {
        let defaults = scratch("mode")
        let device = DevicePreferences(store: defaults)
        let prefs = PlaybackPreferences(store: defaults, scope: "s:alice", device: device)
        #expect(prefs.upscalingMode == .withAnimation)
        prefs.upscalingMode = .withAnimation
        #expect(device.enhancedUpscaling && device.lineArtUpscaling)
        #expect(DevicePreferences(store: defaults).lineArtUpscaling)
        prefs.upscalingMode = .on
        #expect(device.enhancedUpscaling && !device.lineArtUpscaling)
        prefs.upscalingMode = .off
        #expect(!device.enhancedUpscaling && !device.lineArtUpscaling)
        #expect(EnhancedUpscalingMode(enhanced: false, lineArt: true) == .off)
    }

    @Test(arguments: [
        (["Science Fiction", "Animation"], true), (["Anime"], true), (["Animación", "Familia"], true),
        (["アニメ"], true), (["Мультфильм"], true), (["ANIMATION"], true),
        (["Drama", "Comedy"], false), ([], false), (["Animal Planet"], false),
    ])
    func animationIsReadFromTheGenres(genres: [String], expected: Bool) {
        #expect(PlayerViewModel.isAnimation(genres: genres) == expected)
    }
}
