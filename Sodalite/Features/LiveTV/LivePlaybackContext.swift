import Foundation

/// Everything the live player needs to launch a channel: the channel item
/// and the program that prompted playback (for initial Now Playing metadata).
struct LivePlaybackContext: Identifiable, Equatable {
    var id: String { channel.id }
    let channel: Channel
    let program: Program?
    var zapFilter: GuideFilter = .default
}
