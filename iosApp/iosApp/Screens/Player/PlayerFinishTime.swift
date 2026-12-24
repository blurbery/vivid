import Foundation

/// When the title will finish, shared by the players' time labels.
extension PlayerViewModel {
    /// The clock time the title ends at, counting from `now` at the speed
    /// it's playing at (the group's during a Prism session). During a scrub
    /// it counts from the scrub position. Nil until the length is known.
    func finishDate(from now: Date) -> Date? {
        guard duration.isFinite, duration > 0 else { return nil }
        let playbackRate = max(prismEffectivePlaybackSpeed, 0.1)
        return now.addingTimeInterval(timeLeftFromShownPosition / playbackRate)
    }

    /// The finish time and time left, such as "10:42 PM · 1:02:03 left", or
    /// nil until the length is known.
    func finishAndTimeLeft(at now: Date) -> String? {
        guard let finishDate = finishDate(from: now) else { return nil }
        let finish = finishDate.formatted(date: .omitted, time: .shortened)
        let remaining = PlayerTimeFormatter.formatHMS(timeLeftFromShownPosition)
        return String(localized: "\(finish) · \(remaining) left", comment: "Finish time and time remaining, for example 9:41 PM · 1:02:03 left")
    }

    private var timeLeftFromShownPosition: Double {
        max(0, duration - (isScrubbing ? scrubPreviewTime : currentTime))
    }
}
