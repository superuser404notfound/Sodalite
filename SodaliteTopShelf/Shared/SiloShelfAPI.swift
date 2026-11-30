import Foundation
import Synchronization

/// The Silo shelf. Continue Watching and Next Up both come out of one `GET home/sections`, the
/// rule Home's `SiloHomeService` reads them by: in-progress cards of Continue Watching, then its
/// next-up cards and a separate Next Up row when the server is set to `separate`. Kept apart from
/// the app's `SiloClient` for the extension's memory budget, with the same headers.
///
/// No refresh here. The app rewrites the mirror after every refresh, and a 401 fails the read so
/// the feed falls back to its cache, as it does for any server that does not answer.
nonisolated struct SiloShelfAPI: ShelfAPI {
    let session: SharedSession
    let limit: Int
    private let urlSession: URLSession
    private let once = SectionsOnce()

    init(session: SharedSession, limit: Int = TopShelfFeed.rowLimit, urlSession: URLSession? = nil) {
        self.session = session
        self.limit = limit
        self.urlSession = urlSession ?? ShelfAPIs.urlSession(for: session)
    }

    func resume() async throws -> [TopShelfItem] {
        let cards = try await sections().first { $0.sectionType == "continue_watching" }?.cards ?? []
        return Self.playable(cards.filter { $0.itemSource == "in_progress" }, limit: limit)
    }

    func nextUp() async throws -> [TopShelfItem] {
        let all = try await sections()
        let merged = all.first { $0.sectionType == "continue_watching" }?.cards.filter { $0.itemSource == "next_up" } ?? []
        let separate = all.filter { $0.sectionType == "next_up" }.flatMap(\.cards)
        var seen = Set<String>()
        return Self.playable((merged + separate).filter { seen.insert($0.contentId).inserted }, limit: limit)
    }

    /// The shelf draws no Latest row today; see `JellyfinShelfAPI.latest`.
    func latest() async throws -> [TopShelfItem] {
        let cards = try await sections().filter { $0.sectionType?.hasPrefix("recently_added") == true }.flatMap(\.cards)
        return Array(cards.map(\.shelfItem).filter { $0.type != .unknown }.prefix(max(limit, 0)))
    }

    private static func playable(_ cards: [SiloShelfCard], limit: Int) -> [TopShelfItem] {
        Array(cards.map(\.shelfItem).filter { $0.type == .movie || $0.type == .episode }.prefix(max(limit, 0)))
    }

    // MARK: - Wire

    /// The feed asks for both rows at once; they share the one read.
    private func sections() async throws -> [SiloShelfSection] {
        try await once.value { try await fetch() }
    }

    private func fetch() async throws -> [SiloShelfSection] {
        guard let url = SiloArtworkLink.endpoint("home/sections", query: "image_size=medium", on: session.baseURL) else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: url)
        for (name, value) in SiloDeviceHeaders.headers(deviceID: session.deviceID ?? ShelfAPIs.extensionDeviceID) {
            request.setValue(value, forHTTPHeaderField: name)
        }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue(session.userID, forHTTPHeaderField: "X-Profile-Id")
        if let proof = session.profileToken, !proof.isEmpty {
            request.setValue(proof, forHTTPHeaderField: "X-Profile-Token")
        }
        let (data, response) = try await urlSession.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw TopShelfHTTPError(status: http.statusCode)
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(SiloShelfSections.self, from: data).sections
    }
}

nonisolated private final class SectionsOnce: Sendable {
    private let task = Mutex<Task<[SiloShelfSection], Error>?>(nil)

    func value(_ work: @escaping @Sendable () async throws -> [SiloShelfSection]) async throws -> [SiloShelfSection] {
        let running = task.withLock { current in
            if let current { return current }
            let started = Task { try await work() }
            current = started
            return started
        }
        return try await running.value
    }
}

// MARK: - DTOs

nonisolated private struct SiloShelfSections: Decodable {
    let sections: [SiloShelfSection]

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sections = (try? container.decode([Lossy<SiloShelfSection>].self, forKey: .sections))?.compactMap(\.value) ?? []
    }

    private enum CodingKeys: String, CodingKey { case sections }
}

nonisolated private struct SiloShelfSection: Decodable, Sendable {
    let sectionType: String?
    let cards: [SiloShelfCard]

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sectionType = try? container.decodeIfPresent(String.self, forKey: .sectionType)
        cards = (try? container.decode([Lossy<SiloShelfCard>].self, forKey: .items))?.compactMap(\.value) ?? []
    }

    private enum CodingKeys: String, CodingKey { case sectionType, items }
}

