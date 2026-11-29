import Foundation

/// One library (a top-level view) of a server.
nonisolated struct MediaLibrary: Codable, Sendable, Identifiable, Hashable {
    let id: String
    let name: String
    let type: LibraryType
    /// The server's own word for the kind, kept raw because Home row configs and the filter cache
    /// store it.
    let collectionType: String?
    var artwork: ArtworkSet
    /// The server the library belongs to, so a combined My Media can tell them apart (Sodalite#85).
    var serverID: String?

    init(id: String, name: String, type: LibraryType, collectionType: String?, artwork: ArtworkSet, serverID: String?) {
        self.id = id
        self.name = name
        self.type = type
        self.collectionType = collectionType
        self.artwork = artwork
        self.serverID = serverID
    }

    /// Identity across servers: a server can derive a folder id from its path, so two servers with the
    /// same layout can mint the same one (Sodalite#85).
    var originKey: String { "\(serverID ?? "")|\(id)" }

    /// The name every library reader used before the type was stored.
    var libraryType: LibraryType { type }
}
