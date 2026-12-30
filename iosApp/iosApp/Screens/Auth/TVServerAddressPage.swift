#if os(tvOS)
import SwiftUI

/// The server address form on Apple TV. Connect saves the server and moves
/// on to sign-in.
struct TVServerSetupView: View {
    var router: AppRouter
    var prefillCurrentServer: Bool
    var provider: MediaServerProvider

    @State private var form = ServerAddressForm()
    @State private var nearby = SiloServerBrowser()
    @FocusState private var focusedTarget: Target?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Target: Hashable {
        case address, advanced, protocolChoice(ServerProtocolChoice), port, connect, cancel
        case continueDetected, dismissDetected
        case nearby(String)
    }

    init(router: AppRouter, prefillCurrentServer: Bool = false, provider: MediaServerProvider = .silo) {
        self.router = router
        self.prefillCurrentServer = prefillCurrentServer
        self.provider = provider
    }

    var body: some View {
        ZStack {
            Color.clear.ignoresSafeArea()
            FirstRunGlow()
            VStack(spacing: 0) {
                HStack {
                    VividLogoView(size: 96)
                    Spacer(minLength: 0)
                }
                Spacer(minLength: 20)
                chooser
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 96)
            .padding(.top, 64)
            .padding(.bottom, 64)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.clear.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .overlay(alignment: .bottom) {
            VividCopyrightFooter()
                .padding(.bottom, 40)
        }
        .ignoresSafeArea()
        .onAppear(perform: prepareForm)
        // Back pops the page, which stops the search here.
        .onDisappear {
            form.cancel()
            nearby.forget()
        }
        // Leaving the page ends this too.
        .task(id: scenePhase) {
            if (prefillCurrentServer ? .active : provider) == MediaServerProvider.silo { await nearby.follow(scenePhase) }
        }
        .onChange(of: form.isBusy) { _, busy in
            // Cancel goes away with the search, so focus returns to Connect.
            // An offer to carry on as another type stands where Connect was.
            if !busy, focusedTarget == .cancel { focusedTarget = form.detectedServer == nil ? .connect : .continueDetected }
        }
        .onChange(of: form.detectedServer) { _, detected in
            // The offer replaces Connect, so focus on Connect (or on the
            // busy Cancel, or nowhere) moves to it, and back to Connect when
            // the offer goes away. Focus elsewhere, such as the address
            // field, stays put.
            if detected != nil {
                if focusedTarget == nil || focusedTarget == .connect || focusedTarget == .cancel {
                    focusedTarget = .continueDetected
                }
            } else if focusedTarget == .continueDetected || focusedTarget == .dismissDetected {
                focusedTarget = .connect
            }
        }
        // A changed address, port or protocol needs checking again.
        .onChange(of: form.address) { form.dismissDetectedServer() }
        .onChange(of: form.port) { form.dismissDetectedServer() }
        .onChange(of: form.protocolChoice) { form.dismissDetectedServer() }
    }

    private var chooser: some View {
        ZStack(alignment: .top) {
            card
                .frame(width: 600, height: 660)
                .focusSection()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            VStack(spacing: 14) {
                Text("Connect this Apple TV")
                    .font(.firstRunTitle)
                    .foregroundStyle(Color.auroraInk)
                Text("Enter the server address with the remote.")
                    .font(.vividCaption)
                    .foregroundStyle(Color.auroraInkSecondary)
                    .opacity(nearby.servers.isEmpty ? 1 : 0)
                    .accessibilityHidden(!nearby.servers.isEmpty)
                    .overlay {
                        // Up from the card reaches it anywhere across the row.
                        NearbySiloServersRow(servers: nearby.servers, focus: $focusedTarget, target: { .nearby($0.id) }, choose: connect)
                            .frame(width: 1100)
                            .focusSection()
                            .offset(y: 8)
                    }
            }
            // Clear of the card, which is centred below and taller for its
            // logo. The title takes no focus.
            .offset(y: -48)
        }
        .frame(maxHeight: .infinity)
        .defaultFocus($focusedTarget, .address, priority: .userInitiated)
    }

    private func connect(to server: NearbySiloServer) {
        guard !form.isBusy else { return }
        form.fill(from: server)
        form.connect(router: router)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 22) {
            // The chosen server's logo heads the card, as a title's logo
            // heads its detail page.
            ProviderLogo(provider: form.provider, height: 56)
            Text("Enter the server address")
                .font(.vividHeadline)
                .foregroundStyle(Color.auroraInk)
            VStack(alignment: .leading, spacing: 10) {
                TVFieldLabel(text: String(localized: "Server address"))
                AuroraInputField(
                    text: $form.address,
                    placeholder: provider.serverPlaceholder,
                    focus: $focusedTarget,
                    equals: .address,
                    isSecure: false,
                    contentType: .URL,
                    keyboard: .URL
                )
            }
            Label("Secure HTTPS is tried automatically.", systemImage: "lock.shield")
                .font(.vividCaption)
                .foregroundStyle(Color.auroraInkSecondary)
            Button {
                withAnimation(VividTheme.springAnimation) { form.showsAdvanced.toggle() }
            } label: {
                HStack(spacing: 10) {
                    Text("Protocol and port")
                    Image(systemName: "chevron.down")
                        .rotationEffect(.degrees(form.showsAdvanced ? 180 : 0))
                }
            }
            .buttonStyle(AuroraGhostButtonStyle())
            .focused($focusedTarget, equals: .advanced)
            if form.showsAdvanced {
                advanced
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
            if let message = form.message {
                TVFormMessage(text: message)
                    .transition(.opacity)
            }
            if let detected = form.detectedServer, !form.isBusy {
                ServerTypeNotice(detected: detected.provider, chosen: form.provider)
            }
            Spacer(minLength: 0)
            // Cancel sits beside Connect so the fixed-height card doesn't
            // grow while a search runs.
            HStack(spacing: 18) {
                if let detected = form.detectedServer, !form.isBusy {
                    Button {
                        form.connectToDetectedServer(router: router)
                    } label: {
                        Text(verbatim: ServerTypeMismatch.continueTitle(for: detected.provider))
                    }
                    .buttonStyle(AuroraPrimaryButtonStyle(isLoading: false))
                    .focused($focusedTarget, equals: .continueDetected)
                    Button("Cancel") { form.dismissDetectedServer() }
                        .buttonStyle(AuroraGhostButtonStyle())
                        .focused($focusedTarget, equals: .dismissDetected)
                } else {
                    Button {
                        form.connect(router: router)
                    } label: {
                        form.isBusy ? Text("Connecting…") : Text("Connect to server")
                    }
                    .buttonStyle(AuroraPrimaryButtonStyle(isLoading: form.isBusy))
                    .focused($focusedTarget, equals: .connect)
                }
                if form.isBusy {
                    Button("Cancel") { form.cancel() }
                        .buttonStyle(AuroraGhostButtonStyle())
                        .focused($focusedTarget, equals: .cancel)
                }
            }
        }
        .padding(46)
        .frame(maxHeight: .infinity, alignment: .top)
        .auroraGlass(cornerRadius: 28)
        .animation(.easeInOut(duration: 0.2), value: form.message)
        .animation(.easeInOut(duration: 0.2), value: form.detectedServer)
        .animation(VividTheme.springAnimation, value: form.showsAdvanced)
    }

    private var advanced: some View {
        HStack(alignment: .top, spacing: 20) {
            VStack(alignment: .leading, spacing: 10) {
                TVFieldLabel(text: String(localized: "Protocol"))
                HStack(spacing: 8) {
                    ForEach(ServerProtocolChoice.allCases, id: \.self) { choice in
                        Button {
                            form.protocolChoice = choice
                        } label: {
                            protocolChip(choice)
                        }
                        .buttonStyle(.vividFlat)
                        .focused($focusedTarget, equals: .protocolChoice(choice))
                        .accessibilityAddTraits(form.protocolChoice == choice ? .isSelected : [])
                    }
                }
                // Centred on the Port field beside them; a long translation
                // shrinks to fit.
                .minimumScaleFactor(0.75)
                .frame(height: FirstRunMetrics.controlHeight)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 10) {
                TVFieldLabel(text: String(localized: "Port"))
                AuroraInputField(
                    text: $form.port,
                    placeholder: String(ServerAddressForm.usualPort(for: form.provider)),
                    focus: $focusedTarget,
                    equals: .port,
                    isSecure: false,
                    contentType: nil,
                    keyboard: .numberPad
                )
            }
            .frame(width: 160)
        }
    }

    /// A protocol choice. A selected chip is as bright as a focused one, so
    /// it is dimmed until it has focus and the focused chip lifts, as the
    /// buttons do: only the control with focus is bright.
    private func protocolChip(_ choice: ServerProtocolChoice) -> some View {
        let isSelected = form.protocolChoice == choice
        let isFocused = focusedTarget == .protocolChoice(choice)
        return FirstRunChip(Text(verbatim: choice.title), isSelected: isSelected, isFocused: isFocused)
            .opacity(isSelected && !isFocused ? 0.6 : 1)
            .scaleEffect(isFocused && !reduceMotion ? 1.08 : 1)
            .shadow(color: Color.auroraAccent.opacity(isFocused ? 0.28 : 0), radius: 14)
            .animation(VividTheme.springAnimation, value: isFocused)
    }

    private func prepareForm() {
        form.provider = prefillCurrentServer ? .active : provider
        if prefillCurrentServer, form.address.isEmpty {
            form.address = AuthService.shared.serverUrl
        }
        #if DEBUG
        if form.address.isEmpty,
           let value = ProcessInfo.processInfo.environment["VIVID_SETUP_SERVER_URL"],
           let url = URL(string: value), url.scheme == "https", url.host != nil {
            form.address = value
        }
        #endif
    }
}

/// An Apple TV form field's caption: uppercase, monospaced and quiet.
private struct TVFieldLabel: View {
    let text: String

    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 15, weight: .semibold, design: .monospaced))
            .tracking(2)
            .foregroundStyle(Color.auroraInkTertiary)
    }
}

/// A rose error line under the form, wrapping onto more lines as needed.
private struct TVFormMessage: View {
    let text: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(Color.requestRose)
            Text(text)
                .font(.vividCaption)
                .foregroundStyle(Color.requestRose)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
#endif
