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
