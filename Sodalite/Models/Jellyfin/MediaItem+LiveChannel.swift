import Foundation

extension MediaItem {
    /// Live-channel item so PlayerViewModel works unchanged for live playback; display name prefers the current program's title.
    init(liveChannel channel: JellyfinChannel, program: JellyfinProgram?) {
        // Sodalite#159: the header slot, which is what the guide puts above the episode line. With
        // only `SeriesName` in it, an EPG entry that names a programme and an episode but no series
        // (NOVA, and every sports broadcast) lost the programme name entirely: `name` below has
        // already been overwritten with the episode title, and the `?? program?.name` fallback
        // there is unreachable in exactly that case.
        // A movie keeps no header of its own, so it takes the branch a stored movie does: its name
        // over its year.
        let isMovie = program?.isMovie == true
        self.init(
            id: channel.id,
            // Sodalite#104: an EPG entry for an episode carries everything a stored one does, and these
            // three were hard-coded to nil, which is the only reason the player's title overlay showed
            // one line on live where a recording of the same episode shows two. `name` becomes the
            // EPISODE title when the guide names one, so the overlay's existing series branch renders a
            // live episode identically to a stored one.
            name: program?.episodeTitle ?? program?.name ?? channel.name,
            overview: program?.overview,
            kind: .tvChannel,
            seriesName: isMovie ? program?.seriesName : program?.seriesName ?? program?.name,
            // Both halves or neither: a lone "S4" beside a programme name identifies nothing, and the
            // guide already refuses to draw one (`EpisodeMetadataFormatter.programLabel`).
            parentIndexNumber: program?.indexNumber == nil ? nil : program?.parentIndexNumber,
            indexNumber: program?.parentIndexNumber == nil ? nil : program?.indexNumber,
            productionYear: program?.movieYear,
            genres: program?.genres
        )
    }
}
