import Foundation

/// Keeping a Silo playback on its cut (edition). Silo answers a start or a
/// replan with the file it will play, which can be another version of the
/// title. Another cut is another film to resume in, so it's never taken for
/// the one asked for.
extension PlaybackSessionBridge {
    /// Silo answered with a file of another cut. The session it allocated is
    /// already retired.
    struct OtherEditionSelected: Error {
        let version: FileVersion
    }

    /// Whether `next` is of another cut than `asked`. Never for a title with
    /// one cut, or when either file isn't listed.
    static func leavesEdition(of asked: Int, for next: Int, in versions: [FileVersion]) -> Bool {
        let editions = PlaybackEditions.editions(from: versions)
        guard editions.count > 1 else { return false }
        func id(_ file: Int) -> String? { editions.first { $0.versions.contains { $0.fileId == file } }?.id }
        guard let from = id(asked), let to = id(next) else { return false }
        return from != to
    }

    /// Whether a replan's answer, playable or not, has put the live session
    /// on another cut's file, or on one that isn't listed. Silo would save
    /// this cut's position against it. Never for a title with one cut.
    static func movesLiveSession(_ live: String, from playing: Int, in versions: [FileVersion],
                                 by response: PlaybackV3DecisionResponse) -> Bool {
        guard let plan = response.playbackPlan, (plan.sessionId ?? response.sessionId ?? live) == live,
              PlaybackEditions.editions(from: versions).count > 1 else { return false }
        return leavesEdition(of: playing, for: plan.effectiveMediaFileId, in: versions)
            || !versions.contains { $0.fileId == plan.effectiveMediaFileId }
    }

    /// The starts to try once Silo has answered `plan` with another cut's
    /// file: the other files of the cut asked for, then that file by name,
    /// from its own place, so a server left with only the other cut still
    /// plays it. None for a start that has to have its exact file.
    static func startsKeepingEdition(
        after plan: SiloStartPlan, answeredWith other: FileVersion, for request: StartRequest,
        settingsLanguage: String
    ) -> [SiloStartPlan] {
        guard request.handoff == nil, request.movieLimit == nil else { return [] }
        let editions = editions(of: plan.detail, for: request)
        func start(_ version: FileVersion, at position: Double?) -> SiloStartPlan {
            // Track numbers belong to the file they were read from.
            SiloStartPlan(
                detail: plan.detail, version: version, profileId: plan.profileId, quality: plan.quality,
                bitrateKbps: plan.bitrateKbps, startPosition: position,
                audioOrdinal: startingAudioOrdinal(
                    for: request, version: version, seriesId: plan.detail.seriesId,
                    settingsLanguage: settingsLanguage, indexesApply: false
                ),
                subtitleIndex: nil, subtitleCombinedIndex: nil
            )
        }
        var starts: [SiloStartPlan] = []
        var left = editions.files(in: editions.edition(of: plan.version.fileId)).filter { $0.fileId != plan.version.fileId }
        while !left.isEmpty {
            let next = selectVersion(from: left, lastFileId: nil, preferredQuality: plan.quality)
            starts.append(start(next, at: plan.startPosition))
            left.removeAll { $0.fileId == next.fileId }
        }
        let position: Double?
        if request.allowNearEndResume || request.isShuffled {
            // A reload's position is where the cut asked for had got to, and
            // Shuffle plays every episode from its beginning.
            position = 0
        } else if let holder = editions.positionEdition {
            // Asked before `startFromBeginning`, which a page also sends for a
            // cut that isn't the one with the saved place.
            position = holder == editions.edition(of: other.fileId) ? plan.detail.userData?.positionSeconds : 0
        } else if request.startFromBeginning {
            position = 0
        } else {
            position = plan.startPosition
        }
        return starts + [start(other, at: position)]
    }

    /// Whether `version` is of another cut than `plan` asked for, which
    /// `startsKeepingEdition` starts from its own place and not the plan's.
    static func startsAtAnotherPlace(than plan: SiloStartPlan, on version: FileVersion, for request: StartRequest) -> Bool {
        leavesEdition(of: plan.version.fileId, for: version.fileId, in: plan.detail.versions)
            && editions(of: plan.detail, for: request).positionEdition != nil
    }

    /// Another title is starting, or the same one afresh, so the last one's
    /// watched mark is done with.
    func beginViewing(_ request: StartRequest) {
        leavesNoTrace = request.leavesNoTrace
        guard leavesNoTrace else { return }
        if startsNewViewing || !progressCompletions.contentIds.isSubset(of: [request.contentId]) {
            progressCompletions = ProgressCompletions()
        }
        startsNewViewing = false
    }

    func startNewViewing() { startsNewViewing = true }

    static func currentOwner() async -> (server: String, profile: String?)? {
        await TokenStore.shared.captureOrdinaryRequestAuth().map { ($0.account.serverId, $0.profileId) }
    }

    /// Starts `plan`, on the cut it names as long as the server can play it.
    func startSilo(_ plan: SiloStartPlan, for request: StartRequest) async throws -> PreparedPlayback {
        beginViewing(request)
        siloOwner = await Self.currentOwner()
        return try await Self.startKeepingEdition(plan, for: request) { [self] plan in
            try await startProtocolV3(
                watchDetail: plan.detail,
                selectedVersion: plan.version,
                profileId: plan.profileId,
                qualityPreference: plan.quality,
                bandwidthCapKbps: plan.bitrateKbps,
                startPosition: plan.startPosition,
                audioTrackIndex: plan.audioOrdinal,
                subtitleTrackIndex: plan.subtitleIndex,
                subtitleCombinedIndex: plan.subtitleCombinedIndex,
                movieLimit: request.movieLimit
            )
        }
    }

    /// `startSilo`'s order, apart from the server for its tests.
    static func startKeepingEdition(
        _ plan: SiloStartPlan, for request: StartRequest,
        start: @Sendable (SiloStartPlan) async throws -> PreparedPlayback
    ) async throws -> PreparedPlayback {
        do {
            return try await start(plan)
        } catch let answer as OtherEditionSelected {
            let settings = await SavedStartSettings.current()
            var last: Error?
            for next in startsKeepingEdition(after: plan, answeredWith: answer.version, for: request,
                                             settingsLanguage: settings.audioLanguage) {
                try Task.checkCancellation()
                do {
                    return try await start(next)
                } catch is OtherEditionSelected {
                    continue
                } catch let failure as PlaybackV3TerminalFailure {
                    last = failure
                }
            }
            throw last ?? unrecoverable(
                "effective_file_unavailable", "The server selected a different edition of this title."
            )
        }
    }
}
