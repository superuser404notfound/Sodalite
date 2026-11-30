import Foundation

/// A Jellyfin profile with persisted access token for credential-free switching; one per (server, user). Token is long-lived (invalid only on admin revoke), so a 401 on switch is the signal to drop the entry and re-prompt for password.
///
/// On a server where one account holds several profiles (Silo), every profile of the account is
/// one entry, all carrying the account's token. The fields after `addedAt` exist only there and are
/// left out of the JSON while nil, so a Jellyfin entry is byte for byte what 1.1.1 wrote.
struct RememberedUser: Codable, Sendable, Identifiable, Equatable {
    let id: String
    let serverID: String
    let name: String
    /// On an account profile, the avatar's address as the server gave it (often relative to it).
    let imageTag: String?
    let token: String
    let addedAt: Date
    /// The proof a PIN profile's requests carry, written when its PIN was last entered here.
    var profileToken: String?
    /// The account the profile belongs to. Set for account profiles only.
    var accountID: String?
    /// The profile asks for its server-side PIN when it is entered.
    var pinLocked: Bool?

    init(
        id: String,
        serverID: String,
        name: String,
        imageTag: String?,
        token: String,
        addedAt: Date = .now,
        profileToken: String? = nil,
        accountID: String? = nil,
        pinLocked: Bool? = nil
    ) {
        self.id = id
        self.serverID = serverID
        self.name = name
        self.imageTag = imageTag
        self.token = token
        self.addedAt = addedAt
        self.profileToken = profileToken
        self.accountID = accountID
        self.pinLocked = pinLocked
    }

    /// The stored tag as a reference; the stored field keeps its name for the keychain and iCloud.
    var avatar: ArtworkRef? {
        guard let imageTag else { return nil }
        guard isAccountProfile else { return .user(id: id, tag: imageTag) }
        return URL(string: imageTag).map { .url($0, expires: nil) }
    }

    /// One of several profiles under one account, which share its token.
    var isAccountProfile: Bool { accountID != nil }

    /// Entering it asks the server for its PIN first.
    var asksServerPIN: Bool { pinLocked == true }

    /// The same entry under the server's current name and picture.
    func renamed(_ name: String, imageTag: String?) -> RememberedUser {
        RememberedUser(id: id, serverID: serverID, name: name, imageTag: imageTag, token: token,
                       addedAt: addedAt, profileToken: profileToken, accountID: accountID, pinLocked: pinLocked)
    }

    /// The same entry with another account token, the profile and everything else unchanged.
    func withToken(_ token: String) -> RememberedUser {
        RememberedUser(id: id, serverID: serverID, name: name, imageTag: imageTag, token: token,
                       addedAt: addedAt, profileToken: profileToken, accountID: accountID, pinLocked: pinLocked)
    }
}
