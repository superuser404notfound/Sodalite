import Foundation

enum JellyfinEndpoint: APIEndpoint {
    // Server
    case publicInfo
    /// Anonymous. Only read for Silo's fixed `LoginDisclaimer`, see `ServerKind.refined`.
    case brandingConfiguration
    case publicUsers

    // Auth
    case authenticateByName(username: String, password: String)
    case currentUser
    /// GET /Users/{id}: Emby's stand-in for /Users/Me (which it answers with 500) and, one id at a
    /// time, for /Users (admin only on Emby). A non-admin token reads any user; a deleted one is 404.
    case userByID(userID: String)
    /// Every user the server knows, unfiltered. Needs a token but no admin rights, and unlike
    /// /Users/Public it hides nobody (that one drops hidden, disabled, device- and network-restricted
    /// users), which is what makes it the one answer to "does this profile still exist".
    case allUsers
    /// POST /Sessions/Logout: revokes the token the request is authenticated with, server-side.
    case sessionLogout

    // Quick Connect
    case quickConnectInitiate
    case quickConnectCheck(secret: String)
    case quickConnectAuthenticate(secret: String)

    // Libraries
    case userViews(userID: String)

    // Items
    case items(userID: String, query: ItemQuery)
    case itemDetail(userID: String, itemID: String)
    /// GET LocalTrailers: bare BaseItemDto array (not the {Items:[...]} envelope); each is a playable item with its own id.
    case localTrailers(userID: String, itemID: String)
    /// GET SpecialFeatures: bare array like LocalTrailers. The server already filters to the displayable extra types, trailers and theme media excluded.
    case specialFeatures(userID: String, itemID: String)
    /// GET Intros (Sodalite#244): the pre-rolls an intro provider such as the Local Intros plugin hands
    /// out for this item, in the `{Items, TotalRecordCount}` envelope. Empty without such a plugin.
    case intros(userID: String, itemID: String)
    /// GET ThemeSongs (Sodalite#219): `{Items, TotalRecordCount, OwnerId}`. InheritFromParent lets a season or an
    /// episode's series stub play the series' song. Empty when the item has none.
    case themeSongs(userID: String, itemID: String)
    case resumeItems(userID: String, mediaType: String, limit: Int)
    case nextUp(userID: String, seriesID: String?, limit: Int, rewatching: Bool)
    /// A series page's own Next Up on Silo. With `EnableResumable=false` Silo answers nothing while an
    /// episode is in progress, and the page fell back to S1E1; with it on, the episode in progress
    /// comes first (measured 2026-11-28).
    case siloSeriesNextUp(userID: String, seriesID: String, limit: Int)
    case latestMedia(userID: String, parentID: String?, includeItemTypes: [ItemType]?, limit: Int)
    case upcoming(userID: String, limit: Int)
    case seasons(seriesID: String, userID: String)
    case episodes(seriesID: String, seasonID: String, userID: String)
    case similarItems(itemID: String, userID: String, limit: Int)
    /// GET /Playlists/{id}/Items: the playlist in its stored (manual) order. /Items?ParentId= gives
    /// no ordering guarantee for a playlist.
    case playlistItems(playlistID: String, userID: String, startIndex: Int, limit: Int)
    /// GET /Persons by name. People are their own item namespace, so a person is not reachable
    /// through the /Items search; this is the only way to a Jellyfin person id from a name.
    case persons(userID: String, searchTerm: String, limit: Int)
    /// DELETE /Items/{itemID}; Jellyfin cascades series→seasons→episodes server-side, called once per item.
    case deleteItem(itemID: String)

    // Genres
    case genres(userID: String)

    // Library filter facets (Sodalite#252): what a grid's filter menu offers, asked for that grid's
    // own library. `/Items/Filters` is the legacy call Jellyfin web still fills genres, ratings, tags
    // and years from; `/Items/Filters2` adds genre ids and the two language lists.
    case itemFilters(userID: String, scope: FacetScope)
    case itemFilters2(userID: String, scope: FacetScope)
    case studios(userID: String, scope: FacetScope)
    /// Emby has neither Filters route; each facet has a route of its own there, and every one of
    /// them comes back empty without `Recursive=true` (Sodalite#51). `StreamLanguages` also needs a
    /// `StreamType` (Audio or Subtitle).
    case embyFacet(facet: EmbyFacet, userID: String, scope: FacetScope)

    // PlaybackInfo body is the DeviceProfile dict (DirectPlayProfile [String: Any]) bridged through JSONValue for the Encodable body path.
    case playbackInfo(itemID: String, userID: String, payload: JSONValue)
    case livePlaybackInfo(itemID: String, userID: String, maxStreamingBitrate: Int, payload: JSONValue, autoOpen: Bool)
    case sessionPlaying(report: PlaybackStartReport)
    case sessionProgress(report: PlaybackProgressReport)
    case sessionStopped(report: PlaybackStopReport)

    // Favorites
    case markFavorite(userID: String, itemID: String)
    case unmarkFavorite(userID: String, itemID: String)

    // Played
    case markPlayed(userID: String, itemID: String)
    /// Sodalite#81: read and write one item's UserData, so offline progress can be handed back.
    case userItemData(itemID: String, userID: String)
    case updateUserItemData(itemID: String, userID: String, payload: JSONValue)
    /// POST /Users/{u}/Items/{i}/UserData, Emby's only UserData write. It replaces the whole record
    /// (measured on 4.10.2: a position-only body cleared Played), so the payload is always a merge.
    case embyUpdateUserData(itemID: String, userID: String, payload: JSONValue)
    /// Sets the user's 0 to 10 rating to nil. The UserData POST cannot: it only writes fields that
    /// arrive with a value.
    case clearUserRating(itemID: String, userID: String)
    case unmarkPlayed(userID: String, itemID: String)

    // Intro/Outro markers (Jellyfin 10.10+ native, or intro-skipper plugin on older servers)
    case mediaSegments(itemID: String)
    /// Emby has no /MediaSegments; its markers ride in the chapter list. `/Items?Ids=` needs no user
    /// id and works for a non-admin token (measured on 4.10.2).
    case embyItemChapters(itemID: String)

