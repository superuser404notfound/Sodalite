import Foundation

/// Whether a downloaded payload is a WHOLE image or only the front of one.
///
/// Jellyfin writes its resized-image cache straight to the final path (`SKFileWStream`, no temp file
/// and no atomic rename) behind a plain `File.Exists` check, so a request that arrives while another
/// one is still encoding the same box is handed the half-written file, with a Content-Length that
/// matches what is on disk at that moment. The transfer therefore SUCCEEDS: URLSession reports no
/// error, and `UIImage(data:)` returns an image at the full declared size whose lower rows are
/// transparent. Sodalite#123 is that image, a title logo drawn with its top fifth and nothing under
/// it, and, when the cut lands before the first rows, the text title in its place.
///
/// Neither of the two obvious signals exists (both measured 2026-09-06): the byte count matches the
/// Content-Length, because the server is honest about the file it has; and ImageIO answers
/// `.statusComplete` for a PNG cut to a fifth, through a plain source and an incremental one alike.
/// What is left is the container's own end marker, which is what this reads.
enum ImagePayload {

    /// True for a payload that carries its format's end marker, and for one whose format has no
    /// cheap marker to look for. False is a refusal, so it is only returned on evidence.
    nonisolated static func isComplete(_ data: Data) -> Bool {
        // Below any real image's header, so there is nothing to sniff and nothing to trust. The
        // zero-length file is the other shape the same cache race produces.
        guard data.count >= 16 else { return false }

        switch format(of: data) {
        case .png: return tail(of: data, window: pngTailWindow).contains(subsequence: Self.pngEndChunk)
        case .jpeg: return tail(of: data, window: min(jpegTailWindow, data.count / 2)).contains(subsequence: Self.jpegEndOfImage)
        case .gif: return data.last == 0x3B
        case .webP: return riffLengthIsSatisfied(data)
        case .unknown: return true
        }
    }

    // MARK: formats

    private enum Format {
        case png, jpeg, gif, webP, unknown
    }

    nonisolated private static func format(of data: Data) -> Format {
        let head = Array(data.prefix(12))
        if head.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return .png }
        if head.starts(with: [0xFF, 0xD8, 0xFF]) { return .jpeg }
        if head.starts(with: Array("GIF8".utf8)) { return .gif }
        if head.starts(with: Array("RIFF".utf8)), head.count == 12,
           Array(head[8..<12]) == Array("WEBP".utf8) {
            return .webP
        }
        return .unknown
    }

    /// The IEND chunk, CRC included: a length of zero, the type, and the constant checksum that
    /// always follows it. It is the last thing in a PNG, so finding it anywhere in the tail is
    /// enough, and a cut file cannot carry it at all.
    nonisolated private static let pngEndChunk: [UInt8] = [0, 0, 0, 0, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82]

    /// End Of Image. It cannot occur inside entropy-coded data, where a literal 0xFF is written as
    /// `FF 00`, so it means the end of the file and nothing else.
    nonisolated private static let jpegEndOfImage: [UInt8] = [0xFF, 0xD9]

    /// How far back from the end the marker is looked for. Some files carry XMP, a thumbnail or a
    /// vendor block after it, and Jellyfin serves the original when no resize is needed, so 64 bytes
    /// refused whole images for good (audit CMP-205). A PNG chunk of twelve fixed bytes cannot turn up
    /// by chance, so its window is wide. A JPEG's `FF D9` also ends an embedded EXIF thumbnail near
    /// the head, so its window stays short enough that a cut file does not reach one, and for a small
    /// file it is only the back half (audit review R-W2-5).
    nonisolated private static let pngTailWindow = 64 * 1024
    nonisolated private static let jpegTailWindow = 16 * 1024

    nonisolated private static func tail(of data: Data, window: Int) -> [UInt8] { Array(data.suffix(window)) }

    /// A RIFF container states its own payload length in bytes 4..<8, little-endian, counting from
    /// byte 8. Anything shorter than that is a file that stopped early.
    nonisolated private static func riffLengthIsSatisfied(_ data: Data) -> Bool {
        let field = Array(data[data.startIndex + 4 ..< data.startIndex + 8])
        let declared = field.reversed().reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        return UInt64(data.count) >= UInt64(declared) + 8
    }
}

