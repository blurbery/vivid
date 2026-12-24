import Foundation

/// The version a start is for and the edition of each of the title's files,
/// so a downloaded copy of another edition never plays in its place.
struct WantedVersion: Codable, Sendable, Equatable {
    let fileId: Int
    private let editions: [Int: String]

    init(fileId: Int, versions: [FileVersion]) {
        self.fileId = fileId
        var editions: [Int: String] = [:]
        for edition in PlaybackEditions.editions(from: versions) {
            for version in edition.versions { editions[version.fileId] = edition.id }
        }
        self.editions = editions
    }

    var hasSeveralEditions: Bool { Set(editions.values).count > 1 }

    /// The file itself, or another file of the same edition. A downloaded
    /// file the server no longer lists goes by the edition saved with the
    /// download. Without one it counts only when the title has a single
    /// edition, as the server may have replaced the file.
    func allows(_ record: DownloadRecord) -> Bool {
        if record.mediaFileId == fileId { return true }
        guard let edition = editions[fileId] else { return false }
        if let known = editions[record.mediaFileId] ?? record.edition { return known == edition }
        return !hasSeveralEditions
    }
}

/// The version of a title last streamed on this device, kept with the
/// profile's downloads while the title is part-watched.
struct StreamedVersion: Codable, Sendable, Equatable {
    let version: WantedVersion
    /// When it was last known to be playing.
    let at: Date

    /// What the server said this soon after a viewing may not include it yet.
    private static let reportMargin: TimeInterval = 120

    func isOlder(than date: Date) -> Bool { date > at + Self.reportMargin }
}

/// What a title's details said about where the viewer is, and when they
/// were read.
struct ReadDetails {
    /// The version the server says a part-watched title was last played on.
    /// Emby and Jellyfin never say.
    let version: WantedVersion?
    let hasPosition: Bool
    let readAt: Date

    init(_ detail: WatchDetail, readAt: Date) {
        version = detail.userData?.resumeFileId.map { WantedVersion(fileId: $0, versions: detail.versions) }
        hasPosition = LeafItemUserData.resumePosition(
            detail.userData?.positionSeconds, duration: detail.userData?.durationSeconds) != nil
        self.readAt = readAt
    }
}

/// Lets a start from Home or a play link use the downloaded copy when the
/// server can't be reached. `scope` is the server and profile that asked, so
/// a start that fails after a switch never plays the next profile's copy.
struct DownloadStandIn: Equatable, Sendable {
    let scope: DownloadScope
    /// When the progress on the Home card was saved, if the server said.
    var cardSavedAt: Date? = nil

    /// The time on a Home card's progress, as the servers write it.
    static func date(_ text: String?) -> Date? {
        guard let text else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }
}

/// Which downloaded copy can play when the server can't be reached. The one
/// place this is decided: for a title page's Play and its error panel, for
/// Home and play links, and for a start the server never answered. The
/// closures are the app's own state; tests pass theirs.
struct DownloadedCopies: Sendable {
    /// What the app already knows. Reading it asks nothing of the server.
    var isServerReachable: @MainActor @Sendable () -> Bool
    /// Asks the server once more after a start it never answered, unless it
    /// is already known to be away.
    var isServerStillAway: @MainActor @Sendable () async -> Bool
    /// The server and profile in use at this moment.
    var activeScope: @MainActor @Sendable () -> DownloadScope?
    /// The server and profile whose downloads are in memory.
    var loadedScope: @MainActor @Sendable () -> DownloadScope?
    /// Reads the active profile's saved downloads from the device.
    var load: @MainActor @Sendable () async -> Void
    /// Who's watching is due, so nothing new may start.
    var isLocked: @MainActor @Sendable () -> Bool
    var records: @MainActor @Sendable () -> [DownloadRecord]
    var hasFiles: @MainActor @Sendable (DownloadRecord) -> Bool
    var savedProgress: @MainActor @Sendable (_ contentId: String) -> SavedProgress?
    /// The version a stream of the title would be of, as far as the app has
    /// read: the one a start chose before it failed, else the one a
    /// part-watched title was last played on.
    var lastWatchedVersion: @MainActor @Sendable (_ contentId: String) -> WantedVersion?
    /// Keeps the version a failed start chose, so the next one from Home
    /// doesn't play another edition's copy either.
    var rememberVersion: @MainActor @Sendable (_ contentId: String, WantedVersion) -> Void
    /// The version last streamed here, saved for the server and profile in use.
    var streamed: @MainActor @Sendable (_ contentId: String) -> StreamedVersion?
    /// Saves the version streaming for that server and profile, or with nil
    /// forgets it.
    var noteStreamed: @MainActor @Sendable (DownloadScope, _ contentId: String, StreamedVersion?) -> Void
    /// The title's details as last read from the server.
    var details: @MainActor @Sendable (_ contentId: String) -> ReadDetails?

