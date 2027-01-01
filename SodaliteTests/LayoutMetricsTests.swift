import Testing
import SwiftUI
@testable import Sodalite

struct LayoutMetricsTests {
    @Test func compactTierIsPhoneScale() {
        let m = LayoutMetrics.metrics(compact: true, isTV: false)
        #expect(m == .compact)
        #expect(m.posterSize == CGSize(width: 120, height: 180))
        #expect(m.rowInset == 16)
    }

    @Test func regularTierIsIpadScale() {
        let m = LayoutMetrics.metrics(compact: false, isTV: false)
        #expect(m == .regular)
        #expect(m.posterSize == CGSize(width: 160, height: 240))
    }

    @Test func tvWinsOverSizeClass() {
        #expect(LayoutMetrics.metrics(compact: true, isTV: true) == .tv)
        #expect(LayoutMetrics.tv.posterSize == CGSize(width: 220, height: 330))
    }

    /// Sodalite#140. Home asked `contentLeading` beside the rail while Catalog and Search kept
    /// charging their own `rowInset` on top of it, so two tabs indented 10pt apart on the same TV.
    /// One question, one answer, for every tier.
    @Test func everyTierAnswersTheShellsEdgeBesideTheRail() {
        for m in [LayoutMetrics.tv, .regular, .compact] {
            #expect(m.rowLeading(shellPaysLeading: true) == SidebarMetrics.contentLeading)
            #expect(m.screenLeading(shellPaysLeading: true) == SidebarMetrics.contentLeading)
            // Without a rail nothing moves: each tier keeps the margin it always had.
            #expect(m.rowLeading(shellPaysLeading: false) == m.rowInset)
            #expect(m.screenLeading(shellPaysLeading: false) == m.screenHInset)
        }
    }

    @Test func sizeForStyleMapsCorrectly() {
        #expect(LayoutMetrics.tv.size(for: .poster) == CGSize(width: 220, height: 330))
        #expect(LayoutMetrics.tv.size(for: .landscape) == CGSize(width: 360, height: 202))
        #expect(LayoutMetrics.compact.size(for: .square) == CGSize(width: 120, height: 120))
    }

    @Test func screenInsetTiers() {
        #expect(LayoutMetrics.tv.screenHInset == 80)
        #expect(LayoutMetrics.tv.screenVInset == 60)
        #expect(LayoutMetrics.regular.screenHInset == 40)
        #expect(LayoutMetrics.regular.screenVInset == 32)
        #expect(LayoutMetrics.compact.screenHInset == 16)
        #expect(LayoutMetrics.compact.screenVInset == 16)
    }

    /// The grid minimum has to move with the card, or a scaled card overflows the column the grid
    /// laid out for an unscaled one. The invariant is not "minimum >= card width", which is false on
    /// the phone by design (108pt columns hold 120pt cards so three fit): it is that the ratio
    /// between the two does not depend on the setting.
    @Test func gridMinimumTracksTheCardScale() {
        for m in [LayoutMetrics.tv, .regular, .compact] {
            #expect(m.gridColumnMinimum(cardScale: 1) == m.gridMinimum)
            for scale in [AppearancePreferences.largeCardScale, 1.5, 2] as [CGFloat] {
                let cardRatio = m.gridColumnMinimum(cardScale: scale) / (m.posterSize.width * scale)
                let unscaled = m.gridMinimum / m.posterSize.width
                #expect(abs(cardRatio - unscaled) < 0.0001)
            }
        }
    }

    /// The case from the report: seven 223pt columns were fitted for cards drawn at 286pt, so the
    /// tvOS row ran 442pt past a 1800pt content width. Five columns is what the scaled minimum buys.
    @Test func largeCardsNoLongerOverflowTheTvRow() {
        let m = LayoutMetrics.tv
        let scale = AppearancePreferences.largeCardScale
        let available: CGFloat = 1920 - 2 * m.gridInset
        let cardWidth = m.posterSize.width * scale

        func columnsFitting(minimum: CGFloat) -> Int {
            Int(((available + m.gridSpacing) / (minimum + m.gridSpacing)).rounded(.down))
        }
        let before = columnsFitting(minimum: m.gridMinimum)
        let after = columnsFitting(minimum: m.gridColumnMinimum(cardScale: scale))

        #expect(CGFloat(before) * cardWidth + CGFloat(before - 1) * m.gridSpacing > available)
        #expect(CGFloat(after) * cardWidth + CGFloat(after - 1) * m.gridSpacing <= available)
    }

    /// A library of landscape covers was one 200pt column down the middle of an iPhone (Discord,
    /// 2026-12-31). Two columns on every upright iPhone, beside the alphabet rail too.
    @Test func landscapeGridGetsTwoColumnsOnAPhone() {
        let m = LayoutMetrics.compact
        let minimum = m.gridColumnMinimum(for: .landscape, cardScale: 1)
        for screen in [375, 390, 402, 420, 440] as [CGFloat] {
            for rail in [0, 24] as [CGFloat] {
                let width = screen - 2 * m.gridInset - rail
                #expect(GridScrollGeometry.columns(width: width, minimum: minimum, spacing: m.gridSpacing) == 2)
            }
        }
        // The card fits the tier's column everywhere else, so nothing moves there.
        #expect(LayoutMetrics.tv.gridColumnMinimum(for: .landscape, cardScale: 1) == LayoutMetrics.tv.landscapeSize.width)
        #expect(LayoutMetrics.regular.gridColumnMinimum(for: .landscape, cardScale: 1) == LayoutMetrics.regular.landscapeSize.width)
    }

