import Foundation

/// Which cut (edition) of a title a page or a start is on, and which cut the
/// saved position was made on. Worked out from the title's files, the
/// server's progress and what this device remembers, and used by title pages
/// and the player alike.
///
/// A title with one cut has no `editions` here and nothing below changes it:
/// every file stays on offer and the position belongs to all of them.
struct EditionState: Equatable, Sendable {
    /// A position reported for a cut. The server gives one position for the
    /// whole title (from Jellyfin 12, its adapter picks the version's) and
    /// may not take a report (Silo passes over one near the start), so this
    /// only says whose the server's position is when that's the position it
    /// has.
    struct Place: Codable, Equatable, Sendable {
        var edition: String
        var position: Double
        /// Whether it was watched for long enough, since the viewer's last
        /// pick, for the title to open on it once the server has it.
        var isWatched = false
    }

    /// What this device keeps about one title.
    struct Remembered: Codable, Equatable, Sendable {
        /// The cut the viewer picked.
        var chosen: String?
        /// The cut the server named as last played when they picked it. If
        /// it names another one since, and the title was watched elsewhere,
        /// that counts instead.
        var playedWhenChosen: String?
        /// The last place of each cut, the latest reported at the end.
        var places: [Place]

        init(chosen: String? = nil, playedWhenChosen: String? = nil, place: Place? = nil) {
            self.chosen = chosen
            self.playedWhenChosen = playedWhenChosen
            places = place.map { [$0] } ?? []
        }

        /// The cut whose place `position` is: the nearest, then the latest.
        ///
        /// `named` is the cut the server says was played last. It can have
        /// only been started, which leaves the position exactly where it was,
        /// so another cut's place has to be that very position. One that's
        /// merely close was reached by the named cut, on another device say.
        func place(at position: Double, named: String? = nil) -> Place? {
            var best: Place?
            for place in places where EditionState.matches(place, position) {
                if let named, place.edition != named, abs(place.position - position) >= 1 { continue }
                if let best, abs(best.position - position) < abs(place.position - position) { continue }
                best = place
            }
            return best
        }
    }

    let versions: [FileVersion]
    /// In server order, and empty unless there's more than one.
    let editions: [PlaybackEditions.Edition]
    /// The cut the server says was played last, if it says so.
    let lastPlayed: String?
    /// The cut the saved position belongs to, when that's known.
    let positionEdition: String?
    /// The cut to open on. Nil offers every file, as a title with one cut
    /// does. A part-watched title whose cut isn't known does too, so it
    /// opens on the file it always has rather than on a guess.
    var opening: String?
    let resumeFileId: Int?

    init(versions: [FileVersion], userData: LeafItemUserData?, remembered: Remembered? = nil,
         seriesChoice: String? = nil) {
        self.versions = versions
        resumeFileId = userData?.resumeFileId
        let all = PlaybackEditions.editions(from: versions)
        guard all.count > 1 else {
            editions = []
            lastPlayed = nil
            positionEdition = nil
            opening = nil
            return
        }
        editions = all
        // A cut whose files have gone counts for nothing.
        func current(_ id: String?) -> String? { all.contains { $0.id == id } ? id : nil }

        // The key outlives the file it was played from.
        let played = PlaybackEditions.edition(owning: userData?.lastFileId, in: versions)?.id
            ?? current(userData?.lastEditionKey.map(PlaybackEditions.edition(forKey:)))
        lastPlayed = played
        let position = LeafItemUserData.resumePosition(userData?.positionSeconds, duration: userData?.durationSeconds)
        // Kept until a reading shows it was replaced: a report the server
        // passed over leaves the position with the cut it was made on.
        let kept = position.flatMap { remembered?.place(at: $0, named: played) }
        let holder = position == nil ? nil : current(kept?.edition) ?? played
        positionEdition = holder

        var chosen = remembered?.chosen
        // Silo names a file as soon as it starts. One closed again leaves the
        // title where it was, or with no place, and doesn't replace a pick.
        let isWatchedSince = position == nil ? userData?.played == true : kept == nil
        if let played, played != chosen, played != remembered?.playedWhenChosen, isWatchedSince { chosen = nil }
        if chosen != nil, let kept, kept.isWatched { chosen = kept.edition }
        if let choice = current(seriesChoice) ?? current(chosen) {
            opening = choice
        } else if position != nil {
            opening = holder ?? current(remembered?.places.last?.edition)
        } else {
            // Nor does it choose the cut of a title nobody has watched.
            opening = (userData?.played == true ? played : nil) ?? PlaybackEditions.defaultEdition(all)?.id
        }
    }

    /// Reports are ten seconds apart, and the last one may not have landed.
    private static let placeTolerance: Double = 30

    /// Whether `position` is the one `place` was kept for.
    static func matches(_ place: Place, _ position: Double) -> Bool {
        abs(place.position - position) <= placeTolerance
    }

    /// The cut a file belongs to. Nil for a title with one cut.
    func edition(of fileId: Int?) -> String? {
        guard let fileId else { return nil }
        return editions.first { $0.versions.contains { $0.fileId == fileId } }?.id
    }

    /// One cut's files, or all of them when there's no such cut.
    func files(in edition: String?) -> [FileVersion] {
        editions.first { $0.id == edition }?.versions ?? versions
    }

    /// A file of a cut, to name the cut by. Nil once it isn't listed.
    func file(of edition: String) -> Int? {
        editions.first { $0.id == edition }?.versions.first?.fileId
    }

    /// The file a page shows: the one picked, else the best fit inside the
    /// cut it opens on. Quality never chooses the cut.
    func version(picked: Int?, preferredQualityId: String?) -> FileVersion? {
        let isPicked = versions.contains { $0.fileId == picked }
        return DetailVersionSelection.displayVersion(
            versions: isPicked ? versions : files(in: opening),
            selectedFileId: picked, lastFileId: resumeFileId, preferredQualityId: preferredQualityId
        )
    }

    /// Whether the saved position counts for a file. It does unless it's
    /// known to have been made on another cut.
    func holdsPosition(_ fileId: Int?) -> Bool {
        guard let positionEdition, let edition = edition(of: fileId) else { return true }
        return edition == positionEdition
    }
}

extension PlaybackEditions {
    /// The ID of the edition a server's own key names. An empty key is the
    /// unnamed edition's.
    static func edition(forKey key: String) -> String {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return key.isEmpty ? "standard" : key
    }

    /// The cut a title opens on when nothing says otherwise: Standard, then
    /// Theatrical, then the server's first. Silo orders cuts the same way.
    static func defaultEdition(_ editions: [Edition]) -> Edition? {
        var best: (edition: Edition, rank: Int)?
        for edition in editions {
            let rank = defaultRank(edition)
            if rank < (best?.rank ?? Int.max) { best = (edition, rank) }
        }
        return best?.edition
    }

    private static func defaultRank(_ edition: Edition) -> Int {
        let names = [edition.id, edition.versions.first?.editionRaw ?? ""].map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        if names.contains(where: {
            $0 == "standard" || $0 == "default" || $0.hasPrefix("standard ") || $0.hasSuffix(" standard")
        }) { return 0 }
        return names.contains { $0.contains("theatrical") } ? 1 : 2
    }
}
