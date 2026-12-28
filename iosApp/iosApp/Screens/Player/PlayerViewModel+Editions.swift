import Foundation

/// Which cut (edition) is playing, and whose place the server's one position
/// is. A title has a single position on every server, so another cut leaves
/// it alone until it has really been watched.
extension PlayerViewModel {
    /// How long a cut is watched before its position may replace another's,
    /// or it a film's pick: the same 30 seconds a position needs before
    /// Resume is offered.
    static let watchedCutSeconds: Double = 30

    /// The share of a title no server saves a position in by default. Emby
    /// and Jellyfin clear the one they have when told of one there, and Silo
    /// keeps it, so another cut says nothing before this either.
    static let unsavedShare: Double = 0.05

    /// Notes the cut that has just been prepared, and holds its position back
    /// while the saved one belongs to another cut. A reload of something that
    /// has already played changes neither: it's the same viewing. Unless
    /// another cut opened in its place, which starts one.
    func followEdition(of prepared: PreparedPlayback, request: LoadRequest) {
        // Live keeps no place, so it has none to hold back or remember.
        guard !leavesNoTrace else { return }
        let detail = prepared.watchDetail
        var edition: String?
        var kept: EditionState.Place?
        if let copy = request.offlineDownloadId.flatMap({ DownloadManager.shared.record(withId: $0) }) {
            edition = copy.knownEdition
            kept = placeOfAnotherCut(than: edition, contentId: detail.contentId,
                                     saved: DownloadManager.shared.savedProgress(for: copy.leafMediaItemId)?.position,
                                     holder: request.resumeEdition)
        } else if request.cinemaIntro == nil {
            let state = editionMemory.choices(for: seriesProfileID).state(
                contentId: detail.contentId, seriesId: detail.type == "episode" ? detail.seriesId : nil,
                versions: detail.versions, userData: detail.userData
            )
            edition = state.edition(of: prepared.selectedVersion.fileId)
            if !state.holdsPosition(prepared.selectedVersion.fileId), let holder = state.positionEdition,
               let position = detail.userData?.positionSeconds,
               !hasUnsentPlace(in: edition, contentId: detail.contentId) {
                kept = .init(edition: holder, position: position)
            }
        }
        if let asked = request.edition, let edition, asked != edition { hasStartedPlayback = false }
        if !hasStartedPlayback {
            cutWatched = 0
            holdsOtherCutPlace = kept != nil
            heldCutHasPlayed = false
            // Silo names the last file started, even one closed straight away.
            // This keeps the place with the cut it was made on.
            if let kept, let editionOwner {
                editionMemory.keep(kept, contentId: detail.contentId, owner: editionOwner)
            }
        }
        editionPlay = editionOwner.flatMap { owner in
            edition.map {
                EditionMemory.Play(owner: owner, contentId: detail.contentId, edition: $0,
                                   isEpisode: detail.type == "episode", isWatched: cutWatched >= Self.watchedCutSeconds)
            }
        }
    }

    private func rememberedTitle(_ contentId: String) -> EditionState.Remembered? {
        editionMemory.choices(for: seriesProfileID).titles[contentId]
    }

    /// Whether a download of this cut was watched since the server's position,
    /// which has yet to hear of it.
    private func hasUnsentPlace(in edition: String?, contentId: String) -> Bool {
        guard let edition, downloadedCopies.hasUnsentPosition(contentId),
              let saved = downloadedCopies.savedProgress(contentId) else { return false }
        return rememberedTitle(contentId)?.place(at: saved.position)?.edition == edition
    }

    /// The place another cut than `edition` may still have in the title: the
    /// one `saved` was made on, else the last of any other. Nil when `saved`
    /// is this cut's own, or nothing is known. `holder` is the cut the page
    /// knew the server's position to be of, which leaves none to protect when
    /// it's this one.
    func placeOfAnotherCut(than edition: String?, contentId: String, saved: Double?,
                           holder: String? = nil) -> EditionState.Place? {
        guard let edition, edition != holder, let title = rememberedTitle(contentId) else { return nil }
        if let saved, let place = title.place(at: saved) { return place.edition == edition ? nil : place }
        return title.places.last { $0.edition != edition }
    }

