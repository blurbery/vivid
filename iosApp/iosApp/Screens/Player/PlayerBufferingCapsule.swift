import SwiftUI

/// The player's loading dots, centred and ignoring touches, with a spoken label.
struct PlayerBufferingCapsule: View {
    var label: LocalizedStringKey = "Loading…"

    var body: some View {
        VividLoadingDots()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
    }
}

/// Four staggered bouncing dots, the app's loading indicator. They stay
/// still with Reduce Motion on.
struct VividLoadingDots: View {
    var compact = false
    var dotDiameter: CGFloat? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var widthClass
    #endif

    var body: some View {
        #if os(iOS)
        let scale: CGFloat = compact ? 1 : (widthClass == .regular ? 0.75 : 0.5)
        let midpoint = 0.0
        #else
        let scale: CGFloat = 1
        let midpoint = 1.0
        #endif
        let diameter = dotDiameter ?? (compact ? 4 : 12 * scale)
        let travel: CGFloat = compact ? 6 : 18 * scale
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { timeline in
            HStack(spacing: compact ? 4 : 16 * scale) {
                ForEach(0..<4, id: \.self) { index in
                    let phase = timeline.date.timeIntervalSinceReferenceDate * 2 * .pi / 1.1 - Double(index) * 0.65
                    Circle()
                        .fill(.primary)
                        .frame(width: diameter, height: diameter)
                        .offset(y: reduceMotion ? 0 : -CGFloat((sin(phase) + midpoint) / 2) * travel)
                }
            }
            .frame(height: compact ? 20 : 48 * scale)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading")
    }
}

/// A progress view style: a bar when the fraction is known, otherwise the
/// loading dots above the label. Apple TV uses the full-size dots, so every
/// page loads with the dots Choose for me shows; iPhone and iPad use the
/// compact ones.
struct VividLoadingProgressStyle: ProgressViewStyle {
    #if os(tvOS)
    private static let compactDots = false
    private static let labelSpacing: CGFloat = 12
    #else
    private static let compactDots = true
    private static let labelSpacing: CGFloat = 6
    #endif

    @ViewBuilder func makeBody(configuration: Configuration) -> some View {
        if let fraction = configuration.fractionCompleted {
            ProgressView(value: fraction) { configuration.label }
                .progressViewStyle(.linear)
        } else {
            VStack(spacing: Self.labelSpacing) {
                VividLoadingDots(compact: Self.compactDots)
                configuration.label
            }
        }
    }
}

/// The player's loading and buffering dots. They appear only once the
/// position has stood still for 0.8 seconds while loading or while playback
/// should be running, so a short rebuffer doesn't flash them.
struct PlayerLoadingIndicator: View {
    let isLoading: Bool
    let isBuffering: Bool
    let isPlaying: Bool
    /// Read only while loading or buffering, so steady playback does not
    /// re-render this view or keep its timeline running on every time tick.
    let currentTime: () -> Double

    static func shouldShow(requested: Bool, isPlaying: Bool, isLoading: Bool, elapsed: TimeInterval) -> Bool {
        requested && (isPlaying || isLoading) && elapsed >= 0.8
    }

    var body: some View {
        if isLoading || isBuffering {
            PlayerLoadingStallTimer(isLoading: isLoading, isPlaying: isPlaying, currentTime: currentTime)
        }
    }
}

/// Mounted only while loading or buffering. Mounting starts the stall clock,
/// matching the reset that happens whenever loading or buffering begins.
private struct PlayerLoadingStallTimer: View {
    let isLoading: Bool
    let isPlaying: Bool
    let currentTime: () -> Double
    @State private var lastAdvance = ProcessInfo.processInfo.systemUptime

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.2)) { _ in
            if PlayerLoadingIndicator.shouldShow(requested: true, isPlaying: isPlaying, isLoading: isLoading,
                                                 elapsed: ProcessInfo.processInfo.systemUptime - lastAdvance) {
                PlayerBufferingCapsule()
            }
        }
        .onChange(of: currentTime()) { old, new in
            if new.isFinite, new != old { lastAdvance = ProcessInfo.processInfo.systemUptime }
        }
    }
}
