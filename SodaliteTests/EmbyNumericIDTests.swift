import Foundation
import Testing
@testable import Sodalite

/// Emby 4.10.2 numbers the ids of its name/id pairs. `emby-item-numeric-ids.json` is a movie detail
/// as the local Emby sent it, `"Studios":[{"Name":"Test Studio","Id":22}]`; one such studio failed
/// the whole detail page. Jellyfin's string ids read as before.
@Suite("Emby numeric ids")
struct EmbyNumericIDTests {
    private final class BundleToken {}

    @Test func embyDetailWithNumericStudioIDDecodes() throws {
        let url = try #require(Bundle(for: BundleToken.self).url(forResource: "emby-item-numeric-ids", withExtension: "json"))
        let item = try JSONDecoder().decodeJellyfinItem(from: Data(contentsOf: url))
        #expect(item.name == "Test Movie One")
        #expect(item.studios == [NamedItem(id: "22", name: "Test Studio")])
    }

    @Test func numericPersonAndFacetIDsReadAsStrings() throws {
        let item = try jellyfinItem(#"{"Id":"10","Name":"x","Type":"Movie","People":[{"Id":31,"Name":"Someone","Type":"Actor"}]}"#)
        #expect(item.people?.first?.id == "31")
        let facets = try JSONDecoder().decode(NamedItemsResponse.self, from: Data(#"{"Items":[{"Id":20,"Name":"Drama"}],"TotalRecordCount":1}"#.utf8))
        #expect(facets.items.map(\.neutral) == [NamedItem(id: "20", name: "Drama")])
    }

    @Test func jellyfinStringIDsAreUnchanged() throws {
        let item = try jellyfinItem(#"{"Id":"a","Name":"x","Type":"Movie","Studios":[{"Id":"st-hbo","Name":"HBO"},{"Name":"No Id"}],"People":[{"Id":"p-kit","Name":"Kit"}]}"#)
        #expect(item.studios == [NamedItem(id: "st-hbo", name: "HBO"), NamedItem(id: "", name: "No Id")])
        #expect(item.people?.first?.id == "p-kit")
        // Written back as a string, as a download snapshot stores it.
        let studio = try JSONDecoder().decode(StudioInfo.self, from: Data(#"{"Id":22,"Name":"S"}"#.utf8))
        let encoded = try #require(String(data: try JSONEncoder().encode(studio), encoding: .utf8))
        #expect(encoded.contains(#""Id":"22""#))
    }
}
