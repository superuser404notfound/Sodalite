import Testing
import Foundation
import SwiftUI
import UIKit
@testable import Sodalite

/// Sodalite#99 replaced a 10pt full-bleed bar with an inset capsule plus a remaining-time label.
/// What is pinned here is the intent: the row is a fraction of the tier's poster width like every
/// other artwork overlay, it never draws on a finished item, and the label only exists where there
/// is a real resume point to measure from.
@MainActor
struct ResumeCapsuleTests {

    private let tiers: [(name: String, metrics: LayoutMetrics)] = [
        ("tvOS", .tv), ("iPad", .regular), ("iPhone", .compact),
    ]
    /// The Appearance setting is a switch, not a slider: normal cards or large ones.
    private let scales: [CGFloat] = [1.0, AppearancePreferences.largeCardScale]

    private func decodeItem(_ json: String) throws -> JellyfinItem {
        try JSONDecoder().decode(JellyfinItem.self, from: Data(json.utf8))
    }

    // MARK: - Geometry

    /// The whole point of sizing off the poster width: a landscape card and the poster beside it
    /// wear the same row, and the setting moves both.
    @Test func everyMetricTracksTheCardScale() {
        let width = LayoutMetrics.tv.posterSize.width
        for metric in [PosterBadgeMetrics.checkInset, PosterBadgeMetrics.trackHeight,
                       PosterBadgeMetrics.labelGap, PosterBadgeMetrics.remainingLabelSize] {
            #expect(metric(width, AppearancePreferences.largeCardScale) > metric(width, 1.0))
        }
    }

    /// The band this replaces was a fixed 10pt, which is 4.5 percent of a TV poster and 8.3 percent
    /// of a phone one: heaviest exactly where there is least room. Every tier now lands in the same
    /// narrow band instead.
    @Test func theCapsuleKeepsOneWeightAcrossTiers() {
        for tier in tiers {
            let width = tier.metrics.posterSize.width
            let ratio = PosterBadgeMetrics.trackHeight(posterWidth: width, scale: 1) / width
            #expect(ratio >= 0.025 && ratio <= 0.035, "\(tier.name) capsule is \(ratio * 100)% of the poster")
        }
    }

    /// A hairline is not a meter. The floor is what keeps the smallest tier honest.
    @Test func theCapsuleNeverFallsBelowItsFloor() {
        for tier in tiers {
            for scale in scales {
                let height = PosterBadgeMetrics.trackHeight(posterWidth: tier.metrics.posterSize.width, scale: scale)
                #expect(height >= 3, "\(tier.name) at \(scale) is \(height)pt")
            }
        }
    }

