import Testing
@testable import Sodalite

struct ItemFieldsEncodingTests {
    private let rowLiteral = "ImageTags,BackdropImageTags,ParentBackdropImageTags,SeriesPrimaryImageTag,Width,Height,DateCreated,SortName,ProviderIds,PrimaryImageAspectRatio"

    @Test func rowEncodesToTodaysString() {
        #expect(JellyfinFieldEncoding.fieldsParameter(.row) == rowLiteral)
    }

    @Test func detailEncodesToTodaysString() {
        #expect(JellyfinFieldEncoding.fieldsParameter(.detail) == "Overview,Genres,People,Studios,MediaStreams,MediaSources,CommunityRating,CriticRating,OfficialRating,ImageTags,BackdropImageTags,ParentBackdropImageTags,SeriesPrimaryImageTag,ProviderIds,Chapters,LocalTrailerCount,SpecialFeatureCount,RemoteTrailers,Trickplay,PrimaryImageAspectRatio")
    }

    @Test func noneEncodesToEmpty() {
        #expect(JellyfinFieldEncoding.fieldsParameter(.minimal) == "")
    }

    @Test func musicListEncodesToTodaysString() {
        #expect(JellyfinFieldEncoding.fieldsParameter(.musicList) == "ImageTags,Artists,AlbumArtist,AlbumId,AlbumPrimaryImageTag")
    }

    @Test func heroExtrasEncodeLikeBefore() {
        let fields = ItemFields.row.adding(.productionYear, .officialRating, .genres, .overview)
        #expect(JellyfinFieldEncoding.fieldsParameter(fields) == rowLiteral + ",Overview,Genres,OfficialRating,ProductionYear")
    }

    @Test func providerMergeKeepsItsDuplicatedProviderIds() {
        #expect(JellyfinFieldEncoding.fieldsParameter(.row.adding(.providerIDs)) == rowLiteral + ",ProviderIds")
    }

    @Test func showAllSuffix() {
        #expect(JellyfinFieldEncoding.fieldsParameter(.row.adding(.dateLastMediaAdded)) == rowLiteral + ",DateLastMediaAdded")
    }

    @Test func adHocLiteralsEncodeLikeBefore() {
        #expect(JellyfinFieldEncoding.fieldsParameter(ItemFields.minimal.adding(.genres)) == "Genres")
        #expect(JellyfinFieldEncoding.fieldsParameter(ItemFields.minimal.adding(.providerIDs)) == "ProviderIds")
        #expect(JellyfinFieldEncoding.fieldsParameter(ItemFields.minimal.adding(.mediaStreams)) == "MediaStreams")
        #expect(JellyfinFieldEncoding.fieldsParameter(ItemFields.minimal.adding(.studios)) == "Studios")
    }

    @Test func ensuringDoesNotDuplicateWhatTheLevelCarries() {
        #expect(ItemFields.detail.ensuring(.genres) == .detail)
        #expect(ItemFields.row.ensuring(.genres) == ItemFields.row.adding(.genres))
        #expect(ItemFields.row.adding(.studios).ensuring(.studios) == ItemFields.row.adding(.studios))
    }
}
