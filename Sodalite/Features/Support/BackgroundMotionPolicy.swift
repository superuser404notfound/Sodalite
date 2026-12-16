import Observation
import SwiftUI

enum BackgroundMotionPolicy {
    static func allowsMotion(
        sceneActive: Bool,
        reduceMotion: Bool,
        lowPower: Bool,
        playerActive: Bool,
        covered: Bool,
        lowEndDevice: Bool = isLowEndDevice
    ) -> Bool {
        sceneActive
            && !reduceMotion
            && !lowPower
            && !playerActive
            && !covered
            && !lowEndDevice
    }

    /// How often a moving background redraws. Both glows are soft and travel a few points a
    /// frame at this rate; at 30 every frame under the shell's glass was a fresh blur, which hitched
    /// a quarter of an idle Home's frames on an A15 (Wohnzimmer, 2026-12-16).
    static let frameInterval: TimeInterval = 1.0 / 15

    /// The Apple TV HD (A8) and the first Apple TV 4K (A10X) keep the background still. Every
    /// frame of motion re-blurs each material above it, and on those GPUs that alone was enough
    /// to make tab switches and settings scroll stutter (Discord report, tvOS 26.6.1).
    static let isLowEndDevice: Bool = isLowEnd(model: hardwareModel)

    static func isLowEnd(model: String) -> Bool {
        lowEndModels.contains(model)
    }

    private static let lowEndModels: Set<String> = ["AppleTV5,3", "AppleTV6,2"]

    private static var hardwareModel: String {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }
}

@MainActor
@Observable
final class BackgroundVisibilityMonitor {
    static let shared = BackgroundVisibilityMonitor()
    private var coverTokens: Set<UUID> = []
    private var rendererDepths: [UUID: Int] = [:]

    var isCovered: Bool { !coverTokens.isEmpty }
    var coverCount: Int { coverTokens.count }
    var rendererCount: Int { rendererDepths.count }
    var highestRendererDepth: Int? { rendererDepths.values.max() }

    func setCover(_ token: UUID, presented: Bool) {
        if presented {
            coverTokens.insert(token)
        } else {
            coverTokens.remove(token)
        }
    }

    func setRenderer(_ token: UUID, depth: Int?) {
        if let depth {
            rendererDepths[token] = depth
        } else {
            rendererDepths.removeValue(forKey: token)
        }
    }

    func permitsMotion(at depth: Int) -> Bool {
        !isCovered && highestRendererDepth == depth
    }
}

private struct BackgroundSurfaceDepthKey: EnvironmentKey {
    static let defaultValue = 0
}

extension EnvironmentValues {
    var backgroundSurfaceDepth: Int {
        get { self[BackgroundSurfaceDepthKey.self] }
        set { self[BackgroundSurfaceDepthKey.self] = newValue }
    }
}

private struct BackgroundCoverPresenceModifier: ViewModifier {
    @State private var token = UUID()
    @State private var monitor = BackgroundVisibilityMonitor.shared

    func body(content: Content) -> some View {
        content
            .onAppear { monitor.setCover(token, presented: true) }
            .onDisappear { monitor.setCover(token, presented: false) }
    }
}

extension View {
    func pausesAppBackgroundMotion() -> some View {
        modifier(BackgroundCoverPresenceModifier())
    }
}