    /// The playable copy of exactly this movie or episode, belonging to the
    /// server and profile in use, with its files still on the device. A
    /// series ID finds nothing, and neither does a copy of another edition
    /// than `wanted`. The file asked for comes first, then the newest.
    @MainActor
    func copy(of contentId: String, wanted: WantedVersion? = nil) -> DownloadRecord? {
        guard let scope = loadedScope(), scope == activeScope() else { return nil }
        let copies = records().filter { record in
            record.isPlayableOffline && record.leafMediaItemId == contentId
                && wanted?.allows(record) != false
        }
        let newestFirst = DownloadEngine.Shelf.newestFirst(copies)
        let ordered = newestFirst.filter { $0.mediaFileId == wanted?.fileId }
            + newestFirst.filter { $0.mediaFileId != wanted?.fileId }
        return ordered.first { hasFiles($0) }
    }

    /// The copy for a start that names no version, from Home or a play link.
    /// It has to match the version last streamed here, else the one a failed
    /// start chose. None while Who's watching is due.
    @MainActor
    func copyForStart(of contentId: String, chosen: WantedVersion? = nil, read: ReadDetails? = nil) -> DownloadRecord? {
        guard !isLocked() else { return nil }
        let wanted = streamedVersion(of: contentId, read: read ?? details(contentId))
            ?? chosen ?? lastWatchedVersion(contentId)
        return copy(of: contentId, wanted: wanted)
    }

    /// The version last streamed here, until something newer replaces it:
    /// details that name another file, or details or saved progress with
    /// nothing left to resume. A newer position alone doesn't say which
    /// edition it belongs to, so the version stays.
    @MainActor
    private func streamedVersion(of contentId: String, read: ReadDetails?) -> WantedVersion? {
        guard let last = streamed(contentId) else { return nil }
        if let read, last.isOlder(than: read.readAt), read.version != nil || !read.hasPosition { return nil }
        if let saved = savedProgress(contentId), last.isOlder(than: saved.updatedAt),
           LeafItemUserData.resumePosition(saved.position, duration: saved.duration) == nil { return nil }
        return last.version
    }

    /// The copy a title page's own Play uses, whichever edition is picked
    /// there: the first record of the title, passing over any whose files
    /// are gone.
    @MainActor
    func titlePageCopy(of contentId: String) -> DownloadRecord? {
        guard let scope = loadedScope(), scope == activeScope() else { return nil }
        let record = records().first { record in
            (record.contentId == contentId || record.episodeId == contentId)
                && (!record.isPlayableOffline || hasFiles(record))
        }
        return record?.isPlayableOffline == true ? record : nil
    }

    /// Where a copy started from a Home card resumes. Nil leaves it to the
    /// position saved with the download, which includes offline viewings the
    /// server hasn't heard of. The card's position counts only when nothing
    /// is saved or its progress is newer.
    @MainActor
    func resumePosition(of contentId: String, card: Double?, cardSavedAt: Date?) -> Double? {
        guard let card, card.isFinite, card > 0 else { return nil }
        guard let saved = savedProgress(contentId) else { return card }
        guard let cardSavedAt, cardSavedAt > saved.updatedAt else { return nil }
        return card
    }

