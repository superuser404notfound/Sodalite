import Foundation
import Testing
@testable import Sodalite

@Suite("CloudKit entitlement from the embedded provisioning profile")
struct CloudKitEntitlementTests {
    private let container = "iCloud.de.superuser404.Sodalite"

    /// A provisioning profile as it sits on disk: the XML plist wrapped in CMS bytes, which
    /// are not valid UTF-8 and may contain `<` on their own.
    private func profile(entitlements: String) -> Data {
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>AppIDName</key><string>Sodalite</string>
            <key>Entitlements</key>
            <dict>
                <key>application-identifier</key><string>ABCDE12345.de.superuser404.Sodalite</string>
                \(entitlements)
            </dict>
            <key>TeamName</key><string>Personal Team</string>
        </dict>
        </plist>
        """
        return Data([0x30, 0x82, 0x3C, 0xFF, 0x06, 0x09]) + Data(plist.utf8) + Data([0xA0, 0x82, 0x3C, 0x00, 0xFE])
    }

    private let iCloudEntitlements = """
    <key>com.apple.developer.icloud-container-identifiers</key>
    <array><string>iCloud.de.superuser404.Sodalite</string></array>
    """

    @Test("a profile that lists the container grants it")
    func listedContainerIsGranted() {
        #expect(CloudKitEntitlement.isGranted(containerID: container, embeddedProfile: profile(entitlements: iCloudEntitlements)))
    }

    @Test("a Personal Team profile without iCloud does not grant it")
    func personalTeamProfileIsNotGranted() {
        let data = profile(entitlements: "<key>get-task-allow</key><true/>")
        #expect(!CloudKitEntitlement.isGranted(containerID: container, embeddedProfile: data))
    }

    @Test("a profile for another container does not grant this one")
    func otherContainerIsNotGranted() {
        let data = profile(entitlements: """
        <key>com.apple.developer.icloud-container-identifiers</key>
        <array><string>iCloud.com.example.Other</string></array>
        """)
        #expect(!CloudKitEntitlement.isGranted(containerID: container, embeddedProfile: data))
    }

    @Test("an empty container list does not grant it")
    func emptyListIsNotGranted() {
        let data = profile(entitlements: """
        <key>com.apple.developer.icloud-container-identifiers</key><array/>
        """)
        #expect(!CloudKitEntitlement.isGranted(containerID: container, embeddedProfile: data))
    }

    @Test("no embedded profile (simulator, App Store) keeps sync allowed")
    func missingProfileIsGranted() {
        #expect(CloudKitEntitlement.isGranted(containerID: container, embeddedProfile: nil))
    }

    @Test("a profile that cannot be read keeps sync allowed")
    func unreadableProfileIsGranted() {
        #expect(CloudKitEntitlement.isGranted(containerID: container, embeddedProfile: Data([0x30, 0x82, 0x00])))
        #expect(CloudKitEntitlement.isGranted(containerID: container, embeddedProfile: Data("<?xml truncated".utf8)))
    }

    @Test("a plist without an Entitlements dictionary is read as no profile")
    func profileWithoutEntitlementsIsGranted() {
        let plist = Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict><key>TeamName</key><string>Personal Team</string></dict></plist>
        """.utf8)
        #expect(CloudKitEntitlement.entitlements(inProfile: plist) == nil)
        #expect(CloudKitEntitlement.isGranted(containerID: container, embeddedProfile: plist))
    }

    @Test("the profile is read from embedded.mobileprovision in the bundle")
    func embeddedProfileIsFoundInBundle() throws {
        let fm = FileManager.default
        let empty = fm.temporaryDirectory.appendingPathComponent("entitlement-\(UUID().uuidString).bundle")
        let signed = fm.temporaryDirectory.appendingPathComponent("entitlement-\(UUID().uuidString).bundle")
        try fm.createDirectory(at: empty, withIntermediateDirectories: true)
        try fm.createDirectory(at: signed, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: empty); try? fm.removeItem(at: signed) }
        let data = profile(entitlements: iCloudEntitlements)
        try data.write(to: signed.appendingPathComponent("embedded.mobileprovision"))

        #expect(CloudKitEntitlement.embeddedProfile(in: try #require(Bundle(url: empty))) == nil)
        #expect(CloudKitEntitlement.embeddedProfile(in: try #require(Bundle(url: signed))) == data)
    }

    @Test("an entitlement value names the container as a list or a single string")
    func valueMatching() {
        #expect(CloudKitEntitlement.lists(container, in: [container]))
        #expect(CloudKitEntitlement.lists(container, in: container))
        #expect(!CloudKitEntitlement.lists(container, in: ["iCloud.com.example.Other"]))
        #expect(!CloudKitEntitlement.lists(container, in: nil))
    }

    @Test("the entitlements are cut out of the CMS envelope")
    func entitlementsAreExtracted() throws {
        let entitlements = try #require(CloudKitEntitlement.entitlements(inProfile: profile(entitlements: iCloudEntitlements)))
        #expect(entitlements["application-identifier"] as? String == "ABCDE12345.de.superuser404.Sodalite")
        #expect(entitlements[CloudKitEntitlement.containersKey] as? [String] == [container])
    }
}
