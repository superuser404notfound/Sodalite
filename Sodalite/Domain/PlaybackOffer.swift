import Foundation

/// How the server hands a file over.
nonisolated enum PlayMethod: Sendable, Hashable {
    /// The file as it is.
    case directPlay
    /// The file's streams repackaged into another container, nothing re-encoded.
    case directStream
    /// The server encodes a new stream.
    case transcode

    /// The name the stats overlay shows. It is the spelling server logs and dashboards use, so a
    /// reader can match the two.
    var label: String {
        switch self {
        case .directPlay: "DirectPlay"
        case .directStream: "DirectStream"
        case .transcode: "Transcode"
        }
    }
}

/// What the app asks the server before it plays an item.
nonisolated struct PlaybackRequest: Sendable, Hashable {
    var itemID: String
    var userID: String
    /// nil sends no profile, which is how music and the track list refresh ask.
    var capabilities: PlaybackCapabilities?
    var purpose: PlaybackPurpose
    /// Pins the answer to one version. Only an id the server gave out may go here.
    var versionID: String?
    /// The audio track a transcode should carry. Counts only together with `versionID`.
    var audioTrack: Int?

    init(itemID: String, userID: String, capabilities: PlaybackCapabilities?, purpose: PlaybackPurpose,
         versionID: String? = nil, audioTrack: Int? = nil) {
        self.itemID = itemID
        self.userID = userID
        self.capabilities = capabilities
        self.purpose = purpose
        self.versionID = versionID
        self.audioTrack = audioTrack
    }
}

/// The server's id for one playback session, sent back with every report and the encoding stop.
nonisolated struct PlaybackSessionHandle: Codable, Sendable, Hashable {
    let rawValue: String
}

/// The URL playback opens and how the server delivers it.
nonisolated struct PlaybackRoute: Sendable, Hashable {
    let url: URL
    let method: PlayMethod
    /// The session the server opened for this route. A backend that hands out a stream only once a
    /// session starts answers with it here, and the player reports under it instead of the offer's.
    /// nil keeps the offer's session.
    let session: PlaybackSessionHandle?
    /// Where the stream sits on the item's timeline, when its zero is not the item's. nil for a
    /// stream that is the whole item from position zero.
    let timeline: StreamTimeline?
    /// Every subtitle of this route, embedded ones too, is served as a file of its own, the way a
    /// transcode serves them: the stream carries none the engine could read.
    let subtitlesAsSidecars: Bool
    /// The URL is an HLS playlist the server writes while it plays, whatever `method` says (a copy
    /// into HLS is a direct stream). The engine hands it to AVPlayer as it is, the way it plays a
    /// transcode, and like a transcode it carries only the audio the open named, so an audio pick
    /// reopens it.
    let servesHLSPlaylist: Bool

    init(url: URL, method: PlayMethod, session: PlaybackSessionHandle? = nil, timeline: StreamTimeline? = nil,
         subtitlesAsSidecars: Bool = false, servesHLSPlaylist: Bool = false) {
        self.url = url
        self.method = method
        self.session = session
        self.timeline = timeline
        self.subtitlesAsSidecars = subtitlesAsSidecars
        self.servesHLSPlaylist = servesHLSPlaylist
    }

    /// Whether this URL may be warmed before anything asks to play it.
    ///
    /// Direct play and direct stream are a file the server hands over, and warming one costs it
    /// a range request. A transcode URL is neither: asking for it starts an ffmpeg session on
    /// the server for an item nobody is watching, and what comes back is an HLS playlist, which
    /// the engine plays through AVPlayer, where it issues no requests of its own and there is
    /// nothing for a later load to adopt. So the expensive one is also the useless one. A copy
    /// into a server-written playlist is the same case.
    var isWarmable: Bool { method != .transcode && !servesHLSPlaylist }
}

/// A stream that shows the item from `origin` on, packaged by the server while it plays (a copy
/// remux started at a resume point). The engine gets `origin` as its timeline origin and presents the
/// stream on item time, so the player reads, reports and seeks item seconds throughout.
nonisolated struct StreamTimeline: Sendable, Hashable {
    /// The item position the stream's zero shows.
    var origin: Duration
    /// The stream holds only what the server produced so far. A seek outside that part opens a new
    /// stream at the target instead.
    var isGrowing: Bool
    /// The item's whole length when the server knows it. A growing stream's own length is only the
    /// part produced so far.
    var itemDuration: Duration?

    /// What a seek to `target` (item seconds) does on this stream. `producedEnd` is the item second
    /// the stream reaches so far: the engine's duration, which under a timeline origin is item time and
    /// reads 0 while the playlist still grows.
    enum SeekPlan: Equatable {
        /// Seek the engine to this item second.
        case seek(itemSeconds: Double)
        /// The target is outside the stream: open a new one there.
        case reopen(itemSeconds: Double)
    }

    static let originTolerance = 0.05

    func plan(seekTo target: Double, producedSeconds producedEnd: Double) -> SeekPlan {
        // The engine lands a target this close to the origin on it (`timelineGapTarget`), so it plays.
        if target < origin.inSeconds - Self.originTolerance { return .reopen(itemSeconds: target) }
        // A second of slack: the playlist's last segment is still being written.
        if isGrowing, target > producedEnd - 1 { return .reopen(itemSeconds: target) }
        return .seek(itemSeconds: target)
    }
}

