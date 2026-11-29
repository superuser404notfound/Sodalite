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
            lastPlayed: data.lastPlayedDate.map(Self.millisecondStamp).flatMap(ISODateParser.parse),
            rating: data.rating,
            unplayedCount: data.unplayedItemCount
        )
    }

    /// Jellyfin writes seven fractional digits. Cut to three, the precision the Trakt and download
    /// paths always read them at, the last play wires to Trakt and compares to a download's
    /// manifest exactly as before; a full parse rounds .9999995 up into the next second.
    nonisolated static func millisecondStamp(_ raw: String) -> String {
        guard let dot = raw.firstIndex(of: "."),
              let zone = raw[dot...].firstIndex(where: { $0 == "Z" || $0 == "z" || $0 == "+" || $0 == "-" })
        else { return raw }
        let digits = raw[raw.index(after: dot)..<zone]
        guard digits.count > 3 else { return raw }
        return raw[..<dot] + "." + digits.prefix(3) + raw[zone...]
    }

    nonisolated static let none = UserState(
        played: false, favorite: false, position: .zero, playedPercentage: nil, playCount: 0,
        lastPlayed: nil, rating: nil
    )
}

extension JellyfinItem {
    nonisolated var kind: MediaKind { MediaKind(type) }

    nonisolated var runtime: Duration? { runTimeTicks.map(Duration.init(jellyfinTicks:)) }

    nonisolated var premiere: Date? { premiereDate.flatMap(ISODateParser.parse) }

    /// The calendar day the premiere is written for (see `DateComponents(calendarDayOf:)`).
    nonisolated var premiereDay: DateComponents? { DateComponents(calendarDayOf: premiereDate) }

    nonisolated var ended: Date? { endDate.flatMap(ISODateParser.parse) }

    nonisolated var added: Date? { dateCreated.flatMap(ISODateParser.parse) }

    nonisolated var lastEpisodeAdded: Date? { dateLastMediaAdded.flatMap(ISODateParser.parse) }

    /// Jellyfin stores the English word. Only the exact spellings map to a case, the rest passes
    /// through as sent.
    nonisolated var seriesStatus: SeriesStatus? {
        status.map {
            switch $0 {
            case "Continuing": .continuing
            case "Ended": .ended
            default: .other($0)
            }
        }
    }

    nonisolated var libraryType: LibraryType? { collectionType.flatMap(LibraryType.init(jellyfinCollectionType:)) }

    /// nil when the server sent no `UserData` at all, which some readers tell apart from all zeros.
    nonisolated var userState: UserState? { userData.map(UserState.init(jellyfin:)) }

    /// Time left, for the resume capsule's label (Sodalite#99). nil unless the item carries a real
    /// resume point: a series or an album has a `playedPercentage` (episodes watched, tracks played)
    /// but never a position, so subtracting a missing position from the runtime would have
    /// advertised a whole album as "left to play". Under a minute counts as nothing left, since the
    /// label would round it to "1m".
    nonisolated var resumeRemaining: Duration? {
        guard let total = runtime, let position = userState?.position, position > .zero else { return nil }
        let remaining = total - position
        return remaining >= .seconds(60) ? remaining : nil
    }

    /// Writes the resume point, the percentage and the played flag, the three fields an in-memory
    /// patch has ever touched (issue #24). Favorite, play count, last played and rating stay the
    /// server's.
    mutating func applyUserState(_ state: UserState) {
        applyUserState(state, writesPlayed: true)
    }

    /// A stop short of the threshold leaves the watched flag as it was, the way the server's own
    /// middle branch does, so a flag the server never sent stays unsent.
    private mutating func applyUserState(_ state: UserState, writesPlayed: Bool) {
        let base = userData ?? UserItemData(
            playbackPositionTicks: nil, playCount: nil, isFavorite: nil,
            played: nil, unplayedItemCount: nil, playedPercentage: nil, lastPlayedDate: nil
        )
        userData = UserItemData(
            playbackPositionTicks: state.position.jellyfinTicks,
            playCount: base.playCount,
            isFavorite: base.isFavorite,
            played: writesPlayed ? state.played : base.played,
            unplayedItemCount: base.unplayedItemCount,
            playedPercentage: state.playedPercentage,
            lastPlayedDate: base.lastPlayedDate,
            rating: base.rating
        )
    }

    /// Patch the resume position after playback stops (issue #24): sets the position and
    /// recomputes the percentage, no server round trip.
    mutating func setResumePosition(_ ticks: Int64) {
        // Only a percentage computed from THIS stop may decide "watched": with no runtime the fallback
        // is the server's last percentage, and a stale 95% would drop a fresh position on the floor.
        let computed: Double? = {
            guard let total = runTimeTicks, total > 0 else { return nil }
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
}
