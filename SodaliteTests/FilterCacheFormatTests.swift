import Foundation
import Testing
@testable import Sodalite

/// Home items are cached in the app's own item shape. Files written in an older one must disappear
/// instead of half-decoding into rows with missing artwork or progress.
struct FilterCacheFormatTests {
    private static let identity = CacheIdentity(serverID: "serverA", userID: "user1")

    /// What v2 and v3 wrote for one Home tile: the Jellyfin item shape.
    private static let jellyfinShapedEntry = #"""
    {"items":[{"Id":"m","Name":"M","Type":"Movie","RunTimeTicks":36000000000,"ImageTags":{"Primary":"p"}}]}
    """#

    @Test func oldFilterCacheFilesAreDiscarded() throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("FilterCacheFormat-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = FilterCache(directory: directory)
        cache.setHomeFilterItems([MediaItemFixture.item(id: "fresh")], filterKey: "fresh", identity: Self.identity)

        for old in ["v2.homeItems.serverA.user1.k.json", "v3.homeItems.serverA.user1.k.json"] {
            try Data(Self.jellyfinShapedEntry.utf8).write(to: directory.appendingPathComponent(old))
        }
        cache.migrateAndTrim(keeping: nil)

        let left = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
        #expect(left == ["v5.homeItems.serverA.user1.fresh.json"])
        #expect(cache.homeFilterItems(filterKey: "k", identity: Self.identity) == nil)
        #expect(cache.homeFilterItems(filterKey: "fresh", identity: Self.identity)?.map(\.id) == ["fresh"])
    }

    /// Version 4 held the item's tracks, versions and chapters in Jellyfin's shapes.
    @Test func oldFilterCacheFormatIsDiscarded() throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("FilterCacheFormat-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = FilterCache(directory: directory)
        cache.setHomeFilterItems([MediaItemFixture.item(id: "fresh")], filterKey: "fresh", identity: Self.identity)
        let v4 = #"{"items":[{"id":"m","name":"M","kind":"movie","mediaStreams":[{"Index":0,"Type":"Video"}]}]}"#
        try Data(v4.utf8).write(to: directory.appendingPathComponent("v4.homeItems.serverA.user1.k.json"))

        cache.migrateAndTrim(keeping: nil)

        let left = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
        #expect(left == ["v5.homeItems.serverA.user1.fresh.json"])
        #expect(cache.homeFilterItems(filterKey: "k", identity: Self.identity) == nil)
    }

    /// An old-shaped body under the current name reads as a miss, never as items with gaps.
    @Test func anOldShapeUnderTheCurrentNameIsAMiss() throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("FilterCacheFormat-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = FilterCache(directory: directory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(Self.jellyfinShapedEntry.utf8)
            .write(to: directory.appendingPathComponent("v5.homeItems.serverA.user1.k.json"))

        #expect(cache.homeFilterItems(filterKey: "k", identity: Self.identity) == nil)
    }
}
