#if os(tvOS)
import SwiftUI

private struct WallKey: Hashable {
    let account: TVSavedAccount?
    /// A Vivid PIN set while the page is up hides the profile's posters.
    let isLocked: Bool
    let revision: Int
}

/// Who's watching: the saved profiles at launch, on an arc over a drifting
/// wall of the centred profile's library posters. Choosing one plays the
/// startup animation over the page before the app takes over.
struct TVSavedProfilesScreen: View {
    let router: AppRouter
    @State private var store = TVSavedAccountStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isFinishingHandoff = false
    @State private var path = NavigationPath()
    @State private var posters = TVPosterWallSet.empty
    @State private var postersGeneration = 0
    @State private var hasLoadedWall = false
    @State private var wall = TVPosterWallStore.revision
    /// The profile in the centre of the arc, whose posters the wall shows;
    /// nil on Add Profile, which keeps the wall it finds.
    @State private var wallAccountID: String?
    /// Read from the saved profiles each time, so a profile filled in or
    /// given a PIN after it reached the centre is the one the wall uses.
    private var wallAccount: TVSavedAccount? {
        wallAccountID.flatMap { id in store.accounts.first { $0.id == id } }
    }
    private var handoffDuration: Double { reduceMotion ? 0.2 : 0.55 }

    var body: some View {
        ZStack {
            TVAppBackdrop()
            NavigationStack(path: $path) {
                // The arc and the centred profile's name sit in the middle of
                // the screen, with the title and footer laid over the edges.
                TVProfileOrbit { route in
                    path.append(route)
                } onSelectionChange: { account in
                    wallAccountID = account?.id
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .top) {
                    Text("Who’s watching?")
                        .font(.system(size: 36, weight: .bold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.85))
                        .padding(.top, 84)
                }
                .overlay(alignment: .bottom) {
                    VStack(spacing: 0) {
                        if let error = store.error {
                            Text(error).font(.system(size: 22))
                                .foregroundStyle(.white.opacity(0.7))
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: 1000)
                                .padding(.bottom, 80)
                        }
                        VividCopyrightFooter()
                    }
                    .padding(.bottom, 40)
                }
                .background { TVPosterWall(posters: posters.images, generation: postersGeneration) }
                .toolbar(.hidden, for: .navigationBar)
                .modifier(WhosWatchingBack())
                .navigationDestination(for: TVAccountRoute.self) { route in
                    switch route {
                    case .editor(let id): TVSavedAccountEditor(accountID: id)
                    case .profiles: TVSettingsProfilesPage()
                    }
                }
            }
            .opacity(store.showsAnimation ? 0 : 1)
            .animation(
                .easeInOut(duration: handoffDuration * 0.6).delay(handoffDuration * 0.4),
                value: store.showsAnimation
            )
            .disabled(store.showsAnimation || isFinishingHandoff)
            .accessibilityHidden(store.showsAnimation || isFinishingHandoff)
            if store.showsAnimation {
                VividStartupView(isContentReady: true) {
                    isFinishingHandoff = true
                    withAnimation(.easeInOut(duration: handoffDuration * 0.4)) {
                        store.showsAnimation = false
                    }
                }
                .transition(.opacity)
                .zIndex(1)
            }
        }
        .environment(router)
        // Again when posters are saved while the page is up, as when the
        // signed-in profile's Home loads behind it at launch.
        .task(id: WallKey(
            account: wallAccount, isLocked: wallAccount.map { store.hasPIN($0.id) } ?? false, revision: wall.value
        )) {
            guard let account = wallAccount else { return }
            if hasLoadedWall {
                // Waits for the arc to settle, so turning past several
                // profiles shuffles the wall once.
                do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            }
            // A load overtaken by a newer one doesn't replace its wall.
            let loaded = await TVPosterWallStore.posters(for: account)
            guard !Task.isCancelled else { return }
            hasLoadedWall = true
            guard loaded != posters else { return }
            posters = loaded
            postersGeneration += 1
        }
        .task(id: isFinishingHandoff) {
            guard isFinishingHandoff else { return }
            do { try await Task.sleep(for: .seconds(handoffDuration)) } catch { return }
            isFinishingHandoff = false
        }
    }
}

