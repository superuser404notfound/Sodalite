import Foundation
import Testing
@testable import Sodalite

@Suite("GenreFilter")
struct GenreFilterTests {
    private func genres(_ names: [String]) -> [NamedItem] {
        names.enumerated().map { NamedItem(id: "g\($0.offset)", name: $0.element) }
    }

    /// The Discord report: a German Emby library showed Horror but not Komödie.
    @Test func germanLibraryKeepsTranslatedGenres() {
        let names = ["Abenteuer", "Action", "Dokumentarfilm", "Drama", "Familie", "Historie", "Horror", "Komödie",
                     "Kriegsfilm", "Krimi", "Liebesfilm", "Musik", "Science Fiction", "TV-Film", "Kids"]
        let tiles = GenreFilter.homeTiles(genres(names)).map(\.name)
        #expect(tiles == ["Abenteuer", "Action", "Dokumentarfilm", "Drama", "Familie", "Historie", "Horror", "Komödie",
                          "Kriegsfilm", "Krimi", "Liebesfilm", "Musik", "Science Fiction"])
    }

    @Test func englishLibraryUnchanged() {
        let tiles = GenreFilter.homeTiles(genres(["Comedy", "TV Movie", "Horror", "Reality", "Science Fiction"]))
        #expect(tiles.map(\.name) == ["Comedy", "Horror", "Science Fiction"])
    }

    @Test func matchingIgnoresCaseAccentsAndSpace() {
        #expect(GenreFilter.canonical("KOMÖDIE") == "Comedy")
        #expect(GenreFilter.canonical("Komodie") == "Comedy")
        #expect(GenreFilter.canonical(" comédie ") == "Comedy")
        #expect(GenreFilter.canonical("Acţiune") == "Action")
        #expect(GenreFilter.canonical("Acțiune") == "Action")
        #expect(GenreFilter.canonical("Kids") == nil)
    }

    @Test func unknownLanguageKeepsEveryGenre() {
        let names = ["แอ็คชั่น", "ตลก", "สยองขวัญ"]
        #expect(GenreFilter.homeTiles(genres(names)).map(\.name) == names)
    }

    @Test func mixedMetadataKeepsOneTilePerGenre() {
        let tiles = GenreFilter.homeTiles(genres(["Krimi", "Comedy", "Crime", "Komödie", "Horror"]))
        #expect(tiles.map(\.name) == ["Krimi", "Comedy", "Horror"])
    }

    /// The commit comment on 507a44e: a library's own genre such as "Weihnachten" needs a way onto the row.
    @Test func allKeepsTheLibrarysOwnGenres() {
        let tiles = GenreFilter.homeTiles(genres(["Komödie", "Weihnachten", "Comedy", "TV-Film", "Krimi"]), scope: .all)
        #expect(tiles.map(\.name) == ["Komödie", "Weihnachten", "TV-Film", "Krimi"])
    }

    @Test func allStopsAtTheTileCapButKeepsEveryMainGenre() {
        let custom = (1...60).map { "Tag \($0)" }
        let tiles = GenreFilter.homeTiles(genres(custom + ["Comedy", "Western"]), scope: .all).map(\.name)
        #expect(tiles.count == GenreFilter.maxTiles)
        #expect(tiles.contains("Comedy") && tiles.contains("Western"))
        #expect(tiles.first == "Tag 1")
    }

    @Test func turkishWestern() {
        #expect(GenreFilter.canonical("Vahşi Batı") == "Western")
    }

    @Test func twoServersInDifferentLanguagesShareATile() {
        #expect(GenreFilter.identity("Komödie") == GenreFilter.identity("Comedy"))
        #expect(GenreFilter.identity("Kids") != GenreFilter.identity("Comedy"))
    }

    /// One spelling standing for two genres would silently move a tile.
    @Test func noNameBelongsToTwoGenres() {
        var owner: [String: String] = [:]
        var clashes: [String] = []
        for entry in GenreFilter.aliases {
            for name in entry.names {
                let key = GenreFilter.key(name)
                if let other = owner[key], other != entry.canonical { clashes.append("\(name): \(other) / \(entry.canonical)") }
                owner[key] = entry.canonical
            }
        }
        #expect(clashes.isEmpty, "\(clashes)")
        #expect(GenreFilter.aliases.count == 18)
    }
}
