import Testing
import Foundation
@testable import Sodalite

/// The account-policy gates read off `/Users/Me`'s Policy block.
struct UserProfilePermissionsTests {

    func user(policy: String?) throws -> UserProfile {
        let policyJSON = policy.map { #", "Policy": {"IsAdministrator": false, "EnableContentDeletion": false\#($0)}"# } ?? ""
        let json = #"{"Id": "u", "Name": "N", "ServerId": "s"\#(policyJSON)}"#
        return try JSONDecoder().decode(JellyfinUserDTO.self, from: Data(json.utf8)).toProfile()
    }

    // MARK: - seesWholeLibrary (audit 2026-09-25 CL-3)

    /// A 404 on a known item id is proof of deletion only for a user who could have seen the item.
    @Test func anUnrestrictedPolicySeesTheWholeLibrary() throws {
        let u = try user(policy: #", "EnableAllFolders": true, "MaxParentalRating": null, "BlockedTags": [], "AllowedTags": [], "BlockUnratedItems": []"#)
        #expect(u.seesWholeLibrary)
    }

    @Test(arguments: [
        #", "EnableAllFolders": false"#,
        #", "EnableAllFolders": true, "MaxParentalRating": 12"#,
        #", "EnableAllFolders": true, "BlockedTags": ["adult"]"#,
        #", "EnableAllFolders": true, "AllowedTags": ["kids"]"#,
        #", "EnableAllFolders": true, "BlockUnratedItems": ["Movie"]"#,
    ])
    func anyRestrictionMeansA404ProvesNothing(fields: String) throws {
        #expect(try user(policy: fields).seesWholeLibrary == false)
    }

    /// The keychain stub carries no policy until the first /Users/Me, and an older server may omit a field.
    @Test func anUnknownPolicyIsTreatedAsRestricted() throws {
        #expect(try user(policy: nil).seesWholeLibrary == false)
        #expect(try user(policy: "").seesWholeLibrary == false)
    }

    // MARK: - canTranscodeAudio (Sodalite#100)

    /// Without the grant Jellyfin copies the audio under any TranscodingUrl (`TryStreamCopy`).
    @Test func audioTranscodingFollowsThePolicy() throws {
        #expect(try user(policy: #", "EnableAudioPlaybackTranscoding": false"#).canTranscodeAudio == false)
        #expect(try user(policy: #", "EnableAudioPlaybackTranscoding": true"#).canTranscodeAudio)
        #expect(try user(policy: nil).canTranscodeAudio)
        #expect(try user(policy: "").canTranscodeAudio)
    }

    // MARK: - canTranscodeVideo (Sodalite#202)

    /// Without the grant Jellyfin copies the video under every rung, so no cap is ever applied.
    @Test func videoTranscodingFollowsThePolicy() throws {
        #expect(try user(policy: #", "EnableVideoPlaybackTranscoding": false"#).canTranscodeVideo == false)
        #expect(try user(policy: #", "EnableVideoPlaybackTranscoding": true"#).canTranscodeVideo)
    }

    /// Unknown is the server default, so the rungs stay offered until the policy says otherwise.
    @Test func anUnknownPolicyMayTranscodeVideo() throws {
        #expect(try user(policy: nil).canTranscodeVideo)
        #expect(try user(policy: "").canTranscodeVideo)
    }
}

extension UserProfilePermissionsTests {

    // MARK: - canManageLiveTv (audit 2026-09-25 LTV-5)

    /// Jellyfin's timer endpoints check EnableLiveTvManagement with no administrator shortcut.
    @Test func liveTvManagementFollowsItsOwnFlag() throws {
        #expect(try user(policy: #", "EnableLiveTvManagement": true"#).canManageLiveTv)
        #expect(try user(policy: #", "EnableLiveTvManagement": false"#).canManageLiveTv == false)
        #expect(try user(policy: "").canManageLiveTv == false)
        #expect(try user(policy: nil).canManageLiveTv == false)
    }
}

extension UserProfilePermissionsTests {

    // MARK: - Sparse Policy blocks (TestFlight feedback 2026-10-21)

    /// A server that leaves a grant out of Policy must still let the user log in; the grant reads as withheld.
    @Test func aPolicyMissingItsGrantsStillDecodes() throws {
        let json = #"{"Id": "u", "Name": "N", "ServerId": "s", "Policy": {"EnableAllFolders": true}}"#
        let u = try JSONDecoder().decode(JellyfinUserDTO.self, from: Data(json.utf8)).toProfile()
        #expect(u.permissions?.isAdministrator == false)
        #expect(u.canDeleteContent == false)
        #expect(u.permissions?.allFolders == true)
    }
}

/// The mapping from a server's user JSON to the neutral profile.
struct UserProfileMappingTests {

    private func profile(_ json: String) throws -> UserProfile {
        try JSONDecoder().decode(JellyfinUserDTO.self, from: Data(json.utf8)).toProfile()
    }

    @Test func policyMapsToPermissions() throws {
        let p = try profile(#"""
        {"Id":"u","Name":"N","ServerId":"s","HasPassword":true,"PrimaryImageTag":"tag",
         "Policy":{"IsAdministrator":false,"EnableContentDeletion":true,"EnableLiveTvManagement":true,
         "EnableAllFolders":false,"MaxParentalRating":12,"BlockedTags":["a"],"AllowedTags":["b"],
         "BlockUnratedItems":["Movie"],"EnableVideoPlaybackTranscoding":false,"EnableAudioPlaybackTranscoding":false}}
        """#)
        #expect(p.id == "u" && p.name == "N" && p.serverID == "s")
        #expect(p.hasPassword == true)
        #expect(p.avatar?.tag == "tag")
        #expect(p.permissions == ProfilePermissions(
            isAdministrator: false, canDeleteContent: true, canManageLiveTv: true,
            canTranscodeVideo: false, canTranscodeAudio: false, allFolders: false,
            maxParentalRating: 12, blockedTags: ["a"], allowedTags: ["b"], blocksUnrated: ["Movie"]))
    }

    @Test func anAdministratorMayDeleteWithoutTheFlag() throws {
        let p = try profile(#"{"Id":"u","Name":"N","ServerId":"s","Policy":{"IsAdministrator":true,"EnableContentDeletion":false}}"#)
        #expect(p.canDeleteContent)
        #expect(p.canManageLiveTv == false)
    }

    @Test func missingPolicyKeepsTodaysDefaults() throws {
        let p = try profile(#"{"Id":"u","Name":"N","ServerId":"s"}"#)
        #expect(p.permissions == nil)
        #expect(p.canDeleteContent == false)
        #expect(p.canManageLiveTv == false)
        #expect(p.canTranscodeVideo)
        #expect(p.canTranscodeAudio)
        #expect(p.seesWholeLibrary == false)
    }

    @Test func missingFieldInPolicyReadsAsNotGranted() throws {
        let p = try profile(#"{"Id":"u","Name":"N","ServerId":"s","Policy":{"IsAdministrator":false}}"#)
        #expect(p.canDeleteContent == false)
        #expect(p.canManageLiveTv == false)
        #expect(p.canTranscodeVideo)
        #expect(p.permissions?.blockedTags == [])
    }
}
