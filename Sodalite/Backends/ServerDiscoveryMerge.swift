import Foundation

/// Several local-network scans as one list: Jellyfin's UDP broadcast and Silo's mDNS browse run
/// at once, and the stream ends when the last of them does.
nonisolated final class MergedServerDiscovery: JellyfinServerDiscoveryProtocol {
    private let sources: [any JellyfinServerDiscoveryProtocol]

    init(_ sources: [any JellyfinServerDiscoveryProtocol]) {
        self.sources = sources
    }

    func discover() -> AsyncStream<DiscoveredServer> {
        let sources = self.sources
        return AsyncStream { continuation in
            let task = Task {
                // The protocol's requirement is main-actor isolated under the module's default
                // isolation, even where a conformer is nonisolated, so the call has to hop there.
                let streams = await MainActor.run { sources.map { $0.discover() } }
                await withTaskGroup(of: Void.self) { group in
                    for stream in streams {
                        group.addTask {
                            for await server in stream { continuation.yield(server) }
                        }
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