    // Subtitle RemoteSearch needs a server-side provider plugin (e.g. OpenSubtitles). `subtitleID` is provider-scoped, can contain slashes, so percent-encoded into the path.
    case remoteSearchSubtitles(itemID: String, language: String)
    case downloadRemoteSubtitle(itemID: String, subtitleID: String)
    /// DELETE external subtitle; needs subtitle-management rights.
    case deleteSubtitle(itemID: String, index: Int)

    // Live TV
    case liveTvChannels(userID: String, startIndex: Int, limit: Int, filter: GuideFilter)
    case liveTvPrograms(channelIDs: [String], userID: String, minEndDate: Date, maxStartDate: Date)
    /// Programs across the whole line-up, slim (no images): the guide's genre list, genre matches (#182) and category matches (#201).
    case liveTvProgramIndex(userID: String, window: GuideProgramWindow, genres: String?,
                            category: GuideFilter.Category?, startIndex: Int, limit: Int)
    case liveTvRecommendedPrograms(userID: String, category: LiveProgramCategory, limit: Int)
    case liveTvGuideInfo
    case closeLiveStream(liveStreamID: String)
    /// DELETE /Videos/ActiveEncodings: kill the transcode for this (device, play session) + its output. Without it a live transcode whose PlaybackStopped is lost (app kill/crash) keeps ffmpeg growing stream.ts until the disk fills.
    case stopActiveEncodings(deviceID: String, playSessionID: String)
    /// GET /Sessions: who the server thinks is playing what, right now. Read by the tuner sweep, which has to know whether a channel-scoped live stream id belongs to somebody else before closing it (#147).
    case sessions
    case liveTvRecordings(userID: String, isInProgress: Bool?)
    case liveTvTimers
    case liveTvSeriesTimers
    case liveTvTimerDefaults(programID: String)
    case createLiveTvTimer(payload: JSONValue)
    case deleteLiveTvTimer(timerID: String)
    case createLiveTvSeriesTimer(payload: JSONValue)
    case deleteLiveTvSeriesTimer(timerID: String)

    var path: String {
        switch self {
        case .publicInfo:
            "/System/Info/Public"
        case .brandingConfiguration:
            "/Branding/Configuration"
        case .publicUsers:
            "/Users/Public"
        case .authenticateByName:
            "/Users/AuthenticateByName"
        case .currentUser:
            "/Users/Me"
        case .userByID(let userID):
            "/Users/\(userID)"
        case .sessionLogout:
            "/Sessions/Logout"
        case .allUsers:
            "/Users"
        case .quickConnectInitiate:
            "/QuickConnect/Initiate"
        case .quickConnectCheck:
            "/QuickConnect/Connect"
        case .quickConnectAuthenticate:
            "/Users/AuthenticateWithQuickConnect"
        case .userViews(let userID):
            "/Users/\(userID)/Views"
        case .items(let userID, let query):
            // `/Users/{id}/Items` drops AudioLanguages and SubtitleLanguages without a word
            // (Jellyfin 12.2: a bogus language still answered all 59 films), `/Items` honours them.
            query.needsItemsRoot ? "/Items" : "/Users/\(userID)/Items"
        case .itemDetail(let userID, let itemID):
            "/Users/\(userID)/Items/\(itemID)"
        case .localTrailers(let userID, let itemID):
            "/Users/\(userID)/Items/\(itemID)/LocalTrailers"
        case .intros(let userID, let itemID):
            "/Users/\(userID)/Items/\(itemID)/Intros"
        case .specialFeatures(let userID, let itemID):
            "/Users/\(userID)/Items/\(itemID)/SpecialFeatures"
        case .themeSongs(_, let itemID):
            "/Items/\(itemID)/ThemeSongs"
        case .resumeItems(let userID, _, _):
            "/Users/\(userID)/Items/Resume"
        case .nextUp, .siloSeriesNextUp:
            "/Shows/NextUp"
        case .latestMedia(let userID, _, _, _):
            "/Users/\(userID)/Items/Latest"
        case .upcoming:
            "/Shows/Upcoming"
        case .seasons(let seriesID, _):
            "/Shows/\(seriesID)/Seasons"
        case .episodes(let seriesID, _, _):
            "/Shows/\(seriesID)/Episodes"
        case .similarItems(let itemID, _, _):
            "/Items/\(itemID)/Similar"
        case .playlistItems(let playlistID, _, _, _):
            "/Playlists/\(playlistID)/Items"
        case .persons:
            "/Persons"
        case .deleteItem(let itemID):
            "/Items/\(itemID)"
        case .genres:
            "/Genres"
        case .itemFilters:
            "/Items/Filters"
        case .itemFilters2:
            "/Items/Filters2"
        case .studios:
            "/Studios"
        case .embyFacet(let facet, _, _):
            facet.path
        case .playbackInfo(let itemID, _, _), .livePlaybackInfo(let itemID, _, _, _, _):
            "/Items/\(itemID)/PlaybackInfo"
        case .sessionPlaying:
            "/Sessions/Playing"
        case .sessionProgress:
            "/Sessions/Playing/Progress"
        case .sessionStopped:
            "/Sessions/Playing/Stopped"
        case .markFavorite(let userID, let itemID):
            "/Users/\(userID)/FavoriteItems/\(itemID)"
        case .unmarkFavorite(let userID, let itemID):
            "/Users/\(userID)/FavoriteItems/\(itemID)"
        case .markPlayed(let userID, let itemID):
            "/Users/\(userID)/PlayedItems/\(itemID)"
        case .userItemData(let itemID, _), .updateUserItemData(let itemID, _, _):
            "/UserItems/\(itemID)/UserData"
        case .clearUserRating(let itemID, _):
            "/UserItems/\(itemID)/Rating"
        case .embyUpdateUserData(let itemID, let userID, _):
            "/Users/\(userID)/Items/\(itemID)/UserData"
        case .unmarkPlayed(let userID, let itemID):
            "/Users/\(userID)/PlayedItems/\(itemID)"
        case .embyItemChapters:
            "/Items"
        case .mediaSegments(let itemID):
            "/MediaSegments/\(itemID)"
        case .remoteSearchSubtitles(let itemID, let language):
            "/Items/\(itemID)/RemoteSearch/Subtitles/\(language)"
        case .deleteSubtitle(let itemID, let index):
            "/Videos/\(itemID)/Subtitles/\(index)"
        case .downloadRemoteSubtitle(let itemID, let subtitleID):
            "/Items/\(itemID)/RemoteSearch/Subtitles/\(subtitleID.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? subtitleID)"
        case .liveTvChannels:
            "/LiveTv/Channels"
        case .liveTvPrograms, .liveTvProgramIndex:
            "/LiveTv/Programs"
        case .liveTvRecommendedPrograms:
            "/LiveTv/Programs/Recommended"
        case .liveTvGuideInfo:
            "/LiveTv/GuideInfo"
        case .closeLiveStream:
            // MediaInfoController, not LiveTvController: the class carries [Route("")] and the action
            // [HttpPost("LiveStreams/Close")], so the route has no /LiveTv prefix and never had one.
            // With the prefix every close answered 404, which is the same as never sending it, and a
            // live stream Jellyfin never closes ingests until the server restarts (#70).
            "/LiveStreams/Close"
        case .stopActiveEncodings:
            "/Videos/ActiveEncodings"
        case .sessions:
            "/Sessions"
        case .liveTvRecordings:
            "/LiveTv/Recordings"
        case .liveTvTimers, .createLiveTvTimer:
            "/LiveTv/Timers"
        case .liveTvSeriesTimers, .createLiveTvSeriesTimer:
            "/LiveTv/SeriesTimers"
        case .liveTvTimerDefaults:
            "/LiveTv/Timers/Defaults"
        case .deleteLiveTvTimer(let timerID):
            "/LiveTv/Timers/\(timerID)"
        case .deleteLiveTvSeriesTimer(let timerID):
            "/LiveTv/SeriesTimers/\(timerID)"
        }
    }

