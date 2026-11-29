import Foundation
import Testing
@testable import Sodalite

/// Every PlaybackInfo request a start sends, in order, for the paths `resolveServerSource` can take.
/// The literals were captured against PlaybackInfo before the player asked for a playback offer
/// instead, so they pin that the move kept the requests, their order and their arguments.
@MainActor
@Suite("Playback negotiation sequence", .serialized)
struct PlaybackNegotiationSequenceTests {
    /// One video, German default audio, English audio, one subtitle.
    private static let streams = #"""
    [{"Index":0,"Type":"Video","Codec":"hevc"},
     {"Index":1,"Type":"Audio","Codec":"eac3","Language":"deu","Channels":6,"IsDefault":true},
     {"Index":2,"Type":"Audio","Codec":"eac3","Language":"eng","Channels":6,"IsDefault":false},
     {"Index":3,"Type":"Subtitle","Codec":"srt","Language":"deu"}]
    """#

    static func directPlaySource(_ id: String) -> String {
        #"{"Id":"\#(id)","Container":"mkv","Bitrate":8000000,"SupportsDirectPlay":true,"MediaStreams":\#(streams)}"#
    }

    static func transcodeSource(_ id: String, query: String) -> String {
        #"{"Id":"\#(id)","Container":"mkv","Bitrate":20000000,"SupportsTranscoding":true,"TranscodingUrl":"/videos/ep-1/master.m3u8?MediaSourceId=\#(id)&\#(query)","MediaStreams":\#(streams)}"#
    }

    static func answer(_ sources: [String], session: String = "ps-1") -> String {
        #"{"MediaSources":[\#(sources.joined(separator: ","))],"PlaySessionId":"\#(session)"}"#
    }

    private func makeViewModel(
        _ service: NegotiationRecordingService,
        quality: StreamingQuality,
        preferredAudioLanguage: String?,
        trackMemory: TrackSelectionMemory? = nil,
        prefetch: PrefetchedPlaybackInfo? = nil,
        preferredMediaSourceID: String? = nil,
        launchTrackPick: LaunchTrackPick? = nil
    ) throws -> PlayerViewModel {
        let item = try JSONDecoder().decodeJellyfinItem(
            from: Data(#"{"Id":"ep-1","Name":"Episode","Type":"Movie","RunTimeTicks":36000000000}"#.utf8))
        let preferences = PlaybackPreferences(store: UserDefaults(suiteName: "test.negotiation.\(UUID().uuidString)")!)
        preferences.preferredAudioLanguage = preferredAudioLanguage
        preferences.rememberTrackSelections = true
        let vm = PlayerViewModel(
            item: item, startFromBeginning: true, playbackService: service, userID: "user",
            preferences: preferences, trackMemory: trackMemory, cachedPlaybackInfo: prefetch,
            preferredMediaSourceID: preferredMediaSourceID, launchTrackPick: launchTrackPick)
        vm.streamingQuality = quality
        return vm
    }

    private func start(_ vm: PlayerViewModel) async {
        await vm.startPlayback()
        vm.stopPlayback()
    }

    @Test func directPlay() async throws {
        let service = NegotiationRecordingService { _ in Self.answer([Self.directPlaySource("src-1")]) }
        let vm = try makeViewModel(service, quality: .original, preferredAudioLanguage: "eng")
        await start(vm)
        #expect(service.requests == [
            "item=ep-1 user=user cap=200000000 purpose=stream source=nil audio=nil",
        ])
        #expect(vm.mediaSourceID == "src-1")
    }

    /// The server picked a subtitle and burns it in, so the start asks again pinned to the source, with
    /// the audio the start would have picked.
    @Test func transcodeWithAServerBurnedSubtitle() async throws {
        let service = NegotiationRecordingService { request in
            request.mediaSourceID == nil
                ? Self.answer([Self.transcodeSource("src-1", query: "AudioStreamIndex=1&SubtitleStreamIndex=3&SubtitleMethod=Encode")])
                : Self.answer([Self.transcodeSource("src-1", query: "AudioStreamIndex=2&SubtitleStreamIndex=-1&SubtitleMethod=Encode")],
                              session: "ps-2")
        }
        let vm = try makeViewModel(service, quality: .mbps4, preferredAudioLanguage: "eng")
        await start(vm)
        #expect(service.requests == [
            "item=ep-1 user=user cap=4000000 purpose=stream source=nil audio=nil",
            "item=ep-1 user=user cap=4000000 purpose=stream source=src-1 audio=2",
        ])
        #expect(vm.mediaSourceID == "src-1")
    }

    /// Nobody named an audio and the server encodes its default, so the remembered track goes into a
    /// second request pinned to the source.
    @Test func transcodeWithNoAudioNamedAndARememberedTrack() async throws {
        let service = NegotiationRecordingService { request in
            Self.answer([Self.transcodeSource("src-1", query: "AudioStreamIndex=\(request.audioStreamIndex ?? 1)&SubtitleStreamIndex=-1")])
        }
        let memory = TrackSelectionMemory(store: UserDefaults(suiteName: "test.negotiation.memory.\(UUID().uuidString)")!)
        let english = try #require(try JSONDecoder().decode([JellyfinMediaStreamDTO].self, from: Data(Self.streams.utf8))
            .map { $0.toMediaTrack() }.first { $0.language == "eng" })
        memory.recordAudio(TrackSelectionMatcher.audioSignature(english, in: [english]),
                           for: TrackSelectionMemory.scopeKey(userID: "user", itemID: "ep-1", seriesID: nil))
        let vm = try makeViewModel(service, quality: .mbps4, preferredAudioLanguage: "deu", trackMemory: memory)
        await start(vm)
        #expect(service.requests == [
            "item=ep-1 user=user cap=4000000 purpose=stream source=nil audio=nil",
            "item=ep-1 user=user cap=4000000 purpose=stream source=src-1 audio=2",
        ])
    }

    /// The audio picked on the detail page goes into the first request, and a prefetch of the same item
    /// cannot stand in for it, because it was asked without that audio.
    @Test func transcodeWithADetailPageAudioPick() async throws {
        let service = NegotiationRecordingService { _ in
            Self.answer([Self.transcodeSource("src-1", query: "AudioStreamIndex=2&SubtitleStreamIndex=-1")])
        }
        let signature = TrackSignature(language: "eng", isForced: false, isExternal: false, codec: "eac3",
                                       descriptor: nil, channels: 6)
        let pick = LaunchTrackPick(itemID: "ep-1", sourceID: "src-1",
                                   audio: LaunchTrackPick.Audio(streamIndex: 2, signature: signature), subtitle: nil)
        let prefetch = try Self.prefetch(itemID: "ep-1", quality: .mbps4,
                                         Self.answer([Self.transcodeSource("src-1", query: "AudioStreamIndex=1")]))
        let vm = try makeViewModel(service, quality: .mbps4, preferredAudioLanguage: "deu", prefetch: prefetch,
                                   preferredMediaSourceID: "src-1", launchTrackPick: pick)
        await start(vm)
        #expect(service.requests == [
            "item=ep-1 user=user cap=4000000 purpose=stream source=src-1 audio=2",
        ])
    }

    @Test func aPinnedVersion() async throws {
        let service = NegotiationRecordingService { _ in
            Self.answer([Self.directPlaySource("src-1"), Self.directPlaySource("src-2")])
        }
        let vm = try makeViewModel(service, quality: .original, preferredAudioLanguage: "eng",
                                   preferredMediaSourceID: "src-2")
        await start(vm)
        #expect(service.requests == [
            "item=ep-1 user=user cap=200000000 purpose=stream source=src-2 audio=nil",
        ])
        #expect(vm.mediaSourceID == "src-2")
    }

    @Test func aPrefetchHit() async throws {
        let service = NegotiationRecordingService { _ in Self.answer([Self.directPlaySource("src-1")]) }
        let prefetch = try Self.prefetch(itemID: "ep-1", quality: .original, Self.answer([Self.directPlaySource("src-pre")]))
        let vm = try makeViewModel(service, quality: .original, preferredAudioLanguage: "eng", prefetch: prefetch)
        await start(vm)
        #expect(service.requests == [])
        #expect(vm.mediaSourceID == "src-pre")
    }

    /// A prefetch can outlive the address it was asked on (a Wi-Fi change between the detail page and
    /// Play). The launch builds its URLs from the address of that moment, never one kept in the offer.
    @Test func aPrefetchHitOpensTheAddressOfTheMoment() async throws {
        let service = NegotiationRecordingService { _ in Self.answer([Self.directPlaySource("src-1")]) }
        let prefetch = try Self.prefetch(itemID: "ep-1", quality: .original, Self.answer([Self.directPlaySource("src-pre")]))
        service.base = "http://localhost:9"
        let vm = try makeViewModel(service, quality: .original, preferredAudioLanguage: "eng", prefetch: prefetch)
        await start(vm)
        #expect(service.requests == [])
        #expect(!service.builtURLs.isEmpty)
        #expect(service.builtURLs.allSatisfy { $0.hasPrefix("http://localhost:9/Videos/ep-1/") })
    }

    @Test func aPrefetchForAnotherItem() async throws {
        let service = NegotiationRecordingService { _ in Self.answer([Self.directPlaySource("src-1")]) }
        let prefetch = try Self.prefetch(itemID: "ep-2", quality: .original, Self.answer([Self.directPlaySource("src-pre")]))
        let vm = try makeViewModel(service, quality: .original, preferredAudioLanguage: "eng", prefetch: prefetch)
        await start(vm)
        #expect(service.requests == [
            "item=ep-1 user=user cap=200000000 purpose=stream source=nil audio=nil",
        ])
        #expect(vm.mediaSourceID == "src-1")
    }

    private static func prefetch(itemID: String, quality: StreamingQuality, _ json: String) throws -> PrefetchedPlaybackInfo {
        let response = try JSONDecoder().decode(PlaybackInfoResponse.self, from: Data(json.utf8))
        return PrefetchedPlaybackInfo(itemID: itemID, quality: quality,
                                      offer: JellyfinPlaybackRoute.offer(from: response, itemID: itemID))
    }
}

/// Records every VOD offer request and answers it with what the test hands it, mapped the way the
/// Jellyfin service maps PlaybackInfo. Stream URLs
/// point at a closed local port, so a load fails at once instead of playing.
final class NegotiationRecordingService: JellyfinPlaybackServiceProtocol, @unchecked Sendable {
    struct Request {
        let itemID: String
        let userID: String
        let cap: Int?
        let purpose: PlaybackPurpose
        let mediaSourceID: String?
        let audioStreamIndex: Int?
    }

    private let lock = NSLock()
    private var _requests: [String] = []
    private let respond: (Request) -> String

    init(respond: @escaping (Request) -> String) {
        self.respond = respond
    }

    var requests: [String] { lock.withLock { _requests } }
    /// The address URLs are built on. A test moves it to stand in for a route change.
    var base = "http://127.0.0.1:9"
    private var _builtURLs: [String] = []
    /// Every stream URL built, in order.
    var builtURLs: [String] { lock.withLock { _builtURLs } }
    var baseURL: URL? { URL(string: base) }
    var deviceID: String { "device" }

    func offer(_ playback: PlaybackRequest) async throws -> PlaybackOffer {
        let request = Request(itemID: playback.itemID, userID: playback.userID, cap: playback.capabilities?.maxStreamingBitrate,
                              purpose: playback.purpose, mediaSourceID: playback.versionID, audioStreamIndex: playback.audioTrack)
        record(request)
        let response = try JSONDecoder().decode(PlaybackInfoResponse.self, from: Data(respond(request).utf8))
        return JellyfinPlaybackRoute.offer(from: response, itemID: playback.itemID)
    }

    private func record(_ request: Request) {
        let line = "item=\(request.itemID) user=\(request.userID) cap=\(request.cap.map(String.init) ?? "nil") "
            + "purpose=\(request.purpose) source=\(request.mediaSourceID ?? "nil") audio=\(request.audioStreamIndex.map(String.init) ?? "nil")"
        lock.withLock { _requests.append(line) }
    }

    private struct NotUsed: Error {}
    func getLivePlaybackInfo(itemID: String, userID: String, capabilities: PlaybackCapabilities?, purpose: PlaybackPurpose, maxStreamingBitrate: Int, enableDirectPlay: Bool, autoOpenLiveStream: Bool) async throws -> PlaybackInfoResponse {
        throw NotUsed()
    }
    func reportPlaybackStart(_ report: PlaybackStartReport) async throws {}
    func reportPlaybackProgress(_ report: PlaybackProgressReport) async throws {}
    func reportPlaybackStopped(_ report: PlaybackStopReport) async throws {}
    func closeLiveStream(liveStreamID: String) async throws {}
    func stopActiveEncodings(playSessionID: String) async throws {}
    func getSessions() async throws -> [JellyfinSessionInfo] { [] }
    func getSeasons(seriesID: String, userID: String) async throws -> [MediaItem] { [] }
    func getEpisodes(seriesID: String, seasonID: String, userID: String) async throws -> [MediaItem] { [] }
    func getEpisodeSegments(itemID: String) async throws -> SkipSegments { throw NotUsed() }
    func buildStreamURL(itemID: String, mediaSourceID: String, container: String?, isStatic: Bool) -> URL? {
        let url = "\(base)/Videos/\(itemID)/stream.\(container ?? "mp4")?MediaSourceId=\(mediaSourceID)"
        lock.withLock { _builtURLs.append(url) }
        return URL(string: url)
    }
    func audioStreamURL(itemID: String, versionID: String, container: String?) -> URL? { nil }
    func buildSubtitleURL(itemID: String, mediaSourceID: String, streamIndex: Int, format: String) -> URL? { nil }
    func buildChapterImageURL(itemID: String, chapterIndex: Int, imageTag: String, maxWidth: Int) -> URL? { nil }
    func buildTrickplayTileURL(itemID: String, width: Int, tileIndex: Int) -> URL? { nil }
    func searchRemoteSubtitles(itemID: String, language: String) async throws -> [RemoteSubtitleCandidate] { [] }
    func downloadRemoteSubtitle(itemID: String, subtitleID: String) async throws {}
    func deleteSubtitle(itemID: String, index: Int) async throws {}
    func buildTranscodeURL(relativePath: String) -> URL? { URL(string: base + relativePath) }
    func buildLiveStreamFileURL(sourcePath: String) -> URL? { nil }
}
