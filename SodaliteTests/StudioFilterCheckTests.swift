import Foundation
import Testing
@testable import Sodalite

@Suite("StudioFilterCheck")
struct StudioFilterCheckTests {
    private func item(_ id: String, studios: [String]?) throws -> JellyfinItemDTO {
        var json: [String: Any] = ["Id": id, "Name": id, "Type": "Movie"]
        if let studios { json["Studios"] = studios.map { ["Name": $0, "Id": UUID().uuidString] } }
        return try JSONDecoder().decode(JellyfinItemDTO.self, from: JSONSerialization.data(withJSONObject: json))
    }

    @Test func fieldsAddStudiosOnce() {
        func wire(_ fields: ItemFields) -> String { JellyfinFieldEncoding.fieldsParameter(StudioFilterCheck.fields(fields)) }
        #expect(wire(.minimal) == "Studios")
        #expect(wire(.row) == "ImageTags,BackdropImageTags,ParentBackdropImageTags,SeriesPrimaryImageTag,Width,Height,DateCreated,SortName,ProviderIds,PrimaryImageAspectRatio,Studios")
        #expect(wire(.row.adding(.studios)) == "ImageTags,BackdropImageTags,ParentBackdropImageTags,SeriesPrimaryImageTag,Width,Height,DateCreated,SortName,ProviderIds,PrimaryImageAspectRatio,Studios")
        #expect(wire(.detail) == "Overview,Genres,People,Studios,MediaStreams,MediaSources,CommunityRating,CriticRating,OfficialRating,ImageTags,BackdropImageTags,ParentBackdropImageTags,SeriesPrimaryImageTag,ProviderIds,Chapters,LocalTrailerCount,SpecialFeatureCount,RemoteTrailers,Trickplay,PrimaryImageAspectRatio")
    }

    @Test func matchingAnswerIsLeftAlone() throws {
        let response = JellyfinItemsResponseDTO(
            items: [try item("a", studios: ["Netflix"]), try item("b", studios: ["HBO", "netflix"])],
            totalRecordCount: 412
        )
        let result = StudioFilterCheck.filter(response, studioNames: ["Netflix"])
        #expect(result.dropped == 0)
        #expect(result.response.items.map(\.id) == ["a", "b"])
        #expect(result.response.totalRecordCount == 412)
    }

    /// AIOMetadata: the filter is ignored and every item carries an empty studio list.
    @Test func ignoredFilterIsDropped() throws {
        let response = JellyfinItemsResponseDTO(
            items: [try item("a", studios: []), try item("b", studios: nil), try item("c", studios: ["Netflix"])],
            totalRecordCount: 9000
        )
        let result = StudioFilterCheck.filter(response, studioNames: ["Netflix", "Netflix Studios"])
        #expect(result.dropped == 2)
        #expect(result.response.items.map(\.id) == ["c"])
        #expect(result.response.totalRecordCount == 1)
    }
}
