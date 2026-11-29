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
}

extension MediaLibrary {
    /// A library as a user view describes it. `collectionType` is the server's raw word for the kind.
    init(id: String, name: String, collectionType: String?, artwork: ArtworkSet = ArtworkSet(), serverID: String? = nil) {
        self.init(
            id: id, name: name,
            type: collectionType.flatMap(LibraryType.init(jellyfinCollectionType:)) ?? .unknown,
            collectionType: collectionType, artwork: artwork, serverID: serverID)
    }

    /// A library the app makes up itself (the All tiles, a collection shelf's grid).
    init(id: String, name: String, type: LibraryType, artwork: ArtworkSet = ArtworkSet(), serverID: String? = nil) {
        self.init(id: id, name: name, type: type, collectionType: type.jellyfinCollectionType,
                  artwork: artwork, serverID: serverID)
    }
}
