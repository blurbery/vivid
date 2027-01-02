#if os(iOS)
import SwiftUI

/// Sign-in on iPhone and iPad: the first-run sign-in for the active server,
/// or, with `adding`, the sign-in for a server being added from Settings.
struct LoginView: View {
    var router: AppRouter
    var adding: ServerProbe?

    @State private var form = SignInForm()
    @State private var codeSignIn = CodeSignIn()
    @State private var offer = SignInForm.Offer()
    /// The password form was chosen, or already in use, when the server also
    /// offers a network sign-in.
    @State private var prefersPassword = false
    @State private var approvalBrowser = DeviceApprovalBrowser()
    @FocusState private var focusedField: Field?

    private enum Field: Hashable {
        case username, password
    }

    init(router: AppRouter, adding: ServerProbe? = nil) {
        self.router = router
        self.adding = adding
    }

    private var serverURL: String { adding?.url ?? AuthService.shared.serverUrl }
    private var provider: MediaServerProvider { adding?.provider ?? .active }

    var body: some View {
        AuroraScreen(variant: .signIn, scrim: .soft) {
            // Twice the room below as above keeps the logo high on the page,
            // where a detail page shows a title's logo.
            Spacer(minLength: 0)
            ProviderLogo(provider: provider, height: 44)
                .frame(maxWidth: .infinity)
                .padding(.bottom, 20)
            heading
            signInOptions
            Spacer(minLength: 0)
            Spacer(minLength: 0)
        }
        .modifier(SignInBackButton(isHidden: adding == nil))
        .onAppear { form.hasLeftPage = false }
        .modifier(SignInPageHold())
        .onDisappear {
            codeSignIn.cancel()
            form.leaveNetworkSignIn()
            approvalBrowser.close()
            form.hasLeftPage = true
        }
        .onChange(of: codeSignIn.approval) { _, approval in
            approvalBrowser.follow(approval)
        }
        .task {
            let provider = adding?.provider ?? .active
            // Asked at the address in use; the heading shows the main one.
            let requestURL = adding?.url ?? ServerRegistry.shared.activeServerRoute
            let found = await SignInForm.offer(for: provider, serverURL: requestURL, includesNetworkSignIn: true)
            // Someone already signing in with a password keeps the form.
            if found.passwordSignIn, focusedField != nil || form.isInUse { prefersPassword = true }
            offer = found
        }
    }

    /// The network sign-in that heads the page, unless the password form is
    /// shown instead.
    private var networkSignIn: SiloNetworkSignIn? { prefersPassword ? nil : offer.networkSignIn }

