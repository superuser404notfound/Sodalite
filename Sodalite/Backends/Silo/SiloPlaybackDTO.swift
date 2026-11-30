import Foundation

// Silo's playback answers (`watch/{id}`, `playback/*`, markers, trickplay) as they arrive. Same rules
// as the catalog DTOs: camelCase through `.convertFromSnakeCase`, everything optional, a list drops
// only what it cannot read, Silo's words stay strings until `SiloMediaMapping` reads them.

// MARK: Watch

/// `WatchDetail`, the offer's one read.
nonisolated struct SiloWatchDTO: Decodable, Sendable {
    let contentId: String
    let type: String?
    let title: String?
    let versions: SiloList<SiloWatchVersionDTO>?
    let userData: SiloWatchUserDataDTO?
}

/// `WatchUserData`.
nonisolated struct SiloWatchUserDataDTO: Decodable, Sendable {
    let positionSeconds: Double?
    let lastFileId: String?
    var played: Bool? = nil
}

/// `WatchFileVersion`: one file with its tracks, chapters and markers.
nonisolated struct SiloWatchVersionDTO: Decodable, Sendable {
    let fileId: SiloFlexibleID
    let resolution: String?
    let container: String?
    let fileSize: Int64?
    let durationSeconds: Double?
    /// kbit/s.
    let bitrate: Int?
    let editionRaw: String?
    let fileName: String?
    let filePath: String?
    let effectiveAudioTrackIndex: Int?
    let videoTracks: SiloList<SiloWatchVideoTrackDTO>?
    let audioTracks: SiloList<SiloWatchAudioTrackDTO>?
    let subtitleTracks: SiloList<SiloWatchSubtitleTrackDTO>?
    let chapters: SiloList<SiloWatchChapterDTO>?
    let markerSegments: SiloList<SiloMarkerOccurrenceDTO>?
    let trickplayAvailable: Bool?
}

/// `WatchVideoTrack`.
nonisolated struct SiloWatchVideoTrackDTO: Decodable, Sendable {
    let codec: String?
    let profile: String?
    let title: String?
    let width: Int?
    let height: Int?
    /// A decimal in a string, `"23.976"`.
    let frameRate: String?
    let interlaced: Bool?
    let videoRange: String?
    /// Jellyfin's `VideoRangeType` words: `SDR`, `HDR10`, `HDR10Plus`, `HLG`, `DOVIWithHDR10`, ...
    let videoRangeType: String?
    let hdr10Plus: Bool?
    let dvProfile: Int?
    let bitrate: Int?
}

/// `WatchAudioTrack`. It carries no index: a track's number is its place among the audio tracks.
nonisolated struct SiloWatchAudioTrackDTO: Decodable, Sendable {
    let codec: String?
    let profile: String?
    let layout: String?
    let channels: Int?
    let language: String?
    let title: String?
    let embeddedTitle: String?
    let bitrate: Int?
    let `default`: Bool?
}

/// `WatchSubtitleTrack`. `index` is the container's stream index for an embedded track.
nonisolated struct SiloWatchSubtitleTrackDTO: Decodable, Sendable {
    let index: Int?
    let codec: String?
    let language: String?
    let title: String?
    let embeddedTitle: String?
    let forced: Bool?
    let `default`: Bool?
    let hearingImpaired: Bool?
    let external: Bool?
}

/// `WatchChapter`.
nonisolated struct SiloWatchChapterDTO: Decodable, Sendable {
    let index: Int?
    let title: String?
    let startSeconds: Double?
    let thumbnailUrl: String?
}

/// `MarkerOccurrence`: `intro`, `credits`, `recap` or `preview`, a kind may repeat.
nonisolated struct SiloMarkerOccurrenceDTO: Decodable, Sendable {
    let kind: String?
    let startSeconds: Double?
    let endSeconds: Double?
}

/// `FileMarkers` (`GET markers/items/{id}`).
nonisolated struct SiloFileMarkersDTO: Decodable, Sendable {
    let fileId: SiloFlexibleID?
    let markerSegments: SiloList<SiloMarkerOccurrenceDTO>?
}

