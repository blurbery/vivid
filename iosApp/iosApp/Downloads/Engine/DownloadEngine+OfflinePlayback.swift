import Foundation

extension DownloadRecord {
    /// A smaller copy can keep the source ID but renumber its audio tracks.
    var isOriginalQuality: Bool { (effectiveQuality ?? format) == DownloadFormat.original.rawValue }
}

/// A downloaded item ready for the player, with no network.
struct OfflinePreparedPlayback {
    let prepared: PreparedPlayback
    /// Only the manual choice, never an automatic language match.
    let acceptedAudioTrackIndex: Int?
    let downloadId: String
    /// The leaf id: the episode, else the item itself.
    let mediaItemId: String
    /// The record's series, as offline Next Up finds it. A manifest can lack one.
    let seriesKey: String?
    /// The last episode number the file holds, or nil when that isn't known.
    let lastEpisodeNumber: Int?
    let posterFileURL: URL?
}

/// Builds the player's prepared playback from what is saved on the device.
enum OfflinePlaybackBuilder {
    enum LoadError: LocalizedError {
        case recordMissing
        case manifestMissing
        case mediaMissing

        var errorDescription: String? {
            switch self {
            case .recordMissing:
                String(localized: "This download is no longer on this device.")
            case .manifestMissing:
                String(localized: "The offline playback data for this download is missing. Delete and re-download it.")
            case .mediaMissing:
                String(localized: "The downloaded video file is missing. Delete and re-download it.")
            }
        }
    }

    /// The page and player use the same duration and resume cut-offs.
    /// An explicit zero means Start Over, even with a saved position.
    static func resume(saved: SavedProgress?, manifestDuration: Double?, override: Double? = nil)
        -> (position: Double?, fraction: Double?) {
        let duration = [manifestDuration, saved?.duration].compactMap { $0 }.first { $0.isFinite && $0 > 0 }
        let candidate = [override, saved?.position].compactMap { $0 }.first { $0.isFinite && $0 >= 0 }
        guard let position = LeafItemUserData.resumePosition(candidate, duration: duration) else { return (nil, nil) }
        return (position, duration.map { position / $0 })
    }

    /// Retry and seek reloads keep their exact position, even in the first
    /// 30 seconds or the last 5.
    static func startPosition(saved: SavedProgress?, manifestDuration: Double?, startFromBeginning: Bool,
                              override: Double?, keepsOverride: Bool) -> Double {
        if startFromBeginning { return 0 }
        if keepsOverride, let override, override.isFinite, override >= 0 { return override }
        return resume(saved: saved, manifestDuration: manifestDuration, override: override).position ?? 0
    }

    /// Reads only the loaded scope's records and files. The offline launch
    /// path activates the scope first.
    @MainActor
    static func loadPreparedPlayback(downloadId: String, startFromBeginning: Bool, resumePositionOverride: Double?,
                                     keepsOverride: Bool = false,
                                     preferredAudioTrackIndex: Int? = nil, viewingAudioLanguage: String? = nil,
                                     viewingAudioSource: String? = nil, seriesProfileID: String? = nil,
                                     audioLanguage: String? = nil) async throws -> OfflinePreparedPlayback {
        let manager = DownloadManager.shared
        guard let record = manager.record(withId: downloadId), record.isPlayableOffline else { throw LoadError.recordMissing }
        // When a file isn't found, the scan decides whether the video is gone or
        // only out of reach.
        guard let manifest = await manager.readManifest(for: record) else {
            manager.refreshStorageUsage()
            throw LoadError.manifestMissing
        }
        guard let mediaURL = manager.mediaFileURL(for: record),
              FileManager.default.fileExists(atPath: mediaURL.path) else {
            manager.refreshStorageUsage()
            throw LoadError.mediaMissing
        }
        let leafId = record.leafMediaItemId

        let position = startPosition(
            saved: manager.savedProgress(for: leafId), manifestDuration: manifest.durationSeconds,
            startFromBeginning: startFromBeginning, override: resumePositionOverride, keepsOverride: keepsOverride
        )

        let savedSidecars = sidecars(for: manifest, savedFiles: record.subtitleFilenames) { name in
            manager.savedFileURL(named: name, forRecord: record.id)
        }
        return loadPreparedPlayback(
            record: record, manifest: manifest, mediaURL: mediaURL, sidecars: savedSidecars, resumePosition: position,
            preferredAudioTrackIndex: preferredAudioTrackIndex,
            viewingAudioLanguage: VividInitialAudioPreference.carriedLanguage(
                viewingAudioLanguage, from: viewingAudioSource, contentId: leafId, seriesId: manifest.seriesId
            ) ?? manifest.seriesId.flatMap {
                SeriesTrackPreferences.shared.choices(for: seriesProfileID)[$0]?.audio
            },
            audioLanguage: audioLanguage,
            posterFileURL: record.posterFilename.flatMap { manager.savedFileURL(named: $0, forRecord: record.id) }
        )
    }

