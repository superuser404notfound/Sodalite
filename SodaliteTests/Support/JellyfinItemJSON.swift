import Foundation
@testable import Sodalite

/// An item as the app sees it after a fetch: the Jellyfin JSON decoded the way the backend decodes
/// it, then mapped. Tests that pin behaviour against server JSON keep their JSON and go through here.
func jellyfinItem(_ json: String) throws -> MediaItem {
    try JSONDecoder().decodeJellyfinItem(from: Data(json.utf8))
}

extension JSONDecoder {
    func decodeJellyfinItem(from data: Data) throws -> MediaItem {
        try decode(JellyfinItemDTO.self, from: data).toMediaItem()
    }

    func decodeJellyfinItems(from data: Data) throws -> [MediaItem] {
        try decode([JellyfinItemDTO].self, from: data).map { $0.toMediaItem() }
    }

    func decodeJellyfinItemsResponse(from data: Data) throws -> JellyfinItemsResponse {
        try decode(JellyfinItemsResponseDTO.self, from: data).neutral
    }
}
