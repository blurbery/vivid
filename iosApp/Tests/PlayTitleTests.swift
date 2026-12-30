import XCTest
@testable import Vivid

/// "Play Severance in Vivid": which titles Siri may name, and what it plays.
@MainActor
final class PlayTitleTests: XCTestCase {
    private typealias Row = StudioLibraryDatabase.SearchTitle
    private let titles = [
        Row(contentId: "sev", type: "series", title: "Severance", year: 2022),
        Row(contentId: "dune-84", type: "movie", title: "Dune", year: 1984),
        Row(contentId: "dune-21", type: "Movie", title: "Dune", year: 2021),
        Row(contentId: "dune-2", type: "movie", title: "Dune: Part Two", year: 2024),
        Row(contentId: "heat|1/2", type: "movie", title: "Heat", year: 1995),
        Row(contentId: "book", type: "audiobook", title: "Dune", year: 2007),
    ]

    private static var hostSettled = false

    /// The app these run in can still be choosing its profile in its first
    /// seconds, and a link is dropped when the profile changes under it.
    override func setUp() async throws {
        guard !Self.hostSettled else { return }
        var (scope, steady) = (VividCacheScope.current, 0)
        for _ in 0..<200 where steady < 30 {
            try await Task.sleep(for: .milliseconds(50))
            steady = VividCacheScope.current == scope ? steady + 1 : 0
            scope = VividCacheScope.current
        }
        Self.hostSettled = true
    }

    // MARK: Names

    func testANameFindsItsTitles() async {
        let library = makeLibrary()
        let one = await library.titles(matching: "severance")
        XCTAssertEqual(one.map(\.name), ["Severance"])
        XCTAssertEqual(one.first?.detail, "Series · 2022")
        let two = await library.titles(matching: "Dune")
        XCTAssertEqual(Set(two.compactMap(\.detail)), ["Movie · 1984", "Movie · 2021"], "Siri asks which, not about Part Two")
        let none = await library.titles(matching: "Nothing of the kind")
        XCTAssertEqual(none, [])
    }

    /// Siri can pass on the whole request, not only the title in it.
    func testAWholeRequestFindsItsTitle() async {
        let library = makeLibrary(titles: titles + [
            Row(contentId: "up", type: "movie", title: "Up", year: 2009),
            Row(contentId: "in", type: "movie", title: "In", year: 2001),
            Row(contentId: "amelie", type: "movie", title: "Amélie", year: 2001),
            Row(contentId: "it", type: "movie", title: "It", year: 2017),
            Row(contentId: "sam", type: "movie", title: "Play It Again, Sam", year: 1972),
            Row(contentId: "wild", type: "movie", title: "Something Wild", year: 1986),
            Row(contentId: "alien", type: "movie", title: "Alien", year: 1979),
            Row(contentId: "see", type: "series", title: "See", year: 2019),
            Row(contentId: "you", type: "series", title: "You", year: 2018),
            Row(contentId: "movie-43", type: "movie", title: "Movie 43", year: 2013),
        ])
        for (words, ids) in [
            ("Play Severance in Vivid", ["sev"]), ("play the movie Up on Vivid", ["up"]), ("Watch dune part two", ["dune-2"]),
            ("Spiele Severance in Vivid", ["sev"]), ("Lire Amelie dans Vivid", ["amelie"]), ("Dune", ["dune-84", "dune-21"]),
            ("Can you play Dune: Part Two for me", ["dune-2"]), ("Kannst du bitte Severance in Vivid abspielen?", ["sev"]),
            ("Peux-tu lancer la série Severance sur Vivid, s’il te plaît ?", ["sev"]), ("Play the show You on Vivid please", ["you"]),
            ("Play Severence in Vivid", ["sev"]), ("Play It", ["it"]), ("Can you play You in Vivid", ["you"]),
            // Not "In", "Alien", "See" or Something Wild, which weren't asked for.
            ("Speel Oppenheimer in Vivid", []), ("Play Alien Romulus in Vivid", []), ("play in Vivid", []),
            ("Play Now You See Me in Vivid", []), ("Play See in Vivid", ["see"]),
            ("play something", []), ("Play a movie in Vivid", []), ("", []), ("Play something, in Vivid", []),
            ("Play Severance, in Vivid", ["sev"]),
            // Of that kind, or nothing.
            ("Play the series Alien in Vivid", []), ("Play the movie See", []), ("Play the show See", ["see"]),
        ] {
            let found = await library.titles(asked: words)
            XCTAssertEqual(Set(found.compactMap { PlayTitleLibrary.Reference(id: $0.id)?.contentID }), Set(ids), words)
        }
        let nobody = await makeLibrary(target: { nil }).titles(asked: "Play Severance in Vivid")
        XCTAssertEqual(nobody, [])
    }

