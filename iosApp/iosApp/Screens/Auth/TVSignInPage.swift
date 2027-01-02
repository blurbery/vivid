#if os(tvOS)
import SwiftUI

/// First-run sign-in on Apple TV: a password, or a code approved on another
/// device (Quick Connect, Emby Connect or Silo's device sign-in, which also
/// shows a QR code of its approval page). A Silo server reached through a
/// network that knows this Apple TV's owner offers that first.
struct TVLoginView: View {
    var router: AppRouter

    @State private var form = SignInForm()
    @State private var codeSignIn = CodeSignIn()
    @State private var offer = SignInForm.Offer()
    /// The password form was chosen, or already in use, when the server also
    /// offers a network sign-in.
    @State private var prefersPassword = false
    @State private var showsPassword = false
    @FocusState private var focusedTarget: Target?

    private enum Target: Hashable {
        case username, password, reveal, signIn, offer, usePassword, newCode, otherServer, network, passwordForm
    }

    init(router: AppRouter) {
        self.router = router
    }

    private var host: String? { SignInForm.hostLabel(for: AuthService.shared.serverUrl) }

    var body: some View {
        ZStack {
            Color.clear.ignoresSafeArea()
            FirstRunGlow()
            VStack(spacing: 0) {
                HStack(spacing: 18) {
                    VividLogoView(size: 96)
                    if let host {
                        FirstRunChip(Text(verbatim: host))
                    }
                    Spacer(minLength: 0)
                }
                Spacer(minLength: 28)
                card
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
        .onAppear { focusedTarget = .username }
        .modifier(SignInPageHold())
        .onDisappear {
            codeSignIn.cancel()
            form.leaveNetworkSignIn()
        }
        .task {
            let found = await SignInForm.offer(for: .active, serverURL: ServerRegistry.shared.activeServerRoute,
                                                   includesNetworkSignIn: true)
            // Someone already signing in with a password keeps the form.
            if found.passwordSignIn, form.isInUse { prefersPassword = true }
            offer = found
            let removed: [Target?] = [nil, .username, .password, .reveal, .signIn]
            if !offer.passwordSignIn || networkSignIn != nil, !codeSignIn.isActive, !form.isBusy,
               removed.contains(focusedTarget) {
                // The field focus was on is gone. Checked again when focus
                // moves, in case it went to Use another server meanwhile.
                moveFocus(to: networkSignIn != nil ? .network : .offer, onlyFrom: removed)
            }
        }
    }

    /// The network sign-in the card shows, unless the password form is shown
    /// instead.
    private var networkSignIn: SiloNetworkSignIn? { prefersPassword ? nil : offer.networkSignIn }

    private var card: some View {
        VStack(alignment: .leading, spacing: 24) {
            // The server's logo heads the card, as a title's logo heads its
            // detail page.
            ProviderLogo(provider: .active, height: 56)
            if codeSignIn.isActive {
                codeFields
            } else if let networkSignIn {
                networkFields(networkSignIn)
            } else if offer.passwordSignIn {
                passwordFields
            } else if let service = offer.codeService {
                deviceSignInOnly(service)
            }
            bottomRow
        }
        .padding(46)
        .frame(maxWidth: 780, alignment: .leading)
        .auroraGlass(cornerRadius: 28)
        .animation(.easeInOut(duration: 0.2), value: form.message)
        .animation(.easeInOut(duration: 0.2), value: codeSignIn.phase)
        .focusSection()
    }

    @ViewBuilder
    private var passwordFields: some View {
        Text("Sign in with a password")
            .font(.firstRunTitle)
            .foregroundStyle(Color.auroraInk)
        if let host {
            Text("Use the account credentials for \(host).")
                .font(.vividBody)
                .foregroundStyle(Color.auroraInkSecondary)
        }
        VStack(alignment: .leading, spacing: 10) {
            TVFieldLabel(text: String(localized: "Username"))
            AuroraInputField(
                text: $form.username,
                placeholder: "yourname",
                inputTitle: "Username",
                focus: $focusedTarget,
                equals: .username,
                isSecure: false,
                contentType: .username,
                keyboard: .default
            )
            .submitLabel(.next)
            .onSubmit { moveFocus(to: .password) }
        }
        VStack(alignment: .leading, spacing: 10) {
            TVFieldLabel(text: String(localized: "Password"))
            HStack(spacing: 12) {
                AuroraInputField(
                    text: $form.password,
                    placeholder: Self.passwordPlaceholder,
                    inputTitle: String(localized: "Password"),
                    focus: $focusedTarget,
                    equals: .password,
                    isSecure: !showsPassword,
                    contentType: .password,
                    keyboard: .default
                )
                .submitLabel(.done)
                .onSubmit { moveFocus(to: .signIn) }
                Button {
                    showsPassword.toggle()
                } label: {
                    Image(systemName: showsPassword ? "eye.slash.fill" : "eye.fill")
                        .font(.system(size: 22, weight: .medium))
                }
                .buttonStyle(TVIconButtonStyle())
                .accessibilityLabel(showsPassword ? Text("Hide password") : Text("Show password"))
                .disabled(focusedTarget != .password && focusedTarget != .reveal)
                .focused($focusedTarget, equals: .reveal)
            }
        }
        if let message = form.message {
            TVFormMessage(text: message)
                .transition(.opacity)
        }
        Button {
            form.signIn(router: router)
        } label: {
            form.isBusy ? Text("Signing in…") : Text("Sign in")
        }
        .buttonStyle(AuroraPrimaryButtonStyle(isLoading: form.isBusy))
        .padding(.top, 4)
        .focused($focusedTarget, equals: .signIn)
    }

    /// For a server reached through a network that knows this device's owner.
    @ViewBuilder
    private func networkFields(_ network: SiloNetworkSignIn) -> some View {
        Text("Sign in")
            .font(.firstRunTitle)
            .foregroundStyle(Color.auroraInk)
        if let message = form.message {
            TVFormMessage(text: message)
                .transition(.opacity)
        }
        Button {
            form.signIn(with: network, adding: nil, router: router)
        } label: {
            SiloNetworkSignInLabel(signIn: network, isBusy: form.isBusy)
        }
        .buttonStyle(AuroraPrimaryButtonStyle(isLoading: form.isBusy))
        .padding(.top, 4)
        .focused($focusedTarget, equals: .network)
        if offer.passwordSignIn {
            Button("Use a password instead") {
                showPasswordForm(true)
            }
            .buttonStyle(AuroraGhostButtonStyle())
            .disabled(form.isBusy)
            .focused($focusedTarget, equals: .passwordForm)
        }
    }

    /// For a server that takes no passwords: Device Sign-In is the way in.
    @ViewBuilder
    private func deviceSignInOnly(_ service: CodeSignIn.Service) -> some View {
        Text(verbatim: service.signInTitle)
            .font(.firstRunTitle)
            .foregroundStyle(Color.auroraInk)
        Text("This server doesn’t use passwords. Sign in with \(service.title) instead.")
            .font(.vividBody)
            .foregroundStyle(Color.auroraInkSecondary)
            .fixedSize(horizontal: false, vertical: true)
        if let message = form.message {
            TVFormMessage(text: message)
                .transition(.opacity)
        }
        Button {
            startCodeSignIn(service)
            moveFocus(to: .usePassword)
        } label: {
            Text("Use \(service.title)")
        }
        .buttonStyle(AuroraPrimaryButtonStyle())
        .disabled(form.isBusy)
        .padding(.top, 4)
        .focused($focusedTarget, equals: .offer)
    }

    @ViewBuilder
    private var codeFields: some View {
        let service = codeSignIn.service
        Text(verbatim: service.signInTitle)
            .font(.firstRunTitle)
            .foregroundStyle(Color.auroraInk)
        if let code = codeSignIn.code, let approval = codeSignIn.approval {
            // The QR code sits beside the instructions and code, as on the
            // Simkl sign-in. It isn't focusable.
            HStack(alignment: .center, spacing: 32) {
                QRCodeView(content: approval.page.absoluteString, size: 220)
                    .padding(12)
                    .background(.white, in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 16) {
                    codeInstructions
                    Text(verbatim: code)
                        .font(.system(size: 56, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Color.auroraInk)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .accessibilityLabel(service.codeAccessibilityLabel(code))
                }
            }
        } else {
            codeInstructions
            if let code = codeSignIn.code {
                Text(verbatim: code)
                    .font(.system(size: 76, weight: .semibold, design: .monospaced))
                    .tracking(14)
                    .foregroundStyle(Color.auroraInk)
                    .accessibilityLabel(service.codeAccessibilityLabel(code))
            }
        }
        if let status = codeSignIn.status {
            HStack(spacing: 14) {
                ProgressView()
                Text(verbatim: status)
                    .font(.vividCaption)
                    .foregroundStyle(Color.auroraInkSecondary)
            }
        }
        if let failure = codeSignIn.failure {
            TVFormMessage(text: failure)
                .transition(.opacity)
            Button {
                startCodeSignIn(service)
            } label: {
                Text(verbatim: service.getNewLabel)
            }
            .buttonStyle(AuroraPrimaryButtonStyle())
            .focused($focusedTarget, equals: .newCode)
        }
    }

    private var codeInstructions: some View {
        Text(verbatim: codeSignIn.instructions)
            .font(.vividBody)
            .foregroundStyle(Color.auroraInkSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var bottomRow: some View {
        HStack(spacing: 18) {
            if codeSignIn.isActive {
                // Stays enabled so focus isn't pushed off the button while
                // an approved code finishes signing in.
                Button {
                    guard codeSignIn.canCancel else { return }
                    codeSignIn.cancel()
                    moveFocus(to: .offer)
                } label: {
                    // With no password form to go back to, this only cancels.
                    offer.passwordSignIn && networkSignIn == nil ? Text("Use a password instead") : Text("Cancel")
                }
                .buttonStyle(AuroraGhostButtonStyle())
                .focused($focusedTarget, equals: .usePassword)
            } else if prefersPassword, let network = offer.networkSignIn {
                // Back to the network sign-in, which has Device Sign-In
                // beside it: the row has room for one of the two.
                Button {
                    showPasswordForm(false)
                } label: {
                    Text("Use \(network.provider)")
                }
                .buttonStyle(AuroraGhostButtonStyle())
                .disabled(form.isBusy)
                .focused($focusedTarget, equals: .offer)
            } else if offer.passwordSignIn || networkSignIn != nil, let service = offer.codeService {
                Button {
                    startCodeSignIn(service)
                    moveFocus(to: .usePassword)
                } label: {
                    Text("Use \(service.title)")
                }
                .buttonStyle(AuroraGhostButtonStyle())
                .disabled(form.isBusy)
                .focused($focusedTarget, equals: .offer)
            }
            Button("Use another server") {
                router.resetToServerSetup()
            }
            .buttonStyle(AuroraGhostButtonStyle())
            .focused($focusedTarget, equals: .otherServer)
        }
        .padding(.top, 6)
    }

    private static let passwordPlaceholder: String = "••••••"

    private func showPasswordForm(_ shows: Bool) {
        form.message = nil
        prefersPassword = shows
        moveFocus(to: shows ? .username : .network)
    }

    private func startCodeSignIn(_ service: CodeSignIn.Service) {
        form.startCodeSignIn(service, with: codeSignIn, adding: nil, router: router)
    }

    /// Moves focus two turns of the main actor later, so a target that
    /// appears in the same update exists by then.
    /// With `origins`, focus moves only if it's still on one of them then.
    private func moveFocus(to target: Target, onlyFrom origins: [Target?]? = nil) {
        Task { @MainActor in
            Task { @MainActor in
                if let origins, !origins.contains(focusedTarget) { return }
                focusedTarget = target
            }
        }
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

/// A rose error line under the form.
private struct TVFormMessage: View {
    let text: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(Color.requestRose)
            Text(text)
                .font(.vividCaption)
                .foregroundStyle(Color.requestRose)
        }
    }
}

/// The show or hide password button: a small glass square that fills in
/// when focused.
private struct TVIconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        IconButton(configuration: configuration)
    }

    private struct IconButton: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isFocused) private var isFocused

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: VividTheme.cornerRadius)
            configuration.label
                .frame(width: 56, height: 56)
                .foregroundStyle(isFocused ? Color.vividBackground : Color.auroraInkSecondary)
                .background {
                    shape
                        .fill(isFocused ? Color.vividOnSurface : Color.white.opacity(0.08))
                        .overlay(shape.stroke(isFocused ? Color.clear : Color.white.opacity(0.22), lineWidth: 1))
                }
                .scaleEffect(isFocused ? 1.04 : 1)
                .opacity(configuration.isPressed ? 0.75 : 1)
                .focusEffectDisabled()
                .animation(VividTheme.springAnimation, value: isFocused)
        }
    }
}
#endif
