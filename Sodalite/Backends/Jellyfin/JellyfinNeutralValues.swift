import Foundation

extension Duration {
    /// Back to Jellyfin's 100 ns ticks, exactly, for the wire and for files that store ticks.
    nonisolated var jellyfinTicks: Int64 { wholeHundredNanoseconds }
}

extension MediaKind {
    nonisolated init(_ type: ItemType) {
        switch type {
        case .movie: self = .movie
        case .series: self = .series
        case .season: self = .season
        case .episode: self = .episode
        case .musicAlbum: self = .musicAlbum
        case .audio: self = .audio
        case .boxSet: self = .boxSet
        case .collectionFolder: self = .collectionFolder
        case .folder: self = .folder
        case .playlist: self = .playlist
        case .tvChannel: self = .tvChannel
        case .video: self = .video
        case .unknown: self = .unknown
        }
    }
}

extension ItemType {
    /// The query side of `MediaKind`, for a lookup that asks for items of the kind it holds.
    nonisolated init(_ kind: MediaKind) {
        switch kind {
        case .movie: self = .movie
        case .series: self = .series
        case .season: self = .season
        case .episode: self = .episode
        case .musicAlbum: self = .musicAlbum
        case .audio: self = .audio
        case .boxSet: self = .boxSet
        case .collectionFolder: self = .collectionFolder
        case .folder: self = .folder
        case .playlist: self = .playlist
        case .tvChannel: self = .tvChannel
        case .video: self = .video
        case .unknown: self = .unknown
        }
    }
}

extension UserState {
    /// A field the server left out reads as false or zero, which is what every reader assumed.
    nonisolated init(jellyfin data: UserItemData) {
        self.init(
            played: data.played ?? false,
            favorite: data.isFavorite ?? false,
            position: Duration(jellyfinTicks: data.playbackPositionTicks ?? 0),
            playedPercentage: data.playedPercentage,
            playCount: data.playCount ?? 0,
            lastPlayed: data.lastPlayedDate.flatMap(ISODateParser.parseMilliseconds),
            rating: data.rating,
            unplayedCount: data.unplayedItemCount,
            lastPlayedWithoutZone: data.lastPlayedDate.map { !ISODateParser.hasZone($0) } ?? false
        )
    }
}

extension MediaItem {
    /// Whether a stop at `ticks` is past the point the server counts as watched. Nil runtime says
    /// nothing, so it is not a finish.
    func isFinished(byStopAt ticks: Int64) -> Bool {
        guard let total = runtime?.jellyfinTicks, total > 0 else { return false }
        return Double(ticks) / Double(total) * 100 >= Self.playedThresholdPercent
    }

    /// Patch the resume position after playback stops (issue #24): sets the position and
    /// recomputes the percentage, no server round trip. Takes the stop payload's ticks.
    mutating func setResumePosition(_ ticks: Int64) {
        // Only a percentage computed from THIS stop may decide "watched": with no runtime the fallback
        // is the server's last percentage, and a stale 95% would drop a fresh position on the floor.
        let computed: Double? = {
            guard let total = runtime?.jellyfinTicks, total > 0 else { return nil }
            return min(100, max(0, Double(ticks) / Double(total) * 100))
        }()
        var state = userState ?? .none
        // Past the threshold the server records "watched, no resume". Writing the raw end position
        // instead left the play button offering to resume the episode that had just finished, and the
        // detail view re-applies this patch after refreshing from the server, so the stale position
        // won the reconciliation (Sodalite#67).
        let finished = computed.map { $0 >= Self.playedThresholdPercent } ?? false
        if finished {
            state.position = .zero
            state.playedPercentage = 100
            state.played = true
        } else {
            state.position = Duration(jellyfinTicks: ticks)
            state.playedPercentage = computed ?? state.playedPercentage
        }
        applyUserState(state, writesPlayed: finished)
    }

    /// `isFinished(byStopAt:)` for a stop position, counted in whole ticks as the server counts it.
    func isFinished(byStopAt position: Duration) -> Bool {
        isFinished(byStopAt: position.jellyfinTicks)
    }

    /// `setResumePosition(_:)` for a stop position, counted in whole ticks as the server counts it.
    mutating func setResumePosition(_ position: Duration) {
        setResumePosition(position.jellyfinTicks)
    }
}

extension UserItemData {
    /// The resume point, zero when the server sent none.
    nonisolated var position: Duration { Duration(jellyfinTicks: playbackPositionTicks ?? 0) }
}