    /// A question that began for one viewer isn't answered for the next.
    func testAWholeRequestIsAnsweredForOneViewer() async {
        let targets = Targets([Self.target("me"), Self.target("other"), Self.target("other"), Self.target("other")])
        let found = await makeLibrary(target: { targets.next() }).titles(asked: "Play Heat in Vivid")
        XCTAssertEqual(found, [])
    }

    /// Films of the same name don't crowd out the series, or the reverse.
    func testAKindIsChosenBeforeTheLimit() async {
        let films = (0..<60).map { Row(contentId: "film-\($0)", type: "Movie", title: "Heidi", year: 2020) }
        let library = makeLibrary(titles: films + [Row(contentId: "show", type: "series", title: "Heidi", year: 1974)])
        let series = await library.titles(asked: "Heidi", kind: .series)
        XCTAssertEqual(series.compactMap { PlayTitleLibrary.Reference(id: $0.id)?.contentID }, ["show"])
        let movies = await library.titles(asked: "Heidi", kind: .movie)
        XCTAssertEqual(movies.count, PlayTitleLibrary.matchLimit)
        XCTAssertFalse(movies.contains(where: \.isSeries))
    }

    func testAnUntrustedViewerHasNoTitles() async throws {
        let id = await makeLibrary().titles(matching: "heat")[0].id
        let library = makeLibrary(target: { nil }, owner: { nil })
        let (matching, saved, suggested) = await (library.titles(matching: "heat"), library.titles(withIDs: [id]), library.suggestions())
        XCTAssertEqual(matching, [])
        XCTAssertEqual(saved, [])
        XCTAssertEqual(suggested, [])
        let link = await library.link(forEntity: id)
        XCTAssertNil(link)
    }

    /// The rules Top Shelf and the widgets use, unknown answers included.
    func testEveryRefusalMeansNoLibrary() {
        let file = LibrarySpotlightPlan.LibraryFile(server: "server", profile: "p", url: Self.url, modified: .distantPast)
        let viewer = HomeScreenViewer(serverID: "server", savedAccountID: "a", profileID: "p", accountEpoch: "1")
        XCTAssertNotNil(PlayTitleLibrary.target(viewer: .success(viewer), library: file))
        for refusal in [.savedProfileLocked, .viewingProfileLocked, .viewingProfilesUnknown, .keychainUnavailable,
                        .choicePending, .awayLock] as [TopShelfAccess.Refusal] {
            XCTAssertNil(PlayTitleLibrary.target(viewer: .failure(refusal), library: file), refusal.rawValue)
        }
        let other = LibrarySpotlightPlan.LibraryFile(server: "server", profile: "kids", url: Self.url, modified: .distantPast)
        XCTAssertNil(PlayTitleLibrary.target(viewer: .success(viewer), library: other))
    }

    /// A PIN set while a large library is read.
    func testNothingIsNamedOnceAPINArrives() async {
        let answers = Targets([Self.target("me"), nil])
        let library = makeLibrary(target: { answers.next() })
        let found = await library.titles(matching: "heat")
        XCTAssertEqual(found, [])
    }

