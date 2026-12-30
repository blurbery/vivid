import Foundation

/// The version a start is for, with the title's versions, so a downloaded
/// copy of another edition never plays in its place.
struct WantedVersion {
    let fileId: Int
    let versions: [FileVersion]

    /// The file itself, or another file of the same edition. A downloaded
    /// file the server no longer lists goes by the edition saved with the
    /// download. Without one it counts only when the title has a single
    /// edition, as the server may have replaced the file.
    func allows(_ record: DownloadRecord) -> Bool {
        if record.mediaFileId == fileId { return true }
        guard let edition = PlaybackEditions.edition(owning: fileId, in: versions) else { return false }
        if versions.contains(where: { $0.fileId == record.mediaFileId }) {
            return edition.versions.contains { $0.fileId == record.mediaFileId }
        }
        if let saved = record.edition { return saved == edition.id }
        return PlaybackEditions.editions(from: versions).count == 1
    }

    /// Whether a title page's Play may use a copy. Any copy will do for a
    /// title with one cut. With more, only one of the cut picked there; a
    /// copy whose cut can't be told waits until the server is away.
    func permitsOnPage(_ record: DownloadRecord, isServerReachable: Bool) -> Bool {
        guard PlaybackEditions.editions(from: versions).count > 1 else { return true }
        if record.edition == nil, !versions.contains(where: { $0.fileId == record.mediaFileId }) { return !isServerReachable }
        return allows(record)
    }
}

