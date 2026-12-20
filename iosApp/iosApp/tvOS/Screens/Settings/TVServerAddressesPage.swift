#if os(tvOS)
import SwiftUI

extension TVSettingsView {
    /// Every address of one saved server: the main one, which can't be
    /// removed, and any extra ones, with the one this Apple TV uses marked.
    /// Selecting an extra address asks to remove it.
    struct ServerAddressesPage: View {
        let serverID: String
        @State private var registry = ServerRegistry.shared
        @State private var removalCandidate: String?
        @State private var asksToRemove = false
        @State private var failure: String?
        @FocusState private var focus: FocusTarget?

        private enum FocusTarget: Hashable {
            case address(String)
            case addAddress
        }

        init(serverID: String) {
            self.serverID = serverID
        }

        private var entry: ServerEntry? { registry.entry(with: serverID) }

        private func scaled(_ value: CGFloat) -> CGFloat {
            TVSettingsLayout.scaled(value)
        }

        var body: some View {
            let candidate = removalCandidate
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: scaled(8)) {
                    TVSettingsPageHeader(title: "Addresses")
                    if let entry {
                        TVSettingsGroup {
                            ForEach(entry.addresses, id: \.self) { address in
                                addressRow(address, isMain: address == entry.url)
                            }
                            if entry.addresses.count <= ServerRegistry.maximumAlternateAddresses {
                                NavigationLink {
                                    AddServerAddressPage(serverID: serverID)
                                } label: {
                                    HStack(spacing: scaled(16)) {
                                        TVSettingsRowLabel(title: "Add Address")
                                        Spacer(minLength: 0)
                                        Image(systemName: "chevron.right")
                                            .font(.tvSettings(18, weight: .semibold))
                                            .opacity(0.55)
                                    }
                                }
                                .buttonStyle(TVSettingsPaneRowStyle())
                                .focused($focus, equals: .addAddress)
                            }
                        }
                    }
                    TVSettingsFooter("Vivid uses whichever address answers and keeps using it while it works. Shared by every profile on this server through iCloud.")
                    if let failure {
                        TVSettingsFooter(failure)
                    }
                }
                .frame(maxWidth: 1200, alignment: .leading)
                .padding(.horizontal, scaled(24))
                .padding(.vertical, scaled(48))
                .frame(maxWidth: .infinity)
            }
            .environment(\.tvSettingsHasPane, false)
            .tvSettingsPageSurface()
            .defaultFocus($focus, entry?.addresses.dropFirst().first.map(FocusTarget.address) ?? .addAddress)
            .tvSystemAlert("Remove this address?", isPresented: $asksToRemove,
                           message: "\(candidate ?? "") will be removed from this server on your Vivid devices through iCloud.",
                           buttons: [
                               .destructive("Remove") { if let candidate { remove(candidate) } },
                               .cancel("Cancel"),
                           ])
        }

        @ViewBuilder
        private func addressRow(_ address: String, isMain: Bool) -> some View {
            let label = TVSettingsValueLabel(title: Text(verbatim: address),
                                             subtitle: isMain ? Text("Main address") : nil,
                                             value: address == route ? Text("In use") : nil)
            if isMain {
                label
                    .padding(.horizontal, 30).padding(.vertical, 21)
                    .accessibilityElement(children: .combine)
                    .accessibilityHint("The main address can’t be removed")
                    .overlay(alignment: .bottom) {
                        Rectangle().fill(TVSettingsPalette.separator).frame(height: 1).padding(.horizontal, 30)
                    }
            } else {
                Button {
                    failure = nil
                    removalCandidate = address
                    asksToRemove = true
                } label: { label }
                .buttonStyle(TVSettingsPaneRowStyle())
                .focused($focus, equals: .address(address))
                .accessibilityHint("Remove this address")
            }
        }

        /// The address in use. The registry is observed, so this follows a
        /// move made in the background.
        private var route: String { entry.map { registry.route(for: $0) } ?? "" }

        private func remove(_ address: String) {
            // Focus moves to the row that takes the removed one's place.
            let addresses = Array((entry?.addresses ?? []).dropFirst())
            let remaining = addresses.filter { $0 != address }
            let index = addresses.firstIndex(of: address) ?? remaining.count
            let neighbour = remaining.indices.contains(index) ? remaining[index] : remaining.last
            Task {
                if await ServerRouteCoordinator.shared.removeAddress(address, fromServerID: serverID) {
                    if focus == .address(address) || focus == nil {
                        focus = neighbour.map { FocusTarget.address($0) } ?? .addAddress
                    }
                } else {
                    failure = String(localized: "Couldn’t remove the address. Try again.")
                }
            }
        }
    }

    /// Adds an address to one saved server once it answers as that server.
    struct AddServerAddressPage: View {
        let serverID: String
        @State private var address = ""
        @State private var addTask: Task<Void, Never>?
        @State private var failure: String?
        @Environment(\.dismiss) private var dismiss

        private static let addressPlaceholder: String = "server.local:8090"

        init(serverID: String) {
            self.serverID = serverID
        }

        private var isChecking: Bool { addTask != nil }
        private var validAddress: Bool {
            let provider = MediaServerProvider.forServerID(serverID)
            guard case .success(let candidates) = ServerAddressForm.candidates(
                typed: address, portField: "", choice: .auto, provider: provider,
                spelling: ServerRegistry.lowercasedAddress
            ) else { return false }
            return !candidates.isEmpty
        }

        var body: some View {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: TVSettingsLayout.scaled(8)) {
                    TVSettingsPageHeader(title: "Add Address")
                    TVSettingsGroup {
                        TVSettingsInlineField(title: "Address",
                                              detail: "Another address this server answers at, such as its address on your home network.") {
                            TextField(Self.addressPlaceholder, text: $address)
                                .textFieldStyle(.plain)
                                .keyboardType(.URL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                        .disabled(isChecking)
                    }
                    TVSettingsGroup {
                        // One row while checking, so focus stays put.
                        Button(action: add) {
                            if isChecking {
                                TVSettingsRowLabel(title: "Checking address…")
                            } else {
                                TVSettingsRowLabel(title: "Add")
                            }
                        }
                        .buttonStyle(TVSettingsPaneRowStyle())
                    }
                    .tvSettingsEnabled(isChecking || validAddress)
                    .padding(.top, 20)
                    TVSettingsFooter("Vivid checks the address before saving it.")
                    if let failure { TVSettingsFooter(failure) }
                }
                .frame(maxWidth: 1200, alignment: .leading)
                .padding(.horizontal, TVSettingsLayout.scaled(24))
                .padding(.vertical, TVSettingsLayout.scaled(48))
                .frame(maxWidth: .infinity)
            }
            .environment(\.tvSettingsHasPane, false)
            .tvSettingsPageSurface()
            .onExitCommand {
                // Nothing is saved until the check finishes, so Menu stops it
                // and goes back.
                addTask?.cancel()
                addTask = nil
                dismiss()
            }
            .onDisappear {
                addTask?.cancel()
                addTask = nil
            }
        }

        private func add() {
            guard addTask == nil else { return }
            failure = nil
            let typed = address
            addTask = Task {
                let result = await ServerRouteCoordinator.shared.addAddress(typed, toServerID: serverID)
                guard !Task.isCancelled else { return }
                addTask = nil
                switch result {
                case .success:
                    dismiss()
                case .failure(let reason):
                    failure = reason.displayMessage
                }
            }
        }
    }
}
#endif
