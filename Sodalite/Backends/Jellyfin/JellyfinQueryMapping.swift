import Foundation

extension ItemQuery {
    /// Every `MediaQuery` field has its `ItemQuery` counterpart, so the request goes out as the
    /// screens built it before the neutral query existed (`MediaQueryMappingTests` pins it).
    init(_ query: MediaQuery) {
        self.init(fields: query.fields)
        parentID = query.parent
        ids = query.ids
        includeItemTypes = query.kinds?.map(ItemType.init)
        sort = query.sort
        direction = query.direction
        switch query.page {
        case .offset(let start, let limit):
            startIndex = start
            self.limit = limit
        case .cursor(_, let limit):
            // Jellyfin and Emby page by offset only, and their capabilities say so, so a cursor
            // here is a caller that skipped the check.
            assertionFailure("Jellyfin has no cursor paging")
            startIndex = 0
            self.limit = limit
        }
        searchTerm = query.search
        genres = query.genres
        studioNames = query.studioNames
        isFavorite = query.favoriteOnly
        states = query.states
        anyProviderIdEquals = query.externalID
        personIDs = query.personIDs
        isMissing = query.isMissing
        maxPremiereDate = query.premieredBefore
        minPremiereDate = query.premieredAfter
        collapseBoxSetItems = query.collapseCollections
        recursive = query.recursive
        nameLessThan = query.nameBefore
        nameStartsWithOrGreater = query.nameFromOrAfter
        genreIDs = query.genreIDs
        studioIDs = query.studioIDs
        officialRatings = query.officialRatings
        tags = query.tags
        years = query.years
        hasSubtitles = query.hasSubtitles
        hasTrailer = query.hasTrailer
        hasSpecialFeature = query.hasSpecialFeature
        hasThemeSong = query.hasThemeSong
        hasThemeVideo = query.hasThemeVideo
        isHD = query.isHD
        is4K = query.is4K
        is3D = query.is3D
        videoTypes = query.videoTypes
        audioLanguages = query.audioLanguages
        subtitleLanguages = query.subtitleLanguages
        seriesStatus = query.seriesStatus
    }
}
