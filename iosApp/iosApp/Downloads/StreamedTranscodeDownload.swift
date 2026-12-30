import Foundation

/// Smaller-quality downloads from Emby and Jellyfin, made by the server's
/// playback transcoder: the file is converted as it's sent and the background
/// session saves the stream. It needs only the account's download and
/// playback transcoding permissions, so it works on any Emby or Jellyfin
/// server, with or without a conversion service, and keeps going while the
/// app is closed.
///
/// The server can't know the final length, so progress uses an estimate from
/// the bitrate and runtime, and an interrupted transfer starts again instead
/// of resuming.
enum StreamedTranscodeDownload {
    /// The account may transcode playback, which is all this needs on top of
    /// the download permission.
    static func isAllowed(policy: [String: Any]) -> Bool {
        policy["EnableContentDownloading"] as? Bool == true
            && policy["EnableVideoPlaybackTranscoding"] as? Bool != false
    }

    /// The largest output height for each preset, on Silo's download ladder.
    static func maxHeight(_ format: DownloadFormat) -> Int? { format.ladderMaxHeight }

    static func audioBitrateKbps(_ format: DownloadFormat) -> Int {
        (format.targetBitrateKbps ?? 0) >= 5_000 ? 192 : 128
    }

    // MARK: The file request

    /// The query for `/Videos/{id}/stream.mp4`: H.264 with stereo AAC in MP4,
    /// which every Apple device plays, capped to the preset's bitrate and
    /// height. A fresh play session for each request keeps a retry from
    /// joining an earlier, abandoned transcode. nil for the original file.
    static func query(format: DownloadFormat, sourceID: String, audioStreamIndex: Int?, deviceID: String) -> [String: String]? {
        guard let videoKbps = format.targetBitrateKbps, let height = maxHeight(format) else { return nil }
        var query = [
            "Static": "false",
            "Container": "mp4",
            "MediaSourceId": sourceID,
            "VideoCodec": "h264",
            "AudioCodec": "aac",
            "MaxAudioChannels": "2",
            "VideoBitrate": String(videoKbps * 1000),
            "AudioBitrate": String(audioBitrateKbps(format) * 1000),
            "MaxHeight": String(height),
            "DeviceId": deviceID,
            "PlaySessionId": UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased(),
        ]
        if let audioStreamIndex { query["AudioStreamIndex"] = String(audioStreamIndex) }
        return query
    }

    /// The expected size of a transcoded file, from its bitrates and runtime.
    static func estimatedBytes(format: DownloadFormat, durationSeconds: Double?) -> Int64? {
        guard let videoKbps = format.targetBitrateKbps, let seconds = durationSeconds, seconds > 0 else { return nil }
        let bytesPerSecond = Double(videoKbps + audioBitrateKbps(format)) * 1000 / 8
        return Int64(exactly: (bytesPerSecond * seconds).rounded(.towardZero))
    }

    // MARK: The audio track

    /// The audio languages one saved profile asks for: Settings > Playback >
    /// Audio Language, and the ones it remembered for a series, by series ID.
    struct AudioPreference: Equatable, Sendable {
        var settings = ""
        var series: [String: String] = [:]

        /// The preference of the profile that `identity` signed in, which may
        /// no longer be the active one. `accountID` is the saved account's
        /// number for the server's user.
        @MainActor
        static func saved(for identity: CapturedOrdinaryRequestAuth?, accountID: String) -> Self {
            guard let identity else { return Self() }
            return saved(
                for: identity, accountID: accountID,
                mainAddress: ServerRegistry.addresses(forServerID: identity.account.serverId)?.first,
                deviceID: AppleDeviceIdentity.current.id, accounts: TVSavedAccountStore.shared.accounts,
                seriesTracks: .shared, defaults: .standard
            )
        }

        /// Settings are kept under the server's main address, whichever of
        /// its addresses the sign-in is using.
        @MainActor
        static func saved(for identity: CapturedOrdinaryRequestAuth, accountID: String, mainAddress: String?,
                          deviceID: String, accounts: [TVSavedAccount], seriesTracks: SeriesTrackPreferences,
                          defaults: UserDefaults) -> Self {
            let scopeID = PlayerSettings.scopeIdentifier(
                serverURL: mainAddress ?? identity.account.serverURL, profileID: identity.profileId ?? "",
                deviceID: deviceID
            )
            let account = accounts.first { $0.serverID == identity.account.serverId && $0.userID == accountID }
            return Self(
                settings: scopeID.map { PlayerSettings.savedAudioLanguage(scopeID: $0, defaults: defaults) } ?? "",
                series: seriesTracks.choices(for: account?.id).compactMapValues(\.audio)
            )
        }

