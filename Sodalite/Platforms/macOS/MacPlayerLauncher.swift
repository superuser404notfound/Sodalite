import SwiftUI

/// The Mac's `PlayerLauncher`: same name, same parameters, same invisible-overlay call shape as the
/// UIKit one every detail screen already holds, so no caller has to know which platform it is on.
///
/// It presents from SwiftUI rather than from a view controller because none of the reasons the
/// other platforms present a modal `UIViewController` survive on a Mac: there is no Menu button to
/// intercept, no focus engine to keep out of, and no scene modal chain to settle. The player gets a
/// window of its own (see `MacPlayerWindowSession`), the way a Mac media app plays video: it can
/// be resized, moved to another display or made full screen without taking the library with it.
struct PlayerLauncher: View {
    @Binding var isPresented: Bool
    let item: MediaItem?
    let startFromBeginning: Bool
    let playbackService: MediaPlaybackBackend
    /// The session backend `playbackService` belongs to, for the player's artwork. nil makes the
    /// player look it up, which a rebuilt Combine secondary no longer answers.
    var backend: (any MediaBackend)?
    var itemService: ItemsBackend?
    let userID: String
    let preferences: PlaybackPreferences
    var trackMemory: TrackSelectionMemory?
    var spoilerPolicy: SpoilerPolicy = .disabled
    var cachedPlaybackInfo: PrefetchedPlaybackInfo?
    var preferredMediaSourceID: String?
    /// Sodalite#250: the tracks picked on the detail page; nil leaves them to the automatic path.
    var launchTrackPick: LaunchTrackPick?
    var playQueue: [MediaItem] = []
    var localDownload: DownloadedItem?
    var downloadStore: DownloadStore?

    @Environment(\.appearanceTheme) private var appearanceTheme
    @Environment(\.appState) private var appState
    @Environment(\.serverSession) private var serverSession

    /// Built once per launch and held for the life of the session. A rebuilt view model re-requests
    /// PlaybackInfo, which is the churn `PlayerLauncherHostVC` latches against on the other
    /// platforms; here the state is the latch.
    @State private var session: PlayerViewModel?

    private var serverName: String { serverSession?.server?.name ?? appState.activeServer?.name ?? "" }

    /// The playing server's "Preload Video" switch (Sodalite#277), read when the next episode warms.
    private var preloadsStreams: () -> Bool {
        let serverID = serverSession?.server?.id ?? appState.activeServer?.id
        let preferences = DependencyContainer.shared.streamPreload
        return { preferences.preloads(serverID: serverID) }
    }

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .modifier(MacPlayerSessionPresenter(
                isPresented: $isPresented, session: $session, theme: appearanceTheme,
                launchKey: item?.id,
                makeViewModel: { item.map(makeViewModel(for:)) }))
    }

    private func makeViewModel(for item: MediaItem) -> PlayerViewModel {
        let state = appState
        return PlayerViewModel(
            item: item,
            startFromBeginning: startFromBeginning,
            playbackService: playbackService,
            mediaBackend: backend,
            userID: userID,
            preferences: preferences,
            itemService: itemService,
            trackMemory: trackMemory,
            spoilerPolicy: spoilerPolicy,
            canTranscodeVideo: state.canTranscodeVideo(on: serverSession),
            cachedPlaybackInfo: cachedPlaybackInfo,
            preferredMediaSourceID: preferredMediaSourceID,
            launchTrackPick: launchTrackPick,
            playQueue: playQueue,
            serverName: serverName,
            // Handed over as a reader, not a value: a server that dies forty minutes in is exactly
            // the case the player needs it for.
            serverReachability: { state.serverReachability },
            preloadsStreams: preloadsStreams,
            localDownload: localDownload,
            downloadStore: downloadStore
        )
    }
}

extension PlayerViewModel: @MainActor Identifiable {
    nonisolated var id: ObjectIdentifier { ObjectIdentifier(self) }
}
