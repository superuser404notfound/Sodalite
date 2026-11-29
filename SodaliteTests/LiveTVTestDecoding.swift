import Foundation
@testable import Sodalite

/// Live TV tests keep their Jellyfin JSON and read it the way the service does: through the DTO and
/// its mapping into the Domain type.
extension JSONDecoder {
    func decode(_ type: Channel.Type, from data: Data) throws -> Channel {
        try decode(JellyfinChannelDTO.self, from: data).toChannel()
    }

    func decode(_ type: Program.Type, from data: Data) throws -> Program {
        try decode(JellyfinProgramDTO.self, from: data).toProgram()
    }
}