    /// Someone else's library is read between two looks at your own profile.
    func testNamesReadForAnotherProfileAreNotSuggested() async {
        let answers = Targets([Self.target("me"), Self.target("them"), Self.target("them"), Self.target("me")])
        let library = PlayTitleLibrary(source: .init(
            target: { answers.next() }, owner: { "me" }, suggests: { $0.domain == Self.target("me").domain },
            titles: { [titles] _ in titles }
        ))
        let names = await library.suggestions()
        XCTAssertEqual(names, [])
    }

    // MARK: Links

    func testAFilmResumesAndASeriesAsksForItsEpisode() async throws {
        let library = makeLibrary()
        let film = await library.titles(matching: "heat")[0]
        let series = await library.titles(matching: "severance")[0]
        let filmLink = await library.link(forEntity: film.id)
        let seriesLink = await library.link(forEntity: series.id)
        XCTAssertEqual(filmLink.flatMap(AppRootModel.contentID(fromDeepLink:)), "heat|1/2")
        XCTAssertEqual(filmLink.map(SeriesPlayLink.matches), false)
        XCTAssertEqual(seriesLink.flatMap(AppRootModel.contentID(fromDeepLink:)), "sev")
        XCTAssertEqual(seriesLink.map(SeriesPlayLink.matches), true)
    }

    /// A shortcut saved by one profile finds nothing for another, and one
    /// asked for behind a lock is left to the app, which waits.
    func testASavedTitleBelongsToItsProfile() async throws {
        let id = await makeLibrary().titles(matching: "heat")[0].id
        let other = await makeLibrary(target: { Self.target("other") }, owner: { "other" }).link(forEntity: id)
        XCTAssertNil(other)
        let locked = await makeLibrary(target: { nil }).link(forEntity: id)
        XCTAssertNotNil(locked)
        let removed = await makeLibrary(titles: []).link(forEntity: id)
        XCTAssertNil(removed)
        // Switched while the library was read, or between two questions.
        let changed = Owners(["me", "other"])
        let switched = await makeLibrary(owner: { changed.next() }).link(forEntity: id)
        XCTAssertNil(switched)
        let ahead = await makeLibrary(target: { Self.target("other") }).link(forEntity: id)
        XCTAssertNil(ahead)
        let nonsense = await makeLibrary().link(forEntity: "me|x|heat")
        XCTAssertNil(nonsense)
    }

    // MARK: Names given ahead of time

