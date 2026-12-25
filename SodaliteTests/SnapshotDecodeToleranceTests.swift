import Foundation
import Testing
@testable import Sodalite

/// A version 2 snapshot stores Domain values raw, so a later build (a TestFlight next to the App
/// Store build, or any downgrade) can write a value this build has no case for. Each one has to
/// read as a safe default; one failed value used to take the whole download out of the list.
@Suite("Snapshot decode tolerance")
@MainActor
struct SnapshotDecodeToleranceTests {
    private final class BundleToken {}

    /// The v1 fixture's episode with every value that can carry an unknown case filled in.
    private func baseItem() throws -> MediaItem {
        let url = try #require(Bundle(for: BundleToken.self).url(forResource: "download-snapshot-v1", withExtension: "json"))
        let episode = try JSONDecoder().decode(DownloadSnapshot.self, from: Data(contentsOf: url)).item
        var artwork = episode.artwork
        artwork.backdrops = [.item(id: "ep-0803", slot: .backdrop, index: nil, tag: "b0"),
                             .item(id: "ep-0803", slot: .backdrop, index: 1, tag: "b1")]
        artwork.placeholders = [.primary: ArtworkPlaceholder(kind: .blurHash, hash: "LEHV"),
                                .backdrop: ArtworkPlaceholder(kind: .thumbHash, hash: "TH")]
        return MediaItem(
            id: episode.id, name: episode.name, kind: episode.kind, runtime: episode.runtime,
            seriesStatus: .ended, artwork: artwork, reportsImages: true, userState: episode.userState,
            people: episode.people, studios: [NamedItem(id: "st-hbo", name: "HBO"), NamedItem(id: "st-sky", name: "Sky")],
            libraryType: .tvshows, isVirtual: true, isAudioPlaylist: false, externalIDs: episode.externalIDs)
    }

