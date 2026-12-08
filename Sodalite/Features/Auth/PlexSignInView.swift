import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI

/// "Sign in with Plex": the code for plex.tv/link with a QR to the same page, then the servers the
/// account can see. Continue imports them with the account's Home users, and AppRouter raises the
/// who's-watching picker of the preselected server, else of the first owned one.
///
/// `preselectServerID` is the server a discovery row or a typed address named: after the sign-in
/// it stays selected, and when the account cannot see it the list says so.
struct PlexSignInView: View {
    @Environment(\.dependencies) private var dependencies

    var preselectServerID: String? = nil
    var preselectServerName: String? = nil
    var onCompletion: (() -> Void)? = nil

    @State private var viewModel: PlexSignInViewModel?

    var body: some View {
        screen
            .task {
                if viewModel == nil {
                    viewModel = PlexSignInViewModel(
                        source: dependencies.plexAccountClient(),
                        preselectServerID: preselectServerID,
                        preselectServerName: preselectServerName,
                        importer: { [dependencies, preselectServerID] token, servers, users in
                            try await dependencies.importPlexAccount(token: token, servers: servers, homeUsers: users,
                                                                     pickerServerID: preselectServerID)
                        })
                }
                await viewModel?.start()
            }
            .onDisappear { viewModel?.stop() }
            .onChange(of: viewModel?.phase) { _, phase in
                guard phase == .finished else { return }
                NotificationCenter.default.post(name: .loginDidComplete, object: nil)
                onCompletion?()
            }
    }

    @ViewBuilder
    private var screen: some View {
        #if os(tvOS)
        TVOnboardingLayout(title: Text("plex.signIn.title")) {
            if let vm = viewModel { content(vm) }
        }
        #elseif os(iOS)
        OnboardingScaffold(title: Text("plex.signIn.title")) {
            if let vm = viewModel { content(vm) }
        } actions: {
            if let vm = viewModel { actions(vm) }
        }
        #else
        VStack(spacing: 32) {
            Text("plex.signIn.title").font(.title2.bold())
            if let vm = viewModel {
                content(vm)
                actions(vm)
            }
        }
        .padding()
        #endif
    }

    @ViewBuilder
    private func content(_ vm: PlexSignInViewModel) -> some View {
        switch vm.phase {
        case .requestingCode, .loadingServers, .importing, .finished:
            ProgressView().padding(.vertical, 40)
        case .code(let code):
            codeView(code)
        case .codeExpired:
            message(Text("plex.signIn.expired"))
            #if os(tvOS)
            actions(vm)
            #endif
        case .failed(let text):
            message(Text(verbatim: text), isError: true)
            #if os(tvOS)
            actions(vm)
            #endif
        case .choosingServers:
            serverList(vm)
            #if os(tvOS)
            actions(vm)
            #endif
        }
    }

    @ViewBuilder
    private func actions(_ vm: PlexSignInViewModel) -> some View {
        switch vm.phase {
        case .codeExpired, .failed:
            primaryButton("plex.signIn.newCode") { Task { await vm.requestNewCode() } }
        case .choosingServers:
            primaryButton("plex.signIn.continue") { Task { await vm.continueImport() } }
                .disabled(!vm.canContinue)
        default:
            EmptyView()
        }
        #if os(tvOS)
        if let onCompletion { TVOnboardingLinkButton(title: "common.cancel", action: onCompletion) }
        #elseif os(iOS)
        if let onCompletion { OnboardingSecondaryButton(title: "common.cancel", action: onCompletion) }
        #else
        if let onCompletion { Button("common.cancel", action: onCompletion) }
        #endif
    }

    @ViewBuilder
    private func primaryButton(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        #if os(tvOS)
        TVOnboardingPrimaryButton(title: title, action: action)
        #elseif os(iOS)
        OnboardingPrimaryButton(title: title, action: action)
        #else
        Button(title, action: action)
        #endif
    }

    @ViewBuilder
    private func message(_ text: Text, isError: Bool = false) -> some View {
        #if os(tvOS)
        TVOnboardingFootnote(text: text, isError: isError)
        #elseif os(iOS)
        OnboardingFootnote(text: text, isError: isError)
        #else
        text.foregroundStyle(.secondary)
        #endif
    }

    // MARK: Code

    private func codeView(_ code: PlexSignInCode) -> some View {
        VStack(spacing: 24) {
            Text("plex.signIn.instruction")
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            #if os(tvOS)
            HStack(spacing: 60) {
                codeText(code.code)
                PlexQRCode(text: PlexSignInViewModel.linkURL(for: code.code).absoluteString)
                    .frame(width: 220, height: 220)
            }
            #else
            codeText(code.code)
            PlexQRCode(text: PlexSignInViewModel.linkURL(for: code.code).absoluteString)
                .frame(width: 180, height: 180)
            #endif
            HStack(spacing: 12) {
                ProgressView()
                Text("plex.signIn.waiting")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func codeText(_ code: String) -> some View {
        #if os(tvOS)
        let size: CGFloat = 96
        #else
        let size: CGFloat = 52
        #endif
        return Text(verbatim: code)
            .font(.system(size: size, weight: .bold, design: .monospaced))
            .tracking(size / 8)
            .accessibilityLabel(Text(verbatim: code.map(String.init).joined(separator: " ")))
    }

    // MARK: Servers

    @ViewBuilder
    private func serverList(_ vm: PlexSignInViewModel) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            if let noAccess = vm.noAccessMessage {
                message(Text(verbatim: noAccess), isError: true)
            }
            ForEach(vm.groups) { group in
                VStack(alignment: .leading, spacing: 10) {
                    groupTitle(group)
                        .font(.headline)
                        .foregroundStyle(.secondary)
                    ForEach(group.rows) { row in
                        serverRow(row, vm: vm)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func groupTitle(_ group: PlexSignInViewModel.ServerGroup) -> Text {
        if group.isOwned { return Text("plex.signIn.owned") }
        guard let owner = group.sharedBy else { return Text("plex.signIn.sharedWithYou") }
        return Text(verbatim: String(format: String(localized: "plex.server.sharedBy %@", defaultValue: "Shared by %@"), owner))
    }

    @ViewBuilder
    private func serverRow(_ row: PlexSignInViewModel.ServerRow, vm: PlexSignInViewModel) -> some View {
        if row.isReachable {
            ValuePickerRow(
                icon: "server.rack",
                title: "",
                subtitle: "plex.signIn.server.subtitle",
                verbatimTitle: row.name,
                options: [false, true],
                selection: Binding(
                    get: { vm.selectedIDs.contains(row.id) },
                    set: { newValue in
                        if newValue != vm.selectedIDs.contains(row.id) { vm.toggle(row.id) }
                    }
                ),
                label: { $0 ? String(localized: "common.on", defaultValue: "On")
                            : String(localized: "common.off", defaultValue: "Off") }
            )
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: row.name).font(.headline)
                Text("plex.signIn.server.unreachable")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 8)
        }
    }
}

/// A QR code drawn here from the link, so it needs no image from plex.tv and stays sharp at any size.
private struct PlexQRCode: View {
    let text: String

    var body: some View {
        if let image = Self.image(for: text) {
            Image(decorative: image, scale: 1)
                .interpolation(.none)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .padding(12)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    static func image(for text: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        return CIContext().createCGImage(output, from: output.extent)
    }
}
