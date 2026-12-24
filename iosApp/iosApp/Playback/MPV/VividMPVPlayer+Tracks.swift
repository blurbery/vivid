// SPDX-License-Identifier: GPL-3.0-only
// Additional permission applies to Vivid's adapter only: LICENSE-APPLE-EXCEPTION.
#if os(iOS) || os(tvOS)
import AVFoundation
import Combine

// MARK: - Tracks

extension VividMPVPlayer {
    /// A track as the player lists it. Its id is the source stream index
    /// when mpv knows it, otherwise mpv's own id.
    nonisolated static func trackInfo(_ info: [String: Any]) -> TrackInfo {
        TrackInfo(id: Int(info["ff-index"] as? Int64 ?? info["id"] as? Int64 ?? 0),
                  name: info["title"] as? String ?? "",
                  codec: info["codec"] as? String ?? "",
                  language: info["lang"] as? String,
                  channels: Int(info["demux-channel-count"] as? Int64 ?? 0),
                  isDefault: info["default"] as? Bool ?? false,
                  isForced: info["forced"] as? Bool ?? false,
                  isHearingImpaired: info["hearing-impaired"] as? Bool ?? false,
                  isExternal: info["external"] as? Bool ?? false,
                  isNativelyRenderedSubtitle: true,
                  sourceStreamIndex: (info["ff-index"] as? Int64).map(Int.init))
    }

    func readTracks() {
        audioTracks = rawTracks.filter { $0["type"] as? String == "audio" }.map(Self.trackInfo)
        subtitleTracks = rawTracks.filter { $0["type"] as? String == "sub" && $0["external"] as? Bool != true }
            .map(Self.trackInfo)
        subtitleTracks += externalTracks.sorted { $0.key < $1.key }.map { id, track in
            let drawnByLucid = nativeExternalFiles[id] != nil
            return TrackInfo(id: id, name: track.name ?? String(localized: "External subtitles"),
                             codec: drawnByLucid ? "ass" : "", language: track.language,
                             isDefault: track.isDefault, isForced: track.isForced,
                             isHearingImpaired: track.isHearingImpaired,
                             isExternal: true, isNativelyRenderedSubtitle: drawnByLucid,
                             embeddedTitle: track.embeddedTitle)
        }
        videoTrack = rawTracks.first { $0["type"] as? String == "video" } ?? [:]
        sourceDVProfile = (videoTrack["dolby-vision-profile"] as? Int64).flatMap { $0 > 0 ? Int($0) : nil }
        if sourceDVProfile != nil { sourceVideoFormat = .dolbyVision }
        recordSourceVideo()
        if let selected = rawTracks.first(where: { $0["type"] as? String == "audio" && $0["selected"] as? Bool == true }) {
            activeAudioTrackIndex = sourceTrackID(mpvID: (selected["id"] as? Int64).map(Int.init), type: "audio")
        }
        applyInitialAudioSelection()
        // A file Lucid draws gets a new mpv id once it's added, so it's selected again.
        let drawnByLucid = { (id: Int) in
            self.nativeExternalFiles[id] != nil || (self.pictureInPictureActive && self.pictureInPictureFiles[id] != nil)
        }
        if let id = activeSubtitleTrackIndex, drawnByLucid(id) { selectSubtitleTrack(index: id) }
        if let id = secondarySubtitleID, drawnByLucid(id) { selectSecondarySubtitleTrack(index: id) }
    }

    func sourceTrackID(mpvID: Int?, type: String) -> Int? {
        guard let mpvID,
              let track = rawTracks.first(where: { $0["type"] as? String == type && $0["id"] as? Int64 == Int64(mpvID) })
        else { return nil }
        return Int(track["ff-index"] as? Int64 ?? Int64(mpvID))
    }

    private func mpvTrackID(sourceID: Int, type: String) -> Int? {
        guard let track = rawTracks.first(where: {
            $0["type"] as? String == type && Int($0["ff-index"] as? Int64 ?? $0["id"] as? Int64 ?? -1) == sourceID
        }) else { return nil }
        return (track["id"] as? Int64).map(Int.init)
    }