private extension Array where Element == UInt8 {
    nonisolated func contains(subsequence pattern: [UInt8]) -> Bool {
        guard pattern.count <= count else { return false }
        let first = pattern[0]
        for start in 0...(count - pattern.count) where self[start] == first {
            var matches = true
            for offset in 1..<pattern.count where self[start + offset] != pattern[offset] {
                matches = false
                break
            }
            if matches { return true }
        }
        return false
    }
}

/// One image request, plus the refusal that has to follow a payload which stopped in the middle.
///
/// The gate above was not enough on its own. Jellyfin answers image requests with
/// `Cache-Control: public` and no `max-age`, a `Last-Modified` at ONE-SECOND granularity and no
/// ETag (measured against 10.10.7, 2026-09-06), so URLSession stores the half-written body and asks
/// again with an `If-Modified-Since` that the finished file, written inside the same second, does
/// not beat. The server answers 304 and URLSession hands back the SAME truncated bytes. Measured
/// against a server built to that shape: the three-pass ladder and every later visit all read
/// 73438 bytes of a 367194-byte PNG, for the life of the cache entry, while the file on the server
/// had been whole since the first pass.
///
/// So a refused payload is dropped from the HTTP cache, and a retry asks the server rather than the
/// cache. Without both halves the ladder is three reads of one answer (Sodalite#123).
enum ImageFetch {

    enum Outcome {
        /// A 2xx whose body carries its format's end marker.
        case whole(Data)
        /// A complete HTTP response whose body is only the front of an image.
        case incomplete
        /// A non-2xx, or a cancelled task. Asking again reads the same.
        case noImage
        /// Connection-level. Worth another try when the app or the network comes back.
        case transientFailure
    }

    /// Every pass after the first bypasses the HTTP cache: the only reason there IS a later one is
    /// that the last answer was half a file, and that is exactly what the cache would hand back.
    ///
    /// A first pass for a Jellyfin URL that names its image `tag` takes a stored copy as it is. The
    /// tag is the image's content hash, so a new picture is a new URL and the stored one can never
    /// be stale. The server's own headers say otherwise: `Cache-Control: public` with no `max-age`
    /// and a `Last-Modified` from when the resize was written, so URLSession's heuristic gave a
    /// fresh resize almost no lifetime, and every image evicted from `ImageCache` came back by a
    /// round trip to the server rather than from the disk it was on (Sodalite#212). A payload that
    /// stopped short is dropped from the cache when it is refused, so this cannot latch one.
    nonisolated static func cachePolicy(forAttempt attempt: Int, url: URL?) -> URLRequest.CachePolicy {
        guard attempt == 0 else { return .reloadIgnoringLocalCacheData }
        return isContentAddressed(url) ? .returnCacheDataElseLoad : .useProtocolCachePolicy
    }

    nonisolated static func isContentAddressed(_ url: URL?) -> Bool {
        guard let url,
              url.path.contains("/Images/"),
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        else { return false }
        return items.contains { $0.name == "tag" && !($0.value ?? "").isEmpty }
    }

    /// Above URLSession's default of six, so the prefetch, which takes half of them, cannot hold
    /// back the cards on screen (Sodalite#212).
    nonisolated static let connectionsPerHost = 8

