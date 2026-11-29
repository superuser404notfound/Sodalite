import Foundation
import Testing
@testable import Sodalite

@MainActor
struct CombinedGridTests {
    final class GridLibrary: JellyfinLibraryServiceProtocol, @unchecked Sendable {
        var all: [MediaItem] = []
        var queries: [MediaQuery] = []
        func getItems(userID: String, query: MediaQuery) async throws -> Page<MediaItem> {
            queries.append(query)
            let start = query.page.offsetStart ?? 0
            return Page<MediaItem>(items: Array(all.dropFirst(start).prefix(query.page.limit ?? all.count)), total: all.count)
        }
        func getLibraries(userID: String) async throws -> [MediaLibrary] { [] }
        func getResumeItems(userID: String, mediaType: String, limit: Int) async throws -> Page<MediaItem> { .init(items: [], total: 0) }
        func getNextUp(userID: String, seriesID: String?, limit: Int, rewatching: Bool) async throws -> Page<MediaItem> { .init(items: [], total: 0) }
        func getLatestMedia(userID: String, parentID: String?, includeItemTypes: [ItemType]?, limit: Int) async throws -> [MediaItem] { [] }
        func getGenres(userID: String) async throws -> [NamedItem] { [] }
    }

    @Test func pagerSourcesCarryTheGridQueryToEachServerWithItsUser() async throws {
        let a = GridLibrary(); let b = GridLibrary()
        b.all = [try JSONDecoder().decodeJellyfinItem(from: Data(#"{"Id":"b1","Name":"x","Type":"Movie"}"#.utf8))]
        let sources = [HomeSource(serverID: "a", serverName: "A", userID: "u-a", libraryService: a, isActive: true),
                       HomeSource(serverID: "b", serverName: "B", userID: "u-b", libraryService: b, isActive: false)]
        let query = MediaQuery(kinds: [.movie], sort: [.title], direction: .ascending, page: .first(50),
                               genres: ["Drama"], fields: .row)
        let pagerSources = MergedPager.sources(from: sources, query: query)
        let page = await MergedPager(sources: pagerSources, sort: .default, pageSize: 50).nextPage()
        #expect(page.map(\.serverID) == ["b"])
        #expect(b.queries.first?.genres == ["Drama"])
        #expect(b.queries.first?.page.offsetStart == 0)
    }
}
