import Foundation

/// The Sleep Timer control: its choices, and what the player does when the
/// timer ends. A timed choice pauses playback; End of Episode lets the
/// episode finish and then holds Next Up's autoplay.
extension PlayerViewModel {
    /// Movies normally stop on their own. A queue gives them a successor.
    var canSleepAtEndOfEpisode: Bool {
        currentWatchDetail?.type == "episode"
            || (currentWatchDetail?.type == "movie" && queuedSuccessor != nil)
    }

    func sleepTimerLabel(_ choice: SleepTimer.Choice) -> String {
        if choice == .endOfEpisode, currentWatchDetail?.type == "movie" {
            return String(localized: "End of Movie")
        }
        return SleepTimerText.label(choice)
    }

    /// Off, the timed choices, then End of Episode when it applies. A running
    /// End of Episode timer stays on the list even after the item changes.
    var sleepTimerChoices: [SleepTimer.Choice] {
        var choices: [SleepTimer.Choice] = [.off] + SleepTimer.minuteOptions.map { .minutes($0) }
        if canSleepAtEndOfEpisode || sleepTimer.stopsAtEndOfItem {
            choices.append(.endOfEpisode)
        }
        return choices
    }

    func setSleepTimer(_ choice: SleepTimer.Choice) {
        let heldAutoplay = sleepTimer.stopsAtEndOfItem
        sleepTimer.set(choice)
        if sleepTimer.stopsAtEndOfItem {
            // A countdown already on screen must not play the next episode.
            cancelNextUpCountdown()
        } else if heldAutoplay {
            startNextUpCountdownIfNeeded()
        }
        scheduleHideControls()
    }

    /// Whether the fresh load about to start should play. Reads the sleep
    /// timer's hold once, so the paused load plays as soon as the viewer asks.
    /// A Play pressed after the timer ran out, while the load was still
    /// being prepared, wins: the timer's pause left the controller paused,
    /// so a controller that wants to play again has been asked to since.
    func consumeSleepTimerHoldForLoad() -> Bool {
        defer { sleepTimerHoldsPendingLoad = false }
        return !sleepTimerHoldsPendingLoad || vividPlaybackController.shouldPlayWhenReady
    }

    /// A timed sleep timer ran out: pause, and stop a Next Up countdown that
    /// would otherwise start the next episode over the paused player.
    func sleepTimerFired() {
        guard !isDisposed else { return }
        cancelNextUpAutoPlay()
        vividPlaybackController.pause()
        // The viewer has gone to sleep: this device leaves a Prism session,
        // so the group's next action can't start it playing again.
        PrismCenter.shared.sleepTimerStopped(self)
        // A load still being prepared starts playing when it's ready, which
        // would undo the pause, so it is told to come up paused instead.
        if freshLoadOwnsFailureHandling, freshLoadTask != nil {
            sleepTimerHoldsPendingLoad = true
        }
    }
}
