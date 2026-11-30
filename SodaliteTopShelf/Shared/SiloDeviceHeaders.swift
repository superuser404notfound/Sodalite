import Foundation

/// The `X-Silo-Device-*` headers every Silo request carries. Silo records them on the login session
/// and in its device registry; without them the session list shows the User-Agent.
nonisolated enum SiloDeviceHeaders {
    static let platform: String = {
        #if os(tvOS)
        "tvOS"
        #elseif os(macOS)
        "macOS"
        #else
        "iOS"
        #endif
    }()

    static func headers(deviceID: String) -> [String: String] {
        [
            "X-Silo-Device-Id": deviceID,
            "X-Silo-Device-Name": ClientDevice.name,
            "X-Silo-Device-Platform": platform,
        ]
    }
}
