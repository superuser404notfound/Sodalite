import Testing
import Foundation
@testable import Sodalite

/// Every movie and show library has a "Latest in X" row of its own, also the only one of its type,
/// so a catalog library gets a shelf with Show All behind it (Discord, 2026-12-06). A collection
/// library gets one only where there are several: a single one is exactly the aggregated
/// Collections row. A collection row that loses that reason hands its enabled state back to
/// Collections rather than taking a shelf away.
@MainActor
struct PerLibraryRowRedundancyTests {
    private func library(_ id: String, _ name: String, _ type: String) -> MediaLibrary {
        MediaLibrary(id: id, name: name, collectionType: type)
    }

    private func perLibraryRow(_ id: String, _ type: String, isEnabled: Bool) -> HomeRowConfig {
        HomeRowConfig(
            type: .libraryLatest,
            isEnabled: isEnabled,
            sortOrder: 99,
            libraryID: id,
            libraryName: id,
            collectionType: type
        )
    }

    private func rows(_ configs: [HomeRowConfig], _ type: HomeRowType) -> [HomeRowConfig] {
        configs.filter { $0.type == type }
    }

    @Test func aSingleMovieOrShowLibraryGetsARowOfItsOwn() {
        let libraries = [library("m1", "Filme", "movies"), library("t1", "Serien", "tvshows")]
        let config = HomeRowConfig.reconciled(stored: HomeRowConfig.defaultConfig(), libraries: libraries)
        #expect(rows(config, .libraryLatest).map(\.libraryID) == ["m1", "t1"])
        // Offered, not switched on: a saved layout does not move.
        #expect(rows(config, .libraryLatest).allSatisfy { !$0.isEnabled })
        #expect(rows(config, .latestMovies).first?.isEnabled == true)
    }

    @Test func aSingleCollectionLibraryGetsNoRowOfItsOwn() {
        let config = HomeRowConfig.reconciled(
            stored: HomeRowConfig.defaultConfig(), libraries: [library("c1", "Sammlungen", "boxsets")]
        )
        #expect(rows(config, .libraryLatest).isEmpty)
    }

    /// A single movie row the user has on keeps its state.
    @Test func anEnabledSingleMovieRowStays() {
        var stored = HomeRowConfig.defaultConfig()
        stored[stored.firstIndex { $0.type == .latestMovies }!].isEnabled = false
        stored.append(perLibraryRow("m1", "movies", isEnabled: true))

        let config = HomeRowConfig.reconciled(stored: stored, libraries: [library("m1", "Filme", "movies")])

        #expect(rows(config, .libraryLatest).map(\.isEnabled) == [true])
        #expect(rows(config, .latestMovies).first?.isEnabled == false)
    }

    /// The user switched this row on and may have switched Collections off in its favour. Dropping
    /// the row silently would leave them with no collection shelf at all.
    @Test func anEnabledCollectionRowThatBecomesRedundantTurnsCollectionsOn() {
        var stored = HomeRowConfig.defaultConfig()
        stored[stored.firstIndex { $0.type == .collections }!].isEnabled = false
        stored.append(perLibraryRow("c1", "boxsets", isEnabled: true))

        let config = HomeRowConfig.reconciled(stored: stored, libraries: [library("c1", "Sammlungen", "boxsets")])

        #expect(rows(config, .libraryLatest).isEmpty)
        #expect(rows(config, .collections).first?.isEnabled == true)
    }

    @Test func aRedundantCollectionRowTheUserNeverEnabledLeavesCollectionsAlone() {
        var stored = HomeRowConfig.defaultConfig()
        stored[stored.firstIndex { $0.type == .collections }!].isEnabled = false
        stored.append(perLibraryRow("c1", "boxsets", isEnabled: false))

        let config = HomeRowConfig.reconciled(stored: stored, libraries: [library("c1", "Sammlungen", "boxsets")])

        #expect(rows(config, .libraryLatest).isEmpty)
        #expect(rows(config, .collections).first?.isEnabled == false)
    }

    /// Two libraries justified both rows; once one library is gone the survivor is redundant too.
    @Test func losingTheSecondCollectionLibraryRetiresTheSurvivingRow() {
        var stored = HomeRowConfig.defaultConfig()
        stored[stored.firstIndex { $0.type == .collections }!].isEnabled = false
        stored.append(perLibraryRow("c1", "boxsets", isEnabled: true))
        stored.append(perLibraryRow("c2", "boxsets", isEnabled: false))

        let config = HomeRowConfig.reconciled(stored: stored, libraries: [library("c1", "A", "boxsets")])

        #expect(rows(config, .libraryLatest).isEmpty)
        #expect(rows(config, .collections).first?.isEnabled == true)
    }

    /// Reconciliation runs on every load, so handing the state over must not repeat: a second pass
    /// finds nothing left to retire and must change nothing.
    @Test func retiringARowIsIdempotent() {
        var stored = HomeRowConfig.defaultConfig()
        stored[stored.firstIndex { $0.type == .collections }!].isEnabled = false
        stored.append(perLibraryRow("c1", "boxsets", isEnabled: true))
        let libraries = [library("c1", "Sammlungen", "boxsets")]

        let once = HomeRowConfig.reconciled(stored: stored, libraries: libraries)
        let twice = HomeRowConfig.reconciled(stored: once, libraries: libraries)
        #expect(once == twice)
    }
}