/// A card that does not decode drops out alone, as in the app's `SiloList`.
nonisolated private struct Lossy<Element: Decodable>: Decodable {
    let value: Element?
    init(from decoder: Decoder) throws { value = try? Element(from: decoder) }
}

/// The part of a `CatalogItem` card the shelf draws.
nonisolated private struct SiloShelfCard: Decodable, Sendable {
    let contentId: String
    let type: String?
    let title: String?
    let seriesId: String?
    let seriesTitle: String?
    let seasonNumber: Int?
    let episodeNumber: Int?
    let positionSeconds: Double?
    let durationSeconds: Double?
    /// Minutes.
    let runtime: Int?
    let progressUpdatedAt: String?
    let itemSource: String?
    let posterUrl: String?
    let stillUrl: String?
    let backdropUrl: String?
    let thumbUrl: String?
    let seriesBackdropUrl: String?
    let posterIsEpisodeStill: Bool?
    let tmdbId: String?
    let imdbId: String?
    let tvdbId: String?

    var shelfItem: TopShelfItem {
        let kind: TopShelfItemType = switch type {
        case "movie": .movie
        case "episode": .episode
        case "series": .series
        default: .unknown
        }
        let seconds = durationSeconds ?? runtime.map { Double($0) * 60 }
        let ticks = { (value: Double) in Int64((value * 10_000_000).rounded()) }
        let position = positionSeconds.map(ticks)
        var ids: [String: String] = [:]
        if let tmdbId, !tmdbId.isEmpty { ids["Tmdb"] = tmdbId }
        if let imdbId, !imdbId.isEmpty { ids["Imdb"] = imdbId }
        if let tvdbId, !tvdbId.isEmpty { ids["Tvdb"] = tvdbId }
        let still = Self.link(stillUrl) ?? (posterIsEpisodeStill == true ? Self.link(posterUrl) : nil)
        return TopShelfItem(
            id: contentId,
            name: title ?? "",
            type: kind,
            seriesName: seriesTitle,
            seriesId: seriesId,
            parentIndexNumber: seasonNumber,
            indexNumber: episodeNumber,
            imageTags: nil,
            backdropImageTags: nil,
            parentBackdropImageTags: nil,
            parentThumbImageTag: nil,
            parentThumbItemId: nil,
            runTimeTicks: seconds.map(ticks),
            userData: position != nil || progressUpdatedAt != nil
                ? TopShelfUserData(playedPercentage: nil, playbackPositionTicks: position, lastPlayedDate: progressUpdatedAt)
                : nil,
            providerIds: ids.isEmpty ? nil : ids,
            siloArtwork: TopShelfSiloArtwork(
                // An episode's own picture is its still; its poster is the show's unless Silo says otherwise.
                primary: kind == .episode ? still : Self.link(posterUrl),
                thumb: Self.link(thumbUrl),
                backdrop: Self.link(backdropUrl),
                parentBackdrop: Self.link(seriesBackdropUrl)
            )
        )
    }

    /// An empty string is Silo's "show a placeholder".
    private static func link(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        return raw
    }
}

// MARK: - Links

/// Silo's links are relative to the server, so a Silo behind `https://host/silo/` serves
/// `/api/v2/artwork/...` at `/silo/api/v2/artwork/...`. `URL(string:relativeTo:)` would replace the
/// base's path instead. The app's `SiloArtworkResolver` anchors through here too.
nonisolated enum SiloArtworkLink {
    static func anchor(_ relative: URL, on base: URL) -> URL? {
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false),
              let link = URLComponents(string: relative.relativeString)
        else { return nil }
        var basePath = components.percentEncodedPath
        while basePath.hasSuffix("/") { basePath.removeLast() }
        let linkPath = link.percentEncodedPath.hasPrefix("/") ? link.percentEncodedPath : "/" + link.percentEncodedPath
        components.percentEncodedPath = basePath + linkPath
        components.percentEncodedQuery = link.percentEncodedQuery
        components.fragment = nil
        return components.url
    }

    /// A link as Silo wrote it, absolute (presigned storage) or relative to the server.
    static func resolve(_ raw: String, on base: URL) -> URL? {
        guard let url = URL(string: raw) else { return nil }
        return url.scheme != nil ? url : anchor(url, on: base)
    }

    static func endpoint(_ path: String, query: String, on base: URL) -> URL? {
        guard let relative = URL(string: "/api/v2/\(path)?\(query)") else { return nil }
        return anchor(relative, on: base)
    }
}

// MARK: - Cell files

nonisolated private let artworkLog = ShelfLog(category: "SiloShelfArtwork")

