import Foundation
import Testing
@testable import Sodalite

/// A server's own Home sections (Silo's recommendations and the like) as optional rows. Off by
/// default, owned by the server that offered them, and invisible to a build that predates them.
@Suite("Home server sections", .serialized)
@MainActor
struct HomeServerSectionTests {
    typealias RecordingHTTP = SiloCatalogServiceTests.RecordingHTTP

    nonisolated static let sections = #"""
    {"sections":[
      {"id":"cw","section_type":"continue_watching","title":"Continue Watching","items":[{"content_id":"a","type":"movie","title":"A"}]},
      {"id":"nu","section_type":"next_up","title":"Next Up","items":[{"content_id":"b","type":"episode","title":"B"}]},
      {"id":"ra","section_type":"recently_added","title":"Recently Added Movies","items":[{"content_id":"c","type":"movie","title":"C"}]},
      {"id":"rb","section_type":"recently_added","title":"Recently Added TV","items":[{"content_id":"d","type":"series","title":"D"}]},
      {"id":"fy","section_type":"for_you","title":"Fuer dich","total_count":3,"items":[
        {"content_id":"m1","type":"movie","title":"One"},{"content_id":"m2","type":"movie","title":"Two"},{"content_id":"s1","type":"series","title":"Three"}]},
      {"id":"bw","section_type":"because_watched","title":"Weil du Heat gesehen hast","items":[{"content_id":"m4","type":"movie","title":"Four"}]}
    ]}
    """#

    private func backend() -> SiloBackend {
        let http = RecordingHTTP { path in
            path == "/api/v2/home/sections" ? (200, Self.sections) : (404, "{}")
        }
        let client = SiloClient(httpClient: http, deviceID: "device-1")
        client.baseURL = URL(string: "https://silo.example.com")!
        client.accessToken = "access"
        client.profileID = "p1"
        return SiloBackend(client: client, serverID: "s")
    }

    private static func scope() -> String { "test-serverSection-\(UUID().uuidString)" }

    @Test func sectionsExcludeRowsSodaliteAlreadyHas() async throws {
        let offered = try await backend().library.serverSections()
        #expect(offered.map(\.id) == ["fy", "bw"])
        #expect(offered.map(\.title) == ["Fuer dich", "Weil du Heat gesehen hast"])
    }

    @Test func sectionItemsComeFromTheNamedSection() async throws {
        let page = try await backend().library.serverSectionItems(id: "fy", limit: 2)
        #expect(page.items.map(\.id) == ["m1", "m2"])
        #expect(page.total == 3)
        #expect(try await backend().library.serverSectionItems(id: "gone", limit: 5).items.isEmpty)
    }

    @Test func serverSectionRowIsOffByDefault() {
        #expect(HomeRowConfig.defaultConfig().allSatisfy { $0.type != .serverSection })
        let offered = ["s": [ServerSection(id: "fy", title: "Fuer dich")]]
        let result = HomeRowConfig.reconciled(
            stored: HomeRowConfig.defaultConfig(), libraries: [], serverSections: offered
        )
        let row = result.first { $0.type == .serverSection }
        #expect(row?.isEnabled == false)
        #expect(row?.serverSectionID == "fy")
        #expect(row?.serverSectionTitle == "Fuer dich")
        #expect(row?.serverSectionOwner == "s")
        // A second pass keeps what the user did with it.
        var edited = result
        let index = edited.firstIndex { $0.type == .serverSection }!
        edited[index].isEnabled = true
        let again = HomeRowConfig.reconciled(stored: edited, libraries: [], serverSections: offered)
        #expect(again == edited)
    }

    @Test func aSectionTheServerStoppedListingGoesAway() {
        let both = ["s": [ServerSection(id: "fy", title: "A"), ServerSection(id: "bw", title: "B")],
                    "t": [ServerSection(id: "fy", title: "C")]]
        let stored = HomeRowConfig.reconciled(stored: HomeRowConfig.defaultConfig(), libraries: [], serverSections: both)
        #expect(stored.filter { $0.type == .serverSection }.count == 3)
        // Server s answered with one section, server t was not asked: t's row stays.
        let after = HomeRowConfig.reconciled(
            stored: stored, libraries: [], serverSections: ["s": [ServerSection(id: "bw", title: "B2")]]
        )
        let rows = after.filter { $0.type == .serverSection }
        #expect(Set(rows.map(\.id)) == ["serverSection:s:bw", "serverSection:t:fy"])
        #expect(rows.first { $0.serverSectionID == "bw" }?.serverSectionTitle == "B2")
    }

    @Test func rowsOfTwoServersKeepDistinctIdentities() {
        let offered = ["s": [ServerSection(id: "fy", title: "A")], "t": [ServerSection(id: "fy", title: "A")]]
        let rows = HomeRowConfig.reconciled(stored: [], libraries: [], serverSections: offered)
            .filter { $0.type == .serverSection }
        #expect(Set(rows.map(\.id)).count == 2)
    }

    @Test func aConfigWithoutServerRowsEncodesAsBefore() throws {
        let data = try JSONEncoder().encode(HomeRowConfig.defaultConfig())
        let text = String(decoding: data, as: UTF8.self)
        #expect(!text.contains("serverSection"))
        #expect(!text.contains("serverSectionID"))
    }

    @Test func serverSectionRowSurvivesStorage() {
        let scope = Self.scope()
        var configs = HomeRowConfig.reconciled(
            stored: HomeRowConfig.defaultConfig(), libraries: [],
            serverSections: ["s": [ServerSection(id: "fy", title: "Fuer dich")]]
        )
        let index = configs.firstIndex { $0.type == .serverSection }!
        configs[index].isEnabled = true
        HomeRowConfig.saveToStorage(configs, scope: scope)
        let loaded = HomeRowConfig.loadFromStorage(scope: scope)
        let row = loaded.first { $0.type == .serverSection }
        #expect(row?.isEnabled == true)
        #expect(row?.id == "serverSection:s:fy")
        #expect(row?.serverSectionTitle == "Fuer dich")
        #expect(loaded.filter { $0.type == .serverSection }.count == 1)
    }

    /// What an older build does with a kind it has never heard of: the row goes, the rest stays.
    @Test func unknownRowKindDecodesAway() {
        let scope = Self.scope()
        let json = #"""
        [{"type":"continueWatching","isEnabled":false,"sortOrder":3},
         {"type":"somethingFromTheFuture","isEnabled":true,"sortOrder":0},
         {"type":"serverSection","isEnabled":true,"sortOrder":1},
         {"type":"nextUp","isEnabled":true,"sortOrder":2}]
        """#
        HomeRowConfig.setRawConfigData(Data(json.utf8), scope: scope)
        let loaded = HomeRowConfig.loadFromStorage(scope: scope)
        #expect(loaded.first { $0.type == .continueWatching }?.isEnabled == false)
        #expect(loaded.first { $0.type == .nextUp }?.isEnabled == true)
        // A section row without its section id is malformed and drops too.
        #expect(loaded.allSatisfy { $0.type != .serverSection })
    }
}
