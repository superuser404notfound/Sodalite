import Foundation

struct JellyfinUserDTO: Codable, Sendable, Identifiable, Equatable {
    let id: String
    let name: String
    let serverID: String
    let hasPassword: Bool?
    let primaryImageTag: String?
    /// Server-side policy; omitted by sparse responses (`/Users/Public`), populated by `/Users/Me` and `/Users/{id}`.
    let policy: Policy?
    /// The user's own settings, read only for the Home layout. Same sparse rule as `policy`.
    var configuration: Configuration? = nil

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
        case serverID = "ServerId"
        case hasPassword = "HasPassword"
        case primaryImageTag = "PrimaryImageTag"
        case policy = "Policy"
        case configuration = "Configuration"
    }

    struct Configuration: Codable, Sendable, Equatable {
        /// Libraries unticked under "Display on home screen" (Jellyfin) or "Latest media" (Emby):
        /// the server's own Home shows no Latest row for them.
        var latestItemsExcludes: [String]?

        enum CodingKeys: String, CodingKey {
            case latestItemsExcludes = "LatestItemsExcludes"
        }
    }

    struct Policy: Codable, Sendable, Equatable {
        let isAdministrator: Bool
        let enableContentDeletion: Bool
        /// Optional with a default so older persisted copies and the hand-written inits stay valid; nil
        /// reads as "not granted" / "restricted" wherever a gate consults it.
        var enableLiveTvManagement: Bool? = nil
        var enableAllFolders: Bool? = nil
        var maxParentalRating: Int? = nil
        var blockedTags: [String]? = nil
        var allowedTags: [String]? = nil
        var blockUnratedItems: [String]? = nil
        var enableVideoPlaybackTranscoding: Bool? = nil
        var enableAudioPlaybackTranscoding: Bool? = nil

        enum CodingKeys: String, CodingKey {
            case isAdministrator = "IsAdministrator"
            case enableContentDeletion = "EnableContentDeletion"
            case enableLiveTvManagement = "EnableLiveTvManagement"
            case enableAllFolders = "EnableAllFolders"
            case maxParentalRating = "MaxParentalRating"
            case blockedTags = "BlockedTags"
            case allowedTags = "AllowedTags"
            case blockUnratedItems = "BlockUnratedItems"
            case enableVideoPlaybackTranscoding = "EnableVideoPlaybackTranscoding"
            case enableAudioPlaybackTranscoding = "EnableAudioPlaybackTranscoding"
        }

        /// Every field is optional on the wire: a server that omits one (seen in TestFlight feedback for
        /// `EnableContentDeletion`) must not fail the whole login decode. A missing grant reads as not granted.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            isAdministrator = try c.decodeIfPresent(Bool.self, forKey: .isAdministrator) ?? false
            enableContentDeletion = try c.decodeIfPresent(Bool.self, forKey: .enableContentDeletion) ?? false
            enableLiveTvManagement = try c.decodeIfPresent(Bool.self, forKey: .enableLiveTvManagement)
            enableAllFolders = try c.decodeIfPresent(Bool.self, forKey: .enableAllFolders)
            maxParentalRating = try c.decodeIfPresent(Int.self, forKey: .maxParentalRating)
            blockedTags = try c.decodeIfPresent([String].self, forKey: .blockedTags)
            allowedTags = try c.decodeIfPresent([String].self, forKey: .allowedTags)
            blockUnratedItems = try c.decodeIfPresent([String].self, forKey: .blockUnratedItems)
            enableVideoPlaybackTranscoding = try c.decodeIfPresent(Bool.self, forKey: .enableVideoPlaybackTranscoding)
            enableAudioPlaybackTranscoding = try c.decodeIfPresent(Bool.self, forKey: .enableAudioPlaybackTranscoding)
        }
    }

    func toProfile() -> UserProfile {
        UserProfile(
            id: id,
            name: name,
            serverID: serverID,
            hasPassword: hasPassword,
            avatar: primaryImageTag.map { .user(id: id, tag: $0) },
            permissions: policy?.toPermissions()
        )
    }
}

extension JellyfinUserDTO.Policy {
    /// Admin has implicit all rights for deletion, but Live TV management has no admin shortcut on the
    /// server. Transcoding reads as granted unless the server says no (Sodalite#202, #100).
    func toPermissions() -> ProfilePermissions {
        ProfilePermissions(
            isAdministrator: isAdministrator,
            canDeleteContent: isAdministrator || enableContentDeletion,
            canManageLiveTv: enableLiveTvManagement == true,
            canTranscodeVideo: enableVideoPlaybackTranscoding != false,
            canTranscodeAudio: enableAudioPlaybackTranscoding != false,
            allFolders: enableAllFolders,
            maxParentalRating: maxParentalRating,
            blockedTags: blockedTags ?? [],
            allowedTags: allowedTags ?? [],
            blocksUnrated: blockUnratedItems ?? [],
            // Item updates, Identify and refresh all sit behind Jellyfin's RequiresElevation
            // policy, which only an administrator passes. Emby has the same rule.
            canEditMetadata: isAdministrator
        )
    }
}
