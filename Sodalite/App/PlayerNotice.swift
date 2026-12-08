import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// A sentence that outlives the player that caused it: the player closed, and this says why, over
/// whatever screen it was opened from (Silo's "paused too long"). Not an error screen and not a
/// control: it takes no focus, ignores touches and goes away by itself.
///
/// It sits on the window, above every presented cover, because the player is opened from detail
/// covers and modals alike and the notice has to be seen on the one that comes back.
@MainActor
enum PlayerNotice {
    /// Long enough to read a sentence from across the room.
    static let visibleFor: Duration = .seconds(6)

    /// A Plex server refused a stream away from its own network: since 2026-09 remote video needs
    /// Plex Pass on the server owner's or the viewer's account (or a Remote Watch Pass).
    static var plexPassNeededAwayFromHome: String {
        String(localized: "player.notice.plexPassAwayFromHome",
               defaultValue: "This server needs Plex Pass to play away from home.")
    }

    #if canImport(UIKit)
    private static var current: UIView?
    #elseif canImport(AppKit)
    private static var current: NSView?
    #endif

    static func show(_ text: String) {
        LogTap.shared.note("[Notice] \(text)")
        // After the close animation, so it lands on the screen underneath.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            present(text)
            try? await Task.sleep(for: visibleFor)
            dismiss()
        }
    }

    private static func present(_ text: String) {
        dismiss()
        #if canImport(UIKit)
        guard let window = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive })?
            .windows.first(where: \.isKeyWindow) else { return }
        let host = UIHostingController(rootView: PlayerNoticeView(text: text))
        host.view.backgroundColor = .clear
        host.view.isUserInteractionEnabled = false
        host.view.frame = window.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        window.addSubview(host.view)
        current = host.view
        #elseif canImport(AppKit)
        guard let content = NSApp.mainWindow?.contentView else { return }
        let host = NSHostingView(rootView: PlayerNoticeView(text: text))
        host.frame = content.bounds
        host.autoresizingMask = [.width, .height]
        content.addSubview(host)
        current = host
        #endif
    }

    private static func dismiss() {
        current?.removeFromSuperview()
        current = nil
    }
}

private struct PlayerNoticeView: View {
    let text: String

    var body: some View {
        VStack {
            Text(text)
                .font(.headline)
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)
                .padding(.vertical, 16)
                .background(Color.Theme.scrimHeavy, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.Theme.panelEdge))
                .padding(.top, 40)
                .padding(.horizontal, 16)
            Spacer()
        }
        .allowsHitTesting(false)
        .accessibilityAddTraits(.isStaticText)
    }
}
