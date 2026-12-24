import Foundation

/// Player settings applied to the engine: speed, video gravity, subtitle
/// appearance and delay, and where the automatic subtitle pick takes its
/// preferences from.
extension PlayerViewModel {
    // MARK: - Applying settings

    func applySettingsToPlayer() {
        vividPlaybackController.setSpeed(prismEffectivePlaybackSpeed)
        vividPlaybackController.engine.videoGravity = settings.videoGravity.avGravity
    }

    func applySubtitleAppearanceToPlayer() {
        vividPlaybackController.engine.applySubtitleSettings(
            appearance: settings.effectiveSubtitleAppearance,
            delayMilliseconds: subtitleDelayMs,
            secondaryDelayMilliseconds: secondarySubtitleDelayMs
        )
    }

    /// Keeps running playback on the saved subtitle style when Settings >
    /// Subtitles changes it while Picture in Picture plays: the player's view,
    /// which applies changes otherwise, is off screen then.
    func observeSubtitleAppearance() {
        withObservationTracking {
            _ = settings.effectiveSubtitleAppearance
        } onChange: { [weak self] in
            // Called before the new value is stored, and only once.
            Task { @MainActor [weak self] in
                guard let self, !isDisposed else { return }
                applySubtitleAppearanceToPlayer()
                observeSubtitleAppearance()
            }
        }
    }

    @MainActor
    func refreshSettingsFromServer() async {
        await settings.reloadForCurrentProfile()
        applySettingsToPlayer()
    }

    // MARK: - Speed and gravity

    func setPlaybackSpeed(_ rate: Double) {
        if PrismCenter.shared.coordinator != nil {
            // During Prism the speed is the group's: everyone follows it,
            // and the viewer's saved speed comes back when the session ends.
            let speed = PlayerSettings.clampPlaybackSpeed(rate)
            prismGroupRate = speed
            prismNote(.rate(speed))
        } else {
            handoffSpeed = nil
            let speed = PlayerSettings.clampPlaybackSpeed(rate)
            if currentWatchDetail == nil {
                speedPickedWhileLoading = speed
            } else if !rememberSeriesSpeed(speed) {
                settings.setPlaybackSpeed(speed)
            }
        }
        vividPlaybackController.setSpeed(prismEffectivePlaybackSpeed)
        scheduleHideControls()
    }

    /// Touch-and-hold fast forward on iPhone and iPad. The rate goes straight
    /// to the engine and is never saved, for a series or otherwise, so letting
    /// go restores the viewer's speed. Does nothing while paused, since a held
    /// 2x on a paused player means nothing.
    func beginHoldFastForward(rate: Double = 2.0) {
        // During Prism a held 2x would only pull this device out of step.
        guard !isHoldFastForwarding, isPlaying, prismGroupRate == nil, PrismCenter.shared.coordinator == nil else { return }
        isHoldFastForwarding = true
        vividPlaybackController.setSpeed(rate)
    }

    /// Always restores the viewer's speed, even if playback paused during the
    /// hold: the engine doesn't start a paused clock on `setSpeed`, and a
    /// leftover hold rate would make the next play resume at 2x.
    func endHoldFastForward() {
        guard isHoldFastForwarding else { return }
        isHoldFastForwarding = false
        vividPlaybackController.setSpeed(prismEffectivePlaybackSpeed)
    }

    func setVideoGravity(_ gravity: VideoGravity) {
        settings.setVideoGravity(gravity)
        guard backendCapabilities.supportsVideoGravity else { return }
        vividPlaybackController.engine.videoGravity = settings.videoGravity.avGravity
    }

    // MARK: - Audio enhancements and delay

    /// Keeps running playback on the saved audio settings, whoever changes
    /// them: the player's Audio controls, Settings > Playback while Picture in
    /// Picture plays, or Reset Playback Settings.
    ///
    /// The enhancements and the delay are watched apart, so a delay step
    /// never asks the engine for the enhancements again.
    func observeAudioSettings() {
        observeAudioEnhancement()
        observeAudioDelay()
    }

    private func observeAudioEnhancement() {
        withObservationTracking {
            _ = settings.audioEnhancement
        } onChange: { [weak self] in
            // Called before the new value is stored, and only once.
            Task { @MainActor [weak self] in
                guard let self, !isDisposed else { return }
                vividPlaybackController.setAudioEnhancement(settings.audioEnhancement)
                observeAudioEnhancement()
            }
        }
    }

