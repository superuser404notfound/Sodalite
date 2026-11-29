import Foundation
import Testing
@testable import Sodalite

@MainActor
struct ItemServerOriginTests {
    @Test func itemDecodesServerId() throws {
        let json = #"{"Id":"i1","Name":"Heat","Type":"Movie","ServerId":"srv-a"}"#
        let item = try JSONDecoder().decode(JellyfinItem.self, from: Data(json.utf8))
        #expect(item.serverID == "srv-a")
        #expect(item.originKey == "srv-a|i1")
    }

    @Test func itemWithoutServerIdStillDecodes() throws {
        let json = #"{"Id":"i1","Name":"Heat","Type":"Movie"}"#
        let item = try JSONDecoder().decode(JellyfinItem.self, from: Data(json.utf8))
        #expect(item.serverID == nil)
        #expect(item.originKey == "|i1")
    }

    @Test func serverIdSurvivesTheCacheRoundTrip() throws {
        let json = #"{"Id":"i1","Name":"Heat","Type":"Movie","ServerId":"srv-a"}"#
        let item = try JSONDecoder().decode(JellyfinItem.self, from: Data(json.utf8))
        let again = try JSONDecoder().decode(JellyfinItem.self, from: JSONEncoder().encode(item))
        #expect(again.serverID == "srv-a")
    }

    /// The filter cache stores libraries, and a combined My Media needs each one's server back.
    @Test func libraryKeepsServerIdThroughTheCache() throws {
        let library = MediaLibrary(id: "lib1", name: "Movies", collectionType: "movies", serverID: "srv-b")
        let again = try JSONDecoder().decode(MediaLibrary.self, from: JSONEncoder().encode(library))
        #expect(again.serverID == "srv-b")
        #expect(again == library)
    }
}
