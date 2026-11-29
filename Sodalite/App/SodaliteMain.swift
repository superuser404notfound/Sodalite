import SwiftUI

/// The entry point, ahead of `SodaliteApp`, because the app's stored properties read the defaults
/// while the App value is built, so a test host has to clear them before that.
@main
enum SodaliteMain {
    static func main() {
        TestHostDefaults.resetIfTestHost()
        SodaliteApp.main()
    }
}