    private func observeAudioDelay() {
        withObservationTracking {
            _ = settings.audioDelayMs
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !isDisposed else { return }
                vividPlaybackController.setAudioDelay(milliseconds: settings.audioDelayMs)
                observeAudioDelay()
            }
        }
    }

    /// The engine ignores a value it already has, so this swaps no output
    /// and seeks nothing when only one of them changed.
    func applyAudioSettingsToPlayer() {
        vividPlaybackController.setAudioEnhancement(settings.audioEnhancement)
        vividPlaybackController.setAudioDelay(milliseconds: settings.audioDelayMs)
    }

    // MARK: - Subtitle delay

    /// The delay the Subtitle Delay controls show and change: an OpenSubtitles
    /// file's own offset while it's the main subtitle, otherwise the normal
    /// subtitle delay.
    var subtitleDelayMs: Int {
        #if os(iOS) || os(tvOS)
        if let entry = selectedOpenSubtitle { return entry.offsetMs }
        #endif
        return settings.subtitleSyncMs
    }

    /// The secondary subtitle's delay: its own offset when it's an
    /// OpenSubtitles file, otherwise the normal subtitle delay.
    var secondarySubtitleDelayMs: Int {
        #if os(iOS) || os(tvOS)
        if let id = selectedSecondarySubtitleId, let entry = openSubtitleFiles.entries[id] { return entry.offsetMs }
        #endif
        return settings.subtitleSyncMs
    }

    /// A live change while the control is being adjusted; nothing is saved
    /// until `setSubtitleSyncMilliseconds`.
    func previewSubtitleDelay(_ milliseconds: Int) {
        #if os(iOS) || os(tvOS)
        if selectedOpenSubtitle != nil {
            setOpenSubtitleOffset(milliseconds, save: false)
            return
        }
        #endif
        settings.subtitleSyncMs = milliseconds
    }

    func setSubtitleSyncMilliseconds(_ milliseconds: Int) {
        #if os(iOS) || os(tvOS)
        if selectedOpenSubtitle != nil {
            setOpenSubtitleOffset(milliseconds, save: true)
            return
        }
        #endif
        settings.setSubtitleSyncMs(milliseconds)
        applySubtitleAppearanceToPlayer()
    }

    /// Something was opened from outside the player: its subtitles start
    /// with no delay.
    func clearSubtitleDelay() {
        subtitleDelaySource = nil
        settings.setSubtitleSyncMs(0)
    }

    /// Called as each load learns what it opens. The delay stays for the same
    /// title (a reload, a retry, another version) and for another episode of
    /// its series, and goes back to 0 for a different film or series,
    /// whether the queue, a Prism group or the end of the cinema intros
    /// brought it. A download's own record names the series when its
    /// manifest doesn't, as offline Next Up goes by it.
    func carrySubtitleDelay(to detail: WatchDetail) {
        let namesSeries = detail.seriesId?.isEmpty == false
        let source = (namesSeries ? nil : offlinePlaybackContext?.seriesKey) ?? Self.viewingAudioSource(detail)
        if let subtitleDelaySource, subtitleDelaySource != source { settings.setSubtitleSyncMs(0) }
        subtitleDelaySource = source
    }

    // MARK: - Subtitle appearance

    @MainActor
    func setSubtitleAppearance(_ appearance: SubtitleAppearance) async {
        let followedDeviceSettings = settings.subtitleMatchesSystemAppearance
        await settings.setSubtitleAppearance(appearance)
        applySubtitleAppearanceToPlayer()
        // Editing the style leaves Use Device Settings, and the subtitle choice
        // goes back to Settings > Subtitles with it.
        if followedDeviceSettings, !settings.subtitleMatchesSystemAppearance {
            subtitleSettingsSourceDidChange()
        }
    }

    @MainActor
    func setSubtitleDeviceOverrideEnabled(_ enabled: Bool) async {
        await settings.setSubtitleDeviceOverrideEnabled(enabled)
        applySubtitleAppearanceToPlayer()
    }

    @MainActor
    func setSubtitleMatchesSystemAppearance(_ enabled: Bool) {
        settings.setSubtitleMatchesSystemAppearance(enabled)
        applySubtitleAppearanceToPlayer()
        subtitleSettingsSourceDidChange()
    }

    /// The device's caption settings may have changed (MediaAccessibility's
    /// notification, or a return to the app). With Use Device Settings on, the
    /// new style reaches the engine and Auto picks again, unless a subtitle
    /// was picked in this viewing.
    @MainActor
    func systemCaptionSettingsDidChange() {
        guard !isDisposed, settings.subtitleMatchesSystemAppearance else { return }
        settings.refreshSubtitleSystemAppearance()
        applySubtitleAppearanceToPlayer()
        subtitleOrderingLanguage = settings.subtitleSystemSelectionPreferences.preferredLanguages.first
        guard !hasExplicitSubtitleChoice, viewingSubtitlePrefs == nil else { return }
        prefsForCurrentItem = automaticSubtitlePrefsSnapshot()
        prefsResolvedForCurrentItem = false
        applyAutoSubtitlePreferencesIfNeeded(forceReevaluation: true)
    }

    /// Use Device Settings changed, so the automatic pick starts again from
    /// the settings now in charge, and a pick made in this viewing is dropped.
    @MainActor
    private func subtitleSettingsSourceDidChange() {
        subtitleOrderingLanguage = settings.subtitleMatchesSystemAppearance
            ? settings.subtitleSystemSelectionPreferences.preferredLanguages.first
            : settings.preferredSubtitleLanguage
        hasExplicitSubtitleChoice = false
        viewingSubtitlePrefs = nil
        prefsForCurrentItem = automaticSubtitlePrefsSnapshot()
        prefsResolvedForCurrentItem = false
        applyAutoSubtitlePreferencesIfNeeded(forceReevaluation: true)
    }
}
