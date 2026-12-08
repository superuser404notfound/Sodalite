import Foundation

/// `GET /library/metadata/{id}/subtitles`: the server asks its subtitle providers (OpenSubtitles) and
/// answers `Stream` rows that are not on the item yet.
nonisolated struct PlexSubtitleSearchDTO: Decodable, Sendable {
    let streams: [PlexStreamDTO]

    enum CodingKeys: String, CodingKey { case streams = "Stream" }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        streams = c.plexList(PlexStreamDTO.self, forKey: .streams)
    }
}

nonisolated enum PlexSubtitleSearch {
    /// The search menu holds the /B codes of ISO 639-2 for these, and Foundation only knows the /T
    /// ones (`ger` stays `ger`, `deu` becomes `de`).
    private static let bibliographicToTerminologic = [
        "ger": "deu", "fre": "fra", "cze": "ces", "dut": "nld", "gre": "ell", "rum": "ron", "chi": "zho",
    ]

    static func twoLetterLanguage(_ code: String) -> String {
        let lowered = code.trimmingCharacters(in: .whitespaces).lowercased()
        return SiloSubtitleEncoding.bcp47(fromISO639_2: bibliographicToTerminologic[lowered] ?? lowered)
    }

    static func searchRequest(itemID: String, language: String) -> PlexRequest {
        PlexRequest("/library/metadata/\(itemID)/subtitles", query: [
            URLQueryItem(name: "language", value: twoLetterLanguage(language)),
            URLQueryItem(name: "hearingImpaired", value: "0"),
            URLQueryItem(name: "forced", value: "0"),
        ])
    }

    /// The answer's `key` is the provider result the server holds for a short while, and the PUT
    /// names it back together with what the search said about it.
    static func downloadRequest(itemID: String, payload: [String: String]) -> PlexRequest? {
        guard let key = payload["key"], !key.isEmpty else { return nil }
        let names = ["key", "codec", "language", "hearingImpaired", "forced", "providerTitle"]
        return PlexRequest(.put, "/library/metadata/\(itemID)/subtitles",
                           query: names.map { URLQueryItem(name: $0, value: payload[$0] ?? "") })
    }

    static func candidates(_ answer: PlexSubtitleSearchDTO) -> [RemoteSubtitleCandidate] {
        answer.streams.compactMap { stream in
            guard let key = PlexMapping.nonEmpty(stream.key) else { return nil }
            let codec = PlexMapping.nonEmpty(stream.codec) ?? ""
            let language = PlexMapping.nonEmpty(stream.languageCode) ?? PlexMapping.nonEmpty(stream.languageTag) ?? ""
            let provider = PlexMapping.nonEmpty(stream.providerTitle)
            let payload: [String: String] = [
                "key": key,
                "codec": codec,
                "language": language,
                "hearingImpaired": stream.hearingImpaired == true ? "1" : "0",
                "forced": stream.forced == true ? "1" : "0",
                "providerTitle": provider ?? "",
            ]
            return RemoteSubtitleCandidate(
                id: key, provider: provider, name: PlexMapping.nonEmpty(stream.title), format: PlexMapping.nonEmpty(codec),
                language: PlexMapping.nonEmpty(language), downloads: nil, isHashMatch: false, comment: nil,
                downloadPayload: payload)
        }
    }

    /// The external subtitle the download added: the one in the version that was not there before.
    /// Without a "before" (the detail had aged out of the cache) the newest one in the candidate's
    /// language, since stream ids only grow.
    static func newTrack(in detail: PlexMetadataDTO, versionID: String, knownStreamIDs: Set<Int>?,
                         language: String?) -> MediaTrack? {
        let media = detail.media.first { $0.id == versionID } ?? detail.media.first
        let external = (media?.parts ?? []).flatMap(\.streams).filter { $0.streamType == 3 && $0.key != nil }
        let fresh: [PlexStreamDTO]
        if let knownStreamIDs {
            fresh = external.filter { $0.id.map { !knownStreamIDs.contains($0) } ?? false }
        } else {
            fresh = external.filter { language == nil || $0.languageCode == language }
        }
        return fresh.max { ($0.id ?? 0) < ($1.id ?? 0) }.flatMap(PlexMapping.track)
    }

    static func subtitleStreamIDs(in detail: PlexMetadataDTO) -> Set<Int> {
        Set(detail.media.flatMap(\.parts).flatMap(\.streams).filter { $0.streamType == 3 }.compactMap(\.id))
    }
}
