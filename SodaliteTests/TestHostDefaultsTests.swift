import Foundation
import Testing
@testable import Sodalite

struct TestHostDefaultsTests {
    private func scratch() -> (UserDefaults, String) {
        let name = "test-host-defaults-\(UUID().uuidString)"
        return (UserDefaults(suiteName: name)!, name)
    }

    @Test func aTestHostStartsFromEmptyDefaults() {
        let (defaults, name) = scratch()
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(true, forKey: "homeRewatchNextUp.reg-\(UUID().uuidString):alice")

        TestHostDefaults.resetIfTestHost(
            environment: ["XCTestConfigurationFilePath": "/tmp/x.xctestconfiguration"],
            defaults: defaults, domain: name)

        #expect(defaults.persistentDomain(forName: name)?.isEmpty ?? true)
    }

    @Test func anAppLaunchedByThePersonKeepsItsDefaults() {
        let (defaults, name) = scratch()
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(true, forKey: "homeRewatchNextUp.server:user")

        TestHostDefaults.resetIfTestHost(environment: [:], defaults: defaults, domain: name)

        #expect(defaults.bool(forKey: "homeRewatchNextUp.server:user"))
    }
}
