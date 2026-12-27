#if os(iOS)
import SwiftUI
import XCTest
@testable import Vivid

/// Episodes & Extras set to List, on iPhone, the iPhone Duo and iPad.
@MainActor
final class DetailListLayoutTests: XCTestCase {
    /// The list sizes the open episode's picture from the screen's
    /// measurements. When those were stale or wrong, the picture widened the
    /// whole page: on the Duo's cover screen the page was cut off and its
    /// controls left the status strip, and the wrong width measured itself
    /// again. Whatever the measurements say, the page keeps its own width.
    func testTheListNeverWidensThePage() throws {
        let page = CGSize(width: 370, height: 678)
        for measured in [CGFloat(200), 370, 466, 669, 951, 1376] {
            for screen in [MobileDetailListMetrics.Screen.phone, .duoCover, .duoInner, .pad] {
                var metrics = MobileDetailListMetrics()
                metrics.screen = screen
                // Short, so the list's own height shows.
                metrics.size = CGSize(width: measured, height: 100)
                if screen == .duoCover {
                    metrics.stripEdge = .trailing
                    metrics.stripWidth = 96
                }
                let width = try pageWidth(in: page, metrics: metrics)
                XCTAssertEqual(width, page.width, accuracy: 0.5, "\(screen) measured at \(measured)")
            }
        }
    }

    func testWhichScreensPutThePanelBesideTheList() {
        var metrics = MobileDetailListMetrics()
        func split(_ screen: MobileDetailListMetrics.Screen, _ width: CGFloat, _ text: DynamicTypeSize = .large) -> Bool {
            metrics.screen = screen
            metrics.size.width = width
            return metrics.isSplit(text)
        }
        XCTAssertFalse(split(.phone, 402))
        XCTAssertFalse(split(.duoCover, 466))
        XCTAssertTrue(split(.duoInner, 669))
        XCTAssertTrue(split(.duoInner, 951))
        XCTAssertTrue(split(.pad, 744))
        XCTAssertFalse(split(.pad, 640), "Too narrow for two columns")
        XCTAssertFalse(split(.pad, 1376, .accessibility1), "Large text needs the whole width")
    }

    /// The list, its panel and their gap fit the inner screen both ways up,
    /// clear of the status strip in landscape, with the gap on the fold.
    func testTheDuosInnerScreenSplitsOnTheFold() {
        var metrics = MobileDetailListMetrics()
        metrics.screen = .duoInner
        metrics.size = CGSize(width: 951, height: 669)
        metrics.stripEdge = .trailing
        metrics.stripWidth = 96
        for edge in [HorizontalEdge.leading, .trailing] {
            metrics.stripEdge = edge
            let panelLeft = metrics.size.width - metrics.trailing - metrics.panelWidth
            XCTAssertEqual(panelLeft - metrics.gutter / 2, 951 / 2, accuracy: 0.5, "strip \(edge)")
            XCTAssertGreaterThan(panelLeft - metrics.gutter - metrics.leading, 300, "strip \(edge)")
        }
        XCTAssertLessThanOrEqual(metrics.size.width - metrics.trailing, 951 - 96)

        metrics.size = CGSize(width: 669, height: 951)
        metrics.stripEdge = nil
        metrics.stripWidth = 0
        XCTAssertGreaterThan(metrics.contentWidth - metrics.panelWidth - metrics.gutter, 300)
    }

