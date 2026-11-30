import Foundation

/// A Home row the server composes itself. `title` is the server's own text, already in the
/// viewer's language.
nonisolated struct ServerSection: Sendable, Hashable, Codable {
    let id: String
    let title: String
}
