import Testing
@testable import Sodalite

/// The three states the detail header's title slot has to tell apart (Sodalite#125). A plain Bool
/// collapsed "the snapshot says there is no logo" into "the snapshot has not said yet", and the
/// second one paints a text title that the mark replaces a moment later.
struct ContentLogoAvailabilityTests {

    private func logo(_ tag: String?) -> ArtworkRef? {
        tag.map { .item(id: "i", slot: .logo, index: nil, tag: $0) }
    }

    // MARK: - Derivation

    /// The defect: the episode -> series stub carries no ImageTags at all, and the tagless logo
    /// request is already in flight.
    @Test func snapshotWithoutTagsIsUnknownUntilDetailSettles() {
        #expect(ContentLogoAvailability.from(logo: nil, imagesReported: false, hasFullDetail: false) == .unknown)
    }

    /// The other end of the same case: a server that omits the key has answered once the detail
    /// fetch is done, so the slot must stop waiting without needing a 404 to tell it.
    @Test func snapshotWithoutTagsIsAbsentOnceDetailSettles() {
        #expect(ContentLogoAvailability.from(logo: nil, imagesReported: false, hasFullDetail: true) == .absent)
    }

    /// A populated image report is authoritative on its own. Home and Library rows carry one, so those
    /// opens keep painting their title on frame one and never blank.
    @Test func populatedTagsAreAuthoritativeBeforeDetailSettles() {
        #expect(ContentLogoAvailability.from(logo: logo(nil), imagesReported: true, hasFullDetail: false) == .absent)
        #expect(ContentLogoAvailability.from(logo: logo("abc"), imagesReported: true, hasFullDetail: false) == .present)
    }

    @Test func aLogoTagIsPresentEitherWay() {
        #expect(ContentLogoAvailability.from(logo: logo("abc"), imagesReported: true, hasFullDetail: true) == .present)
    }

    /// Ties the enum to the type that produces the defect: DetailRouterView builds the episode ->
    /// series destination from this stub.
    @Test func theSeriesStubReadsAsUnknown() {
        let stub = JellyfinItem(seriesStub: "series-1", name: "Andor")
        #expect(ContentLogoAvailability.from(logo: stub.artwork.logo, imagesReported: stub.reportsImages, hasFullDetail: false) == .unknown)
    }

    // MARK: - Slot

    /// Both states with a request in flight hold the slot; only the authoritative no paints text.
    @Test func onlyAbsentPaintsTheTextTitle() {
        #expect(ContentLogoAvailability.present.reservesSlot)
        #expect(ContentLogoAvailability.unknown.reservesSlot)
        #expect(!ContentLogoAvailability.absent.reservesSlot)
    }
}