    var percentEncodedPath: String? {
        switch self {
        case .downloadRemoteSubtitle(let itemID, let subtitleID):
            let encodedID = subtitleID.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? subtitleID
            return "/Items/\(itemID)/RemoteSearch/Subtitles/\(encodedID)"
        default:
            return nil
        }
    }

    var method: HTTPMethod {
        switch self {
        case .authenticateByName, .quickConnectInitiate, .quickConnectAuthenticate, .markFavorite,
             .markPlayed, .sessionLogout, .updateUserItemData, .embyUpdateUserData,
             .playbackInfo, .livePlaybackInfo,
             .sessionPlaying, .sessionProgress, .sessionStopped,
             .closeLiveStream,
             .createLiveTvTimer, .createLiveTvSeriesTimer,
             .downloadRemoteSubtitle:
            .post
        case .unmarkFavorite, .unmarkPlayed, .clearUserRating, .deleteItem, .stopActiveEncodings,
             .deleteLiveTvTimer, .deleteLiveTvSeriesTimer, .deleteSubtitle:
            .delete
        default:
            .get
        }
    }

    static let livePlaybackInfoTimeout: TimeInterval = 60

    /// 90s for fire-and-forget session writes: a 30s drop on a slow CDN origin loses the position and strands a stale resume point (Sodalite#12). Everything else keeps 30s.
    var timeoutInterval: TimeInterval? {
        switch self {
        case .sessionPlaying, .sessionProgress, .sessionStopped:
            return 90
        case .playbackInfo, .livePlaybackInfo:
            // 60s (its old URLSession.shared ceiling); live AutoOpenLiveStream probes the tuner server-side and slow IPTV tuners exceed 30s.
            return Self.livePlaybackInfoTimeout
        case .brandingConfiguration:
            // Asked after every successful address probe; a slow answer must not hold up sign-in.
            return 3
        default:
            return nil
        }
    }