/// The extension's side of Silo cell artwork. The app renders cells into `ResumeBarArtwork` files
/// as for any server; until it has, the extension keeps each cell's picture as the bytes it
/// downloads now, while the signed link is fresh. A link handed to the home screen instead goes
/// stale (Silo re-signs every 15 minutes or every day), and a row served from the cache after a
/// 401 would carry one that is already dead. No decode, no composite: the 25 MB ceiling holds a
/// few hundred KB of bytes, not a bitmap.
nonisolated enum SiloShelfArtwork {
    nonisolated private static let deadline: TimeInterval = 4
    nonisolated private static let maxConcurrentDownloads = 4

    nonisolated private enum Event: Sendable {
        case finished(String, URL?)
        case deadline
    }

    /// By item and by the picture's path, never the signature. No progress: the file holds no
    /// bar, the system draws it from `playbackProgress`.
    static func fileName(itemID: String, remote: URL) -> String {
        let ext = remote.pathExtension.isEmpty ? "img" : String(remote.pathExtension.prefix(5))
        return "silo-\(sanitized(itemID))-\(ResumeBarFile.pathDigest(remote)).\(sanitized(ext))"
    }

    static func directory() -> URL? {
        TopShelfCachePolicy.directory()?.appendingPathComponent("SiloShelfArt", isDirectory: true)
    }

    /// Item id to local file for every cell that has one by the deadline. Anything else in the
    /// directory is swept, so it only holds the current shelf.
    static func localize(_ cells: [ResumeBarArtwork.Cell],
                         directory: URL? = directory(),
                         urlSession: URLSession = .shared) async -> [String: URL] {
        guard let directory else { return [:] }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var seen = Set<String>()
        let wanted = cells.filter { seen.insert($0.itemID).inserted }.map {
            (cell: $0, file: directory.appendingPathComponent(fileName(itemID: $0.itemID, remote: $0.remote)))
        }
        defer { sweep(directory, keeping: Set(wanted.map { $0.file.lastPathComponent })) }

        var found: [String: URL] = [:]
        var missing: [(cell: ResumeBarArtwork.Cell, file: URL)] = []
        for entry in wanted {
            if FileManager.default.fileExists(atPath: entry.file.path) {
                found[entry.cell.itemID] = entry.file
            } else {
                missing.append(entry)
            }
        }
        guard !missing.isEmpty else { return found }

        let downloaded = await withTaskGroup(of: Event.self, returning: [String: URL].self) { group in
            group.addTask {
                try? await Task.sleep(for: .seconds(deadline))
                return .deadline
            }
            var next = 0
            var inFlight = 0
            var done: [String: URL] = [:]
            while next < missing.count || inFlight > 0 {
                while next < missing.count, inFlight < maxConcurrentDownloads {
                    let entry = missing[next]
                    group.addTask {
                        .finished(entry.cell.itemID, await save(entry.cell, to: entry.file, urlSession: urlSession) ? entry.file : nil)
                    }
                    next += 1
                    inFlight += 1
                }
                guard let event = await group.next() else { break }
                switch event {
                case .deadline:
                    artworkLog.notice("deadline with \(missing.count - done.count) of \(missing.count) pictures left")
                    group.cancelAll()
                    return done
                case let .finished(itemID, file):
                    inFlight -= 1
                    if let file { done[itemID] = file }
                }
            }
            // Wakes the timer, which the group would otherwise wait out.
            group.cancelAll()
            return done
        }
        return found.merging(downloaded) { current, _ in current }
    }

    /// No credentials: a Silo picture is authorized by its own signature.
    private static func save(_ cell: ResumeBarArtwork.Cell, to file: URL, urlSession: URLSession) async -> Bool {
        var request = URLRequest(url: cell.remote)
        request.timeoutInterval = deadline
        do {
            let (data, response) = try await urlSession.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode), !data.isEmpty else {
                return false
            }
            try data.write(to: file, options: .atomic)
            // The home screen reads it, not us; see `ResumeBarArtwork.persist`.
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
            return true
        } catch {
            artworkLog.notice("picture download failed: \(error.localizedDescription)")
            return false
        }
    }

    /// With nothing to keep the directory goes too, which is what a shelf the app has fully
    /// rendered asks for.
    static func sweep(_ directory: URL? = directory(), keeping live: Set<String>) {
        guard let directory, let entries = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
        for entry in entries where !live.contains(entry) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(entry))
        }
    }

    private static func sanitized(_ value: String) -> String {
        String(value.map { $0.isLetter || $0.isNumber ? $0 : "-" }.prefix(48))
    }
}
