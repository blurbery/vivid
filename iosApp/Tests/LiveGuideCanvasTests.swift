import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Live's drawn guide, shared by Apple TV, iPad and the open iPhone Duo:
/// where things sit, and that the clock moving on never draws a row again.
@MainActor
final class LiveGuideCanvasTests: XCTestCase {
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let metrics = LiveGuideMetrics.television

    private func film(_ id: String) -> LiveTitle {
        LiveTitle(id: id, kind: .movie, title: id.capitalized)
    }

    /// Titles back to back from ten minutes before `start`.
    private func programmes(_ channel: String, _ names: [String], minutes: [Int]) -> [LiveProgramme] {
        var time = start.addingTimeInterval(-600)
        var list: [LiveProgramme] = []
        for (name, length) in zip(names, minutes) {
            let end = time.addingTimeInterval(Double(length) * 60)
            list.append(LiveProgramme(channelID: channel, start: time, end: end, title: film(name), episode: nil))
            time = end
        }
        return list
    }

    private func row(_ channel: String, _ names: [String], minutes: [Int], revision: Int = 0) -> LiveGuideRow {
        LiveGuideRow(id: channel, name: channel.capitalized, status: .ready,
                     programmes: programmes(channel, names, minutes: minutes), revision: revision)
    }

    private func canvas(_ rows: [LiveGuideRow], showsAdd: Bool = true) -> LiveGuideCanvas {
        let canvas = LiveGuideCanvas(metrics: metrics)
        canvas.frame = CGRect(x: 0, y: 0, width: 1860, height: 582)
        canvas.apply(rows: rows, showsAdd: showsAdd, now: start)
        canvas.layoutIfNeeded()
        return canvas
    }

    private var twoRows: [LiveGuideRow] {
        [row("one", ["alpha", "beta", "gamma", "delta"], minutes: [60, 90, 120, 100]),
         row("two", ["epsilon", "zeta", "eta"], minutes: [130, 45, 200])]
    }

    func testAppleTVSizesAreTheMockUps() {
        XCTAssertEqual(metrics.rowTop(0), 67)
        XCTAssertEqual(metrics.rowTop(2), 67 + 168)
        XCTAssertEqual(metrics.lineY, 42)
        XCTAssertEqual(metrics.channelFocusFrame, CGRect(x: 256, y: -1, width: 544, height: 86), "The channel's name is outside it")
        XCTAssertEqual(metrics.addFocusFrame, CGRect(x: 0, y: -1, width: 800, height: 86))
        XCTAssertEqual(metrics.blockFocusFrame(x: 100, width: 300), CGRect(x: 70, y: -1, width: 330, height: 86))
        XCTAssertEqual(metrics.timelineWidth, 28 * 60 * 5.5)
        XCTAssertEqual(LiveGuideMetrics.hours, LiveStore.hoursAhead)
        XCTAssertEqual(metrics.contentSize(rows: 6).height, 58 + 9 + 6 * 84 + 28)
    }

    func testPadAndDuoSizesFollowThePageWidth() {
        XCTAssertEqual(LiveGuideMetrics.pad(width: 1376).pinnedWidth, (1376 * 0.36 + 44).rounded())
        XCTAssertEqual(LiveGuideMetrics.pad(width: 1032).pinnedWidth, 480, "Room for a title on an upright iPad")
        XCTAssertEqual(LiveGuideMetrics.pad(width: 1376).pointsPerMinute, 4.6)
        XCTAssertEqual(LiveGuideMetrics.pad(width: 951).pointsPerMinute, 3.5)
        let duo = LiveGuideMetrics.duo(width: 951)
        XCTAssertEqual(duo.rowHeight, 60)
        XCTAssertEqual(duo.pinnedWidth, (951 * 0.41 + 60).rounded())
    }

