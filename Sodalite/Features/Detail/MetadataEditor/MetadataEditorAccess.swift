import Foundation

/// The item a detail page opens the metadata editor on.
struct MetadataEditorTarget: Identifiable, Equatable {
    let id: String
    let kind: MediaKind
    let title: String
}

extension ServerSession {
    /// The editor for this session's server, nil unless its signed-in user may correct metadata.
    /// A secondary session of a combined Home answers for its own account once that has loaded.
    func metadataEditor(activeUser: UserProfile?) -> MetadataBackend? {
        guard let editor = backend.metadata else { return nil }
        let user = isActive ? activeUser : self.user
        return user?.canEditMetadata == true ? editor : nil
    }

    /// Whether a page offers the editor for an item of this kind. Seasons and box sets have no page
    /// of their own that would carry the button, and the server decides the rest.
    func offersMetadataEditor(for kind: MediaKind, activeUser: UserProfile?) -> Bool {
        guard [.movie, .series, .episode, .video].contains(kind),
              let editor = metadataEditor(activeUser: activeUser) else { return false }
        return editor.canEdit(kind)
    }
}

/// After the server took a change: grids hold titles in their cache and Home holds its rows, so
/// both read again.
@MainActor
enum MetadataEditAftermath {
    static func announce(serverID: String?) {
        if let serverID { FilterCache.shared.evict(serverID: serverID) }
        NotificationCenter.default.post(name: .itemMetadataDidChange, object: nil)
    }

    /// A refresh runs on the server after it answered; the page and Home read again once it likely
    /// landed, and not before, since a read at once only shows the old values.
    static let refreshSettleDelay: Duration = .seconds(4)
}
