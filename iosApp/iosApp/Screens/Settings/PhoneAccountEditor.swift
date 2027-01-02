#if os(iOS)
import SwiftUI

extension PhoneSavedProfilesScreen {
    /// Adds a profile, or edits one: its sign-in, Silo household profiles,
    /// PIN, sign out and removal.
    struct AccountEditor: View {
        let accountID: String?

        @State private var store = TVSavedAccountStore.shared
        @State private var codeSignIn = CodeSignIn()
        @State private var approvalBrowser = DeviceApprovalBrowser()
        @State private var household = SiloHouseholdSearch()
        @State private var provider: MediaServerProvider = .silo
        @State private var address = ""
        @State private var username = ""
        @State private var password = ""
        @State private var newPIN = ""
        @State private var confirmPIN = ""
        /// Whether Face ID or Touch ID opens this profile on this device.
        @State private var biometricUnlockOn = false
        /// Shows the PIN pad that turns it on.
        @State private var confirmsBiometricPIN = false
        @State private var message: String?
        @State private var asksToDelete = false
        @State private var isPrepared = false
        /// A pasted address being checked before the sign-in.
        @State private var signInTask: Task<Void, Never>?
        @State private var checksAddress = false
        /// False when the server takes no passwords and has Device Sign-In.
        @State private var passwordSignIn = true
        /// The host and port `passwordSignIn` answers for.
        @State private var checkedHost: String?
        @Environment(AppRouter.self) private var router
        @Environment(\.dismiss) private var dismiss

        private static let providers: [MediaServerProvider] = [.silo, .emby, .jellyfin]

        private var account: TVSavedAccount? {
            accountID.flatMap { id in store.accounts.first { $0.id == id } }
        }

        private var isNew: Bool { accountID == nil }

        private var isActive: Bool {
            accountID != nil && store.activeID == accountID && !store.showsSelector && AuthService.shared.isLoggedIn
        }

        /// A profile's own page counts only once a new login is started there.
        private var isSigningIn: Bool {
            account.map { store.needsLogin($0) || (!username.isEmpty && username != $0.username) } ?? true || codeSignIn.isActive || !password.isEmpty
        }

        private var registeredAddress: String? {
            account.flatMap { ServerRegistry.shared.entry(with: $0.serverID)?.url }
        }

        /// The address a sign-in goes to.
        private var serverURL: String { registeredAddress ?? address }

        /// A saved profile's provider comes from its server, so the check
        /// never runs with the default before `prepare()` sets `provider`.
        private var checkedProvider: MediaServerProvider {
            account.map { MediaServerProvider.forServerID($0.serverID) } ?? provider
        }

        /// The address the server is asked at: this device's route for a
        /// saved profile's server, as a code sign-in is.
        private var requestURL: String {
            account.flatMap { ServerRegistry.shared.route(forServerID: $0.serverID) }
                ?? registeredAddress ?? ServerRegistry.shared.normalizedUserAddress(address)
        }

        private var savedServers: [ServerEntry] {
            ServerRegistry.shared.sortedEntries.filter { MediaServerProvider.forServerID($0.id) == provider }
        }

