import Foundation

/// The jobs behind the camera the Cast & Crew row names. Servers word them freely ("Screenplay",
/// "Novel", an empty role), so the row shows its own translated word instead of theirs.
enum CrewJob: Hashable, CaseIterable {
    case creator, director, writer, originalWork, producer

    /// `kind` is the server's credit type or TMDB's job, `role` what Jellyfin adds to a "Writer" credit.
    init?(kind: String?, role: String? = nil) {
        switch kind?.lowercased() {
        case "creator": self = .creator
        case "director": self = .director
        case "writer": self = Self.isOriginalWork(role) ? .originalWork : .writer
        case "screenplay", "teleplay", "story", "screenstory", "co-writer": self = .writer
        case "producer", "executive producer": self = .producer
        case let kind where Self.isOriginalWork(kind): self = .originalWork
        default: return nil
        }
    }

    private static func isOriginalWork(_ job: String?) -> Bool {
        guard let job = job?.lowercased() else { return false }
        return ["novel", "book", "short story", "comic book", "graphic novel", "characters", "original story",
                "theatre play", "musical", "author"].contains(job)
    }

    var label: String {
        switch self {
        case .creator: String(localized: "detail.crew.creator")
        case .director: String(localized: "detail.crew.director")
        case .writer: String(localized: "detail.crew.writer")
        case .originalWork: String(localized: "detail.crew.originalWork")
        case .producer: String(localized: "detail.crew.producer")
        }
    }
}

/// One credit on its way into the Cast & Crew row; `job` is nil for the cast.
struct CastCredit {
    let member: CastMember
    let job: CrewJob?
}

extension CastMember {
    static let rowLimit = 50
    /// How many people of one job stand in front of the cast. The rest follow behind it.
    static let leadLimit = 6

    /// Creator, director and writer first, then the cast in the server's order, producers last.
    /// Jellyfin lists 15 actors before the director, so a row in its order hid the crew behind them.
    static func row(from credits: [CastCredit]) -> [CastMember] {
        var seen: Set<String> = []
        let credits = credits.filter { credit in
            guard let job = credit.job else { return true }
            return seen.insert("\(job) \(credit.member.id)").inserted
        }
        var lead: [CastMember] = []
        var overflow: [CastMember] = []
        for job in [CrewJob.creator, .director, .writer, .originalWork] {
            let people = credits.filter { $0.job == job }.map(\.member)
            lead += people.prefix(leadLimit)
            overflow += people.dropFirst(leadLimit)
        }
        let cast = credits.filter { $0.job == nil }.map(\.member)
        let producers = credits.filter { $0.job == .producer }.map(\.member)
        return Array((lead + cast + overflow + producers).mergingDuplicatePeople().prefix(rowLimit))
    }
}
