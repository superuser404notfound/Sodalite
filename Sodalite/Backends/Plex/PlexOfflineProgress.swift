import Foundation

/// The offline progress sync on Plex: a stopped `:/timeline` with `offline=1` and the time it was
/// played (`updated`, epoch seconds) to push, the item's detail to read. Every request goes out under
/// the download's profile token, through a client of its own, so a report sent after a profile switch
/// still lands in that profile's history (LTM-201). The server ignores a push older than the last one
/// it applied (measured), which is the order we want.
@MainActor
final class PlexOfflineProgress: UserItemDataServing {
    private let client: PlexClient
    private let profileToken: String

    init(client: PlexClient, profileToken: String) {
        self.client = client
        self.profileToken = profileToken
    }

    private var bound: PlexClient { client.reportSnapshot(token: profileToken) }

    /// `lastViewedAt` is when the server last applied a play, which is what the sync compares.
    func userData(itemID: String, userID: String) async throws -> UserItemData {
        let answer = try await bound.send(PlexRequest("/library/metadata/\(itemID)"), as: PlexMediaContainerDTO.self)
        guard let item = answer.metadata.first else { throw APIError.httpError(statusCode: 404, data: nil) }
        let position = PlexMapping.milliseconds(item.viewOffset) ?? .zero
        return UserItemData(playbackPositionTicks: position.wholeHundredNanoseconds, playCount: item.viewCount,
                            isFavorite: nil, played: (item.viewCount ?? 0) > 0, unplayedItemCount: nil,
                            playedPercentage: nil, lastPlayedDate: PlexMapping.epoch(item.lastViewedAt).map(JellyfinDate.format))
    }

    func updateUserData(itemID: String, userID: String, position: Duration, played: Bool, lastPlayed: Date) async throws {
        try await updateUserData(itemID: itemID, userID: userID, position: position, played: played,
                                 lastPlayed: lastPlayed, runtime: nil)
    }

    /// A title finished offline goes up at its full runtime, which the server counts as played. Without
    /// a runtime a scrobble marks it.
    func updateUserData(itemID: String, userID: String, position: Duration, played: Bool, lastPlayed: Date,
                        runtime: Duration?) async throws {
        let duration = runtime.map(PlexMediaMapping.milliseconds)
        let time = played ? (duration ?? PlexMediaMapping.milliseconds(position)) : PlexMediaMapping.milliseconds(position)
        let client = bound
        try await client.send(Self.timelineRequest(itemID: itemID, time: time, duration: duration, updated: lastPlayed))
        if played, duration == nil {
            try await client.send(PlexUserStateEncoding.playedRequest(itemID: itemID, isPlayed: true))
        }
    }

    static func timelineRequest(itemID: String, time: Int, duration: Int?, updated: Date) -> PlexRequest {
        var query = [
            URLQueryItem(name: "ratingKey", value: itemID),
            URLQueryItem(name: "key", value: "/library/metadata/\(itemID)"),
            URLQueryItem(name: "state", value: PlexPlaybackEncoding.State.stopped.rawValue),
            URLQueryItem(name: "time", value: String(max(time, 0))),
        ]
        if let duration { query.append(URLQueryItem(name: "duration", value: String(duration))) }
        query.append(URLQueryItem(name: "offline", value: "1"))
        query.append(URLQueryItem(name: "updated", value: String(Int(updated.timeIntervalSince1970))))
        return PlexRequest(.post, "/:/timeline", query: query)
    }
}
