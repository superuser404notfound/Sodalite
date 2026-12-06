import Foundation

extension SiloProfileDTO {
    /// A Silo profile as the app's user. The profile is who watches, so its id is the user id and
    /// the profile key is `serverID:profileID`. Rights come from the account: Silo has no
    /// admin-only feature Sodalite offers but the metadata editor, and nothing on a profile grants
    /// deletion or Live TV. The editor's right belongs to the account and only its primary profile
    /// acts with it: Silo's admin docs say a secondary profile does not inherit the account's authority.
    func toProfile(serverID: String, account: SiloAccountDTO?) -> UserProfile {
        UserProfile(
            id: id,
            name: name,
            serverID: serverID,
            hasPassword: hasPin,
            avatar: avatarUrl.flatMap { $0.isEmpty ? nil : URL(string: $0) }.map { .url($0, expires: nil) },
            permissions: ProfilePermissions(
                isAdministrator: false,
                canDeleteContent: false,
                canManageLiveTv: false,
                canTranscodeVideo: true,
                canTranscodeAudio: true,
                allFolders: nil,
                maxParentalRating: nil,
                blockedTags: [],
                allowedTags: [],
                blocksUnrated: [],
                canDownload: account?.downloadAllowed ?? false,
                isChild: isChild ?? false,
                isPrimary: isPrimary ?? false,
                canEditMetadata: (isPrimary ?? false) && (account?.mayCurateMetadata ?? false)
            )
        )
    }
}

nonisolated enum SiloProfileMapping {
    /// Silo's device code is eight digits; it is shown 4 + 4 the way Silo's own screens do.
    /// Anything else stays as the server sent it.
    static func displayCode(_ userCode: String) -> String {
        let digits = userCode.filter(\.isNumber)
        guard digits.count == 8 else { return userCode }
        return "\(digits.prefix(4)) \(digits.suffix(4))"
    }

    /// The profile a password sign-in enters: the primary one when it has no PIN, else the first
    /// without a PIN, else the primary one (which then asks its PIN).
    static func entryProfile(_ profiles: [SiloProfileDTO]) -> SiloProfileDTO? {
        let primary = profiles.first { $0.isPrimary == true } ?? profiles.first
        if let primary, primary.hasPin != true { return primary }
        return profiles.first { $0.hasPin != true } ?? primary
    }
}

extension SiloAccountDTO {
    /// The item metadata edit, refresh and match routes take `metadata_curation`, which the admin
    /// role holds implicitly.
    var mayCurateMetadata: Bool {
        role == "admin" || (permissions ?? []).contains("metadata_curation")
    }
}
