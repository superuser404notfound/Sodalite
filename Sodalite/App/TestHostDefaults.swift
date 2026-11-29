import Foundation

/// The unit tests run inside the app, and many of them write per-profile settings under fresh ids
/// into the standard defaults, because those stores have no injectable suite. Nothing removes them,
/// about 27 KB per run. tvOS caps an app's defaults at 1 MB, and after some forty runs on one
/// simulator the test host was killed in the middle of the suite. So a test host on the simulator
/// starts from empty defaults, like a fresh install. A device or a Mac never takes this path.
enum TestHostDefaults {
    nonisolated static func resetIfTestHost(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        defaults: UserDefaults = .standard,
        domain: String? = Bundle.main.bundleIdentifier
    ) {
        #if targetEnvironment(simulator)
        guard environment["XCTestConfigurationFilePath"] != nil
                || environment["XCTestBundlePath"] != nil,
              let domain else { return }
        defaults.removePersistentDomain(forName: domain)
        #endif
    }
}