struct TVAccountCircleStyle: ButtonStyle {
    /// Matches the card's own scale so the focus ring keeps circling a
    /// larger avatar.
    var scale: CGFloat = 1
    func makeBody(configuration: Configuration) -> some View { CircleBody(configuration: configuration, scale: scale) }
    private struct CircleBody: View {
        let configuration: Configuration
        let scale: CGFloat
        @Environment(\.isFocused) private var focused
        var body: some View {
            configuration.label
                .foregroundStyle(.white)
                .overlay(alignment: .top) {
                    Circle().strokeBorder(focused ? Color.white : .clear, lineWidth: 3)
                        .frame(width: (116 * scale).rounded(), height: (116 * scale).rounded())
                        .offset(y: (-4 * scale).rounded())
                }
                .scaleEffect(configuration.isPressed ? 0.98 : (focused ? 1.05 : 1))
                .animation(.easeOut(duration: 0.15), value: focused)
        }
    }
}

/// One saved profile's settings, or adding a profile (and its server): the
/// login, code sign-in and deleting, plus the PIN, the Silo household and
/// signing out for the signed-in profile.
struct TVSavedAccountEditor: View {
    let accountID: String?
    var addingServer = false
    var selectedServerProvider: MediaServerProvider? = nil
    /// Opened from Settings: the page sits beside the shared pane. From
    /// Who's watching and first-run sign-in it keeps its centred column.
    var besidePane = false
    @State private var provider = "Silo"
    @State private var registry = ServerRegistry.shared
    @State private var store = TVSavedAccountStore.shared
    @State private var username = ""
    @State private var password = ""
    @State private var serverURL = ""
    @State private var pin = ""
    @State private var confirmation = ""
    @State private var message: String?
    @State private var showsDeleteConfirm = false
    @State private var pinIsSet = false
    @State private var household = SiloHouseholdSearch()
    @State private var codeSignIn = CodeSignIn()
    /// False when the server takes no passwords and has Device Sign-In.
    @State private var passwordSignIn = true
    /// The host and port `passwordSignIn` answers for.
    @State private var checkedHost: String?
    /// The type a new server's address turned out to be, offered in place of
    /// the one picked, and the type chosen from that offer.
    @State private var detectedProvider: MediaServerProvider?
    @State private var acceptedProvider: MediaServerProvider?
    @State private var checksServerType = false
    /// The address the check itself put in the form, whose answer it holds.
    @State private var shortenedAddress: String?
    /// The password sign-in in progress, stopped when the page goes away.
    @State private var passwordSignInTask: Task<Void, Never>?
    /// A pasted address being checked before a code is asked for.
    @State private var codeCheckTask: Task<Void, Never>?
    /// The Silo servers on the home network, for Add Server.
    @State private var nearby = SiloServerBrowser()
    /// The address last filled in from that list.
    @State private var nearbyAddress: String?
    @FocusState private var focusedRow: SignInRow?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(AppRouter.self) private var router
    @Environment(\.dismiss) private var dismiss
    private var account: TVSavedAccount? { store.accounts.first { $0.id == accountID } }
    /// The address the server is asked at: this device's route for a saved
    /// profile's server, as a code sign-in is.
    private var requestAddress: String {
        account.flatMap { registry.route(forServerID: $0.serverID) }
            ?? account.flatMap { registry.entry(with: $0.serverID)?.url }
            ?? registry.normalizedUserAddress(serverURL)
    }
    /// The sign-in rows focus is tracked on, to move it to Device Sign-In
    /// only when the row it was on goes away.
    private enum SignInRow: Hashable {
        case username, password, submit, codeSignIn, continueDetected
    }
    private var selectedProvider: MediaServerProvider {
        account.map { MediaServerProvider.forServerID($0.serverID) }
            ?? acceptedProvider
            ?? selectedServerProvider
            ?? (MediaServerProvider(rawValue: provider.lowercased()) ?? .silo)
    }
    private var isActive: Bool { accountID != nil && accountID == store.activeID && !store.showsSelector && AuthService.shared.isLoggedIn }
    /// A profile's own page counts only once a new login is started there.
    private var isSigningIn: Bool {
        account.map { store.needsLogin($0) || (!username.isEmpty && username != $0.username) } ?? true || codeSignIn.isActive || !password.isEmpty
    }
    private static var busyHint: String { String(localized: "Vivid is still working on this profile. You can go back once it’s finished.") }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: TVSettingsLayout.scaled(30)) {
                HStack(spacing: TVSettingsLayout.scaled(20)) {
                    Image(systemName: "person.crop.circle")
                        .font(.tvSettings(27, weight: .medium))
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(width: TVSettingsLayout.scaled(62), height: TVSettingsLayout.scaled(62))
                        .background(
                            Color(red: 0.12, green: 0.13, blue: 0.15),
                            in: RoundedRectangle(cornerRadius: TVSettingsLayout.scaled(15.5), style: .continuous)
                        )
                    VStack(alignment: .leading, spacing: TVSettingsLayout.scaled(7)) {
                        (account.map { Text($0.displayName) } ?? Text(addingServer ? "Add Server" : "Add Profile"))
                            .font(.tvSettings(40, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                        Text("Account details and access on this Apple TV.")
                            .font(.tvSettings(20)).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                // Beside the title, so no row moves when a server is found.
                .overlay(alignment: .trailing) { nearbyServers }
                .padding(.bottom, TVSettingsLayout.scaled(12))

                if account == nil {
                    if selectedServerProvider == nil {
                        TVSettingsSectionHeader("SERVER TYPE")
                        TVSettingsGroup {
                            ForEach(["Silo", "Emby", "Jellyfin"], id: \.self) { option in
                                Button {
                                    provider = option
                                    password = ""
                                    store.error = nil
                                } label: {
                                    HStack {
                                        TVSettingsRowLabel(title: option, detail: nil)
                                        Spacer()
                                        if provider == option { Image(systemName: "checkmark") }
                                    }
                                }
                                .buttonStyle(TVSettingsPaneRowStyle())
                            }
                        }
                    }
                    if registry.sortedEntries.contains(where: { MediaServerProvider.forServerID($0.id) == selectedProvider }) {
                        TVSettingsSectionHeader("SAVED SERVERS")
                        TVSettingsGroup {
                            ForEach(registry.sortedEntries.filter { MediaServerProvider.forServerID($0.id) == selectedProvider }) { entry in
                                Button {
                                    serverURL = entry.url
                                    password = ""
                                } label: {
                                    HStack {
                                        TVSettingsRowLabel(title: entry.displayName, detail: entry.url)
                                        Spacer()
                                        // Also ticked when the address typed is one of the server's extra ones.
                                        if ServerRegistry.normalize(url: serverURL) == entry.url
                                            || registry.savedServer(atAddress: registry.normalizedUserAddress(serverURL),
                                                                    provider: selectedProvider)?.id == entry.id {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                                .buttonStyle(TVSettingsPaneRowStyle())
                            }
                        }
                    }
                }
                Group {
                    TVSettingsSectionHeader("ACCOUNT")
                    TVSettingsGroup {
                        if account == nil {
                            TVSettingsFieldRow(title: "Server address", detail: "The address of your media server.") {
                                TextField("Server address", text: $serverURL).textContentType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                            }
                        } else {
                            TVSettingsInfoRow(title: "Server", value: ServerRegistry.shared.entry(with: account!.serverID)?.displayName ?? serverURL)
                            if let name = account!.siloProfileName {
                                TVSettingsInfoRow(title: "Profile", value: name)
                            }
                        }
                        // A server that takes no passwords only offers Device Sign-In.
                        if passwordSignIn {
                            TVSettingsFieldRow(title: "Username", detail: "Your username on this server.") {
                                TextField("Username", text: $username).textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled()
                                    .focused($focusedRow, equals: .username)
                            }
                            TVSettingsFieldRow(title: "Password", detail: "Enter the current password to update your saved login.") {
                                SecureField("Password", text: $password).textContentType(.password)
                                    .focused($focusedRow, equals: .password)
                            }
                            Button {
                                startPasswordSignIn()
                            } label: {
                                TVSettingsRowLabel(title: account?.requiresLogin == true ? "Sign In" : (account == nil ? (addingServer ? "Add Server & Profile" : "Add Profile") : "Update Login"),
                                                   detail: "Check this sign-in and save it on this Apple TV.")
                            }
                            .buttonStyle(TVSettingsPaneRowStyle())
                            .disabled(username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (password.isEmpty && !selectedProvider.usesNativeUser))
                            .focused($focusedRow, equals: .submit)
                            if let detected = detectedProvider {
                                ServerTypeNotice(detected: detected, chosen: selectedProvider, font: .tvSettings(21))
                                    .padding(.horizontal, TVSettingsLayout.scaled(24))
                                    .padding(.vertical, TVSettingsLayout.scaled(12))
                                Button {
                                    acceptedProvider = detected
                                    detectedProvider = nil
                                    // Silo's own sign-in rules, such as Device
                                    // Sign-In only, are read for it first, so
                                    // its password waits for the user.
                                    if detected != .silo { startPasswordSignIn() }
                                } label: {
                                    TVSettingsRowLabel(title: ServerTypeMismatch.continueTitle(for: detected), detail: nil)
                                }
                                .buttonStyle(TVSettingsPaneRowStyle())
                                .focused($focusedRow, equals: .continueDetected)
                            }
                        }
                        if let service = CodeSignIn.Service(selectedProvider) {
                            // One row for starting and replacing a code, so focus stays put.
                            Button { startCodeSignIn(service) } label: {
                                TVSettingsRowLabel(title: codeSignIn.isActive ? Text(service.getNewTitle) : Text("Use \(service.title)"),
                                                   detail: codeSignIn.isActive ? Text(service.replaceBelowText) : Text(service.summary))
                            }
                            .buttonStyle(TVSettingsPaneRowStyle())
                            .disabled((accountID == nil && !store.canAddAccount) || serverURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            .focused($focusedRow, equals: .codeSignIn)
                        }
                    }
                    if account == nil {
                        TVSettingsFooter("Signing in saves this profile and its server together. Saved servers are available in Manage Servers and when adding another profile.")
                    }
                    if codeSignIn.isActive {
                        TVSettingsSectionHeader(codeSignIn.service.title.uppercased())
                        if let approval = codeSignIn.approval {
                            // Silo's approval page, as on the Simkl sign-in.
                            // It isn't focusable.
                            QRCodeView(content: approval.page.absoluteString, size: TVSettingsLayout.scaled(220))
                                .padding(TVSettingsLayout.scaled(12))
                                .background(.white, in: RoundedRectangle(cornerRadius: TVSettingsLayout.scaled(12)))
                                .accessibilityHidden(true)
                        }
                        TVSettingsGroup {
                            if let code = codeSignIn.code {
                                TVSettingsInfoRow(title: codeSignIn.service.codeTitle, value: code)
                            }
                            if let status = codeSignIn.status {
                                TVSettingsInfoRow(title: "Status", value: status)
                            }
                            if let failure = codeSignIn.failure {
                                TVSettingsInfoRow(title: "Status", value: failure)
                            }
                            Button {
                                codeCheckTask?.cancel()
                                if codeSignIn.canCancel { codeSignIn.cancel() }
                            } label: {
                                TVSettingsRowLabel(title: "Cancel \(codeSignIn.service.title)")
                            }
                            .buttonStyle(TVSettingsPaneRowStyle())
                        }
                        TVSettingsFooter(codeSignIn.instructions)
                    }
                }
                if isActive, let account, MediaServerProvider.forServerID(account.serverID) == .silo {
                    householdSection(account)
                }
                if isActive, let account {
                    TVSettingsSectionHeader("ACCOUNT PIN")
                    TVSettingsGroup {
                        TVSettingsFieldRow(title: "New PIN", detail: "Optional. Use four digits to lock this profile.") {
                            SecureField("New four-digit PIN", text: $pin)
                        }
                        TVSettingsFieldRow(title: "Confirm PIN", detail: "Enter the same four digits again.") {
                            SecureField("Confirm PIN", text: $confirmation)
                        }
                        Button {
                            guard pin == confirmation else { message = String(localized: "The PINs don’t match."); return }
                            if store.setPIN(pin, accountID: account.id) {
                                pinIsSet = true; pin = ""; confirmation = ""; message = String(localized: "PIN saved.")
                            }
                        } label: { TVSettingsRowLabel(title: pinIsSet ? "Change PIN" : "Set PIN") }
                        .buttonStyle(TVSettingsPaneRowStyle())
                        if pinIsSet {
                            Button {
                                if store.removePIN(account.id) { pinIsSet = false; message = String(localized: "PIN removed.") }
                            } label: { TVSettingsRowLabel(title: "Remove PIN") }
                            .buttonStyle(TVSettingsPaneRowStyle())
                        }
                    }
                    TVSettingsSectionHeader("SESSION")
                    TVSettingsGroup {
                        Button(role: .destructive) { Task { await store.signOut(router: router) } }
                        label: { TVSettingsRowLabel(title: "Sign Out") }
                        .buttonStyle(TVSettingsPaneRowStyle(isDestructive: true))
                    }
                }
                if account != nil {
                    TVSettingsGroup {
                        Button(role: .destructive) { showsDeleteConfirm = true } label: {
                            TVSettingsRowLabel(title: "Delete Profile")
                        }
                        .buttonStyle(TVSettingsPaneRowStyle(isDestructive: true))
                    }
                }
                if let error = store.error { Text(error).foregroundStyle(Color.requestRose).font(.tvSettings(21)) }
                if let message { Text(message).font(.tvSettings(21)) }
                if store.busy || checksServerType { ProgressView() }
            }
            .frame(maxWidth: besidePane ? TVSettingsLayout.contentWidth : TVSettingsLayout.scaled(1080), alignment: .leading)
            .padding(.horizontal, TVSettingsLayout.scaled(24)).padding(.top, TVSettingsLayout.scaled(48)).padding(.bottom, TVSettingsLayout.scaled(64))
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .frame(maxWidth: besidePane ? TVSettingsLayout.pageWidth : .infinity)
        .modifier(TVSavedAccountEditorPane(isActive: besidePane, accountID: accountID))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(SettingsBackdrop())
        .toolbar(.hidden, for: .navigationBar)
        // Not while a password is checked: the row pressed keeps focus.
        .disabled(store.replacesPages)
        .confirmationDialog("Delete Profile?", isPresented: $showsDeleteConfirm,
                            titleVisibility: .visible, presenting: account) { account in
            Button("Delete Profile", role: .destructive) {
                Task {
                    if await store.deleteAccount(account.id, router: router) { dismiss() }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { account in
            Text("Remove \(account.displayName) and its saved connection from Vivid on your iCloud devices? Other profiles and the actual server account and library won’t be deleted.")
        }
        .onAppear {
            username = account?.username ?? ""
            // A saved profile always shows and signs in to its own server,
            // never the active one.
            if let account {
                serverURL = ServerRegistry.shared.restoreEntry(forServerID: account.serverID)?.url
                    ?? ServerRegistry.address(forServerID: account.serverID) ?? ""
            } else {
                serverURL = addingServer ? "" : ServerRegistry.shared.activeServerUrl
            }
            // Start on the type of the server the address is filled from.
            if account == nil, selectedServerProvider == nil, !addingServer, let active = registry.activeServer {
                provider = MediaServerProvider.forServerID(active.id).name
            }
            pinIsSet = accountID.map { store.hasPIN($0) } ?? false
            store.error = nil
        }
        .modifier(SignInPageHold(isSigningIn: isSigningIn))
        .onDisappear { password = ""; pin = ""; confirmation = ""; codeSignIn.cancel(); passwordSignInTask?.cancel(); codeCheckTask?.cancel(); store.cancelSignInCheck() }
        .task(id: scenePhase) {
            if addingServer, selectedServerProvider == .silo { await nearby.follow(scenePhase) }
        }
        .task {
            // A saved server with extra addresses is signed in to at the one
            // that answers here.
            if let account, store.needsLogin(account) {
                await ServerRouteCoordinator.shared.prepareServer(id: account.serverID)
            }
        }
        .onChange(of: provider) {
            acceptedProvider = nil
            detectedProvider = nil
            if codeSignIn.canCancel { codeSignIn.cancel() }
            if account == nil { serverURL = registry.address(serverURL, keptFor: selectedProvider) }
        }
        .onChange(of: serverURL) {
            // Already checked: the offer or sign-in that follows is for it.
            if serverURL == shortenedAddress { return }
            shortenedAddress = nil
            // Another address is checked again, whichever type was accepted.
            detectedProvider = nil
            acceptedProvider = nil
            if codeSignIn.canCancel { codeSignIn.cancel() }
        }
        .onChange(of: detectedProvider) { _, detected in
            // Only from the row that asked, or from nowhere: focus moved
            // elsewhere during the check stays put.
            if detected != nil {
                if focusedRow == nil || focusedRow == .submit { focusedRow = .continueDetected }
            } else if focusedRow == .continueDetected {
                focusedRow = .submit
            }
        }
        .task(id: "\(selectedProvider.rawValue)|\(requestAddress)") {
            guard selectedProvider == .silo, !requestAddress.isEmpty else {
                passwordSignIn = true
                checkedHost = nil
                return
            }
            // The last answer stays while only the path or scheme is edited, so the
            // fields don't flash back; another server starts with them shown.
            let host = SignInForm.serverKey(for: requestAddress)
            if host != checkedHost {
                passwordSignIn = true
                checkedHost = nil
            }
            if account == nil {
                // Waits for typing to pause before asking a typed address.
                try? await Task.sleep(for: .milliseconds(600))
                guard !Task.isCancelled else { return }
            }
            let offer = await SignInForm.offer(for: selectedProvider, serverURL: requestAddress)
            guard !Task.isCancelled else { return }
            let focusLeaves = passwordSignIn && !offer.passwordSignIn
                && [.username, .password, .submit].contains(focusedRow)
            passwordSignIn = offer.passwordSignIn
            checkedHost = host
            if focusLeaves {
                // The row focus was on is gone.
                focusedRow = .codeSignIn
            }
        }
        .onExitCommand {
            // A sign-in, sign-out or deletion holds the account switch until
            // it finishes and can't be stopped partway, so Menu says to wait
            // instead of doing nothing.
            if store.busy {
                message = Self.busyHint
            } else {
                dismiss()
            }
        }
        .onChange(of: store.busy) { _, busy in
            if !busy, message == Self.busyHint { message = nil }
        }
        .fullScreenCover(item: $household.pinProfile) { profile in
            PINEntryView(profile: profile, onCancel: {
                if let account { household.cancelPIN(for: account) }
            }) { pin in
                guard let account else { return .dismissed }
                return await household.submitPIN(pin, profile: profile, for: account)
            }
        }
    }

    /// Choosing one fills in the address, as a saved server's row does. The
    /// sign-in then checks it like any typed address.
    @ViewBuilder
    private var nearbyServers: some View {
        if !nearby.servers.isEmpty {
            // Always one scroll view, so a button keeps focus when more
            // servers make the row too long.
            ScrollView(.horizontal) { nearbyServerButtons }
                .defaultScrollAnchor(.trailing, for: .alignment)
                .scrollIndicators(.hidden)
                .scrollClipDisabled()
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: TVSettingsLayout.scaled(500))
                .focusSection()
        }
    }

    private var nearbyServerButtons: some View {
        HStack(spacing: TVSettingsLayout.scaled(12)) {
            ForEach(nearby.servers) { server in
                Button {
                    serverURL = server.address
                    nearbyAddress = server.address
                    password = ""
                } label: {
                    Text(verbatim: server.label)
                        .font(.tvSettings(20, weight: .medium))
                        .lineLimit(1)
                }
                .buttonStyle(TVSettingsPaneRowStyle())
                .fixedSize()
            }
        }
    }

    /// Signs in with the username and password once the server type check
    /// allows it. The submit row stays enabled while the type is checked, so
    /// it keeps focus; pressing it again meanwhile does nothing.
    private func startPasswordSignIn() {
        guard !checksServerType, !store.busy else { return }
        // A new check, or a sign-in going ahead, replaces an earlier offer.
        detectedProvider = nil
        codeCheckTask?.cancel()
        passwordSignInTask = Task {
            guard await serverTypeAllowsSignIn() else { return }
            // What was checked, read in the same turn the check ended.
            let address = requestAddress, provider = selectedProvider
            // The sign-in itself is not this task, so leaving the page
            // cancels only the type check: a sign-in that started finishes,
            // including the Home preparation that rebuilds the screens and
            // takes this page away.
            Task { await signInWithPassword(checkedAddress: address, provider: provider) }
        }
    }

    /// Whether the password can go to the address as the selected type. A
    /// new server's address is asked first which type of server it is,
    /// without credentials, so a wrong pick offers the right type instead.
    /// A type taken from that offer is confirmed at its own path, where its
    /// sign-in goes, before the password does. A saved server's address
    /// isn't asked. False once Menu or a code sign-in has stopped the check,
    /// or the address or type changed during it.
    private func serverTypeAllowsSignIn() async -> Bool {
        guard account == nil, !requestAddress.isEmpty,
              registry.savedServer(atAddress: requestAddress, provider: selectedProvider) == nil else { return true }
        let chosen = selectedProvider, address = requestAddress, accepted = acceptedProvider != nil
        checksServerType = true
        let order = accepted ? [chosen] : [chosen] + ServerProduct.otherTypes(than: chosen)
        let answer = await identify(address, order: order, picked: chosen)
        let found = answer?.provider
        checksServerType = false
        guard !Task.isCancelled, address == requestAddress, chosen == selectedProvider else { return false }
        if let answer { takeAddress(answer.address, insteadOf: address) }
        if accepted {
            guard found == chosen else {
                acceptedProvider = nil
                store.error = String(localized: "Couldn’t sign in. Check the server address, username and password, then try again.")
                return false
            }
            return true
        }
        if let found, found != chosen {
            detectedProvider = found
            return false
        }
        // A server picked from the network list isn't trusted with a password
        // until it answers here too.
        if found == nil, nearbyAddress == address {
            store.error = String(localized: "Couldn’t sign in. Check the server address, username and password, then try again.")
            return false
        }
        // Nothing answering, or no type claiming it, signs in as before.
        return true
    }

    /// The type of server at `address` and where it answered. An address
    /// copied from the server's web app is asked as it is, then without the
    /// web app's ending.
    private func identify(_ address: String, order: [MediaServerProvider],
                          picked: MediaServerProvider) async -> (provider: MediaServerProvider, address: String)? {
        for candidate in ServerAddressForm.browserAddresses(address) {
            guard !Task.isCancelled else { return nil }
            if let found = await ServerAddressProbe.identify(candidate, order: order, picked: picked) { return (found, candidate) }
        }
        return nil
    }

    /// Puts the address that answered in the form, keeping what was checked.
    private func takeAddress(_ address: String, insteadOf typed: String) {
        guard address != typed else { return }
        shortenedAddress = address
        serverURL = address
    }

    /// Signs in only to the address and type the check allowed.
    private func signInWithPassword(checkedAddress: String, provider: MediaServerProvider) async {
        guard requestAddress == checkedAddress, selectedProvider == provider else { return }
        _ = await store.authenticate(id: accountID, serverURL: serverURL,
            username: username.trimmingCharacters(in: .whitespacesAndNewlines), password: password, router: router, provider: provider)
        password = ""
    }

    private func startCodeSignIn(_ service: CodeSignIn.Service) {
        // A password sign-in still checking the server type gives way.
        passwordSignInTask?.cancel()
        codeCheckTask?.cancel()
        store.error = nil
        // An address copied from the server's web app, checked as it is for
        // a password sign-in, before the code is asked for.
        if account == nil, ServerAddressForm.withoutWebAppPath(requestAddress) != nil {
            let typed = requestAddress, chosen = selectedProvider
            // An earlier code can't be approved while this is checked.
            if codeSignIn.canCancel { codeSignIn.cancel() }
            codeCheckTask = Task {
                let answer = await identify(typed, order: [chosen], picked: chosen)
                guard !Task.isCancelled, typed == requestAddress, chosen == selectedProvider else { return }
                if let answer, answer.provider == chosen { takeAddress(answer.address, insteadOf: typed) }
                requestCode(service)
            }
            return
        }
        requestCode(service)
    }

    private func requestCode(_ service: CodeSignIn.Service) {
        let address = account.flatMap { registry.entry(with: $0.serverID)?.url } ?? registry.normalizedUserAddress(serverURL)
        // The code is asked for at the address this device uses for a saved
        // profile's server; the sign-in is still saved under its main address.
        let requestAddress = account.flatMap { registry.route(forServerID: $0.serverID) } ?? address
        let accountID = accountID
        let fallback = String(localized: "Couldn’t finish signing in with \(service.title). Please try again.")
        switch service {
        case .jellyfinQuickConnect:
            codeSignIn.startQuickConnect(serverURL: requestAddress) { login in
                let success = await store.authenticate(id: accountID, serverURL: address, username: login.username, password: "",
                                                       router: router, provider: .jellyfin, quickConnect: login)
                return success ? nil : store.error ?? fallback
            }
        case .embyConnect:
            codeSignIn.startEmbyConnect(serverURL: requestAddress) { login in
                let success = await store.authenticate(id: accountID, serverURL: address, username: login.username, password: "",
                                                       router: router, provider: .emby, embyConnect: login)
                return success ? nil : store.error ?? fallback
            }
        case .siloDeviceSignIn:
            codeSignIn.startSiloDeviceSignIn(serverURL: requestAddress) { login in
                let success = await store.authenticate(id: accountID, serverURL: address, username: login.user.username, password: "",
                                                       router: router, provider: .silo, siloDeviceSignIn: login)
                return success ? .signedIn : .failed(message: store.error ?? fallback, sessionKept: store.keeps(login))
            }
        }
    }

    /// Finds the other profiles on this Silo login and adds them here.
    @ViewBuilder
    private func householdSection(_ account: TVSavedAccount) -> some View {
        TVSettingsSectionHeader("HOUSEHOLD")
        TVSettingsGroup {
            switch household.phase {
            case .idle, .failed:
                Button { Task { await household.search(for: account) } } label: {
                    TVSettingsRowLabel(title: household.phase == .failed ? "Try Again" : "Search for Accounts",
                                       detail: "Find the other profiles on this Silo account and add them to this Apple TV.")
                }
                .buttonStyle(TVSettingsPaneRowStyle())
            case .searching:
                HStack(spacing: TVSettingsLayout.scaled(18)) {
                    VividLoadingDots()
                    Text("Searching for accounts")
                        .font(.tvSettings(24, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: TVSettingsLayout.scaled(96))
            case .results:
                if !household.profiles.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(alignment: .top, spacing: TVSettingsLayout.scaled(32)) {
                            ForEach(household.profiles) { profile in
                                Button { Task { await household.choose(profile, for: account) } } label: {
                                    SiloHouseholdTile(profile: profile, account: account,
                                                      isAdding: household.addingID == profile.id,
                                                      avatarSize: TVSettingsLayout.scaled(108))
                                }
                                .buttonStyle(TVAccountCircleStyle(scale: TVSettingsLayout.scale))
                                .disabled(household.addingID != nil)
                            }
                        }
                        .padding(TVSettingsLayout.scaled(24))
                    }
                    .scrollClipDisabled()
                    .focusSection()
                }
                Button { Task { await household.search(for: account) } } label: {
                    TVSettingsRowLabel(title: "Search Again", detail: nil)
                }
                .buttonStyle(TVSettingsPaneRowStyle())
            }
        }
        if let message = household.message {
            TVSettingsFooter(message)
        }
    }
}

/// Unused since `SavedAccountPINEntry` took over. Kept for now, to be removed.
struct TVSavedAccountPINPrompt: View {
    let account: TVSavedAccount
    let onPIN: (String) -> Void
    @State private var pin = ""
    @State private var store = TVSavedAccountStore.shared
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(spacing: 28) {
            Text(account.displayName).font(.system(size: 42, weight: .bold))
            SecureField("Four-digit PIN", text: $pin).frame(width: 480)
            Button("Unlock") { onPIN(pin); pin = "" }
                .buttonStyle(TVSettingsPaneRowStyle()).frame(width: 480)
            if let error = store.error { Text(error).font(.system(size: 22)) }
            Button("Cancel") { dismiss() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { TVAppBackdrop() }
        .onExitCommand { dismiss() }
        .onDisappear { pin = "" }
    }
}
/// A profile's page beside the shared pane, which says what the Account
/// and Add Profile rows on the Settings list say. The wording is worked out
/// first and the page keeps one layout, so signing in or out on the page
/// doesn't rebuild it.
private struct TVSavedAccountEditorPane: ViewModifier {
    let isActive: Bool
    let accountID: String?

    private struct Words {
        var page: String
        var key: String?
        var symbol: String
        var title: Text
        var detail: Text
    }

    private var words: Words {
        guard let accountID else {
            return Words(page: "addProfile", key: "overview.addProfile", symbol: "plus",
                         title: Text("Add Profile"), detail: Text("Sign in to another server."))
        }
        let store = TVSavedAccountStore.shared
        let current = store.accounts.first(where: store.isCurrent)
        // The signed-in profile shows its picture, as on the Settings list.
        guard let current, current.id == accountID else {
            return Words(page: "profile", key: nil, symbol: "person.crop.circle", title: Text("Account"),
                         detail: Text("Account details and access on this Apple TV."))
        }
        let silo = MediaServerProvider.forServerID(current.serverID) == .silo
        return Words(page: "account", key: TVSettingsProfileSection.accountPaneKey, symbol: "person.crop.circle",
                     title: Text("Account"),
                     detail: silo ? Text("PIN, household and sign out.") : Text("PIN and sign out."))
    }

    func body(content: Content) -> some View {
        if isActive {
            let words = words
            content.tvSettingsBesidePane(page: words.page, key: words.key, symbol: words.symbol,
                                         title: words.title, detail: words.detail)
        } else {
            content
        }
    }
}

#endif