    /// Assemble the local load once the record and its manifest have been read.
    @MainActor
    static func loadPreparedPlayback(record: DownloadRecord, manifest: OfflineManifest, mediaURL: URL,
                                     sidecars: [SubtitleUrl], resumePosition: Double?, preferredAudioTrackIndex: Int?,
                                     viewingAudioLanguage: String?, audioLanguage: String?, posterFileURL: URL? = nil) -> OfflinePreparedPlayback {
        let leafId = record.leafMediaItemId
        // Silo already merged the embedded and display titles; Emby and
        // Jellyfin registrations keep both. The engine assigns stream ids.
        let audioTracks = manifest.audioTracks?.map { entry in
            AudioTrack(index: nil, codec: entry.codec, channels: entry.channels, channelLayout: entry.layout,
                       bitrate: entry.bitrate, sampleRate: entry.sampleRate, language: entry.language,
                       title: entry.title, embeddedTitle: entry.embeddedTitle, isDefault: entry.isDefault)
        }
        // The engine probes the file for video, subtitle and chapter tracks.
        let version = FileVersion(
            fileId: manifest.mediaFileId, fileName: nil, resolution: manifest.resolution,
            codecVideo: manifest.codecVideo, codecAudio: manifest.codecAudio, hdr: manifest.hdr,
            container: manifest.container, fileSize: manifest.fileSize, duration: manifest.durationSeconds,
            bitrate: bitrateKbps(manifest), videoTracks: nil, audioTracks: audioTracks, subtitleTracks: nil,
            chapters: nil, intro: manifest.intro, credits: manifest.credits, recap: manifest.recap
        )
        let detail = WatchDetail(offlineLeafContentId: leafId, manifest: manifest, version: version)

        var acceptedAudioTrackIndex: Int?
        let audioIndex: Int?
        if let tracks = audioTracks, !tracks.isEmpty, let audioLanguage {
            if let preferredAudioTrackIndex, tracks.indices.contains(preferredAudioTrackIndex),
               record.isOriginalQuality, manifest.mediaFileId == record.mediaFileId,
               (manifest.effectiveQuality ?? manifest.quality) == DownloadFormat.original.rawValue {
                acceptedAudioTrackIndex = preferredAudioTrackIndex
            }

            // Streaming's rule: a manual pick, then this viewing's language,
            // then Settings. The server's choice at download time isn't used.
            let language = VividInitialAudioPreference.preferredLanguage(
                viewing: viewingAudioLanguage, settings: audioLanguage, tracks: tracks
            )
            audioIndex = VividInitialAudioPreference.selectedOrdinal(
                manual: acceptedAudioTrackIndex, tracks: tracks, preferredLanguage: language
            )
        } else {
            audioIndex = manifest.selectedAudioTrackIndex
        }

        let session = PlaybackSessionResponse(
            sessionId: "offline-\(manifest.downloadId)", userId: nil, profileId: nil,
            mediaFileId: manifest.mediaFileId, playMethod: "direct", position: resumePosition ?? 0, isPaused: false,
            streamUrl: mediaURL.absoluteString, audioTrackIndex: audioIndex, durationSeconds: manifest.durationSeconds,
            timelineOffsetSeconds: 0, subtitleUrls: sidecars.isEmpty ? nil : sidecars, playbackInfo: nil
        )
        return OfflinePreparedPlayback(
            prepared: PreparedPlayback(watchDetail: detail, selectedVersion: version, session: session),
            acceptedAudioTrackIndex: acceptedAudioTrackIndex, downloadId: record.id, mediaItemId: leafId,
            seriesKey: OfflineNextUp.seriesKey(record), lastEpisodeNumber: manifest.lastEpisodeNumber,
            posterFileURL: posterFileURL
        )
    }

    /// The delivered file's bitrate in kbps, else the manifest's target. A
    /// duration under a second is a corrupt manifest.
    static func bitrateKbps(_ manifest: OfflineManifest) -> Int? {
        if let size = manifest.fileSize, size > 0, let duration = manifest.durationSeconds, duration >= 1 {
            let kbps = Double(size) * 8 / duration / 1000
            if kbps.isFinite, kbps >= 1, kbps < 2_147_483_647 { return Int(kbps) }
        }
        return manifest.targetBitrateKbps
    }

    /// Saved subtitle files as the player's local sidecars, in the manifest's
    /// order. Emby and Jellyfin keep their own stream index as the id, so it
    /// matches the online sidecar; Silo uses the list position.
    static func sidecars(for manifest: OfflineManifest, savedFiles: [String: String],
                         location: (String) -> URL?) -> [SubtitleUrl] {
        var claimed: Set<Int> = []
        var sidecars: [SubtitleUrl] = []
        for item in DownloadEngine.SubtitleFiles.savable(in: manifest) {
            let id = item.entry.index ?? item.position
            guard id >= 0, claimed.insert(id).inserted else { continue }
            guard let name = savedFiles[item.entry.fetchUrl], let url = location(name), url.isFileURL,
                  FileManager.default.fileExists(atPath: url.path) else { continue }
            sidecars.append(SubtitleUrl(
                index: id, language: item.entry.language, codec: item.ext,
                label: item.entry.title ?? String(localized: "External"), source: "external",
                forced: item.entry.forced, default: item.entry.isDefault, hearingImpaired: item.entry.hearingImpaired,
                url: url.absoluteString, embeddedTitle: item.entry.embeddedTitle
            ))
        }
        return sidecars
    }
}

extension WatchDetail {
    /// The watch detail of a downloaded item, from its saved manifest.
    init(offlineLeafContentId: String, manifest: OfflineManifest, version: FileVersion) {
        contentId = offlineLeafContentId
        type = manifest.type
        title = manifest.title
        year = manifest.year
        overview = manifest.overview
        versions = [version]
        subtitles = nil
        intro = manifest.intro
        credits = manifest.credits
        userData = nil
        seriesId = manifest.seriesId
        seriesTitle = manifest.seriesTitle
        seasonNumber = manifest.seasonNumber
        episodeNumber = manifest.episodeNumber
        effectiveSubtitleLanguage = nil
        effectiveSubtitleMode = nil
        effectiveShowForcedSubtitles = nil
        effectiveSubtitleTrackSignature = nil
    }
}
