import SwiftUI

/// Manages knownServers: switch (stableTap) + remove (contextMenu); add routes through ServerDiscoveryView.
struct ServerManagementView: View {
    @Environment(\.dependencies) private var dependencies
    @Environment(\.appState) private var appState

    @State private var servers: [JellyfinServer] = []
    @State private var activeID: String?
    @State private var defaultID: String?
    @State private var showAddServerFlow = false
    @State private var pendingRemoval: JellyfinServer?
    /// Non-nil while the switch-failed alert is up: the reason, already run through ErrorText.
    @State private var switchFailure: String?
    /// Combine servers for the active profile, and a tick that redraws the per-server rows (Sodalite#85).
    @State private var combining = false
    @State private var combineTick = 0
    /// Redraws the per-server "Preload Video" rows after a switch (Sodalite#277).
    @State private var preloadTick = 0
    #if !os(tvOS)
    @State private var editingURLsFor: JellyfinServer?
    #endif
    @State private var plexAccounts: [PlexAccountRecord] = []
    @State private var pendingPlexSignOut: PlexAccountRecord?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("multiServer.settings.title", bundle: .main)
                    .font(.largeTitle.bold())
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 8)

                ForEach(servers) { server in
                    let remembered = dependencies.listRememberedUsers(serverID: server.id)
                    ServerManagementRow(
                        server: server,
                        isActive: server.id == activeID,
                        isDefault: server.id == defaultID,
                        userCount: remembered.count,
                        rememberedUsers: remembered,
                        onSwitch: { switchTo(server) },
                        onRemove: { pendingRemoval = server },
                        onToggleDefault: { toggleDefault(server) },
                        onEditURLs: {
                            #if !os(tvOS)
                            editingURLsFor = server
                            #endif
                        }
                    )
                }

                Text("multiServer.settings.longPressHint", bundle: .main)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)

                if servers.count > 1 {
                    combineSection
                }

                streamPreloadSection

                if !plexAccounts.isEmpty {
                    plexAccountsSection
                }

                AddServerSettingsRow(onTap: { showAddServerFlow = true })
                    .padding(.top, 16)
            }
            .screenContentInset()
        }
        .onAppear(perform: load)
        .fullScreenCoverCompat(isPresented: $showAddServerFlow) {
            ServerDiscoveryView(addMode: true, onCompletion: {
                showAddServerFlow = false
                load()
            })
            .themedPresentationBackground()
        }
        #if !os(tvOS)
        .sheet(item: $editingURLsFor) { server in
            DualURLEditSheet(
                title: "multiServer.urls.title",
                internalPlaceholder: "multiServer.urls.internal.placeholder",
                externalPlaceholder: "multiServer.urls.external.placeholder",
                initialInternalURL: server.internalURL,
                initialExternalURL: server.externalURL,
                resolve: ServerAddressResolution.server(
                    dependencies.serverDiscoveryService, expectedServerID: server.id, backend: server.backend),
                onSave: { internalURL, externalURL in
                    try? dependencies.updateServerURLs(
                        serverID: server.id,
                        internalURL: internalURL,
                        externalURL: externalURL
                    )
                    load()
                }
            )
        }
        #endif
        .alert(
            Text("multiServer.remove.confirm.title", bundle: .main),
            isPresented: Binding(
                get: { pendingRemoval != nil },
                set: { if !$0 { pendingRemoval = nil } }
            ),
            presenting: pendingRemoval
        ) { server in
            Button("multiServer.remove.confirm.action", role: .destructive) {
                remove(server)
            }
            Button("common.cancel", role: .cancel) {}
        } message: { server in
            Text(verbatim: dependencies.messageWithDownloadWarning(
                String(localized: "multiServer.remove.confirm.message \(server.name)"), scope: .server(server.id)))
        }
        // The reason, not a fixed line: ServerSwitchError already distinguishes "no longer saved on
        // this device" from "no sign-in saved", and discarding that left the one screen that could
        // explain a failed switch saying nothing (Sodalite#76).
        .alert(
            Text("multiServer.switch.failed.title", bundle: .main),
            isPresented: Binding(
                get: { switchFailure != nil },
                set: { if !$0 { switchFailure = nil } }
            ),
            presenting: switchFailure
        ) { _ in
            Button("common.ok", role: .cancel) {}
        } message: { message in
            Text(message)
        }
        .alert(
            Text(verbatim: String(
                format: String(localized: "plex.account.signOut.confirm.title %@", defaultValue: "Sign out of %@?"),
                pendingPlexSignOut?.name ?? "")),
            isPresented: Binding(
                get: { pendingPlexSignOut != nil },
                set: { if !$0 { pendingPlexSignOut = nil } }
            ),
            presenting: pendingPlexSignOut
        ) { account in
            Button("plex.account.signOut", role: .destructive) {
                dependencies.signOutPlexAccount(account.accountID)
                load()
            }
            Button("common.cancel", role: .cancel) {}
        } message: { _ in
            Text("plex.account.signOut.confirm.message", bundle: .main)
        }
        .onReceive(NotificationCenter.default.publisher(for: .cloudSyncDidApplyChanges)) { _ in
            load()
        }
    }

    /// One row per plex.tv account signed in here. Its Sign Out takes only that account's profiles.
    @ViewBuilder
    private var plexAccountsSection: some View {
        Text("plex.accounts.section", bundle: .main)
            .font(.title3)
            .fontWeight(.semibold)
            .foregroundStyle(.secondary)
            .padding(.top, 24)
            .padding(.bottom, 4)

        ForEach(plexAccounts, id: \.accountID) { account in
            PlexAccountSettingsRow(name: account.name) { pendingPlexSignOut = account }
        }
    }

    @ViewBuilder
    private var combineSection: some View {
        Text("settings.combineServers.section", bundle: .main)
            .font(.title3)
            .fontWeight(.semibold)
            .foregroundStyle(.secondary)
            .padding(.top, 24)
            .padding(.bottom, 4)

        ValuePickerRow(
            icon: "square.stack.3d.up",
            title: "settings.combineServers.title",
            subtitle: "settings.combineServers.subtitle",
            options: [false, true],
            selection: Binding(
                get: { combining },
                set: { newValue in
                    dependencies.setCombiningServers(newValue)
                    combining = newValue
                }
            ),
            label: onOffLabel
        )

        if combining {
            ForEach(servers.filter { $0.id != activeID }) { server in
                combinedServerRow(server)
            }
            .id(combineTick)
            Text("settings.combineServers.footer", bundle: .main)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 4)
        }
    }

    /// One switch per server that warms before Play (Sodalite#277). Off, the detail page and the
    /// next-episode warm read no video from that server until Play.
    @ViewBuilder
    private var streamPreloadSection: some View {
        let preloading = servers.filter { BackendFactory.capabilities(of: $0).streamPreload }
        if !preloading.isEmpty {
            Text("settings.streamPreload.section", bundle: .main)
                .font(.title3)
                .fontWeight(.semibold)
                .foregroundStyle(.secondary)
                .padding(.top, 24)
                .padding(.bottom, 4)

            ForEach(preloading) { server in
                ValuePickerRow(
                    icon: "server.rack",
                    title: LocalizedStringKey(server.name),
                    subtitle: "settings.streamPreload.server.subtitle",
                    options: [false, true],
                    selection: Binding(
                        get: { dependencies.streamPreload.preloads(serverID: server.id) },
                        set: { newValue in
                            dependencies.streamPreload.setPreloads(newValue, serverID: server.id)
                            preloadTick &+= 1
                        }
                    ),
                    label: onOffLabel
                )
            }
            .id(preloadTick)

            Text("settings.streamPreload.footer", bundle: .main)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 4)
        }
    }

    @ViewBuilder
    private func combinedServerRow(_ server: JellyfinServer) -> some View {
        switch dependencies.combinedServerStatus(server) {
        case .contributes(let name), .excluded(let name):
            ValuePickerRow(
                icon: "server.rack",
                title: LocalizedStringKey(server.name),
                subtitle: LocalizedStringKey(String(
                    format: String(localized: "settings.combineServers.server.as", defaultValue: "As %@"), name
                )),
                options: [false, true],
                selection: Binding(
                    get: {
                        if case .contributes = dependencies.combinedServerStatus(server) { return true }
                        return false
                    },
                    set: { newValue in
                        dependencies.setServer(server.id, combined: newValue)
                        combineTick &+= 1
                    }
                ),
                label: onOffLabel
            )
        case .pinLocked(let name):
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: server.name)
                    .font(.headline)
                Text(String(format: String(localized: "settings.combineServers.server.pinLocked %@",
                                           defaultValue: "%@ has a PIN, so it is not combined"), name))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 8)
        case .noSession:
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: server.name)
                    .font(.headline)
                Text("settings.combineServers.server.noSession", bundle: .main)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 8)
        case .active:
            EmptyView()
        }
    }

    private func onOffLabel(_ on: Bool) -> String {
        on ? String(localized: "common.on", defaultValue: "On")
           : String(localized: "common.off", defaultValue: "Off")
    }

    private func load() {
        combining = dependencies.isCombiningServers()
        servers = dependencies.listKnownServers()
        activeID = dependencies.activeServer?.id
        defaultID = dependencies.authPreferences.defaultServerID
        plexAccounts = dependencies.plexAccounts.all()
    }

    private func switchTo(_ server: JellyfinServer) {
        guard server.id != activeID else { return }
        do {
            try dependencies.switchServer(to: server.id)
        } catch DependencyContainer.ServerSwitchError.missingToken {
            // Normal for a server restored from iCloud, whose tokens ride the remembered profiles while
            // the session slot stays device-local: raise that server's profile picker instead of a
            // dead-end alert. Nothing was written, so the current session stands (Sodalite#74).
            appState.pendingProfilePickerServerID = server.id
        } catch {
            dependencies.sessionNote("switch to \(LogName.server(server.id)) failed: \(error)")
            switchFailure = ErrorText.user(for: error)
        }
        load()
    }

    private func toggleDefault(_ server: JellyfinServer) {
        // Through the container: the pin rides the server records, so both the newly pinned server
        // and the one that lost the pin have to be republished (Sodalite#45).
        let isDefault = dependencies.authPreferences.defaultServerID == server.id
        dependencies.setDefaultServer(isDefault ? nil : server.id)
        load()
    }

    private func remove(_ server: JellyfinServer) {
        // Purge only once the removal worked (audit review R-W2-6).
        guard (try? dependencies.removeServer(id: server.id)) != nil else { load(); return }
        Task { await dependencies.purgeDownloads(.server(server.id)) }
        load()
    }
}

