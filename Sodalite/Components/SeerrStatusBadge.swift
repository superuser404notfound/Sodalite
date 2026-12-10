import SwiftUI

struct SeerrStatusBadge: View {
    let status: SeerrMediaStatus
    var compact: Bool = false
    /// Queue progress Seerr attached to the media. Shown in place of PROCESSING (and of a partial
    /// availability with more seasons on the way), the states a download hides behind.
    var progress: SeerrDownloadProgress? = nil

    private var activeProgress: SeerrDownloadProgress? {
        switch status {
        case .processing, .partiallyAvailable, .unknown: progress
        default: nil
        }
    }

    var body: some View {
        if let progress = activeProgress {
            SeerrDownloadBadge(progress: progress, compact: compact)
        } else if compact {
            Image(systemName: status.systemImage)
                .font(.caption)
                .foregroundStyle(.white)
                .padding(6)
                .background(status.color, in: Circle())
        } else {
            Label {
                Text(LocalizedStringKey(status.localizationKey))
                    .font(.caption)
                    .fontWeight(.medium)
            } icon: {
                Image(systemName: status.systemImage)
                    .font(.caption)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(status.color, in: Capsule())
        }
    }
}

/// "Downloading · 42 % · 12 min" capsule that fills with the download, or "Importing" once the files
/// are all down. Compact (poster corner): the icon with a progress ring around it.
struct SeerrDownloadBadge: View {
    let progress: SeerrDownloadProgress
    var compact: Bool = false

    private var isImporting: Bool { progress.phase == .importing }
    private var icon: String { isImporting ? "tray.and.arrow.down" : "arrow.down" }
    private var color: Color { isImporting ? .indigo : .blue }
    private var fill: Double { isImporting ? 1 : progress.fraction ?? 0 }

    var body: some View {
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
                .animation(.easeOut(duration: 0.6), value: fill)
        } else if isImporting {
            Label {
                Text("catalog.status.importing")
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
        } else {
            // The countdown ticks locally off Seerr's completion estimate, so it keeps moving between
            // two refreshes without asking the server.
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Label {
                    Text(verbatim: text(now: context.date))
                        .font(.caption)
                        .fontWeight(.medium)
                        .monospacedDigit()
                } icon: {
                    Image(systemName: "arrow.down.circle")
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
                .animation(.easeOut(duration: 0.6), value: fill)
            }
        }
    }

    private func text(now: Date) -> String {
        var parts = [String(localized: "catalog.status.downloading", defaultValue: "Downloading")]
        if let percent = progress.displayPercent {
            parts.append((Double(percent) / 100).formatted(.percent.precision(.fractionLength(0))))
        }
        if let eta = progress.eta, eta > now {
            let remaining = Duration.seconds(eta.timeIntervalSince(now).rounded(.up))
            let units: Set<Duration.UnitsFormatStyle.Unit> = remaining < .seconds(60) ? [.seconds] : [.hours, .minutes]
            parts.append(remaining.formatted(.units(allowed: units, width: .abbreviated, maximumUnitCount: 2)))
        }
        return parts.joined(separator: " · ")
    }
}

/// Collapses `request.status` × `request.media?.status` into one badge. Two side-by-side badges produced confusing pairs ("Completed · Downloading") and never surfaced a completed-then-deleted item (looked like an endless download).
struct SeerrEffectiveRequestBadge: View {
    let request: SeerrRequest

    var body: some View {
        switch effective {
        case .downloading(let progress), .importing(let progress):
            SeerrDownloadBadge(progress: progress)
        default:
            Label {
                Text(LocalizedStringKey(text))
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

    private enum Effective {
        case pending, declined, failed
        case approved, processing
        case downloading(SeerrDownloadProgress)
        case importing(SeerrDownloadProgress)
        case partiallyAvailable, available
        case removed
    }

    /// Seerr's own PROCESSING covers "searching", "not released yet", "downloading" and "importing";
    /// the queue entries split off the last two. An empty queue stays `.processing`: nothing tells a
    /// pending search from an unreleased title (see the `.approved` comment below).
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
