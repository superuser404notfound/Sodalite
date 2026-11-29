import Foundation

/// Values of the library filter menu (Sodalite#252) that a query carries to the server.
nonisolated enum LibraryVideoTypeFilter: String, CaseIterable, Hashable, Sendable {
    case sd
    case hd
    case uhd
    case threeD
    case dvd
    case bluRay
    case iso

    /// Not translated, because these are the labels on the discs and the boxes in every language.
    var label: String {
        switch self {
        case .sd: "SD"
        case .hd: "HD"
        case .uhd: "4K"
        case .threeD: "3D"
        case .dvd: "DVD"
        case .bluRay: "Blu-ray"
        case .iso: "ISO"
        }
    }

    /// SD and HD are the two values of one server flag, so only one of them goes out. 4K is a flag
    /// of its own, which the server ORs with the HD one (measured on Jellyfin 12.2: HD 9 movies, 4K
    /// 50, both 59), and HD alone leaves 4K out. So 4K combines with either, SD and HD replace each other.
    var isSDOrHD: Bool { self == .sd || self == .hd }

    /// The disc kinds share one server parameter and match any of them.
    var isDiscKind: Bool { self == .dvd || self == .bluRay || self == .iso }
}

nonisolated enum LibrarySeriesStatusFilter: String, CaseIterable, Hashable, Sendable {
    case continuing
    case ended
    case unreleased

    var titleKey: String {
        switch self {
        case .continuing: "library.filter.seriesStatus.continuing"
        case .ended: "library.filter.seriesStatus.ended"
        case .unreleased: "library.filter.seriesStatus.unreleased"
        }
    }
}

/// A language the server lists: `name` is shown, `value` is sent.
nonisolated struct LanguageFacet: Hashable, Sendable {
    let name: String
    let value: String
}

/// One server's answer for one grid. Genres and studios are picked by name and sent by id, and the
/// ids belong to this server only, which is why a combined grid keeps one of these per server.
nonisolated struct ServerFacets: Sendable, Equatable {
    var genres: [String] = []
    /// Lowercased name to id, from `/Items/Filters2`. Empty on a server that does not have it.
    var genreIDs: [String: String] = [:]
    var officialRatings: [String] = []
    var tags: [String] = []
    var years: [Int] = []
    var studios: [String] = []
    /// Lowercased name to id, from `/Studios`.
    var studioIDs: [String: String] = [:]
    var audioLanguages: [LanguageFacet] = []
    var subtitleLanguages: [LanguageFacet] = []
}
