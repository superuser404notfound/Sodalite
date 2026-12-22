import SwiftUI

struct SeerrStatusBadge: View {
    let status: SeerrMediaStatus
    var compact: Bool = false
    /// Queue progress Seerr attached to the media. Shown in place of PROCESSING (and of a partial
    /// availability with more seasons on the way), the states a download hides behind.
    var progress: SeerrDownloadProgress? = nil
    /// What a Processing movie with an empty queue waits for; replaces the Processing badge.
    var movieWait: SeerrMovieWait? = nil

    private var activeProgress: SeerrDownloadProgress? {
        switch status {
        case .processing, .partiallyAvailable, .unknown: progress
        default: nil
        }
    }

    var body: some View {
        if let progress = activeProgress {
            SeerrDownloadBadge(progress: progress, compact: compact)
        } else if let movieWait {
            SeerrMovieWaitBadge(wait: movieWait, compact: compact)
        } else {
            SeerrBadgeLabel(
                text: Text(LocalizedStringKey(status.localizationKey)),
                icon: status.systemImage, color: status.color, compact: compact
            )
        }
    }
}

/// White label on a colored capsule, or the icon alone in a colored circle on a poster corner. The
/// shape every non-download Seerr badge shares.
struct SeerrBadgeLabel: View {
    let text: Text
    let icon: String
    let color: Color
    var compact: Bool = false

    var body: some View {
        if compact {
            Image(systemName: icon)
                .font(.caption)
                .foregroundStyle(.white)
                .padding(6)
                .background(color, in: Circle())
        } else {
            Label {
                text
                    .font(.caption)
                    .fontWeight(.medium)
            } icon: {
                Image(systemName: icon)
                    .font(.caption)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(color, in: Capsule())
        }
    }
}

/// "Downloading · 42 %" capsule that fills with the download, or "Importing" once the files are all
/// down. Compact (poster corner): the icon with a progress ring around it. The time left is not in the
/// badge: it stays short enough to share the detail title's line, and `SeerrDownloadRemaining` shows it.
struct SeerrDownloadBadge: View {
    let progress: SeerrDownloadProgress
    var compact: Bool = false

    private var isImporting: Bool { progress.phase == .importing }
    private var icon: String { isImporting ? "tray.and.arrow.down" : "arrow.down" }
    private var color: Color { isImporting ? .indigo : .blue }
    private var fill: Double { isImporting ? 1 : progress.fraction ?? 0 }

    private var percentText: String? {
        progress.displayPercent.map { (Double($0) / 100).formatted(.percent.precision(.fractionLength(0))) }
    }

    private var statusText: String {
        isImporting
            ? String(localized: "catalog.status.importing", defaultValue: "Importing")
            : String(localized: "catalog.status.downloading", defaultValue: "Downloading")
    }

    private var badgeText: String {
        guard !isImporting, let percentText else { return statusText }
        return String(localized: "catalog.status.downloadingProgress \(percentText)")
    }

    var body: some View {
        Group {
            if compact {
                Image(systemName: icon)
                    .font(.caption)
                    .foregroundStyle(.white)
                    .padding(6)
                    .background(color, in: Circle())
                    .overlay {
                        Circle()
                            .inset(by: 1.5)
                            .trim(from: 0, to: fill)
                            .stroke(.white, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    }
            } else {
                Label {
                    Text(verbatim: badgeText)
                        .font(.caption)
                        .fontWeight(.medium)
                        .monospacedDigit()
                } icon: {
                    Image(systemName: isImporting ? icon : "arrow.down.circle")
                        .font(.caption)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(color.opacity(0.4))
                            Rectangle()
                                .fill(color)
                                .frame(width: geo.size.width * fill)
                        }
                        .clipShape(Capsule())
                    }
                }
            }
        }
        .animation(.easeOut(duration: 0.6), value: fill)
        // One element for VoiceOver: the status as the label, the percentage as the value.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: statusText))
        .accessibilityValue(Text(verbatim: isImporting ? "" : percentText ?? ""))
    }
}

/// "Out Mar 12, 2027" (blue, like the Processing it replaces) for a movie not released yet, or
/// "No source found" for one Radarr searched for without finding a release.
struct SeerrMovieWaitBadge: View {
    let wait: SeerrMovieWait
    var compact: Bool = false

    private var icon: String {
        switch wait {
        case .upcoming: "calendar"
        case .notFound: "questionmark.square.dashed"
        }
    }

    private var color: Color {
        switch wait {
        case .upcoming: .blue
        // Neutral on purpose: nothing failed, Radarr keeps looking. The icon tells it from "Removed".
        case .notFound: .gray
        }
    }

    private var text: String {
        switch wait {
        case .upcoming(let date):
            // TMDB dates are midnight UTC: read in the device's zone, west of UTC shows the day before.
            var style = Date.FormatStyle.dateTime.day().month(.abbreviated).year()
            style.timeZone = .gmt
            let day = date.formatted(style)
            return String(localized: "catalog.status.upcoming \(day)")
        case .notFound:
            return String(localized: "catalog.status.notFound", defaultValue: "No source found")
        }
    }

    var body: some View {
        SeerrBadgeLabel(text: Text(verbatim: text), icon: icon, color: color, compact: compact)
            .accessibilityLabel(Text(verbatim: text))
    }
}