/// What the load asks of the session `MediaPlaybackBackend.openRoute` opens. A backend whose
/// route needs no session ignores it.
nonisolated struct RouteOpenOptions: Sendable, Hashable {
    /// Where playback starts. nil is the beginning.
    var startPosition: Duration?
    /// The server's index of the audio track to start with. nil leaves the pick to the server.
    var audioTrack: Int?
    /// The server's index of a subtitle to burn in. nil burns none, the app draws its own.
    var subtitleTrack: Int?
    var quality: StreamingQuality
}

/// Why `MediaPlaybackBackend.openRoute` gave no route.
nonisolated enum RouteOpenError: Error, Equatable {
    /// The source offers nothing this app can open, or the address still may not get credentials
    /// after its proof.
    case noRoute
    /// The server said it will not deliver this source, for a reason no retry changes. The player
    /// leaves with `message` (the server's own words where it sent any) instead of the error screen.
    case refused(message: String?)
}

/// How a transcode of a source comes out, for the probe that reads which codec the server encodes in.
nonisolated enum TranscodeDelivery: Sendable, Hashable {
    /// An HLS master. Building it starts no encode, so it is cheap to fetch.
    case playlist
    /// One progressive file. Fetching it starts an encode that never ends (Sodalite#191).
    case progressive
}

/// What the backend needs to build a source's route later. It carries no address and no token. The
/// route is built when it is opened, from the address and credentials that hold at that moment, so
/// an offer kept across a network change never hands out a URL for an address that is no longer
/// proved (audit NET-201).
///
/// `payload` is the backend's own, keyed by names only that backend knows, and callers do not read
/// it. A stream reference scoped to one session may sit there, an account token never. The one field
/// a caller may read is `method`, which says how the server offered to deliver the source. Only the
/// backend that made the recipe turns it into a route.
nonisolated struct PlaybackRouteRecipe: Sendable, Hashable {
    /// The method the server offered, nil when it offered none this app can open.
    let method: PlayMethod?
    let payload: [String: String]

    init(method: PlayMethod?, payload: [String: String]) {
        self.method = method
        self.payload = payload
    }
}

/// One version as the server offers to play it.
nonisolated struct OfferedSource: Sendable, Identifiable {
    let version: MediaVersion
    /// Turned into a `PlaybackRoute` by the backend at the moment of use.
    let recipe: PlaybackRouteRecipe
    /// The audio track a transcode carries when the server named one. The player falls back to the
    /// default-flagged track, then the first, when it did not.
    let requestedAudioTrack: Int?
    /// The server picked a subtitle of its own and burns it into the transcode.
    let burnsInSubtitle: Bool
    /// nil when the server offers no transcode of this source. A source can offer one next to a
    /// direct-play verdict, which is what a download at a capped rung fetches.
    let transcodeDelivery: TranscodeDelivery?
    /// The handle that releases the stream a live open started. nil for VOD and for an answer that
    /// opened nothing.
    let liveTuner: LiveTunerHandle?
    /// nil for VOD.
    let liveRoute: LiveRouteFacts?

    var id: String { version.id }
    var tracks: [MediaTrack]? { version.tracks }
    var offersTranscode: Bool { transcodeDelivery != nil }

    init(version: MediaVersion, recipe: PlaybackRouteRecipe? = nil, requestedAudioTrack: Int? = nil,
         burnsInSubtitle: Bool = false, transcodeDelivery: TranscodeDelivery? = nil,
         liveTuner: LiveTunerHandle? = nil, liveRoute: LiveRouteFacts? = nil) {
        self.version = version
        self.recipe = recipe ?? PlaybackRouteRecipe(method: nil, payload: [:])
        self.requestedAudioTrack = requestedAudioTrack
        self.burnsInSubtitle = burnsInSubtitle
        self.transcodeDelivery = transcodeDelivery
        self.liveTuner = liveTuner
        self.liveRoute = liveRoute
    }
}

/// The server's answer to a `PlaybackRequest`.
nonisolated struct PlaybackOffer: Sendable {
    var sources: [OfferedSource]
    var session: PlaybackSessionHandle?
}
