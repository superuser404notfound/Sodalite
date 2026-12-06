import Foundation

/// One account on a media server, as the app sees it. No backend type appears here.
nonisolated struct UserProfile: Sendable, Identifiable, Equatable {
    let id: String
    let name: String
    let serverID: String
    let hasPassword: Bool?
    /// nil when the profile has no picture of its own, and the UI draws initials.
    let avatar: ArtworkRef?
    /// Nil while the server has not answered with a full user (`/Users/Public`, the keychain stub).
    var permissions: ProfilePermissions?

    /// False while the permissions are unloaded (conservative default before the first current-user fetch).
    var canDeleteContent: Bool { permissions?.canDeleteContent ?? false }
    var canManageLiveTv: Bool { permissions?.canManageLiveTv ?? false }
    /// True while unloaded: that is the server default, and the rungs were offered before.
    var canTranscodeVideo: Bool { permissions?.canTranscodeVideo ?? true }
    var canTranscodeAudio: Bool { permissions?.canTranscodeAudio ?? true }
    var canDownload: Bool { permissions?.canDownload ?? true }
    /// False while unloaded: the editor is an admin tool, and the server refuses it anyway.
    var canEditMetadata: Bool { permissions?.canEditMetadata ?? false }

    /// Nothing in the permissions keeps library items from this user: every folder, no rating ceiling,
    /// no tag filter. A server answers 404 for an item the user may not see exactly as for one that is
    /// gone, so only for this user does a 404 on a known item id prove the item was deleted.
    var seesWholeLibrary: Bool {
        guard let permissions else { return false }
        return permissions.allFolders == true
            && permissions.maxParentalRating == nil
            && permissions.blockedTags.isEmpty
            && permissions.allowedTags.isEmpty
            && permissions.blocksUnrated.isEmpty
    }
}

nonisolated struct ProfilePermissions: Sendable, Equatable {
    var isAdministrator: Bool
    var canDeleteContent: Bool
    var canManageLiveTv: Bool
    var canTranscodeVideo: Bool
    var canTranscodeAudio: Bool
    var allFolders: Bool?
    var maxParentalRating: Int?
    var blockedTags: [String]
    var allowedTags: [String]
    var blocksUnrated: [String]
    /// May keep titles on this device. Every Jellyfin profile may; Silo decides per account.
    var canDownload: Bool = true
    /// A profile the server marks as a child's (Silo's `is_child`). Jellyfin has no such mark.
    var isChild: Bool = false
    /// The account's main profile, when the server has accounts with several (Silo's `is_primary`).
    var isPrimary: Bool = false
    /// May correct titles, descriptions and matches on the server. A Jellyfin or Emby administrator;
    /// on Silo the primary profile of an account with the admin role or `metadata_curation`.
    var canEditMetadata: Bool = false
}