    /// Artwork's own session, because `URLSession.shared` cannot carry a delegate and this is where
    /// every image in the app is fetched. Its cache is its own for the same reason: `forget()` has to
    /// be able to drop the entry this session wrote, and the shared cache is no longer the one that
    /// holds it.
    ///
    /// The disk half is what an image evicted from `ImageCache` comes back from without asking the
    /// server to resize it again. At 40 MB, the size of the shared default this replaced, it held
    /// fewer of Home's encoded cards than the decoded cache did, so an eviction went all the way to
    /// the server (Sodalite#212). `Library/Caches` is purgeable, and Settings > Cached Data shows it.
    nonisolated static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.httpMaximumConnectionsPerHost = connectionsPerHost
        config.urlCache = URLCache(
            memoryCapacity: 8 * 1024 * 1024,
            diskCapacity: 200 * 1024 * 1024,
            diskPath: "sodalite-image-cache"
        )
        return URLSession(
            configuration: config, delegate: ServerTrustDelegate.shared, delegateQueue: nil)
    }()

    /// Bytes of artwork on disk, and the way to drop them, for the Settings screen that shows what
    /// Sodalite keeps on this device (Sodalite#117). The decoded images in `ImageCache` are memory,
    /// not something the device keeps, so they carry no figure and are only cleared.
    nonisolated static var cacheDiskUsage: Int {
        session.configuration.urlCache?.currentDiskUsage ?? 0
    }

    nonisolated static func clearCache() {
        session.configuration.urlCache?.removeAllCachedResponses()
    }

    nonisolated static func load(_ request: URLRequest, attempt: Int = 0) async -> Outcome {
        var request = request
        request.cachePolicy = cachePolicy(forAttempt: attempt, url: request.url)
        let signed = request.url.flatMap { ImageCacheKey.isKeyedApart($0) ? $0 : nil }
        if let signed, attempt == 0, let cache = session.configuration.urlCache,
           let data = signedCachedData(for: signed, in: cache), ImagePayload.isComplete(data) {
            return .whole(data)
        }
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode)
            else { return .noImage }
            guard ImagePayload.isComplete(data) else {
                forget(request)
                LogTap.shared.note("[Image] payload stops short at \(data.count) bytes: \(request.url?.absoluteString ?? "")")
                return .incomplete
            }
            if let signed, let cache = session.configuration.urlCache {
                storeSigned(data, response: http, for: signed, in: cache)
            }
            return .whole(data)
        } catch is CancellationError {
            return .noImage
        } catch let error as URLError where error.code == .cancelled {
            return .noImage
        } catch {
            LogTap.shared.note("[Image] fetch failed \(request.url?.absoluteString ?? ""): \(error)")
            return .transientFailure
        }
    }

    /// Drops the stored response so the next request is a real one. It runs on the LAST refusal too:
    /// leaving the entry behind is what made a second visit to the page read the same half file.
    nonisolated private static func forget(_ request: URLRequest) {
        session.configuration.urlCache?.removeCachedResponse(for: request)
        if let url = request.url, ImageCacheKey.isKeyedApart(url) {
            session.configuration.urlCache?.removeCachedResponse(for: URLRequest(url: ImageCache.key(for: url)))
        }
    }

    /// A signed Silo link's bytes, stored under its path (`ImageCache.key`). The signature changes
    /// every 15 minutes or every day while the path names the same bytes, so keyed by the full URL
    /// every poster came back from Silo after a cold start (mapping doc, section 5). A Plex picture
    /// is stored the same way without its token, so the token never sits in the disk cache's keys.
    nonisolated static func signedCachedData(for url: URL, in cache: URLCache) -> Data? {
        cache.cachedResponse(for: URLRequest(url: ImageCache.key(for: url)))?.data
    }

    /// Moves what URLSession stored under the signed URL to the path key, so the disk holds one copy.
    /// The stored response names the key too: `Cache.db` keeps the response's own URL beside the
    /// request's, and a Plex picture's URL carries `X-Plex-Token`.
    nonisolated static func storeSigned(_ data: Data, response: URLResponse, for url: URL, in cache: URLCache) {
        let signedRequest = URLRequest(url: url)
        cache.removeCachedResponse(for: signedRequest)
        let key = ImageCache.key(for: url)
        cache.storeCachedResponse(CachedURLResponse(response: keyedResponse(response, url: key), data: data),
                                  for: URLRequest(url: key))
    }

    /// `response` with `url` in place of the URL it was fetched from, status and headers kept.
    nonisolated static func keyedResponse(_ response: URLResponse, url: URL) -> URLResponse {
        if let http = response as? HTTPURLResponse,
           let keyed = HTTPURLResponse(url: url, statusCode: http.statusCode, httpVersion: "HTTP/1.1",
                                       headerFields: http.allHeaderFields as? [String: String]) {
            return keyed
        }
        return URLResponse(url: url, mimeType: response.mimeType,
                           expectedContentLength: Int(response.expectedContentLength),
                           textEncodingName: response.textEncodingName)
    }
}