/// `WatchTrickplay`: one file's seek-preview manifest. Its sheet links are signed until `expiresAt`.
nonisolated struct SiloTrickplayDTO: Decodable, Sendable {
    nonisolated struct Sheet: Decodable, Sendable {
        let index: Int
        let url: String
    }

    let fileId: SiloFlexibleID?
    let intervalMs: Int?
    let thumbnailWidth: Int?
    let thumbnailHeight: Int?
    let tileColumns: Int?
    let tileRows: Int?
    let thumbnailCount: Int?
    let sheets: SiloList<Sheet>?
    let expiresAt: String?
}

// MARK: Playback

/// `PlaybackCapabilities`. Only the installation is kept: every mutation must echo it.
nonisolated struct SiloPlaybackCapabilitiesDTO: Decodable, Sendable {
    let installationId: String?
    let state: String?
    let allowed: Bool?
    let features: [String]?
}

/// `PlaybackDecision`, what a start answers with. Always 201; `outcome` says whether it plays.
nonisolated struct SiloDecisionDTO: Decodable, Sendable {
    let outcome: String?
    let sessionId: String?
    let playbackPlan: SiloPlanDTO?
    let terminal: SiloTerminalDTO?
}

/// `TerminalV3`.
nonisolated struct SiloTerminalDTO: Decodable, Sendable {
    let reason: String?
    let message: String?
    let retryable: Bool?
}

/// `PlaybackPlan`, the fields a player reads.
nonisolated struct SiloPlanDTO: Decodable, Sendable {
    nonisolated struct Stream: Decodable, Sendable {
        let url: String
        let container: String?
    }

    /// §5 of the protocol: a player position plus `timelineOffsetSeconds` is a source position.
    nonisolated struct Timeline: Decodable, Sendable {
        let timelineOffsetSeconds: Double?
        let playerStartSeconds: Double?
        let canSeekAnywhere: Bool?
    }

    nonisolated struct Source: Decodable, Sendable {
        /// The media's whole runtime, never shortened by a start mid-file.
        let durationSeconds: Double?
    }

    nonisolated struct Track: Decodable, Sendable {
        let id: String?
        let index: Int?
    }

    nonisolated struct SelectedTracks: Decodable, Sendable {
        let audio: Track?
        let subtitle: Track?
    }

    nonisolated struct Subtitle: Decodable, Sendable {
        let mode: String?
        let inventory: SiloList<SiloSubtitleInventoryDTO>?
    }

    let sessionId: String?
    let delivery: String?
    let decisionReason: String?
    let stream: Stream?
    let timeline: Timeline?
    let source: Source?
    let selectedTracks: SelectedTracks?
    let subtitle: Subtitle?
}

/// `SubtitleInventoryItemV3`: a sidecar the plan serves, its URL without the stream token.
nonisolated struct SiloSubtitleInventoryDTO: Decodable, Sendable {
    let trackId: String?
    let combinedIndex: Int?
    let source: String?
    let codec: String?
    let language: String?
    let forced: Bool?
    let delivery: String?
    let url: String?
    let streamIndex: Int?
    /// Present for a downloaded, uploaded or generated track, the one `DELETE subtitles/stored/{id}`
    /// takes. Stable across a reordering of the inventory.
    let storedSubtitleId: SiloFlexibleID?
}

/// `PlaybackMutation`, the receipt of a progress sample or a stop.
nonisolated struct SiloMutationDTO: Decodable, Sendable {
    let outcome: String?
    let stopId: String?
    let historyId: String?
}

// MARK: Bodies

/// `PlaybackProgressBody`. Position in seconds.
nonisolated struct SiloProgressBody: Encodable, Sendable, Equatable {
    let installationId: String
    let sequence: Int64
    let position: Double
    let isPaused: Bool
}

/// `PlaybackStopBody`. The final sample is all or nothing: `sequence` and `position` go together,
/// and an absent one stays out of the body.
nonisolated struct SiloStopBody: Encodable, Sendable, Equatable {
    let installationId: String
    let stopId: String
    let sequence: Int64?
    let position: Double?
    let isPaused: Bool?
}
