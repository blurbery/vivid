import Foundation
import Observation

/// The cut (edition) each saved profile picked, for a film or a whole
/// series, and the cut its place in a title was made on, on this device only.
/// Profiles go by their saved account ID, as `SeriesTrackPreferences` does,
/// so one login's picks never show in another. A title with one cut isn't
/// kept.
@MainActor
@Observable
final class EditionMemory {
    /// A store of its own, which iCloud preference sync ignores. Every
    /// progress report saves a place here, and a write to the standard store
    /// makes that sync read every synced setting on the main thread. Nil only
    /// if the system refuses the suite.
    ///
    /// `nonisolated(unsafe)` only because the SDK doesn't mark `UserDefaults`
    /// `Sendable`. It's documented as thread-safe, and this is a constant.
    nonisolated(unsafe) static let store = UserDefaults(suiteName: "com.blurbery.vivid.editions")

    static let shared = EditionMemory(earlier: .standard)

    /// One profile's picks. Films and episodes go by content ID, and a cut
    /// picked on an episode is its series'.
    struct Choices: Codable, Equatable, Sendable {
        var titles: [String: EditionState.Remembered] = [:]
        var series: [String: String] = [:]

        func state(contentId: String, seriesId: String?, versions: [FileVersion],
                   userData: LeafItemUserData?) -> EditionState {
            EditionState(versions: versions, userData: userData, remembered: titles[contentId],
                         seriesChoice: seriesId.flatMap { series[$0] })
        }
    }

    /// The saved profile a player writes for, as it was when it opened. One
    /// deleted since takes nothing more, however late the server answers.
    struct Owner: Equatable, Sendable {
        let profile: String
        fileprivate let deletions: Int
    }

    /// One cut being played, and who by.
    struct Play: Equatable, Sendable {
        let owner: Owner
        let contentId: String
        let edition: String
        let isEpisode: Bool
        /// Whether it has been watched for long enough to be the cut picked.
        var isWatched = false
    }

    private let defaults: UserDefaults
    /// An older version's store, until its copy has gone.
    @ObservationIgnored private var earlier: UserDefaults?
    private let activeProfile: @MainActor () -> String?
    private let key = "vivid.editions.v1"
    private var values: [String: Choices]
    /// How often each profile was deleted since Vivid opened.
    @ObservationIgnored private var deletions: [String: Int] = [:]
    /// Each profile's last pick of a film's cut, since Vivid opened.
    @ObservationIgnored private var picks: [String: [String: Pick]] = [:]

    private struct Pick {
        let madeAt = ContinuousClock.now
        /// The cut named as last played when it was made, once a report sent
        /// before it has changed that. A page's details can still name it.
        var playedBefore: String?
    }

    /// `earlier` is where an older version kept the cuts. They're copied over
    /// the first time, and removed from there once a later launch finds them
    /// in `defaults`, so being cut off in between loses nothing.
    init(defaults: UserDefaults = EditionMemory.store ?? .standard, earlier: UserDefaults? = nil,
         activeProfile: @escaping @MainActor () -> String? = { TVSavedAccountStore.shared.activeID }) {
        self.defaults = defaults
        self.activeProfile = activeProfile
        if let earlier, earlier !== defaults, let saved = earlier.data(forKey: key) {
            if defaults.data(forKey: key) == nil {
                defaults.set(saved, forKey: key)
                self.earlier = earlier
            } else {
                earlier.removeObject(forKey: key)
            }
        }
        values = defaults.data(forKey: key).flatMap {
            try? JSONDecoder().decode([String: Choices].self, from: $0)
        } ?? [:]
    }

    func owner(_ profile: String?) -> Owner? {
        profile.map { Owner(profile: $0, deletions: deletions[$0] ?? 0) }
    }

    /// Whether a pick made now is kept. Not without a saved profile.
    var keepsPicks: Bool { activeProfile() != nil }

    func choices(for profile: String?) -> Choices {
        profile.flatMap { values[$0] } ?? Choices()
    }

    /// The picks of the profile that's on.
    var activeChoices: Choices { choices(for: activeProfile()) }

    /// The cuts of a title for the profile that's on, as a title page shows
    /// them.
    func state(of detail: ItemDetail) -> EditionState {
        state(contentId: detail.contentId, seriesId: detail.type == "episode" ? detail.seriesId : nil,
              versions: detail.versions ?? [], userData: detail.userData)
    }

    func state(of detail: WatchDetail) -> EditionState {
        state(contentId: detail.contentId, seriesId: detail.type == "episode" ? detail.seriesId : nil,
              versions: detail.versions, userData: detail.userData)
    }

    func state(contentId: String, seriesId: String?, versions: [FileVersion],
               userData: LeafItemUserData?) -> EditionState {
        let profile = activeProfile()
        var choices = self.choices(for: profile)
        let state = choices.state(contentId: contentId, seriesId: seriesId, versions: versions, userData: userData)
        // Details from before the pick say nothing against it.
        guard let profile, let before = picks[profile]?[contentId]?.playedBefore, state.lastPlayed == before else {
            return state
        }
        choices.titles[contentId]?.playedWhenChosen = before
        return choices.state(contentId: contentId, seriesId: seriesId, versions: versions, userData: userData)
    }

