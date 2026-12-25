import Testing
import Foundation
import AetherEngine
@testable import Sodalite

@MainActor
struct MultiviewSessionTests {
    @MainActor
    final class Journal {
        var entries: [String] = []
    }

    private func channel(_ id: String) -> Channel {
        Channel(id: id, name: id, channelNumber: nil, currentProgram: nil)
    }

    private func makeVM(_ channel: Channel, engine: AetherEngine, role: SharedOutputRole) -> PlayerViewModel {
        let recording = RecordingPlaybackService()
        return PlayerViewModel(
            item: MediaItem(liveChannel: channel, program: nil),
            startFromBeginning: true,
            playbackService: recording,
            userID: "user",
            preferences: PlaybackPreferences(store: UserDefaults(suiteName: "test.multiview.\(UUID())")!),
            isLiveSession: true, liveChannel: channel, livePlayback: recording,
            engine: engine, sharedOutputRole: role)
    }

    private func makeSession(
        audioFollowDelay: Duration = .milliseconds(300),
        retune: @escaping (PlayerViewModel) async -> Void = { await $0.retuneLiveStream() },
        suspend: @escaping @MainActor @Sendable (PlayerViewModel) async -> Void = { await $0.releaseLiveSessionForSuspension(waitingForTeardownUpTo: 18) },
        park: @escaping @MainActor @Sendable (PlayerViewModel) async -> Bool = { await $0.parkHiddenLiveTile() }
    ) throws -> MultiviewSession {
        try makeSessionAndPool(audioFollowDelay: audioFollowDelay, retune: retune, suspend: suspend, park: park).session
    }

    private func makeSessionAndPool(
        audioFollowDelay: Duration = .milliseconds(300),
        retune: @escaping (PlayerViewModel) async -> Void = { await $0.retuneLiveStream() },
        suspend: @escaping @MainActor @Sendable (PlayerViewModel) async -> Void = { await $0.releaseLiveSessionForSuspension(waitingForTeardownUpTo: 18) },
        park: @escaping @MainActor @Sendable (PlayerViewModel) async -> Bool = { await $0.parkHiddenLiveTile() }
    ) throws -> (session: MultiviewSession, pool: MultiviewEnginePool) {
        let pool = MultiviewEnginePool(primary: try AetherEngine(), make: { try AetherEngine() })
        let first = makeVM(channel("c1"), engine: pool.primary, role: .primary)
        let session = MultiviewSession(
            first: first, channel: channel("c1"), pool: pool,
            makeTileVM: { [self] channel, engine in makeVM(channel, engine: engine, role: .primary) },
            audioFollowDelay: audioFollowDelay, retune: retune, suspend: suspend, park: park)
        return (session, pool)
    }

    @Test("the first tile keeps playing and is audible")
    func firstTileAudible() throws {
        let session = try makeSession()
        #expect(session.tiles.count == 1)
        let first = try #require(session.tiles.first)
        #expect(session.audibleTileID == first.id)
        #expect(first.viewModel.player.volume == 1)
        #expect(first.viewModel.isMultiviewTile)
        #expect(first.viewModel.didStopPlayback == false)
    }

    @Test("an added tile plays muted on its own secondary engine")
    func addedTileMutedSecondary() throws {
        let session = try makeSession()
        try session.add(channel("c2"))
        #expect(session.tiles.count == 2)
        let tile = session.tiles[1]
        #expect(tile.viewModel.player !== session.tiles[0].viewModel.player)
        #expect(tile.viewModel.sharedOutputRole == .secondary)
        #expect(tile.viewModel.isMultiviewTile == true)
        #expect(tile.viewModel.player.volume == 0)
        #expect(session.tiles[0].viewModel.player.volume == 1)
    }

    @Test("no more than four tiles")
    func capsAtFour() throws {
        let session = try makeSession()
        try session.add(channel("c2"))
        try session.add(channel("c3"))
        try session.add(channel("c4"))
        #expect(session.tiles.count == 4)
        #expect(session.canAddTile == false)
        #expect(throws: MultiviewError.self) { try session.add(channel("c5")) }
        #expect(session.tiles.count == 4)
    }

