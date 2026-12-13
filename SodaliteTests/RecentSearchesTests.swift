import Foundation
import Testing
@testable import Sodalite

@Suite("Recent searches")
struct RecentSearchesTests {
    private func store(_ scope: String = "s:\(UUID().uuidString)") -> RecentSearches {
        RecentSearches(scope: scope, defaults: UserDefaults(suiteName: "RecentSearchesTests.\(UUID().uuidString)")!)
    }

    @Test func newestFirstWithoutDuplicates() {
        let s = store()
        s.record("Dune")
        s.record("Arrival")
        s.record("  dune ")
        #expect(s.terms == ["dune", "Arrival"])
    }

    @Test func shortTermsAreNotKept() {
        let s = store()
        s.record("a")
        s.record("   ")
        #expect(s.terms.isEmpty)
    }

    @Test func keepsOnlyTheLimit() {
        let s = store()
        for i in 0..<12 { s.record("term \(i)") }
        #expect(s.terms.count == RecentSearches.limit)
        #expect(s.terms.first == "term 11")
    }

    @Test func profilesDoNotShare() {
        let defaults = UserDefaults(suiteName: "RecentSearchesTests.\(UUID().uuidString)")!
        RecentSearches(scope: "s:a", defaults: defaults).record("Bluey")
        #expect(RecentSearches(scope: "s:b", defaults: defaults).terms.isEmpty)
    }

    @Test func clearEmptiesTheList() {
        let s = store()
        s.record("Heat")
        s.clear()
        #expect(s.terms.isEmpty)
    }
}
