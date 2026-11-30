import Foundation

/// Silo's watch answer, markers and seek previews in the app's terms.
nonisolated enum SiloMediaMapping {
    /// The versions of a watch answer, the one the viewer last played first.
    static func versions(_ watch: SiloWatchDTO) -> [MediaVersion] {
        let versions = watch.versions?.values ?? []
        let last = watch.userData?.lastFileId
        let ordered = versions.filter { $0.fileId.value == last } + versions.filter { $0.fileId.value != last }
        return ordered.map(version)
    }

    static func version(_ dto: SiloWatchVersionDTO) -> MediaVersion {
        MediaVersion(
            id: dto.fileId.value,
            name: SiloMapping.nonEmpty(dto.editionRaw),
            path: SiloMapping.nonEmpty(dto.filePath),
            container: SiloMapping.nonEmpty(dto.container),
            size: dto.fileSize.flatMap { $0 > 0 ? $0 : nil },
            bitrate: dto.bitrate.flatMap { $0 > 0 ? $0 * 1000 : nil },
            tracks: tracks(dto)
        )
    }

    /// Audio tracks are numbered by their place among the audio tracks, the number a start names
    /// them by. Subtitles keep Silo's `index`, the container's stream index the plan's sidecars are
    /// keyed by. Video tracks have no number Silo uses, so they count down from -1 and never meet
    /// an audio or subtitle number in a list that holds all three.
    static func tracks(_ dto: SiloWatchVersionDTO) -> [MediaTrack] {
        let video = (dto.videoTracks?.values ?? []).enumerated().map { ordinal, track in
            MediaTrack(
                index: -(ordinal + 1), kind: .video, codec: SiloMapping.nonEmpty(track.codec),
                displayTitle: SiloMapping.nonEmpty(track.title), title: SiloMapping.nonEmpty(track.title),
                height: track.height, width: track.width,
                dynamicRange: DynamicRange(siloRangeType: track.videoRangeType, range: track.videoRange),
                averageFrameRate: track.frameRate.flatMap(Double.init),
                realFrameRate: track.frameRate.flatMap(Double.init),
                profile: SiloMapping.nonEmpty(track.profile), bitRate: track.bitrate.map { $0 * 1000 },
                dvProfile: track.dvProfile, isInterlaced: track.interlaced
            )
        }
        let audio = (dto.audioTracks?.values ?? []).enumerated().map { ordinal, track in
            MediaTrack(
                index: ordinal, kind: .audio, codec: SiloMapping.nonEmpty(track.codec),
                language: SiloMapping.nonEmpty(track.language),
                displayTitle: SiloMapping.nonEmpty(track.title),
                title: SiloMapping.nonEmpty(track.embeddedTitle) ?? SiloMapping.nonEmpty(track.title),
                isDefault: track.default, channels: track.channels,
                profile: SiloMapping.nonEmpty(track.profile), bitRate: track.bitrate.map { $0 * 1000 }
            )
        }
        let subtitles = (dto.subtitleTracks?.values ?? []).compactMap { track -> MediaTrack? in
            guard let index = track.index else { return nil }
            return MediaTrack(
                index: index, kind: .subtitle, codec: SiloMapping.nonEmpty(track.codec),
                language: SiloMapping.nonEmpty(track.language),
                displayTitle: SiloMapping.nonEmpty(track.title),
                title: SiloMapping.nonEmpty(track.embeddedTitle) ?? SiloMapping.nonEmpty(track.title),
                isDefault: track.default, isForced: track.forced, isExternal: track.external,
                isHearingImpaired: track.hearingImpaired
            )
        }
        return video + audio + subtitles
    }

    static func chapters(_ dto: SiloWatchVersionDTO) -> [Chapter] {
        (dto.chapters?.values ?? []).compactMap { chapter in
            guard let start = chapter.startSeconds, start >= 0 else { return nil }
            return Chapter(
                index: chapter.index,
                start: .milliseconds(Int64((start * 1000).rounded())),
                name: SiloMapping.nonEmpty(chapter.title),
                image: SiloArtworkResolver.ref(chapter.thumbnailUrl)
            )
        }
    }

    /// One range per kind. A kind can repeat (a second recap mid-episode); the first intro and recap
    /// are the ones a skip button offers, and the last credits are the ones the next-episode
    /// countdown starts at. A `preview` has no counterpart.
    static func segments(_ markers: [SiloMarkerOccurrenceDTO]) -> SkipSegments {
        func ranges(_ kind: String) -> [Range<Duration>] {
            markers.filter { $0.kind == kind }.compactMap { marker in
                guard let start = marker.startSeconds, let end = marker.endSeconds, end > start, start >= 0 else { return nil }
                return .milliseconds(Int64((start * 1000).rounded()))..<(.milliseconds(Int64((end * 1000).rounded())))
            }
            .sorted { $0.lowerBound < $1.lowerBound }
        }
        return SkipSegments(intro: ranges("intro").first, credits: ranges("credits").last, recap: ranges("recap").first)
    }

    /// The manifest as one rendition. nil when it cannot be cut into thumbnails.
    static func rendition(_ dto: SiloTrickplayDTO) -> TrickplayRendition? {
        guard let width = dto.thumbnailWidth, let height = dto.thumbnailHeight, let columns = dto.tileColumns,
              let rows = dto.tileRows, let count = dto.thumbnailCount, let interval = dto.intervalMs,
              width > 0, height > 0, columns > 0, rows > 0, count > 0, interval > 0 else { return nil }
        return TrickplayRendition(width: width, height: height, tileWidth: columns, tileHeight: rows,
                                  thumbnailCount: count, interval: .milliseconds(interval), bandwidth: nil)
    }

    /// The plan's timeline when the stream's zero is not the file's, or the stream holds only what
    /// the server produced so far (a copy remux, `can_seek_anywhere: false`). nil for a stream that
    /// is the whole file.
    static func timeline(_ plan: SiloPlanDTO) -> StreamTimeline? {
        let offset = plan.timeline?.timelineOffsetSeconds ?? 0
        let growing = plan.timeline?.canSeekAnywhere == false
        guard offset != 0 || growing else { return nil }
        return StreamTimeline(origin: .milliseconds(Int64((offset * 1000).rounded())), isGrowing: growing,
                              itemDuration: SiloMapping.seconds(plan.source?.durationSeconds))
    }

    /// A remux carries no subtitles the engine could read out of it; the plan publishes every one
    /// as a sidecar instead (measured on `server_remux_hls`).
    static func servesSubtitlesAsSidecars(delivery: String?) -> Bool {
        delivery == "server_remux_hls" || delivery == "server_remux_progressive"
    }

    /// Silo's four deliveries on the app's three methods. A delivery this build does not know is
    /// still a stream the server made from the file.
    static func playMethod(delivery: String?) -> PlayMethod {
        switch delivery {
        case "original_http": .directPlay
        case "server_transcode_hls": .transcode
        default: .directStream
        }
    }
}

extension DynamicRange {
    /// Silo writes Jellyfin's `VideoRangeType` words. A type nobody tells apart keeps the plain
    /// range label.
    nonisolated init?(siloRangeType rangeType: String?, range: String?) {
        switch rangeType?.uppercased() {
        case "DOVIWITHHDR10PLUS", "DOVIWITHELHDR10PLUS": self = .dolbyVisionHDR10Plus
        case "HDR10PLUS": self = .hdr10Plus
        case "HDR10": self = .hdr10
        case "HLG": self = .hlg
        case "DOVI", "DOVIWITHHDR10", "DOVIWITHHLG", "DOVIWITHSDR", "DOVIWITHEL": self = .dolbyVision
        case "SDR": self = .sdr
        default:
            guard let range = SiloMapping.nonEmpty(range) else { return nil }
            self = .other(range)
        }
    }
}