    /// Large Cards leave one column there, and the card takes all of it.
    @Test func aLandscapeCardFillsItsColumnOnAPhoneOnly() {
        let scale = AppearancePreferences.largeCardScale
        let m = LayoutMetrics.compact
        let large = m.gridColumnMinimum(for: .landscape, cardScale: scale)
        for screen in [375, 402, 420, 440] as [CGFloat] {
            #expect(GridScrollGeometry.columns(width: screen - 2 * m.gridInset, minimum: large, spacing: m.gridSpacing) == 1)
        }
        #expect(MediaCard.gridSize(for: .landscape, metrics: .compact, scale: scale, fitWidth: 346)
            == CGSize(width: 346, height: 194))
        #expect(MediaCard.gridSize(for: .landscape, metrics: .compact, scale: 1, fitWidth: 165)
            == CGSize(width: 165, height: 92))
        #expect(MediaCard.gridSize(for: .landscape, metrics: .compact, scale: 1, fitWidth: nil)
            == LayoutMetrics.compact.landscapeSize)
        #expect(MediaCard.gridSize(for: .poster, metrics: .compact, scale: 1, fitWidth: 165)
            == LayoutMetrics.compact.posterSize)
        #expect(MediaCard.gridSize(for: .landscape, metrics: .tv, scale: 1, fitWidth: 400)
            == LayoutMetrics.tv.landscapeSize)
    }

    /// `landscapeSize` exists so the genre, provider and library rows line up with a landscape
    /// media row stacked above them on Home. The media card carries `cardScale`, so the tiles have
    /// to carry it as well or the setting breaks exactly the alignment the shared constant is for.
    @Test func tilesLineUpWithTheLandscapeCardAtEveryScale() {
        for m in [LayoutMetrics.tv, .regular, .compact] {
            #expect(m.tileSize(cardScale: 1) == m.landscapeSize)
            for scale in [AppearancePreferences.largeCardScale, 1.5, 2] as [CGFloat] {
                let card = m.size(for: .landscape)
                #expect(m.tileSize(cardScale: scale).width == card.width * scale)
                #expect(m.tileSize(cardScale: scale).height == card.height * scale)
            }
        }
    }

    /// The catalog's episode card keeps its own tuned tvOS size rather than the browse landscape
    /// tier, and that tuning has to survive the setting: it scales, it does not get replaced.
    @Test func theCatalogEpisodeCardScalesItsTunedSize() {
        for compact in [true, false] {
            let base = SeerrEpisodeCard.size(compact: compact, cardScale: 1)
            for scale in [AppearancePreferences.largeCardScale, 1.5] as [CGFloat] {
                let scaled = SeerrEpisodeCard.size(compact: compact, cardScale: scale)
                #expect(scaled.width == base.width * scale)
                #expect(scaled.height == base.height * scale)
            }
        }
        #if os(tvOS)
        #expect(SeerrEpisodeCard.size(compact: false, cardScale: 1) == CGSize(width: 320, height: 180))
        #expect(SeerrEpisodeCard.size(compact: false, cardScale: 1).width < LayoutMetrics.tv.landscapeSize.width)
        #endif
    }

    @Test func profileCardTiers() {
        #expect(LayoutMetrics.tv.profileCardSize == CGSize(width: 180, height: 180))
        #expect(LayoutMetrics.regular.profileCardSize == CGSize(width: 160, height: 160))
        #expect(LayoutMetrics.compact.profileCardSize == CGSize(width: 120, height: 120))
    }

    @Test func castPortraitTiers() {
        #expect(LayoutMetrics.tv.castPortrait == 180)
        #expect(LayoutMetrics.regular.castPortrait == 120)
        #expect(LayoutMetrics.compact.castPortrait == 100)
    }

    /// The label is the part that actually broke on tvOS (Sodalite#55): caption1 is 25pt there
    /// against 12pt on a phone, so the column has to be wider than the portrait, not equal to it.
    @Test func castLabelIsWiderThanPortraitOnTenFootTiers() {
        #expect(LayoutMetrics.tv.castLabelWidth == 220)
        #expect(LayoutMetrics.tv.castLabelWidth > LayoutMetrics.tv.castPortrait)
        #expect(LayoutMetrics.regular.castLabelWidth > LayoutMetrics.regular.castPortrait)
        #expect(LayoutMetrics.compact.castLabelWidth == LayoutMetrics.compact.castPortrait)
    }

    /// A bigger circle against an unchanged image request is just a blurrier circle.
    @Test func castImageWidthCoversTheRenderedCircle() {
        #expect(LayoutMetrics.tv.castImageWidth >= Int(LayoutMetrics.tv.castPortrait * 2))
        #expect(LayoutMetrics.regular.castImageWidth >= Int(LayoutMetrics.regular.castPortrait * 2))
        #expect(LayoutMetrics.compact.castImageWidth >= Int(LayoutMetrics.compact.castPortrait * 3))
    }
}