    private var heading: some View {
        VStack(spacing: 12) {
            Text("Sign in")
                .vividFont(.firstRunTitle)
                .foregroundStyle(Color.auroraInk)
                .multilineTextAlignment(.center)
            if let host = SignInForm.hostLabel(for: serverURL) {
                FirstRunChip(Text(verbatim: host))
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 26)
    }

    private var signInOptions: some View {
        VStack(alignment: .leading, spacing: 18) {
            if codeSignIn.isActive {
                codePanel
            } else {
                passwordForm
            }
        }
        .animation(.easeInOut(duration: 0.2), value: form.message)
        .animation(.easeInOut(duration: 0.2), value: codeSignIn.phase)
    }

    @ViewBuilder
    private var passwordForm: some View {
        if let networkSignIn {
            if let message = form.message {
                AuroraErrorLabel(message)
            }
            Button {
                form.signIn(with: networkSignIn, adding: adding, router: router)
            } label: {
                SiloNetworkSignInLabel(signIn: networkSignIn, isBusy: form.isBusy)
            }
            .buttonStyle(AuroraPrimaryButtonStyle(isLoading: form.isBusy))
            .disabled(form.isBusy)
        } else if offer.passwordSignIn {
            passwordFields
        } else if let service = offer.codeService {
            // The server takes no passwords, so Device Sign-In is the way in.
            Text("This server doesn’t use passwords. Sign in with \(service.title) instead.")
                .vividFont(size: 15)
                .foregroundStyle(Color.auroraInkSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .fixedSize(horizontal: false, vertical: true)
            if let message = form.message {
                AuroraErrorLabel(message)
            }
            Button {
                startCodeSignIn(service)
            } label: {
                Text("Use \(service.title)")
            }
            .buttonStyle(AuroraPrimaryButtonStyle())
            .disabled(form.isBusy)
        }
        secondaryActions
    }

    @ViewBuilder
    private var passwordFields: some View {
        // One heading for both fields, which name themselves until typed in.
        VStack(alignment: .leading, spacing: 10) {
            AuroraFieldLabel("Account")
            AuroraTextField(
                label: "Username",
                text: $form.username,
                placeholder: "Username",
                focus: $focusedField,
                equals: .username,
                showsCaption: false,
                contentType: .username,
                submitLabel: .next,
                onSubmit: { focusedField = .password }
            )
            AuroraTextField(
                label: "Password",
                text: $form.password,
                placeholder: "Password",
                focus: $focusedField,
                equals: .password,
                isSecure: true,
                showsRevealToggle: true,
                showsCaption: false,
                contentType: .password,
                submitLabel: .go,
                onSubmit: signIn
            )
        }
        if let message = form.message {
            AuroraErrorLabel(message)
        }
        Button(action: signIn) {
            form.isBusy ? Text("Signing in…") : Text("Sign in")
        }
        .buttonStyle(AuroraPrimaryButtonStyle(isLoading: form.isBusy))
        .disabled(form.isBusy)
    }

    /// The other ways in, as round actions under the main button. A server
    /// that takes no passwords already has its code sign-in as that button,
    /// unless a network sign-in is there instead.
    @ViewBuilder
    private var secondaryActions: some View {
        let codeService = offer.passwordSignIn || networkSignIn != nil ? offer.codeService : nil
        let switchesForm = offer.networkSignIn != nil && offer.passwordSignIn
        if codeService != nil || switchesForm || adding == nil {
            HStack(alignment: .top, spacing: 24) {
                if switchesForm, let network = offer.networkSignIn {
                    if prefersPassword {
                        FirstRunRoundAction(title: Text(verbatim: network.provider), systemImage: "network") {
                            showPasswordForm(false)
                        }
                    } else {
                        FirstRunRoundAction(title: Text("Password"), systemImage: "key") {
                            showPasswordForm(true)
                        }
                    }
                }
                if let codeService {
                    FirstRunRoundAction(title: Text(verbatim: codeService.title), systemImage: "qrcode") {
                        startCodeSignIn(codeService)
                    }
                }
                if adding == nil {
                    FirstRunRoundAction(title: Text("Other server"), systemImage: "arrow.left.arrow.right") {
                        router.resetToServerSetup()
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 6)
            .disabled(form.isBusy)
        }
    }

    @ViewBuilder
    private var codePanel: some View {
        let service = codeSignIn.service
        VStack(spacing: 8) {
            Text(verbatim: service.title)
                .vividFont(.headline)
                .foregroundStyle(Color.auroraInk)
            Text(verbatim: codeSignIn.instructions)
                .vividFont(size: 15)
                .foregroundStyle(Color.auroraInkSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        if let code = codeSignIn.code {
            Text(verbatim: code)
                .font(.vividPIN)
                .tracking(8)
                .foregroundStyle(Color.auroraInk)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 18)
                .firstRunGlass(in: RoundedRectangle(cornerRadius: FirstRunMetrics.cornerRadius))
                .textSelection(.enabled)
                .accessibilityLabel(service.codeAccessibilityLabel(code))
        }
        if let status = codeSignIn.status {
            HStack(spacing: 10) {
                ProgressView()
                Text(verbatim: status)
            }
            .vividFont(.caption)
            .foregroundStyle(Color.auroraInkSecondary)
            .frame(maxWidth: .infinity)
        }
        if let approval = codeSignIn.approval {
            // Closing the page doesn't end the sign-in, so it can be opened
            // again while the code is waiting.
            Button("Open the approval page again") {
                approvalBrowser.open(approval.page)
            }
            .buttonStyle(AuroraGhostButtonStyle())
            .frame(maxWidth: .infinity)
        }
        if let failure = codeSignIn.failure {
            AuroraErrorLabel(failure)
            Button {
                startCodeSignIn(service)
            } label: {
                Text(verbatim: service.getNewLabel)
            }
            .buttonStyle(AuroraPrimaryButtonStyle())
        }
        Button {
            codeSignIn.cancel()
        } label: {
            // With no password form to go back to, this only cancels.
            offer.passwordSignIn && networkSignIn == nil ? Text("Use a password instead") : Text("Cancel")
        }
        .buttonStyle(AuroraGhostButtonStyle())
        .frame(maxWidth: .infinity)
        .disabled(!codeSignIn.canCancel)
    }

    private func signIn() {
        if let adding {
            form.signIn(adding: adding, router: router)
        } else {
            form.signIn(router: router)
        }
    }

    private func showPasswordForm(_ shows: Bool) {
        form.message = nil
        focusedField = nil
        withAnimation(.easeInOut(duration: 0.2)) { prefersPassword = shows }
    }

    private func startCodeSignIn(_ service: CodeSignIn.Service) {
        form.startCodeSignIn(service, with: codeSignIn, adding: adding, router: router)
    }
}

/// First-run sign-in has no way back. Add Server's goes back to the
/// address, and on the Duo that button stands in the side strip, as on the
/// app's other pages. `isDuo` never changes, so the branch never swaps the
/// page's identity.
private struct SignInBackButton: ViewModifier {
    let isHidden: Bool

    func body(content: Content) -> some View {
        if PhoneDuo.isDuo {
            content
                .duoStripBackButton()
                .environment(\.duoStripBackHidden, isHidden)
        } else {
            content.navigationBarBackButtonHidden(isHidden)
        }
    }
}
#endif
