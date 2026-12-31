import SwiftUI

/// What the channel that's on really is, in a few small glass pills: its
/// picture, frame rate, sound, and range when it isn't SDR. They only say so.
/// Nothing here can be pressed or focused, and a tap goes through to whatever
/// is behind.
///
/// Give it live TV's player. It's empty until there's a picture, and each pill
/// comes in as soon as its value is known. Where they don't fit in one line
/// they take two, at the same size.
struct LiveBroadcastPills: View {
    enum Size {
        /// Over the small picture on the page.
        case preview
        case fullScreen
    }

    let player: LiveBroadcastPlayer
    var size = Size.fullScreen
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let words = player.format.words
        FlowLayout(spacing: metrics.gap) {
            ForEach(words.indices, id: \.self) { place in
                Text(verbatim: words[place])
                    .vividFont(size: metrics.type, weight: .semibold)
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .fixedSize()
                    .contentTransition(.opacity)
                    .padding(.horizontal, metrics.inset)
                    .frame(height: metrics.height)
                    .vividPlayerGlass(in: Capsule())
                    .transition(.opacity)
            }
        }
        // Left to right wherever they are: every one is a number or a name.
        .environment(\.layoutDirection, .leftToRight)
        .animation(reduceMotion ? nil : .easeOut(duration: VividTheme.normalDuration), value: words)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: words.joined(separator: ", ")))
        .accessibilityHidden(words.isEmpty)
    }

    /// For a row of buttons beside it at full screen: their centre line goes
    /// through the pills' last line, and any other is above that.
    nonisolated static func besideButtons(_ size: ViewDimensions) -> CGFloat { size[.bottom] - fullScreenHeight / 2 }

    #if os(tvOS)
    nonisolated private static let fullScreenHeight: CGFloat = 36
    #else
    nonisolated private static let fullScreenHeight: CGFloat = 24
    #endif

    private struct Metrics {
        let type: CGFloat, height: CGFloat, inset: CGFloat, gap: CGFloat
    }

    private var metrics: Metrics {
        #if os(tvOS)
        Metrics(type: 20, height: Self.fullScreenHeight, inset: 14, gap: 10)
        #else
        switch size {
        case .preview: Metrics(type: 10, height: 20, inset: 7, gap: 5)
        case .fullScreen: Metrics(type: 11, height: Self.fullScreenHeight, inset: 9, gap: 6)
        }
        #endif
    }
}