    /// The badge is read from the sofa on every Continue Watching card, a corner pill is a tag, so
    /// the badge stands one step above it (Sodalite#176). They were one size while the number was
    /// bare, because a naked number as large as a scrimmed pill dominated the card.
    @Test func theBadgeIsNeverSmallerThanThePill() {
        for tier in tiers {
            for scale in scales {
                let width = tier.metrics.posterSize.width
                let label = PosterBadgeMetrics.remainingLabelSize(posterWidth: width, scale: scale)
                #expect(label >= PosterBadgeMetrics.fontSize(posterWidth: width, scale: scale))
                #expect(label >= 10, "\(tier.name) at \(scale) is \(label)pt, below reading size")
            }
        }
        let tv = LayoutMetrics.tv.posterSize.width
        #expect(PosterBadgeMetrics.remainingLabelSize(posterWidth: tv, scale: 1)
                > PosterBadgeMetrics.fontSize(posterWidth: tv, scale: 1))
    }

    /// What the guard costs, per language: the badge is dropped where a card cannot hold it next to
    /// a meter of the minimum share, and that must stay the one case it was built for. The badge's
    /// padding moved this once already, silently taking every Russian hour form off the phone
    /// poster, which is why it is measured and not reasoned.
    @Test func onlyTheLongestHourFormOnTheSmallestPosterLosesItsBadge() {
        let locales = ["cs", "da", "de", "el", "en", "es", "fi", "fr", "hr", "hu", "it", "ja", "ko",
                       "nb", "nl", "pl", "pt-BR", "pt-PT", "ro", "ru", "sk", "sv", "tr", "uk",
                       "zh-Hans", "zh-Hant"]
        var dropped: [String] = []
        for tier in tiers {
            let width = tier.metrics.posterSize.width
            let size = PosterBadgeMetrics.remainingLabelSize(posterWidth: width, scale: 1)
            let font = UIFont.systemFont(ofSize: size, weight: .semibold)
            let available = width - 2 * PosterBadgeMetrics.checkInset(posterWidth: width, scale: 1)
            let fixed = width * PosterBadgeMetrics.minimumTrackShare
                + PosterBadgeMetrics.labelGap(posterWidth: width, scale: 1)
                + 2 * size * PosterBadgeMetrics.pillHorizontalPadding
            for identifier in locales {
                let text = Duration.seconds(3 * 3600 + 48 * 60).formatted(
                    .units(allowed: [.hours, .minutes], width: .narrow, fractionalPart: .hide(rounded: .up))
                        .locale(Locale(identifier: identifier)))
                let textWidth = (text as NSString).size(withAttributes: [.font: font]).width
                if fixed + textWidth > available { dropped.append("\(tier.name) \(identifier)") }
            }
        }
        #expect(dropped == ["iPhone zh-Hans"])
    }

    /// The guard that drops the label. It is a share of the card, so it holds at both card scales
    /// without a second number: every term of the row scales together.
    @Test func theGuardLeavesTheMeterMoreThanAThirdOfTheCard() {
        #expect(PosterBadgeMetrics.minimumTrackShare > 0.3)
        #expect(PosterBadgeMetrics.minimumTrackShare < 0.5)
        for tier in tiers {
            let width = tier.metrics.posterSize.width
            for scale in scales {
                let minimum = width * PosterBadgeMetrics.minimumTrackShare * scale
                let available = width * scale - 2 * PosterBadgeMetrics.checkInset(posterWidth: width, scale: scale)
                #expect(minimum < available, "\(tier.name) at \(scale) cannot fit its own minimum")
            }
        }
    }

    // MARK: - When the row is drawn

    /// The defect: a finished item drew a full bar AND the watched check, one state twice. It shows
    /// up without a server round-trip, because `setResumePosition` writes both past the threshold.
    @Test func aFinishedItemDrawsNothing() throws {
        var item = try decodeItem(#"{"Id":"m","Name":"M","Type":"Movie","RunTimeTicks":1000}"#)
        item.setResumePosition(1000)
        #expect(item.userData?.played == true)
        #expect(item.userData?.playedPercentage == 100)
        #expect(ResumeIndicator.fraction(playedPercentage: item.userState?.playedPercentage,
                                         position: item.userState?.position) == nil)
    }

    @Test func anUntouchedItemDrawsNothing() {
        #expect(ResumeIndicator.fraction(playedPercentage: nil, position: Duration(jellyfinTicks: 5)) == nil)
        #expect(ResumeIndicator.fraction(playedPercentage: 0, position: Duration(jellyfinTicks: 5)) == nil)
    }

    /// A container carries a percentage that counts its CHILDREN, never a resume position, and the
    /// bar means "you are partway through this one thing". Drawing it on a series poster advertises
    /// a resume point that does not exist: #99 said as much when it excluded music albums on exactly
    /// this ground, but the exclusion never reached the code, so every favourited series wore a
    /// capsule for the share of its episodes watched (Sodalite#135).
    @Test func aContainerDrawsNothing() throws {
        let series = try decodeItem(#"{"Id":"s","Name":"S","Type":"Series","UserData":{"PlayedPercentage":85,"Played":false}}"#)
        #expect(series.userData?.playedPercentage == 85)
        #expect(series.userData?.playbackPositionTicks == nil)
        #expect(ResumeIndicator.fraction(playedPercentage: series.userState?.playedPercentage,
                                         position: series.userState?.position) == nil)
    }

    /// A series: a percentage that counts episodes watched, and no playback position behind it.
    private func card(_ style: MediaCardStyle, posterProgress: Bool,
                      percentage: Double? = 85, played: Bool = false, position: Int64? = nil) -> Double? {
        ResumeIndicator.cardFraction(style: style, posterProgressEnabled: posterProgress,
                                     playedPercentage: percentage, isPlayed: played,
                                     position: position.map(Duration.init(jellyfinTicks:)))
    }

    /// The episode card asks for a resume POINT and is unaffected by the poster setting.
    @Test func theEpisodeCardNeedsARealResumePoint() {
        #expect(card(.landscape, posterProgress: false, position: 420) == 0.85)
        #expect(card(.landscape, posterProgress: true, position: 420) == 0.85)
        #expect(card(.landscape, posterProgress: true, position: nil) == nil)
    }

    /// The defect the first cut of #136 shipped: with the setting ON, a series poster still drew
    /// nothing, because the container gate sat underneath it and a series has no
    /// `playbackPositionTicks`. That left the switch inert on a Favourites row, which is all series,
    /// so it was inert on exactly the rows it was asked for.
    @Test func thePosterShowsAContainerShareWhenAskedTo() {
        #expect(card(.poster, posterProgress: true) == 0.85)
        #expect(card(.poster, posterProgress: false) == nil)
    }

    @Test func aFinishedItemStillDrawsNothingOnEitherCard() {
        #expect(card(.poster, posterProgress: true, percentage: 100, played: true) == nil)
        #expect(card(.landscape, posterProgress: true, percentage: 100, played: true, position: 0) == nil)
    }

    /// A watched item that is being watched AGAIN keeps its resume point. Jellyfin's
    /// `UpdatePlayState` writes the position and never touches `Played` when the stop lands between
    /// `MinResumePct` and `MaxResumePct`, so "seen once, three minutes in again" is a state the
    /// server hands out on its own, and for a children's series it is the normal one. The card drew
    /// nothing for it while the Top Shelf cell beside it drew the bar, because `TopShelfProgress`
    /// never had the watched gate this rule carried.
    @Test func aRewatchedEpisodeKeepsItsResumePoint() {
        #expect(ResumeIndicator.fraction(playedPercentage: 49, position: Duration(jellyfinTicks: 2_060_000_000)) == 0.49)
        #expect(card(.landscape, posterProgress: false, percentage: 49,
                     played: true, position: 2_060_000_000) == 0.49)
    }

    /// The poster asks the other question, and for a re-watched MOVIE it has the same answer: a
    /// watched percentage with a position behind it is a share, not a finished item. Only a
    /// container, which is watched at 100 percent and has no position, still draws nothing.
    @Test func theRewatchedPosterFollowsTheEpisodeCard() {
        #expect(card(.poster, posterProgress: true, percentage: 49,
                     played: true, position: 2_060_000_000) == 0.49)
        #expect(card(.poster, posterProgress: true, percentage: 100, played: true) == nil)
    }

    /// The album card answers neither question, having no per-item progress of its own (#135).
    @Test func theAlbumCardNeverCarriesProgress() {
        #expect(card(.square, posterProgress: false, position: 420) == nil)
        #expect(card(.square, posterProgress: true, position: 420) == nil)
    }

    @Test func aStartedItemDrawsItsShare() {
        #expect(ResumeIndicator.fraction(playedPercentage: 42, position: Duration(jellyfinTicks: 420)) == 0.42)
        #expect(ResumeIndicator.fraction(playedPercentage: 140, position: Duration(jellyfinTicks: 999)) == 1)
    }

    // MARK: - The label

    /// A series or an album carries a percentage that counts children, never a resume position.
    /// Subtracting the missing position from the runtime would have advertised a whole album as
    /// left to play.
    @Test func aContainerItemGetsNoLabel() throws {
        let album = try decodeItem(#"""
        {"Id":"a","Name":"A","Type":"MusicAlbum","RunTimeTicks":24000000000,
         "UserData":{"PlayedPercentage":60}}
        """#)
        #expect(album.userData?.playedPercentage == 60)
        #expect(album.resumeRemaining == nil)
    }

    @Test func aStartedItemGetsItsRemainder() throws {
        // 60 minutes long, 20 in.
        let item = try decodeItem(#"""
        {"Id":"m","Name":"M","Type":"Movie","RunTimeTicks":36000000000,
         "UserData":{"PlaybackPositionTicks":12000000000,"PlayedPercentage":33.3}}
        """#)
        #expect(item.resumeRemaining == Duration(jellyfinTicks: 24_000_000_000))
    }

    /// Under a minute there is nothing worth saying, and the formatter would round it up to "1m",
    /// which is the one number that is definitely wrong.
    @Test func aRemainderUnderAMinuteGetsNoLabel() throws {
        let item = try decodeItem(#"""
        {"Id":"m","Name":"M","Type":"Movie","RunTimeTicks":36000000000,
         "UserData":{"PlaybackPositionTicks":35999000000,"PlayedPercentage":99.9}}
        """#)
        #expect(item.resumeRemaining == nil)
    }

    @Test func anItemWithoutARuntimeGetsNoLabel() throws {
        let item = try decodeItem(#"""
        {"Id":"s","Name":"S","Type":"Series","UserData":{"PlaybackPositionTicks":12000000000}}
        """#)
        #expect(item.resumeRemaining == nil)
    }

    /// Sodalite#165: a time left never promises less than there is. Rounding to the nearest minute
    /// drew "0m" for anything under thirty seconds and "1h 47m" with 1h 47m 10s to go.
    @Test func aDurationRoundsUpToTheNextMinute() {
        for seconds: TimeInterval in [1, 5, 30, 59] {
            let text = seconds.durationDisplay
            #expect(text.contains("1") && !text.contains("0"), "\(seconds)s: \(text)")
        }
        #expect(TimeInterval(61).durationDisplay.contains("2"))
        let text = TimeInterval(6421).durationDisplay
        #expect(text.contains("48") && !text.contains("47"), "\(text)")
    }

    /// An exact hour is "2h", not "2h 0m", and nothing at all is not a negative duration.
    @Test func anExactHourCarriesNoZeroMinutes() {
        #expect(!TimeInterval(7200).durationDisplay.contains("0"))
        #expect(TimeInterval(-30).durationDisplay == TimeInterval(0).durationDisplay)
        #expect(Int64(7200 * 10_000_000).ticksToDurationDisplay == TimeInterval(7200).durationDisplay)
    }
}