private struct ServerManagementRow: View {
    let server: JellyfinServer
    let isActive: Bool
    let isDefault: Bool
    let userCount: Int
    let rememberedUsers: [RememberedUser]
    let onSwitch: () -> Void
    let onRemove: () -> Void
    let onToggleDefault: () -> Void
    let onEditURLs: () -> Void
    @FocusState private var focused: Bool
    @Environment(\.dependencies) private var dependencies

    var body: some View {
        HStack(spacing: 24) {
            VStack(alignment: .leading, spacing: 6) {
                #if os(iOS)
                // Phone width cannot fit name + pills + avatars + edit button in one line
                // (the fixedSize pills forced the row past the screen edges); the name gets
                // its own line and the pills a scroll-safe chip row.
                Text(server.name)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if isActive || isDefault {
                    FlowLayout(alignment: .leading, spacing: 8) { badges }
                }
                #else
                HStack(spacing: 8) {
                    Text(server.name)
                        .font(.headline)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    badges
                }
                #endif
                address
                if let owner = server.sharedBy {
                    Text(verbatim: String(format: String(localized: "plex.server.sharedBy %@",
                                                         defaultValue: "Shared by %@"), owner))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                // Plex's relay caps at about 2 Mbit/s, which explains a stalling stream at once.
                if isActive, dependencies.isOnPlexRelay {
                    Text("plex.relay.limitedBandwidth", bundle: .main)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text("multiServer.row.userCount \(userCount)", bundle: .main)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 12)
            if !rememberedUsers.isEmpty {
                HStack(spacing: -10) {
                    ForEach(rememberedUsers.prefix(3)) { user in
                        avatarCircle(for: user)
                    }
                    if rememberedUsers.count > 3 {
                        ZStack {
                            Circle()
                                .fill(.regularMaterial)
                                .frame(width: 40, height: 40)
                            Text("+\(rememberedUsers.count - 3)")
                                .font(.caption2)
                                .fontWeight(.semibold)
                                .foregroundStyle(.primary)
                        }
                    }
                }
            }
            #if !os(tvOS)
            if server.hasEditableAddresses {
                Button {
                    onEditURLs()
                } label: {
                    Image(systemName: "pencil")
                        .font(.headline)
                        .foregroundStyle(.tint)
                        .padding(10)
                        .background(.tint.opacity(0.12), in: Circle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(Text("multiServer.urls.edit", bundle: .main))
            }
            #endif
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 20)
        .background(focused ? Color.Theme.focusFill : Color.Theme.restFillFaint)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .focusStroke(RoundedRectangle(cornerRadius: 14, style: .continuous), isFocused: focused)
        .focusResponse(.row, isFocused: focused)
        .focusableSurface(true)
        .focused($focused)
        // The hold belongs to the menu below: without this the row switched servers on the way into
        // its own context menu, which is why an inactive row never showed one (Sodalite#75).
        .stableTap(isFocused: focused, longPressOpensMenu: true) {
            if !isActive { onSwitch() }
        }
        .contextMenu {
            Button {
                onToggleDefault()
            } label: {
                Label {
                    Text(isDefault
                         ? "multiServer.row.action.unsetDefault"
                         : "multiServer.row.action.setDefault",
                         bundle: .main)
                } icon: {
                    Image(systemName: isDefault ? "star.slash" : "star")
                }
            }
            if !isActive {
                Button {
                    onSwitch()
                } label: {
                    Label {
                        Text("multiServer.row.action.switch", bundle: .main)
                    } icon: {
                        Image(systemName: "arrow.left.arrow.right")
                    }
                }
            }
            #if !os(tvOS)
            if server.hasEditableAddresses {
                Button {
                    onEditURLs()
                } label: {
                    Label {
                        Text("multiServer.urls.edit", bundle: .main)
                    } icon: {
                        Image(systemName: "link.badge.plus")
                    }
                }
            }
            #endif
            Button(role: .destructive) {
                onRemove()
            } label: {
                Label {
                    Text("multiServer.row.action.remove", bundle: .main)
                } icon: {
                    Image(systemName: "trash")
                }
            }
        }
    }

    @ViewBuilder
    private var badges: some View {
        if isActive {
            StatusPill("multiServer.row.active")
        }
        if isDefault {
            StatusPill("multiServer.row.default")
        }
    }

    /// The address the row names is the one in use: the live route for the active server, the
    /// last-known route for the others. `server.url` is always the internal slot when one is set, so
    /// a phone on cellular showed the home IP under an External tag (Sodalite#225).
    private var shownRoute: ServerRoute? {
        isActive ? dependencies.activeJellyfinRoute : nil
    }

    private var shownURL: URL {
        if let shownRoute, let url = server.url(for: shownRoute) { return url }
        return dependencies.preferredURL(for: server)
    }

    @ViewBuilder
    private var address: some View {
        HStack(spacing: 6) {
            #if !os(tvOS)
            // Labels the address itself rather than sitting among the pills, where a grey
            // External next to Active and Default read as a switched-off state (Sodalite#225).
            if let shownRoute {
                Text(shownRoute == .internal ? "multiServer.route.internal" : "multiServer.route.external",
                     bundle: .main)
                    .fontWeight(.semibold)
                    .fixedSize()
                Text(verbatim: "·")
                    .fixedSize()
            }
            #endif
            // One line, cut in the middle: a long reverse-proxy host keeps its first label and its
            // domain, which are the two parts that tell the addresses apart.
            Text(verbatim: shownURL.host() ?? shownURL.absoluteString)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
    }

    private func avatarCircle(for user: RememberedUser) -> some View {
        // Against THIS row's server, not the active one: the list draws every known server's
        // profiles, and the shared image service answers for whichever is active (Sodalite#119).
        ProfileAvatar(
            name: user.name,
            url: dependencies.profileAvatarURL(user.avatar,
                                               baseURL: dependencies.preferredURL(for: server)),
            diameter: 40,
            font: .caption.bold()
        )
        .overlay(
            Circle()
                .strokeBorder(Color.white.opacity(0.4), lineWidth: 2)
        )
    }
}

private struct PlexAccountSettingsRow: View {
    let name: String
    let onSignOut: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 16) {
            Image(systemName: "person.crop.circle")
                .font(.title2)
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: name)
                    .font(.headline)
                Text("plex.account.row.subtitle", bundle: .main)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text("plex.account.signOut", bundle: .main)
                .font(.callout.weight(.semibold))
                .foregroundStyle(Color.Theme.destructive)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 18)
        .background(focused ? Color.Theme.focusFill : Color.Theme.restFillFaint)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .focusStroke(RoundedRectangle(cornerRadius: 14, style: .continuous), isFocused: focused)
        .focusResponse(.row, isFocused: focused)
        .focusableSurface(true)
        .focused($focused)
        .stableTap(isFocused: focused, perform: onSignOut)
    }
}

private struct AddServerSettingsRow: View {
    let onTap: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 16) {
            Image(systemName: "plus.circle.fill")
                .font(.title2)
                .foregroundStyle(.tint)
            Text("multiServer.settings.add", bundle: .main)
                .font(.headline)
            Spacer()
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 18)
        .background(focused ? Color.Theme.focusFill : Color.Theme.restFillFaint)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .focusStroke(RoundedRectangle(cornerRadius: 14, style: .continuous), isFocused: focused)
        .focusResponse(.row, isFocused: focused)
        .focusableSurface(true)
        .focused($focused)
        .stableTap(isFocused: focused, perform: onTap)
    }
}
