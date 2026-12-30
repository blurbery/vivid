#if os(iOS)
import Foundation

/// The library Siri may name titles from: the active profile's saved index,
/// and only while the Home Screen rules allow that viewer (`HomeScreenViewer`,
/// the widgets' and Spotlight's rules). A profile with a PIN, one that can't
/// be read, a signed-out one or a locked one has no titles here. Checked for
/// every question, before the library is read and again before anything found
/// is given out.
actor PlayTitleLibrary {
    static let shared = PlayTitleLibrary()

    /// What Siri offers when a name fits several titles.
    static let matchLimit = 5
    /// The names given to Siri ahead of time. The system keeps about a
    /// thousand spoken phrases an app, all of them together.
    static let suggestionLimit = 400

    /// A title as Siri and the Shortcuts app show it: no artwork, link,
    /// server name or raw account ID.
    struct Title: Equatable, Sendable {
        let id: String
        let name: String
        let detail: String?
        var isSeries: Bool { Reference(id: id)?.isSeries == true }

        fileprivate init?(_ title: StudioLibraryDatabase.SearchTitle, domain: String) {
            guard let entry = LibrarySpotlightPlan.entry(for: title, domain: domain) else { return nil }
            id = Reference(domain: domain, isSeries: entry.kind == .series, contentID: title.contentId).id
            name = entry.title
            detail = entry.description
        }
    }

    /// `<domain>|<m or s>|<content ID>`. Saved in people's shortcuts, so its
    /// form stays as it is.
    struct Reference: Equatable {
        let domain: String
        let isSeries: Bool
        let contentID: String

        init(domain: String, isSeries: Bool, contentID: String) {
            self.domain = domain
            self.isSeries = isSeries
            self.contentID = contentID
        }

        init?(id: String) {
            let parts = id.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3, !parts[0].isEmpty, ["m", "s"].contains(parts[1]), !parts[2].isEmpty else { return nil }
            self.init(domain: String(parts[0]), isSeries: parts[1] == "s", contentID: String(parts[2]))
        }

        var id: String { "\(domain)|\(isSeries ? "s" : "m")|\(contentID)" }
    }

    struct Source: Sendable {
        /// Who may be shown, their domain, and their library file.
        var target: @MainActor @Sendable () -> LibrarySpotlightPlan.Target?
        /// The domain of the profile chosen last, whether or not it may be
        /// shown. Never used to name anything.
        var owner: @MainActor @Sendable () -> String?
        /// Whether names may also be handed to the system ahead of time.
        var suggests: @MainActor @Sendable (LibrarySpotlightPlan.Target) -> Bool
        var titles: @Sendable (URL) -> [StudioLibraryDatabase.SearchTitle]?

        static let live = Source(
            target: {
                PlayTitleLibrary.target(viewer: HomeScreenViewer.current(), library: LibrarySpotlightIndexer.currentLibraryFile())
            },
            owner: { PlayTitleLibrary.currentOwner() },
            suggests: { PlayTitleSuggestions.shared.allows($0) },
            titles: { LibrarySpotlightIndexer.loadLibraryTitles($0) }
        )
    }

    @MainActor
    static func currentOwner() -> String? {
        let snapshot = TopShelfAccess.Snapshot.fromSharedDefaults(.shared, accountEpoch: nil)
        guard let server = snapshot.serverID, let account = snapshot.activeSavedAccountID,
              let profile = snapshot.activeProfileID else { return nil }
        return LibrarySpotlightPlan.hash([server, account, profile])
    }

    private struct Loaded {
        let marker: String
        let domain: String
        let titles: [String: StudioLibraryDatabase.SearchTitle]
        let order: [StudioLibraryDatabase.SearchTitle]
        let index: LibrarySearchIndex
    }

    private let source: Source
    private var loaded: Loaded?

    init(source: Source = .live) {
        self.source = source
    }

    @MainActor
    static func target(viewer: Result<HomeScreenViewer, TopShelfAccess.Refusal>,
                       library: LibrarySpotlightPlan.LibraryFile?) -> LibrarySpotlightPlan.Target? {
        guard case .index(let target) = LibrarySpotlightPlan.decide(isEnabled: true, viewer: viewer, library: library)
        else { return nil }
        return target
    }

    // MARK: - Questions

    func titles(withIDs ids: [String]) async -> [Title] {
        let asked = ids.compactMap(Reference.init(id:))
        return await answer { library in
            asked.compactMap { $0.domain == library.domain ? library.titles[$0.contentID] : nil }
        }
    }

    /// The titles a spoken or typed name means. One it names exactly leaves
    /// the others out, so "Dune" doesn't ask about Dune: Part Two.
    func titles(matching text: String) async -> [Title] {
        await answer { library in
            let matches = library.index.search(text, limit: 50)
            let exact = matches.filter { $0.tier == .exact }
            let strong = matches.filter(\.isStrong)
            let best = exact.isEmpty ? (strong.isEmpty ? matches : strong) : exact
            return best.prefix(Self.matchLimit).compactMap { library.titles[$0.contentId] }
        }
    }

    /// The titles a whole request means, which Siri can pass on as it was
    /// said ("Play Severance in Vivid"), or those of one kind. A title named
    /// exactly comes before part of one. What's left once the request is taken
    /// off is the title asked for, so "Alien" is no answer to "Play Alien
    /// Romulus". One question reads one viewer's library.
    func titles(asked text: String, kind: LibrarySpotlightEntry.Kind? = nil) async -> [Title] {
        let readings = Self.readings(of: text)
        return await answer { library in
            func types(_ kind: LibrarySpotlightEntry.Kind?) -> Set<String>? {
                kind.map { kind in Set(library.order.map(\.type).filter { LibrarySpotlightEntry.Kind(libraryType: $0) == kind }) }
            }
            let found = readings.map { library.index.search($0.words, types: types(kind ?? $0.kind), limit: 50) }
            func first(_ accepts: (LibrarySearchIndex.Match) -> Bool) -> [StudioLibraryDatabase.SearchTitle]? {
                found.map { $0.filter(accepts) }.first { !$0.isEmpty }
                    .map { $0.prefix(Self.matchLimit).compactMap { library.titles[$0.contentId] } }
            }
            if let exact = first({ $0.tier == .exact }) { return exact }
            // "Something" isn't the start of Something Wild.
            guard !readings.contains(where: { Self.namesNothing($0.words) }) else { return [] }
            return first(\.isStrong) ?? first { $0.tier == .typo } ?? []
        }
    }

    /// A request as said, then with more and more of what only asks for a
    /// title taken off its ends, in Vivid's languages that put spaces between
    /// words. The fuller ones come first, as any of it can belong to a title:
    /// The Show Must Go On, Play Misty for Me. "The series Heidi" is Heidi of
    /// that kind only.
    private static func readings(of text: String) -> [Reading] {
        let said = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .replacingOccurrences(of: "’", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: ".,!?")))
        let title = said.replacing(opening, with: "")
        var starts = [Reading(words: said), Reading(words: title)]
        if let named = title.firstMatch(of: kindOfTitle) {
            let isMovie = ["movie", "film", "pelicula"].contains(String(named.output.kind))
            starts.append(Reading(words: title.replacing(kindOfTitle, with: ""), kind: isMovie ? .movie : .series))
        }
        let readings = starts.flatMap { start in
            let bare = start.words.replacing(manners, with: "")
            let title = bare.replacing(inVivid, with: "")
            // "Something, in Vivid" leaves its comma.
            return [start.words, bare, title, title.replacing(manners, with: "")]
                .map { Reading(words: $0.trimmingCharacters(in: edges), kind: start.kind) }
        }
        return readings.reduce(into: []) { found, next in
            if !next.words.isEmpty, !found.contains(where: { $0.words == next.words }) { found.append(next) }
        }
    }

    private struct Reading {
        let words: String
        var kind: LibrarySpotlightEntry.Kind?
    }

    private static let edges = CharacterSet.whitespacesAndNewlines.union(.init(charactersIn: ".,!?;:"))

    private nonisolated(unsafe) static let opening = #/
        ^(?:hey\s+siri,?\s+)?(?:
        (?:(?:(?:can|could|would)\s+you|i\s+want\s+to|i'd\s+like\s+to|peux-?\s*tu|tu\s+peux|je\s+veux|kannst\s+du|ich\s+mochte|puedes|quiero|kun\s+je|ik\s+wil)\s+)?
        (?:(?:please|bitte)\s+)?
        (?:play|watch|start|put\s+on|lis|lire|lance|lancer|joue|jouer|mets|mettre|regarder|spiele?|starte|schaue?
            |reproduce|reproducir|pon|poner|ver|speel|bekijk|kijk)
        |(?:kannst\s+du|ich\s+mochte|kun\s+je|ik\s+wil)(?:\s+(?:bitte|alsjeblieft))?
        )\s+
        /#
    private nonisolated(unsafe) static let kindOfTitle = #/
        ^(?:the|le|la|den|der|die|das|el|de|het)\s+(?<kind>movie|film|tv\s+show|tv\s+series|show|series?|pelicula)\s+
        /#
    private nonisolated(unsafe) static let inVivid = #/
        \s+(?:in|on|with|using|dans|sur|avec|auf|mit|en|con|op|met)\s+vivid$
        /#
    private nonisolated(unsafe) static let manners = #/
        (?:,?\s+(?:please|for\s+me|s'il\s+(?:te|vous)\s+plait|bitte|por\s+favor|alsjeblieft|ab|af|abspielen|spielen|afspelen))+$
        /#

    /// Whether the words ask for no title in particular ("something", "a movie").
    private static func namesNothing(_ words: String) -> Bool {
        words.split(whereSeparator: \.isWhitespace).allSatisfy { vague.contains(String($0)) }
    }

    private static let vague = Set("""
        play watch start something anything some any else new good a an the to movie movies film films tv show shows series video videos \
        quelque chose un une serie etwas irgendwas ein eine einen algo una pelicula iets een
        """.split(separator: " ").map(String.init))

    func suggestions() async -> [Title] {
        guard let target = await source.target(), await source.suggests(target) else { return [] }
        // The profile can change before the library is read, so the check
        // after it is for the one whose titles these are.
        let (titles, owner) = await answerWithOwner { library in
            // Newest first, as a large library doesn't fit.
            Array(library.order.sorted { ($0.year ?? 0) > ($1.year ?? 0) }.prefix(Self.suggestionLimit))
        }
        // The system keeps these, so the whole library needn't stay in memory.
        loaded = nil
        // The setting can be turned off while a large library is read.
        guard let owner else { return [] }
        return await source.suggests(owner) ? titles : []
    }

    /// The link that plays a title, or nil when it isn't in the library of the
    /// profile in use. Behind Who's watching or a lock the library can't be
    /// read, and the link is given all the same: the app keeps it waiting, and
    /// plays it only once that same profile is chosen or unlocked.
    func link(forEntity id: String) async -> URL? {
        guard let asked = Reference(id: id), await source.owner() == asked.domain else { return nil }
        if let target = await source.target() {
            guard target.domain == asked.domain else { return nil }
            if let library = library(for: target), library.titles[asked.contentID] == nil { return nil }
            // Another profile can be chosen while a large library is read.
            guard await source.owner() == asked.domain else { return nil }
        }
        return asked.isSeries ? SeriesPlayLink.url(series: asked.contentID) : HomeWidgetLink.link("play", asked.contentID)
    }

    private func answer(_ pick: (Loaded) -> [StudioLibraryDatabase.SearchTitle]) async -> [Title] {
        await answerWithOwner(pick).titles
    }

    /// The titles, and whose library they came from.
    private func answerWithOwner(
        _ pick: (Loaded) -> [StudioLibraryDatabase.SearchTitle]
    ) async -> (titles: [Title], owner: LibrarySpotlightPlan.Target?) {
        guard let target = await source.target(), let library = library(for: target) else { return ([], nil) }
        let titles = pick(library).compactMap { Title($0, domain: library.domain) }
        // A PIN or a switch can come while a large library is read.
        guard await source.target()?.domain == target.domain else { return ([], nil) }
        return (titles, target)
    }

    /// Kept while the same viewer's library file stays as it is.
    private func library(for target: LibrarySpotlightPlan.Target) -> Loaded? {
        if let loaded, loaded.marker == target.marker { return loaded }
        loaded = nil
        guard let titles = source.titles(target.libraryURL) else { return nil }
        let playable = titles.filter { LibrarySpotlightEntry.Kind(libraryType: $0.type) != .other }
        let library = Loaded(
            marker: target.marker, domain: target.domain,
            titles: Dictionary(playable.map { ($0.contentId, $0) }, uniquingKeysWith: { first, _ in first }),
            order: playable, index: LibrarySearchIndex(titles: playable)
        )
        loaded = library
        return library
    }
}

/// `vivid://play/<series ID>?series`: play the series' next episode. The
/// player takes only films and episodes, so the app finds the episode once
/// someone is signed in and nothing is locked.
enum SeriesPlayLink {
    static func url(series id: String) -> URL? {
        HomeWidgetLink.link("play", id).flatMap { URL(string: $0.absoluteString + "?series") }
    }

    static func matches(_ url: URL) -> Bool {
        url.host?.lowercased() == "play" && url.query(percentEncoded: false) == "series"
    }
}

/// The library's names in Siri's "Play … in Vivid" phrase. The system keeps
/// its own copy until it's told to ask again, so a copy is made only for a
/// viewer this has been told about, and `refresh()` replaces it, with nothing
/// when that viewer may no longer be shown. It follows Show Library in iPhone
/// Search, which decides whether the library may be found outside Vivid.
@MainActor
final class PlayTitleSuggestions {
    static let shared = PlayTitleSuggestions(
        defaults: .standard,
        target: {
            guard LibrarySpotlightPreferences.shared.isEnabled else { return .success(nil) }
            let viewer = LibrarySpotlightPlan.spotlightViewer(
                HomeScreenViewer.current(), launchBehavior: ProfileLaunchState.load(from: .shared).behavior)
            if case .failure(.keychainUnavailable) = viewer { return .failure(.keychainUnavailable) }
            return .success(PlayTitleLibrary.target(viewer: viewer, library: LibrarySpotlightIndexer.currentLibraryFile()))
        },
        update: { VividAppShortcuts.updateAppShortcutParameters() }
    )

    // Keep this key stable across app versions.
    static let storageKey = "vivid.siri.titles.v1"

    private let defaults: UserDefaults
    private let target: () -> Result<LibrarySpotlightPlan.Target?, TopShelfAccess.Refusal>
    private let update: () -> Void

    init(defaults: UserDefaults, target: @escaping () -> Result<LibrarySpotlightPlan.Target?, TopShelfAccess.Refusal>,
         update: @escaping () -> Void) {
        self.defaults = defaults
        self.target = target
        self.update = update
    }

    /// Runs wherever Spotlight's library is checked again. Asks the system
    /// again only when the viewer, their library or the setting has changed.
    func refresh() {
        // A Keychain that can't answer yet changes nothing.
        guard case .success(let target) = target() else { return }
        let state = target.map { "\($0.domain)|\($0.marker)" } ?? ""
        guard defaults.string(forKey: Self.storageKey) != state else { return }
        defaults.set(state, forKey: Self.storageKey)
        update()
    }

    func allows(_ asked: LibrarySpotlightPlan.Target) -> Bool {
        guard case .success(let current?) = target(), current.domain == asked.domain else { return false }
        return defaults.string(forKey: Self.storageKey)?.hasPrefix(asked.domain + "|") == true
    }
}
#endif