    /// The mpv id of the audio track the plan chose (usually the one this
    /// device can play or pass through): by source stream index when known,
    /// otherwise by position among the file's audio tracks. The core selects
    /// it before mpv starts; `applyInitialAudioSelection` makes the same
    /// choice after load, where it's then already selected.
    nonisolated static func plannedAudioTrackID(in tracks: [[String: Any]], streamIndex: Int32?, ordinal: Int?) -> Int64? {
        let audio = tracks.filter { $0["type"] as? String == "audio" }
        if let streamIndex {
            return audio.first { $0["ff-index"] as? Int64 == Int64(streamIndex) }?["id"] as? Int64
        }
        guard let ordinal, audio.indices.contains(ordinal) else { return nil }
        return audio[ordinal]["id"] as? Int64
    }

    /// Selects the planned audio track once per load, after `file-loaded`.
    func applyInitialAudioSelection() {
        guard isSessionReady, !initialAudioApplied, !audioTracks.isEmpty, let source else { return }
        if let streamIndex = source.audioSourceStreamIndex {
            // Waits for a track list that has the planned stream.
            guard let track = rawTracks.first(where: {
                $0["type"] as? String == "audio" && $0["ff-index"] as? Int64 == Int64(streamIndex)
            }), track["id"] as? Int64 != nil else { return }
            selectAudioTrack(index: Int(streamIndex))
        } else if let ordinal = source.options.audioTrackOrdinal, audioTracks.indices.contains(ordinal) {
            selectAudioTrack(index: audioTracks[ordinal].id)
        }
        initialAudioApplied = true
    }

    func selectAudioTrack(index: Int) {
        guard let id = mpvTrackID(sourceID: index, type: "audio") else { return }
        PlaybackSessionRecorder.shared.settling()
        core?.setProperty("aid", value: String(id))
    }
}

// MARK: - Subtitles

extension VividMPVPlayer {
    func applySubtitleSettings(appearance: SubtitleAppearance, delayMilliseconds: Int,
                               secondaryDelayMilliseconds: Int? = nil) {
        subtitleDelaySeconds = Double(delayMilliseconds) / 1000
        secondarySubtitleDelaySeconds = Double(secondaryDelayMilliseconds ?? delayMilliseconds) / 1000
        subtitleAppearance = appearance
        subtitleGeometry = currentSubtitleGeometry
        subtitleStyleOptions = LucidSubtitleStyle.options(appearance, geometry: subtitleGeometry, range: subtitleVideoRange)
        for (name, value) in subtitleStyleOptions { sendSubtitleStyle(name, value) }
        core?.setProperty("sub-delay", value: lucidDelay(subtitleDelaySeconds, track: activeSubtitleTrackIndex))
        core?.setProperty("secondary-sub-delay",
                          value: lucidDelay(secondarySubtitleDelaySeconds, track: secondarySubtitleID))
        updateExternalCues()
    }

    func selectSubtitleTrack(index: Int) {
        activeSubtitleTrackIndex = index
        addPictureInPictureCopy(index)
        core?.setProperty("sid", value: subtitleMPVID(index).map(String.init) ?? "no")
        core?.setProperty("sub-delay", value: lucidDelay(subtitleDelaySeconds, track: index))
        updateExternalCues()
    }

    func selectSecondarySubtitleTrack(index: Int) {
        secondarySubtitleID = index
        addPictureInPictureCopy(index)
        core?.setProperty("secondary-sid", value: subtitleMPVID(index).map(String.init) ?? "no")
        core?.setProperty("secondary-sub-delay", value: lucidDelay(secondarySubtitleDelaySeconds, track: index))
        updateExternalCues()
    }

    func clearSubtitle() {
        activeSubtitleTrackIndex = nil
        core?.setProperty("sid", value: "no")
        updateExternalCues()
    }

    func clearSecondarySubtitle() {
        secondarySubtitleID = nil
        core?.setProperty("secondary-sid", value: "no")
        updateExternalCues()
    }