    /// The chosen episode's More menu offers the right favourite action. A
    /// kept list's flag can be out of date, so only one the server has just
    /// sent counts, and an edit made on this page wins over both.
    func testOnlyAFreshListSaysWhetherTheChosenEpisodeIsAFavourite() async throws {
        var requests = ItemDetailRequests.live
        requests.isFavorite = { _ in true }
        let model = ItemDetailViewModel(requests: requests)
        func list(_ favourite: String) throws {
            model.episodes = [try JSONDecoder().decode(EpisodeListItem.self, from: Data(
                #"{"contentId":"list-favourite","seasonNumber":1,"episodeNumber":1\#(favourite)}"#.utf8
            ))]
        }
        try list(#","isFavorite":false"#)
        model.isEpisodePageConfirmed = false
        await model.loadEpisodeFavorite(contentId: "list-favourite")
        XCTAssertNil(model.episodeFavoriteStates["list-favourite"], "a kept list isn't an answer")

        model.isEpisodePageConfirmed = true
        await model.loadEpisodeFavorite(contentId: "list-favourite")
        XCTAssertEqual(model.episodeFavoriteStates["list-favourite"], false)
        try list(#","isFavorite":true"#)
        model.pageReadStarts[1] = .now
        await model.loadEpisodeFavorite(contentId: "list-favourite")
        XCTAssertEqual(model.episodeFavoriteStates["list-favourite"], true, "a newer list replaces the last answer")

        let saved = await model.setEpisodeFavorite(contentId: "list-favourite", isFavorite: false) { _, _ in }
        XCTAssertTrue(saved)
        await model.loadEpisodeFavorite(contentId: "list-favourite")
        XCTAssertEqual(model.episodeFavoriteStates["list-favourite"], false, "the edit made here wins")

        // Changed again on another device, and the season read since.
        model.pageReadStarts[1] = .now
        await model.loadEpisodeFavorite(contentId: "list-favourite")
        XCTAssertEqual(model.episodeFavoriteStates["list-favourite"], true, "a newer read replaces the edit")
    }

    /// A second change waits for the first. If the profile is switched
    /// meanwhile, it must not be saved to the new one's favourites.
    func testAQueuedFavouriteIsDroppedWhenTheProfileChanges() async {
        let model = ItemDetailViewModel()
        var profile = "first", saves: [Bool] = []
        let (gate, release) = AsyncStream.makeStream(of: Void.self)
        let add = model.queueEpisodeFavorite(contentId: "queued", isFavorite: true, currentScope: { profile }) { _, value, _ in
            saves.append(value)
            for await _ in gate { break }
        }
        while saves.isEmpty { await Task.yield() }
        let remove = model.queueEpisodeFavorite(contentId: "queued", isFavorite: false, currentScope: { profile }) { _, value, _ in
            saves.append(value)
        }
        profile = "second"
        release.yield()
        _ = await add.value
        let removed = await remove.value
        XCTAssertFalse(removed)
        XCTAssertEqual(saves, [true])
    }

    /// Jellyfin can list the version Continue Watching opened in place of the
    /// one its favourites hold, with a flag of its own.
    func testAJellyfinResumeVersionAsksForItsFavourite() async throws {
        var requests = ItemDetailRequests.live
        requests.isFavorite = { _ in true }
        let model = ItemDetailViewModel(requests: requests)
        model.episodes = [try JSONDecoder().decode(EpisodeListItem.self, from: Data(
            #"{"contentId":"other-version","seasonNumber":1,"episodeNumber":1,"isFavorite":false}"#.utf8
        ))]
        model.isEpisodePageConfirmed = true
        model.jellyfinResumeEpisode = ("other-version", 1)
        await model.loadEpisodeFavorite(contentId: "other-version")
        XCTAssertEqual(model.episodeFavoriteStates["other-version"], true)
    }

    /// A tapped row scrolls by a height worked out before it opens. Too tall
    /// moves rows that already fit, and too short leaves the end off screen.
    func testAnOpenRowsHeightIsKnownBeforeItOpens() throws {
        let long = String(repeating: "A long summary that runs over several lines. ", count: 12)
        for overview in [nil, "One line.", "A summary that needs two lines on a phone, or three with larger text.", long] as [String?] {
            for size in [DynamicTypeSize.large, .xxxLarge, .accessibility3] {
                for width in [CGFloat(338), 370, 656] {
                    let text = overview.map { #","overview":"\#($0)""# } ?? ""
                    let episode = try JSONDecoder().decode(EpisodeListItem.self, from: Data(
                        #"{"contentId":"e","seasonNumber":2,"episodeNumber":4,"title":"Title","airDate":"2025-02-06","runtime":54\#(text)}"#.utf8
                    ))
                    let card = MobileDetailListEpisodeCard(
                        episode: episode, width: width, showsTitle: false, resumePosition: nil, runtime: 54,
                        isFavorite: nil, onPlay: { _ in }, onSetFavorite: { _ in }
                    )
                    .environment(\.mobileEpisodeWatchedAction, { _, _ in true })
                    .environment(\.dynamicTypeSize, size)
                    .padding(.bottom, MobileDetailListEpisodeCard.bottomSpace)
                    let real = UIHostingController(rootView: card)
                        .sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height
                    let expected = MobileDetailListEpisodeCard.openHeight(
                        episode, width: width, facts: MobileDetailListEpisodeCard.facts(episode, resume: nil, runtime: 54),
                        dynamicTypeSize: size
                    )
                    XCTAssertEqual(expected, real, accuracy: 6, "\(overview?.count ?? 0) letters, \(size), \(width) wide")
                }
            }
        }
    }

    /// How wide a page comes out with the list on it, laid out for real.
    private func pageWidth(in size: CGSize, metrics: MobileDetailListMetrics) throws -> CGFloat {
        let detail = try JSONDecoder().decode(ItemDetail.self, from: Data(#"{"contentId":"series","type":"series","title":"Series"}"#.utf8))
        let episodes = try (1...3).map { number in
            try JSONDecoder().decode(EpisodeListItem.self, from: Data(
                #"{"contentId":"e\#(number)","seasonNumber":1,"episodeNumber":\#(number),"title":"An episode with a name long enough to need two lines","runtime":54}"#.utf8
            ))
        }
        var measured = CGSize.zero
        let root = ScrollView {
            VStack {
                MobileDetailList(
                    detail: detail, contentId: "series", scroller: MobileDetailListScroller(),
                    scrollState: PhoneDetailScrollState(), similarTitles: MobileSimilarTitles(),
                    version: nil, runtime: nil, tmdbScore: nil,
                    navigation: MobileDetailNavigation(openPerson: { _ in }, openItem: { _ in }),
                    loadsTrailers: false
                ) {
                    MobileDetailListEpisodes(
                        seasons: [], selectedSeason: nil, episodes: episodes, isLoading: false, currentEpisodeId: "e1",
                        resumePosition: nil, favorites: [:], onSelectSeason: { _ in }, onSelectEpisode: { _ in }, onPlay: { _, _ in },
                        onSetFavorite: { _, _ in }, onRetry: nil
                    )
                }
            }
            .coordinateSpace(.named(MobileDetailListSpace.content))
            .background {
                GeometryReader { proxy in
                    Color.clear.onChange(of: proxy.size, initial: true) { _, size in measured = size }
                }
            }
        }
        .coordinateSpace(.named(MobileDetailListSpace.scroll))
        .environment(\.mobileDetailListMetrics, metrics)
        let host = UIHostingController(rootView: root)
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        host.view.layoutIfNeeded()
        // The chosen episode opens in an update of its own, and a closed list
        // would pass without testing anything. Three closed rows and the tabs
        // come to about 240 points, and an open picture adds over 140 more.
        let isOpen = { metrics.isSplit(.large) || measured.height > 320 }
        let deadline = Date().addingTimeInterval(10)
        while !isOpen(), Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            host.view.layoutIfNeeded()
        }
        XCTAssertTrue(isOpen(), "the chosen episode never opened: \(measured)")
        return measured.width
    }
}
#endif