        /// The preference a smaller download asked for now would use. nil on
        /// Silo, where the server picks the audio, and when signed out.
        @MainActor
        static func current() async -> Self? {
            guard let identity = await TokenStore.shared.captureOrdinaryRequestAuth(),
                  let user = await TokenStore.shared.nativeUserID(expected: identity.account), !user.isEmpty else { return nil }
            switch MediaServerProvider.forServerID(identity.account.serverId) {
            case .emby: return saved(for: identity, accountID: String(EmbyAdapter.numberID(user)))
            case .jellyfin: return saved(for: identity, accountID: String(JellyfinAdapter.numberID(user)))
            case .silo: return nil
            }
        }
    }

    /// The language of the one track a smaller download of `version` would
    /// carry, from the choice its registration makes. nil when the file has
    /// no known tracks, names no track to ask for or doesn't say the language.
    static func audioLanguage(of version: FileVersion, seriesID: String?, audio: AudioPreference) -> String? {
        // `version` and a registration list the same tracks in the same order.
        guard let tracks = version.audioTracks, !tracks.isEmpty else { return nil }
        var manifest: [String: Any] = ["audioTracks": tracks.map { track -> [String: Any] in
            var entry: [String: Any] = [:]
            entry["language"] = track.language
            entry["title"] = track.title
            entry["embeddedTitle"] = track.embeddedTitle
            entry["default"] = track.isDefault
            return entry
        }]
        manifest["seriesId"] = seriesID
        manifest["selectedAudioTrackIndex"] = version.effectiveAudioTrackIndex
        // A track's place in the list stands in for the server's stream
        // index. A track the server gave no index has no place, so it can't
        // be asked for here either.
        var source: [String: Any] = ["MediaStreams": tracks.map { track -> [String: Any] in
            var stream: [String: Any] = ["Type": "Audio"]
            stream["Index"] = track.index
            return stream
        }]
        source["DefaultAudioStreamIndex"] = version.effectiveAudioTrackIndex
        let selected = audioTrack(manifest: manifest, source: source, audio: audio)
        guard selected.streamIndex != nil else { return nil }
        return tracks[selected.ordinal].language
    }

    /// The one audio track a transcode carries, as its place in the
    /// manifest's list and the server's stream index, which needn't match.
    /// It's in the language streaming would start with. The server's default
    /// is kept when it's already in that language, and when no track is in a
    /// language the profile wants, unless it's an audio description or a
    /// commentary and the language has a normal track.
    private static func audioTrack(manifest: [String: Any], source: [String: Any],
                                   audio: AudioPreference) -> (ordinal: Int, streamIndex: Int?) {
        let entries = manifest["audioTracks"] as? [[String: Any]] ?? []
        let streams = (source["MediaStreams"] as? [[String: Any]] ?? []).filter { $0["Type"] as? String == "Audio" }
        let serverDefault = (manifest["selectedAudioTrackIndex"] as? Int).flatMap { entries.indices.contains($0) ? $0 : nil }
        let fallback = (ordinal: serverDefault ?? 0, streamIndex: source["DefaultAudioStreamIndex"] as? Int)
        guard streams.count == entries.count else { return fallback }

        let tracks = entries.map { entry in
            // The server turns whichever track it is into AAC, so the file's
            // own codec mustn't favour one track over another.
            AudioTrack(index: nil, codec: "aac", channels: nil, channelLayout: nil, bitrate: nil,
                       sampleRate: nil, language: entry["language"] as? String, title: entry["title"] as? String,
                       embeddedTitle: entry["embeddedTitle"] as? String, isDefault: entry["default"] as? Bool)
        }
        let language = VividInitialAudioPreference.preferredLanguage(
            viewing: (manifest["seriesId"] as? String).flatMap { audio.series[$0] }, settings: audio.settings, tracks: tracks
        )
        guard let ordinal = VividInitialAudioPreference.selectedOrdinal(manual: nil, tracks: tracks, preferredLanguage: language),
              let streamIndex = streams[ordinal]["Index"] as? Int else { return fallback }
        let wanted = VividInitialAudioPreference.languages(selectedOrdinal: nil, tracks: tracks, fallbackLanguage: language)
        let isWanted = tracks[ordinal].language.map { track in
            wanted.contains { SubtitleAutoResolver.languagesMatch(track, $0) }
        } ?? false
        // Original Language means the file's own default. The server's can
        // follow a language set for the user there.
        let isOriginal = language == PlaybackPrefSentinel.originalLanguage && tracks.contains { $0.isDefault == true }
        if !isWanted, !isOriginal, let serverDefault {
            // The file's default first, as streaming picks. Untagged tracks
            // count as one language.
            let kept = tracks[serverDefault].language ?? ""
            // As streaming does when the device asks for audio description.
            if AudioDescriptionPreference.isOn, let described = tracks.indices.first(where: { index in
                let language = tracks[index].language ?? ""
                return AudioTrackPurpose(tracks[index]) == .description
                    && (kept.isEmpty ? language.isEmpty : SubtitleAutoResolver.languagesMatch(language, kept))
            }), let describedIndex = streams[described]["Index"] as? Int {
                return (ordinal: described, streamIndex: describedIndex)
            }
            let mains = tracks.indices.filter { index in
                let language = tracks[index].language ?? ""
                return AudioTrackPurpose(tracks[index]) == .main
                    && (kept.isEmpty ? language.isEmpty : SubtitleAutoResolver.languagesMatch(language, kept))
            }
            guard AudioTrackPurpose(tracks[serverDefault]) != .main,
                  let main = mains.first(where: { tracks[$0].isDefault == true }) ?? mains.first,
                  let mainIndex = streams[main]["Index"] as? Int else { return fallback }
            return (ordinal: main, streamIndex: mainIndex)
        }
        if !isOriginal, let serverDefault, let chosen = tracks[ordinal].language, let kept = tracks[serverDefault].language,
           SubtitleAutoResolver.languagesMatch(kept, chosen),
           AudioTrackPurpose(tracks[serverDefault]) == AudioTrackPurpose(tracks[ordinal]) {
            return fallback
        }
        return (ordinal: ordinal, streamIndex: streamIndex)
    }

