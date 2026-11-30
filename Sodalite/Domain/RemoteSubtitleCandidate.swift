import Foundation

/// One subtitle a server's provider offers for an item, before anything is downloaded.
nonisolated struct RemoteSubtitleCandidate: Sendable, Identifiable, Equatable {
    /// Provider-scoped id, handed back to the backend to download. Not a plain number, can contain slashes.
    let id: String
    let provider: String?
    let name: String?
    let format: String?
    /// Three-letter language code.
    let language: String?
    let downloads: Int?
    let isHashMatch: Bool
    let comment: String?
    /// What the backend needs back to download this result, opaque to everything else. Jellyfin
    /// needs only `id`, Silo wants the provider's whole answer.
    var downloadPayload: [String: String] = [:]
}
