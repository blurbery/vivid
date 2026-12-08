#if os(iOS)
import SwiftUI

extension SettingsView {
    /// Every address of the active profile's server: the main one, which
    /// can't be removed, and any extra ones, with the one this device uses
    /// ticked. Extra addresses are added here and removed with a swipe.
    struct ServerAddressesPage: View {
        @State private var accounts = TVSavedAccountStore.shared
        @State private var registry = ServerRegistry.shared
        @State private var adding = false
        @State private var addressDraft = ""
        @State private var checking = false
        @State private var addTask: Task<Void, Never>?
        @State private var pendingRemoval: String?
        @State private var failure: String?

        private static let addressPlaceholder: String = "server.local:8090"

        init() {}

        private var serverID: String? { accounts.activeAccount?.serverID }
        private var entry: ServerEntry? { serverID.flatMap { registry.entry(with: $0) } }

        var body: some View {
            List {
                SettingsPageHeader(title: "Addresses", subtitle: "The addresses this server can be reached at.",
                                   systemImage: "server.rack")
                    .settingsPageHeaderRow()
                Section {
                    if let entry {
                        ForEach(entry.addresses, id: \.self) { address in
                            row(address, isMain: address == entry.url)
                        }
                        if entry.addresses.count <= ServerRegistry.maximumAlternateAddresses {
                            Button(action: startAdd) {
                                HStack {
                                    Label("Add Address", systemImage: "plus")
                                    Spacer()
                                    if checking { ProgressView() }
                                }
                            }
                            .foregroundStyle(Color.vividOnSurface)
                            .disabled(checking)
                        }
                    }
                } header: {
                    PhoneSettingsSectionHeader("Addresses")
                } footer: {
                    if let failure {
                        Text(verbatim: failure)
                    } else {
                        Text("Vivid uses whichever address answers and keeps using it while it works. The list is shared with your other Vivid devices through iCloud.")
                    }
                }
            }
            .settingsListChrome()
            .navigationTitle("")
            .alert("Add Address", isPresented: $adding) {
                TextField(Self.addressPlaceholder, text: $addressDraft)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Add") { add(addressDraft) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Another address this server answers at, such as its address on your home network.")
            }
            .alert(
                "Remove this address?",
                isPresented: Binding(
                    get: { pendingRemoval != nil },
                    set: { if !$0 { pendingRemoval = nil } }
                ),
                presenting: pendingRemoval
            ) { address in
                Button("Remove", role: .destructive) { remove(address) }
                Button("Cancel", role: .cancel) {}
            } message: { address in
                Text("\(address) will be removed from this server on your Vivid devices through iCloud.")
            }
            .onDisappear {
                addTask?.cancel()
                addTask = nil
                checking = false
            }
        }

        private func row(_ address: String, isMain: Bool) -> some View {
            let inUse = address == route
            return HStack(spacing: 12) {
                Image(systemName: inUse ? "checkmark.circle.fill" : "server.rack")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(Color.vividOnSurface)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: address)
                        .font(.vividSubheadline)
                        .foregroundStyle(Color.vividOnSurface)
                        .lineLimit(1)
                    if isMain {
                        Text("Main address")
                            .font(.vividCaption)
                            .foregroundStyle(Color.vividSecondaryText)
                            .lineLimit(1)
                    }
                }
                Spacer()
            }
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
            .accessibilityValue(inUse ? Text("In use") : Text(verbatim: ""))
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                if !isMain && !checking {
                    Button(role: .destructive) {
                        pendingRemoval = address
                    } label: {
                        Label("Remove", systemImage: "trash")
                    }
                }
            }
        }

        /// The address in use. The registry is observed, so this follows a
        /// move made in the background.
        private var route: String { entry.map { registry.route(for: $0) } ?? "" }

        private func startAdd() {
            failure = nil
            addressDraft = ""
            adding = true
        }

        private func add(_ typed: String) {
            guard addTask == nil, let serverID else { return }
            failure = nil
            checking = true
            addTask = Task {
                let result = await ServerRouteCoordinator.shared.addAddress(typed, toServerID: serverID)
                guard !Task.isCancelled else { return }
                checking = false
                addTask = nil
                if case .failure(let reason) = result {
                    failure = reason.displayMessage
                }
            }
        }

        private func remove(_ address: String) {
            guard let serverID else { return }
            failure = nil
            Task {
                if !(await ServerRouteCoordinator.shared.removeAddress(address, fromServerID: serverID)) {
                    failure = String(localized: "Couldn’t remove the address. Try again.")
                }
            }
        }
    }
}
#endif