    /// Whether a downloaded copy starts at its beginning because the position
    /// it would resume from was made on another cut. `edition` is the cut the
    /// page knew it to be of, with the server naming it. The position alone
    /// can look like another cut's from close by. It counts only while the
    /// copy is still of that cut.
    func copyStartsOver(_ copy: DownloadRecord?, from position: Double?, madeOn edition: String? = nil) -> Bool {
        guard let copy, let position else { return false }
        if let edition, copy.knownEdition == edition { return false }
        return copy.startsOver(from: position, choices: editionMemory.choices(for: seriesProfileID))
    }

    /// Whether `position` may be reported as far as another cut's place goes:
    /// this one has been watched for long enough, and the server would save
    /// the position rather than clear the one it has. Asked of each position
    /// sent, since a seek can take a later one back near the start.
    func mayReplaceSavedPlace(at position: Double) -> Bool {
        !holdsOtherCutPlace
            || (cutWatched >= Self.watchedCutSeconds && position >= Self.unsavedShare * longestDuration)
    }

    /// Counts what's been watched of the cut playing. A jump along the
    /// timeline isn't watching.
    func countCutPlay(until time: Double) {
        guard editionPlay != nil || holdsOtherCutPlace else { return }
        if cutWatched < Self.watchedCutSeconds {
            let step = time - currentTime
            guard step > 0, step < 5 else { return }
            cutWatched += step
            guard cutWatched >= Self.watchedCutSeconds else { return }
            editionPlay?.isWatched = true
        }
        guard holdsOtherCutPlace, !heldCutHasPlayed, mayReplaceSavedPlace(at: time) else { return }
        heldCutHasPlayed = true
        guard offlinePlaybackContext == nil, let detail = currentWatchDetail, let version = currentSelectedVersion else { return }
        downloadedCopies.rememberVersion(
            detail.contentId, WantedVersion(fileId: version.fileId, versions: detail.versions), true
        )
    }

    /// A server measures against the title's length, which can be another
    /// cut's.
    var longestDuration: Double {
        [duration, currentSelectedVersion?.duration, currentWatchDetail?.userData?.durationSeconds, closingDuration]
            .compactMap { $0 }.filter(\.isFinite).max() ?? 0
    }
}

extension DownloadRecord {
    /// The cut this copy is of: the server's, when a cached detail still
    /// lists its file, else the one saved with the download. Nil for a title
    /// known to have only one.
    @MainActor
    var knownEdition: String? {
        let cache = ResponseCache.shared
        let versions = cache.get(CacheKey.itemWatchDetail(leafMediaItemId), as: WatchDetail.self)?.versions
            ?? cache.get(CacheKey.itemDetail(leafMediaItemId), as: ItemDetail.self)?.versions ?? []
        guard PlaybackEditions.editions(from: versions).count != 1 else { return nil }
        return PlaybackEditions.edition(owning: mediaFileId, in: versions)?.id ?? edition
    }

    /// Whether this copy starts at its beginning because `position` was made
    /// on another cut. The player and the Downloads pages both go by it.
    @MainActor
    func startsOver(from position: Double, choices: EditionMemory.Choices) -> Bool {
        guard let edition = knownEdition,
              let place = choices.titles[leafMediaItemId]?.place(at: position) else { return false }
        return place.edition != edition
    }

    /// `saved`, for a page to offer Resume from. Nil when it's another cut's.
    @MainActor
    func ownProgress(_ saved: SavedProgress?, memory: EditionMemory = .shared) -> SavedProgress? {
        saved.flatMap { startsOver(from: $0.position, choices: memory.activeChoices) ? nil : $0 }
    }
}