    static let live = DownloadedCopies(
        isServerReachable: { ConnectionMonitor.shared.isServerReachable },
        isServerStillAway: { await ConnectionMonitor.shared.isServerStillAway() },
        activeScope: { DownloadScope.activeNow() },
        loadedScope: { DownloadManager.shared.loadedScope },
        load: { await DownloadManager.shared.activateScopeIfNeeded() },
        isLocked: {
            let awayTimeRanOut = ProfileLaunchPreferences.shared.requiresSelectionAfterBackground()
            #if os(iOS)
            return awayTimeRanOut || OpenPlayer.shared.linksWait
            #else
            return awayTimeRanOut
            #endif
        },
        records: { Array(DownloadManager.shared.file.records.values) },
        hasFiles: { DownloadManager.shared.hasPlayableFiles($0) },
        savedProgress: { DownloadManager.shared.savedProgress(for: $0) },
        lastWatchedVersion: { contentId in
            // The copy itself was watched last, and the server doesn't know yet.
            if DownloadManager.shared.file.progressQueue.contains(where: { $0.mediaItemId == contentId }) { return nil }
            let cache = ResponseCache.shared
            if let started = cache.get(CacheKey.itemStartedVersion(contentId), as: WantedVersion.self) { return started }
            if let detail = cache.get(CacheKey.itemWatchDetail(contentId), as: WatchDetail.self),
               let fileId = detail.userData?.resumeFileId {
                return WantedVersion(fileId: fileId, versions: detail.versions)
            }
            if let detail = cache.get(CacheKey.itemDetail(contentId), as: ItemDetail.self),
               let fileId = detail.userData?.resumeFileId {
                return WantedVersion(fileId: fileId, versions: detail.versions ?? [])
            }
            return nil
        },
        rememberVersion: { ResponseCache.shared.set($1, for: CacheKey.itemStartedVersion($0)) },
        streamed: { DownloadManager.shared.file.streamedVersions?[$0] },
        noteStreamed: { scope, contentId, version in
            // Unit tests play in a signed-in app, whose saved state isn't theirs.
            guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
            DownloadManager.shared.noteStreamed(version, contentId: contentId, in: scope)
        },
        details: { contentId in
            let (cache, key) = (ResponseCache.shared, CacheKey.itemWatchDetail(contentId))
            guard let detail = cache.get(key, as: WatchDetail.self), let readAt = cache.storedAt(key) else { return nil }
            return ReadDetails(detail, readAt: readAt)
        }
    )
}

#if os(iOS)
extension AppRouter {
    /// Plays a title the viewer started from Home or a play link. It streams,
    /// unless the server is known to be away and this profile has a playable
    /// copy of the same title on the device. Nothing is asked of the server
    /// first: when the app still believes a server that has gone, the player
    /// moves to the copy once the start gets no answer.
    @MainActor
    func presentPlayerOrDownload(
        contentId: String,
        cardPosition: Double? = nil,
        cardSavedAt: Date? = nil,
        prefersLastUsedVersion: Bool = false,
        posterURL: String? = nil,
        backdropURL: String? = nil,
        viewerStart: ViewerStartStamp?,
        copies: DownloadedCopies = .live,
        hasLoadedCopies: Bool = false
    ) {
        let scope = copies.activeScope()
        let start = UUID()
        let root = appRouter ?? self
        root.newestDownloadStart = start
        if let scope, !copies.isServerReachable() {
            if copies.loadedScope() != scope, !hasLoadedCopies {
                // Just opened or switched, with this profile's downloads still
                // being read from the device. A newer start, a switch, a lock
                // or another player meanwhile ends this one.
                let playerBefore = presentedPlayer?.id
                Task {
                    await copies.load()
                    guard root.newestDownloadStart == start, root.authState == .authenticated,
                          copies.activeScope() == scope, !copies.isLocked(),
                          presentedPlayer?.id == playerBefore else { return }
                    presentPlayerOrDownload(
                        contentId: contentId, cardPosition: cardPosition, cardSavedAt: cardSavedAt,
                        prefersLastUsedVersion: prefersLastUsedVersion, posterURL: posterURL, backdropURL: backdropURL,
                        viewerStart: viewerStart, copies: copies, hasLoadedCopies: true
                    )
                }
                return
            }
            if let copy = copies.copyForStart(of: contentId) {
                presentOfflinePlayer(
                    downloadId: copy.id,
                    contentId: contentId,
                    resumePosition: copies.resumePosition(of: contentId, card: cardPosition, cardSavedAt: cardSavedAt),
                    viewerStart: viewerStart
                )
                return
            }
        }
        presentPlayer(
            contentId: contentId,
            cardPosition: cardPosition,
            prefersLastUsedVersion: prefersLastUsedVersion,
            posterURL: posterURL,
            backdropURL: backdropURL,
            viewerStart: viewerStart,
            downloadStandIn: scope.map { DownloadStandIn(scope: $0, cardSavedAt: cardSavedAt) }
        )
    }
}
#endif

