import Foundation

/// Whether an iOS or tvOS build was provisioned for the iCloud container, read from the
/// provisioning profile embedded in the app.
///
/// A device build signed by a free Personal Team cannot carry the iCloud capability, and
/// `CKContainer(identifier:)` traps rather than throws without it, so such a build died on
/// launch (#274). The entitlements a device build may use are listed in its
/// `embedded.mobileprovision`, a CMS-signed plist whose XML body can be cut out between
/// `<?xml` and `</plist>` without decoding the signature.
///
/// No profile (a simulator build, or an App Store build, which has it stripped) and a profile
/// that cannot be read both count as entitled: that is how every build behaved before, and
/// those builds are signed with the entitlement. Only a readable profile that leaves the
/// container out turns sync off.
nonisolated enum CloudKitEntitlement {
    static let containersKey = "com.apple.developer.icloud-container-identifiers"

    static func isGranted(containerID: String, embeddedProfile: Data?) -> Bool {
        guard let embeddedProfile,
              let entitlements = entitlements(inProfile: embeddedProfile)
        else { return true }
        return lists(containerID, in: entitlements[containersKey])
    }

    /// Whether an entitlement value names the container. Shared with the macOS check, which reads
    /// the same key from the running task.
    static func lists(_ containerID: String, in value: Any?) -> Bool {
        switch value {
        case let containers as [String]: containers.contains(containerID)
        case let container as String: container == containerID
        default: false
        }
    }

    /// The `Entitlements` dictionary of a provisioning profile, or nil when the data holds no
    /// readable plist with one.
    static func entitlements(inProfile data: Data) -> [String: Any]? {
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.upperBound..<data.endIndex),
              let plist = try? PropertyListSerialization.propertyList(
                  from: data.subdata(in: start.lowerBound..<end.upperBound), format: nil
              ) as? [String: Any]
        else { return nil }
        return plist["Entitlements"] as? [String: Any]
    }

    /// The running app's embedded profile, nil when it has none.
    static func embeddedProfile(in bundle: Bundle = .main) -> Data? {
        bundle.url(forResource: "embedded", withExtension: "mobileprovision")
            .flatMap { try? Data(contentsOf: $0) }
    }
}