/// "12 min remaining" under the detail title while a download runs; nothing once it is importing or
/// the estimate has passed. Rounded up to the minute and re-read every 15 seconds, not a per-second
/// countdown.
struct SeerrDownloadRemaining: View {
    let progress: SeerrDownloadProgress

    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { context in
            if let text = Self.text(progress, now: context.date) {
                Text(verbatim: text)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
    }

    static func text(_ progress: SeerrDownloadProgress, now: Date) -> String? {
        guard let minutes = progress.remainingMinutes(now: now) else { return nil }
        if minutes == 0 {
            return String(localized: "catalog.download.remainingUnderMinute", defaultValue: "Less than a minute")
        }
        let duration = Duration.seconds(minutes * 60)
            .formatted(.units(allowed: [.hours, .minutes], width: .abbreviated, maximumUnitCount: 2))
        return String(localized: "catalog.download.remaining \(duration)")
    }
}

/// Collapses `request.status` × `request.media?.status` into one badge. Two side-by-side badges produced confusing pairs ("Completed · Downloading") and never surfaced a completed-then-deleted item (looked like an endless download).
struct SeerrEffectiveRequestBadge: View {
    let request: SeerrRequest
    /// `SeerrRequest.movieWait` at a given time, worked out by the list that holds the movie's release
    /// dates. Re-read every few minutes: the lists only re-render when Seerr's data changes, and the
    /// release date or the search grace can pass while nothing else does.
    var movieWait: ((Date) -> SeerrMovieWait?)? = nil

    /// A hidden tab stays mounted: the clock stops there, and the badge is read again on return.
    @Environment(\.shellPageIsShown) private var pageIsShown

    static let movieWaitRecheck: TimeInterval = 300

    var body: some View {
        if let movieWait, pageIsShown, request.isInFlight {
            TimelineView(.periodic(from: .now, by: Self.movieWaitRecheck)) { context in
                badge(wait: movieWait(context.date))
            }
        } else {
            badge(wait: movieWait?(.now))
        }
    }

    // A wait is only ever found for an approved, processing movie with an empty queue, which `effective`
    // reads as `.processing`; the request-level rule lives in `SeerrRequest.movieWait`.
    @ViewBuilder
    private func badge(wait: SeerrMovieWait?) -> some View {
        if let wait {
            SeerrMovieWaitBadge(wait: wait)
        } else {
            switch effective {
            case .downloading(let progress), .importing(let progress):
                SeerrDownloadBadge(progress: progress)
            default:
                SeerrBadgeLabel(text: Text(LocalizedStringKey(text)), icon: icon, color: color)
            }
        }
    }

    private enum Effective {
        case pending, declined, failed
        case approved, processing
        case downloading(SeerrDownloadProgress)
        case importing(SeerrDownloadProgress)
        case partiallyAvailable, available
        case removed
    }

    /// Seerr's own PROCESSING covers "searching", "not released yet", "nothing found", "downloading" and
    /// "importing"; the queue entries split off the last two. An empty queue stays `.processing` here: for
    /// a movie, `movieWait` splits off "not released yet" and "nothing found" from its release dates.
    private var processingOrQueue: Effective {
        guard let progress = request.downloadProgress else { return .processing }
        switch progress.phase {
        case .downloading: return .downloading(progress)
        case .importing: return .importing(progress)
        }
    }

    private var effective: Effective {
        switch request.status {
        case .declined: return .declined
        case .failed: return .failed
        case .pendingApproval: return .pending
        case .completed:
            // `completed` = Sonarr/Radarr signed off; anything but available/partial means the file was removed (.removed). Only state where the API alone confidently detects a removal.
            switch request.mediaStatus {
            case .available: return .available
            case .partiallyAvailable: return .partiallyAvailable
            default: return .removed
            }
        case .approved:
            // Trust Seerr's status as-is. An empty Sonarr queue can't be told apart from legit waiting states (unaired episodes, unreleased movie, pending search) without history we don't keep, so ambiguous cases show "downloading" (matches Seerr's UI) until reconciliation or a manual clear.
            switch request.mediaStatus {
            case .available: return .available
            // Another season of the show is already on the server; this request's own seasons may be downloading.
            case .partiallyAvailable: return request.downloadProgress == nil ? .partiallyAvailable : processingOrQueue
            case .processing: return processingOrQueue
            case .pending: return .approved
            case .deleted: return .removed
            case .failed: return .failed
            case .unknown, nil: return processingOrQueue
            }
        }
    }

    private var text: String {
        switch effective {
        case .pending: return "catalog.requestStatus.pending"
        case .declined: return "catalog.requestStatus.declined"
        case .failed: return "catalog.requestStatus.failed"
        case .approved: return "catalog.requestStatus.approved"
        case .processing: return "catalog.status.processing"
        case .downloading: return "catalog.status.downloading"
        case .importing: return "catalog.status.importing"
        case .partiallyAvailable: return "catalog.status.partiallyAvailable"
        case .available: return "catalog.status.available"
        case .removed: return "catalog.status.removed"
        }
    }

    private var icon: String {
        switch effective {
        case .pending: return "clock"
        case .declined: return "xmark"
        case .failed: return "exclamationmark.triangle"
        case .approved: return "checkmark"
        case .processing: return "arrow.triangle.2.circlepath"
        case .downloading: return "arrow.down.circle"
        case .importing: return "tray.and.arrow.down"
        case .partiallyAvailable: return "circle.lefthalf.filled"
        case .available: return "checkmark.circle.fill"
        case .removed: return "trash"
        }
    }

    private var color: Color {
        switch effective {
        case .pending: return .orange
        case .declined: return .red
        case .failed: return .red
        case .approved: return .green
        case .processing: return .blue
        case .downloading: return .blue
        case .importing: return .indigo
        case .partiallyAvailable: return .teal
        case .available: return .green
        case .removed: return .gray
        }
    }
}