extension EditionState {
    /// The version to carry on with: the one last played, unless the saved
    /// position is known to be another cut's.
    var resumeVersion: WantedVersion? {
        let holder = positionEdition.flatMap { files(in: $0).first?.fileId }
        guard let holder, edition(of: resumeFileId) != positionEdition else {
            return resumeFileId.map { WantedVersion(fileId: $0, versions: versions) }
        }
        return WantedVersion(fileId: holder, versions: versions)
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
    /// read: the one last streamed in this session, or that a failed start
    /// chose, else the one a part-watched title was last played on.
    var lastWatchedVersion: @MainActor @Sendable (_ contentId: String) -> WantedVersion?
    /// Keeps a version for the rest of the session, so a later start from
    /// Home doesn't play another edition's copy. Without `replacing` it gives
    /// way to one already kept.
    var rememberVersion: @MainActor @Sendable (_ contentId: String, WantedVersion, _ replacing: Bool) -> Void
    /// The copy was watched since, and the server doesn't know yet.
    var hasUnsentViewing: @MainActor @Sendable (_ contentId: String) -> Bool
    /// The server hasn't taken the position of that viewing. False once it
    /// has, even while the viewing's watched mark still waits.
    var hasUnsentPosition: @MainActor @Sendable (_ contentId: String) -> Bool = { _ in false }

    /// The playable copy of exactly this movie or episode, belonging to the
    /// server and profile in use, with its files still on the device. A
    /// series ID finds nothing, and neither does a copy of another edition
    /// than `wanted`. The file asked for comes first, then the newest.
    @MainActor
    func copy(of contentId: String, wanted: WantedVersion? = nil) -> DownloadRecord? {
        // Read before the guard, so a page asking while the downloads are
        // still loading is asked to draw again once they have.
        let records = records()
        guard let scope = loadedScope(), scope == activeScope() else { return nil }
        let copies = records.filter { record in
            record.isPlayableOffline && record.leafMediaItemId == contentId
                && wanted?.allows(record) != false
        }
        let newestFirst = DownloadEngine.Shelf.newestFirst(copies)
        let ordered = newestFirst.filter { $0.mediaFileId == wanted?.fileId }
            + newestFirst.filter { $0.mediaFileId != wanted?.fileId }
        return ordered.first { hasFiles($0) }
    }

    /// The copy for a start that names no version, from Home or a play link.
    /// None while Who's watching is due.
    @MainActor
    func copyForStart(of contentId: String) -> DownloadRecord? {
        isLocked() ? nil : copy(of: contentId, wanted: hasUnsentViewing(contentId) ? nil : lastWatchedVersion(contentId))
    }

    /// The copy a title page's own Play uses: the title's first record that
    /// can play, of the edition picked there. One that is failed, waiting or
    /// downloading again, or whose files are gone, never hides another copy.
    @MainActor
    func titlePageCopy(of contentId: String, wanted: WantedVersion? = nil) -> DownloadRecord? {
        guard let scope = loadedScope(), scope == activeScope() else { return nil }
        let isReachable = isServerReachable()
        return records().first { record in
            (record.contentId == contentId || record.episodeId == contentId)
                && wanted?.permitsOnPage(record, isServerReachable: isReachable) != false
                && record.isPlayableOffline && hasFiles(record)
        }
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

    /// Where a title page's own Play starts the copy: the position itself,
    /// so a sync while the page asks its question can't change it. Nil, with
    /// no position on the page, leaves it to the one saved with the download.
    /// The page's position counts
    /// unless a viewing whose position the server lacks got as far. Unlike a
    /// Home card's it has no date, so the further one is taken as the newer. A
    /// viewing from before this copy was asked for or replaced was of an
    /// earlier one, perhaps of another edition, and one in the last seconds
    /// of this copy, or past its end, would start the title over.
    @MainActor
    func titlePageResumePosition(of copy: DownloadRecord, page: Double?) -> Double? {
        let contentId = copy.leafMediaItemId
        guard let page, hasUnsentPosition(contentId), let saved = savedProgress(contentId),
              saved.updatedAt >= copy.replacedAt ?? copy.registeredAt,
              // The player goes by the copy's own length, and the viewing can
              // have been of a longer cut. Until that length has been read
              // the page's position stands.
              let length = copy.duration,
              let resumable = LeafItemUserData.resumePosition(saved.position, duration: length > 0 ? length : saved.duration),
              resumable >= page else { return page }
        return resumable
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
            let cache = ResponseCache.shared
            if let started = cache.get(CacheKey.itemStartedVersion(contentId), as: WantedVersion.self) { return started }
            if let detail = cache.get(CacheKey.itemWatchDetail(contentId), as: WatchDetail.self),
               let version = EditionMemory.shared.state(of: detail).resumeVersion {
                return version
            }
            return cache.get(CacheKey.itemDetail(contentId), as: ItemDetail.self)
                .flatMap { EditionMemory.shared.state(of: $0).resumeVersion }
        },
        rememberVersion: { contentId, version, replacing in
            let (cache, key) = (ResponseCache.shared, CacheKey.itemStartedVersion(contentId))
            if replacing || cache.get(key, as: WantedVersion.self) == nil { cache.set(version, for: key) }
        },
        hasUnsentViewing: { contentId in
            DownloadManager.shared.file.progressQueue.contains { $0.mediaItemId == contentId }
        },
        hasUnsentPosition: { DownloadManager.shared.file.hasUnsentPosition(for: $0) }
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
        let resolved = await sessionBridge.lastResolvedVersion
        guard downloadedCopies.activeScope() == standIn.scope else { return nil }
        // The version this start chose, when only the stream then failed.
        // Unless the server named the file last played, that's only the best
        // fit for the quality setting, which the version last streamed beats.
        if let resolved, resolved.detail.contentId == request.contentId {
            downloadedCopies.rememberVersion(
                request.contentId, WantedVersion(fileId: resolved.fileId, versions: resolved.detail.versions),
                resolved.detail.userData?.resumeFileId != nil
            )
        }
        if downloadedCopies.loadedScope() != standIn.scope { await downloadedCopies.load() }
        func candidate() -> DownloadRecord? {
            guard !isDisposed, downloadedCopies.activeScope() == standIn.scope else { return nil }
            return downloadedCopies.copyForStart(of: request.contentId)
        }
        // Without a copy the failure shows at once. The server is asked only
        // when the answer matters.
        guard candidate() != nil else { return nil }
        guard await downloadedCopies.isServerStillAway() else { return nil }
        // Everything can have changed meanwhile, the files included.
        return candidate()
    }

    /// Keeps the version a stream was prepared with, for a later start while
    /// the server is away. A quality change that moves to another file
    /// prepares or replans again, so it counts too. A cut barely started
    /// while another holds the title's position doesn't, until it has played.
    func rememberStreamedVersion(_ prepared: PreparedPlayback) {
        guard !holdsOtherCutPlace || heldCutHasPlayed else { return }
        downloadedCopies.rememberVersion(
            prepared.watchDetail.contentId,
            WantedVersion(fileId: prepared.selectedVersion.fileId, versions: prepared.watchDetail.versions), true
        )
    }

    /// Plays `copy` in place of the start that failed, as if it had been
    /// asked for: same title, same `startOrigin`, and Retry stays on the copy.
    func playDownloadedCopy(_ copy: DownloadRecord, insteadOf request: LoadRequest, stepsBack: Bool,
                            startOrigin: PlaybackStartOrigin) {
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
            stepsBack: stepsBack,
            startOrigin: startOrigin
        )
    }
}
