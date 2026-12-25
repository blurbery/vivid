import Foundation

/// One Jellyfin playback session: negotiating the stream through
/// PlaybackInfo, and the play session's start, progress, ping and stop
/// reports.
@MainActor
final class JellyfinPlayback {
    let connection: JellyfinConnection
    let itemID: String
    let sourceID: String
    let playSessionID: String
    let stream: StreamRequest
    /// `DirectPlay` or `Transcode`, as the reports send it.
    let method: String
    /// The audio and subtitle stream indexes the session asked for.
    let audioIndex: Int?
    let subtitleIndex: Int?
    /// The server stream index of each catalogue audio track, by ordinal.
    let audioStreamIndexes: [Int?]
    /// What's playing now, once the player has said; reports name these.
    private(set) var playingTracks: MediaServerPlayingTracks?
    private var lastPosition: Double
    private var started = false
    private var stopped = false

    init(connection: JellyfinConnection, itemID: String, sourceID: String, playSessionID: String,
         stream: StreamRequest, method: String, audioIndex: Int?, subtitleIndex: Int?, position: Double,
         audioStreamIndexes: [Int?] = []) {
        self.connection = connection
        self.itemID = itemID
        self.sourceID = sourceID
        self.playSessionID = playSessionID
        self.stream = stream
        self.method = method
        self.audioIndex = audioIndex
        self.subtitleIndex = subtitleIndex
        self.lastPosition = position
        self.audioStreamIndexes = audioStreamIndexes
    }

    func update(playingTracks: MediaServerPlayingTracks) {
        self.playingTracks = playingTracks
    }

    /// Seconds as Jellyfin's 100-nanosecond ticks: 0 for anything not
    /// positive and finite, `Int64.max` past the range.
    /// The server's `TranscodingUrl` as the address to play, for Lucid
    /// Engine and AirPlay alike: resolved against the API base
    /// (`JellyfinConnection.url` with the path `/`), kept on the server's origin and
    /// stripped of credentials and the start time (see
    /// `MediaServerAirPlayReceiver.cleanTranscodingURL`).
    nonisolated static func transcodeStreamURL(serverURL: String, transcodingURL: String) -> URL? {
        guard let base = try? JellyfinConnection.url(serverURL: serverURL, path: "/") else { return nil }
        return MediaServerAirPlayReceiver.cleanTranscodingURL(transcodingURL, base: base)
    }

    nonisolated static func ticks(_ seconds: Double) -> Int64 {
        guard seconds.isFinite, seconds > 0 else { return 0 }
        guard seconds < Double(Int64.max / 10_000_000) else { return Int64.max }
        return Int64(seconds * 10_000_000)
    }

    // MARK: - PlaybackInfo

    /// Applies the device's and the chosen quality's limits to a PlaybackInfo
    /// body: codec profiles, the transcode size cap (the lower of the device
    /// ceiling and the quality's height), and turning off direct play and
    /// stream copy when the source is larger than that, or is HDR or Dolby
    /// Vision the display can't show.
    nonisolated static func applyPlaybackLimits(to body: inout [String: Any], source: [String: Any], quality: String?,
                                                hdr: Bool, dolbyVision: Bool, device: DeviceProfileVideoLimits) {
        let video = (source["MediaStreams"] as? [[String: Any]] ?? []).first { $0["Type"] as? String == "Video" } ?? [:]
        let range = ((video["VideoRangeType"] as? String ?? "") + " " + (video["VideoRange"] as? String ?? "")).lowercased()
        let isDolbyVision = (video["DvProfile"] as? Int ?? 0) > 0 || range.contains("dovi") || range.contains("dolby")
        let isHDR = isDolbyVision || range.contains("hdr") || range.contains("hlg")
        let qualityHeight = ApplePlaybackQuality.requestOptions.first { $0.id == quality }?.resolution
            .split(separator: "p").first.flatMap { Int($0) }
        let height = device.effectiveMaxHeight(qualityHeight: qualityHeight)
        let width = device.maxWidth

        var profile = body["DeviceProfile"] as? [String: Any] ?? [:]
        let codecProfiles = device.codecProfiles(qualityHeight: qualityHeight)
        if !codecProfiles.isEmpty { profile["CodecProfiles"] = codecProfiles }
        if let height {
            var transcodes = profile["TranscodingProfiles"] as? [[String: Any]] ?? []
            for index in transcodes.indices {
                transcodes[index]["MaxHeight"] = height
                if let width { transcodes[index]["MaxWidth"] = width }
            }
            profile["TranscodingProfiles"] = transcodes
        }

        let needsResize = height.map { (video["Height"] as? Int ?? 0) > $0 } ?? false
            || width.map { (video["Width"] as? Int ?? 0) > $0 } ?? false
        if needsResize || (!hdr && isHDR) || (!dolbyVision && isDolbyVision) {
            body["EnableDirectPlay"] = false
            body["EnableDirectStream"] = false
            body["AllowVideoStreamCopy"] = false
        }
        body["DeviceProfile"] = profile
    }

