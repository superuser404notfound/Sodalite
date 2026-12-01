import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Whether a YouTube trailer can be played on this device. tvOS has no web view, so it needs the
/// YouTube app; everywhere else the embedded player always can.
enum YouTubeTrailerPlayback {
    /// Asked once per launch: the detail pages read it several times per redraw, and every
    /// `canOpenURL` is a round trip to the system. A YouTube app installed meanwhile shows up on the
    /// next launch.
    @MainActor static let isAvailable: Bool = {
        #if os(tvOS)
        // `youtube` is listed in LSApplicationQueriesSchemes, or this always answers false.
        UIApplication.shared.canOpenURL(URL(string: "youtube://")!)
        #else
        true
        #endif
    }()
}

extension View {
    /// Plays the trailer set in `trailer`: the embedded player sheet on iOS, iPadOS and macOS, the
    /// YouTube app on tvOS. The binding goes back to nil once the hand-off is done.
    func youTubeTrailerPresentation(_ trailer: Binding<YouTubeTrailer?>) -> some View {
        modifier(YouTubeTrailerPresentation(trailer: trailer))
    }
}

private struct YouTubeTrailerPresentation: ViewModifier {
    @Binding var trailer: YouTubeTrailer?
    #if os(tvOS)
    @Environment(\.openURL) private var openURL
    #endif

    func body(content: Content) -> some View {
        #if os(tvOS)
        content.onChange(of: trailer) { _, new in
            guard let new else { return }
            trailer = nil
            openURL(new.appURL) { accepted in
                if !accepted { LogTap.shared.note("[Trailer] YouTube app refused \(new.videoID)") }
            }
        }
        #else
        content.sheet(item: $trailer) { YouTubeTrailerSheet(trailer: $0) }
        #endif
    }
}
