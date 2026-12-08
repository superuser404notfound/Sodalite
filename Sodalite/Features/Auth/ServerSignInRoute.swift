import Foundation
import SwiftUI

/// Where a found server leads. A Plex server never gets a record from discovery: its sign-in goes
/// through plex.tv, which imports every server of the account, with this one preselected.
enum ServerSignInRoute: Hashable {
    case userPicker(JellyfinServer)
    case plex(serverID: String, serverName: String)

    init(_ server: JellyfinServer) {
        switch server.backend {
        case .plex: self = .plex(serverID: server.id, serverName: server.name)
        case .jellyfin, .silo: self = .userPicker(server)
        }
    }
}

/// "Add another profile" for a known server. On Jellyfin, Emby and Silo it is the user picker; on
/// Plex it signs in another plex.tv account, since the Home users of the accounts signed in here are
/// profiles already.
struct AddProfileDestination: View {
    let server: JellyfinServer

    var body: some View {
        switch ServerSignInRoute(server) {
        case .userPicker(let server):
            // Shows public profiles with avatars, or falls back to manual sign-in if the list is disabled.
            UserPickerView(server: server)
                .themedNavigationDestination()
        case .plex(let id, let name):
            PlexSignInView(preselectServerID: id, preselectServerName: name)
                .themedNavigationDestination()
        }
    }
}
