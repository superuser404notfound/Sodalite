import Foundation

/// The `X-Plex-*` headers every Plex request carries, to a server and to plex.tv alike. One builder,
/// so the app and the Top Shelf send the same set and a server's device list shows one entry.
nonisolated enum PlexClientHeaders {
    static let product = "Sodalite"

    static let platform: String = {
        #if os(tvOS)
        "tvOS"
        #elseif os(macOS)
        "macOS"
        #else
        "iOS"
        #endif
    }()

    static let platformVersion: String = {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }()

    static let appVersion: String =
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"

    /// `deviceID` is the per-install id the Jellyfin header carries as `DeviceId`.
    static func headers(deviceID: String, version: String = appVersion) -> [String: String] {
        [
            "X-Plex-Client-Identifier": deviceID,
            "X-Plex-Product": product,
            "X-Plex-Version": version,
            "X-Plex-Platform": platform,
            "X-Plex-Platform-Version": platformVersion,
            "X-Plex-Device": ClientDevice.name,
            "X-Plex-Device-Name": ClientDevice.name,
            "X-Plex-Model": ClientDevice.modelIdentifier,
        ]
    }
}
