import SwiftUI

/// Shows Prism's alerts over the app: the title isn't on this server, or
/// the library is signed out or locked. Inside the player Prism uses the
/// player's notice banner instead, so playback is never interrupted.
struct PrismAlertPresenter: ViewModifier {
    private var prism: PrismCenter { PrismCenter.shared }

    private var isPresented: Binding<Bool> {
        Binding(
            get: { prism.alert != nil },
            // Closing only hides the alert: its button decides what happens,
            // and on Apple TV the alert closes before the button's action runs.
            set: { presented in
                if !presented { prism.alertClosed() }
            }
        )
    }

    func body(content: Content) -> some View {
        alerting(content)
            // A join waiting for Who's Watching or sign-in says so without
            // covering them.
            .overlay(alignment: .top) { PrismPendingJoinBanner() }
    }

    @ViewBuilder
    private func alerting(_ content: Content) -> some View {
        #if os(tvOS)
        content.tvSystemAlert(
            prism.alert?.title ?? LocalizedStringResource("Prism"),
            isPresented: isPresented,
            message: prism.alert?.message,
            buttons: buttons
        )
        #else
        content.alert(
            Text(prism.alert?.title ?? LocalizedStringResource("Prism")),
            isPresented: isPresented,
            presenting: prism.alert
        ) { alert in
            if alert.canRetry {
                Button("Try Again") { prism.retryAlert() }
                Button("OK", role: .cancel) { prism.dismissAlert() }
            } else {
                Button("OK", role: .cancel) { prism.dismissAlert() }
            }
        } message: { alert in
            Text(alert.message)
        }
        #endif
    }

    #if os(tvOS)
    private var buttons: [TVSystemAlertButton] {
        if prism.alert?.canRetry == true {
            return [
                .default("Try Again") { prism.retryAlert() },
                .cancel("OK") { prism.dismissAlert() },
            ]
        }
        return [.cancel("OK") { prism.dismissAlert() }]
    }
    #endif
}

/// The short banner shown while a Prism join waits for the viewer to choose
/// a profile or sign in. It takes no touches or focus, so Who's Watching and
/// sign-in work exactly as they do without it.
struct PrismPendingJoinBanner: View {
    private var pending: PrismPendingJoin? { PrismCenter.shared.pendingJoin }

    var body: some View {
        if let pending {
            Label {
                Text(pending.message)
            } icon: {
                Image(systemName: "shareplay")
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.white)
            .lineLimit(2)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .vividGlass(in: Capsule())
            .padding(.top, 12)
            .padding(.horizontal, 24)
            .allowsHitTesting(false)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.updatesFrequently)
            .accessibilityIdentifier("prism.pendingJoin.banner")
            .transition(.opacity)
        }
    }
}
