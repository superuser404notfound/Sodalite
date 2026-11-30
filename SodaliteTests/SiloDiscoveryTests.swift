import Testing
import Foundation
@testable import Sodalite

/// mDNS discovery of Silo servers, against a fake browser: the local Silo listens on loopback,
/// where it advertises nothing.
@MainActor
struct SiloDiscoveryTests {
    private nonisolated struct FakeBrowser: SiloAdvertBrowsing {
        let adverts: [SiloAdvert]
        func browse() -> AsyncStream<SiloAdvert> {
            AsyncStream { continuation in
                for advert in adverts { continuation.yield(advert) }
                continuation.finish()
            }
        }
    }

    /// Answers `detect` with a fixed id per address and counts the calls.
    private nonisolated final class FakeDetect: @unchecked Sendable {
        private let lock = NSLock()
        private var calls: [URL] = []
        let ids: [URL: String]
        init(ids: [URL: String]) { self.ids = ids }

        var asked: [URL] { lock.withLock { calls } }

        var detect: @Sendable (URL) async -> DiscoveredSilo? {
            { [self] url in
                lock.withLock { calls.append(url) }
                guard let id = ids[url] else { return nil }
                return DiscoveredSilo(serverID: id, name: "Living Room", version: "f87aae6a",
                                      contractDigest: "d822", baseURL: url)
            }
        }
    }

    private func collect(_ discovery: SiloDiscovery) async -> [DiscoveredServer] {
        var found: [DiscoveredServer] = []
        for await server in discovery.discover() { found.append(server) }
        return found
    }

    private let en0 = URL(string: "http://192.168.1.50:8080")!
    private let en1 = URL(string: "http://10.0.0.50:8080")!
    private let id = "10ccca5f-ccb4-4f5c-9120-4f4a4eb983ee"

    @Test("an advert whose address answers as another server is dropped")
    func mdnsEntryNeedsMatchingIdentity() async {
        let detect = FakeDetect(ids: [en0: "99999999-0000-0000-0000-000000000000"])
        let discovery = SiloDiscovery(
            browser: FakeBrowser(adverts: [SiloAdvert(txtID: id, name: "Silo", address: en0)]),
            detect: detect.detect)

        let found = await collect(discovery)

        #expect(found.isEmpty)
        #expect(detect.asked == [en0])
    }

    @Test("an advert without a TXT id is never probed")
    func mdnsEntryWithoutIDIsIgnored() async {
        let detect = FakeDetect(ids: [en0: id])
        let discovery = SiloDiscovery(
            browser: FakeBrowser(adverts: [SiloAdvert(txtID: nil, name: "Silo", address: en0)]),
            detect: detect.detect)

        #expect(await collect(discovery).isEmpty)
        #expect(detect.asked.isEmpty)
    }

    @Test("one server on two interfaces is one row")
    func mdnsGroupsInterfacesByID() async {
        let detect = FakeDetect(ids: [en0: id, en1: id])
        let discovery = SiloDiscovery(
            browser: FakeBrowser(adverts: [
                SiloAdvert(txtID: id, name: "Silo", address: en0),
                SiloAdvert(txtID: id.uppercased(), name: "Silo (2)", address: en1),
            ]),
            detect: detect.detect)

        let found = await collect(discovery)

        #expect(found.count == 1)
        #expect(found.first?.id == id)
        #expect(found.first?.backend == .silo)
        #expect(found.first?.name == "Living Room")
        #expect(found.first?.address == en0)
    }

    @Test("an interface that does not answer gives way to the next one of the same id")
    func mdnsTriesTheNextInterfaceOfAnID() async {
        let detect = FakeDetect(ids: [en1: id])
        let discovery = SiloDiscovery(
            browser: FakeBrowser(adverts: [
                SiloAdvert(txtID: id, name: "Silo", address: en0),
                SiloAdvert(txtID: id, name: "Silo", address: en1),
            ]),
            detect: detect.detect)

        let found = await collect(discovery)

        #expect(found.map(\.address) == [en1])
        #expect(Set(detect.asked) == [en0, en1])
    }

    @Test("a confirmation that never answers is cut off at the cap, and the scan ends")
    func mdnsConfirmationIsTimeCapped() async {
        let stalled: SiloDiscovery.Detect = { _ in
            try? await Task.sleep(for: .seconds(60))
            return nil
        }
        let discovery = SiloDiscovery(
            browser: FakeBrowser(adverts: [SiloAdvert(txtID: id, name: "Silo", address: en0)]),
            detect: stalled,
            confirmationCap: .milliseconds(100))

        let started = ContinuousClock.now
        let found = await collect(discovery)

        #expect(found.isEmpty)
        #expect(started.duration(to: .now) < .seconds(5))
        #expect(SiloDiscovery.confirmationCap == .seconds(ServerProbe.identityPatience))
    }
}
