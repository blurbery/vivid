import Foundation
import Observation

/// Live's one player: which title is on, whether it's in the preview or at
/// full screen, and what follows. From the moment a title starts it's an
/// ordinary playback. You can pause, rewind and fast forward, and nothing
/// pulls you back to the timetable.
@MainActor
@Observable
final class LivePlayback {
    static let shared = LivePlayback()

    enum Phase: Equatable {
        /// The preview is black and empty.
        case idle
        case preview
        /// Growing to full screen.
        case expanding
        case fullScreen
        /// Shrinking back to the preview.
        case returning
    }

    private(set) var phase: Phase = .idle
    /// The title that's playing, with the times it had in the timetable.
    private(set) var programme: LiveProgramme?
    private(set) var isPaused = false
    /// False until this title's first picture, so its artwork can stand in.
    private(set) var hasPicture = false
    /// Still where the timetable is, so its times describe what's playing.
    private(set) var isWithTimetable = true
    /// Whole minutes left, rounded up. Changes once a minute.
    private(set) var minutesLeft = 0

    var channelID: String? { programme?.channelID }
    var isFullScreen: Bool { phase == .expanding || phase == .fullScreen || phase == .returning }

    /// A press on a channel or its current title. The first plays it in the
    /// preview at the timetable's point, the second opens it full screen.
    func press(channel id: String) {
        guard let current = LiveStore.shared.programme(id) else { return }
        if programme?.id == current.id { expand() } else { begin(current, withTimetable: true) }
    }
    /// A later title from the guide, from its beginning.
    func play(_ programme: LiveProgramme) {
        if self.programme?.id == programme.id { expand() } else { begin(programme, withTimetable: false) }
    }
    /// The title that's on, or the one playing if it's this channel's, from
    /// its beginning.
    func startOver(channel id: String) {
        let own = programme?.channelID == id ? programme : LiveStore.shared.programme(id)
        if let own { begin(own, withTimetable: false) }
    }
    /// Rejoins the channel where the timetable is.
    func backToLive(channel id: String) {
        if let current = LiveStore.shared.programme(id) { begin(current, withTimetable: true) }
    }
    func togglePause() { isPaused.toggle() }
    /// Opens what's playing full screen.
    func expand() { if programme != nil { phase = .fullScreen } }
    func returnToPreview() { if programme != nil { phase = .preview } }
    /// Stops playback and empties the preview.
    func stop() {
        phase = .idle
        programme = nil
    }

    private func begin(_ next: LiveProgramme, withTimetable: Bool) {
        programme = next
        phase = .preview
        isPaused = false
        isWithTimetable = withTimetable
        let left = withTimetable ? next.end.timeIntervalSinceNow : next.seconds
        minutesLeft = Int((left / 60).rounded(.up))
    }
}
