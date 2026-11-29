import Testing
import Foundation
@testable import Sodalite

struct GuideFilterEncodingTests {

    @Test("favorites encode as the single IsFavorite=true item, as before")
    func favoritesFilterEncodesLikeBefore() {
        let items = JellyfinLiveTvEncoding.queryItems(
            for: GuideFilter(favoritesOnly: true, category: nil, kind: nil))
        #expect(items == [URLQueryItem(name: "IsFavorite", value: "true")])
    }

    @Test("no favorites sends nothing, whatever the client-side narrowing is")
    func nothingWithoutFavorites() {
        #expect(JellyfinLiveTvEncoding.queryItems(for: .default).isEmpty)
        #expect(JellyfinLiveTvEncoding.queryItems(
            for: GuideFilter(favoritesOnly: false, category: .sports, kind: .radio)).isEmpty)
    }

    @Test("only a favorites change needs a new channel fetch")
    func refetchDecision() {
        let base = GuideFilter.default
        var category = base
        category.category = .news
        var kind = base
        kind.kind = .radio
        var favorites = base
        favorites.favoritesOnly = true
        #expect(category.serverScope == base.serverScope)
        #expect(kind.serverScope == base.serverScope)
        #expect(favorites.serverScope != base.serverScope)
    }
}