    // MARK: The stored registration

    /// Rewrites an original-file registration (its `manifest` and `row`) to
    /// describe the transcoded file the stream will make, and records the
    /// preset and audio track the file request needs. The track is chosen
    /// only here, so every later request for the file asks for the same one.
    /// Does nothing for the original quality.
    static func apply(_ format: DownloadFormat, to entry: inout [String: Any], source: [String: Any],
                      audio: AudioPreference = AudioPreference()) {
        guard format != .original,
              var manifest = entry["manifest"] as? [String: Any],
              var row = entry["row"] as? [String: Any] else { return }
        let estimate = estimatedBytes(format: format, durationSeconds: manifest["durationSeconds"] as? Double)

        manifest["quality"] = format.rawValue
        manifest["effectiveQuality"] = format.rawValue
        manifest["targetBitrateKbps"] = format.targetBitrateKbps
        manifest["deliveryFormat"] = "mp4"
        manifest["container"] = "mp4"
        manifest["codecVideo"] = "h264"
        manifest["codecAudio"] = "aac"
        manifest["hdr"] = false
        manifest["fileSize"] = estimate
        if let height = maxHeight(format), let resolution = manifest["resolution"] as? String,
           let sourceHeight = Int(resolution.dropLast()), sourceHeight > height {
            manifest["resolution"] = "\(height)p"
        }
        // The transcode carries one audio track: the one the request asks for.
        let selected = audioTrack(manifest: manifest, source: source, audio: audio)
        if let tracks = manifest["audioTracks"] as? [[String: Any]], !tracks.isEmpty {
            var track = tracks[selected.ordinal]
            track["index"] = 0
            track["codec"] = "aac"
            if let channels = track["channels"] as? Int { track["channels"] = min(channels, 2) }
            manifest["audioTracks"] = [track]
            manifest["selectedAudioTrackIndex"] = 0
        }

        row["quality"] = format.rawValue
        row["effectiveQuality"] = format.rawValue
        row["targetBitrateKbps"] = format.targetBitrateKbps
        row["deliveryFormat"] = "mp4"
        row["fileSize"] = estimate

        entry["manifest"] = manifest
        entry["row"] = row
        entry["transcode"] = format.rawValue
        entry["audioStreamIndex"] = selected.streamIndex
    }

    /// The preset a stored registration streams in, or nil for an original file.
    static func format(of entry: [String: Any]) -> DownloadFormat? {
        guard let raw = entry["transcode"] as? String, let format = DownloadFormat(rawValue: raw),
              format != .original else { return nil }
        return format
    }
}
