import SwiftUI

/// The strip on Home for a server reached through Silo's Jellyfin compatibility layer (spec 5.8).
/// It sits where the combined Home's unreachable note sits, inside the scrolling rows, on tvOS under
/// the first row (see HomeView), where its button is a focus stop like any row. Sign In opens the native sign-in; entering the profile
/// that is yours there finishes the move (`DependencyContainer.finishSiloMoveIfPending`).
struct SiloMoveBanner: View {
    @Environment(\.appState) private var appState
    @Environment(\.dependencies) private var dependencies
    @Environment(\.horizontalSizeClass) private var hSizeClass
    @Environment(\.shellPaysLeadingInset) private var shellPaysLeading
    @State private var signInServer: JellyfinServer?

    private var metrics: LayoutMetrics { LayoutMetrics.current(hSizeClass) }

    enum Slot: Equatable { case top, afterFirstRow, hidden }

    /// Where Home puts the banner. On tvOS it goes under the first row, so the first row stays first
    /// in reading order and the row Up leaves to the tab bar from. A Home without rows (all hidden,
    /// a library with nothing yet) puts it at the top, where it is then the only focus stop, so the
    /// move can still start. While Home is still loading its first rows the banner waits, or it
    /// would sit at the top and jump under the first row as soon as that arrives.
    static func slot(sectionCount: Int, isLoading: Bool, isTV: Bool) -> Slot {
        guard isTV else { return .top }
        if sectionCount > 0 { return .afterFirstRow }
        return isLoading ? .hidden : .top
    }

    static var isTV: Bool {
        #if os(tvOS)
        true
        #else
        false
        #endif
    }

    static func message(for verdict: SiloCompatVerdict) -> String {
        switch verdict {
        case .move(let plan):
            String(format: String(localized: "silo.move.banner",
                                  defaultValue: "This server now speaks Silo natively at %@. Sign in once to move."),
                   plan.signInHost)
        case .nativeUnreachable:
            String(localized: "silo.move.unreachable",
                   defaultValue: "Silo's own port did not answer, so Sodalite keeps using the compatibility layer for now")
        case .notCompat:
            ""
        }
    }

    var body: some View {
        if let server = appState.activeServer, let verdict = appState.siloCompatVerdicts[server.id], verdict != .notCompat {
            strip(server: server, verdict: verdict)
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

    private func line(_ verdict: SiloCompatVerdict) -> some View {
        HStack(spacing: 16) {
            Image(systemName: "arrow.right.circle")
                .font(.callout)
                .foregroundStyle(.secondary)
            Text(Self.message(for: verdict))
                .font(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func panel(_ content: some View) -> some View {
        content
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Color.Theme.surfaceElevated, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.Theme.panelEdge, lineWidth: 1))
    }

    @ViewBuilder
    private func strip(server: JellyfinServer, verdict: SiloCompatVerdict) -> some View {
        if case .move(let plan) = verdict {
            #if os(tvOS)
            // The whole strip is the button on tvOS. A small button at its right end was out of
            // reach: Down from the row above passed it to the next row, and Right from the row
            // above found nothing (measured in the tvOS 27 simulator).
            // Not now sits to the right, one Right press away, so Down from the row above still
            // lands on the strip itself.
            HStack(spacing: 16) {
                Button {
                    signInServer = dependencies.beginSiloMove(from: server, plan: plan)
                } label: {
                    HStack(spacing: 16) {
                        line(verdict)
                        Text("auth.login.signIn").font(.footnote).fontWeight(.semibold)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }
                .buttonStyle(SettingsTileButtonStyle())
                Button {
                    dependencies.dismissSiloMove(serverID: server.id)
                } label: {
                    Text("multiServer.addURL.dialog.notNow").font(.footnote)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                }
                .buttonStyle(SettingsTileButtonStyle())
                .fixedSize()
            }
            #else
            panel(HStack(spacing: 16) {
                line(verdict)
                Button {
                    signInServer = dependencies.beginSiloMove(from: server, plan: plan)
                } label: {
                    Text("auth.login.signIn").font(.footnote).fontWeight(.semibold)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                }
                .buttonStyle(SettingsTileButtonStyle(isProminent: true))
                Button {
                    dependencies.dismissSiloMove(serverID: server.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.footnote.weight(.semibold))
                        .padding(8)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel(Text("multiServer.addURL.dialog.notNow"))
            })
            #endif
        } else {
            // Nothing to do here, so nothing to focus, like the combined Home's unreachable note.
            panel(line(verdict))
        }
    }
}
