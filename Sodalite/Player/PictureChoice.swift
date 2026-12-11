import CoreGraphics
import Foundation
import AetherEngine

/// The ratio Fill zooms to: detected (`auto`) or picked by hand (Sodalite#118).
enum FillRatio: String, CaseIterable, Sendable {
    case auto, r4x3, r185, r200, r239

    var aspect: Double? {
        switch self {
        case .auto: return nil
        case .r4x3: return 4.0 / 3.0
        case .r185: return 1.85
        case .r200: return 2.00
        case .r239: return 2.39
        }
    }
}

/// Where a scan for the picture area stands, for greying out Fill (Auto) only when it has nothing
/// left to find.
enum PictureAreaScanState: Sendable, Equatable {
    case idle, scanning, finished, unavailable
}

/// One row of the in-player picture menu. Fill zooms until the picture covers the screen, which on
/// a film with bars painted into a 16:9 file means zooming past those bars. Fit zooms past the same
/// bars only until the picture touches the screen's edge on one axis, so nothing of it is cut off:
/// a 2.39 film on a phone keeps its full width with bars above and below (Sodalite#271).
enum PictureChoice: Hashable, Sendable {
    case original
    case fit
    case fill(FillRatio)

    static let all: [PictureChoice] = [.original, .fit] + FillRatio.allCases.map { .fill($0) }

    /// The part of the picture that should cover (Fill) or fit (Fit) the screen, normalized to the
    /// frame. nil for Original. A picked ratio is centred and fitted inside the picture plane.
    func area(presentationAspect: Double, detected: PictureArea?) -> CGRect? {
        let ratio: FillRatio
        switch self {
        case .original: return nil
        case .fit: ratio = .auto
        case .fill(let picked): ratio = picked
        }
        guard let aspect = ratio.aspect, presentationAspect > 0 else {
            return detected?.rect ?? CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        if aspect > presentationAspect {
            let h = presentationAspect / aspect
            return CGRect(x: 0, y: (1 - h) / 2, width: 1, height: h)
        }
        let w = aspect / presentationAspect
        return CGRect(x: (1 - w) / 2, y: 0, width: w, height: 1)
    }

    /// How the area meets the screen: Fit keeps all of it, everything else covers.
    var scaling: PictureScaling { self == .fit ? .fit : .cover }

    /// Fit and Fill (Auto) zoom to what the scan found, so only they start one.
    var followsDetection: Bool { self == .fit || self == .fill(.auto) }

    /// Only the detected choices can grey out: once a scan has finished (or cannot run) and the zoom
    /// they would apply changes nothing. A hand-picked ratio stays available, it is the override for
    /// exactly the cases the conservative detection gets wrong.
    static func isEnabled(_ choice: PictureChoice, presentationSize: CGSize, surface: CGSize,
                          detected: PictureArea?, scanState: PictureAreaScanState) -> Bool {
        guard choice.followsDetection else { return true }
        guard scanState == .finished || scanState == .unavailable else { return true }
        guard presentationSize.width > 0, presentationSize.height > 0,
              surface.width > 0, surface.height > 0 else { return true }
        let area = detected?.rect ?? CGRect(x: 0, y: 0, width: 1, height: 1)
        return PictureFillGeometry.changesPicture(presentationSize: presentationSize, area: area, bounds: surface,
                                                  scaling: choice.scaling)
    }

    static func ratioLabel(_ ratio: Double) -> String {
        if abs(ratio - 4.0 / 3.0) < 0.01 { return "4:3" }
        if abs(ratio - 1.78) < 0.01 { return "16:9" }
        return String(format: "%.2f:1", locale: Locale(identifier: "en_US_POSIX"), ratio)
    }

    /// "Fit", "Fit (2.39:1)" once a ratio was found. Fit has no picked ratios, so it needs no "Auto".
    static func fitTitle(fit: String, detected: PictureArea?) -> String {
        if let found = detected, !found.isFullFrame, let snapped = found.snappedRatio {
            return "\(fit) (\(Self.ratioLabel(snapped)))"
        }
        return fit
    }

    /// "Fill (Auto)", "Fill (Auto, 2.39:1)" once a ratio was found, "Fill (1.85:1)" for a pick. The
    /// two words come from the catalog, so every language composes the same way.
    func fillTitle(fill: String, auto: String, detected: PictureArea?) -> String {
        guard case .fill(let ratio) = self else { return fill }
        if let aspect = ratio.aspect { return "\(fill) (\(Self.ratioLabel(aspect)))" }
        if let found = detected, !found.isFullFrame, let snapped = found.snappedRatio {
            return "\(fill) (\(auto), \(Self.ratioLabel(snapped)))"
        }
        return "\(fill) (\(auto))"
    }

    /// For log lines: "original", "fill.auto", "fill.r239".
    var logName: String {
        switch self {
        case .original: return "original"
        case .fit: return "fit"
        case .fill(let ratio): return "fill.\(ratio.rawValue)"
        }
    }

    var pictureMode: PlaybackPreferences.PictureMode {
        switch self {
        case .original: return .original
        case .fit: return .fit
        case .fill: return .fill
        }
    }
}
