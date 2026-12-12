import Foundation
import Testing
@testable import Sodalite

/// Emby 4.10.2 lists a "Mixed content" library under /Users/{id}/Views as a `CollectionFolder` with
/// no `CollectionType` (measured, `{"Name":"Mixed","Id":"25","Type":"CollectionFolder"}`). It read as
/// unknown and My Media left it out.
@Suite("Emby mixed content library")
struct EmbyMixedLibraryTests {
    private func view(_ json: String) throws -> MediaLibrary {
        let response = try JSONDecoder().decode(JellyfinItemsResponseDTO.self, from: Data(json.utf8))
        return MediaLibrary(view: try #require(response.items.first))
    }

    @Test func aFolderWithoutTypeIsMixed() throws {
        let library = try view(#"{"Items":[{"Name":"Mixed","Id":"25","Type":"CollectionFolder"}],"TotalRecordCount":1}"#)
        #expect(library.type == .mixed)
        #expect(library.collectionType == "mixed")
        #expect(MyMediaLibraries.browsable([library]).map(\.id) == ["25"])
    }

    @Test func typedFoldersKeepTheirType() throws {
        let library = try view(#"{"Items":[{"Name":"Movies","Id":"3","Type":"CollectionFolder","CollectionType":"movies"}],"TotalRecordCount":1}"#)
        #expect(library.type == .movies)
        #expect(library.collectionType == "movies")
    }

    /// Only a library folder is guessed as mixed; any other view without a type stays unknown.
    @Test func otherViewsWithoutTypeStayUnknown() throws {
        let library = try view(#"{"Items":[{"Name":"Other","Id":"9","Type":"UserView"}],"TotalRecordCount":1}"#)
        #expect(library.type == .unknown)
        #expect(library.collectionType == nil)
    }
}
