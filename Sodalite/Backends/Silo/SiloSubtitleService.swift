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

/// `StoredSubtitle`, as far as a delete needs it.
nonisolated struct SiloStoredSubtitleDTO: Decodable, Sendable {
    let id: SiloFlexibleID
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

    func downloadRemoteSubtitle(itemID: String, versionID: String, candidate: RemoteSubtitleCandidate) async throws {
        let payload = candidate.downloadPayload
        guard let provider = payload["provider"], !provider.isEmpty,
              let language = payload["language"], !language.isEmpty else { throw BackendFeatureUnavailable() }
        let body = SiloSubtitleDownloadBody(
            mediaFileId: versionID, provider: provider, subtitleId: payload["subtitle_id"] ?? candidate.id,
            language: language, releaseName: payload["release_name"] ?? "",
            score: Double(payload["score"] ?? "") ?? 0, hearingImpaired: payload["hearing_impaired"] == "true")
        _ = try await client.send(SiloSubtitleEncoding.downloadRequest(body), as: SiloSubtitleDownloadDTO.self)
    }

    /// Only a subtitle Silo stored (downloaded or uploaded) can go, and only for its uploader or an
    /// admin. Anything else, an embedded track included, has no stored id and answers unsupported, as
    /// does the 403 of someone else's upload.
    func deleteSubtitle(itemID: String, index: Int) async throws {
        guard let session = ledger.newest(itemID: itemID),
              let row = session.subtitles.first(where: {
                  $0.storedSubtitleId != nil && ($0.combinedIndex == index || $0.streamIndex == index)
              }), let storedID = row.storedSubtitleId?.value else { throw BackendFeatureUnavailable() }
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
}
