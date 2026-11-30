import Foundation

/// `SubtitleSearchResult`. Silo's `language` is BCP 47, and the download wants it back as written.
nonisolated struct SiloSubtitleResultDTO: Decodable, Sendable {
    let id: String
    let provider: String?
    let language: String?
    let releaseName: String?
    let format: String?
    let score: Double?
    let downloads: Int?
    let hearingImpaired: Bool?
}

/// `SubtitleSearchResults`.
nonisolated struct SiloSubtitleSearchDTO: Decodable, Sendable {
    let results: SiloList<SiloSubtitleResultDTO>?
}

/// `StoredSubtitle`.
nonisolated struct SiloStoredSubtitleDTO: Decodable, Sendable {
    let id: SiloFlexibleID
    let language: String?
    let format: String?
    let releaseName: String?
    let hearingImpaired: Bool?
}

/// `StoredSubtitles` (`GET subtitles/{media_file_id}`).
nonisolated struct SiloStoredSubtitlesDTO: Decodable, Sendable {
    let subtitles: SiloList<SiloStoredSubtitleDTO>?
}

/// A stored subtitle in the menu. Its index is its Silo id above this base, a space of its own: the
/// watch answer numbers embedded streams (single digits to a few hundred) and the plan numbers its
/// inventory by ordinal, and a stored row must never be mistaken for either. The delete and the
/// sidecar lookup read the id back out of the index, and nothing else.
nonisolated enum SiloStoredSubtitleIndex {
    static let base = 2_000_000

    static func index(forStoredID id: String) -> Int? {
        Int(id).flatMap { $0 >= 0 && $0 < Int.max - base ? base + $0 : nil }
    }

    static func storedID(forIndex index: Int) -> String? {
        index >= base ? String(index - base) : nil
    }

    static func track(_ row: SiloStoredSubtitleDTO) -> MediaTrack? {
        guard let index = index(forStoredID: row.id.value) else { return nil }
        let codec = SiloMapping.nonEmpty(row.format)
        let name = SiloMapping.nonEmpty(row.releaseName)
        return MediaTrack(index: index, kind: .subtitle, codec: codec, language: SiloMapping.nonEmpty(row.language),
                          displayTitle: name, title: name, isExternal: true, isHearingImpaired: row.hearingImpaired)
    }
}

/// `SubtitleDownloadResult`.
nonisolated struct SiloSubtitleDownloadDTO: Decodable, Sendable {
    let subtitle: SiloStoredSubtitleDTO
}

nonisolated struct SiloSubtitleSearchBody: Encodable, Sendable {
    let mediaFileId: String
    let languages: [String]
}

/// `SubtitleDownloadBody`. Every key is required, and the result is sent back as the search gave it.
nonisolated struct SiloSubtitleDownloadBody: Encodable, Sendable {
    let mediaFileId: String
    let provider: String
    let subtitleId: String
    let language: String
    let releaseName: String
    let score: Double
    let hearingImpaired: Bool
}

nonisolated enum SiloSubtitleEncoding {
    static func searchRequest(_ body: SiloSubtitleSearchBody) -> SiloRequest {
        SiloRequest(.post, "subtitles/search", body: body, scope: .profile)
    }

    /// Not retryable on the server (each call contacts the provider), so no replay is built in.
    static func downloadRequest(_ body: SiloSubtitleDownloadBody) -> SiloRequest {
        SiloRequest(.post, "subtitles/download", body: body, scope: .profile, timeout: 60)
    }

    static func storedListRequest(fileID: String) -> SiloRequest {
        SiloRequest("subtitles/\(fileID)", scope: .profile)
    }

    static func metadataRequest(storedID: String) -> SiloRequest {
        SiloRequest("subtitles/stored/\(storedID)/metadata", scope: .profile)
    }

    static func deleteRequest(storedID: String, etag: String) -> SiloRequest {
        var request = SiloRequest(.delete, "subtitles/stored/\(storedID)", scope: .profile)
        request.headers["If-Match"] = etag
        return request
    }

    /// Silo wants BCP 47, the player holds ISO 639-2. Foundation knows the pairs; a code it cannot
    /// shorten goes out as it is, which Silo accepts as an alias (`eng`).
    static func bcp47(fromISO639_2 code: String) -> String {
        let trimmed = code.trimmingCharacters(in: .whitespaces).lowercased()
        guard trimmed.count == 3 else { return trimmed }
        return Locale.LanguageCode(trimmed).identifier(.alpha2) ?? trimmed
    }

    /// The three-letter code the menu shows, when Foundation has one.
    static func iso639_2(fromBCP47 tag: String) -> String {
        let base = tag.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? tag
        guard base.count == 2 else { return base }
        return Locale.LanguageCode(base.lowercased()).identifier(.alpha3) ?? base
    }
}

