import SwiftUI

/// The panel shown over the player when playback has failed, with Retry
/// and Back. After a pause that was too long for the server nothing failed,
/// so it's headed Paused and Retry is Resume.
struct PlaybackFailurePanel: View {
    let error: String
    var isLongPause = false
    let onRetry: () -> Void
    let onBack: () -> Void
    /// Live TV: a past programme that won't play has its channel to go to. On
    /// Apple TV that's in place of Back, which the remote has a button for.
    var onBackToLive: (() -> Void)?

    #if os(tvOS)
    @Namespace private var focusNamespace
    #endif

    private enum Metrics {
        #if os(tvOS)
        static let width: CGFloat = 680
        static let inset: CGFloat = 40
        #else
        static let width: CGFloat = 460
        static let inset: CGFloat = 24
        #endif
        static let corner: CGFloat = 30
    }

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 20) {
                heading
                ViewThatFits(in: .vertical) {
                    message.fixedSize(horizontal: false, vertical: true)
                    ScrollView { message }
                }
                .frame(maxHeight: Self.messageHeightLimit(forPanelHeight: geometry.size.height))
                actions
            }
            .padding(Metrics.inset)
            .frame(maxWidth: Metrics.width)
            .background { glass }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .preferredColorScheme(.dark)
        #if os(tvOS)
        .focusScope(focusNamespace)
        #endif
    }

    /// Between 56 and 160 points: 22% of the space available.
    private static func messageHeightLimit(forPanelHeight height: CGFloat) -> CGFloat {
        max(56, min(160, height * 0.22))
    }

    private var heading: some View {
        VStack(spacing: 12) {
            Image(systemName: isLongPause ? "pause" : "play.slash")
                .font(.system(size: 32, weight: .light))
                .foregroundStyle(.white.opacity(0.8))
                .accessibilityHidden(true)

            Text(isLongPause ? "Paused" : "Unable to Play")
                .font(.title2.weight(.semibold))
                .foregroundStyle(.white)
                .accessibilityAddTraits(.isHeader)
        }
    }

    private var actions: some View {
        Group {
            if let onBackToLive {
                let live = actionButton("Back to Live", icon: AppTab.live.icon, primary: false, identifier: "playbackFailure.live",
                                        isOnOneLine: true, perform: onBackToLive)
                #if os(tvOS)
                // Side by side where both fit on one line, one over the other
                // where a language's words are longer.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 16) { retry(isOnOneLine: true); live }
                    VStack(spacing: 16) { retry(isOnOneLine: true); live }
                }
                #else
                VStack(spacing: 12) {
                    HStack(spacing: 16) { retry(isOnOneLine: false); back }
                    live
                }
                #endif
            } else {
                HStack(spacing: 16) { retry(isOnOneLine: false); back }
            }
        }
        #if os(tvOS)
        .focusSection()
        #endif
    }

    private var back: some View {
        actionButton("Back", icon: "chevron.left", primary: false, identifier: "playbackFailure.back", perform: onBack)
    }

    private func retry(isOnOneLine: Bool) -> some View {
        actionButton(isLongPause ? "Resume" : "Retry", icon: isLongPause ? "play.fill" : "arrow.clockwise",
                     primary: true, identifier: "playbackFailure.retry", isOnOneLine: isOnOneLine, perform: onRetry)
            #if os(tvOS)
            .prefersDefaultFocus(true, in: focusNamespace)
            #endif
    }

    private func actionButton(
        _ title: LocalizedStringKey,
        icon: String,
        primary: Bool,
        identifier: String,
        isOnOneLine: Bool = false,
        perform action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .fixedSize(horizontal: isOnOneLine, vertical: false)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(PlaybackFailureButtonStyle(isPrimary: primary))
        .accessibilityIdentifier(identifier)
    }

    private var glass: some View {
        let shape = RoundedRectangle(cornerRadius: Metrics.corner, style: .continuous)
        let edge = LinearGradient(
            colors: [.white.opacity(0.24), .white.opacity(0.06)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        return shape
            .fill(.ultraThinMaterial)
            .overlay { shape.fill(Color.black.opacity(0.35)) }
            .overlay { shape.strokeBorder(edge, lineWidth: 1) }
            .shadow(color: .black.opacity(0.4), radius: 24, y: 12)
    }

    private var message: some View {
        Text(PlaybackFailureText.localized(error))
            .font(.callout)
            .foregroundStyle(.white.opacity(0.68))
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
    }
}

private struct PlaybackFailureButtonStyle: ButtonStyle {
    let isPrimary: Bool
    @Environment(\.isFocused) private var isFocused

    func makeBody(configuration: Configuration) -> some View {
        // Apple TV fills whichever button has focus; touch fills the
        // primary one.
        #if os(tvOS)
        let filled = isFocused
        #else
        let filled = isPrimary
        #endif
        let pressScale: CGFloat = configuration.isPressed ? 0.97 : (isFocused ? 1.05 : 1)
        return configuration.label
            .font(.headline)
            .foregroundStyle(filled ? Color.black : Color.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 16)
            .background {
                Capsule().fill(Color.white.opacity(filled ? 0.9 : 0.10))
            }
            .overlay {
                Capsule().strokeBorder(.white.opacity(filled ? 0 : 0.15), lineWidth: 1)
            }
            .contentShape(Capsule())
            .scaleEffect(pressScale)
            #if os(tvOS)
            .focusEffectDisabled()
            #endif
            .animation(.easeOut(duration: 0.16), value: isFocused)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