    var queryItems: [URLQueryItem]? {
        switch self {
        case .userItemData(_, let userID), .updateUserItemData(_, let userID, _), .clearUserRating(_, let userID):
            return [URLQueryItem(name: "userId", value: userID)]

        case .quickConnectCheck(let secret):
            return [URLQueryItem(name: "secret", value: secret)]

        case .playbackInfo(_, let userID, _):
            return [URLQueryItem(name: "UserId", value: userID)]

        case .livePlaybackInfo(_, let userID, let maxStreamingBitrate, _, let autoOpen):
            // AutoOpenLiveStream probes the tuner (known codecs → DirectStream/copy, real LiveStreamId); IsPlayback marks a real play; MaxStreamingBitrate caps a transcode fallback.
            // Without it nothing is opened or probed, and an M3U channel still answers with its provider URL in Path (#204).
            return [
                URLQueryItem(name: "UserId", value: userID),
                URLQueryItem(name: "AutoOpenLiveStream", value: autoOpen ? "true" : "false"),
                URLQueryItem(name: "IsPlayback", value: "true"),
                URLQueryItem(name: "StartTimeTicks", value: "0"),
                URLQueryItem(name: "MaxStreamingBitrate", value: String(maxStreamingBitrate)),
            ]

        case .items(let userID, let query):
            var items = query.toQueryItems()
            if query.needsItemsRoot { items.insert(URLQueryItem(name: "UserId", value: userID), at: 0) }
            return items

        case .itemFilters(let userID, let scope), .itemFilters2(let userID, let scope):
            return [URLQueryItem(name: "UserId", value: userID)] + scope.queryItems(sendsRecursive: true)

        case .embyFacet(let facet, let userID, let scope):
            var items = [
                URLQueryItem(name: "UserId", value: userID),
                URLQueryItem(name: "EnableImages", value: "false"),
                URLQueryItem(name: "EnableUserData", value: "false"),
            ] + scope.queryItems(sendsRecursive: false)
            items.append(URLQueryItem(name: "Recursive", value: "true"))
            if let streamType = facet.streamType {
                items.append(URLQueryItem(name: "StreamType", value: streamType))
            }
            return items

        case .studios(let userID, let scope):
            return [
                URLQueryItem(name: "UserId", value: userID),
                URLQueryItem(name: "SortBy", value: "SortName"),
                URLQueryItem(name: "SortOrder", value: "Ascending"),
                // Names and ids are all the menu reads. A secondary server answers under a 4 s
                // deadline, and a big library has thousands of studios.
                URLQueryItem(name: "EnableImages", value: "false"),
                URLQueryItem(name: "EnableUserData", value: "false"),
                URLQueryItem(name: "EnableTotalRecordCount", value: "false"),
            ] + scope.queryItems(sendsRecursive: false)

        case .localTrailers(let userID, _), .specialFeatures(let userID, _), .intros(let userID, _):
            // UserId for user data; detailFields so trailers arrive with MediaSources/Chapters like a playable detail item.
            return [
                URLQueryItem(name: "UserId", value: userID),
                URLQueryItem(name: "Fields", value: Self.detailFields),
            ]

        case .themeSongs(let userID, _):
            return [
                URLQueryItem(name: "UserId", value: userID),
                URLQueryItem(name: "InheritFromParent", value: "true"),
            ]

        case .itemDetail:
            // Needs the full detailFields (rich detail), incl. LocalTrailerCount so the Trailer button gates without a second round-trip.
            return [URLQueryItem(name: "Fields", value: Self.detailFields)]

        case .resumeItems(_, let mediaType, let limit):
            return [
                URLQueryItem(name: "MediaTypes", value: mediaType),
                URLQueryItem(name: "Limit", value: String(limit)),
                // Continue Watching is a Home carousel + resume deep-link; slim homeRowFields suffices.
                URLQueryItem(name: "Fields", value: Self.homeRowFields),
            ]

        case .nextUp(let userID, let seriesID, let limit, let rewatching):
            var items = [
                URLQueryItem(name: "UserId", value: userID),
                URLQueryItem(name: "Limit", value: String(limit)),
                // Next Up is a Home carousel + series-detail play button; slim homeRowFields suffices.
                URLQueryItem(name: "Fields", value: Self.homeRowFields),
                // EnableResumable=false: keep partially-watched episodes out of Next Up (else they double up with Continue Watching, the two rows fetch independently with no client dedup). Ignored by older servers.
                URLQueryItem(name: "EnableResumable", value: "false"),
            ]
            // EnableRewatching: surface the next episode even on a fully-watched series. Orthogonal to EnableResumable; only sent when on so older servers keep prior behaviour.
            if rewatching {
                items.append(URLQueryItem(name: "EnableRewatching", value: "true"))
            }
            if let seriesID {
                items.append(URLQueryItem(name: "SeriesId", value: seriesID))
            }
            return items

        case .siloSeriesNextUp(let userID, let seriesID, let limit):
            return [
                URLQueryItem(name: "UserId", value: userID),
                URLQueryItem(name: "Limit", value: String(limit)),
                URLQueryItem(name: "Fields", value: Self.homeRowFields),
                URLQueryItem(name: "EnableResumable", value: "true"),
                URLQueryItem(name: "SeriesId", value: seriesID),
            ]

        case .upcoming(let userID, let limit):
            return [
                URLQueryItem(name: "UserId", value: userID),
                URLQueryItem(name: "Limit", value: String(limit)),
                URLQueryItem(name: "Fields", value: Self.homeRowFields),
            ]

        case .latestMedia(_, let parentID, let includeItemTypes, let limit):
            var items = [
                URLQueryItem(name: "Limit", value: String(limit)),
                // Latest rows are Home carousels; slim homeRowFields.
                URLQueryItem(name: "Fields", value: Self.homeRowFields),
            ]
            if let parentID {
                items.append(URLQueryItem(name: "ParentId", value: parentID))
            }
            if let includeItemTypes {
                // Without IncludeItemTypes, dropping ParentId makes the row a movie+series+music jumble instead of a typed "Latest Movies"/"Latest Shows".
                items.append(URLQueryItem(
                    name: "IncludeItemTypes",
                    value: includeItemTypes.map(\.rawValue).joined(separator: ",")
                ))
            }
            return items

        case .seasons(_, let userID):
            return [
                URLQueryItem(name: "UserId", value: userID),
                // seasonListFields, NOT defaultFields: getSeasons gates the whole season+episode section and was the slowest detail round-trip on slow CDNs.
                URLQueryItem(name: "Fields", value: Self.seasonListFields),
            ]

        case .episodes(_, let seasonID, let userID):
            return [
                URLQueryItem(name: "SeasonId", value: seasonID),
                URLQueryItem(name: "UserId", value: userID),
                // episodeListFields, NOT defaultFields: dropping the heavy per-episode arrays is the big win on slow servers; episode detail (TechInfoBox) pulls the full set lazily on open.
                URLQueryItem(name: "Fields", value: Self.episodeListFields),
            ]

        case .playlistItems(_, let userID, let startIndex, let limit):
            return [
                URLQueryItem(name: "UserId", value: userID),
                URLQueryItem(name: "StartIndex", value: String(startIndex)),
                URLQueryItem(name: "Limit", value: String(limit)),
                // detailFields: the playlist's Play and Shuffle buttons enqueue these items directly.
                URLQueryItem(name: "Fields", value: Self.detailFields),
            ]

        case .similarItems(_, let userID, let limit):
            return [
                URLQueryItem(name: "UserId", value: userID),
                URLQueryItem(name: "Limit", value: String(limit)),
            ]

        case .persons(let userID, let searchTerm, let limit):
            // ProviderIds is what decides which candidate is the right person; the name search only narrows.
            return [
                URLQueryItem(name: "UserId", value: userID),
                URLQueryItem(name: "SearchTerm", value: searchTerm),
                URLQueryItem(name: "Limit", value: String(limit)),
                URLQueryItem(name: "Fields", value: "ProviderIds"),
            ]

        case .genres(let userID):
            return [
                URLQueryItem(name: "UserId", value: userID),
                URLQueryItem(name: "SortBy", value: "SortName"),
                URLQueryItem(name: "SortOrder", value: "Ascending"),
            ]

        case .embyItemChapters(let itemID):
            return [
                URLQueryItem(name: "Ids", value: itemID),
                URLQueryItem(name: "Fields", value: "Chapters"),
            ]

        case .mediaSegments:
            // Intro + Recap + Commercial (skip button) + Outro (early next-episode overlay). Repeated same-name items bind ASP.NET's list parameter.
            return [
                URLQueryItem(name: "includeSegmentTypes", value: "Intro"),
                URLQueryItem(name: "includeSegmentTypes", value: "Outro"),
                URLQueryItem(name: "includeSegmentTypes", value: "Recap"),
                URLQueryItem(name: "includeSegmentTypes", value: "Commercial"),
            ]

        case .liveTvChannels(let userID, let startIndex, let limit, let filter):
            return [
                URLQueryItem(name: "UserId", value: userID),
                URLQueryItem(name: "StartIndex", value: String(startIndex)),
                URLQueryItem(name: "Limit", value: String(limit)),
                URLQueryItem(name: "EnableImages", value: "true"),
                URLQueryItem(name: "AddCurrentProgram", value: "true"),
                // Server-side favorite sorting (via UserData IsFavorite) keeps StartIndex pagination + incremental diffing intact, which a client re-sort would break.
                URLQueryItem(name: "EnableUserData", value: "true"),
                URLQueryItem(name: "EnableFavoriteSorting", value: "true"),
            ] + filter.queryItems

        case .liveTvPrograms(let channelIDs, let userID, let minEnd, let maxStart):
            // Local formatter: ISO8601DateFormatter isn't Sendable so can't be a shared static; these requests are low-frequency.
            let iso = ISO8601DateFormatter()
            return [
                URLQueryItem(name: "ChannelIds", value: channelIDs.joined(separator: ",")),
                URLQueryItem(name: "UserId", value: userID),
                // Overlap, NOT containment (MinEndDate + MaxStartDate): the old MinStartDate filter dropped programs airing RIGHT NOW, emptying the EPG's first column.
                URLQueryItem(name: "MinEndDate", value: iso.string(from: minEnd)),
                URLQueryItem(name: "MaxStartDate", value: iso.string(from: maxStart)),
                URLQueryItem(name: "SortBy", value: "StartDate"),
                URLQueryItem(name: "EnableImages", value: "true"),
                // Genres: the guide dims programs outside an active genre filter (#182).
                URLQueryItem(name: "Fields", value: "Overview,SeriesName,ParentIndexNumber,IndexNumber,EpisodeTitle,Genres"),
            ]

        case .liveTvProgramIndex(let userID, let window, let genres, let category, let startIndex, let limit):
            var items = [
                URLQueryItem(name: "UserId", value: userID),
                URLQueryItem(name: "StartIndex", value: String(startIndex)),
                URLQueryItem(name: "Limit", value: String(limit)),
                // A stable order is what makes StartIndex paging safe.
                URLQueryItem(name: "SortBy", value: "StartDate,SortName"),
                URLQueryItem(name: "EnableImages", value: "false"),
                URLQueryItem(name: "EnableUserData", value: "false"),
                URLQueryItem(name: "EnableTotalRecordCount", value: "false"),
                URLQueryItem(name: "Fields", value: "Genres"),
            ]
            switch window {
            case .airing:
                items.append(URLQueryItem(name: "IsAiring", value: "true"))
            case .range(let start, let end):
                let iso = ISO8601DateFormatter()
                items.append(URLQueryItem(name: "MinEndDate", value: iso.string(from: start)))
                items.append(URLQueryItem(name: "MaxStartDate", value: iso.string(from: end)))
            }
            if let genres { items.append(URLQueryItem(name: "Genres", value: genres)) }
            if let category { items.append(URLQueryItem(name: category.queryName, value: "true")) }
            return items

        case .liveTvRecommendedPrograms(let userID, let category, let limit):
            let flags: [URLQueryItem] = switch category {
            case .airing: [URLQueryItem(name: "IsAiring", value: "true")]
            // Same exclusions as jellyfin-web's Episodes row, so a sports broadcast flagged as a series stays in Sports.
            case .series: [
                URLQueryItem(name: "IsSeries", value: "true"),
                URLQueryItem(name: "IsMovie", value: "false"),
                URLQueryItem(name: "IsSports", value: "false"),
                URLQueryItem(name: "IsKids", value: "false"),
                URLQueryItem(name: "IsNews", value: "false"),
            ]
            case .movies: [URLQueryItem(name: "IsMovie", value: "true")]
            case .sports: [URLQueryItem(name: "IsSports", value: "true")]
            case .kids:   [URLQueryItem(name: "IsKids", value: "true")]
            case .news:   [URLQueryItem(name: "IsNews", value: "true")]
            }
            // Without IsAiring the server runs a plain program query with no time filter, so rows led with programs that ended since the last guide refresh (#170).
            let upcoming = category == .airing ? [] : [URLQueryItem(name: "HasAired", value: "false")]
            return [
                URLQueryItem(name: "UserId", value: userID),
            ] + flags + upcoming + [
                URLQueryItem(name: "EnableImages", value: "true"),
                // ChannelInfo populates ChannelName so the card subtitle + synthesized JellyfinChannel have a name without a channel fetch.
                URLQueryItem(name: "Fields", value: "ChannelInfo,Overview,SeriesName,ParentIndexNumber,IndexNumber,EpisodeTitle"),
                URLQueryItem(name: "SortBy", value: "StartDate"),
                URLQueryItem(name: "Limit", value: String(limit)),
            ]

        case .closeLiveStream(let liveStreamID):
            return [URLQueryItem(name: "LiveStreamId", value: liveStreamID)]

        case .stopActiveEncodings(let deviceID, let playSessionID):
            return [
                URLQueryItem(name: "deviceId", value: deviceID),
                URLQueryItem(name: "playSessionId", value: playSessionID),
            ]

        case .liveTvRecordings(let userID, let isInProgress):
            var items = [
                URLQueryItem(name: "UserId", value: userID),
                URLQueryItem(name: "EnableImages", value: "true"),
                // CanDelete gates the trash chip: the server folds in EnableContentDeletionFromFolders.
                URLQueryItem(name: "Fields", value: "Overview,CanDelete"),
                // userData.playbackPositionTicks drives resume, matching liveTvChannels.
                URLQueryItem(name: "EnableUserData", value: "true"),
            ]
            // Modern Jellyfin leaves BaseItemDto.Status empty on recordings; the IsInProgress filter is how jellyfin-web finds active ones (verified against the live server).
            if let isInProgress {
                items.append(URLQueryItem(name: "IsInProgress", value: isInProgress ? "true" : "false"))
            }
            return items

        case .liveTvTimerDefaults(let programID):
            return [URLQueryItem(name: "programId", value: programID)]

        default:
            return nil
        }
    }