    func testAPointFindsWhatIsUnderIt() {
        let canvas = canvas(twoRows)
        XCTAssertEqual(canvas.hit(at: CGPoint(x: 300, y: 20)), .clock)
        XCTAssertNil(canvas.hit(at: CGPoint(x: 1200, y: 20)))
        XCTAssertEqual(canvas.hit(at: CGPoint(x: 300, y: 67 + 40)), .channel("one"))
        XCTAssertEqual(canvas.hit(at: CGPoint(x: 300, y: 67 + 84 + 40)), .channel("two"))
        XCTAssertEqual(canvas.hit(at: CGPoint(x: 300, y: 67 + 168 + 40)), .add)
        XCTAssertNil(canvas.hit(at: CGPoint(x: 1200, y: 67 + 168 + 40)))
        // Beta starts 50 minutes after now on the first channel.
        let beta = twoRows[0].programmes[1]
        let x = metrics.pinnedWidth + 50 * metrics.pointsPerMinute + 20
        XCTAssertEqual(canvas.hit(at: CGPoint(x: x, y: 67 + 40)), .programme(beta))
        // Before it is only the wait until it starts.
        XCTAssertNil(canvas.hit(at: CGPoint(x: metrics.pinnedWidth + 100, y: 67 + 40)))
    }

    func testAScrolledGuideFindsLaterTitles() {
        let canvas = canvas(twoRows)
        canvas.setOffset(CGPoint(x: 400, y: 0), animated: false)
        let gamma = twoRows[0].programmes[2]
        // Gamma starts 140 minutes after now: 770 points along, 370 on screen.
        XCTAssertEqual(canvas.hit(at: CGPoint(x: metrics.pinnedWidth + 380, y: 67 + 40)), .programme(gamma))
    }

    func testTheFocusBoxSitsOnItsTarget() {
        let canvas = canvas(twoRows)
        XCTAssertEqual(canvas.frame(of: .channel("two")), CGRect(x: 256, y: 67 + 84 - 1, width: 544, height: 86))
        XCTAssertEqual(canvas.frame(of: .add), CGRect(x: 0, y: 67 + 168 - 1, width: 800, height: 86))
        let beta = twoRows[0].programmes[1]
        let frame = canvas.frame(of: .programme(beta.id))
        XCTAssertEqual(frame?.minX ?? 0, metrics.pinnedWidth + 50 * 5.5 - 30, accuracy: 0.6)
        // Level with the box on what's on now in the same row.
        let onNow = canvas.frame(of: .channel("one"))
        XCTAssertNotNil(onNow)
        XCTAssertEqual(frame?.minY, onNow?.minY)
        XCTAssertEqual(frame?.height, onNow?.height)
        XCTAssertNil(canvas.frame(of: .programme("one@1")))
    }

    /// A 21-minute episode is narrower than the design's narrowest title, and
    /// a series of them was a row of empty boxes.
    func testShortEpisodesKeepTheirWords() throws {
        let series = LiveTitle(id: "friends", kind: .series, title: "Friends")
        let channel = LiveSource.series(id: "friends").channelID
        func block(minutes: Int, on channel: String) throws -> LiveGuideBlock {
            let episode = LiveEpisode(id: "e2", seriesID: "friends", season: 1, number: 2, title: "The One with the Sonogram at the End", seconds: Double(minutes) * 60)
            let programme = LiveProgramme(channelID: channel, start: start, end: start.addingTimeInterval(Double(minutes) * 60),
                                          title: series, episode: episode)
            let block = LiveGuideBlock(mirrored: false)
            block.configure(programme, title: LiveGuideText.title(programme), start: 0,
                            length: CGFloat(minutes) * metrics.pointsPerMinute - metrics.gap, metrics: metrics, fonts: LiveGuideFonts(metrics))
            return block
        }
        let sitcom = try block(minutes: 21, on: channel)
        XCTAssertFalse(sitcom.words.isHidden)
        XCTAssertEqual(sitcom.words.layer.opacity, 1)
        XCTAssertLessThanOrEqual(sitcom.wordsWidth, sitcom.length)
        XCTAssertTrue(sitcom.words.subviews.contains { ($0 as? LiveGuideLabel)?.text == "S1:E2" })
        // Among other titles it goes by its series.
        XCTAssertTrue(try block(minutes: 21, on: "studio").words.subviews.contains { ($0 as? LiveGuideLabel)?.text == "Friends" })
        // Too short for its time: a line until the box is on it, which then
        // holds its words.
        let cartoon = try block(minutes: 7, on: channel)
        XCTAssertEqual(cartoon.words.layer.opacity, 0)
        XCTAssertGreaterThan(cartoon.focusLength, cartoon.wordsWidth)
        cartoon.setFocused(true, animated: false)
        XCTAssertEqual(cartoon.words.layer.opacity, 1)
        cartoon.setFocused(false, animated: false)
        XCTAssertEqual(cartoon.words.layer.opacity, 0)
    }

