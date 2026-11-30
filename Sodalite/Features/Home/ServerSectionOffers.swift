import Foundation

/// What each server lists as its own Home sections. A server that did not answer is left out of
/// the result, so reconciliation keeps its rows instead of retiring them.
enum ServerSectionOffers {
    static func fetch(_ sources: [HomeSource], secondaryDeadline: Duration) async -> [String: [ServerSection]] {
        let outcomes = await SourceFanOut.collect(sources, deadline: secondaryDeadline) { source in
            try await source.libraryService.serverSections()
        }
        var offered: [String: [ServerSection]] = [:]
        for (source, outcome) in zip(sources, outcomes) {
            if case .value(let sections) = outcome { offered[source.serverID] = sections }
        }
        return offered
    }

    /// Row ids a Customize list may show: the sections a server listed just now.
    static func rowIDs(_ offered: [String: [ServerSection]]) -> Set<String> {
        Set(offered.flatMap { owner, sections in
            sections.map { HomeRowConfig.serverSectionRowID(owner: owner, section: $0.id) }
        })
    }
}
