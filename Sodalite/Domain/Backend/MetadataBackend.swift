import Foundation

/// Correcting an item's metadata on the server: edit its fields, match it to another title
/// (Identify), or have the server fetch it again. Every call needs the server's admin right for
/// metadata (`ProfilePermissions.canEditMetadata`); the server refuses the rest.
@MainActor
protocol MetadataBackend {
    /// The item's values as the server stores them, read fresh past any cache.
    func editableMetadata(userID: String, itemID: String) async throws -> EditableMetadata
    /// Writes the fields that differ from `original` and locks them, so the next refresh keeps the
    /// hand edit. Fields left alone are not sent.
    func saveMetadata(userID: String, itemID: String, from original: MetadataDraft, to edited: MetadataDraft) async throws
    /// Whether the editor opens for this kind of item on this server. Silo curates movies, shows,
    /// seasons and episodes only; an extra or a trailer has nothing to edit there.
    func canEdit(_ kind: MediaKind) -> Bool
    /// Whether a year can be removed. Silo reads a missing year as "keep", so there the editor asks
    /// for one instead of pretending the year went.
    var canClearYear: Bool { get }
    /// Whether Apply can be told to replace the item's artwork. Silo picks the artwork of a new match
    /// by its own rules, so there the editor shows no switch.
    var offersImageReplacement: Bool { get }
    /// Whether Identify works for this kind of item on this server.
    func canIdentify(_ kind: MediaKind) -> Bool
    /// The titles the server's providers offer for a name and an optional year.
    func identifyCandidates(itemID: String, kind: MediaKind, name: String, year: Int?) async throws -> [MetadataMatch]
    /// Matches the item to `match` and fetches its metadata. Answers the item's id afterwards,
    /// which differs from `itemID` where the server keys items by their match (Silo).
    func applyMatch(_ match: MetadataMatch, itemID: String, replacesImages: Bool) async throws -> String
    /// Queues a fresh fetch from the providers. The server runs it in the background, so the new
    /// values can land a few seconds after this returns.
    func refreshMetadata(itemID: String, mode: MetadataRefreshMode) async throws
}
