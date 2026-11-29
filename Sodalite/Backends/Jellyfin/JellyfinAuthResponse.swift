import Foundation

struct JellyfinAuthResponse: Codable, Sendable {
    let user: JellyfinUserDTO
    let accessToken: String
    let serverID: String

    enum CodingKeys: String, CodingKey {
        case user = "User"
        case accessToken = "AccessToken"
        case serverID = "ServerId"
    }
}

extension JellyfinAuthResponse {
    var signedInUser: SignedInUser { SignedInUser(user: user.toProfile(), accessToken: accessToken) }
}
