import Foundation
import Testing
@testable import Sodalite

/// Sodalite#119: the server list and the launch picker draw the remembered profiles of every known
/// server, while `ArtworkService` answers for the ACTIVE session. Avatars
/// on any other server were therefore requested from the active host under an id it does not know,
/// answered 404, and fell back to initials. These pin that the explicit variant addresses the server
/// it is handed and that the convenience one still follows the active session.
struct UserProfileImageURLTests {
    private func service(base: String?, token: String?) -> ArtworkService {
        ArtworkService(
            baseURLProvider: { base.flatMap(URL.init(string:)) },
            accessTokenProvider: { token }
        )
    }

    private func query(_ url: URL?, _ name: String) -> String? {
        guard let url, let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return nil }
        return components.queryItems?.first { $0.name == name }?.value
    }

    /// The whole defect in one assertion: an avatar on another server must not be requested from the
    /// active host. It goes without a token, which only a session's own host may receive.
    @Test func theExplicitVariantAddressesTheServerItIsHanded() {
        let url = service(base: "https://active.example", token: "activeToken")
            .userProfileImageURL(.user(id: "u1", tag: "t1"), baseURL: URL(string: "https://other.example")!)

        #expect(url?.host() == "other.example")
        #expect(url?.path() == "/Users/u1/Images/Primary")
        #expect(query(url, "tag") == "t1")
        #expect(query(url, "api_key") == nil)
        #expect(query(url, "ApiKey") == nil)
    }

    /// The explicit variant goes without a token even when it is handed the ACTIVE host, because the
    /// profiles it draws may belong to a session nothing proved yet.
    @Test func theExplicitVariantDoesNotCarryTheActiveToken() {
        let url = service(base: "https://active.example", token: "activeToken")
            .userProfileImageURL(.user(id: "u1", tag: "t1"), baseURL: URL(string: "https://active.example")!)

        #expect(url?.host() == "active.example")
        #expect(url?.absoluteString.contains("activeToken") == false)
        #expect(query(url, "api_key") == nil)
    }

    /// No avatar on the server means no tag, and the UI wants nil so it can draw initials rather
    /// than a request that cannot succeed.
    @Test func aProfileWithoutAnAvatarResolvesToNothing() {
        let url = service(base: "https://active.example", token: "activeToken")
            .userProfileImageURL(nil, baseURL: URL(string: "https://other.example")!)

        #expect(url == nil)
    }

    /// A reference without a tag answers nil, exactly as the old call with `tag: nil` did.
    @Test func aUserReferenceWithoutATagResolvesToNothing() {
        let url = service(base: "https://active.example", token: "activeToken")
            .userProfileImageURL(.user(id: "u1", tag: nil), baseURL: URL(string: "https://other.example")!)

        #expect(url == nil)
    }

    /// The active-session call sites (Settings header, the active-user badge, the login flow) keep
    /// following the client's own providers.
    @Test func theConvenienceVariantFollowsTheActiveSession() {
        let url = service(base: "https://active.example", token: "activeToken")
            .userProfileImageURL(.user(id: "u1", tag: "t1"))

        #expect(url?.host() == "active.example")
        #expect(query(url, "api_key") == "activeToken")
    }

    /// Nothing to build against before a session exists.
    @Test func theConvenienceVariantIsNilWithoutABaseURL() {
        #expect(service(base: nil, token: "t").userProfileImageURL(.user(id: "u1", tag: "t1")) == nil)
    }
}
