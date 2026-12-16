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
            VividMarkView(width: 76)
                .frame(maxWidth: .infinity)
                .padding(.bottom, 22)
            heading
            VStack(spacing: 16) {
                providerLink(.silo)
                providerLink(.emby)
                providerLink(.jellyfin)
                if let onRestore {
                    restoreButton(onRestore)
                        .padding(.top, 8)
                }
            }
            Spacer(minLength: 32)
            VividCopyrightFooter()
                .frame(maxWidth: .infinity)
        }
    }

    private var heading: some View {
        VStack(spacing: 8) {
            Text("Connect to your server")
                .font(.firstRunTitle)
                .foregroundStyle(Color.auroraInk)
                .multilineTextAlignment(.center)
            Text("Choose where your library lives.")
                .font(.system(size: 15))
                .foregroundStyle(Color.auroraInkSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 26)
    }

    private func providerLink(_ provider: MediaServerProvider) -> some View {
        NavigationLink {
            ServerSetupView(router: router, provider: provider, addsServer: addsServer)
        } label: {
            ProviderLogoCard(provider: provider)
        }
        .buttonStyle(.plain)
    }

    private func restoreButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label("Restore from iCloud", systemImage: "icloud.and.arrow.down")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.auroraInk)
                .padding(.horizontal, 20)
                .frame(height: 44)
                .contentShape(Capsule())
                .firstRunGlass(in: Capsule(), interactive: true)
        }
        .plainOrDuoPressButtonStyle()
    }
}

private struct ProviderLogoCard: View {
    let provider: MediaServerProvider

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 24)
        ProviderLogo(provider: provider, height: 48)
            .frame(maxWidth: .infinity)
            .frame(height: 110)
            // Glass alone doesn't take taps between the logo and the card's edge.
            .contentShape(shape)
            .firstRunGlass(in: shape, interactive: true)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: provider.name))
    }
}
#endif