    func testARowMovesOnWhenItsTitleEnds() {
        let canvas = canvas(twoRows)
        var handed: [String] = []
        canvas.onHandover = { handed.append($0) }
        XCTAssertEqual(canvas.currentProgramme("one")?.title.id, "alpha")
        canvas.tick(start.addingTimeInterval(49 * 60))
        XCTAssertEqual(canvas.currentProgramme("one")?.title.id, "alpha")
        XCTAssertTrue(handed.isEmpty)
        canvas.tick(start.addingTimeInterval(50 * 60 + 1))
        XCTAssertEqual(canvas.currentProgramme("one")?.title.id, "beta")
        XCTAssertEqual(canvas.currentProgramme("two")?.title.id, "epsilon")
        XCTAssertEqual(handed, ["one"])
        // What was a later title is what's on now, so it left the evening.
        XCTAssertNil(canvas.frame(of: .programme(twoRows[0].programmes[1].id)))
    }

    func testTheSameTimetableLaterKeepsWhatIsDrawn() {
        let canvas = canvas(twoRows)
        let drawn = canvas.row("one")?.blocks ?? [:]
        XCTAssertFalse(drawn.isEmpty)
        // A minute on, asked for again: one more title has come within
        // reach at the far end, and nothing else changed.
        var next = twoRows
        let last = next[0].programmes[3]
        next[0].programmes.append(LiveProgramme(channelID: "one", start: last.end, end: last.end.addingTimeInterval(3600),
                                                title: film("omega"), episode: nil))
        canvas.apply(rows: next, showsAdd: true, now: start.addingTimeInterval(60))
        let after = canvas.row("one")?.blocks ?? [:]
        for (key, block) in drawn {
            XCTAssertTrue(after[key] === block, "A title that was drawn was drawn again")
        }
    }

    /// The channel that's playing runs at times of its own. Its next title
    /// steps in once, the evening stands still, and the box can still go to
    /// a title that has moved.
    func testAPlayingChannelFollowsWhatIsReallyOn() throws {
        let canvas = canvas(twoRows)
        var handed: [String] = []
        canvas.onHandover = { if $0 == "one" { handed.append($0) } }
        let listed = twoRows[0].programmes
        let drawn = canvas.row("one")?.blocks ?? [:]
        func play(_ programmes: [LiveProgramme], at minutes: Double) {
            var rows = twoRows
            rows[0].programmes = programmes
            canvas.apply(rows: rows, showsAdd: true, now: start.addingTimeInterval(minutes * 60))
        }
        func time(_ minutes: Double) -> Date { start.addingTimeInterval(minutes * 60) }

        // Alpha's file is four minutes short, then beta follows early.
        let alpha = listed[0].airing(from: listed[0].start, to: time(46))
        play([alpha] + listed.dropFirst(), at: 1)
        canvas.tick(time(46.1))
        XCTAssertEqual(canvas.currentProgramme("one")?.title.id, "beta")
        XCTAssertEqual(handed, ["one"])
        play([listed[1].airing(from: time(46.05), to: time(136.05))] + listed.dropFirst(2), at: 46.2)
        XCTAssertEqual(handed, ["one"], "the same title at other times is no new title")
        for (key, block) in canvas.row("one")?.blocks ?? [:] where drawn[key] != nil {
            XCTAssertTrue(drawn[key] === block, "A title that was drawn was drawn again")
        }
        XCTAssertNil(canvas.frame(of: .programme(listed[1].id)), "it's on now, not later as well")

        // Beta runs late, and gamma waits for it.
        let beta = listed[1].airing(from: time(46.05), to: time(150))
        let gamma = listed[2].airing(from: time(150), to: listed[2].end)
        play([beta, gamma, listed[3]], at: 145)
        XCTAssertEqual(canvas.currentProgramme("one")?.title.id, "beta", "past its listed end, it's still on")
        XCTAssertEqual(canvas.locate(gamma.id)?.index, 1)
        XCTAssertNotNil(canvas.frame(of: .programme(gamma.id)))
        XCTAssertEqual(handed, ["one"])
        canvas.tick(time(150.1))
        XCTAssertEqual(canvas.currentProgramme("one")?.title.id, "gamma")
        XCTAssertEqual(handed, ["one", "one"])
    }