    /// The cuts of the episode a series or season page plays. `listed` is its
    /// progress in the page's episode list, which is where Play resumes from
    /// and is read again sooner than the episode's own details. So when it
    /// names the cut last played, it also says which one to open on. Emby's
    /// and Jellyfin's name none, and the details' own progress stands.
    func state(contentId: String, seriesId: String?, versions: [FileVersion], userData: LeafItemUserData?,
               listed: LeafItemUserData?) -> EditionState {
        if let listed {
            let state = self.state(contentId: contentId, seriesId: seriesId, versions: versions, userData: listed)
            if state.lastPlayed != nil { return state }
        }
        return state(contentId: contentId, seriesId: seriesId, versions: versions, userData: userData)
    }

    /// The active profile's last place in a title.
    func place(contentId: String) -> EditionState.Place? {
        choices(for: activeProfile()).titles[contentId]?.places.last
    }

    /// The cut whose place `position` is, for the active profile.
    func edition(at position: Double, contentId: String) -> String? {
        choices(for: activeProfile()).titles[contentId]?.place(at: position)?.edition
    }

    /// Keeps the cut of the file the viewer picked on a title page: for the
    /// series on an episode, else for the film. Auto names no file and keeps
    /// the cut already picked.
    func pick(_ fileId: Int?, contentId: String, seriesId: String?, in state: EditionState) {
        guard let profile = activeProfile(), let edition = state.edition(of: fileId) else { return }
        var choices = self.choices(for: profile)
        if let seriesId {
            choices.series[seriesId] = edition
        } else {
            var title = choices.titles[contentId] ?? .init()
            title.chosen = edition
            title.playedWhenChosen = state.lastPlayed
            for index in title.places.indices { title.places[index].isWatched = false }
            choices.titles[contentId] = title
            picks[profile, default: [:]][contentId] = Pick()
        }
        save(choices, for: profile)
    }

    /// This cut was reported at `position`, and the server answered. That
    /// doesn't say it replaced the position it had, so every cut's last place
    /// is kept and the next reading tells whose it is. A film that had a pick
    /// opens on this cut once the server has it there, or it's finished; a
    /// series keeps its own. A report sent before the viewer's last pick, and
    /// answered after it, keeps its place and leaves the pick alone.
    func notePlace(_ position: Double, for play: Play, isFinished: Bool = false,
                   sentAt: ContinuousClock.Instant = .now) {
        guard owner(play.owner.profile) == play.owner else { return }
        var choices = self.choices(for: play.owner.profile)
        var title = choices.titles[play.contentId] ?? .init()
        let isBeforePick = picks[play.owner.profile]?[play.contentId].map { sentAt < $0.madeAt } ?? false
        if isBeforePick {
            // The server names it as last played now, which isn't news either.
            if title.playedWhenChosen != play.edition {
                picks[play.owner.profile]?[play.contentId]?.playedBefore = title.playedWhenChosen
            }
            title.playedWhenChosen = play.edition
        } else if isFinished, play.isWatched, !play.isEpisode, title.chosen != nil {
            title.chosen = play.edition
            title.playedWhenChosen = play.edition
        }
        let isWatched = (play.isWatched && !isBeforePick)
            || title.places.contains { $0.edition == play.edition && $0.isWatched }
        title.places.removeAll { $0.edition == play.edition }
        title.places.append(.init(edition: play.edition, position: position, isWatched: isWatched))
        choices.titles[play.contentId] = title
        save(choices, for: play.owner.profile)
    }

    /// Keeps the cut the server's position was made on while another cut
    /// starts. The active profile's, unless it's a player's. A page's reading
    /// can be older than the last place reported here, so it doesn't replace
    /// one it matches; a player has just asked the server.
    func keep(_ place: EditionState.Place, contentId: String, owner: Owner? = nil) {
        let isPage = owner == nil
        guard let owner = owner ?? self.owner(activeProfile()), self.owner(owner.profile) == owner else { return }
        var choices = self.choices(for: owner.profile)
        var title = choices.titles[contentId] ?? .init()
        var place = place
        if isPage, let known = title.places.first(where: { $0.edition == place.edition }),
           EditionState.matches(known, place.position) { place = known }
        place.isWatched = title.places.contains { $0.edition == place.edition && $0.isWatched }
        title.places.removeAll { $0.edition == place.edition }
        title.places.append(place)
        choices.titles[contentId] = title
        save(choices, for: owner.profile)
    }

    /// Called as the saved profile is deleted, here or on another device.
    func clear(profile: String) {
        deletions[profile, default: 0] += 1
        picks[profile] = nil
        save(Choices(), for: profile)
        // A deleted profile goes from the older copy too.
        if let earlier {
            earlier.removeObject(forKey: key)
            self.earlier = nil
        }
    }

    private func save(_ choices: Choices, for profile: String) {
        guard choices != self.choices(for: profile) else { return }
        values[profile] = choices == Choices() ? nil : choices
        if let data = try? JSONEncoder().encode(values) { defaults.set(data, forKey: key) }
    }
}