    var body: (any Encodable & Sendable)? {
        switch self {
        case .authenticateByName(let username, let password):
            AuthenticateBody(username: username, pw: password)
        case .quickConnectAuthenticate(let secret):
            QuickConnectAuthBody(secret: secret)
        case .playbackInfo(_, _, let payload), .livePlaybackInfo(_, _, _, let payload, _):
            payload
        case .updateUserItemData(_, _, let payload), .embyUpdateUserData(_, _, let payload):
            payload
        case .sessionPlaying(let report):
            report
        case .sessionProgress(let report):
            report
        case .sessionStopped(let report):
            report
        case .createLiveTvTimer(let payload), .createLiveTvSeriesTimer(let payload):
            payload
        default:
            nil
        }
    }

    var requiresAuth: Bool {
        switch self {
        case .publicInfo, .brandingConfiguration, .publicUsers, .authenticateByName, .quickConnectInitiate,
             .quickConnectCheck, .quickConnectAuthenticate:
            false
        default:
            true
        }
    }

    /// The detail-screen / playback field set: everything a `DetailView` renders plus what
    /// `PlayerViewModel` and `PlayerHostController` read straight off the item (chapters, trickplay,
    /// mediaStreams, mediaSources). Named `defaultFields` until Sodalite#68, when it was the value
    /// `ItemQuery` fell back to for any caller that left `fields` nil, which is how four grid queries
    /// ended up asking a large library for cast lists and chapter arrays no cell renders. There is no
    /// fallback any more: `ItemQuery.fields` has no default and every call site picks its set.
    nonisolated static let detailFields = "Overview,Genres,People,Studios,MediaStreams,MediaSources,CommunityRating,CriticRating,OfficialRating,ImageTags,BackdropImageTags,ParentBackdropImageTags,SeriesPrimaryImageTag,ProviderIds,Chapters,LocalTrailerCount,SpecialFeatureCount,RemoteTrailers,Trickplay,PrimaryImageAspectRatio"