    /// The server's version for choosing the HLS container, read from
    /// `/System/Info/Public` as an optional reply (a refusal never signs
    /// anyone out) and kept for ten minutes per server address. Empty when
    /// unknown, which keeps the earlier MPEG-TS profile.
    static func hlsServerVersion(_ connection: JellyfinConnection) async -> String {
        if let cached = await JellyfinHLSVersions.shared.version(for: connection.serverURL) { return cached }
        guard let data = await connection.optionalData("/System/Info/Public"),
              let info = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let version = info["Version"] as? String, !version.isEmpty else { return "" }
        await JellyfinHLSVersions.shared.remember(version, for: connection.serverURL)
        return version
    }

    /// The `POST /Items/{id}/PlaybackInfo` body.
    nonisolated static func playbackInfoBody(userID: String, sourceID: String, start: Double, audioIndex: Int?,
                                             subtitleIndex: Int?, bitrateKbps: Int?, source: [String: Any],
                                             quality: String?, device: DeviceProfileVideoLimits,
                                             transcode: ServerHLSTranscode, serverVersion: String) -> [String: Any] {
        let deviceProfile: [String: Any] = [
            "Name": "Vivid",
            "MaxStreamingBitrate": (bitrateKbps ?? 200_000) * 1000,
            "DirectPlayProfiles": [[
                "Type": "Video",
                "Container": "mkv,mp4,m4v,mov,avi,ts,m2ts,webm",
                "VideoCodec": device.videoCodecs.joined(separator: ","),
                "AudioCodec": "aac,ac3,eac3,flac,alac,mp3,opus,vorbis,truehd,dts,pcm_s16le,pcm_s24le",
            ]],
            "TranscodingProfiles": transcode.profiles(for: .jellyfin(version: serverVersion), source: source),
            "SubtitleProfiles": [
                ["Format": "srt", "Method": "External"], ["Format": "ass", "Method": "External"],
                ["Format": "ssa", "Method": "External"], ["Format": "vtt", "Method": "External"],
                ["Format": "pgssub", "Method": "Embed"], ["Format": "dvdsub", "Method": "Embed"],
            ],
        ]
        var body: [String: Any] = [
            "UserId": userID,
            "MediaSourceId": sourceID,
            "StartTimeTicks": ticks(start),
            "IsPlayback": true,
            "AutoOpenLiveStream": false,
            "EnableDirectPlay": true,
            "EnableDirectStream": true,
            "EnableTranscoding": true,
            "SubtitleStreamIndex": subtitleIndex ?? -1,
            "DeviceProfile": deviceProfile,
        ]
        if let bitrateKbps, bitrateKbps > 0 { body["MaxStreamingBitrate"] = bitrateKbps * 1000 }
        if let audioIndex { body["AudioStreamIndex"] = audioIndex }
        applyPlaybackLimits(to: &body, source: source, quality: quality, hdr: true, dolbyVision: true, device: device)
        return body
    }

