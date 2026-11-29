import Foundation
import Testing
@testable import Sodalite

/// Features build a `MediaQuery`; the Jellyfin backend turns it into its own `ItemQuery`. The
/// literal below was recorded from a fully populated `ItemQuery` before `MediaQuery` existed, so
/// every query field has a counterpart and goes out byte for byte as it did.
struct MediaQueryMappingTests {
    private static let capturedItemsRoot = [
        "UserId=u", "ParentId=lib", "Ids=i1,i2", "IncludeItemTypes=Movie,Series",
        "SortBy=PremiereDate,SortName", "SortOrder=Descending", "Limit=20", "StartIndex=40",
        "SearchTerm=a b&c", "NameLessThan=M", "NameStartsWithOrGreater=C", "Genres=Action|Drama",
        "Studios=A24|HBO", "IsFavorite=true", "Filters=IsUnplayed,IsResumable",
        "AnyProviderIdEquals=tmdb.123", "PersonIds=p1,p2", "IsMissing=false",
        "MinPremiereDate=2023-11-14T22:13:20Z", "MaxPremiereDate=2027-01-15T08:00:00Z",
        "GenreIds=g1|g2", "StudioIds=s1|s2", "OfficialRatings=PG|R", "Tags=t1|t2", "Years=1999,2001",
        "HasSubtitles=true", "HasTrailer=false", "HasSpecialFeature=true", "HasThemeSong=false",
        "HasThemeVideo=true", "IsHd=true", "Is4K=false", "Is3D=true", "VideoTypes=Dvd,BluRay",
        "AudioLanguages=eng,ger", "SubtitleLanguages=fre", "SeriesStatus=Continuing,Ended",
        "Fields=ImageTags,BackdropImageTags,ParentBackdropImageTags,SeriesPrimaryImageTag,Width,Height,DateCreated,SortName,ProviderIds,PrimaryImageAspectRatio,Genres",
        "Recursive=false", "CollapseBoxSetItems=true"
    ]

    private static func wire(_ query: MediaQuery) -> (path: String, items: [String]) {
        let endpoint = JellyfinEndpoint.items(userID: "u", query: ItemQuery(query))
        return (endpoint.path, (endpoint.queryItems ?? []).map { "\($0.name)=\($0.value ?? "<nil>")" })
    }

    private static var everything: MediaQuery {
        var q = MediaQuery(fields: ItemFields.row.adding(.genres))
        q.parent = "lib"
        q.ids = ["i1", "i2"]
        q.kinds = [.movie, .series]
        q.sort = [.premiereDate, .title]
        q.direction = .descending
        q.page = .offset(start: 40, limit: 20)
        q.search = "a b&c"
        q.genres = ["Action", "Drama"]
        q.studioNames = ["A24", "HBO"]
        q.favoriteOnly = true
        q.states = [.unplayed, .resumable]
        q.externalID = "tmdb.123"
        q.personIDs = ["p1", "p2"]
        q.isMissing = false
        q.premieredBefore = Date(timeIntervalSince1970: 1_800_000_000)
        q.premieredAfter = Date(timeIntervalSince1970: 1_700_000_000)
        q.collapseCollections = true
        q.recursive = false
        q.nameBefore = "M"
        q.nameFromOrAfter = "C"
        q.genreIDs = ["g1", "g2"]
        q.studioIDs = ["s1", "s2"]
        q.officialRatings = ["PG", "R"]
        q.tags = ["t1", "t2"]
        q.years = [1999, 2001]
        q.hasSubtitles = true
        q.hasTrailer = false
        q.hasSpecialFeature = true
        q.hasThemeSong = false
        q.hasThemeVideo = true
        q.isHD = true
        q.is4K = false
        q.is3D = true
        q.videoTypes = [.bluRay, .dvd]
        q.audioLanguages = ["eng", "ger"]
        q.subtitleLanguages = ["fre"]
        q.seriesStatus = [.ended, .continuing]
        return q
    }

    @Test func everyItemQueryFieldHasACounterpart() {
        let wire = Self.wire(Self.everything)
        // The language filters move the request to /Items (`ItemQuery.needsItemsRoot`).
        #expect(wire.path == "/Items")
        #expect(wire.items == Self.capturedItemsRoot)

        var userRoot = Self.everything
        userRoot.audioLanguages = nil
        userRoot.subtitleLanguages = nil
        let withoutLanguages = Self.wire(userRoot)
        #expect(withoutLanguages.path == "/Users/u/Items")
        #expect(withoutLanguages.items == Self.capturedItemsRoot.filter {
            !$0.hasPrefix("UserId=") && !$0.hasPrefix("AudioLanguages=") && !$0.hasPrefix("SubtitleLanguages=")
        })
    }

    @Test func offsetPageMapsToStartIndexAndLimit() {
        var query = MediaQuery(fields: .minimal)
        query.page = .offset(start: 40, limit: 20)
        #expect(Self.wire(query).items == ["Limit=20", "StartIndex=40", "Fields=", "Recursive=true", "CollapseBoxSetItems=false"])
        // An explicit 0 is a different request from no start at all, and both stay as they were.
        query.page = .offset(start: 0, limit: 20)
        #expect(Self.wire(query).items == ["Limit=20", "StartIndex=0", "Fields=", "Recursive=true", "CollapseBoxSetItems=false"])
        query.page = .first(20)
        #expect(Self.wire(query).items == ["Limit=20", "Fields=", "Recursive=true", "CollapseBoxSetItems=false"])
        query.page = .offset(start: nil, limit: 0)
        #expect(Self.wire(query).items == ["Limit=0", "Fields=", "Recursive=true", "CollapseBoxSetItems=false"])
        query.page = .unbounded
        #expect(Self.wire(query).items == ["Fields=", "Recursive=true", "CollapseBoxSetItems=false"])
    }

    @Test func pageCarriesTotal() throws {
        let page = try JSONDecoder().decodeJellyfinItemsResponse(from: Data(
            #"{"Items":[{"Id":"a","Name":"A","Type":"Movie"}],"TotalRecordCount":412}"#.utf8))
        #expect(page.items.map(\.id) == ["a"])
        #expect(page.total == 412)
        #expect(page.nextCursor == nil)
        // A zero total is a count of zero, not an unknown one.
        let empty = try JSONDecoder().decodeJellyfinItemsResponse(from: Data(#"{"Items":[],"TotalRecordCount":0}"#.utf8))
        #expect(empty.total == 0)
    }
}