    /// Season bar: ChildCount (episode count per season) without defaultFields' heavy arrays. Name/index/watched are base/UserData fields.
    /// It must be `ChildCount`, NOT `ItemCounts`: Jellyfin's DtoService fills a Season's ChildCount only under `ItemFields.ChildCount`; `ItemCounts` sets it on the ItemsByName path (people/genres/studios) and leaves a Season's nil. With the wrong field every season read as zero episodes, which the catalog's Jellyfin ground-truth reconcile scores as "deleted".
    /// Overview rides along for the season synopsis box: a per-season text field, not one of defaultFields' heavy arrays, so the round-trip stays cheap.
    /// SpecialFeatureCount gates the season's own extras row (Sodalite#243): one count per season, and the extras themselves are fetched only for a season that has some.
    static let seasonListFields = "ChildCount,Overview,SpecialFeatureCount"

    /// Episode list: only synopsis + thumbnail; name/index/runtime/watched are base/UserData. Heavy per-episode arrays omitted, episode detail pulls them lazily on open.
    static let episodeListFields = "Overview,ImageTags"

    /// Every surface that renders a poster/landscape card: Home carousels, the library and
    /// provider/genre grids, search results, the person page. Image tags only; title/year/series/
    /// watched ride as base/UserData fields, and tapping a card re-fetches the full set in Detail.
    /// detailFields per item is dead weight on a 16-30-item row (Sodalite#12) and worse on a 200-item
    /// grid over a large library (Sodalite#68). `nonisolated` so detached precompute closures read it
    /// without a MainActor hop (immutable, so cross-actor safe).
    /// `Width`/`Height` are the one cheap exception (Sodalite#79): DtoService reads them off the
    /// BaseItem row, unlike MediaStreams which costs a GetStaticMediaSources call per item. They
    /// stay in the set whether or not the badge setting is on, because grid and precompute write
    /// the same FilterCache keys and two writers of one key must not carry different field sets.
    /// `DateCreated`, `SortName` and `ProviderIds` are what a combined Home sorts and deduplicates by
    /// (Sodalite#85), small enough to ride on every card.
    nonisolated static let homeRowFields = "ImageTags,BackdropImageTags,ParentBackdropImageTags,SeriesPrimaryImageTag,Width,Height,DateCreated,SortName,ProviderIds,PrimaryImageAspectRatio"

    /// Music browse rows: image tags + album/artist linkage; IndexNumber/ParentIndexNumber/RunTimeTicks/ProductionYear come back without an explicit Fields request.
    nonisolated static let musicListFields = "ImageTags,Artists,AlbumArtist,AlbumId,AlbumPrimaryImageTag"
}