extension PlayerViewModel {
    /// The copy that takes over a start from Home or a play link the server
    /// never answered. The app can still believe a server that has just gone,
    /// or not know yet, as when a widget opens it. Nil for any reply from the
    /// server, a refusal included, once the title has played, while Who's
    /// watching is due and after the server or profile that asked was left.
    func downloadedCopy(for request: LoadRequest, after error: Error) async -> DownloadRecord? {
        guard let standIn = request.downloadStandIn, request.offlineDownloadId == nil, !hasStartedPlayback,
              ErrorState(error).gotNoReply else { return nil }
        // The version this start chose, when only the stream then failed.
        var chosen: WantedVersion?
        var read: ReadDetails?
        if let resolved = await sessionBridge.lastResolvedVersion, resolved.detail.contentId == request.contentId {
            chosen = WantedVersion(fileId: resolved.fileId, versions: resolved.detail.versions)
            read = ReadDetails(resolved.detail, readAt: Date())
        }
        guard downloadedCopies.activeScope() == standIn.scope else { return nil }
        if let chosen { downloadedCopies.rememberVersion(request.contentId, chosen) }
        if downloadedCopies.loadedScope() != standIn.scope { await downloadedCopies.load() }
        func candidate() -> DownloadRecord? {
            guard !isDisposed, downloadedCopies.activeScope() == standIn.scope else { return nil }
            return downloadedCopies.copyForStart(of: request.contentId, chosen: chosen, read: read)
        }
        // Without a copy the failure shows at once. The server is asked only
        // when the answer matters.
        guard candidate() != nil else { return nil }
        guard await downloadedCopies.isServerStillAway() else { return nil }
        // Everything can have changed meanwhile, the files included.
        return candidate()
    }

    /// Saves which version is streaming, for a later start while the server is
    /// away. Called at its first picture and again as it's left, so the last
    /// version switched to counts. A title left at its end is forgotten.
    func noteStreamedVersion() {
        guard let scope = streamScope, let detail = currentWatchDetail, let version = currentSelectedVersion else { return }
        let isFinished = completedPlaybackContentId == detail.contentId && (hasReachedEndOfFile
            || PlaybackCompletionPolicy.isComplete(
                position: completionProgressPositionForCurrentItem(), duration: duration,
                credits: PlaybackCompletionPolicy.usableCredits([version.credits, creditsRange], duration: duration),
                endedNaturally: false))
        downloadedCopies.noteStreamed(scope, detail.contentId, isFinished ? nil : StreamedVersion(
            version: WantedVersion(fileId: version.fileId, versions: detail.versions), at: Date()))
    }

    /// Plays `copy` in place of the start that failed, as if it had been
    /// asked for: same title, same `startOrigin`, and Retry stays on the copy.
    func playDownloadedCopy(_ copy: DownloadRecord, insteadOf request: LoadRequest, startOrigin: PlaybackStartOrigin) {
        Self.logger.info("The server didn't answer; playing the downloaded copy")
        attachPlaybackQueue(to: request.contentId, offline: true)
        beginFreshLoad(
            request: LoadRequest(
                contentId: request.contentId, preferredFileId: nil, preferredAudioTrackIndex: nil,
                preferredSubtitleTrackIndex: nil, preferredSidecarSubtitleTrackId: nil,
                startFromBeginning: request.startFromBeginning, offlineDownloadId: copy.id
            ),
            progressPosition: nil,
            resumePositionOverride: downloadedCopies.resumePosition(
                of: request.contentId, card: request.cardPosition, cardSavedAt: request.downloadStandIn?.cardSavedAt
            ),
            startOrigin: startOrigin
        )
    }
}
