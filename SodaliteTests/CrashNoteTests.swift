import Foundation
import Testing
@testable import Sodalite

/// The file `CrashNote` leaves behind, as the next launch reads it. The handlers themselves end the process,
/// so they are not armed here.
struct CrashNoteTests {
    private func file(_ text: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("crash-\(UUID().uuidString).txt")
        try Data(text.utf8).write(to: url)
        return url
    }

    @Test func aCrashIsReadOnceAndTheFileIsGone() throws {
        let url = try file("Sodalite 1.2.0 (20) | load address 0x1\nsignal 05\n0  Sodalite  0x2\n")
        #expect(CrashNote.takeLines(at: url).count == 3)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(CrashNote.takeLines(at: url).isEmpty)
    }

    @Test func aRunWithoutACrashLeavesNothing() throws {
        let url = try file("Sodalite 1.2.0 (20) | load address 0x1\n")
        #expect(CrashNote.takeLines(at: url).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test @MainActor func aCrashGoesIntoTheLogRedacted() async throws {
        let url = try file("header\nexception X: https://host.example/a?api_key=secret123456\n")
        let tap = LogTap()
        LogTap.noteLastCrash(from: url, into: tap)
        for _ in 0..<100 where tap.lines.count < 2 { await Task.yield(); try await Task.sleep(for: .milliseconds(5)) }
        #expect(tap.lines.count == 2)
        #expect(tap.lines.allSatisfy { $0.contains("[Crash] last run:") && !$0.contains("secret123456") })
    }
}
