import Foundation

extension Duration {
    /// Jellyfin's 100 ns ticks, exactly.
    nonisolated init(jellyfinTicks ticks: Int64) {
        self.init(hundredNanoseconds: ticks)
    }
}

extension SkipSegments {
    /// `/MediaSegments` answers. The first intro and recap win, the LAST outro does (the credits that end
    /// the file, as on Silo; a one-file two-parter can carry another in the middle), commercials all stay, and Preview
    /// and unknown types are dropped. A segment that ends before it starts keeps its start and gets
    /// an empty range (a `Range` cannot hold it otherwise), so what runs off the start, like the
    /// outro's Up Next window, behaves as it did.
    nonisolated init(segments: [MediaSegment]) {
        func range(_ segment: MediaSegment?) -> Range<Duration>? {
            guard let segment else { return nil }
            return Duration(jellyfinTicks: segment.startTicks)..<Duration(jellyfinTicks: max(segment.startTicks, segment.endTicks))
        }
        self.init(
            intro: range(segments.first { $0.type == .intro }),
            credits: range(segments.filter { $0.type == .outro }.max { $0.startTicks < $1.startTicks }),
            recap: range(segments.first { $0.type == .recap }),
            commercials: segments.filter { $0.type == .commercial }
                .sorted { $0.startTicks < $1.startTicks }
                .compactMap { range($0) }
        )
    }

    /// Emby's markers (Sodalite#51). An intro runs from `IntroStart` to `IntroEnd`; credits have
    /// only a start and run to the end of the item. Emby has no recap or commercial markers.
    nonisolated init(embyChapters chapters: [JellyfinChapterDTO], runTimeTicks: Int64?) {
        func start(_ type: String) -> Int64? {
            chapters.first { $0.markerType == type }?.startPositionTicks
        }
        self.init()
        if let from = start("IntroStart"), let to = start("IntroEnd"), to > from {
            intro = Duration(jellyfinTicks: from)..<Duration(jellyfinTicks: to)
        }
        if let from = start("CreditsStart"), let end = runTimeTicks, end > from {
            credits = Duration(jellyfinTicks: from)..<Duration(jellyfinTicks: end)
        }
    }
}

extension RemoteSubtitleCandidate {
    nonisolated init(_ info: RemoteSubtitleInfo) {
        self.init(
            id: info.id, provider: info.providerName, name: info.name, format: info.format,
            language: info.threeLetterISOLanguageName, downloads: info.downloadCount,
            isHashMatch: info.isHashMatch ?? false, comment: info.comment)
    }
}