    @Test("removing a tile stops it and leaves the others playing")
    func removeStopsTileAndKeepsOthers() throws {
        let session = try makeSession()
        try session.add(channel("c2"))
        let t1 = session.tiles[0]
        let t2 = session.tiles[1]
        session.remove(t2.id)
        #expect(t2.viewModel.didStopPlayback == true)
        #expect(t1.viewModel.didStopPlayback == false)
        #expect(session.tiles.count == 1)
        #expect(session.shouldEnd == true)
    }

    @Test("a failed tile is stopped when removed")
    func failedTileIsStoppedOnRemove() throws {
        let session = try makeSession()
        try session.add(channel("c2"))
        let t2 = session.tiles[1]
        t2.viewModel.tileRefusal = .tunerUnavailable
        session.remove(t2.id)
        #expect(t2.viewModel.didStopPlayback == true)
        #expect(session.tiles.map(\.id).contains(t2.id) == false)
    }

    @Test("removing the audible tile moves the audio to the first remaining tile")
    func removeAudibleMovesAudio() throws {
        let session = try makeSession()
        try session.add(channel("c2"))
        try session.add(channel("c3"))
        let t1 = session.tiles[0]
        let t2 = session.tiles[1]
        let t3 = session.tiles[2]
        session.setAudible(t2.id)
        #expect(t2.viewModel.player.volume == 1)
        session.remove(t2.id)
        #expect(session.audibleTileID == t1.id)
        #expect(t1.viewModel.player.volume == 1)
        #expect(t3.viewModel.player.volume == 0)
    }

