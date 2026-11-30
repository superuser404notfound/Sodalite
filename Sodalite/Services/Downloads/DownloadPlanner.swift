import Foundation

/// Pure decisions of a download (Sodalite#81): which route, which URL, which streams, how big.
enum DownloadPlanner {
    /// Kept free on top of the estimate, so a download never fills the device to the last byte.
    static let spaceHeadroom: Int64 = 512 * 1_048_576

    struct Plan: Equatable, Sendable {
        let route: DownloadRoute
        let url: URL
        let expectedBytes: Int64?
        let sidecarStreams: [MediaTrack]
        /// The file as it lands on the device. For a transcode that is only the tracks that survive it.
        let localSource: MediaVersion
        let mediaFileExtension: String

        static func == (lhs: Plan, rhs: Plan) -> Bool {
            lhs.route == rhs.route && lhs.url == rhs.url && lhs.expectedBytes == rhs.expectedBytes
                && lhs.sidecarStreams == rhs.sidecarStreams && lhs.localSource.id == rhs.localSource.id
                && lhs.mediaFileExtension == rhs.mediaFileExtension
        }
    }

    /// `transcodeURL` is the source's transcode on the verified address, built when the plan is made.
    static func plan(itemID: String, source: OfferedSource, transcodeURL: URL?, quality: StreamingQuality,
                     runtime: Duration?, audioStreamIndex: Int?, baseURL: URL) -> Plan {
        let version = source.version
        let streams = version.tracks ?? []
        let isText: (MediaTrack) -> Bool = { $0.kind == .subtitle && !PlayerViewModel.isBitmapSubtitle($0) }

        if quality.bites(sourceBitrate: version.bitrate), source.offersTranscode, let transcodeURL {
            let audio = audioStreamIndex ?? Self.audioStreamIndex(preferredLanguage: nil, streams: streams)
            let kept = streams.filter { $0.kind == .video || ($0.kind == .audio && $0.index == audio) || isText($0) }
            return Plan(route: .transcode, url: strippingToken(transcodeURL),
                        expectedBytes: estimatedBytes(quality: quality, sourceBitrate: version.bitrate,
                                                      sourceSize: version.size, runtime: runtime),
                        sidecarStreams: streams.filter(isText),
                        localSource: version.replacingTracks(kept),
                        mediaFileExtension: "mp4")
        }

        return Plan(route: .original, url: originalURL(itemID: itemID, baseURL: baseURL), expectedBytes: version.size,
                    sidecarStreams: streams.filter { isText($0) && $0.isExternal == true },
                    localSource: version,
                    mediaFileExtension: fileExtension(forContainer: version.container))
    }

    /// A second version is an item of its own, and `Items/{id}/Download` serves only that item's own
    /// file, so a picked version is asked for by its id (Sodalite#200).
    static func originalURL(itemID: String, baseURL: URL) -> URL {
        baseURL.appendingPathComponent("Items").appendingPathComponent(itemID).appendingPathComponent("Download")
    }

    static func estimatedBytes(quality: StreamingQuality, sourceBitrate: Int?, sourceSize: Int64?,
                               runtime: Duration?) -> Int64? {
        guard quality.bites(sourceBitrate: sourceBitrate), let cap = quality.maxStreamingBitrate else { return sourceSize }
        guard let runtime, runtime > .zero else { return nil }
        // Whole seconds, truncated.
        return Int64(cap / 8) * runtime.components.seconds
    }

    static func refusesForSpace(estimate: Int64?, available: Int64?) -> Bool {
        guard let estimate, let available else { return false }
        return estimate + spaceHeadroom > available
    }

    static func failure(forStatus status: Int) -> DownloadFailure? {
        switch status {
        case 200..<300: nil
        case 401: .unauthorized
        case 400, 403: .notAllowed
        default: .server
        }
    }

    /// A write that ran out of disk arrives as a URL error with the POSIX or Cocoa cause underneath.
    nonisolated static func isDiskFull(_ error: NSError) -> Bool {
        if (error.domain == NSPOSIXErrorDomain && error.code == Int(ENOSPC))
            || (error.domain == NSCocoaErrorDomain && error.code == NSFileWriteOutOfSpaceError) { return true }
        return (error.userInfo[NSUnderlyingErrorKey] as? NSError).map(isDiskFull) ?? false
    }

    /// The track a transcode keeps: the preferred language, else the default track, else the first.
    static func audioStreamIndex(preferredLanguage: String?, streams: [MediaTrack]) -> Int? {
        let audio = streams.filter { $0.kind == .audio }
        if let preferredLanguage,
           let match = audio.first(where: { sameLanguage($0.language, preferredLanguage) }) {
            return match.index
        }
        return (audio.first { $0.isDefault == true } ?? audio.first)?.index
    }

    static func authorizedRequest(url: URL, authorization: String) -> URLRequest {
        var request = URLRequest(url: strippingToken(url))
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        return request
    }

    /// Whether `url` lies under `base`: same scheme, host and port, and the base's path as a prefix.
    /// Resume data replays its original request, credentials included, so it may only go back to the
    /// address the gate admits now.
    static func lies(_ url: URL, under base: URL) -> Bool {
        func port(_ u: URL) -> Int? { u.port ?? (u.scheme == "https" ? 443 : u.scheme == "http" ? 80 : nil) }
        guard url.scheme?.lowercased() == base.scheme?.lowercased(),
              url.host?.lowercased() == base.host?.lowercased(), port(url) == port(base) else { return false }
        let prefix = base.path.hasSuffix("/") ? base.path : base.path + "/"
        return base.path.isEmpty || base.path == "/" || url.path == base.path || url.path.hasPrefix(prefix)
    }

    static func strippingToken(_ url: URL) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return url }
        let kept = components.queryItems?.filter { !["api_key", "apikey"].contains($0.name.lowercased()) }
        components.queryItems = (kept?.isEmpty ?? true) ? nil : kept
        return components.url ?? url
    }

    private static func fileExtension(forContainer container: String?) -> String {
        let first = container?.split(separator: ",").first.map(String.init)?.lowercased() ?? "mkv"
        return first == "matroska" ? "mkv" : first
    }

    private static func sameLanguage(_ a: String?, _ b: String) -> Bool {
        PlayerViewModel.languagesMatch(a, b)
    }
}
