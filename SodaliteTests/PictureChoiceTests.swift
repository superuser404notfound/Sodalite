import Testing
import Foundation
import CoreGraphics
import AetherEngine
@testable import Sodalite

/// Sodalite#118: Fill zooms past bars painted into the frame, from a detected area or a picked ratio.
struct PictureChoiceTests {
    private let wide = 16.0 / 9.0
    private let full = CGRect(x: 0, y: 0, width: 1, height: 1)
    private let tv = CGSize(width: 1920, height: 1080)

    @Test("the menu lists Original, Fit, Auto and the four ratios in order")
    func allChoicesInOrder() {
        #expect(PictureChoice.all == [.original, .fit, .fill(.auto), .fill(.r4x3), .fill(.r185), .fill(.r200),
                                      .fill(.r239)])
    }

    @Test("a picked ratio is a centred pillar or band of that ratio")
    func ratioAreaPillarAndLetterbox() throws {
        let pillar = try #require(PictureChoice.fill(.r4x3).area(presentationAspect: wide, detected: nil))
        #expect(abs(pillar.width - 0.75) < 0.001)
        #expect(abs(pillar.midX - 0.5) < 0.001)
        #expect(pillar.height == 1)
        let band = try #require(PictureChoice.fill(.r239).area(presentationAspect: wide, detected: nil))
        #expect(abs(band.height - 0.7438) < 0.001)
        #expect(abs(band.midY - 0.5) < 0.001)
        #expect(band.width == 1)
    }

    @Test("Auto uses the detected area and falls back to the full frame")
    func autoFallsBackToFullFrame() {
        #expect(PictureChoice.fill(.auto).area(presentationAspect: wide, detected: nil) == full)
        let found = PictureArea(rect: CGRect(x: 0, y: 0.128, width: 1, height: 0.744), snappedRatio: 2.39)
        #expect(PictureChoice.fill(.auto).area(presentationAspect: wide, detected: found) == found.rect)
    }

    @Test("Original has no area")
    func originalHasNoArea() {
        #expect(PictureChoice.original.area(presentationAspect: wide, detected: nil) == nil)
    }

    @Test("only Auto greys out, and only once a scan says it would change nothing")
    func onlyAutoCanBeDisabled() {
        let finished = PictureChoice.isEnabled(.fill(.auto), presentationSize: tv, surface: tv,
                                               detected: .fullFrame, scanState: .finished)
        #expect(!finished)
        let unavailable = PictureChoice.isEnabled(.fill(.auto), presentationSize: tv, surface: tv,
                                                  detected: nil, scanState: .unavailable)
        #expect(!unavailable)
        let scanning = PictureChoice.isEnabled(.fill(.auto), presentationSize: tv, surface: tv,
                                               detected: nil, scanState: .scanning)
        #expect(scanning)
        let pillarboxed = PictureChoice.isEnabled(.fill(.auto), presentationSize: CGSize(width: 1440, height: 1080),
                                                  surface: tv, detected: .fullFrame, scanState: .finished)
        #expect(pillarboxed)
        let scope = PictureArea(rect: CGRect(x: 0, y: 0.128, width: 1, height: 0.744), snappedRatio: 2.39)
        #expect(PictureChoice.isEnabled(.fill(.auto), presentationSize: tv, surface: tv,
                                        detected: scope, scanState: .finished))
    }

    @Test("manual ratios and Original stay enabled")
    func manualRatiosAlwaysEnabled() {
        for choice in PictureChoice.all where !choice.followsDetection {
            #expect(PictureChoice.isEnabled(choice, presentationSize: tv, surface: tv,
                                            detected: .fullFrame, scanState: .finished))
        }
    }

    @Test("ratio labels read like a cinema ratio")
    func ratioLabels() {
        #expect(PictureChoice.ratioLabel(4.0 / 3.0) == "4:3")
        #expect(PictureChoice.ratioLabel(1.78) == "16:9")
        #expect(PictureChoice.ratioLabel(1.85) == "1.85:1")
        #expect(PictureChoice.ratioLabel(2.0) == "2.00:1")
        #expect(PictureChoice.ratioLabel(2.39) == "2.39:1")
    }

    @Test("titles compose the Fill word with Auto or the ratio")
    func titles() {
        let scope = PictureArea(rect: CGRect(x: 0, y: 0.128, width: 1, height: 0.744), snappedRatio: 2.39)
        #expect(PictureChoice.fill(.auto).fillTitle(fill: "Fill", auto: "Auto", detected: nil) == "Fill (Auto)")
        #expect(PictureChoice.fill(.auto).fillTitle(fill: "Fill", auto: "Auto", detected: scope) == "Fill (Auto, 2.39:1)")
        #expect(PictureChoice.fill(.auto).fillTitle(fill: "Fill", auto: "Auto", detected: .fullFrame) == "Fill (Auto)")
        #expect(PictureChoice.fill(.r185).fillTitle(fill: "Fill", auto: "Auto", detected: scope) == "Fill (1.85:1)")
    }

    // MARK: - Fit (Sodalite#271)

    private let phone = CGSize(width: 2556, height: 1179)
    private let scope = PictureArea(rect: CGRect(x: 0, y: 0.128, width: 1, height: 0.744), snappedRatio: 2.39)

    @Test("Fit zooms to the detected area and keeps it whole, Fill covers")
    func fitUsesDetectedAreaWithFitScaling() {
        #expect(PictureChoice.fit.area(presentationAspect: wide, detected: scope) == scope.rect)
        #expect(PictureChoice.fit.area(presentationAspect: wide, detected: nil) == full)
        #expect(PictureChoice.fit.scaling == .fit)
        #expect(PictureChoice.fill(.auto).scaling == .cover)
        #expect(PictureChoice.original.scaling == .cover)
        #expect(PictureChoice.fit.pictureMode == .fit)
        #expect(PictureChoice.fit.followsDetection)
        #expect(!PictureChoice.fill(.r239).followsDetection)
    }

    @Test("Fit greys out where it would show the same as Original")
    func fitGreysOutWithoutBars() {
        // A real 2.39 file on a phone: nothing painted in, Fit equals Original.
        let scopeFile = CGSize(width: 1920, height: 804)
        #expect(!PictureChoice.isEnabled(.fit, presentationSize: scopeFile, surface: phone,
                                         detected: .fullFrame, scanState: .finished))
        // Fill on the same file still crops, so it stays available.
        #expect(PictureChoice.isEnabled(.fill(.auto), presentationSize: scopeFile, surface: phone,
                                        detected: .fullFrame, scanState: .finished))
        // A 2.39 band painted into 16:9: Fit has something to do.
        #expect(PictureChoice.isEnabled(.fit, presentationSize: tv, surface: phone,
                                        detected: scope, scanState: .finished))
        #expect(PictureChoice.isEnabled(.fit, presentationSize: tv, surface: phone,
                                        detected: nil, scanState: .scanning))
    }

    @MainActor
    @Test("Fit scans like Fill (Auto); a picked ratio does not")
    func fitStartsAScan() {
        #expect(PlayerViewModel.shouldScanPictureArea(choice: .fit, hasStartedPlaying: true,
                                                      isLive: false, isPreroll: false))
        #expect(!PlayerViewModel.shouldScanPictureArea(choice: .fill(.r185), hasStartedPlaying: true,
                                                       isLive: false, isPreroll: false))
    }

    @Test("the Fit title names the found ratio and never says Auto")
    func fitTitles() {
        #expect(PictureChoice.fit.fitTitle(fit: "Fit", detected: nil) == "Fit")
        #expect(PictureChoice.fit.fitTitle(fit: "Fit", detected: .fullFrame) == "Fit")
        #expect(PictureChoice.fit.fitTitle(fit: "Fit", detected: scope) == "Fit (2.39:1)")
        #expect(PictureChoice.fit.logName == "fit")
    }
}
