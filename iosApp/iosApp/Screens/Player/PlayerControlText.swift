import Foundation

/// The playback speeds the player offers and how they read, shared by the
/// Apple TV Video pane and the iPhone and iPad More popover.
enum PlaybackSpeedOptions {
    static let speeds: [Double] = [0.75, 1.0, 1.25, 1.5, 2.0]

    /// The offered speeds, plus the saved one when it isn't among them, so
    /// the list always shows what is playing.
    static func speeds(including current: Double) -> [Double] {
        guard !speeds.contains(where: { isSame($0, current) }) else { return speeds }
        return (speeds + [current]).sorted()
    }

    static func isSame(_ lhs: Double, _ rhs: Double) -> Bool {
        abs(lhs - rhs) < 0.005
    }

    /// A stable ID for pickers that select by string.
    static func id(_ speed: Double) -> String {
        String(format: "%.2f", speed)
    }

    static func label(_ speed: Double) -> String {
        if speed == 1.0 { return String(localized: "1.0×", comment: "Normal playback speed") }
        let number = speed.formatted(.number.precision(.fractionLength(2)))
        return String(localized: "\(number)×", comment: "Playback speed multiplier, for example 1.5×")
    }
}

/// How a subtitle delay reads, and the steps the iPhone and iPad control
/// moves it by. Apple TV picks from a list instead.
enum SubtitleDelayText {
    /// Ten seconds either way, as `PlayerSettings` and the OpenSubtitles
    /// offset clamp it.
    static let range = -10_000...10_000
    static let stepMilliseconds = 100

    static func label(_ milliseconds: Int) -> String {
        if milliseconds > 0 {
            return String(localized: "+\(milliseconds) ms", comment: "Subtitle delay in milliseconds, later")
        }
        return String(localized: "\(milliseconds) ms", comment: "Subtitle delay in milliseconds")
    }

    /// The delay one step earlier or later, kept on the step grid and inside
    /// the range.
    static func stepped(_ milliseconds: Int, later: Bool) -> Int {
        let step = stepMilliseconds
        let snapped: Int
        if later {
            snapped = Int((Double(milliseconds) / Double(step)).rounded(.down)) * step + step
        } else {
            snapped = Int((Double(milliseconds) / Double(step)).rounded(.up)) * step - step
        }
        return min(max(snapped, range.lowerBound), range.upperBound)
    }
}
