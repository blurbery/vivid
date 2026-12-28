import Foundation

/// The Sleep Timer control: its choices, and what the player does when the
/// timer ends. A timed choice pauses playback; End of Episode lets the
/// episode finish and then holds Next Up's autoplay, and After 2 or 3
/// Episodes does that on the last of them.
extension PlayerViewModel {
    /// Movies normally stop on their own. A queue or a channel gives them a
    /// successor.
    var canSleepAtEndOfEpisode: Bool {
        currentWatchDetail?.type == "episode"
            || (currentWatchDetail?.type == "movie" && (queuedSuccessor != nil || nextProgramme != nil))
    }

    func sleepTimerLabel(_ choice: SleepTimer.Choice) -> String {
        if choice == .endOfEpisode, currentWatchDetail?.type == "movie" {
            return String(localized: "End of Movie")
        }
        return SleepTimerText.label(choice)
    }

    /// Playback stops when the current item ends instead of playing the next
    /// one: End of Episode, or the last episode of a count. A movie from the
    /// queue is never that last episode, so it plays on to the next title.
    var sleepTimerStopsAtEndOfItem: Bool {
        sleepTimer.stopsAtEndOfItem || (sleepTimer.isOnLastEpisode && currentItemIsEpisode)
    }

    var currentItemIsEpisode: Bool {
        currentWatchDetail.map { $0.type == "episode" } ?? reloadsEpisode
    }

    /// The current item ended, or the viewer or autoplay is moving on from
    /// it. True when the timer was waiting for that, which turns it off. An
    /// episode that never played, such as a next episode that failed to
    /// start, isn't counted.
    @discardableResult
    func sleepTimerItemEnded() -> Bool {
        sleepTimer.itemEnded(countsAsEpisode: currentItemIsEpisode && (hasStartedPlayback || hasReachedEndOfFile))
    }

    /// What the chip shows: the time left, the episodes left, or End of
    /// Episode, which has no clock.
    var sleepTimerChipText: String {
        switch sleepTimer.choice {
        case .endOfEpisode: sleepTimerLabel(.endOfEpisode)
        case .episodes: SleepTimerText.episodesLeft(sleepTimer.remainingEpisodes)
        case .off, .minutes: PlayerTimeFormatter.formatCountdown(sleepTimer.remainingSeconds)
        }
    }

    /// Off, the timed choices, then End of Episode and the episode counts
    /// when they apply. A running one stays on the list even after the item
    /// changes.
    var sleepTimerChoices: [SleepTimer.Choice] {
        var choices: [SleepTimer.Choice] = [.off] + SleepTimer.minuteOptions.map { .minutes($0) }
        if canSleepAtEndOfEpisode || sleepTimer.stopsAtEndOfItem {
            choices.append(.endOfEpisode)
        }
        if currentItemIsEpisode {
            choices += SleepTimer.episodeOptions.map { .episodes($0) }
        } else if case .episodes = sleepTimer.choice {
            choices.append(sleepTimer.choice)
        }
        return choices
    }

    func setSleepTimer(_ choice: SleepTimer.Choice) {
        let heldAutoplay = sleepTimerStopsAtEndOfItem
        sleepTimer.set(choice)
        if sleepTimerStopsAtEndOfItem {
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
        sleepTimerStoppedPlayback = true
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
