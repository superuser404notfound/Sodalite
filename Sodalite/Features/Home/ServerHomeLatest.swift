import Foundation

/// Which libraries each server's own Home shows a Latest row for, keyed by library id. A library
/// of a server that has no such setting, or did not answer, is left out, so the layout falls back
/// to its own rule for it.
enum ServerHomeLatest {
    static func fetch(
        _ sources: [HomeSource], libraries: [MediaLibrary], secondaryDeadline: Duration
    ) async -> [String: Bool] {
        let outcomes = await SourceFanOut.collect(sources, deadline: secondaryDeadline) { source in
            try await source.libraryService.latestExcludedLibraryIDs(userID: source.userID)
        }
        var excludedByServer: [String: Set<String>] = [:]
        for (source, outcome) in zip(sources, outcomes) {
            if case .value(let excluded?) = outcome { excludedByServer[source.serverID] = excluded }
        }
        return shown(libraries, excludedByServer: excludedByServer, fallbackServerID: sources.first?.serverID)
    }

    static func shown(
        _ libraries: [MediaLibrary], excludedByServer: [String: Set<String>], fallbackServerID: String?
    ) -> [String: Bool] {
        let normalized = excludedByServer.mapValues { Set($0.map(key)) }
        var result: [String: Bool] = [:]
        for library in libraries {
            guard let serverID = library.serverID ?? fallbackServerID,
                  let excluded = normalized[serverID] else { continue }
            // Two servers can mint the same id for the same path (Sodalite#85), and the row then
            // covers both, so it is on when either server shows it.
            result[library.id] = (result[library.id] ?? false) || !excluded.contains(key(library.id))
        }
        return result
    }

    /// Jellyfin writes view ids without dashes but keeps the settings' GUIDs in whatever form a
    /// client saved them, so both sides compare without dashes or case.
    private static func key(_ id: String) -> String {
        id.replacingOccurrences(of: "-", with: "").lowercased()
    }
}
