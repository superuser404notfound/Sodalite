import Foundation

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