struct ItemQuery: Sendable {
    var parentID: String?
    /// `Ids=` lookup; batch-resolves parent series for episodes /Items/Latest returns ungrouped (series with one fresh episode).
    var ids: [String]?
    var includeItemTypes: [ItemType]?
    var sortBy: String?
    var sortOrder: String?
    var limit: Int?
    var startIndex: Int?
    var searchTerm: String?
    var genres: [String]?
    var studioNames: [String]?
    var isFavorite: Bool?
    /// Jellyfin `Filters` (IsPlayed/IsUnplayed/IsResumable); drives the library-grid watch-status filter (Sodalite#17).
    var filters: [String]?
    /// Single provider-id match ("tmdb.123"). `AnyProviderIdEquals` takes one value only, so the home smart-provider filter fans out multi-id lookups as parallel queries.
    var anyProviderIdEquals: String?
    /// `PersonIds=`: every item a person is credited on. Unlike provider ids this one Jellyfin does
    /// filter server-side, so the person page can ask for its library titles directly (Sodalite#57).
    var personIDs: [String]?
    /// `IsMissing=false` keeps episodes the server lists without holding a file out of the response.
    /// Jellyfin applies it to episodes only, and it covers missing but not unaired ones, so callers
    /// still check `isVirtual` on what comes back (Sodalite#57).
    var isMissing: Bool?
    /// `MaxPremiereDate=`: upper bound on the release/air date. Only the release-ordered home rows
    /// pass it, and they must: `SortBy=PremiereDate` puts unaired titles first, and Jellyfin lists
    /// unaired episodes as virtual items whenever the admin enables "display missing episodes".
    /// `IsMissing=false` does not cover them (see above), so the clamp and the `isVirtual` filter
    /// are separate nets rather than alternatives.
    var maxPremiereDate: Date?
    /// `MinPremiereDate=`: lower bound on the air date. The Upcoming row asks for episodes from
    /// yesterday on, which is the query `/Shows/Upcoming` runs on the server, minus its fixed sort.
    var minPremiereDate: Date?
    /// Jellyfin `Fields=`, deliberately without a default. It used to be optional with a
    /// `fields ?? defaultFields` fallback, so a caller that simply did not think about it silently
    /// asked for the detail-screen set; four grid queries did exactly that (Sodalite#68). Pick one:
    /// `JellyfinEndpoint.homeRowFields` for anything that renders a card, `detailFields` for items
    /// handed to the player without a re-fetch, `""` when only ids or `totalRecordCount` are read.
    var fields: String
    /// `CollapseBoxSetItems`: false (the default) keeps every movie standing alone, true forces
    /// BoxSet grouping, nil omits the param so the server's own "Group movies into collections"
    /// config decides (Sodalite#44). Only the My Media library grids pass nil; home rows, search and
    /// shuffle stay flat, else a freshly added movie hides behind a collection tile.
    var collapseBoxSetItems: Bool? = false
    /// `Recursive`: false lists only the parent's direct children, which is how a folder-browsed
    /// library walks its tree one level per screen (Sodalite#180).
    var recursive = true
    /// `NameLessThan` / `NameStartsWithOrGreater`: with `Limit=0` the count is the slot a letter
    /// starts at, which is how the alphabet rail jumps without loading the gap (Sodalite#86).
    var nameLessThan: String?
    var nameStartsWithOrGreater: String?

    // The library filter menu (Sodalite#252). Several values in one parameter match any of them,
    // separate parameters all have to match.
    /// `GenreIds`, next to `genres`: the two are separate constraints on the server, so a genre
    /// tile's own genre and a genre picked in its menu narrow together instead of widening.
    var genreIDs: [String]?
    /// `StudioIds`. Careful: when `Studios` names are also sent, the server takes the names and
    /// ignores these, so a studio tile hides the menu's studio group.
    var studioIDs: [String]?
    var officialRatings: [String]?
    var tags: [String]?
    var years: [Int]?
    var hasSubtitles: Bool?
    var hasTrailer: Bool?
    var hasSpecialFeature: Bool?
    var hasThemeSong: Bool?
    var hasThemeVideo: Bool?
    /// `IsHd`: true is HD, false is SD. 4K is neither (Jellyfin 12.2 counts it under `Is4K` only).
    var isHD: Bool?
    var is4K: Bool?
    var is3D: Bool?
    /// `VideoTypes` (Dvd, BluRay, Iso).
    var videoTypes: [String]?
    var audioLanguages: [String]?
    var subtitleLanguages: [String]?
    /// `SeriesStatus` (Continuing, Ended, Unreleased).
    var seriesStatus: [String]?

    /// The language filters only work on `/Items`, see `JellyfinEndpoint.items`.
    var needsItemsRoot: Bool {
        !(audioLanguages ?? []).isEmpty || !(subtitleLanguages ?? []).isEmpty
    }

    /// Fixed-format UTC: the server parses this, it is not display text, so no locale-aware formatter.
    private static let premiereDateFormatter = ISO8601DateFormatter()

