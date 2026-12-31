import Foundation

struct SeerrMovieDetail: Codable, Sendable {
    let id: Int
    let title: String
    let originalTitle: String?
    let overview: String?
    let posterPath: String?
    let backdropPath: String?
    let releaseDate: String?
    let runtime: Int?
    let voteAverage: Double?
    let genres: [SeerrGenre]?
    let mediaInfo: SeerrMediaInfo?
    let credits: SeerrCredits?
    let watchProviders: [SeerrWatchProviderRegion]?
    let releases: SeerrReleases?
    let externalIds: SeerrExternalIds?
    /// TMDB's videos for the title: trailers, teasers, clips, on YouTube or Vimeo.
    let relatedVideos: [SeerrVideo]?
    /// TMDB's `belongs_to_collection`, present only for movies that are part of one; drives the collection entry point.
    let collection: SeerrCollectionRef?

    var displayYear: String? {
        guard let releaseDate, releaseDate.count >= 4 else { return nil }
        return String(releaseDate.prefix(4))
    }

    func certification(region: String) -> String? {
        seerrCertification(movieReleases: releases, region: region)
    }
}

struct SeerrTVDetail: Codable, Sendable {
    let id: Int
    let name: String
    let originalName: String?
    let overview: String?
    let posterPath: String?
    let backdropPath: String?
    let firstAirDate: String?
    let voteAverage: Double?
    let genres: [SeerrGenre]?
    let numberOfSeasons: Int?
    let seasons: [SeerrSeason]?
    let mediaInfo: SeerrMediaInfo?
    let credits: SeerrCredits?
    let createdBy: [SeerrCrewMember]?
    let watchProviders: [SeerrWatchProviderRegion]?
    let contentRatings: SeerrContentRatings?
    let externalIds: SeerrExternalIds?
    /// TMDB's videos for the show, as on the movie.
    let relatedVideos: [SeerrVideo]?
    /// TMDB's next scheduled episode, nil once a show has nothing announced. Feeds the Upcoming row
    /// for series whose Jellyfin library lists no future episode (Sodalite#198).
    let nextEpisodeToAir: SeerrEpisode?
    /// TMDB's latest aired episode. With `nextEpisodeToAir`, tells whether a season is over when its own
    /// episode listing was not fetched (`finale(ofSeason:episodes:now:)`).
    let lastEpisodeToAir: SeerrEpisode?

    var displayYear: String? {
        guard let firstAirDate, firstAirDate.count >= 4 else { return nil }
        return String(firstAirDate.prefix(4))
    }

    func certification(region: String) -> String? {
        seerrCertification(tvRatings: contentRatings, region: region)
    }
}

/// One of TMDB's videos as Seerr passes it on. Every field is optional so an odd entry never fails the
/// whole detail.
struct SeerrVideo: Codable, Sendable, Equatable {
    let key: String?
    let name: String?
    let site: String?
    let type: String?
}

extension [SeerrVideo] {
    /// The YouTube trailers, then the teasers, without repeats. Clips and featurettes stay out: the
    /// button says Trailer.
    var youTubeTrailers: [YouTubeTrailer] {
        var seen = Set<String>()
        let ranked = filter { $0.type == "Trailer" } + filter { $0.type == "Teaser" }
        return ranked.compactMap { video in
            guard video.site == "YouTube", let key = video.key, RemoteTrailer.isVideoID(key),
                  seen.insert(key).inserted else { return nil }
            return YouTubeTrailer(videoID: key, title: video.name)
        }
    }
}

/// External provider ids from `/movie|tv/{id}` (TMDB-shaped `external_ids`). Used to match a Seerr title against the Jellyfin library: Sonarr-pipeline series often carry only a Tvdb id in Jellyfin and lack a Tmdb id, so tvdbId/imdbId are required fallbacks for a reliable presence check.
struct SeerrExternalIds: Codable, Sendable, Equatable {
    let tvdbId: Int?
    let imdbId: String?
}

struct SeerrSeason: Codable, Sendable, Identifiable, Equatable {
    let id: Int
    let seasonNumber: Int
    let name: String?
    let overview: String?
    let episodeCount: Int?
    let airDate: String?
    let posterPath: String?
}

struct SeerrGenre: Codable, Sendable, Identifiable, Equatable, Hashable {
    let id: Int
    let name: String
}

/// Per-season detail from `/tv/{id}/season/{n}` for the read-only episode list; informational only (requests still take whole seasons).
struct SeerrSeasonDetail: Codable, Sendable, Equatable {
    let id: Int
    let seasonNumber: Int
    let name: String?
    let overview: String?
    let airDate: String?
    let episodes: [SeerrEpisode]?
}

