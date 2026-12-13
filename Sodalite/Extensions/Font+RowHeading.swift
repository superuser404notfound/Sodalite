import SwiftUI

extension Font {
    /// The heading over a horizontal row (Home, Catalog, cast, trailers). One step under `title3` on
    /// the Apple TV: at 48 pt the headings and the gaps around them left one and a half rows under
    /// the banner (UI round, 2026-12-13). Page titles and panel headings keep `title3`. On iOS and
    /// macOS `title3` is already a small heading, so it stays.
    static var rowHeading: Font {
        #if os(tvOS)
        .headline
        #else
        .title3
        #endif
    }
}
