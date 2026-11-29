import Foundation
import Testing
@testable import Sodalite

struct ItemQueryNameFilterTests {
    @Test func nameFiltersAreOmittedByDefault() {
        let items = ItemQuery(MediaQuery(fields: .minimal)).toQueryItems()
        #expect(!items.contains { $0.name == "NameLessThan" || $0.name == "NameStartsWithOrGreater" })
    }

    @Test func nameFiltersAreSent() {
        var query = MediaQuery(fields: .minimal)
        query.nameBefore = "p"
        query.nameFromOrAfter = "q"
        let items = ItemQuery(query).toQueryItems()
        #expect(items.contains(URLQueryItem(name: "NameLessThan", value: "p")))
        #expect(items.contains(URLQueryItem(name: "NameStartsWithOrGreater", value: "q")))
    }
}