    func testNamesAreGivenOnlyToAViewerTheSystemWasToldAbout() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "PlayTitleTests"))
        defaults.removePersistentDomain(forName: "PlayTitleTests")
        defer { defaults.removePersistentDomain(forName: "PlayTitleTests") }
        var target: Result<LibrarySpotlightPlan.Target?, TopShelfAccess.Refusal> = .success(Self.target("me"))
        var updates = 0
        let suggestions = PlayTitleSuggestions(defaults: defaults, target: { target }, update: { updates += 1 })
        XCTAssertFalse(suggestions.allows(Self.target("me")), "nothing would take them away again")
        suggestions.refresh()
        suggestions.refresh()
        XCTAssertEqual(updates, 1)
        XCTAssertTrue(suggestions.allows(Self.target("me")))
        target = .failure(.keychainUnavailable)
        suggestions.refresh()
        XCTAssertEqual(updates, 1)
        XCTAssertFalse(suggestions.allows(Self.target("me")))
        target = .success(nil)
        suggestions.refresh()
        XCTAssertEqual(updates, 2, "a PIN takes them away")
        XCTAssertFalse(suggestions.allows(Self.target("me")))
    }

    func testTheNewestNamesFitTheLimit() async {
        let many = (0..<1_000).map { Row(contentId: "\($0)", type: "movie", title: "Film \($0)", year: 1_000 + $0) }
        let names = await makeLibrary(titles: many).suggestions()
        XCTAssertEqual(names.count, PlayTitleLibrary.suggestionLimit)
        XCTAssertEqual(names.first?.name, "Film 999")
        let none = await makeLibrary(suggests: false).suggestions()
        XCTAssertEqual(none, [])
        // Turned off while the library was read.
        let answers = Owners(["on"])
        let late = await PlayTitleLibrary(source: .init(
            target: { Self.target("me") }, owner: { "me" }, suggests: { _ in answers.next() != nil }, titles: { _ in many }
        )).suggestions()
        XCTAssertEqual(late, [])
    }

    // MARK: Opening a series

    func testASeriesLinkPlaysItsEpisodeOrOpensItsPage() async throws {
        let usual = AppRootModel.nextEpisode
        defer { AppRootModel.nextEpisode = usual }
        let link = try XCTUnwrap(SeriesPlayLink.url(series: "show"))
        for (episode, plays) in [("s2e2", true), (nil, false)] as [(String?, Bool)] {
            AppRootModel.nextEpisode = { $0 == "show" ? episode : nil }
            let model = makeModel()
            model.handleDeepLink(link)
            for _ in 0..<150 where model.router.presentedPlayer == nil && model.router.presentedItemDetail == nil {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(model.router.presentedPlayer?.contentId, episode)
            XCTAssertEqual(model.router.presentedItemDetail != nil, !plays)
        }
    }

    func testASeriesLinkWaitsForItsProfile() async throws {
        let usual = AppRootModel.nextEpisode
        defer { AppRootModel.nextEpisode = usual }
        var asked = 0
        AppRootModel.nextEpisode = { _ in asked += 1; return "s2e2" }
        let link = try XCTUnwrap(SeriesPlayLink.url(series: "show"))
        for (chosen, plays) in [("owner", true), ("other", false)] {
            asked = 0
            let model = makeModel()
            model.selectingAccount = { true }
            model.handleDeepLink(link)
            try await Task.sleep(for: .milliseconds(50))
            XCTAssertEqual(asked, 0, "nothing is asked for behind Who's watching")
            model.selectingAccount = { false }
            model.selectedAccount = { chosen }
            model.openPendingDeepLink()
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertEqual(model.router.presentedPlayer != nil, plays, chosen)
        }
    }

    /// A page that waited for a video gives way, as it does to a film.
    func testASeriesLinkReplacesAPageThatWasWaiting() async throws {
        let usual = AppRootModel.nextEpisode
        defer { AppRootModel.nextEpisode = usual }
        AppRootModel.nextEpisode = { _ in "s2e2" }
        let model = makeModel()
        model.pendingDeepLink = URL(string: "vivid://item/older")
        model.handleDeepLink(try XCTUnwrap(SeriesPlayLink.url(series: "show")))
        XCTAssertNil(model.pendingDeepLink)
        model.openPendingDeepLink()
        for _ in 0..<150 where model.router.presentedPlayer == nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(model.router.presentedPlayer?.contentId, "s2e2")
    }

    /// The video that was open when it was asked for can be replaced, but not
    /// one the viewer started since.
    func testAVideoStartedMeanwhileIsNotReplaced() async throws {
        let usual = AppRootModel.nextEpisode
        defer { AppRootModel.nextEpisode = usual }
        var answer: CheckedContinuation<String?, Never>?
        AppRootModel.nextEpisode = { _ in await withCheckedContinuation { answer = $0 } }
        let link = try XCTUnwrap(SeriesPlayLink.url(series: "show"))
        func wait(until isDone: () -> Bool) async throws {
            for _ in 0..<200 where !isDone() { try await Task.sleep(for: .milliseconds(20)) }
        }
        for (startsAnother, closesIt, playing) in [(false, false, "s2e2"), (true, false, "second"), (true, true, nil)] as [(Bool, Bool, String?)] {
            answer = nil
            let model = makeModel()
            model.router.presentPlayer(contentId: "first")
            model.handleDeepLink(link)
            try await wait { answer != nil }
            if startsAnother {
                model.router.presentedPlayer = nil
                model.router.presentPlayer(contentId: "second")
                if closesIt { model.router.presentedPlayer = nil }
            }
            try XCTUnwrap(answer).resume(returning: "s2e2")
            try await wait { model.availabilityTap == nil && model.router.presentedPlayer?.contentId == playing }
            // Any start it made has landed by now.
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertEqual(model.router.presentedPlayer?.contentId, playing)
        }
    }

    /// A lock, another profile or a newer link while the episode is looked up.
    func testWhatHappensMeanwhileWins() async throws {
        let usual = AppRootModel.nextEpisode
        defer { AppRootModel.nextEpisode = usual }
        AppRootModel.nextEpisode = { _ in
            try? await Task.sleep(for: .milliseconds(150))
            return "s2e2"
        }
        let link = try XCTUnwrap(SeriesPlayLink.url(series: "show"))
        let locked = makeModel(), switched = makeModel(), replaced = makeModel()
        for model in [locked, switched, replaced] { model.handleDeepLink(link) }
        try await Task.sleep(for: .milliseconds(30))
        locked.returnLocked = { true }
        switched.selectedAccount = { "other" }
        replaced.handleDeepLink(try XCTUnwrap(URL(string: "vivid://item/film")))
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertNil(locked.router.presentedPlayer)
        XCTAssertEqual(locked.pendingDeepLink, link)
        XCTAssertNil(switched.router.presentedPlayer)
        XCTAssertNil(switched.pendingDeepLink)
        XCTAssertNil(replaced.router.presentedPlayer)
        XCTAssertNotNil(replaced.router.presentedItemDetail)
    }

    // MARK: Play on…

    func testPlayOnIsAskedOnceAndNeverWithAPIN() async {
        var hasPIN = false
        var asked = 0
        var answer: Bool? = nil
        let support = PlayOnSupport(scope: { "me" }, canOpen: { !hasPIN }, isAvailable: {
            asked += 1
            guard let answer else { throw URLError(.timedOut) }
            return answer
        })
        var offered = await support.check()
        XCTAssertFalse(offered)
        answer = true
        offered = await support.check()
        XCTAssertTrue(offered, "a lost answer is asked for again")
        offered = await support.check()
        XCTAssertTrue(offered)
        XCTAssertEqual(asked, 2)
        hasPIN = true
        offered = await support.check()
        XCTAssertFalse(offered)
        XCTAssertEqual(asked, 2)
    }

    // MARK: Fixture

    nonisolated private static let url = URL(fileURLWithPath: "/dev/null")

    nonisolated private static func target(_ domain: String) -> LibrarySpotlightPlan.Target {
        .init(domain: domain, viewerKey: domain, marker: "v|\(domain)", libraryURL: url)
    }

    private func makeLibrary(titles: [StudioLibraryDatabase.SearchTitle]? = nil,
                             target: @escaping @MainActor @Sendable () -> LibrarySpotlightPlan.Target? = { PlayTitleTests.target("me") },
                             owner: @escaping @MainActor @Sendable () -> String? = { "me" },
                             suggests: Bool = true) -> PlayTitleLibrary {
        let titles = titles ?? self.titles
        return PlayTitleLibrary(source: .init(target: target, owner: owner, suggests: { _ in suggests }, titles: { _ in titles }))
    }

    @MainActor
    private final class Targets {
        private var left: [LibrarySpotlightPlan.Target?]
        init(_ targets: [LibrarySpotlightPlan.Target?]) { left = targets }
        func next() -> LibrarySpotlightPlan.Target? { left.isEmpty ? nil : left.removeFirst() }
    }

    @MainActor
    private final class Owners {
        private var left: [String]
        init(_ owners: [String]) { left = owners }
        func next() -> String? { left.isEmpty ? nil : left.removeFirst() }
    }

    private func makeModel() -> AppRootModel {
        let model = AppRootModel()
        model.router.authState = .authenticated
        model.returnLocked = { false }
        model.selectingAccount = { false }
        model.selectedAccount = { "owner" }
        model.openPlayer = OpenPlayer(accounts: { TVSavedAccountStore.shared })
        return model
    }
}
