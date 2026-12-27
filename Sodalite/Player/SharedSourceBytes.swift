import AetherEngine

extension LoadOptions {
    /// One download per byte of the film. Without it an embedded subtitle fetches the file a second time.
    /// Apple TV 4K, 38 Mbit/s with PGS: 1297 instead of 1625 MB in 3 minutes, start 0.3 s sooner, 60 to 70 MB
    /// more memory. The engine ignores it on a transcode and a local file.
    ///
    /// The stills of `makeFrameExtractor(url:)` do not share, that call opens a reader of its own.
    func sharingSourceBytes(memoryBytes: Int?) -> LoadOptions {
        var options = self
        options.sharesSourceBytes = true
        options.sourceByteStoreMemoryBytes = memoryBytes
        return options
    }
}
