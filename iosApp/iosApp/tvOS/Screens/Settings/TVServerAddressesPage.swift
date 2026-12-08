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
                    TVSettingsPageHeader(title: Text("Addresses"), subtitle: Text("The addresses this server can be reached at."))
                        .icon(.symbol("server.rack"))
                        .padding(.horizontal, scaled(24))
                        .padding(.bottom, scaled(18))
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
                                        Image(systemName: "plus")
                                            .font(.tvSettings(22, weight: .semibold))
                                            .frame(width: scaled(28))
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
                    TVSettingsFooter("Vivid uses whichever address answers and keeps using it while it works. The list is shared with your other Vivid devices through iCloud.")
                    if let failure {
                        TVSettingsFooter(failure)
                    }
                }
                .frame(maxWidth: TVSettingsLayout.contentWidth, alignment: .leading)
                .padding(.horizontal, scaled(24))
                .padding(.vertical, scaled(48))
                .frame(maxWidth: .infinity)
            }
            .tvSettingsPageSurface()
            .defaultFocus($focus, entry.map { FocusTarget.address($0.url) } ?? .addAddress)
            .tvSystemAlert("Remove this address?", isPresented: $asksToRemove,
                           message: "\(candidate ?? "") will be removed from this server on your Vivid devices through iCloud.",
                           buttons: [
                               .destructive("Remove") { if let candidate { remove(candidate) } },
                               .cancel("Cancel"),
                           ])
        }

        private func addressRow(_ address: String, isMain: Bool) -> some View {
            let inUse = address == route
            return Button {
                // The main address can't be removed.
                guard !isMain else { return }
                failure = nil
                removalCandidate = address
                asksToRemove = true
            } label: {
                HStack(spacing: scaled(18)) {
                    Image(systemName: inUse ? "checkmark.circle.fill" : "server.rack")
                        .font(.tvSettings(24, weight: .medium))
                        .frame(width: scaled(34))
                    VStack(alignment: .leading, spacing: scaled(4)) {
                        Text(verbatim: address)
                            .font(.tvSettings(26, weight: .medium))
                            .lineLimit(1)
                        if isMain {
                            Text("Main address")
                                .font(.tvSettings(19))
                                .opacity(0.62)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: scaled(16))
                    if inUse {
                        Text("In use")
                            .font(.tvSettings(19, weight: .semibold))
                            .opacity(0.72)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
            }
            .buttonStyle(TVSettingsPaneRowStyle())
            .focused($focus, equals: .address(address))
            .accessibilityHint(isMain ? Text("The main address can’t be removed") : Text("Remove this address"))
        }

        /// The address in use. The registry is observed, so this follows a
        /// move made in the background.
        private var route: String { entry.map { registry.route(for: $0) } ?? "" }

        private func remove(_ address: String) {
            // Focus moves to the row that takes the removed one's place.
            let addresses = entry?.addresses ?? []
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
        private var mainAddress: String { ServerRegistry.shared.entry(with: serverID)?.url ?? "" }

        var body: some View {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: TVSettingsLayout.scaled(8)) {
                    TVSettingsPageHeader(title: Text("Add Address"), subtitle: Text(verbatim: mainAddress))
                        .icon(.symbol("server.rack"))
                        .padding(.horizontal, TVSettingsLayout.scaled(24))
                        .padding(.bottom, TVSettingsLayout.scaled(18))
                    TVSettingsGroup {
                        TVSettingsFieldRow(title: "Address",
                                           detail: "Another address this server answers at, such as its address on your home network.") {
                            TextField(Self.addressPlaceholder, text: $address)
                                .textFieldStyle(.plain)
                                .keyboardType(.URL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                        .disabled(isChecking)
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
                    if let failure {
                        TVSettingsFooter(failure)
                    }
                }
                .frame(maxWidth: TVSettingsLayout.contentWidth, alignment: .leading)
                .padding(.horizontal, TVSettingsLayout.scaled(24))
                .padding(.vertical, TVSettingsLayout.scaled(48))
                .frame(maxWidth: .infinity)
            }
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