    // MARK: - Preparing a session

    /// `@unchecked Sendable` for the playback session bridge, which loads it
    /// on main and keeps it: `raw` is the item's JSON from
    /// `JSONSerialization`, which nothing changes once it's loaded.
    struct Metadata: @unchecked Sendable {
        let connection: JellyfinConnection
        let raw: [String: Any]
        let detail: WatchDetail
    }

    static func loadMetadata(contentID: String) async throws -> Metadata {
        let connection = try await JellyfinConnection.current()
        let adapter = JellyfinAdapter(connection: connection)
        // The server's own skip markers ride along on each media source.
        let raw = await adapter.addingMediaSegments(
            to: try await adapter.addingVersionState(
                to: adapter.rawItem(contentID, fields: JellyfinAdapter.playbackFields)))
        let payload = try await adapter.watchWithPreferences(raw)
        let detail = try JSONDecoder().decode(WatchDetail.self, from: JSONSerialization.data(withJSONObject: payload))
        try await connection.validate()
        return Metadata(connection: connection, raw: raw, detail: detail)
    }

    /// Negotiates the stream for one file version and builds the session.
    /// A direct play streams the file statically; a transcode uses the
    /// server's `TranscodingUrl`, which must be on the server's origin and is
    /// stripped of credential and start-time query items.
    static func prepare(metadata: Metadata, detail: WatchDetail, version: FileVersion, start: Double,
                        audioOrdinal: Int?, subtitleIndex: Int?, bitrateKbps: Int?, quality: String?,
                        burnInSubtitleIndex: Int? = nil) async throws -> (PreparedPlayback, JellyfinPlayback) {
        let connection = metadata.connection
        try await connection.validate()
        let sources = metadata.raw["MediaSources"] as? [[String: Any]] ?? []
        guard let source = sources.first(where: { ($0["Id"] as? String).map(JellyfinAdapter.numberID) == version.fileId }),
              let sourceID = source["Id"] as? String else { throw JellyfinError.playbackUnavailable }
        let audioStreams = (source["MediaStreams"] as? [[String: Any]] ?? []).filter { $0["Type"] as? String == "Audio" }
        let audioIndex = audioOrdinal.flatMap { audioStreams.indices.contains($0) ? audioStreams[$0]["Index"] as? Int : nil }
        let transcode = ServerHLSTranscode.current
        let serverVersion = await hlsServerVersion(connection)

        let body = playbackInfoBody(userID: connection.userID!, sourceID: sourceID, start: start, audioIndex: audioIndex,
                                    subtitleIndex: subtitleIndex, bitrateKbps: bitrateKbps, source: source,
                                    quality: quality, device: .current, transcode: transcode,
                                    serverVersion: serverVersion)
        let itemPathID = try JellyfinConnection.id(detail.contentId)
        let infoPath = "/Items/\(itemPathID)/PlaybackInfo"
        // `nonisolated(unsafe)`: `[String: Any]` can't be `Sendable`. This
        // request body is plain JSON built here, and nothing changes it after
        // it's handed to the request. Typed as the request's `Any?`, so the
        // value sent is this one rather than a converted copy.
        nonisolated(unsafe) let infoBody: Any? = body
        let info = try await connection.object("POST", infoPath, body: infoBody)
        guard let offer = ServerSubtitleBurnIn.Offer(info, sourceID: sourceID) else { throw JellyfinError.playbackUnavailable }
        let (chosen, transcodeSubtitles) = try await ServerSubtitleBurnIn.negotiate(
            offer, burnIn: burnInSubtitleIndex, sourceVideoCodec: version.codecVideo, body: body, sourceID: sourceID
        ) { burnBody in
            // `nonisolated(unsafe)`: the same body with the subtitle added.
            nonisolated(unsafe) let burnBody: Any? = burnBody
            return try await connection.object("POST", infoPath, body: burnBody)
        }
        let playable = chosen.playable
        let playSessionID = chosen.playSessionID
        let direct = chosen.direct

        let url: URL
        let method: String
        if direct {
            url = try JellyfinConnection.url(serverURL: connection.serverURL, path: "/Videos/\(itemPathID)/stream",
                                             query: ["Static": "true", "MediaSourceId": sourceID, "PlaySessionId": playSessionID])
            method = "DirectPlay"
        } else if let rawURL = playable["TranscodingUrl"] as? String,
                  let resolved = Self.transcodeStreamURL(serverURL: connection.serverURL, transcodingURL: rawURL) {
            url = transcode.mayCopyHDR(to: .jellyfin(version: serverVersion), source: source) && ServerHLSTranscode.urlAllowsVideoCopy(resolved)
                ? ServerHLSTranscode.variantPlaylistURL(resolved) : resolved
            method = "Transcode"
        } else {
            throw JellyfinError.playbackUnavailable
        }

        // Text subtitle files beside the media, and every text track while
        // transcoding (the transcode leaves them out), mount as sidecars.
        var subtitles: [SubtitleUrl] = []
        for track in playable["MediaStreams"] as? [[String: Any]] ?? []
        where track["Type"] as? String == "Subtitle" && (track["IsExternal"] as? Bool == true || !direct) {
            guard let index = track["Index"] as? Int, let codec = track["Codec"] as? String,
                  ServerSubtitleSidecars.isMountable(codec: codec) else { continue }
            let format = ServerSubtitleSidecars.format(codec)
            let subtitleURL = try JellyfinConnection.url(
                serverURL: connection.serverURL,
                path: "/Videos/\(itemPathID)/\(JellyfinConnection.id(sourceID))/Subtitles/\(index)/Stream.\(format)")
            subtitles.append(SubtitleUrl(index: index, language: track["Language"] as? String, codec: format,
                                         label: track["DisplayTitle"] as? String, source: "external",
                                         forced: track["IsForced"] as? Bool, default: track["IsDefault"] as? Bool,
                                         hearingImpaired: track["IsHearingImpaired"] as? Bool,
                                         url: subtitleURL.absoluteString, embeddedTitle: track["Title"] as? String))
        }

        let session = PlaybackSessionResponse(
            sessionId: playSessionID, userId: nil, profileId: connection.userID, mediaFileId: version.fileId,
            playMethod: method, position: start, isPaused: false, streamUrl: url.absoluteString,
            audioTrackIndex: audioOrdinal, durationSeconds: version.duration, subtitleUrls: subtitles,
            playbackInfo: PlaybackInfo(streamType: direct ? "direct" : "hls", transcodeAudio: !direct,
                                       videoCodec: direct ? version.codecVideo : nil,
                                       audioCodec: direct ? version.codecAudio : nil))
        let playback = JellyfinPlayback(
            connection: connection, itemID: detail.contentId, sourceID: sourceID, playSessionID: playSessionID,
            stream: StreamRequest(url: url, headers: connection.headers, serverUrl: connection.serverURL),
            method: method, audioIndex: audioIndex,
            subtitleIndex: transcodeSubtitles?.burnedIndex ?? subtitleIndex, position: start,
            audioStreamIndexes: audioStreams.map { $0["Index"] as? Int })
        try await connection.validate()
        let prepared = PreparedPlayback(
            watchDetail: detail, selectedVersion: version, session: session,
            activeQualityId: quality ?? ApplePlaybackQuality.autoId, bandwidthCap: .inEffect(bitrateKbps),
            nativeAudioStreamIndex: direct ? audioIndex.flatMap(Int32.init(exactly:)) : nil,
            nativeHLS: !direct, isGrowingStream: chosen.isGrowingStream, transcodeSubtitles: transcodeSubtitles,
            serverConversionReason: direct ? nil : PlaybackConversionReason.mediaServer(
                transcodingURL: offer.transcodingURL, body: body, source: source, qualityID: quality,
                drawsSubtitle: transcodeSubtitles?.burnedIndex != nil),
            nativeQualityOptions: playable["SupportsTranscoding"] as? Bool == true
                ? ApplePlaybackQuality.settingsOptions
                : [ApplePlaybackQuality.auto, ApplePlaybackQuality.original],
            scrubPreviewSheets: JellyfinScrubPreviews.sheets(
                item: metadata.raw, itemID: detail.contentId, sourceID: sourceID,
                serverURL: connection.serverURL, headers: connection.headers))
        return (prepared, playback)
    }