struct SeerrEpisode: Codable, Sendable, Identifiable, Equatable, Hashable {
    let id: Int
    let episodeNumber: Int
    let seasonNumber: Int?
    let name: String?
    let overview: String?
    let stillPath: String?
    let airDate: String?
    let voteAverage: Double?
    let runtime: Int?
}

// MARK: - Credits

struct SeerrCastMember: Codable, Sendable, Identifiable, Equatable, Hashable {
    let id: Int
    let name: String
    let character: String?
    let profilePath: String?
}

/// A crew credit, and with no `job` a show's creator.
struct SeerrCrewMember: Codable, Sendable, Equatable, Hashable {
    let id: Int
    let name: String
    let job: String?
    let profilePath: String?
}

struct SeerrCredits: Codable, Sendable, Equatable {
    let cast: [SeerrCastMember]?
    let crew: [SeerrCrewMember]?
}

// MARK: - Watch Providers

struct SeerrWatchProvider: Codable, Sendable, Identifiable, Equatable, Hashable {
    let id: Int
    let name: String
    let logoPath: String?
}

struct SeerrWatchProviderRegion: Codable, Sendable, Equatable {
    let iso31661: String
    let link: String?
    let flatrate: [SeerrWatchProvider]?
    let buy: [SeerrWatchProvider]?
    let rent: [SeerrWatchProvider]?
}

// MARK: - Certification

/// Nonisolated: decoded off the main actor, and its decoder works out the release dates.
nonisolated struct SeerrReleases: Codable, Sendable, Equatable {
    struct RegionReleases: Codable, Sendable, Equatable {
        let iso31661: String
        let releaseDates: [ReleaseDate]?
    }
    struct ReleaseDate: Codable, Sendable, Equatable {
        let certification: String?
        /// TMDB release type: 1 premiere, 2 limited theatrical, 3 theatrical, 4 digital, 5 physical, 6 TV.
        let type: Int?
        /// ISO 8601 stamp, e.g. "2026-03-12T00:00:00.000Z".
        let releaseDate: String?
    }
    let results: [RegionReleases]?
    /// Earliest digital (4) or physical (5) release in any region, and earliest theatrical one (2, 3).
    /// Worked out once at decode: the badges read them on every render.
    let earliestHome: Date?
    let earliestTheatrical: Date?

    private enum CodingKeys: String, CodingKey { case results }

    init(results: [RegionReleases]?) {
        self.results = results
        let dated = (results ?? []).flatMap { $0.releaseDates ?? [] }
        func earliest(_ types: Set<Int>) -> Date? {
            dated.filter { $0.type.map(types.contains) ?? false }
                .compactMap { SeerrWait.parseDate($0.releaseDate) }
                .min()
        }
        earliestHome = earliest([4, 5])
        earliestTheatrical = earliest([2, 3])
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(results: try container.decodeIfPresent([RegionReleases].self, forKey: .results))
    }
}

/// Rotten Tomatoes rating from `/movie/{id}/ratings` (or `/tv/...`); `criticsScore` is the Tomatometer (0-100), fresh/rotten splits at 60 (matches Jellyfin badge). The endpoint also returns criticsRating/audienceScore/audienceRating/url, which are intentionally not decoded since only the Tomatometer is surfaced.
struct SeerrRTRating: Codable, Sendable, Equatable {
    let criticsScore: Int?
}

/// IMDb score from `/movie/{id}/ratingscombined`, which Seerr reads through Radarr's public IMDb proxy. `criticsScore` is the IMDb user rating (0-10) despite the name. Movies only: Seerr has no IMDb source for series.
struct SeerrIMDbRating: Codable, Sendable, Equatable {
    let criticsScore: Double?
}

/// Everything the ratings endpoints return. A movie reads `/ratingscombined` (RT and IMDb), a series `/ratings` (RT only), so `imdb` is always nil for a series.
struct SeerrRatings: Codable, Sendable, Equatable {
    let rt: SeerrRTRating?
    let imdb: SeerrIMDbRating?
}

struct SeerrContentRatings: Codable, Sendable, Equatable {
    struct RegionRating: Codable, Sendable, Equatable {
        let iso31661: String
        let rating: String?
    }
    let results: [RegionRating]?
}

func seerrCertification(movieReleases: SeerrReleases?, region: String) -> String? {
    guard let results = movieReleases?.results else { return nil }
    let pick = results.first { $0.iso31661 == region }
        ?? results.first { $0.iso31661 == "US" }
    return pick?.releaseDates?
        .compactMap { $0.certification }
        .first { !$0.isEmpty }
}

func seerrCertification(tvRatings: SeerrContentRatings?, region: String) -> String? {
    guard let results = tvRatings?.results else { return nil }
    let pick = results.first { $0.iso31661 == region }
        ?? results.first { $0.iso31661 == "US" }
    return pick?.rating.flatMap { $0.isEmpty ? nil : $0 }
}
