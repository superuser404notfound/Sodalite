import Foundation
import os.log
import Security

/// Mirrors the active credentials into the shared keychain access group the TopShelf extension reads. One JSON `Payload` in a single slot, re-mirrored on every login/profile-switch/logout; the keychain itself is per tvOS user under the user-management entitlement. Own service bucket (`…Sodalite.shared`) to keep it separate from the app's primary entries.
enum SharedSessionMirror {
    static let service = "de.superuser404.Sodalite.shared"

    /// JSON shape per slot; keep in sync with the decoder in `SodaliteTopShelf/SharedSession.swift`.
    struct Payload: Codable {
        let serverURL: String
        let userID: String
        let accessToken: String
        /// Set only for an Emby server (Sodalite#51), so a Jellyfin slot stays byte for byte what
        /// older builds of the extension read.
        var isEmby: Bool? = nil
        /// `BackendKind.rawValue`, written only for a backend other than Jellyfin (the same way
        /// `isEmby` is set or absent). A reader that finds none or an unknown name treats the slot
        /// as Jellyfin.
        var backend: String? = nil
        /// Silo: a PIN profile's proof and the install id (`SharedSession`), never the refresh token.
        /// Plex: the install id only.
        var profileToken: String? = nil
        var deviceID: String? = nil
    }

    static func encodedPayload(serverURL: URL, userID: String, accessToken: String,
                               isEmby: Bool, backend: BackendKind,
                               profileToken: String? = nil, deviceID: String? = nil) -> Data? {
        let isSilo = backend == .silo
        let carriesDevice = isSilo || backend == .plex
        let payload = Payload(
            serverURL: serverURL.absoluteString,
            userID: userID,
            accessToken: accessToken,
            isEmby: isEmby ? true : nil,
            backend: backend == .jellyfin ? nil : backend.rawValue,
            profileToken: isSilo ? profileToken : nil,
            deviceID: carriesDevice ? deviceID : nil
        )
        return try? JSONEncoder().encode(payload)
    }

    static func write(serverURL: URL, userID: String, accessToken: String, isEmby: Bool = false,
                      backend: BackendKind = .jellyfin, profileToken: String? = nil, deviceID: String? = nil) {
        guard let data = encodedPayload(serverURL: serverURL, userID: userID, accessToken: accessToken,
                                        isEmby: isEmby, backend: backend,
                                        profileToken: profileToken, deviceID: deviceID) else {
            log.error("SharedSessionMirror.write encode failed slot=\(KeychainKeys.sharedSession, privacy: .public)")
            return
        }
        write(data)
    }

    /// A payload from `encodedPayload`.
    static func write(_ data: Data) {
        // Only tvOS has a Top Shelf to read this. Everywhere else the write would mint a second copy
        // of the access token with no consumer, so take the chance to remove one an earlier build of
        // this app left behind instead.
        #if !os(tvOS)
        clear()
        #else
        save(data, account: KeychainKeys.sharedSession)
        TopShelfRefresher.invalidate()
        #endif
    }

    /// The other servers of a combined Home (Sodalite#218), in a slot of their own so the many
    /// writers of the active session's slot need not know about them. Written only on a change,
    /// since every route probe lands here; nil or no secondaries removes the slot.
    static func writeParticipants(_ participants: ShelfParticipants?) {
        #if !os(tvOS)
        delete(account: ShelfParticipants.slot)
        #else
        let wanted = participants.flatMap { $0.secondaries.isEmpty ? nil : $0 }
        guard wanted != ShelfParticipants.read() else { return }
        if let wanted, let data = try? JSONEncoder().encode(wanted) {
            save(data, account: ShelfParticipants.slot)
        } else {
            delete(account: ShelfParticipants.slot)
        }
        TopShelfRefresher.invalidate()
        #endif
    }

