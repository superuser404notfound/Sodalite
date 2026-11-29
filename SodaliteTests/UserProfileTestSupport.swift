import Foundation
@testable import Sodalite

extension JSONDecoder {
    /// Tests build profiles from the JSON a Jellyfin server sends, which keeps them honest about the wire shape.
    func decode(_ type: UserProfile.Type, from data: Data) throws -> UserProfile {
        try decode(JellyfinUserDTO.self, from: data).toProfile()
    }
}
