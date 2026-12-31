import Foundation
import Observation

/// The sidebar's quick refresh: every playlist's channels and guide again,
/// the one being shown first, with a short note at the bottom of the screen
/// while it works and when it's done. The same on every device.
///
/// The work and its state are the store's (`refreshEverything()`). This says
/// what's happening. Nothing on screen is cleared for it: what was there
/// stays until what's new has been read, and for good if it can't be.
@MainActor
final class LiveQuickRefresh {
    static let shared = LiveQuickRefresh()

    private let givenStore: LivePlaylistStore?
    private var store: LivePlaylistStore { givenStore ?? .shared }
    /// The words to show, and whether they stay until the next ones. Nil
    /// takes a note that was staying away.
    private let say: @MainActor (_ words: String?, _ stays: Bool) -> Void
    private var isWatching = false

    /// The app's own store and note unless a test brings its own.
    init(store: LivePlaylistStore? = nil, say: (@MainActor (String?, Bool) -> Void)? = nil) {
        givenStore = store
        self.say = say ?? { words, stays in
            if let words { LiveToast.show(words, staying: stays, low: true) } else { LiveToast.hide() }
        }
    }

    /// True from the press until every playlist has answered or given up.
    /// Read in a view, it's drawn again as that changes.
    var isWorking: Bool { store.refreshingEverything == .running }

    static var workingWords: String {
        String(localized: "Refreshing Playlist and EPG", comment: "Live: a short note while every playlist and its guide are read again")
    }

    static var doneWords: String {
        String(localized: "Playlist and EPG Updated", comment: "Live: a short note once every playlist and its guide have been read again")
    }

    /// Why it didn't work, in a few words. What was there before is kept.
    static func failedWords(_ problem: LiveRefreshProblem) -> String {
        switch problem {
        case .channels(.notALogin), .channels(.wrongLogin):
            String(localized: "Couldn’t Refresh: Sign In Again", comment: "Live: a short note. The playlist's password no longer works")
        case .channels(.expired):
            String(localized: "Couldn’t Refresh: Account Expired", comment: "Live: a short note. The playlist's account has run out")
        case .channels(.unreachable):
            String(localized: "Couldn’t Refresh: No Answer", comment: "Live: a short note. The playlist's service didn't answer")
        case .channels(.noLiveChannels):
            String(localized: "Couldn’t Refresh: Empty Playlist",
                   comment: "Live: a short note. The playlist's service answered with no channels, so the ones from before are kept")
        case .guide:
            String(localized: "Couldn’t Refresh EPG", comment: "Live: a short note. The playlist's channels were read again but its guide couldn't be")
        }
    }

    /// A press on the button. A second one while it works does nothing.
    func start() {
        let store = store
        guard store.refreshingEverything != .running else { return }
        store.refreshEverything()
        // Live turned off, or no playlist: nothing started.
        guard store.refreshingEverything == .running else { return }
        say(Self.workingWords, true)
        watch()
    }

    /// Says how it went, once. The watch keeps this until then: the note it
    /// put up stays until the next one, so it has to be here to say that one
    /// even if the page that pressed the button has gone, as Apple TV's does
    /// when another tab is chosen.
    private func watch() {
        guard !isWatching else { return }
        isWatching = true
        let store = store
        withObservationTracking {
            _ = store.refreshingEverything
        } onChange: { [self] in
            Task { @MainActor in
                self.isWatching = false
                switch store.refreshingEverything {
                case .running: self.watch()
                case .done: self.say(Self.doneWords, false)
                case .failed(_, let problem): self.say(Self.failedWords(problem), false)
                // Another profile's playlists now: there's nothing to say.
                case .idle: self.say(nil, false)
                }
            }
        }
    }
}