    static func clear() {
        let slot = KeychainKeys.sharedSession
        delete(account: slot)
        delete(account: ShelfParticipants.slot)
        // The extension's own identity check already refuses a foreign cache; this is the
        // tidy-up so a logged-out device carries no library titles in its container.
        TopShelfCachePolicy.delete()
        // Without this the shelf keeps serving the previous profile's cells until tvOS
        // asks again on its own schedule.
        TopShelfRefresher.invalidate()
    }

    /// Wipes every shared-session slot (full logout). Enumerates by `tvOSSession_` account-prefix since SecItem has no prefix match.
    static func clearAll() {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecMatchLimit as String: kSecMatchLimitAll,
            kSecReturnAttributes as String: true,
        ]
        if let group = resolvedAccessGroup {
            query[kSecAttrAccessGroup as String] = group
        }
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let items = result as? [[String: Any]]
        else { return }
        for item in items {
            guard let account = item[kSecAttrAccount as String] as? String,
                  account.hasPrefix("tvOSSession_")
            else { continue }
            delete(account: account)
        }
        TopShelfCachePolicy.delete()
        TopShelfRefresher.invalidate()
    }

    /// Updates in place and adds only when there is nothing to update. Delete-then-add left a
    /// window with no slot at all, and every launch rewrites it during session restore, which is
    /// exactly when tvOS tends to ask the extension for a fresh shelf.
    private static func save(_ data: Data, account: String) {
        var match: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        if let group = resolvedAccessGroup {
            match[kSecAttrAccessGroup as String] = group
        }
        // ThisDeviceOnly, matching KeychainService: this is the same access token, and the reader
        // is an extension on this very device. Without the suffix the item is backup-eligible and
        // the token restores onto a different device, which is more reach than the Top Shelf needs.
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        var status = SecItemUpdate(match as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(match.merging(attributes) { _, new in new } as CFDictionary, nil)
        }
        if status != errSecSuccess {
            log.error("SharedSessionMirror.save failed: status=\(status, privacy: .public) account=\(account, privacy: .public)")
        }
    }

    private static func delete(account: String) {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        if let group = resolvedAccessGroup {
            query[kSecAttrAccessGroup as String] = group
        }
        SecItemDelete(query as CFDictionary)
    }

    /// Materializes `<TeamID>.de.superuser404.Sodalite.shared` at runtime ($(AppIdentifierPrefix) expands only at codesign). Cribs the team prefix off any visible keychain item, and on an empty keychain off a throwaway item added to the default group. Without that second step a fresh install wrote the mirror with no access group, which lands it in the FIRST entitled group (the app's private one) where the extension cannot see it. Caches only a successful probe.
    private static var cachedAccessGroup: String?
    private static var resolvedAccessGroup: String? {
        if let cachedAccessGroup { return cachedAccessGroup }
        guard let prefix = teamPrefix() else {
            log.notice("SharedSessionMirror could not probe team prefix; falling back to default group")
            return nil
        }
        let resolved = prefix + "de.superuser404.Sodalite.shared"
        cachedAccessGroup = resolved
        return resolved
    }

    private static func teamPrefix() -> String? {
        let probe: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecReturnAttributes as String: true,
        ]
        var item: AnyObject?
        if SecItemCopyMatching(probe as CFDictionary, &item) == errSecSuccess,
           let prefix = prefix(of: item) {
            return prefix
        }

        let marker: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service + ".probe",
            kSecAttrAccount as String: "teamPrefix",
        ]
        defer { SecItemDelete(marker as CFDictionary) }
        var added: AnyObject?
        var add = marker
        add[kSecReturnAttributes as String] = true
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        guard SecItemAdd(add as CFDictionary, &added) == errSecSuccess else { return nil }
        return prefix(of: added)
    }

    private static func prefix(of item: AnyObject?) -> String? {
        guard let attrs = item as? [String: Any],
              let group = attrs[kSecAttrAccessGroup as String] as? String,
              let dot = group.firstIndex(of: ".")
        else { return nil }
        return String(group[..<group.index(after: dot)])
    }

    private static let log = Logger(subsystem: "de.superuser404.Sodalite", category: "TopShelfMirror")
}
