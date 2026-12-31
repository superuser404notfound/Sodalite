import Testing
import Foundation
@testable import Sodalite

/// The Cast & Crew row stopped after 15 people while Jellyfin lists 15 actors first, so most films
/// showed neither their director nor their writer.
struct CastRowOrderTests {
    private func credit(_ id: String, _ job: CrewJob? = nil, role: String? = nil) -> CastCredit {
        CastCredit(member: CastMember(id: id, name: id, role: job?.label ?? role, imageURL: nil,
                                      personID: nil, jellyfinPersonID: id), job: job)
    }

    @Test func directorAndWriterStandBeforeFifteenActors() {
        let actors = (1...15).map { credit("a\($0)") }
        let row = CastMember.row(from: actors + [credit("d", .director), credit("w", .writer), credit("p", .producer)])
        #expect(row.map(\.id) == ["d", "w"] + (1...15).map { "a\($0)" } + ["p"])
    }

    @Test func someoneWhoDirectsWritesAndActsIsOneCard() {
        let row = CastMember.row(from: [
            credit("a"), credit("x", role: "Dirk"), credit("x", .director), credit("x", .writer), credit("x", .writer)
        ])
        #expect(row.map(\.id) == ["x", "a"])
        #expect(row[0].role == "\(CrewJob.director.label), \(CrewJob.writer.label), Dirk")
    }

    @Test func manyWritersDoNotPushTheCastAway() {
        let writers = (1...10).map { credit("w\($0)", .writer) }
        let row = CastMember.row(from: writers + [credit("a")])
        #expect(row.map(\.id) == (1...6).map { "w\($0)" } + ["a"] + (7...10).map { "w\($0)" })
    }

    @Test func theRowEndsAtItsLimit() {
        #expect(CastMember.row(from: (1...80).map { credit("a\($0)") }).count == CastMember.rowLimit)
    }

    @Test func jobsAreReadFromEveryServersWording() {
        #expect(CrewJob(kind: "Director") == .director)
        #expect(CrewJob(kind: "director") == .director)
        #expect(CrewJob(kind: "Writer", role: "Screenplay") == .writer)
        #expect(CrewJob(kind: "Writer", role: "") == .writer)
        #expect(CrewJob(kind: "Writer", role: "Novel") == .originalWork)
        #expect(CrewJob(kind: "Novel") == .originalWork)
        #expect(CrewJob(kind: "Creator") == .creator)
        #expect(CrewJob(kind: "Executive Producer") == .producer)
        #expect(CrewJob(kind: "Casting Director") == nil)
        #expect(CrewJob(kind: "Actor", role: "Author") == nil)
        #expect(CrewJob(kind: nil) == nil)
    }

    /// Seerr hands over the whole crew, and a show's creators in a list of their own.
    @Test func seerrCreditsDecodeWithTheirCrew() throws {
        let credits = try JSONDecoder().decode(SeerrCredits.self, from: Data("""
            {"cast":[{"id":1,"name":"A","character":"Hero"}],
             "crew":[{"id":2,"name":"D","job":"Director","department":"Directing"},{"id":3,"name":"E","job":"Editor"}]}
            """.utf8))
        #expect(credits.crew?.compactMap { CrewJob(kind: $0.job) } == [.director])
        let old = try JSONDecoder().decode(SeerrCredits.self, from: Data(#"{"cast":[]}"#.utf8))
        #expect(old.crew == nil)
    }

    /// Plex numbers a person once per job. The ids join, and its filter takes them comma separated.
    @Test func plexJoinsThePersonsIDs() throws {
        let item = try JSONDecoder().decode(PlexMetadataDTO.self, from: Data("""
            {"ratingKey":"1","type":"movie","title":"T",
             "Role":[{"id":5,"tag":"B","tagKey":"kb","role":"Hero"}],
             "Director":[{"id":102,"tag":"A","tagKey":"ka"}],
             "Writer":[{"id":7,"tag":"C"}],
             "Producer":[{"id":152,"tag":"A","tagKey":"ka"}]}
            """.utf8))
        #expect(PlexMapping.people(item).map(\.id) == ["5", "102,152", "7", "102,152"])
    }
}