        var body: some View {
            List {
                header.settingsPageHeaderRow()
                Group {
                    if isNew {
                        serverSection
                    } else {
                        Section {
                            LabeledContent("Server", value: requestURL)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            if let profileName = account?.siloProfileName {
                                LabeledContent("Profile", value: profileName)
                            }
                        }
                    }
                    accountSection
                    if codeSignIn.isActive { codeSection }
                    if isActive, provider == .silo, let account { householdSection(account) }
                    if isActive, let accountID { pinSection(accountID) }
                    if checksAddress || store.isCheckingSignIn {
                        VividLoadingDots(compact: true).frame(maxWidth: .infinity)
                    }
                    if let message {
                        Text(message).font(.footnote).foregroundStyle(.secondary)
                    }
                    if let accountID { removalSection(accountID) }
                }
                .settingsFormRows()
            }
            .settingsFormChrome()
            .onAppear(perform: prepare)
            .task {
                // A saved server with extra addresses is signed in to at the
                // one that answers here.
                if let account, store.needsLogin(account) {
                    await ServerRouteCoordinator.shared.prepareServer(id: account.serverID)
                }
            }
            .task(id: "\(checkedProvider.rawValue)|\(requestURL)") {
                guard checkedProvider == .silo, !requestURL.isEmpty else {
                    passwordSignIn = true
                    checkedHost = nil
                    return
                }
                // The last answer stays while only the path or scheme is edited, so the
                // fields don't flash back; another server starts with them shown.
                let host = SignInForm.serverKey(for: requestURL)
                if host != checkedHost {
                    passwordSignIn = true
                    checkedHost = nil
                }
                if isNew {
                    // Waits for typing to pause before asking a typed address.
                    try? await Task.sleep(for: .milliseconds(600))
                    guard !Task.isCancelled else { return }
                }
                let offer = await SignInForm.offer(for: checkedProvider, serverURL: requestURL)
                guard !Task.isCancelled else { return }
                passwordSignIn = offer.passwordSignIn
                checkedHost = host
            }
            .modifier(SignInPageHold(isSigningIn: isSigningIn))
            .onDisappear {
                codeSignIn.cancel()
                approvalBrowser.close()
                signInTask?.cancel()
                store.cancelSignInCheck()
            }
            .onChange(of: codeSignIn.approval) { _, approval in
                approvalBrowser.follow(approval)
            }
            .onChange(of: address) {
                if codeSignIn.isActive && codeSignIn.canCancel { codeSignIn.cancel() }
            }
            .confirmationDialog("Delete Profile?", isPresented: $asksToDelete, titleVisibility: .visible) {
                Button("Delete Profile", role: .destructive) { delete() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Remove \(account?.displayName ?? "") and its saved connection from Vivid on your iCloud devices? Other profiles and the actual server account and library won’t be deleted.")
            }
            .sheet(item: householdPINProfile) { profile in
                if let account {
                    PINEntryView(profile: profile, onCancel: { household.cancelPIN(for: account) }) { pin in
                        await household.submitPIN(pin, profile: profile, for: account)
                    }
                    .pinEntrySheet()
                    .interactiveDismissDisabled()
                }
            }
            .sheet(isPresented: $confirmsBiometricPIN) {
                if let account { biometricPINSheet(account) }
            }
            .task(id: accountID) { readBiometricUnlock() }
            // The switch shows what is really kept: a PIN changed on another
            // device, or a Keychain change that failed, moves it too.
            .onChange(of: store.biometricUnlockRevision) { readBiometricUnlock() }
        }

        @ViewBuilder
        private var header: some View {
            if let account {
                SettingsPageHeader(title: Text(account.displayName), subtitle: Text("Account details and access on this device."),
                                   systemImage: "person.crop.circle")
            } else {
                SettingsPageHeader(title: "Add Profile", subtitle: "Account details and access on this device.",
                                   systemImage: "person.crop.circle")
            }
        }

        // MARK: Sections

        private var serverSection: some View {
            Section {
                Picker("Server Provider", selection: providerSelection) {
                    ForEach(Self.providers, id: \.self) { Text(verbatim: $0.name).tag($0) }
                }
                if !savedServers.isEmpty {
                    Picker("Saved Server", selection: savedServerSelection) {
                        Text("Enter an address").tag("")
                        ForEach(savedServers) { Text(verbatim: $0.displayName).tag($0.url) }
                    }
                }
            } header: { PhoneSettingsSectionHeader("Server") }
        }

        /// The saved server the typed address belongs to, including one of
        /// its extra addresses, so typing a home address still shows that
        /// server. The address typed stays as it is.
        private var savedServerSelection: Binding<String> {
            Binding(get: {
                ServerRegistry.shared.savedServer(atAddress: ServerRegistry.shared.normalizedUserAddress(address),
                                                  provider: provider)?.url ?? address
            }, set: { address = $0 })
        }

        private var providerSelection: Binding<MediaServerProvider> {
            Binding(get: { provider }, set: { newValue in
                if codeSignIn.isActive && codeSignIn.canCancel { codeSignIn.cancel() }
                provider = newValue
                if isNew { address = ServerRegistry.shared.address(address, keptFor: newValue) }
            })
        }

        private var accountSection: some View {
            Section {
                if isNew {
                    TextField("Server address", text: $address)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                }
                // A server that takes no passwords only offers Device Sign-In.
                if passwordSignIn {
                    LabeledContent("Username") {
                        TextField("Username", text: $username, prompt: Text("Required"))
                            .multilineTextAlignment(.trailing)
                            .textContentType(.username)
                    }
                    LabeledContent("Password") {
                        SecureField("Password", text: $password, prompt: provider == .silo ? Text("Required") : Text("Optional"))
                            .multilineTextAlignment(.trailing)
                            .textContentType(.password)
                    }
                    Button(submitTitle, action: submit)
                        .disabled(submitDisabled)
                }
                if !codeSignIn.isActive, let service = CodeSignIn.Service(provider) {
                    Button("Use \(service.title)") { startCodeSignIn(service) }
                        .disabled((isNew && !store.canAddAccount) || store.busy || checksAddress || serverURL.isEmpty)
                }
            } header: { PhoneSettingsSectionHeader("Account") }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
        }

        private var submitTitle: LocalizedStringKey {
            if isNew { return "Add Profile" }
            if let account, store.needsLogin(account) { return "Sign In" }
            return "Update Login"
        }

        private var submitDisabled: Bool {
            (isNew && !store.canAddAccount) || store.busy || checksAddress || (provider == .silo && password.isEmpty)
                || username.isEmpty || serverURL.isEmpty
        }

        private var codeSection: some View {
            let service = codeSignIn.service
            return Section {
                if let code = codeSignIn.code {
                    SettingsApprovalCode(instruction: "Approve this sign-in with the code", code: code)
                }
                if let status = codeSignIn.status {
                    LabeledContent("Status") {
                        if case .waiting = codeSignIn.phase {
                            Text("Waiting for approval")
                        } else {
                            HStack(spacing: 12) {
                                VividLoadingDots(compact: true)
                                Text(status)
                            }
                        }
                    }
                }
                if let approval = codeSignIn.approval {
                    // Closing the page doesn't end the sign-in.
                    Button { approvalBrowser.open(approval.page) } label: {
                        SettingsExternalAction(title: "Open Approval Page Again")
                    }
                }
                if let failure = codeSignIn.failure {
                    Text(failure).foregroundStyle(.secondary)
                    Button(service.getNewTitle) { startCodeSignIn(service) }
                }
                Button("Cancel", role: .cancel) { codeSignIn.cancel() }
                    .disabled(!codeSignIn.canCancel)
            } header: {
                PhoneSettingsSectionHeader(service.title)
            } footer: {
                Text(codeSignIn.instructions)
            }
        }

        private func householdSection(_ account: TVSavedAccount) -> some View {
            Section {
                switch household.phase {
                case .idle:
                    Button("Search for Accounts") { Task { await household.search(for: account) } }
                case .searching:
                    HStack(spacing: 12) {
                        VividLoadingDots(compact: true)
                        Text("Searching for accounts").foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 6)
                case .results:
                    Button("Search Again") { Task { await household.search(for: account) } }
                    ForEach(household.profiles) { profile in
                        HStack(spacing: 12) {
                            Text(profile.name)
                            if profile.hasPin { Image(systemName: "lock.fill").font(.caption) }
                            Spacer()
                            if household.addingID == profile.id {
                                VividLoadingDots(compact: true)
                            } else {
                                Button { Task { await household.choose(profile, for: account) } } label: {
                                    Text("Add")
                                        .font(.subheadline.weight(.medium))
                                        .padding(.horizontal, 16)
                                        .frame(minHeight: 34)
                                        .background(Color.secondary.opacity(0.3), in: Capsule())
                                        .frame(minHeight: 44)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .disabled(household.addingID != nil)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                    // The search returns only missing profiles. Show the saved
                    // members of this same Silo login alongside its results.
                    ForEach(store.accounts) { member in
                        if member.id != account.id, member.serverID == account.serverID,
                           member.userID == account.userID, let name = member.siloProfileName {
                            LabeledContent { Text("Added") } label: { Text(verbatim: name) }
                        }
                    }
                case .failed:
                    Button("Try Again") { Task { await household.search(for: account) } }
                }
                if let note = household.message {
                    Text(note).font(.footnote).foregroundStyle(.secondary)
                }
            } header: {
                PhoneSettingsSectionHeader("Household")
            } footer: {
                Text("Find the other profiles on this Silo account and add them to this device. Each one gets its own Vivid profile.")
            }
        }

        private var householdPINProfile: Binding<UserProfile?> {
            Binding(get: { household.pinProfile }, set: { household.pinProfile = $0 })
        }

        private func pinDigits(_ binding: Binding<String>) -> Binding<String> {
            Binding(get: { binding.wrappedValue }, set: { input in
                binding.wrappedValue = String(input.filter { $0.isASCII && $0.isNumber }.prefix(4))
            })
        }

        @ViewBuilder
        private func pinSection(_ id: String) -> some View {
            let hasPIN = store.hasPIN(id)
            // Offered once the profile has a PIN, on a device with Face ID
            // or Touch ID set up.
            let biometricKind = hasPIN ? store.availableBiometricKind : nil
            Section {
                LabeledContent("New PIN") {
                    SecureField("New PIN", text: pinDigits($newPIN), prompt: Text("4 digits"))
                        .multilineTextAlignment(.trailing)
                        .keyboardType(.numberPad)
                }
                LabeledContent("Confirm PIN") {
                    SecureField("Confirm PIN", text: pinDigits($confirmPIN), prompt: Text("4 digits"))
                        .multilineTextAlignment(.trailing)
                        .keyboardType(.numberPad)
                }
                Button(hasPIN ? "Change PIN" : "Set PIN") { savePIN(id) }
                    .disabled(store.busy || newPIN.count != 4 || newPIN != confirmPIN)
                if hasPIN {
                    Button("Remove PIN") {
                        if store.removePIN(id) {
                            message = String(localized: "PIN removed")
                        } else {
                            message = String(localized: "Couldn’t remove the PIN.")
                        }
                    }
                }
            } header: {
                PhoneSettingsSectionHeader("PIN Protection")
            }
            if let biometricKind {
                Section {
                    Toggle(biometricKind.unlockTitle, isOn: Binding(get: { biometricUnlockOn }, set: { isOn in
                        if isOn {
                            // On once the PIN is typed on the pad.
                            confirmsBiometricPIN = true
                        } else {
                            store.disableBiometricUnlock(id)
                        }
                    }))
                } footer: {
                    Text("\(biometricKind.name) can open this profile on this device without typing its PIN. Changing the PIN on another device turns this off.")
                }
            }
        }

        private func readBiometricUnlock() {
            biometricUnlockOn = accountID.map { store.biometricUnlockKind(for: $0) != nil } ?? false
        }

        /// Asks for the profile's PIN before Face ID or Touch ID may stand
        /// in for it, on the same pad that unlocks the profile.
        private func biometricPINSheet(_ account: TVSavedAccount) -> some View {
            PINEntryView(account: account, onCancel: { confirmsBiometricPIN = false }) { pin in
                guard store.enableBiometricUnlock(account.id, pin: pin) else {
                    let reason = store.error ?? String(localized: "Couldn’t save the PIN.")
                    store.error = nil
                    return .rejected(reason)
                }
                confirmsBiometricPIN = false
                return .accepted
            }
            .pinEntrySheet()
        }

        private func removalSection(_ id: String) -> some View {
            Section {
                if isActive {
                    Button(role: .destructive) {
                        Task { await store.signOut(router: router) }
                    } label: {
                        Text("Sign Out").frame(maxWidth: .infinity)
                    }
                    .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                }
                Button(role: .destructive) { asksToDelete = true } label: {
                    Text("Delete Profile").frame(maxWidth: .infinity)
                }
                .disabled(store.busy)
                .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
            }
        }

        // MARK: Actions

        private func prepare() {
            guard !isPrepared else { return }
            isPrepared = true
            if let account {
                provider = MediaServerProvider.forServerID(account.serverID)
                username = account.username
                address = registeredAddress ?? ""
            } else {
                address = ServerRegistry.shared.activeServerUrl
                provider = MediaServerProvider.forServerID(ServerRegistry.shared.activeServerId)
            }
        }

        private func submit() {
            message = nil
            let login = (username: username, password: password)
            signInTask = Task {
                guard let url = await answeringAddress() else { return }
                // Not this task: signing in replaces this page, which would
                // cancel what's left of it.
                Task { await signIn(at: url, username: login.username, password: login.password) }
            }
        }

        private func signIn(at url: String, username: String, password entered: String) async {
            let signedIn = await store.authenticate(id: accountID, serverURL: url, username: username,
                                                    password: entered, router: router, provider: provider)
            password = ""
            if signedIn {
                dismiss()
            } else {
                // Shown here, so Who's watching has nothing left to say.
                message = store.error
                store.error = nil
            }
        }

        /// The address to sign in at. One copied from a server's web app is
        /// tried as it is, then without the web app's ending. Nil once the
        /// page has gone or its server was changed meanwhile.
        private func answeringAddress() async -> String? {
            let typed = serverURL, chosen = provider
            guard isNew else { return typed }
            let normalized = ServerRegistry.shared.normalizedUserAddress(typed)
            guard ServerAddressForm.withoutWebAppPath(normalized) != nil else { return typed }
            checksAddress = true
            defer { checksAddress = false }
            let found = await ServerAddressForm.answering(normalized, provider: chosen)
            guard !Task.isCancelled, serverURL == typed, provider == chosen else { return nil }
            if found != normalized { address = found }
            return found
        }

        private func startCodeSignIn(_ service: CodeSignIn.Service) {
            message = nil
            signInTask = Task {
                guard await answeringAddress() != nil else { return }
                requestCode(service)
            }
        }

        private func requestCode(_ service: CodeSignIn.Service) {
            let url = registeredAddress ?? ServerRegistry.shared.normalizedUserAddress(address)
            // The code is asked for at the address this device uses for a
            // saved profile's server; the sign-in is still saved under its
            // main address.
            let requestURL = account.flatMap { ServerRegistry.shared.route(forServerID: $0.serverID) } ?? url
            switch service {
            case .jellyfinQuickConnect:
                codeSignIn.startQuickConnect(serverURL: requestURL) { login in
                    await finishCodeSignIn(service, url: url, username: login.username, quickConnect: login)
                }
            case .embyConnect:
                codeSignIn.startEmbyConnect(serverURL: requestURL) { login in
                    await finishCodeSignIn(service, url: url, username: login.username, embyConnect: login)
                }
            case .siloDeviceSignIn:
                codeSignIn.startSiloDeviceSignIn(serverURL: requestURL) { login in
                    let message = await finishCodeSignIn(service, url: url, username: login.user.username, siloDeviceSignIn: login)
                    return message.map { .failed(message: $0, sessionKept: store.keeps(login)) } ?? .signedIn
                }
            }
        }

        /// Saves an approved code sign-in. Returns the message to show when
        /// it couldn't be saved.
        private func finishCodeSignIn(_ service: CodeSignIn.Service, url: String, username: String,
                                      quickConnect: JellyfinLogin? = nil, embyConnect: EmbyLogin? = nil,
                                      siloDeviceSignIn: LoginResponse? = nil) async -> String? {
            let signedIn = await store.authenticate(id: accountID, serverURL: url, username: username, password: "",
                                                    router: router, provider: provider, quickConnect: quickConnect,
                                                    embyConnect: embyConnect, siloDeviceSignIn: siloDeviceSignIn)
            if signedIn {
                dismiss()
                return nil
            }
            return store.error ?? String(localized: "Couldn’t finish signing in with \(service.title). Please try again.")
        }

        private func savePIN(_ id: String) {
            guard newPIN == confirmPIN else {
                message = String(localized: "The PINs don’t match.")
                return
            }
            if store.setPIN(newPIN, accountID: id) {
                message = String(localized: "PIN saved")
                newPIN = ""
                confirmPIN = ""
            } else {
                message = store.error
            }
        }

        private func delete() {
            guard let accountID else { return }
            Task {
                if await store.deleteAccount(accountID, router: router) { dismiss() }
            }
        }
    }
}
#endif
