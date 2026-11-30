import Foundation

/// Whether a server offers downloads to the account signed in on it.
nonisolated enum DownloadAvailability: Sendable, Equatable {
    case offered
    /// The server has downloads, this account may not use them. A tap answers with the same refusal
    /// a server's own 403 would.
    case notAllowed
    /// The server has downloads switched off, so nothing offers one.
    case off

    var showsAction: Bool { self != .off }
}