    private func json(_ item: MediaItem) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(item)) as? [String: Any])
    }

    /// The item as this build reads it back from a v2 snapshot holding `object`.
    private func readBack(_ object: [String: Any]) throws -> MediaItem {
        let source = try JSONSerialization.jsonObject(with: Data(#"{"Id":"ms-0803"}"#.utf8))
        let snapshot: [String: Any] = ["version": 2, "item": object, "source": source]
        return try JSONDecoder().decode(DownloadSnapshot.self, from: JSONSerialization.data(withJSONObject: snapshot)).item
    }

    private func artwork(_ object: inout [String: Any], _ edit: (inout [String: Any]) -> Void) {
        var art = object["artwork"] as! [String: Any]
        edit(&art)
        object["artwork"] = art
    }

    @Test func unknownMediaKindDecodesAsUnknown() throws {
        #expect(try JSONDecoder().decode(MediaKind.self, from: Data(#""hologram""#.utf8)) == .unknown)
        #expect(try JSONDecoder().decode(MediaKind.self, from: Data(#""episode""#.utf8)) == .episode)
    }

    @Test func unknownLibraryTypeDecodesAsUnknownAndKeepsItsShape() throws {
        #expect(try JSONDecoder().decode(LibraryType.self, from: Data(#"{"podcasts":{}}"#.utf8)) == .unknown)
        #expect(try JSONDecoder().decode(LibraryType.self, from: Data(#"{"tvshows":{}}"#.utf8)) == .tvshows)
        // The shape the synthesized coding wrote, which FilterCache v4 and v1-mapped items hold.
        #expect(String(decoding: try JSONEncoder().encode(LibraryType.movies), as: UTF8.self) == #"{"movies":{}}"#)
        for type in [LibraryType.movies, .tvshows, .music, .books, .homevideos, .boxsets, .playlists, .mixed, .unknown] {
            #expect(try JSONDecoder().decode(LibraryType.self, from: JSONEncoder().encode(type)) == type)
        }
    }

    @Test func theBaseItemRoundTrips() throws {
        let item = try baseItem()
        #expect(try readBack(json(item)) == item)
    }

    @Test func anUnknownKindReadsAsUnknown() throws {
        var object = try json(baseItem())
        object["kind"] = "hologram"
        let item = try readBack(object)
        #expect(item.kind == .unknown)
        #expect(item.name == "The Long Night")
    }

    @Test func anUnknownLibraryTypeReadsAsUnknown() throws {
        var object = try json(baseItem())
        object["libraryType"] = ["podcasts": [String: Any]()]
        #expect(try readBack(object).libraryType == .unknown)
    }

    @Test func anUnknownSeriesStatusReadsAsNone() throws {
        var object = try json(baseItem())
        object["seriesStatus"] = ["airing": [String: Any]()]
        #expect(try readBack(object).seriesStatus == nil)
    }

    @Test func anUnknownArtworkReferenceIsLeftOut() throws {
        let base = try baseItem()
        var object = try json(base)
        artwork(&object) { art in
            art["primary"] = ["remote": ["x": 1]]
            var backdrops = art["backdrops"] as! [Any]
            backdrops[0] = ["item": ["id": "ep-0803", "slot": "poster", "tag": "b0"]]
            art["backdrops"] = backdrops
        }
        let item = try readBack(object)
        #expect(item.artwork.primary == nil)
        #expect(item.artwork.backdrops == [base.artwork.backdrops[1]])
        #expect(item.artwork.parentBackdrops == base.artwork.parentBackdrops)
        #expect(item.artwork.placeholders == base.artwork.placeholders)
    }

    @Test func anUnknownPlaceholderKindIsLeftOut() throws {
        var object = try json(baseItem())
        artwork(&object) { art in
            // [ArtworkSlot: ArtworkPlaceholder] is stored as a flat key, value list.
            art["placeholders"] = ["primary", ["kind": "webp", "hash": "x"], "backdrop", ["kind": "thumbHash", "hash": "TH"],
                                   "poster", ["kind": "blurHash", "hash": "y"]]
        }
        #expect(try readBack(object).artwork.placeholders == [.backdrop: ArtworkPlaceholder(kind: .thumbHash, hash: "TH")])
    }

    @Test func aUserStateWithAMissingFieldKeepsTheRest() throws {
        let base = try baseItem()
        var object = try json(base)
        var state = object["userState"] as! [String: Any]
        state.removeValue(forKey: "played")
        state.removeValue(forKey: "playCount")
        state["watchParty"] = true
        object["userState"] = state
        let read = try #require(try readBack(object).userState)
        #expect(read.played == false)
        #expect(read.playCount == 0)
        #expect(read.position == base.userState?.position)
        #expect(read.lastPlayed == base.userState?.lastPlayed)
    }

    @Test func externalIDsWithoutOthersKeepTheIDs() throws {
        let base = try baseItem()
        var object = try json(base)
        var ids = object["externalIDs"] as! [String: Any]
        ids.removeValue(forKey: "others")
        object["externalIDs"] = ids
        let read = try readBack(object).externalIDs
        #expect(read.tmdb == base.externalIDs.tmdb)
        #expect(read.imdb == base.externalIDs.imdb)
        #expect(read.others.isEmpty)
    }

    @Test func aPersonWithAnUnknownPortraitKeepsTheName() throws {
        var object = try json(baseItem())
        var people = object["people"] as! [[String: Any]]
        people[0]["artwork"] = ["hologram": ["id": "p"]]
        object["people"] = people
        let person = try #require(try readBack(object).people?.first)
        #expect(person.name == "Kit Harington")
        #expect(person.artwork == nil)
    }

    @Test func aBrokenStudioIsLeftOutOfTheList() throws {
        var object = try json(baseItem())
        object["studios"] = [["id": "st-hbo"], ["id": "st-sky", "name": "Sky"]]
        #expect(try readBack(object).studios == [NamedItem(id: "st-sky", name: "Sky")])
    }

    /// A field name the decode reads from `userInfo`, so the test finds its own line in the shared log.
    private struct LossyHolder: Decodable {
        struct Key: CodingKey {
            let stringValue: String
            init(stringValue: String) { self.stringValue = stringValue }
            var intValue: Int? { nil }
            init?(intValue: Int) { nil }
        }
        static let field = CodingUserInfoKey(rawValue: "field")!
        let values: [NamedItem]?

        init(from decoder: Decoder) throws {
            let key = Key(stringValue: decoder.userInfo[Self.field] as! String)
            values = try decoder.container(keyedBy: Key.self).lossyList(NamedItem.self, forKey: key)
        }
    }

    @Test func aDroppedElementIsLoggedByFieldAndCountOnly() async throws {
        // Half a UUID here and below, a whole one would leave the `LogTap` funnel as an alias.
        let field = "studios-\(UUID().uuidString.prefix(18))"
        let decoder = JSONDecoder()
        decoder.userInfo[LossyHolder.field] = field
        let json = #"{"\#(field)":[{"id":"st-1"},{"id":"st-2","name":"Sky"},{"name":7}]}"#
        let held = try decoder.decode(LossyHolder.self, from: Data(json.utf8))
        #expect(held.values == [NamedItem(id: "st-2", name: "Sky")])

        var line: String?
        for _ in 0 ..< 50 where line == nil {
            try await Task.sleep(for: .milliseconds(20))
            line = LogTap.shared.lines.first { $0.contains(field) }
        }
        let logged = try #require(line, "the dropped elements were not logged")
        #expect(logged.hasSuffix("[decode] stored \(field) dropped 2 of 3 elements that failed to decode"))
        #expect(!logged.contains("st-1"))
    }

    private struct GapHolder: Decodable {
        let values: [NamedItem?]?

        init(from decoder: Decoder) throws {
            let key = LossyHolder.Key(stringValue: decoder.userInfo[LossyHolder.field] as! String)
            values = try decoder.container(keyedBy: LossyHolder.Key.self).lossyListKeepingGaps(NamedItem.self, forKey: key)
        }
    }

    @Test func keepingGapsLogsDrops() async throws {
        let field = "gaps-\(UUID().uuidString.prefix(18))"
        let decoder = JSONDecoder()
        decoder.userInfo[LossyHolder.field] = field
        let json = #"{"\#(field)":[{"id":"st-1"},{"id":"st-2","name":"Sky"}]}"#
        let held = try decoder.decode(GapHolder.self, from: Data(json.utf8))
        #expect(held.values == [nil, NamedItem(id: "st-2", name: "Sky")])

        var line: String?
        for _ in 0 ..< 50 where line == nil {
            try await Task.sleep(for: .milliseconds(20))
            line = LogTap.shared.lines.first { $0.contains(field) }
        }
        let logged = try #require(line, "the dropped element was not logged")
        #expect(logged.hasSuffix("[decode] stored \(field) dropped 1 of 2 elements that failed to decode"))
    }

    /// The placeholder list is read twice and every element fails one of the reads, which is no drop.
    /// Two markers bracket the decode. Lines reach the buffer in the order they were noted, so once
    /// the second one is in, any line the decode wrote sits between them. The suite runs on the main
    /// actor and nothing awaits between the markers, so the test above that does drop placeholders
    /// cannot land inside the window.
    @Test func artworkPlaceholdersLogNoDrops() async throws {
        let marker = "placeholders-probe-\(UUID().uuidString.prefix(18))"
        let set = ArtworkSet(placeholders: [.primary: ArtworkPlaceholder(kind: .blurHash, hash: "h")])
        LogTap.shared.note("\(marker) begin")
        let back = try JSONDecoder().decode(ArtworkSet.self, from: JSONEncoder().encode(set))
        LogTap.shared.note("\(marker) end")
        #expect(back == set)

        var window: ArraySlice<String>?
        for _ in 0 ..< 50 where window == nil {
            try await Task.sleep(for: .milliseconds(20))
            let lines = LogTap.shared.lines
            if let begin = lines.firstIndex(where: { $0.hasSuffix("\(marker) begin") }),
               let end = lines.firstIndex(where: { $0.hasSuffix("\(marker) end") }) {
                window = lines[begin ... end]
            }
        }
        let between = try #require(window, "the markers were not logged")
        #expect(!between.contains { $0.contains("stored placeholders") })
    }

    /// One rendition this build cannot read drops only itself, not the version's other sizes or
    /// another version's trickplay.
    @Test func anUnreadableTrickplayRenditionDropsOnlyItself() throws {
        var object = try json(baseItem())
        let kept = TrickplayRendition(width: 320, height: 180, tileWidth: 10, tileHeight: 10, thumbnailCount: 40,
                                      interval: .seconds(10), bandwidth: nil)
        var good = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(kept)) as? [String: Any])
        good["bandwidth"] = "fast"
        var bad = good
        bad.removeValue(forKey: "tileWidth")
        object["trickplay"] = ["ms-a": [bad, good], "ms-b": [good]]
        let item = try JSONDecoder().decode(MediaItem.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(item.trickplay == ["ms-a": [kept], "ms-b": [kept]])
    }

    @Test func aCleanListLogsNothing() {
        #expect(LossyDecodeReport.line(dropped: 0, of: 3, field: "studios") == nil)
        #expect(LossyDecodeReport.line(dropped: 1, of: 3, field: "people")
            == "[decode] stored people dropped 1 of 3 elements that failed to decode")
    }

    /// A later build can drop a field this one requires, or add one it has never heard of.
    @Test func missingAndExtraKeysDoNotFailTheItem() throws {
        let base = try baseItem()
        var object = try json(base)
        for key in ["reportsImages", "isVirtual", "isAudioPlaylist", "artwork", "externalIDs", "runtime", "seriesStatus"] {
            object.removeValue(forKey: key)
        }
        object["futureField"] = ["anything": [1, 2, 3]]
        let item = try readBack(object)
        #expect(item.id == base.id)
        #expect(item.kind == .episode)
        #expect(item.reportsImages == false)
        #expect(item.isVirtual == false)
        #expect(item.artwork == ArtworkSet())
        #expect(item.externalIDs == .none)
        #expect(item.runtime == nil)
        #expect(item.seriesStatus == nil)
        #expect(item.userState == base.userState)
    }

    /// A download whose files cannot be read still says so in the diagnostic log, by item id and
    /// error type, so a vanished download can be traced.
    @Test func anUnreadableSnapshotIsLogged() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SnapshotTolerance-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = DownloadPaths(root: root)
        let itemID = "broken-\(UUID().uuidString.prefix(18))"
        let dir = paths.itemDirectory(serverID: "srv", userID: "usr", itemID: itemID)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(#"{"version":2,"item":{"name":"x"}}"#.utf8).write(to: dir.appendingPathComponent(DownloadPaths.snapshotName))
        let manifest = DownloadManifest(itemID: itemID, seriesID: nil, seasonID: nil, quality: .original, route: .original,
                                        mediaSourceID: "s", audioStreamIndex: nil, playSessionID: nil, state: .complete,
                                        createdAt: Date(timeIntervalSinceReferenceDate: 0))
        try JSONEncoder().encode(manifest).write(to: dir.appendingPathComponent(DownloadPaths.manifestName))

        let store = DownloadStore(paths: paths)
        store.activate(ProfileKey(serverID: "srv", userID: "usr"))
        #expect(store.item(itemID) == nil)

        var line: String?
        for _ in 0 ..< 50 where line == nil {
            try await Task.sleep(for: .milliseconds(20))
            line = LogTap.shared.lines.first { $0.contains(itemID) }
        }
        let logged = try #require(line, "nothing was logged for the unreadable snapshot")
        #expect(logged.contains("[downloads]"))
        #expect(logged.contains("snapshot"))
        #expect(logged.contains("keyNotFound"))
        #expect(!logged.contains(root.path))
    }
}
