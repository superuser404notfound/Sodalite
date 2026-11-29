import SwiftUI

extension LiveProgramCategory {
    var titleKey: LocalizedStringKey {
        switch self {
        case .airing: "livetv.category.airing"
        case .series: "livetv.category.series"
        case .movies: "livetv.category.movies"
        case .sports: "livetv.category.sports"
        case .kids:   "livetv.category.kids"
        case .news:   "livetv.category.news"
        }
    }
}
