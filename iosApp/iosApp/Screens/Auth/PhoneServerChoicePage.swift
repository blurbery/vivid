#if os(iOS)
import SwiftUI

/// Chooses the kind of media server before its address is entered, on first
/// run and from Settings > Servers > Add Server.
struct PhoneProviderSelectionView: View {
    var router: AppRouter
    var onRestore: (() -> Void)?
    var addsServer: Bool

    init(router: AppRouter, onRestore: (() -> Void)? = nil, addsServer: Bool = false) {
        self.router = router
        self.onRestore = onRestore
        self.addsServer = addsServer
    }

    var body: some View {
        AuroraScreen(variant: .server, scrim: .soft) {
            // The footer scrolls with the page rather than floating over the
            // cards on a short screen; the spacers keep the rest centred
            // above it.
            Spacer(minLength: 0)
            VividMarkView(width: 112)
                .frame(maxWidth: .infinity)
                .padding(.bottom, 26)
            heading
            VStack(spacing: 24) {
                providerLink(.silo)
                providerLink(.emby)
                providerLink(.jellyfin)
                if let onRestore {
                    Button(action: onRestore) {
                        Label("Restore from iCloud", systemImage: "icloud.and.arrow.down")
                    }
                    .buttonStyle(AuroraGhostButtonStyle())
                }
            }
            Spacer(minLength: 32)
            VividCopyrightFooter()
                .frame(maxWidth: .infinity)
        }
    }

    private var heading: some View {
        VStack(spacing: 10) {
            Text("Connect to your server")
                .font(.vividTitle)
                .foregroundStyle(Color.auroraInk)
                .multilineTextAlignment(.center)
            Text("Please select a media server to continue.")
                .font(.vividBody)
                .foregroundStyle(Color.auroraInkSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 24)
    }

    private func providerLink(_ provider: MediaServerProvider) -> some View {
        NavigationLink {
            ServerSetupView(router: router, provider: provider, addsServer: addsServer)
        } label: {
            ProviderLogoCard(provider: provider)
        }
        .buttonStyle(.plain)
    }
}

private struct ProviderLogoCard: View {
    let provider: MediaServerProvider

    private var logo: String {
        switch provider {
        case .silo: "SiloWordmark"
        case .emby: "EmbyLogo"
        case .jellyfin: "JellyfinLogo"
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            Image(logo)
                .resizable()
                .scaledToFit()
                .frame(height: 48)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 110)
        // Glass alone doesn't take taps between the logo and the card's edge.
        .contentShape(RoundedRectangle(cornerRadius: 24))
        .auroraGlass(cornerRadius: 24)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: provider.name))
    }
}
#endif