extension SiloPlaybackService {
    var subtitleDownloadNeedsNewSession: Bool { true }

    func searchRemoteSubtitles(itemID: String, versionID: String, language: String) async throws -> [RemoteSubtitleCandidate] {
        let body = SiloSubtitleSearchBody(mediaFileId: versionID,
                                          languages: [SiloSubtitleEncoding.bcp47(fromISO639_2: language)])
        let answer = try await client.send(SiloSubtitleEncoding.searchRequest(body), as: SiloSubtitleSearchDTO.self)
        return (answer.results?.values ?? []).map { result in
            var payload: [String: String] = ["subtitle_id": result.id]
            payload["provider"] = result.provider ?? ""
            payload["language"] = result.language ?? ""
            payload["release_name"] = result.releaseName ?? ""
            payload["score"] = String(result.score ?? 0)
            payload["hearing_impaired"] = result.hearingImpaired == true ? "true" : "false"
            return RemoteSubtitleCandidate(
                id: result.id, provider: result.provider, name: result.releaseName, format: result.format,
                language: result.language.map(SiloSubtitleEncoding.iso639_2(fromBCP47:)),
                downloads: result.downloads, isHashMatch: false, comment: nil, downloadPayload: payload)
        }
    }

    func downloadRemoteSubtitle(itemID: String, versionID: String, candidate: RemoteSubtitleCandidate) async throws -> MediaTrack? {
        let payload = candidate.downloadPayload
        guard let provider = payload["provider"], !provider.isEmpty,
              let language = payload["language"], !language.isEmpty else { throw BackendFeatureUnavailable() }
        let body = SiloSubtitleDownloadBody(
            mediaFileId: versionID, provider: provider, subtitleId: payload["subtitle_id"] ?? candidate.id,
            language: language, releaseName: payload["release_name"] ?? "",
            score: Double(payload["score"] ?? "") ?? 0, hearingImpaired: payload["hearing_impaired"] == "true")
        let stored = try await client.send(SiloSubtitleEncoding.downloadRequest(body), as: SiloSubtitleDownloadDTO.self)
        return SiloStoredSubtitleIndex.track(stored.subtitle)
    }

    /// Only a subtitle Silo stored (downloaded or uploaded) can go, and only for its uploader or an
    /// admin. The menu names one by its stored id (`SiloStoredSubtitleIndex`); any other index, an
    /// embedded track's included, answers unsupported without a request, as does the 403 of someone
    /// else's upload.
    func deleteSubtitle(itemID: String, index: Int) async throws {
        guard let storedID = SiloStoredSubtitleIndex.storedID(forIndex: index) else { throw BackendFeatureUnavailable() }
        do {
            let (_, etag) = try await client.sendWithETag(
                SiloSubtitleEncoding.metadataRequest(storedID: storedID), as: SiloStoredSubtitleDTO.self)
            guard let etag else { throw BackendFeatureUnavailable() }
            do {
                try await client.send(SiloSubtitleEncoding.deleteRequest(storedID: storedID, etag: etag))
            } catch let problem as SiloProblem where problem.status == 412 {
                // The row changed between the read and the delete (a sync, a retiming). One more look.
                let (_, fresh) = try await client.sendWithETag(
                    SiloSubtitleEncoding.metadataRequest(storedID: storedID), as: SiloStoredSubtitleDTO.self)
                guard let fresh else { throw problem }
                try await client.send(SiloSubtitleEncoding.deleteRequest(storedID: storedID, etag: fresh))
            }
        } catch let problem as SiloProblem where problem.status == 403 {
            throw BackendFeatureUnavailable()
        }
    }

    /// The stored subtitles of a file as menu tracks. A failed read has none: the offer must not fail
    /// for a list that only adds to the menu.
    func storedSubtitleTracks(fileID: String) async -> [MediaTrack] {
        guard let answer = try? await client.send(SiloSubtitleEncoding.storedListRequest(fileID: fileID),
                                                  as: SiloStoredSubtitlesDTO.self) else { return [] }
        return (answer.subtitles?.values ?? []).compactMap(SiloStoredSubtitleIndex.track)
    }
}
