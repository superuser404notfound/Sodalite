import Foundation
import Testing
@testable import Sodalite

/// A Jellyfin download's `manifest.json` as the build before Silo downloads wrote it. The managed
/// download fields (`serverDownload`, the `preparing` state) must never show up in it.
@MainActor
struct DownloadManifestCompatTests {
    /// Captured from the encoder at 6c447220, before the Silo download fields existed. Sorted keys,
    /// because the store's plain encoder writes them in no fixed order; the keys and values are the pin.
    nonisolated static let jellyfinManifest = #"{"audioStreamIndex":1,"createdAt":721692800,"expectedBytes":1000,"itemID":"a","mediaFileName":"media.mp4","mediaSourceID":"src","playSessionID":"ps","progress":{"lastPlayed":721692900,"played":false,"positionTicks":600000000},"quality":"mbps10","receivedBytes":10,"route":"transcode","runtimeTicks":36000000000,"seasonID":"se","seriesID":"s","state":"queued","subtitleFiles":{"3":"sub-3.srt"},"transcodeURL":"\/videos\/a\/master.mp4?x=1","versionID":"v"}"#

    static func jellyfinSample() -> DownloadManifest {
        var manifest = DownloadManifest(itemID: "a", seriesID: "s", seasonID: "se", quality: .mbps10, route: .transcode,
                                        mediaSourceID: "src", audioStreamIndex: 1, playSessionID: "ps",
                                        state: .queued, createdAt: Date(timeIntervalSince1970: 1_700_000_000))
        manifest.transcodeURL = "/videos/a/master.mp4?x=1"
        manifest.versionID = "v"
        manifest.mediaFileName = "media.mp4"
        manifest.subtitleFiles = [3: "sub-3.srt"]
        manifest.expectedBytes = 1000
        manifest.runtime = .seconds(3600)
        manifest.receivedBytes = 10
        manifest.progress.position = .seconds(60)
        manifest.progress.lastPlayed = Date(timeIntervalSince1970: 1_700_000_100)
        return manifest
    }

    @Test func jellyfinManifestBytesUnchanged() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let text = String(decoding: try encoder.encode(Self.jellyfinSample()), as: UTF8.self)
        #expect(text == Self.jellyfinManifest)
    }

    @Test func jellyfinManifestStillDecodes() throws {
        let decoded = try JSONDecoder().decode(DownloadManifest.self, from: Data(Self.jellyfinManifest.utf8))
        #expect(decoded == Self.jellyfinSample())
        #expect(decoded.serverDownload == nil)
    }

    @Test func managedManifestRoundTrips() throws {
        var manifest = DownloadManifest(itemID: "m", seriesID: nil, seasonID: nil, quality: .original, route: .original,
                                        mediaSourceID: "1", audioStreamIndex: nil, playSessionID: nil,
                                        state: .preparing, createdAt: Date(timeIntervalSince1970: 1_700_000_000))
        manifest.serverDownload = ServerDownloadRef(id: "154270065473146916", revision: 2,
                                                    preparingSince: Date(timeIntervalSince1970: 1_700_000_000))
        let data = try JSONEncoder().encode(manifest)
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains(#""state":"preparing""#))
        #expect(try JSONDecoder().decode(DownloadManifest.self, from: data) == manifest)
    }

    /// A state a later build adds must not cost this build the download.
    @Test func unknownStateReadsAsFailed() throws {
        let text = Self.jellyfinManifest.replacingOccurrences(of: #""state":"queued""#, with: #""state":"verifying""#)
        let decoded = try JSONDecoder().decode(DownloadManifest.self, from: Data(text.utf8))
        #expect(decoded.state == .failed)
    }

    @Test func serverDownloadNeedsOnlyItsID() throws {
        let text = Self.jellyfinManifest.replacingOccurrences(
            of: #""state":"queued""#, with: #""state":"queued","serverDownload":{"id":"d1","revision":"x","later":true}"#)
        let decoded = try JSONDecoder().decode(DownloadManifest.self, from: Data(text.utf8))
        #expect(decoded.serverDownload == ServerDownloadRef(id: "d1", revision: 1))
    }
}
