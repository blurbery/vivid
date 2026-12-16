import SwiftUI

#if os(tvOS)
/// The first step of setting up a server, or of adding one from Settings:
/// a card for Silo, Emby and Jellyfin. First-run setup also offers to
/// restore saved profiles from iCloud.
struct TVProviderSelectionView: View {
    var onRestore: (() -> Void)? = nil
    var addingServer = false
    @Environment(AppRouter.self) private var router
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focusedProvider: Provider?

    private enum Provider: String {
        case silo = "Silo"
        case emby = "Emby"
        case jellyfin = "Jellyfin"

        var imageName: String {
            switch self {
            case .silo: "SiloWordmark"
            case .emby: "EmbyLogo"
            case .jellyfin: "JellyfinLogo"
            }
        }
    }

    var body: some View {
        if addingServer {
            providerSelection.onExitCommand { dismiss() }
        } else {
            providerSelection
        }
    }

    private var providerSelection: some View {
        GeometryReader { geometry in
            let spacing = VividTheme.padding
            let cardWidth = min(
                (geometry.size.width - 2 * VividTheme.safePadding - 2 * spacing) / 3,
                488
            )

            // The logo sits where the address and sign-in pages put it, so it
            // stays still from page to page.
            VStack(spacing: 0) {
                HStack {
                    VividLogoView(size: 96)
                    Spacer(minLength: 0)
                }
                Spacer(minLength: 20)
                VStack(spacing: spacing) {
                    Text("Please select a media server to continue.")
                        .font(.vividTitle)
                        .foregroundStyle(Color.auroraInk)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: spacing) {
                        Group {
                            if addingServer {
                                NavigationLink {
                                    setupDestination(for: .silo)
                                } label: {
                                    providerCard(.silo, width: cardWidth)
                                }
                            } else {
                                NavigationLink(value: Route.serverSetup) {
                                    providerCard(.silo, width: cardWidth)
                                }
                            }
                        }
                        .buttonStyle(.card)
                        .focused($focusedProvider, equals: .silo)
                        .accessibilityHint("Connect to your Silo server")

                        NavigationLink {
                            setupDestination(for: .emby)
                        } label: {
                            providerCard(.emby, width: cardWidth)
                        }
                        .buttonStyle(.card)
                        .focused($focusedProvider, equals: .emby)
                        .accessibilityHint("Connect to your Emby server")
                        NavigationLink {
                            setupDestination(for: .jellyfin)
                        } label: {
                            providerCard(.jellyfin, width: cardWidth)
                        }
                        .buttonStyle(.card)
                        .focused($focusedProvider, equals: .jellyfin)
                        .accessibilityHint("Connect to your Jellyfin server")
                    }

                    if !addingServer, let onRestore {
                        Button(action: onRestore) {
                            Label("Restore from iCloud", systemImage: "icloud.and.arrow.down")
                        }
                        .buttonStyle(AuroraGhostButtonStyle())
                        // The section spans the card row, so Down from any
                        // card reaches the button.
                        .frame(maxWidth: .infinity)
                        .focusSection()
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 96)
            .padding(.top, 64)
            .padding(.bottom, 64)
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .defaultFocus($focusedProvider, .silo)
        .overlay(alignment: .bottom) {
            VividCopyrightFooter()
                .padding(.bottom, 40)
        }
        .ignoresSafeArea()
    }

    @ViewBuilder
    private func setupDestination(for provider: MediaServerProvider) -> some View {
        if addingServer {
            TVSavedAccountEditor(accountID: nil, addingServer: true, selectedServerProvider: provider)
        } else {
            TVServerSetupView(router: router, provider: provider)
        }
    }

    private func providerCard(_ provider: Provider, width: CGFloat) -> some View {
        VStack(spacing: VividTheme.smallPadding) {
            Image(provider.imageName)
                .resizable()
                .scaledToFit()
                .frame(width: width * 0.58, height: 100)
                .accessibilityLabel(provider.rawValue)
        }
        .frame(width: width, height: width / VividTheme.backdropAspectRatio)
        .background(
            Color.vividSurfaceVariant,
            in: RoundedRectangle(cornerRadius: VividTheme.cardCornerRadius)
        )
        .overlay {
            RoundedRectangle(cornerRadius: VividTheme.cardCornerRadius)
                .strokeBorder(focusedProvider == provider ? Color.auroraAccent : .clear, lineWidth: 3)
        }
    }
}
#endif

#if os(iOS) || os(tvOS)
/// Restoration is optional and never owns the server-selection navigation.
struct TVCloudRestoreView: View {
    let onRestored: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var attempt = 0
    @State private var message: String?
    #if os(tvOS)
    @FocusState private var focusedAction: Action?

    private enum Action: Hashable {
        case retry
        case back
    }
    #endif

    var body: some View {
        layout
            .task(id: attempt) {
                message = nil
                // No router is supplied: backing out must not let this request
                // navigate away from manual setup when it eventually completes.
                await VividCloudAccountSync.shared.synchronize()
                guard !Task.isCancelled else { return }
                if !TVSavedAccountStore.shared.accounts.isEmpty {
                    onRestored()
                } else if VividCloudAccountSync.shared.bootstrapFailed {
                    message = String(localized: "Couldn’t restore from iCloud. Try again, or go back to set up your server manually.")
                } else {
                    message = String(localized: "No saved accounts are available from iCloud. Go back to set up your server manually.")
                }
            }
    }

    @ViewBuilder
    private var status: some View {
        if let message {
            Text(message)
                .font(.vividBody)
                .foregroundStyle(Color.auroraInkSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            ProgressView("Checking for saved accounts…")
                .font(.vividBody)
                .foregroundStyle(Color.auroraInkSecondary)
        }
    }

    #if os(tvOS)
    /// The server pending page's layout: the logo top left and one card.
    private var layout: some View {
        VStack(spacing: 0) {
            HStack {
                VividLogoView(size: 96)
                Spacer(minLength: 0)
            }
            Spacer(minLength: 48)
            VStack(spacing: 28) {
                VStack(spacing: 14) {
                    Text("Restore from iCloud")
                        .font(.vividTitle)
                        .foregroundStyle(Color.auroraInk)
                    status
                }
                HStack(spacing: 24) {
                    if message != nil {
                        Button("Try Again") {
                            // Try Again goes away while it checks, so focus
                            // returns to Back.
                            focusedAction = .back
                            attempt += 1
                        }
                        .buttonStyle(AuroraPrimaryButtonStyle(isLoading: false))
                        .focused($focusedAction, equals: .retry)
                    }
                    Button("Back") { dismiss() }
                        .buttonStyle(AuroraGhostButtonStyle())
                        .focused($focusedAction, equals: .back)
                }
                .focusSection()
                .defaultFocus($focusedAction, .back)
            }
            .padding(56)
            .frame(width: 820)
            .auroraGlass(cornerRadius: 30, emphasized: true)
            Spacer()
        }
        .padding(.horizontal, 96)
        .padding(.top, 64)
        .padding(.bottom, 64)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // A sheet draws its own system background; the theme backdrop keeps
        // it the same as the first-run page underneath.
        .background(VividAppBackdrop())
        .ignoresSafeArea()
        .onExitCommand { dismiss() }
    }
    #else
    /// The first-run column of the other iPhone and iPad pages, on the
    /// sheet's glass instead of their theme backdrop.
    private var layout: some View {
        GeometryReader { proxy in
            ScrollView(.vertical) {
                VStack(spacing: 0) {
                    VividMarkView(width: 112)
                        .frame(maxWidth: .infinity)
                        .padding(.bottom, 24)
                    VStack(spacing: 12) {
                        Text("Restore from iCloud")
                            .font(.vividTitle)
                            .foregroundStyle(Color.auroraInk)
                            .multilineTextAlignment(.center)
                        status
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 22)
                    VStack(spacing: 16) {
                        if message != nil {
                            Button("Try Again") { attempt += 1 }
                                .buttonStyle(AuroraPrimaryButtonStyle(isLoading: false))
                        }
                        Button("Back") { dismiss() }
                            .buttonStyle(AuroraGhostButtonStyle())
                            .frame(maxWidth: .infinity)
                    }
                    .padding(22)
                    .auroraGlass(cornerRadius: 24, emphasized: true)
                }
                .frame(maxWidth: 480)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 24)
                .padding(.vertical, 32)
                .frame(minHeight: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }
    #endif
}
#endif