    func testAComingBackHoursLaterShowsThePresent() {
        let canvas = canvas(twoRows)
        var handed: [String] = []
        canvas.onHandover = { handed.append($0) }
        canvas.setFocus(.programme(twoRows[0].programmes[1].id), animated: false)
        // Three hours on, the rows asked for again from then.
        let later = start.addingTimeInterval(3 * 3600)
        let rows = twoRows.map { row -> LiveGuideRow in
            var row = row
            row.programmes = row.programmes.filter { $0.end > later }
            return row
        }
        canvas.apply(rows: rows, showsAdd: true, now: later)
        XCTAssertEqual(canvas.currentProgramme("one")?.title.id, "gamma")
        XCTAssertEqual(canvas.currentProgramme("two")?.title.id, "eta")
        XCTAssertEqual(Set(handed), ["one", "two"])
        // The title the box was on has been and gone.
        XCTAssertNil(canvas.frame(of: .programme(twoRows[0].programmes[1].id)))
    }

    func testANewTimetableIsDrawnAgain() {
        let canvas = canvas(twoRows)
        let spot = CGPoint(x: metrics.pinnedWidth + 50 * metrics.pointsPerMinute + 20, y: 67 + 40)
        guard case .programme(let before)? = canvas.hit(at: spot) else { return XCTFail("Nothing under the point") }
        XCTAssertEqual(before.title.id, "beta")
        // Shuffled again: another title starts at the same time.
        var next = twoRows
        next[0] = row("one", ["alpha", "delta", "beta", "gamma"], minutes: [60, 90, 120, 100], revision: 1)
        canvas.apply(rows: next, showsAdd: true, now: start)
        guard case .programme(let after)? = canvas.hit(at: spot) else { return XCTFail("Nothing under the point") }
        XCTAssertEqual(after.title.id, "delta")
        XCTAssertEqual(canvas.row("one")?.blocks.count, 3)
    }

    func testWordsCanBeDrawnAgainWithoutMovingAnything() {
        let canvas = canvas(twoRows)
        let beta = twoRows[0].programmes[1]
        canvas.setFocus(.programme(beta.id), animated: false)
        let frame = canvas.frame(of: .programme(beta.id))
        // A page that hides spoilers changes what titles may say.
        canvas.titleFor = { _ in "Episode 1" }
        canvas.redrawWords()
        XCTAssertEqual(canvas.row("one")?.cell.titleLabel.text, "Episode 1")
        XCTAssertEqual(canvas.focus, .programme(beta.id))
        XCTAssertEqual(canvas.frame(of: .programme(beta.id)), frame)
        XCTAssertEqual(canvas.currentProgramme("one")?.title.id, "alpha")
    }

    func testAnotherTimeZoneRewritesEveryTimeWhereItIs() {
        let old = NSTimeZone.default
        defer { NSTimeZone.default = old }
        NSTimeZone.default = TimeZone(identifier: "Australia/Sydney")!
        let canvas = canvas(twoRows)
        func words() -> [String] {
            canvas.marksContainer.subviews.compactMap { $0 as? UILabel }.sorted { $0.layer.position.x < $1.layer.position.x }
                .map { $0.attributedText?.string ?? "" }
        }
        func places() -> [CGFloat] { canvas.marksContainer.subviews.map(\.frame.minX).sorted() }
        let before = words()
        let were = places()
        XCTAssertFalse(before.isEmpty)
        // Whole hours apart, so the marks keep their places.
        NSTimeZone.default = TimeZone(identifier: "Asia/Tokyo")!
        canvas.redrawTimes()
        XCTAssertNotEqual(words(), before)
        XCTAssertEqual(places(), were)
    }

