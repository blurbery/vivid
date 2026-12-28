#if os(iOS)
import Foundation

/// What the wide Live page needs beyond the words it shares with the guide
/// (`LiveGuideText`).
enum LiveWideText {
    /// When the words about `programme` next change: as its minutes left
    /// drop by one, or as it ends.
    static func nextChange(for programme: LiveProgramme, after date: Date) -> Date {
        let left = programme.end.timeIntervalSince(date)
        guard left > 0 else { return date.addingTimeInterval(1) }
        let step = left.truncatingRemainder(dividingBy: 60)
        // A hair past the mark, so the rounded-up minutes have changed.
        return date.addingTimeInterval((step > 0 ? step : 60) + 0.05)
    }

    /// The episode's overview, or the film's, unless Hide Episode Spoilers
    /// covers it.
    @MainActor
    static func overview(_ programme: LiveProgramme) -> String? {
        guard let text = LiveSpoilers.overview(of: programme), !text.isEmpty else { return nil }
        return text
    }
}
#endif
