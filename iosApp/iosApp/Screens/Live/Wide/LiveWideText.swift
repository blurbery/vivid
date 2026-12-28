#if os(iOS)
import Foundation

/// The words the wide Live page writes about a title: its times, how long
/// is left and its episode or year line.
enum LiveWideText {
    /// The viewer's own clock style, as everywhere else in the app.
    static func time(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    static func range(_ programme: LiveProgramme) -> String {
        String(
            localized: "\(time(programme.start)) to \(time(programme.end))",
            comment: "When a title is on in the Live guide: its start and end time, e.g. 7:10 pm to 8:10 pm"
        )
    }

    /// "1h 43m", "2h" or "28m".
    static func length(minutes: Int) -> String {
        let minutes = max(0, minutes)
        let hours = minutes / 60
        if hours == 0 { return String(localized: "\(minutes)m") }
        if minutes % 60 == 0 { return String(localized: "\(hours)h") }
        return String(localized: "\(hours)h \(minutes % 60)m")
    }

    static func left(minutes: Int) -> String {
        String(localized: "\(length(minutes: minutes)) left")
    }

    /// Whole minutes until `programme` ends, rounded up.
    static func minutesLeft(of programme: LiveProgramme, at date: Date) -> Int {
        max(0, Int((programme.end.timeIntervalSince(date) / 60).rounded(.up)))
    }

    /// When the words about `programme` next change: as its minutes left
    /// drop by one, or as it ends.
    static func nextChange(for programme: LiveProgramme, after date: Date) -> Date {
        let left = programme.end.timeIntervalSince(date)
        guard left > 0 else { return date.addingTimeInterval(1) }
        let step = left.truncatingRemainder(dividingBy: 60)
        // A hair past the mark, so the rounded-up minutes have changed.
        return date.addingTimeInterval((step > 0 ? step : 60) + 0.05)
    }

    /// "S1:E3 · Bliss" for an episode, "2024 · Drama, Thriller" for a film.
    static func subtitle(_ programme: LiveProgramme) -> String {
        if let episode = programme.episode {
            let code = String(localized: "S\(String(episode.season)):E\(String(episode.number))")
            return episode.title.isEmpty ? code : "\(code) · \(episode.title)"
        }
        var parts: [String] = []
        if let year = programme.title.year { parts.append(String(year)) }
        let genres = programme.title.genres.prefix(2)
        if !genres.isEmpty { parts.append(genres.formatted(.list(type: .and, width: .narrow))) }
        return parts.joined(separator: " · ")
    }

    static func overview(_ programme: LiveProgramme) -> String? {
        let text = programme.episode != nil ? programme.episode?.overview : programme.title.overview
        guard let text, !text.isEmpty else { return nil }
        return text
    }
}
#endif