    func testTheGuideCanBeDrawnRightToLeft() {
        let canvas = LiveGuideCanvas(metrics: metrics, mirrored: true)
        canvas.frame = CGRect(x: 0, y: 0, width: 1860, height: 582)
        canvas.apply(rows: twoRows, showsAdd: true, now: start)
        canvas.layoutIfNeeded()
        // The names are on the right, and the evening runs to the left.
        XCTAssertEqual(canvas.hit(at: CGPoint(x: 1860 - 300, y: 67 + 40)), .channel("one"))
        let beta = twoRows[0].programmes[1]
        let x = 1860 - (metrics.pinnedWidth + 50 * metrics.pointsPerMinute + 20)
        XCTAssertEqual(canvas.hit(at: CGPoint(x: x, y: 67 + 40)), .programme(beta))
        XCTAssertEqual(canvas.frame(of: .channel("two")), CGRect(x: 1860 - 800, y: 67 + 84 - 1, width: 544, height: 86))
    }

    func testTimetablesAreComparedWhereTheyOverlap() {
        let whole = programmes("one", ["alpha", "beta", "gamma", "delta"], minutes: [60, 90, 120, 100])
        XCTAssertTrue(LiveGuideCanvas.isSameTimetable(whole, Array(whole.dropFirst())))
        XCTAssertTrue(LiveGuideCanvas.isSameTimetable(Array(whole.dropLast()), Array(whole.dropFirst())))
        XCTAssertTrue(LiveGuideCanvas.isSameTimetable(whole, []))
        let other = programmes("one", ["alpha", "delta", "gamma", "beta"], minutes: [60, 90, 120, 100])
        XCTAssertFalse(LiveGuideCanvas.isSameTimetable(whole, other))
    }

    func testOnlyTitlesNearTheScreenAreDrawn() {
        let names = (0..<60).map { "title\($0)" }
        let canvas = canvas([row("one", names, minutes: Array(repeating: 30, count: 60))])
        let near = canvas.row("one")?.blocks.count ?? 0
        // The screen shows about three and a quarter hours of half-hour
        // titles, with a screen kept ready either side: a little over six
        // hours of them from now, and under ten further along.
        XCTAssertGreaterThan(near, 5)
        XCTAssertLessThan(near, 16)
        canvas.setOffset(CGPoint(x: 4000, y: 0), animated: false)
        let further = canvas.row("one")?.blocks.count ?? 0
        XCTAssertGreaterThan(further, 12)
        XCTAssertLessThan(further, 24)
    }

    func testAChannelWithNothingToShowSaysWhy() {
        XCTAssertNil(LiveGuideText.message(for: .ready))
        for status in [LiveStore.Status.loading, .failed, .unavailable, .allWatched, .empty] {
            XCTAssertFalse(LiveGuideText.message(for: status)?.isEmpty ?? true)
        }
        let canvas = canvas([LiveGuideRow(id: "one", name: "One", status: .failed, programmes: [])])
        XCTAssertNil(canvas.currentProgramme("one"))
        XCTAssertEqual(canvas.hit(at: CGPoint(x: 300, y: 67 + 40)), .channel("one"))
    }

    func testGuideWords() {
        XCTAssertEqual(LiveGuideText.length(minutes: 28), String(localized: "\(28)m"))
        XCTAssertEqual(LiveGuideText.length(minutes: 120), String(localized: "\(2)h"))
        XCTAssertEqual(LiveGuideText.length(minutes: 128), String(localized: "\(2)h \(8)m"))
        let on = twoRows[0].programmes[0]
        XCTAssertEqual(LiveGuideText.minutesLeft(on, at: start), 50)
        XCTAssertEqual(LiveGuideText.minutesLeft(on, at: start.addingTimeInterval(30)), 50)
        XCTAssertEqual(LiveGuideText.minutesLeft(on, at: start.addingTimeInterval(61)), 49)
        let series = LiveTitle(id: "show", kind: .series, title: "Show")
        let episode = LiveEpisode(id: "e1", seriesID: "show", season: 4, number: 8, title: "Finale")
        let own = LiveProgramme(channelID: LiveSource.series(id: "show").channelID, start: start, end: start.addingTimeInterval(60),
                                title: series, episode: episode)
        let mixed = LiveProgramme(channelID: "collection.regular.box", start: start, end: start.addingTimeInterval(60),
                                  title: series, episode: episode)
        XCTAssertEqual(LiveGuideText.title(own), "Finale")
        XCTAssertEqual(LiveGuideText.title(mixed), "Show")
        XCTAssertTrue(LiveGuideText.detail(mixed).hasSuffix("Finale"))
    }
}
