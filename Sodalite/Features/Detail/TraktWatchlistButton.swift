import SwiftUI

/// Adds the title to the Trakt watchlist or takes it off. Only shown while Trakt is connected.
struct TraktWatchlistButton: View {
    let target: TraktWatchlistTarget?

    @Environment(\.dependencies) private var dependencies
    @State private var errorText: String?

    init(item: MediaItem) {
        target = TraktWatchlistTarget(item: item)
    }

    init(target: TraktWatchlistTarget) {
        self.target = target
    }

    var body: some View {
        let trakt = dependencies.trakt
        let onList = target.map(trakt.isOnWatchlist) ?? false
        GlassActionButton(
            title: onList ? "trakt.watchlist.remove" : "trakt.watchlist.add",
            systemImage: onList ? "bookmark.fill" : "bookmark",
            action: {
                Task {
                    do {
                        guard let target else { throw TraktError.notConnected }
                        try await trakt.setOnWatchlist(target, !onList)
                    } catch {
                        errorText = ErrorText.user(for: error)
                    }
                }
            }
        )
        .alert("settings.trakt.title", isPresented: Binding(
            get: { errorText != nil },
            set: { if !$0 { errorText = nil } }
        )) {
            Button("common.ok", role: .cancel) {}
        } message: {
            Text(verbatim: errorText ?? "")
        }
    }
}

extension DetailMoreAction {
    /// The watchlist toggle as a row of the detail page's More panel.
    @MainActor
    static func traktWatchlist(item: MediaItem, trakt: TraktService) -> DetailMoreAction {
        let target = TraktWatchlistTarget(item: item)
        let onList = target.map(trakt.isOnWatchlist) ?? false
        return DetailMoreAction(
            id: .traktWatchlist,
            title: onList ? "trakt.watchlist.remove" : "trakt.watchlist.add",
            systemImage: onList ? "bookmark.fill" : "bookmark",
            trailing: onList ? String(localized: "common.on") : nil,
            failureTitle: "settings.trakt.title",
            perform: {
                guard let target else { throw TraktError.notConnected }
                try await trakt.setOnWatchlist(target, !onList)
            }
        )
    }
}
