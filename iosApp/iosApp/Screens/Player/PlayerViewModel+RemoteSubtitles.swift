import Foundation
import MediaPlayer

/// Subtitles in the Apple TV Remote on iPhone and other system remotes.
///
/// They're offered the tracks Vivid's own menu lists, and what they choose
/// goes through `selectSubtitle` and `disableSubtitles` like a pick in that
/// menu. Apple TV only: iPhone and iPad publish no subtitle options.
extension PlayerViewModel {
    // MARK: - Publishing

    /// Called whenever the tracks or the selection may have changed. One
    /// change can touch both several times over, so it waits a turn and
    /// publishes where they settle.
    func remoteSubtitlesDidChange() {
        #if os(tvOS)
        guard remoteSubtitleSync == nil, !isDisposed else { return }
        remoteSubtitleSync = Task { @MainActor [weak self] in
            guard let self else { return }
            self.remoteSubtitleSync = nil
            guard self.syncRemoteSubtitles() else { return }
            self.lastNowPlayingPush = Date()
            self.pushNowPlayingSnapshot()
        }
        #endif
    }

    /// Hands Now Playing the current tracks and selection. Nothing is built
    /// when they're as they were. Returns whether they changed and are worth
    /// publishing with a fresh position: before the first picture they go
    /// out with the publish that comes with it.
    @discardableResult
    func syncRemoteSubtitles() -> Bool {
        // A video withdrawn at its end offers nothing until it's back.
        guard !isDisposed, !nowPlayingWithdrawnAtEnd else { return false }
        guard !subtitleTracks.isEmpty else {
            _ = remoteSubtitleCatalogue.list([], contentID: nil, selectedID: nil, turnOnID: nil)
            if remoteSubtitleList != nil {
                remoteSubtitleList = nil
                nowPlaying.setSubtitleOptions(nil)
                nowPlaying.republish()
            }
            return false
        }
        // While a load is opening its picks are still on their way to the
        // engine. What was offered before it stays until then.
        guard isVividLoadEstablished else { return false }
        noteShownSubtitle()
        let list = remoteSubtitleCatalogue.list(
            orderedSubtitleTracks,
            contentID: currentWatchDetail?.contentId,
            selectedID: selectedSubtitleId,
            turnOnID: subtitleToTurnOn()?.trackId
        )
        guard list != remoteSubtitleList else { return false }
        remoteSubtitleList = list
        nowPlaying.setSubtitleOptions(list.map(RemoteSubtitleOptions.init))
        return startedVividLoadEpoch == activeVividLoadEpoch
    }

    /// Clears what was offered along with the Now Playing item, so the next
    /// sync publishes it again.
    func forgetRemoteSubtitles() {
        remoteSubtitleList = nil
    }

    // MARK: - Commands

    var remoteSubtitleHandlers: VividVideoNowPlayingCoordinator.Subtitles? {
        #if os(tvOS)
        return .init(
            turnOn: { [weak self] in self?.turnOnSubtitlesFromRemote($0) ?? .commandFailed },
            turnOff: { [weak self] in self?.turnOffSubtitlesFromRemote() ?? .commandFailed }
        )
        #else
        return nil
        #endif
    }

    /// Shows the subtitle a remote chose, or with no identifier the one that
    /// "On" brings back.
    func turnOnSubtitlesFromRemote(_ identifier: String?) -> MPRemoteCommandHandlerStatus {
        guard !isDisposed, isVividLoadEstablished else { return .noActionableNowPlayingItem }
        let wanted: PlayerTrack?
        if let identifier {
            wanted = remoteSubtitleCatalogue.track(
                for: identifier, in: orderedSubtitleTracks, contentID: currentWatchDetail?.contentId)
        } else {
            wanted = subtitleToTurnOn()
        }
        guard let wanted, canShowSubtitle(wanted) else { return .noSuchContent }
        selectSubtitle(wanted)
        return .success
    }

    /// Off. The option that comes with the command doesn't matter: Off means
    /// the same whichever track the remote last knew about.
    func turnOffSubtitlesFromRemote() -> MPRemoteCommandHandlerStatus {
        guard !isDisposed, isVividLoadEstablished else { return .noActionableNowPlayingItem }
        guard !subtitleTracks.isEmpty else { return .noSuchContent }
        noteShownSubtitle()
        disableSubtitles()
        return .success
    }

    // MARK: - On after Off

    /// Keeps the viewer's own subtitle for On, not one a skip-back replay is
    /// showing. It goes no further than the series, or the title outside one.
    private func noteShownSubtitle() {
        guard !showsOnlyForcedLines, let shownID = viewerSubtitleId,
              let track = subtitleTracks.first(where: { $0.trackId == shownID }) else { return }
        lastShownSubtitle = (track, subtitleDelaySource)
    }

    /// What On brings back: the subtitle showing now, the one that showed
    /// last, or the one the automatic choice would pick. Where that choice
    /// is no subtitles (Settings set to Off, say), it's the full track in a
    /// language the viewer reads, and failing that the first full track.
    func subtitleToTurnOn() -> PlayerTrack? {
        let offered = orderedSubtitleTracks.filter(canShowSubtitle)
        if !showsOnlyForcedLines, let shownID = viewerSubtitleId,
           let shown = offered.first(where: { $0.trackId == shownID }) {
            return shown
        }
        let last = lastShownSubtitle.flatMap { $0.source == subtitleDelaySource ? $0.track : nil }
        if let last {
            let identity = RemoteSubtitleCatalogue.Identity(last)
            if let same = offered.first(where: { RemoteSubtitleCatalogue.Identity($0) == identity }) { return same }
        }
        // As with the automatic choice, a row that would make the server
        // encode the video comes in only when there's nothing else.
        let automatic = subtitleTracksForAutomaticPick.filter(canShowSubtitle)
        let candidates = automatic.isEmpty ? offered : automatic
        let settingsPrefs = Self.settingsSubtitlePrefs(settings)
        // With no subtitle language chosen, Auto only shows forced lines.
        // Someone asking for subtitles wants the full track.
        let onlyForcedLines = settingsPrefs.forcedFollowsAudio && !settings.subtitleMatchesSystemAppearance
        // After a quality change or in the next episode the last one can have
        // another id, so its language and kind are looked for.
        let choices = [last.map { Self.viewingSubtitlePrefs(for: $0) }, seriesSubtitlePrefsForCurrentItem,
                       onlyForcedLines ? nil : settingsPrefs]
        for prefs in choices.compactMap({ $0 }) {
            if case .select(let track) = automaticSubtitlePick(prefs, among: candidates) { return track }
        }
        return ReplaySubtitles.track(
            in: candidates, languages: viewerSubtitleLanguages(settingsPrefs),
            preferAccessibility: settingsPrefs.preferAccessibilityTracks
        ) ?? candidates.first { !SubtitleAutoResolver.isForced($0) } ?? candidates.first
    }

    /// Whether choosing the row in Vivid's menu would do anything, by the
    /// same rule as `selectSubtitle`.
    private func canShowSubtitle(_ track: PlayerTrack) -> Bool {
        isServerBurnInRow(track.trackId) || isSelectableSubtitle(track)
    }
}
