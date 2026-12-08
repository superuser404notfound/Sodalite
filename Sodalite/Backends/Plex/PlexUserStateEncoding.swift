import Foundation

/// The viewer's writes on a Plex Media Server. All of them are routes under `:/` that take the
/// item's rating key and the library plugin's identifier.
nonisolated enum PlexUserStateEncoding {
    static let identifier = "com.plexapp.plugins.library"

    private static func keyed(_ itemID: String, _ extra: [URLQueryItem] = []) -> [URLQueryItem] {
        [URLQueryItem(name: "key", value: itemID), URLQueryItem(name: "identifier", value: identifier)] + extra
    }

    static func playedRequest(itemID: String, isPlayed: Bool) -> PlexRequest {
        PlexRequest(.get, isPlayed ? "/:/scrobble" : "/:/unscrobble", query: keyed(itemID))
    }

    /// Plex rates 0 to 10 and the apps step in halves of a star (one point is half a star on its
    /// 10-point scale); the Domain's value is rounded to whole points and clamped. Nil and 0 both
    /// mean "no rating" in the Domain (Silo sends its DELETE for both), and -1 takes it away on Plex.
    static func ratingRequest(itemID: String, rating: Double?) -> PlexRequest {
        let value = rating.map { min(max($0.rounded(), 0), 10) }.flatMap { $0 > 0 ? $0 : nil } ?? -1
        let text = value == value.rounded() ? String(Int(value)) : String(value)
        return PlexRequest(.put, "/:/rate", query: keyed(itemID, [URLQueryItem(name: "rating", value: text)]))
    }

    /// `:/progress` and `:/timeline` with time 0 are accepted and change nothing (measured on PMS
    /// 1.43), but unscrobble drops the resume point, and a scrobble after it puts the played mark back.
    static func clearPositionRequests(itemID: String, wasPlayed: Bool) -> [PlexRequest] {
        var requests = [playedRequest(itemID: itemID, isPlayed: false)]
        if wasPlayed { requests.append(playedRequest(itemID: itemID, isPlayed: true)) }
        return requests
    }
}