    // MARK: - Reports

    func ping() async throws {
        guard !stopped else { return }
        _ = try await connection.request("POST", "/Sessions/Playing/Ping", query: ["PlaySessionId": playSessionID])
    }

    /// Ends a load that never reached its first frame. Jellyfin treats a stop
    /// without a position as completion, so this stop is marked `Failed`,
    /// which retires the session without saving watch state.
    func stopWithoutProgress() async throws {
        guard !stopped else { return }
        _ = try await connection.request("POST", "/Sessions/Playing/Stopped", body: [
            "ItemId": itemID, "MediaSourceId": sourceID,
            "PlaySessionId": playSessionID, "Failed": true,
        ])
        stopped = true
    }

    /// Retires a replaced session at its last reported position. A session
    /// that never reported progress mustn't change watched state.
    func retireForReplacement() async throws {
        if started {
            try await report(position: lastPosition, isPaused: true, stopping: true)
        } else {
            try await stopWithoutProgress()
        }
    }

    /// Reports the position, starting the play session on the first report.
    /// A stopping report sends only the item, source, session and position.
    func report(position: Double, isPaused: Bool, stopping: Bool = false) async throws {
        guard !stopped else { return }
        lastPosition = position.isFinite ? max(0, position) : lastPosition
        let streams = (playingTracks ?? MediaServerPlayingTracks()).streamIndexes(
            audioStreamIndexes: audioStreamIndexes, directPlay: method == "DirectPlay",
            initialAudio: audioIndex, initialSubtitle: subtitleIndex)
        var body: [String: Any] = [
            "ItemId": itemID,
            "MediaSourceId": sourceID,
            "PlaySessionId": playSessionID,
            "PositionTicks": Self.ticks(lastPosition),
            "IsPaused": isPaused,
            "CanSeek": true,
            "PlayMethod": method,
            "SubtitleStreamIndex": streams.subtitle,
        ]
        if let audio = streams.audio { body["AudioStreamIndex"] = audio }
        if !started, !stopping {
            _ = try await connection.request("POST", "/Sessions/Playing", body: body)
            started = true
        }
        if stopping {
            let stop: [String: Any] = [
                "ItemId": itemID, "MediaSourceId": sourceID, "PlaySessionId": playSessionID,
                "PositionTicks": Self.ticks(lastPosition),
            ]
            _ = try await connection.request("POST", "/Sessions/Playing/Stopped", body: stop)
            stopped = true
        } else {
            _ = try await connection.request("POST", "/Sessions/Playing/Progress", body: body)
        }
    }
}

/// Jellyfin server versions read for choosing the HLS container, per server
/// address, for ten minutes.
actor JellyfinHLSVersions {
    static let shared = JellyfinHLSVersions()
    private var entries: [String: (version: String, expires: Date)] = [:]

    func version(for serverURL: String, now: Date = Date()) -> String? {
        guard let entry = entries[serverURL], entry.expires > now else { return nil }
        return entry.version
    }

    func remember(_ version: String, for serverURL: String, now: Date = Date()) {
        entries = entries.filter { $0.value.expires > now }
        entries[serverURL] = (version, now.addingTimeInterval(600))
    }
}
