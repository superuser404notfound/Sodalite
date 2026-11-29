import Foundation

extension JellyfinMediaStreamDTO {
    nonisolated func toMediaTrack() -> MediaTrack {
        MediaTrack(
            index: index,
            kind: TrackKind(type),
            codec: codec,
            language: language,
            displayTitle: displayTitle,
            title: title,
            isDefault: isDefault,
            isForced: isForced,
            isExternal: isExternal,
            height: height,
            width: width,
            channels: channels,
            dynamicRange: DynamicRange(jellyfinRangeType: videoRangeType, range: videoRange),
            averageFrameRate: averageFrameRate,
            realFrameRate: realFrameRate,
            profile: profile,
            bitRate: bitRate,
            dvProfile: dvProfile,
            isInterlaced: isInterlaced,
            isHearingImpaired: isHearingImpaired
        )
    }
}

extension TrackKind {
    nonisolated init(_ type: MediaStreamType) {
        switch type {
        case .video: self = .video
        case .audio: self = .audio
        case .subtitle: self = .subtitle
        case .embeddedImage: self = .embeddedImage
        case .unknown: self = .unknown
        }
    }
}

extension DynamicRange {
    /// `VideoRangeType`, compared without case. A type nobody tells apart (or none) keeps the plain
    /// `VideoRange` label, which is what the tech line printed for it.
    nonisolated init?(jellyfinRangeType rangeType: String?, range: String?) {
        switch rangeType?.uppercased() {
        case "DOVIWITHHDR10PLUS", "DOVIWITHELHDR10PLUS": self = .dolbyVisionHDR10Plus
        case "HDR10PLUS": self = .hdr10Plus
        case "HDR10": self = .hdr10
        case "HLG": self = .hlg
        case "DOVI", "DOVIWITHHDR10", "DOVIWITHHLG", "DOVIWITHSDR", "DOVIWITHEL": self = .dolbyVision
        case "SDR": self = .sdr
        default:
            guard let range else { return nil }
            self = .other(range)
        }
    }
}

extension JellyfinMediaSourceDTO {
    nonisolated func toMediaVersion() -> MediaVersion {
        MediaVersion(id: id, name: name, path: path, container: container, size: size, bitrate: bitrate,
                     tracks: mediaStreams?.map { $0.toMediaTrack() },
                     isPlaceholder: isPlaceholder, isDiscFolder: isDiscFolder)
    }
}

extension PlaybackMediaSource {
    /// The file PlaybackInfo describes, without the server's verdict on how to play it.
    var version: MediaVersion {
        MediaVersion(id: id, name: name, path: path, container: container, size: size, bitrate: bitrate,
                     tracks: tracks, isDiscFolder: isDiscFolder)
    }

    var tracks: [MediaTrack]? {
        mediaStreams?.map { $0.toMediaTrack() }
    }
}

extension Array where Element == JellyfinChapterDTO {
    /// Markers stay in the list (`isMarker`), in the server's order. A chapter's number is Emby's
    /// `ChapterIndex` where it sends one and its place in this list otherwise, because that is what
    /// the chapter image route takes.
    nonisolated func toChapters(itemID: String) -> [Chapter] {
        enumerated().map { offset, chapter in
            let number = chapter.chapterIndex ?? offset
            return Chapter(
                index: chapter.chapterIndex,
                start: Duration(jellyfinTicks: chapter.startPositionTicks),
                name: chapter.name,
                image: chapter.imageTag.map { .chapter(itemID: itemID, index: number, tag: $0) },
                isMarker: chapter.isMarker
            )
        }
    }
}

extension JellyfinTrickplayDTO {
    /// `width` is the key the rendition was filed under: that is the width the tile route takes and
    /// the one the pick compares, and Jellyfin writes the same number into `Width`.
    nonisolated func rendition(width: Int) -> TrickplayRendition {
        TrickplayRendition(width: width, height: height, tileWidth: tileWidth, tileHeight: tileHeight,
                           thumbnailCount: thumbnailCount, interval: .milliseconds(interval), bandwidth: bandwidth)
    }
}

/// mediaSourceId -> renditions. Jellyfin keys each rendition by its width as a string; a key that is
/// no positive number was never pickable and is left out. Sorted by width, so a tie between two
/// renditions picks the smaller one every time instead of whichever the dictionary listed first.
nonisolated func jellyfinTrickplayRenditions(_ manifest: [String: [String: JellyfinTrickplayDTO]]?) -> [String: [TrickplayRendition]]? {
    manifest?.mapValues { renditions in
        renditions
            .compactMap { key, value -> TrickplayRendition? in
                guard let width = Int(key), width > 0 else { return nil }
                return value.rendition(width: width)
            }
            .sorted { $0.width < $1.width }
    }
}