    @Test("audio follows focus only after it rests")
    func audioFollowsFocusAfterRest() async throws {
        let session = try makeSession(audioFollowDelay: .milliseconds(200))
        try session.add(channel("c2"))
        try session.add(channel("c3"))
        let t1 = session.tiles[0]
        let t2 = session.tiles[1]
        let t3 = session.tiles[2]
        session.focusDidMove(to: t2.id)
        try await Task.sleep(for: .milliseconds(20))
        #expect(session.audibleTileID == t1.id)
        session.focusDidMove(to: t3.id)
        // Polled, a busy main actor runs the 200 ms timer late.
        for _ in 0 ..< 500 where session.audibleTileID != t3.id {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(session.audibleTileID == t3.id)
        #expect(t1.viewModel.player.volume == 0)
        #expect(t2.viewModel.player.volume == 0)
        #expect(t3.viewModel.player.volume == 1)
    }

    @Test("end returns the audible tile, promoted, and stops the rest")
    func endReturnsAudibleSurvivorWithoutStoppingIt() throws {
        let session = try makeSession()
        try session.add(channel("c2"))
        try session.add(channel("c3"))
        let t1 = session.tiles[0]
        let t2 = session.tiles[1]
        let t3 = session.tiles[2]
        session.setAudible(t2.id)
        let survivor = try #require(session.end())
        #expect(survivor === t2.viewModel)
        #expect(survivor.didStopPlayback == false)
        #expect(survivor.sharedOutputRole == .primary)
        #expect(survivor.isMultiviewTile == false)
        #expect(t1.viewModel.didStopPlayback == true)
        #expect(t3.viewModel.didStopPlayback == true)
        #expect(session.tiles.isEmpty)
    }

    @Test("ending on a slot 1 survivor leaves the app engine audible for whatever plays on it next")
    func endLeavesEveryEngineAudible() throws {
        let (session, pool) = try makeSessionAndPool()
        try session.add(channel("c2"))
        let t2 = session.tiles[1]
        session.setAudible(t2.id)
        #expect(pool.primary.volume == 0)
        let survivor = try #require(session.end())
        #expect(survivor === t2.viewModel)
        #expect(pool.primary.volume == 1)
        #expect(survivor.player.volume == 1)
    }

    @Test("a muted tile that is removed leaves its engine audible")
    func removeLeavesEngineAudible() throws {
        let session = try makeSession()
        try session.add(channel("c2"))
        let t2 = session.tiles[1]
        #expect(t2.viewModel.player.volume == 0)
        session.remove(t2.id)
        #expect(t2.viewModel.player.volume == 1)
    }

    @Test("stopping every tile leaves every engine audible")
    func stopAllLeavesEveryEngineAudible() throws {
        let (session, pool) = try makeSessionAndPool()
        try session.add(channel("c2"))
        try session.add(channel("c3"))
        session.setAudible(session.tiles[2].id)
        let engines = session.tiles.map(\.viewModel.player)
        #expect(engines.filter { $0.volume == 0 }.count == 2)
        session.stopAll()
        #expect(engines.allSatisfy { $0.volume == 1 })
        #expect(pool.primary.volume == 1)
    }

    @Test("ending twice is safe and the second end has nothing to return")
    func endTwiceIsSafe() throws {
        let session = try makeSession()
        try session.add(channel("c2"))
        #expect(session.end() != nil)
        #expect(session.end() == nil)
        #expect(session.tiles.isEmpty)
    }

    @Test("a tile removed before its launch runs never loads")
    func removedBeforeLaunchNeverLoads() async throws {
        let session = try makeSession()
        try session.add(channel("c2"))
        let t2 = session.tiles[1]
        session.remove(t2.id)
        try await Task.sleep(for: .milliseconds(50))
        let service = try #require(t2.viewModel.playbackService as? RecordingPlaybackService)
        #expect(t2.viewModel.didStopPlayback == true)
        #expect(service.livePlaybackInfoRequests.isEmpty)
        #expect(service.playbackInfoRequests.isEmpty)
    }

    @Test("replacing a channel stops the old tile and starts the new one on the same engine")
    func replaceKeepsSlotEngine() throws {
        let session = try makeSession()
        try session.add(channel("c2"))
        let old = session.tiles[1]
        session.setAudible(old.id)
        try session.replace(old.id, with: channel("c9"))
        let new = session.tiles[1]
        #expect(old.viewModel.didStopPlayback == true)
        #expect(new.id == old.id)
        #expect(new.slot == old.slot)
        #expect(new.channel.id == "c9")
        #expect(new.viewModel !== old.viewModel)
        #expect(new.viewModel.player === old.viewModel.player)
        #expect(new.viewModel.liveChannel?.id == "c9")
        #expect(new.viewModel.isMultiviewTile == true)
        #expect(new.viewModel.sharedOutputRole == .secondary)
        #expect(session.audibleTileID == old.id)
        #expect(new.viewModel.player.volume == 1)
        #expect(session.tiles.count == 2)
    }

    @Test("channels already on a tile are reported for the picker to hide")
    func channelsOnTiles() throws {
        let session = try makeSession()
        try session.add(channel("c2"))
        try session.add(channel("c3"))
        #expect(session.channelsOnTiles() == ["c1", "c2", "c3"])
        session.remove(session.tiles[1].id)
        #expect(session.channelsOnTiles() == ["c1", "c3"])
    }

    @Test("on return every tile retunes, audible first, one after another")
    func resumeRetunesAudibleFirstSequentially() async throws {
        let journal = Journal()
        let session = try makeSession(retune: { vm in
            let id = vm.liveChannel?.id ?? "?"
            journal.entries.append("start:\(id)")
            try? await Task.sleep(for: .milliseconds(5))
            journal.entries.append("end:\(id)")
        })
        try session.add(channel("c2"))
        try session.add(channel("c3"))
        session.setAudible(session.tiles[1].id)
        await session.resumeAll()
        #expect(journal.entries == ["start:c2", "end:c2", "start:c1", "end:c1", "start:c3", "end:c3"])
    }

    @Test("on leaving the foreground every tile is suspended, all at once, within one call")
    func suspendAllCoversEveryTile() async throws {
        let journal = Journal()
        let session = try makeSession(suspend: { vm in
            let id = vm.liveChannel?.id ?? "?"
            journal.entries.append("start:\(id)")
            try? await Task.sleep(for: .milliseconds(20))
            journal.entries.append("end:\(id)")
        })
        try session.add(channel("c2"))
        try session.add(channel("c3"))
        await session.suspendAll()
        #expect(Set(journal.entries) == ["start:c1", "end:c1", "start:c2", "end:c2", "start:c3", "end:c3"])
        // Concurrent: every suspension starts before the first one finishes.
        #expect(journal.entries.prefix(3).allSatisfy { $0.hasPrefix("start:") })
    }

    @Test("a long full screen parks every other tile once, and the grid retunes exactly those")
    func parkHiddenThenUnpark() async throws {
        let journal = Journal()
        let session = try makeSession(
            retune: { vm in journal.entries.append("retune:\(vm.liveChannel?.id ?? "?")") },
            park: { vm in journal.entries.append("park:\(vm.liveChannel?.id ?? "?")"); return true })
        try session.add(channel("c2"))
        try session.add(channel("c3"))
        let visible = session.tiles[1].id
        await session.parkHidden(except: visible)
        await session.parkHidden(except: visible)
        #expect(journal.entries == ["park:c1", "park:c3"])
        #expect(session.parkedTileIDs == [session.tiles[0].id, session.tiles[2].id])
        journal.entries = []
        await session.unparkAll()
        #expect(journal.entries == ["retune:c1", "retune:c3"])
        #expect(session.parkedTileIDs.isEmpty)
    }

    @Test("a parked tile that is removed or replaced is not retuned later")
    func removedParkedTileIsForgotten() async throws {
        let journal = Journal()
        let session = try makeSession(
            retune: { vm in journal.entries.append("retune:\(vm.liveChannel?.id ?? "?")") },
            park: { _ in true })
        try session.add(channel("c2"))
        try session.add(channel("c3"))
        await session.parkHidden(except: session.tiles[0].id)
        session.remove(session.tiles[1].id)
        try session.replace(session.tiles[1].id, with: channel("c4"))
        await session.unparkAll()
        #expect(journal.entries.isEmpty)
    }

    @Test("a survivor on a pool engine keeps its slot when multiview is entered again")
    func reentryKeepsTheSurvivorsSlot() throws {
        let pool = MultiviewEnginePool(primary: try AetherEngine(), make: { try AetherEngine() })
        let slotTwo = try pool.engine(forSlot: 2)
        let first = makeVM(channel("c1"), engine: slotTwo, role: .primary)
        let session = MultiviewSession(
            first: first, channel: channel("c1"), pool: pool,
            makeTileVM: { [self] channel, engine in makeVM(channel, engine: engine, role: .primary) })
        try session.add(channel("c2"))
        try session.add(channel("c3"))
        try session.add(channel("c4"))
        #expect(session.tiles[0].slot == 2)
        #expect(session.tiles.dropFirst().allSatisfy { $0.slot != 2 })
        let engines = session.tiles.map { ObjectIdentifier($0.viewModel.player) }
        #expect(Set(engines).count == 4)
    }

    @Test("a tile zapped in its full screen is reported on its new channel")
    func channelsOnTilesFollowTheViewModel() throws {
        let session = try makeSession()
        try session.add(channel("c2"))
        session.tiles[1].viewModel.resetLiveSessionState(switchingTo: channel("c9"))
        #expect(session.channelsOnTiles() == ["c1", "c9"])
    }
    @Test("a tile that kept its stream is not parked, so the grid does not retune it")
    func parkOnlyCountsTilesThatReleasedTheirTuner() async throws {
        let journal = Journal()
        let session = try makeSession(
            retune: { vm in journal.entries.append("retune:\(vm.liveChannel?.id ?? "?")") },
            park: { vm in vm.liveChannel?.id == "c3" })
        try session.add(channel("c2"))
        try session.add(channel("c3"))
        await session.parkHidden(except: session.tiles[1].id)
        #expect(session.parkedTileIDs == [session.tiles[2].id])
        await session.unparkAll()
        #expect(journal.entries == ["retune:c3"])
    }

    @Test("ending on a survivor that was parked brings its tuner back")
    func endRetunesAParkedSurvivor() async throws {
        let journal = Journal()
        let session = try makeSession(
            retune: { vm in journal.entries.append("retune:\(vm.liveChannel?.id ?? "?")") },
            park: { _ in true })
        try session.add(channel("c2"))
        await session.parkHidden(except: session.tiles[0].id)
        session.setAudible(session.tiles[1].id)
        let survivor = try #require(session.end())
        for _ in 0..<100 where journal.entries.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(journal.entries == ["retune:c2"])
        #expect(survivor.liveChannel?.id == "c2")
        #expect(session.parkedTileIDs.isEmpty)
    }

    @Test("a tile added or replaced is seeded with the grid's lineup instead of paging its own")
    func tilesShareTheLineup() throws {
        let session = try makeSession()
        let lineup = LiveChannelLineup(channels: [channel("c1"), channel("c2"), channel("c3")])
        session.sharedLineup = lineup
        try session.add(channel("c2"))
        #expect(session.tiles[1].viewModel.zapLineup == lineup)
        try session.replace(session.tiles[1].id, with: channel("c3"))
        #expect(session.tiles[1].viewModel.zapLineup == lineup)
        // The first tile had none of its own and takes the shared one.
        #expect(session.tiles[0].viewModel.zapLineup == lineup)
    }
}

@MainActor
struct MultiviewEnginePoolTests {
    @Test("slot 0 is the app engine, the others are made once with a tag and kept")
    func slots() throws {
        let primary = try AetherEngine()
        var made = 0
        let pool = MultiviewEnginePool(primary: primary, make: { made += 1; return try AetherEngine() })
        #expect(try pool.engine(forSlot: 0) === primary)
        let second = try pool.engine(forSlot: 1)
        #expect(second !== primary)
        #expect(second.logTag == "tile2")
        #expect(second.deactivatesAudioSessionOnStop == true)
        #expect(try pool.engine(forSlot: 1) === second)
        #expect(made == 1)
    }

