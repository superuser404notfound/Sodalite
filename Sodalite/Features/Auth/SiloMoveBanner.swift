import SwiftUI

/// The strip on Home for a server reached through Silo's Jellyfin compatibility layer (spec 5.8).
/// It sits where the combined Home's unreachable note sits, inside the scrolling rows, so on tvOS
/// its button is a focus stop like any row. Sign In opens the native sign-in; entering the profile
/// that is yours there finishes the move (`DependencyContainer.finishSiloMoveIfPending`).
struct SiloMoveBanner: View {
    @Environment(\.appState) private var appState
    @Environment(\.dependencies) private var dependencies
    @Environment(\.horizontalSizeClass) private var hSizeClass
    @Environment(\.shellPaysLeadingInset) private var shellPaysLeading
    @State private var signInServer: JellyfinServer?

    private var metrics: LayoutMetrics { LayoutMetrics.current(hSizeClass) }

    static func message(for verdict: SiloCompatVerdict) -> String {
        switch verdict {
        case .move:
            String(localized: "silo.move.banner", defaultValue: "This server now speaks Silo natively. Sign in once to move.")
        case .nativeUnreachable:
            String(localized: "silo.move.unreachable",
                   defaultValue: "Silo's own port did not answer, so Sodalite keeps using the compatibility layer for now")
        case .notCompat:
            ""
        }
    }

    var body: some View {
        if let server = appState.activeServer, let verdict = appState.siloCompatVerdicts[server.id], verdict != .notCompat {
            HStack(spacing: 16) {
                Image(systemName: "arrow.right.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Text(Self.message(for: verdict))
                    .font(.callout)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if case .move(let plan) = verdict {
                    Button {
                        signInServer = dependencies.beginSiloMove(from: server, plan: plan)
                    } label: {
                        Text("auth.login.signIn").font(.footnote).fontWeight(.semibold)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                    }
                    .buttonStyle(SettingsTileButtonStyle(isProminent: true))
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Color.Theme.surfaceElevated, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.Theme.panelEdge, lineWidth: 1))
            .padding(.leading, metrics.rowLeading(shellPaysLeading: shellPaysLeading))
            .padding(.trailing, metrics.rowInset)
            .fullScreenCoverCompat(isPresented: Binding(
                get: { signInServer != nil },
                set: { if !$0 { signInServer = nil } }
            )) {
                if let signInServer {
                    NavigationStack {
                        UserPickerView(server: signInServer, addMode: true, onCompletion: { self.signInServer = nil })
                    }
                    .themedPresentationBackground()
                    // A password sign-in ends on the server's who's-watching picker, which AppRouter
                    // shows; this cover gets out of its way.
                    .onReceive(NotificationCenter.default.publisher(for: .loginDidComplete)) { _ in
                        self.signInServer = nil
                    }
                }
            }
        }
    }
}
