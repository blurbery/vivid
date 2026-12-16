#if os(iOS)
import SwiftUI

/// The server address form on iPhone and iPad. On first run Connect saves
/// the server and moves on to sign-in; in Add Server it only finds the
/// server and opens its sign-in page.
struct ServerSetupView: View {
    var router: AppRouter
    var provider: MediaServerProvider
    var addsServer: Bool

    @State private var form = ServerAddressForm()
    @FocusState private var focusedField: Field?

    private enum Field: Hashable {
        case address, port
    }

    init(router: AppRouter, provider: MediaServerProvider = .silo, addsServer: Bool = false) {
        self.router = router
        self.provider = provider
        self.addsServer = addsServer
    }

    /// The protocol chips and the port are smaller than a finger, so each
    /// takes taps across the height of their row.
    private static let chipRowHeight: CGFloat = 44

    var body: some View {
        AuroraScreen(variant: .server, scrim: .soft) {
            // Twice the room below as above keeps the logo high on the page,
            // where a detail page shows a title's logo.
            Spacer(minLength: 0)
            ProviderLogo(provider: provider, height: 44)
                .frame(maxWidth: .infinity)
                .padding(.bottom, 20)
            heading
            fields
            Spacer(minLength: 0)
            Spacer(minLength: 0)
        }
        .navigationDestination(item: $form.foundServer) { server in
            LoginView(router: router, adding: server)
        }
        // Back, or anything else that takes the page away, stops the search.
        .onDisappear { form.cancel() }
        // On the Duo, Back stands in the side strip as on every other page.
        .duoStripBackButton()
    }

    private var heading: some View {
        VStack(spacing: 8) {
            Text("Connect to \(provider.name)")
                .font(.firstRunTitle)
                .foregroundStyle(Color.auroraInk)
                .multilineTextAlignment(.center)
            Text("Enter the address you use to open \(provider.name) in a browser.")
                .font(.system(size: 15))
                .foregroundStyle(Color.auroraInkSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 28)
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 10) {
                AuroraTextField(
                    label: Text("Server address"),
                    text: $form.address,
                    placeholder: Text(verbatim: provider.serverPlaceholder),
                    focus: $focusedField,
                    equals: .address,
                    contentType: .url,
                    keyboard: .url,
                    submitLabel: .go,
                    onSubmit: connect
                )
                Label("Vivid tries secure HTTPS automatically.", systemImage: "lock.shield")
                    .font(.vividCaption)
                    .foregroundStyle(Color.auroraInkSecondary)
            }
            protocolAndPort
            if let message = form.message {
                AuroraErrorLabel(message)
            }
            if let detected = form.detectedServer, !form.isBusy {
                detectedServerOffer(detected)
            } else {
                Button(action: connect) {
                    form.isBusy ? Text("Connecting…") : Text("Connect")
                }
                .buttonStyle(AuroraPrimaryButtonStyle(isLoading: form.isBusy))
                .disabled(form.isBusy)
            }
            if form.isBusy {
                // Trying every address can take a minute when the host
                // doesn't answer.
                Button("Cancel") { form.cancel() }
                    .buttonStyle(AuroraGhostButtonStyle())
                    .frame(maxWidth: .infinity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: form.message)
        .animation(.easeInOut(duration: 0.2), value: form.detectedServer)
        // A changed address, port or protocol needs checking again.
        .onChange(of: form.address) { form.dismissDetectedServer() }
        .onChange(of: form.port) { form.dismissDetectedServer() }
        .onChange(of: form.protocolChoice) { form.dismissDetectedServer() }
    }

    /// The address answered as another type of server: say which, and offer
    /// to carry on as that type.
    @ViewBuilder
    private func detectedServerOffer(_ detected: ServerAddressForm.DetectedServer) -> some View {
        ServerTypeNotice(detected: detected.provider, chosen: provider)
        Button {
            if addsServer {
                form.findDetectedServer()
            } else {
                form.connectToDetectedServer(router: router)
            }
        } label: {
            Text(verbatim: ServerTypeMismatch.continueTitle(for: detected.provider))
        }
        .buttonStyle(AuroraPrimaryButtonStyle(isLoading: false))
        Button("Cancel") { form.dismissDetectedServer() }
            .buttonStyle(AuroraGhostButtonStyle())
            .frame(maxWidth: .infinity)
    }

    /// Always on the page: three chips and a short field fit on one line.
    private var protocolAndPort: some View {
        VStack(alignment: .leading, spacing: 0) {
            AuroraFieldLabel("Protocol")
            HStack(spacing: 8) {
                ForEach(ServerProtocolChoice.allCases, id: \.self) { choice in
                    let isSelected = form.protocolChoice == choice
                    Button {
                        form.protocolChoice = choice
                    } label: {
                        FirstRunChip(Text(verbatim: choice.title), isSelected: isSelected)
                            .frame(minHeight: Self.chipRowHeight)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    // The fill is the only sign of the choice in use.
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
                Spacer(minLength: 8)
                portField
            }
        }
    }

    private var portField: some View {
        let isFocused = focusedField == .port
        return HStack(spacing: 6) {
            // The field below carries the same label for VoiceOver.
            Text("Port")
                .foregroundStyle(Color.auroraInkSecondary)
                .fixedSize()
                .accessibilityHidden(true)
            ZStack(alignment: .leading) {
                if form.port.isEmpty {
                    Text(verbatim: "8096")
                        .foregroundStyle(Color.auroraInkTertiary)
                        .allowsHitTesting(false)
                }
                TextField(text: $form.port) { Text(verbatim: "") }
                    .focused($focusedField, equals: .port)
                    .keyboardType(AuroraFieldKeyboard.number.keyboardType)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .foregroundStyle(Color.auroraInk)
                    .tint(Color.auroraAccent)
                    .accessibilityLabel(Text("Port"))
            }
            // Room for five digits.
            .frame(width: 46)
        }
        .font(.system(size: 13, weight: .medium))
        .padding(.horizontal, 11)
        // The height and corners of the chips beside it.
        .frame(height: 28)
        .firstRunGlass(in: RoundedRectangle(cornerRadius: 9), isLit: isFocused)
        .frame(minHeight: Self.chipRowHeight)
        .contentShape(Rectangle())
        .onTapGesture { focusedField = .port }
        .animation(VividTheme.springAnimation, value: isFocused)
    }

    private func connect() {
        form.provider = provider
        if addsServer {
            form.find()
        } else {
            form.connect(router: router)
        }
    }
}
#endif