    @Test("an engine's slot is found by identity, an unknown engine has none")
    func slotOfEngine() throws {
        let primary = try AetherEngine()
        let pool = MultiviewEnginePool(primary: primary, make: { try AetherEngine() })
        let third = try pool.engine(forSlot: 3)
        #expect(pool.slot(of: primary) == 0)
        #expect(pool.slot(of: third) == 3)
        #expect(pool.slot(of: try AetherEngine()) == nil)
    }
}

@MainActor
struct LiveRetuneTileRefusalTests {
    @Test("a retune clears what the previous tune left behind")
    func retuneResetsStaleRefusal() async {
        let channel = Channel(id: "c1", name: "c1", channelNumber: nil, currentProgram: nil)
        let recording = RecordingPlaybackService()
        let vm = PlayerViewModel(
            item: MediaItem(liveChannel: channel, program: nil),
            startFromBeginning: true,
            playbackService: recording,
            userID: "user",
            preferences: PlaybackPreferences(store: UserDefaults(suiteName: "test.multiview.retune.\(UUID())")!),
            isLiveSession: true, liveChannel: channel, livePlayback: recording,
            engine: try? AetherEngine(), sharedOutputRole: .secondary)
        vm.isMultiviewTile = true
        vm.lastIngestError = .playlistUnreachable(status: 403)
        vm.tileRefusal = .providerLimit(status: 403)
        await vm.retuneLiveStream()
        #expect(vm.lastIngestError == nil)
        #expect(vm.tileRefusal == nil)
        #expect(vm.lastTunerOpenError != nil)
    }

}
