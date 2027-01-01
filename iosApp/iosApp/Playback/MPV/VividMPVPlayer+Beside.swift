// SPDX-License-Identifier: GPL-3.0-only
// Additional permission applies to Vivid's adapter only: LICENSE-APPLE-EXCEPTION.
#if os(iOS) || os(tvOS)
import AVFoundation

// MARK: - Beside other players

/// Several players at once, as in Live's multiview. What they would otherwise
/// fight over is one thing for the whole app: the audio session, the external
/// screen and the latest-playback report. A player beside others leaves all
/// three alone, and its sound is stereo, which needs no output of its own kind.
///
/// Nothing here runs for a player that's on its own, which is every film,
/// episode, trailer and single channel.
extension VividMPVPlayer {
    /// Where this player's playback is reported. Nil for one opened beside
    /// others, as there's one record for the app.
    var report: PlaybackSessionRecorder? { openedBesideOthers ? nil : .shared }

    /// The audio session is given back when this player stops for good, and
    /// not when any earlier one does.
    func ownAudioSession() {
        let token = UUID()
        audioSessionToken = token
        Self.audioSessionOwner = token
    }

    /// What's open keeps the sound and the report it was opened with. The one
    /// left on its own looks after the session from then on.
    func companyChanged() {
        if source == nil { openedBesideOthers = isBesideOthers }
        core?.staysOnDevice = isBesideOthers
        if !isBesideOthers { ownAudioSession() }
    }

    // MARK: Silence

    nonisolated static let output = "avfoundation", noOutput = "null"

    /// Whether only one of the app's outputs is heard at a time. HomePods and
    /// other AirPlay speakers play the one that opened last, and a mute on it
    /// makes no difference, so the silent ones have none. Apple TV always does
    /// this, as its sound can move to them at any time. Anywhere else a mute
    /// is enough, and changes what's heard at once.
    static var hasOneOutput: Bool {
        #if os(tvOS)
        true
        #else
        AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .airPlay }
        #endif
    }

    /// What Lucid is given for its volume.
    var volumeForEngine: Float { holdsVolumeDown ? 0 : volume }

    /// Silences this player, or lets it be heard, at once. `volume` can't: Lucid
    /// applies that as sound joins the output's queue, which is seconds long.
    /// The muted output goes on keeping the picture's time.
    func setSilenced(_ silenced: Bool) {
        guard silenced != isSilenced else { return }
        isSilenced = silenced
        muteOutput()
    }

    /// Every output opens unmuted, so each new one is told again. Until there
    /// is one, a silenced player gives it nothing to play.
    private func muteOutput() {
        guard let core else { return holdsVolumeDown = isSilenced }
        let token = generation, silenced = isSilenced
        if !silenced { holdVolumeDown(false) }
        let none = silenced && (hasNoOutput || Self.hasOneOutput)
        if none != hasNoOutput {
            hasNoOutput = none
            core.setProperty("ao", value: none ? Self.noOutput : Self.output)
        }
        guard !none else { return }
        core.setPropertyAsync("ao-mute", value: silenced ? "yes" : "no") { [weak self] result in
            guard let self, generation == token, silenced, isSilenced else { return }
            if case .success = result { holdVolumeDown(false) } else { holdVolumeDown(true) }
        }
    }

    private func holdVolumeDown(_ held: Bool) {
        guard held != holdsVolumeDown else { return }
        holdsVolumeDown = held
        core?.setProperty("volume", value: String(volumeForEngine * 100))
    }

    /// Lucid's audio output opened, closed or changed.
    func audioOutputChanged() {
        if isSilenced {
            holdVolumeDown(true)
            if outputChannels != nil { muteOutput() }
        }
        if outputChannels != nil { audioOutputOpened?() }
    }

    /// Asks again for the speakers this player's sound is for. Each output that
    /// opens asks for its own number, for the whole app, and a stereo one
    /// beside this would leave a 5.1 channel in stereo.
    func askForItsSpeakers() {
        guard let outputChannels, outputChannels > 2, outputAudioFormat?.contains("spdif") != true else { return }
        let session = AVAudioSession.sharedInstance()
        try? session.setPreferredOutputNumberOfChannels(min(outputChannels, session.maximumOutputNumberOfChannels))
    }

    // MARK: The picture

    /// Interlaced pictures are deinterlaced on the processor. A small one
    /// beside others does without. It changes on the picture that's playing,
    /// with no reload.
    func setDeinterlacing(_ on: Bool) {
        guard on != deinterlaces else { return }
        deinterlaces = on
        guard let core else { return }
        core.deinterlacesFrames = on
        deinterlacesOnceKnown = on && rawTracks.isEmpty
        if !deinterlacesOnceKnown { core.setProperty("deinterlace", value: on ? VividPlayerCoreBase.deinterlaceMode(forTracks: rawTracks) : "no") }
    }

    func tracksAreKnown() {
        guard deinterlacesOnceKnown, !rawTracks.isEmpty else { return }
        deinterlacesOnceKnown = false
        core?.setProperty("deinterlace", value: VividPlayerCoreBase.deinterlaceMode(forTracks: rawTracks))
    }
}
#endif