    func toQueryItems() -> [URLQueryItem] {
        var items: [URLQueryItem] = []

        if let parentID { items.append(URLQueryItem(name: "ParentId", value: parentID)) }
        if let ids {
            items.append(URLQueryItem(name: "Ids", value: ids.joined(separator: ",")))
        }
        if let types = includeItemTypes {
            items.append(URLQueryItem(name: "IncludeItemTypes", value: types.map(\.rawValue).joined(separator: ",")))
        }
        if let sortBy { items.append(URLQueryItem(name: "SortBy", value: sortBy)) }
        if let sortOrder { items.append(URLQueryItem(name: "SortOrder", value: sortOrder)) }
        if let limit { items.append(URLQueryItem(name: "Limit", value: String(limit))) }
        if let startIndex { items.append(URLQueryItem(name: "StartIndex", value: String(startIndex))) }
        if let searchTerm { items.append(URLQueryItem(name: "SearchTerm", value: searchTerm)) }
        if let nameLessThan { items.append(URLQueryItem(name: "NameLessThan", value: nameLessThan)) }
        if let nameStartsWithOrGreater {
            items.append(URLQueryItem(name: "NameStartsWithOrGreater", value: nameStartsWithOrGreater))
        }
        if let genres {
            items.append(URLQueryItem(name: "Genres", value: genres.joined(separator: "|")))
        }
        if let studioNames {
            items.append(URLQueryItem(name: "Studios", value: studioNames.joined(separator: "|")))
        }
        if let isFavorite { items.append(URLQueryItem(name: "IsFavorite", value: String(isFavorite))) }
        if let filters {
            items.append(URLQueryItem(name: "Filters", value: filters.joined(separator: ",")))
        }
        if let anyProviderIdEquals {
            items.append(URLQueryItem(name: "AnyProviderIdEquals", value: anyProviderIdEquals))
        }
        if let personIDs, !personIDs.isEmpty {
            items.append(URLQueryItem(name: "PersonIds", value: personIDs.joined(separator: ",")))
        }
        if let isMissing { items.append(URLQueryItem(name: "IsMissing", value: String(isMissing))) }
        if let minPremiereDate {
            items.append(
                URLQueryItem(name: "MinPremiereDate", value: Self.premiereDateFormatter.string(from: minPremiereDate))
            )
        }
        if let maxPremiereDate {
            items.append(
                URLQueryItem(name: "MaxPremiereDate", value: Self.premiereDateFormatter.string(from: maxPremiereDate))
            )
        }

        appendList("GenreIds", genreIDs, separator: "|", to: &items)
        appendList("StudioIds", studioIDs, separator: "|", to: &items)
        appendList("OfficialRatings", officialRatings, separator: "|", to: &items)
        appendList("Tags", tags, separator: "|", to: &items)
        appendList("Years", years?.map(String.init), separator: ",", to: &items)
        appendFlag("HasSubtitles", hasSubtitles, to: &items)
        appendFlag("HasTrailer", hasTrailer, to: &items)
        appendFlag("HasSpecialFeature", hasSpecialFeature, to: &items)
        appendFlag("HasThemeSong", hasThemeSong, to: &items)
        appendFlag("HasThemeVideo", hasThemeVideo, to: &items)
        appendFlag("IsHd", isHD, to: &items)
        appendFlag("Is4K", is4K, to: &items)
        appendFlag("Is3D", is3D, to: &items)
        appendList("VideoTypes", videoTypes, separator: ",", to: &items)
        appendList("AudioLanguages", audioLanguages, separator: ",", to: &items)
        appendList("SubtitleLanguages", subtitleLanguages, separator: ",", to: &items)
        appendList("SeriesStatus", seriesStatus, separator: ",", to: &items)

        items.append(URLQueryItem(name: "Fields", value: fields))
        items.append(URLQueryItem(name: "Recursive", value: String(recursive)))
        // Omitted entirely when nil: Jellyfin only consults its own grouping config while the param is absent (an explicit false overrides the admin's setting). The Collections row uses a dedicated BoxSet query, unaffected either way.
        if let collapseBoxSetItems {
            items.append(URLQueryItem(name: "CollapseBoxSetItems", value: String(collapseBoxSetItems)))
        }

        return items
    }

    private func appendList(_ name: String, _ values: [String]?, separator: String, to items: inout [URLQueryItem]) {
        guard let values, !values.isEmpty else { return }
        items.append(URLQueryItem(name: name, value: values.joined(separator: separator)))
    }

    private func appendFlag(_ name: String, _ value: Bool?, to items: inout [URLQueryItem]) {
        guard let value else { return }
        items.append(URLQueryItem(name: name, value: String(value)))
    }
}

/// Which library a filter menu describes: the grid's own parent and item types, never the whole
/// server (the app's `/Genres` call is server-wide and the wrong list here).
enum EmbyFacet: Sendable, Hashable {
    case genres, tags, officialRatings, years, studios, audioLanguages, subtitleLanguages

    var path: String {
        switch self {
        case .genres: "/Genres"
        case .tags: "/Tags"
        case .officialRatings: "/OfficialRatings"
        case .years: "/Years"
        case .studios: "/Studios"
        case .audioLanguages, .subtitleLanguages: "/StreamLanguages"
        }
    }

    var streamType: String? {
        switch self {
        case .audioLanguages: "Audio"
        case .subtitleLanguages: "Subtitle"
        default: nil
        }
    }
}

struct FacetScope: Sendable, Hashable {
    var parentID: String?
    var includeItemTypes: [ItemType]?
    /// A folder grid lists one level. Only `/Items/Filters2` takes `Recursive`; the legacy
    /// `/Items/Filters` and `/Studios` ignore it, so a folder's genre, year and studio lists may
    /// describe its whole parent.
    var recursive = true

    init(parentID: String?, includeItemTypes: [ItemType]?, recursive: Bool = true) {
        self.parentID = parentID
        self.includeItemTypes = includeItemTypes
        self.recursive = recursive
    }

    init(query: ItemQuery) {
        self.init(parentID: query.parentID, includeItemTypes: query.includeItemTypes, recursive: query.recursive)
    }

    func queryItems(sendsRecursive: Bool) -> [URLQueryItem] {
        var items: [URLQueryItem] = []
        if let parentID { items.append(URLQueryItem(name: "ParentId", value: parentID)) }
        if let includeItemTypes, !includeItemTypes.isEmpty {
            items.append(URLQueryItem(name: "IncludeItemTypes", value: includeItemTypes.map(\.rawValue).joined(separator: ",")))
        }
        if sendsRecursive { items.append(URLQueryItem(name: "Recursive", value: String(recursive))) }
        return items
    }
}

private struct AuthenticateBody: Encodable, Sendable {
    let username: String
    let pw: String

    enum CodingKeys: String, CodingKey {
        case username = "Username"
        case pw = "Pw"
    }
}

private struct QuickConnectAuthBody: Encodable, Sendable {
    let secret: String

    enum CodingKeys: String, CodingKey {
        case secret = "Secret"
    }
}