    func addExternalSubtitleTrack(_ track: ExternalSubtitleTrack) -> TrackInfo {
        let id = externalTracks.first { $0.value == track }?.key ?? nextExternalID
        if externalTracks[id] == nil {
            nextExternalID += 1
            externalTracks[id] = track
            readTracks()
            isLoadingSubtitles = true
            subtitleTasks[id] = loadExternalSubtitle(track, id: id, token: generation)
        }
        // readTracks lists every external track, so this one is always there.
        return subtitleTracks.first { $0.id == id }!
    }

    /// Text files become cues the overlay draws; ASS files are given to Lucid.
    private func loadExternalSubtitle(_ track: ExternalSubtitleTrack, id: Int, token: UInt64) -> Task<Void, Never> {
        Task { @MainActor [weak self] in
            var pendingNativeFile: URL?
            var failed = false
            defer {
                if let pendingNativeFile { try? FileManager.default.removeItem(at: pendingNativeFile) }
            }
            do {
                // Read and parsed off the main actor. The load may have ended,
                // or the file been removed, by the time this is back on it.
                let (text, document) = try await VividSubtitleLoader.contents(of: track)
                guard let self, generation == token, !Task.isCancelled else { return }
                switch document {
                case .cues(let cues):
                    externalCues[id] = VividSubtitleCueCursor(cues)
                    #if os(iOS)
                    pictureInPictureTexts[id] = text
                    if id == activeSubtitleTrackIndex || id == secondarySubtitleID { addPictureInPictureCopy(id) }
                    #endif
                case .ass(let text):
                    let file = Self.temporarySubtitleFile(extension: "ass")
                    try text.write(to: file, atomically: true, encoding: .utf8)
                    pendingNativeFile = file
                    guard let core else { throw CancellationError() }
                    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                        core.commandAsync(["sub-add", file.path, "auto"]) { result in
                            continuation.resume(with: result.map { _ in () })
                        }
                    }
                    guard generation == token, !Task.isCancelled else { return }
                    nativeExternalFiles[id] = file
                    pendingNativeFile = nil
                    readTracks()
                }
                updateExternalCues()
            } catch {
                guard let self, generation == token else { return }
                trace?.event("mpv_external_subtitle_failed")
                // A load that was stopped or replaced isn't a failed file.
                failed = !(error is CancellationError) && !Task.isCancelled
            }
            guard let self, generation == token else { return }
            subtitleTasks[id] = nil
            isLoadingSubtitles = !subtitleTasks.isEmpty
            if failed, externalTracks[id] != nil { externalSubtitleFailed.send(id) }
        }
    }

    /// Whether an external track's text has arrived.
    func hasLoadedExternalSubtitle(id: Int) -> Bool {
        externalCues[id] != nil || nativeExternalFiles[id] != nil
    }

    /// Adds a track whose cues arrive while it plays (a live translation):
    /// nothing is fetched, and `setLiveSubtitleCues` fills it in. The
    /// overlay draws it like a text file's cues. It has no file for Lucid,
    /// so Picture in Picture doesn't show it.
    func addLiveSubtitleTrack(_ track: ExternalSubtitleTrack) -> TrackInfo {
        let id = nextExternalID
        nextExternalID += 1
        externalTracks[id] = track
        externalCues[id] = VividSubtitleCueCursor([])
        liveSubtitleIDs.insert(id)
        readTracks()
        return subtitleTracks.first { $0.id == id }!
    }

    /// Replaces a live track's cues. Callers only ever add to the end, so
    /// the offsets of cues already showing stay as they were.
    func setLiveSubtitleCues(_ cues: [SubtitleCue], id: Int) {
        guard liveSubtitleIDs.contains(id) else { return }
        externalCues[id] = VividSubtitleCueCursor(cues)
        updateExternalCues()
    }

    /// Takes a live track away again, turning it off if it was showing.
    func removeLiveSubtitleTrack(id: Int) {
        guard liveSubtitleIDs.remove(id) != nil else { return }
        externalTracks[id] = nil
        externalCues[id] = nil
        if activeSubtitleTrackIndex == id { clearSubtitle() }
        if secondarySubtitleID == id { clearSecondarySubtitle() }
        readTracks()
    }

    /// Forgets an external subtitle file whose text never arrived, so adding
    /// the same file again fetches it again. A file that loaded stays: Lucid
    /// may hold a copy of it. Returns whether the track was removed.
    @discardableResult
    func removeExternalSubtitleTrack(id: Int) -> Bool {
        guard externalTracks[id] != nil, externalCues[id] == nil, nativeExternalFiles[id] == nil,
              pictureInPictureFiles[id] == nil, pictureInPictureTexts[id] == nil else { return false }
        subtitleTasks[id]?.cancel()
        subtitleTasks[id] = nil
        isLoadingSubtitles = !subtitleTasks.isEmpty
        externalTracks[id] = nil
        if activeSubtitleTrackIndex == id { clearSubtitle() }
        if secondarySubtitleID == id { clearSecondarySubtitle() }
        readTracks()
        return true
    }

    private static func temporarySubtitleFile(extension pathExtension: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("vivid-subtitle-" + UUID().uuidString)
            .appendingPathExtension(pathExtension)
    }

    /// Lucid's delay for a track: the setting, less the offset an external
    /// file's timeline is known to have.
    private func lucidDelay(_ seconds: Double, track id: Int?) -> String {
        String(seconds - (externalTracks[id ?? -1]?.nativeTimelineOffsetSeconds ?? 0))
    }

    /// The mpv id to select for a track: the file Lucid draws for an external
    /// track (its Picture in Picture copy only while that runs), nothing for an
    /// external track the overlay draws, otherwise the embedded track.
    private func subtitleMPVID(_ id: Int) -> Int? {
        if let file = nativeExternalFiles[id] ?? (pictureInPictureActive ? pictureInPictureFiles[id] : nil) {
            return rawTracks.first {
                $0["type"] as? String == "sub" && $0["external-filename"] as? String == file.path
            }.flatMap { ($0["id"] as? Int64).map(Int.init) }
        }
        return externalTracks[id] == nil ? mpvTrackID(sourceID: id, type: "sub") : nil
    }

    /// Gives Lucid a copy of a chosen text file the overlay draws, without
    /// selecting it, so libass can draw it into Picture in Picture. Only
    /// chosen files, so a title with many server subtitle files doesn't open
    /// them all. The text is kept until the copy is added, so a failed copy
    /// is tried again the next time the file is chosen.
    private func addPictureInPictureCopy(_ id: Int) {
        #if os(iOS)
        guard let core, !core.audioOnly, let text = pictureInPictureTexts[id], let track = externalTracks[id],
              pictureInPictureCopying.insert(id).inserted else { return }
        let hint = track.formatHint?.lowercased() ?? track.url.pathExtension.lowercased()
        let file = Self.temporarySubtitleFile(extension: ["vtt", "webvtt"].contains(hint) ? "vtt" : "srt")
        guard (try? text.write(to: file, atomically: true, encoding: .utf8)) != nil else {
            pictureInPictureCopying.remove(id)
            trace?.event("mpv_pip_subtitle_copy_failed")
            return
        }
        let token = generation
        core.commandAsync(["sub-add", file.path, "auto"]) { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self, generation == token else {
                    try? FileManager.default.removeItem(at: file)
                    return
                }
                pictureInPictureCopying.remove(id)
                guard case .success = result else {
                    try? FileManager.default.removeItem(at: file)
                    trace?.event("mpv_pip_subtitle_copy_failed")
                    return
                }
                pictureInPictureTexts[id] = nil
                pictureInPictureFiles[id] = file
                readTracks()
            }
        }
        #endif
    }

    /// The time an external file's cues are chosen at. Its cues are on the
    /// movie's timeline, which a server stream that starts partway through
    /// (a resumed or re-anchored remux) runs ahead of the engine's clock by
    /// the track's timeline offset. With no offset the two are the same.
    private func externalCueClock(track id: Int?, delay: Double) -> Double {
        currentTime + (externalTracks[id ?? -1]?.nativeTimelineOffsetSeconds ?? 0) - delay
    }

    /// Publishes the cues the overlay draws, only when they change.
    func updateExternalCues() {
        let primary = externalCues[activeSubtitleTrackIndex ?? -1]?
            .selection(at: externalCueClock(track: activeSubtitleTrackIndex, delay: subtitleDelaySeconds)) ?? .empty
        let primaryPublication = CuePublication(
            trackID: primary.offsets.isEmpty ? nil : activeSubtitleTrackIndex, offsets: primary.offsets)
        if primaryPublication != primaryCuePublication {
            primaryCuePublication = primaryPublication
            subtitleCues = primary.cues
        }
        let secondary = externalCues[secondarySubtitleID ?? -1]?
            .selection(at: externalCueClock(track: secondarySubtitleID, delay: secondarySubtitleDelaySeconds)) ?? .empty
        let secondaryPublication = CuePublication(
            trackID: secondary.offsets.isEmpty ? nil : secondarySubtitleID, offsets: secondary.offsets)
        if secondaryPublication != secondaryCuePublication {
            secondaryCuePublication = secondaryPublication
            secondarySubtitleCues = secondary.cues
        }
    }

    /// The shown video, which libass sizes and places subtitles against.
    private var currentSubtitleGeometry: LucidSubtitleStyle.Geometry? {
        guard let layer = core?.sampleBufferDisplayLayer else { return nil }
        return LucidSubtitleStyle.Geometry(layer: layer.bounds.size, picture: softwareDisplaySize)
    }

    /// Sends the style keys a new video size or shape changes. The overlay's
    /// minimum sizes are points on screen, so on a small picture the same
    /// appearance needs larger values.
    func refreshSubtitleGeometry() {
        let geometry = currentSubtitleGeometry
        guard subtitleAppearance != nil, geometry != subtitleGeometry else { return }
        subtitleGeometry = geometry
        refreshSubtitleStyle()
    }

    /// Sends the style keys that differ from the ones last sent.
    func refreshSubtitleStyle() {
        guard let appearance = subtitleAppearance else { return }
        let options = LucidSubtitleStyle.options(appearance, geometry: subtitleGeometry, range: subtitleVideoRange)
        for (name, value) in options where subtitleStyleOptions[name] != value { sendSubtitleStyle(name, value) }
        subtitleStyleOptions = options
    }

    /// The brightness is left out while the core already has it, so a viewer
    /// who never changes it adds no write to a load.
    private func sendSubtitleStyle(_ name: String, _ value: String) {
        if name == LucidSubtitleStyle.brightnessOption {
            guard value != engineSubtitleBrightness else { return }
            engineSubtitleBrightness = value
        }
        core?.setProperty(name, value: value)
    }

    #if DEBUG
    /// Exercises the same clock event as the media core without opening a source.
    func debugReceivePlaybackTime(_ seconds: Double) {
        property("time-pos", value: seconds, token: generation)
    }

    /// Delivers a media-core property change to the current load, as the
    /// core's delegate does, without opening a source.
    func debugReceiveProperty(_ name: String, value: Any?) {
        property(name, value: value, token: generation)
    }

    /// Delivers a media-core event to the current load, as the core's
    /// delegate does, without opening a source.
    func debugReceiveEvent(_ name: String, data: [String: Any]? = nil) {
        event(name, data: data, token: generation)
    }

    /// The load of an external subtitle file, so a test can wait for one it
    /// has stopped or removed to finish.
    func debugSubtitleLoad(id: Int) -> Task<Void, Never>? { subtitleTasks[id] }

    /// Attaches a managed stream source to the current load, as opening one
    /// through the managed reader does, without opening a source.
    func debugAttachManagedSource(_ source: VividManagedStreamSource) {
        managedSource = source
    }
    #endif
}
#endif
