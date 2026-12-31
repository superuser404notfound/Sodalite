import AVFoundation
import Testing
@testable import Sodalite

/// AE#1302: a player left behind by a theme song kept the HDMI output from carrying a bitstream.
@Suite("Theme song output")
@MainActor
struct AVThemeSongOutputTests {
    private func wait(until condition: () -> Bool) async throws {
        for _ in 0..<250 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
    }

    private func target(_ id: String) -> ThemeSongTarget {
        ThemeSongTarget(songID: id, url: URL(fileURLWithPath: "/nonexistent-\(id).mp3"))
    }

    @Test("The player is gone once a stopped song has faded out")
    func stopReleasesThePlayer() async throws {
        let output = AVThemeSongOutput(peakVolume: { 0.5 })
        #expect(output.player == nil)
        output.play(target("a"))
        try await wait { output.player != nil }
        weak var player = output.player
        #expect(player != nil)
        output.stop()
        // The player closing and the engine loading both ask for silence.
        output.stop()
        try await wait { output.player == nil }
        #expect(output.player == nil)
        // AVFoundation lets go of it a moment later.
        try await wait { player == nil }
        #expect(player == nil)
    }

    @Test("A song that starts during the fade keeps playing")
    func restartDuringTheFade() async throws {
        let output = AVThemeSongOutput(peakVolume: { 0.5 })
        output.play(target("a"))
        try await wait { output.player != nil }
        output.stop()
        output.play(target("b"))
        try await Task.sleep(for: .seconds(1))
        #expect(output.player?.currentItem != nil)
        #expect(output.currentSongID == "b")
        output.stop()
    }
}
