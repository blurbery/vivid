import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// A playlist's drawn guide: where things sit, that only the rows near the
/// screen exist however long the list is, and that the clock moving on draws
/// nothing twice.
@MainActor
final class LivePlaylistGuideCanvasTests: XCTestCase {
    private typealias Focus = LivePlaylistGuideFocus

    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let metrics = LivePlaylistGuideMetrics.television
    /// How many rows' titles were asked for.
    private var reads = 0

    private func programme(_ channel: String, _ name: String, _ from: Int, _ to: Int, isFiller: Bool = false) -> LiveProgramme {
        LiveProgramme(channelID: channel, start: start.addingTimeInterval(Double(from) * 60), end: start.addingTimeInterval(Double(to) * 60),
                      title: LiveTitle(id: name, kind: .movie, title: name), episode: nil, isFiller: isFiller)
    }

    /// Ten minutes in, then half hours to the guide's end.
    private func halfHours(_ channel: String) -> [LiveProgramme] {
        (0..<56).map { programme(channel, "\(channel) \($0)", $0 * 30 - 10, $0 * 30 + 20) }
    }

    private func items(_ count: Int) -> [LivePlaylistGuideItem] {
        (0..<count).map { LivePlaylistGuideItem(id: "c\($0)", name: "AU: CHANNEL \($0)") }
    }

    private func canvas(_ items: [LivePlaylistGuideItem], rows: [String: LivePlaylistGuideRow]? = nil,
                        size: CGSize = CGSize(width: 1860, height: 582)) -> LivePlaylistGuideCanvas {
        let canvas = LivePlaylistGuideCanvas(metrics: metrics, mirrored: false, logos: LiveChannelLogos(read: { _ in throw URLError(.badURL) }))
        canvas.frame = CGRect(origin: .zero, size: size)
        canvas.read = { [weak self] item, _ in
            self?.reads += 1
            if let rows { return rows[item.id] ?? LivePlaylistGuideRow(state: .listed) }
            return LivePlaylistGuideRow(state: .listed, programmes: self?.halfHours(item.id) ?? [])
        }
        canvas.apply(LivePlaylistGuideList(items: items), now: start)
        canvas.layoutIfNeeded()
        return canvas
    }

    // MARK: Sizes

    /// One box: as tall as the one around a later title, at the same height.
    func testTheBoxIsTheShippedOne() throws {
        let shipped = LiveGuideMetrics.television
        XCTAssertEqual(metrics.channelBox, CGRect(x: 164, y: -1, width: 440, height: 86))
        XCTAssertEqual(metrics.channelBox.height, shipped.blockFocusFrame(x: 0, width: 10).height)
        XCTAssertEqual(metrics.channelBox.height, shipped.channelFocusFrame.height)
        XCTAssertEqual(metrics.guide.rowHeight, shipped.rowHeight)
        XCTAssertEqual(metrics.guide.lineY, shipped.lineY)
        XCTAssertEqual(metrics.guide.pointsPerMinute, shipped.pointsPerMinute)
        // A logo stands in the middle of its tile, which is as tall as the
        // row less a margin.
        XCTAssertEqual(metrics.logoFrame, CGRect(x: 44, y: 17, width: 96, height: 50))
        XCTAssertEqual(metrics.tileFrame, CGRect(x: 30, y: 8, width: 124, height: 68))
        XCTAssertLessThan(try XCTUnwrap(metrics.tileFrame).maxX, metrics.channelBox.minX, "The focus box starts clear of the tile")
        // The focus box takes in the tile, as far outside it at its end as
        // above and below, and the channel that's playing has the same
        // shape, so the two sit exactly together.
        XCTAssertEqual(metrics.channelFocusBox, CGRect(x: 21, y: -1, width: 583, height: 86))
        XCTAssertEqual(metrics.playingFrame, metrics.channelFocusBox)
        XCTAssertEqual(metrics.playingRadius, 30)
        // With no focus box, on iPad and the open iPhone Duo, it's the row's
        // whole left side, round the tile too.
        let open = LivePlaylistGuideMetrics.duo(width: 951)
        XCTAssertLessThan(open.playingFrame.minX, try XCTUnwrap(open.tileFrame).minX)
        XCTAssertEqual(open.tileFrame, CGRect(x: 24, y: 7, width: 66, height: 46))
        XCTAssertEqual(open.channelFocusBox, open.channelBox)
        XCTAssertEqual(metrics.wordsX, 194)

        let pad = LivePlaylistGuideMetrics.pad(width: 1376)
        XCTAssertEqual(pad.channelBox, CGRect(x: 110, y: 3, width: 306, height: 62))
        XCTAssertEqual(pad.guide.rowHeight, LiveGuideMetrics.pad(width: 1376).rowHeight)
        let duo = LivePlaylistGuideMetrics.duo(width: 951)
        XCTAssertEqual(duo.channelBox, CGRect(x: 86, y: 3, width: 258, height: 54))
        XCTAssertEqual(duo.guide.rowHeight, 60)
        // Vivid's own channels have taken these rows, so the two guides are
        // one size.
        XCTAssertEqual(LiveGuideMetrics.television.pinnedWidth, 618)
    }

    func testTheNameStandsOverWhatsOnAndLinesUpWithALaterTitle() throws {
        let canvas = canvas(items(3))
        let cell = try XCTUnwrap(canvas.near[0]).cell
        XCTAssertEqual(cell.nameLabel.text, "AU: CHANNEL 0")
        XCTAssertEqual(cell.titleLabel.text, "c0 0")
        XCTAssertEqual(cell.nameLabel.frame.maxY, cell.titleLabel.frame.minY, accuracy: 0.01)
        XCTAssertEqual(cell.nameLabel.frame.minX, 194, accuracy: 0.01)
        let long = LivePlaylistGuideItem(id: "long", name: String(repeating: "WORDS ", count: 30))
        let row = self.canvas([long], rows: ["long": .init(state: .listed, programmes: [programme("long", long.name, -5, 60)])]).near[0]
        for label in [row?.cell.nameLabel, row?.cell.titleLabel] {
            XCTAssertLessThanOrEqual(try XCTUnwrap(label).frame.maxX, metrics.channelBox.maxX - metrics.guide.inset * 0.75 + 0.01)
        }
    }

    // MARK: 50,000 channels

    func testOnlyRowsNearTheScreenExist() {
        let canvas = canvas(items(50_000))
        // Seven on screen and the next one, then a screen below once there's
        // time for it.
        XCTAssertEqual(canvas.rowsOnScreen, 0..<7)
        XCTAssertLessThanOrEqual(canvas.load.rows, 8)
        XCTAssertEqual(reads, canvas.load.rows)
        canvas.fillNow()
        XCTAssertEqual(canvas.load.rows, 13)
        XCTAssertEqual(reads, 13)
        XCTAssertGreaterThan(canvas.near[12]?.blocks.count ?? 0, 7)
        canvas.fillNow()
        XCTAssertEqual(reads, 13)

        for row in [40, 2_000, 24_999, 49_990, 3, 49_999, 0] {
            canvas.setOffset(CGPoint(x: 0, y: CGFloat(row) * 84), animated: false)
            canvas.fillNow()
            XCTAssertLessThanOrEqual(canvas.load.rows, 21, "at \(row)")
            // Everything taken away is used again.
            XCTAssertLessThanOrEqual(canvas.load.rows + canvas.load.idleRows, 42, "at \(row)")
            for index in canvas.rowsOnScreen { XCTAssertEqual(canvas.near[index]?.item.id, "c\(index)") }
        }
    }

    /// Opening costs the same for 50,000 channels as for a hundred.
    func testOpeningAsksForNoMoreThanTheScreenShows() {
        _ = canvas(items(100))
        let few = reads
        reads = 0
        _ = canvas(items(50_000))
        XCTAssertEqual(reads, few)
    }

    func testRowsAreUsedAgainAsItMoves() throws {
        let canvas = canvas(items(50_000))
        var cells = Set(canvas.near.values.map { ObjectIdentifier($0.cell) })
        for step in 1...400 {
            canvas.setOffset(CGPoint(x: 0, y: CGFloat(step) * 84), animated: false, isMoving: step < 400)
            cells.formUnion(canvas.near.values.map { ObjectIdentifier($0.cell) })
        }
        XCTAssertLessThanOrEqual(cells.count, 24)
        let row = try XCTUnwrap(canvas.near[400])
        XCTAssertEqual(row.cell.nameLabel.text, "AU: CHANNEL 400")
        XCTAssertFalse(row.cell.isHidden)
        XCTAssertFalse(row.cell.isLit)
    }

    /// 50,000 rows down a layer would lose whole pixels, so rows are placed
    /// from one nearby.
    func testRowsAreNeverPlacedFarAway() throws {
        let canvas = canvas(items(50_000))
        canvas.setOffset(CGPoint(x: 0, y: 49_000 * 84), animated: false)
        let row = try XCTUnwrap(canvas.near[49_000])
        XCTAssertLessThan(abs(row.cell.layer.position.y), 100_000)
        let frame = row.cell.convert(row.cell.bounds, to: canvas)
        XCTAssertEqual(frame.minY, 58 + 9, accuracy: 0.01)
        XCTAssertEqual(canvas.rowFrame(49_000).minY, frame.minY, accuracy: 0.01)
    }

    /// While it moves, only what's on the way is made, and the page is told.
    func testNothingBeyondTheScreenIsMadeWhileItMoves() {
        let canvas = canvas(items(50_000))
        var told: [(Int, Bool)] = []
        canvas.onShowing = { ids, isMoving in told.append((ids.count, isMoving)) }
        reads = 0
        canvas.setOffset(CGPoint(x: 0, y: 20_000 * 84), animated: false, isMoving: true)
        XCTAssertLessThanOrEqual(reads, 10)
        XCTAssertEqual(told.map(\.1), [true])
        canvas.setOffset(CGPoint(x: 0, y: 20_000 * 84), animated: false)
        XCTAssertEqual(told.map(\.1), [true, false])
        XCTAssertLessThanOrEqual(reads, 10)
    }

    // MARK: Time

    func testTheClockMovingOnDrawsNothingAgain() throws {
        let canvas = canvas(items(20))
        let before = Set(try XCTUnwrap(canvas.near[0]).blocks.values.map(ObjectIdentifier.init))
        reads = 0
        for second in 1...59 { canvas.tick(start.addingTimeInterval(Double(second))) }
        XCTAssertEqual(reads, 0)
        canvas.tick(start.addingTimeInterval(61))
        XCTAssertEqual(reads, canvas.load.rows)
        let after = Set(try XCTUnwrap(canvas.near[0]).blocks.values.map(ObjectIdentifier.init))
        XCTAssertTrue(before.isSubset(of: after))
    }

    func testATitleThatEndsHandsOver() throws {
        let canvas = canvas(items(3))
        var handed: [String] = []
        canvas.onHandover = { handed.append($0) }
        let next = try XCTUnwrap(canvas.data(at: 0)).programmes[1]
        canvas.setFocus(.programme(next, row: 0), animated: false)
        XCTAssertEqual(canvas.shownFocus?.programmeID, next.id)
        canvas.tick(start.addingTimeInterval(20 * 60 + 1))
        XCTAssertEqual(Set(handed), ["c0", "c1", "c2"])
        XCTAssertEqual(canvas.near[0]?.cell.titleLabel.text, "c0 1")
        XCTAssertNil(canvas.near[0]?.blocks.values.first { $0.programmeID == next.id })
        // The page moves the box on; it never stays on a title that's gone.
        XCTAssertNil(canvas.shownFocus)
    }

    // MARK: Rows with nothing on

    func testNoGuideGapsAndHeadings() throws {
        let items = [
            LivePlaylistGuideItem(id: "none", name: "None"),
            LivePlaylistGuideItem(id: "gap", name: "Gap"),
            LivePlaylistGuideItem(id: "h", name: "##### SPORT #####", kind: .heading),
            LivePlaylistGuideItem(id: "wait", name: "Waiting")
        ]
        let filler = (0..<5).map { programme("none", "None", $0 * 60, $0 * 60 + 60, isFiller: true) }
        let gap = [programme("gap", "On now", -10, 30), programme("gap", "Gap", 30, 90, isFiller: true), programme("gap", "Later", 90, 120)]
        let canvas = canvas(items, rows: [
            "none": .init(state: .listed, programmes: filler), "gap": .init(state: .listed, programmes: gap), "wait": .init()
        ])
        let none = try XCTUnwrap(canvas.near[0])
        XCTAssertEqual(none.cell.titleLabel.text, String(localized: "No Guide"))
        XCTAssertTrue(none.wait.isHidden)
        XCTAssertTrue(none.blocks.isEmpty)
        // One dim line all the way.
        XCTAssertEqual(none.gaps.count, 1)
        XCTAssertGreaterThan(try XCTUnwrap(none.gaps.values.first).frame.width, 5_000)

        let row = try XCTUnwrap(canvas.near[1])
        XCTAssertEqual(row.blocks.count, 1)
        let line = try XCTUnwrap(row.gaps[gap[2].start.timeIntervalSinceReferenceDate])
        XCTAssertEqual(line.frame.minX, 30 * 5.5, accuracy: 0.5)
        XCTAssertEqual(line.frame.maxX, 90 * 5.5 - 12, accuracy: 0.5)

        let heading = try XCTUnwrap(canvas.near[2])
        XCTAssertEqual(heading.cell.nameLabel.text, "##### SPORT #####")
        XCTAssertTrue(heading.cell.titleLabel.isHidden)
        XCTAssertFalse(heading.cell.showsSymbol)
        XCTAssertTrue(heading.strip.isHidden)
        XCTAssertNil(canvas.hit(at: CGPoint(x: 300, y: 58 + 9 + 84 * 2 + 40)))
        // Nothing is said until its guide has been read.
        XCTAssertEqual(canvas.near[3]?.cell.titleLabel.text ?? "", "")
    }

    // MARK: An event in a channel's name

    /// "9 May 01:13 PM UTC", as a playlist writes a time.
    private func written(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .gmt
        formatter.dateFormat = "d MMM hh:mm a 'UTC'"
        return formatter.string(from: date)
    }

    /// One that can't be placed has its name in the row, as it could be on.
    func testAnEventWithNoTimeIsNamedInItsRow() throws {
        // A zone that isn't known, so there's no telling when it is.
        let began = written(start.addingTimeInterval(-3600)).replacingOccurrences(of: "UTC", with: "Atlantis")
        let names = ["Harbour AU 12: Cricket Mariners v Tides @ \(began)", "UFC 06: Prelims", "NBA 08: NO EVENT", "Harbour One"]
        let items = names.enumerated().map { LivePlaylistGuideItem(id: "c\($0.offset)", name: $0.element) }
        var rows: [String: LivePlaylistGuideRow] = [:]
        for item in items { rows[item.id] = LivePlaylistGuideRow(state: .listed, event: LiveEventReader(now: start).read(item.name)) }
        XCTAssertNil(rows["c3"]?.event, "A name that isn't written that way is left alone")
        let canvas = canvas(items, rows: rows)
        for (id, channel, title) in [("c0", "Harbour AU 12", "Cricket Mariners v Tides"), ("c1", "UFC 06", "Prelims")] {
            let row = try XCTUnwrap(canvas.row(id))
            XCTAssertEqual(row.cell.nameLabel.text, channel)
            XCTAssertEqual(row.cell.titleLabel.text, title)
            XCTAssertEqual(row.cell.titleLabel.layer.opacity, Float(LiveGuideTone.primary), accuracy: 0.001)
            XCTAssertNotEqual(row.cell.liveLabel?.isHidden, false, "Nobody can say it's live")
            // Nothing is placed at a time, and the dim line runs on.
            XCTAssertTrue(row.blocks.isEmpty)
            XCTAssertEqual(row.gaps.count, 1)
            XCTAssertTrue(row.wait.isHidden)
        }
        // No event: it says so.
        let none = try XCTUnwrap(canvas.row("c2"))
        XCTAssertEqual(none.cell.nameLabel.text, "NBA 08")
        XCTAssertEqual(none.cell.titleLabel.text, LiveEventText.none)
        XCTAssertEqual(none.cell.titleLabel.layer.opacity, Float(LiveGuideTone.secondary), accuracy: 0.001)
        // Any other channel is as it was.
        let plain = try XCTUnwrap(canvas.row("c3"))
        XCTAssertEqual(plain.cell.nameLabel.text, "Harbour One")
        XCTAssertNil(plain.cell.event)
        // Once it must be over, wherever it was, it's dim. The clock finds that
        // without the row being read again. One with no time is never over.
        let row = try XCTUnwrap(canvas.row("c0")), untimed = try XCTUnwrap(canvas.row("c1"))
        canvas.tick(start.addingTimeInterval(14 * 3600))
        XCTAssertEqual(row.cell.titleLabel.layer.opacity, Float(LiveGuideTone.primary), accuracy: 0.001)
        canvas.tick(start.addingTimeInterval(15 * 3600 + 61))
        XCTAssertEqual(row.cell.titleLabel.text, "Cricket Mariners v Tides")
        XCTAssertEqual(row.cell.titleLabel.layer.opacity, Float(LivePlaylistGuideCell.overTone), accuracy: 0.001)
        XCTAssertEqual(untimed.cell.titleLabel.layer.opacity, Float(LiveGuideTone.primary), accuracy: 0.001)
    }

    /// An event that's placed is a programme like any other: to come, on, and
    /// then over, as the clock goes by.
    func testAnEventIsInTheEveningAtItsTime() throws {
        func event(_ minutes: Double) throws -> (LivePlaylistGuideItem, LivePlaylistGuideRow) {
            let item = LivePlaylistGuideItem(id: "c\(Int(minutes))", name: "NBA 04: Reds vs. Blues @ \(written(start.addingTimeInterval(minutes * 60)))")
            let event = try XCTUnwrap(LiveEventReader(now: start).read(item.name)), from = try XCTUnwrap(event.start)
            var programme = LiveProgramme(channelID: item.id, start: from, end: try XCTUnwrap(event.ends),
                                          title: LiveTitle(id: item.id, kind: .movie, title: "Reds vs. Blues"), episode: nil)
            programme.eventChannel = event.channel
            return (item, LivePlaylistGuideRow(state: .listed, programmes: [programme], event: event))
        }
        let starts: [Double] = [-13, 47, 47 + 40 * 60]
        let all = try starts.map(event), ids = all.map(\.0.id)
        var rows = Dictionary(uniqueKeysWithValues: all.map { ($0.0.id, $0.1) })
        rows[ids[2]]?.programmes = []
        let canvas = canvas(all.map(\.0), rows: rows)
        let on = try XCTUnwrap(canvas.row(ids[0])), later = try XCTUnwrap(canvas.row(ids[1])), far = try XCTUnwrap(canvas.row(ids[2]))

        // On: its name, a mark after the channel's, and a line that fades
        // where it's guessed to end, with nothing said after that.
        XCTAssertEqual(on.cell.nameLabel.text, "NBA 04")
        XCTAssertEqual(on.cell.titleLabel.text, "Reds vs. Blues")
        XCTAssertEqual(on.cell.titleLabel.layer.opacity, Float(LiveGuideTone.primary), accuracy: 0.001)
        let live = try XCTUnwrap(on.cell.liveLabel)
        XCTAssertFalse(live.isHidden)
        XCTAssertEqual(live.attributedText?.string, LiveEventText.live)
        XCTAssertGreaterThan(live.frame.minX, on.cell.nameLabel.frame.maxX)
        XCTAssertNotNil(on.wait.colors)
        XCTAssertTrue(on.gaps.isEmpty)

        // To come: how long until it is, with its name at its time and the
        // dim line all the way along.
        XCTAssertEqual(later.cell.titleLabel.text, LiveEventText.wait(until: start.addingTimeInterval(47 * 60), at: start))
        XCTAssertEqual(later.cell.titleLabel.layer.opacity, Float(LiveGuideTone.secondary), accuracy: 0.001)
        XCTAssertNotEqual(later.cell.liveLabel?.isHidden, false)
        let block = try XCTUnwrap(later.blocks.values.first)
        XCTAssertEqual(block.start, canvas.place(of: try XCTUnwrap(rows[ids[1]]?.event?.start)), accuracy: 0.01)
        let after = try XCTUnwrap(later.gaps[.infinity])
        XCTAssertEqual(after.frame.minX, block.start + block.length, accuracy: 0.01)
        XCTAssertTrue(later.wait.isHidden)
        // Further off than the guide goes, its name has nowhere else to be.
        XCTAssertEqual(far.cell.titleLabel.text, "Reds vs. Blues")
        XCTAssertEqual(far.cell.titleLabel.layer.opacity, Float(LiveGuideTone.secondary), accuracy: 0.001)

        // The minutes count down, it starts, and it ends.
        canvas.tick(start.addingTimeInterval(61))
        XCTAssertEqual(later.cell.titleLabel.text, LiveEventText.wait(until: start.addingTimeInterval(47 * 60), at: start.addingTimeInterval(61)))
        canvas.tick(start.addingTimeInterval(47 * 60 + 1))
        XCTAssertEqual(later.cell.titleLabel.text, "Reds vs. Blues")
        XCTAssertEqual(later.cell.liveLabel?.isHidden, false)
        XCTAssertNil(later.gaps[.infinity])
        canvas.tick(start.addingTimeInterval((47 + 180) * 60 + 1))
        XCTAssertEqual(later.cell.titleLabel.text, "Reds vs. Blues")
        XCTAssertEqual(later.cell.titleLabel.layer.opacity, Float(LivePlaylistGuideCell.overTone), accuracy: 0.001)
        XCTAssertEqual(later.cell.liveLabel?.isHidden, true)
        XCTAssertTrue(later.wait.isHidden)
        XCTAssertNotNil(later.gaps[.infinity], "The dim line is back")
    }

    /// A row that's used again for another channel takes nothing with it.
    func testARowUsedAgainLosesItsEvent() throws {
        let event = LiveEventReader(now: start).read("UFC 06: Prelims")
        var items = items(60)
        items[0] = LivePlaylistGuideItem(id: "c0", name: "UFC 06: Prelims")
        let canvas = canvas(items, rows: ["c0": LivePlaylistGuideRow(state: .listed, event: event)])
        let cell = try XCTUnwrap(canvas.row("c0")).cell
        XCTAssertEqual(cell.nameLabel.text, "UFC 06")
        canvas.setOffset(CGPoint(x: 0, y: 84 * 40), animated: false)
        canvas.fillNow()
        XCTAssertNil(canvas.row("c0"))
        for row in canvas.near.values {
            XCTAssertNil(row.cell.event)
            XCTAssertEqual(row.cell.nameLabel.text, row.item.name)
        }
    }

    /// The mark is only for a channel whose past can be played. It makes one
    /// column however long the names are, and every one of them stops before it.
    func testTheMarkForAChannelsPast() throws {
        let event = try XCTUnwrap(LiveEventReader(now: start).read("NBA 04: Reds vs. Blues @ \(written(start.addingTimeInterval(-600)))"))
        var on = LiveProgramme(channelID: "c2", start: try XCTUnwrap(event.start), end: try XCTUnwrap(event.ends),
                               title: LiveTitle(id: "c2", kind: .movie, title: "Reds vs. Blues"), episode: nil)
        on.eventChannel = event.channel
        let items = ["Harbour One", String(repeating: "WORDS ", count: 30), "NBA 04", "Saltmarsh News"].enumerated()
            .map { LivePlaylistGuideItem(id: "c\($0.offset)", name: $0.element) }
        let canvas = canvas(items, rows: [
            "c0": LivePlaylistGuideRow(state: .listed, hasPast: true), "c1": LivePlaylistGuideRow(state: .listed, hasPast: true),
            "c2": LivePlaylistGuideRow(state: .listed, programmes: [on], event: event, hasPast: true), "c3": LivePlaylistGuideRow(state: .listed)
        ])
        let cells = try ["c0", "c1", "c2"].map { try XCTUnwrap(canvas.row($0)).cell }, marks = try cells.map { try XCTUnwrap($0.pastMark) }
        for (cell, mark) in zip(cells, marks) {
            XCTAssertFalse(mark.isHidden)
            XCTAssertEqual(mark.frame.maxX, metrics.wordsX + metrics.wordsWidth, accuracy: 0.01)
            XCTAssertEqual(mark.frame.midY, cell.nameLabel.frame.midY, accuracy: 0.5)
            XCTAssertLessThan(cell.nameLabel.frame.maxX, mark.frame.minX)
            XCTAssertEqual(mark.layer.opacity, cell.nameLabel.layer.opacity)
        }
        // LIVE stays right after the name, and a name that plays is cut sooner.
        let live = try XCTUnwrap(cells[2].liveLabel)
        XCTAssertEqual(live.frame.minX - cells[2].nameLabel.frame.maxX, metrics.guide.nameSize * 0.45, accuracy: 0.5)
        XCTAssertLessThan(live.frame.maxX, marks[2].frame.minX)
        canvas.tunedChannelID = "c1"
        XCTAssertEqual(marks[1].layer.opacity, Float(LiveGuideTone.primary), accuracy: 0.001)
        XCTAssertEqual(marks[1].frame.maxX, marks[0].frame.maxX, accuracy: 0.01)
        // Nothing is made for a channel that keeps none.
        XCTAssertNil(try XCTUnwrap(canvas.row("c3")).cell.pastMark)
        // Edit Order's grip stands there.
        canvas.setEditing(.init(lifted: nil), animated: false)
        XCTAssertTrue(marks.allSatisfy(\.isHidden))
        canvas.setEditing(nil, animated: false)
        XCTAssertFalse(marks.contains(where: \.isHidden))
    }

    func testARowUsedAgainLosesItsMark() throws {
        let canvas = canvas(items(60), rows: ["c0": LivePlaylistGuideRow(state: .listed, hasPast: true)])
        XCTAssertEqual(try XCTUnwrap(canvas.row("c0")).cell.pastMark?.isHidden, false)
        canvas.setOffset(CGPoint(x: 0, y: 84 * 40), animated: false)
        canvas.fillNow()
        XCTAssertNil(canvas.row("c0"))
        XCTAssertFalse(canvas.near.values.contains { $0.cell.pastMark?.isHidden == false })
    }

    func testAGuideThatArrivesIsDrawn() throws {
        var rows = ["c0": LivePlaylistGuideRow()]
        let canvas = canvas(items(1), rows: [:])
        canvas.read = { item, _ in rows[item.id] ?? LivePlaylistGuideRow() }
        canvas.refresh(["c0"])
        XCTAssertEqual(canvas.near[0]?.blocks.count, 0)
        rows["c0"] = LivePlaylistGuideRow(state: .listed, programmes: halfHours("c0"), revision: 1)
        canvas.refresh(["c0", "c9"])
        XCTAssertEqual(canvas.near[0]?.cell.titleLabel.text, "c0 0")
        XCTAssertGreaterThan(canvas.near[0]?.blocks.count ?? 0, 3)
        // Changed, not moved on: drawn again.
        rows["c0"] = LivePlaylistGuideRow(state: .listed, programmes: [programme("c0", "Other", -5, 200)], revision: 2)
        canvas.refresh(["c0"])
        XCTAssertEqual(canvas.near[0]?.cell.titleLabel.text, "Other")
        XCTAssertEqual(canvas.near[0]?.blocks.count, 0)
    }

    // MARK: Pressing and focus

    func testHits() throws {
        let canvas = canvas(items(50_000))
        canvas.setOffset(CGPoint(x: 0, y: 1_000 * 84), animated: false)
        XCTAssertEqual(canvas.hit(at: CGPoint(x: 300, y: 20)), .clock)
        XCTAssertEqual(canvas.hit(at: CGPoint(x: 60, y: 58 + 9 + 84 + 40)), .channel(id: "c1001", row: 1_001))
        let next = halfHours("c1000")[1]
        XCTAssertEqual(canvas.hit(at: CGPoint(x: 618 + 20 * 5.5 + 10, y: 58 + 9 + 40)), .programme(next, row: 1_000))
        XCTAssertNil(canvas.hit(at: CGPoint(x: 618 + 20, y: 58 + 9 + 40)))
        XCTAssertNil(self.canvas([]).hit(at: CGPoint(x: 100, y: 200)))
    }

    func testTheBoxFollowsItsChannel() throws {
        let canvas = canvas(items(50_000))
        // A row that isn't there yet gets the box once it is.
        canvas.setFocus(.channel("c900", row: 900), animated: false)
        XCTAssertNil(canvas.shownFocus)
        canvas.setOffset(CGPoint(x: 0, y: 898 * 84), animated: false)
        XCTAssertEqual(canvas.shownFocus?.channelID, "c900")
        XCTAssertEqual(canvas.near[900]?.cell.isLit, true)
        let frame = try XCTUnwrap(canvas.frame(of: .channel("c900", row: 900)))
        // Round the tile as well as the words.
        XCTAssertEqual(frame, CGRect(x: 21, y: 58 + 9 + 168 - 1, width: 583, height: 86))
        // Scrolled away, it isn't left on whoever has the row next.
        canvas.setOffset(.zero, animated: false)
        XCTAssertNil(canvas.shownFocus)
        XCTAssertFalse(canvas.near.values.contains { $0.cell.isLit })
        // The list moved one along: it goes with its channel.
        canvas.setFocus(.channel("c2", row: 2), animated: false)
        canvas.apply(LivePlaylistGuideList(items: Array(items(50_000).dropFirst())), now: start)
        XCTAssertEqual(canvas.near[1]?.cell.isLit, true)
        XCTAssertEqual(canvas.near.values.filter(\.cell.isLit).count, 1)
    }

    // MARK: Edit Order

    func testARowThatsPickedUpIsTheOneBrightThing() throws {
        let channels = items(6)
        let canvas = canvas(channels)
        canvas.setFocus(.channel("c2", row: 2), animated: false)
        let roomBefore = try XCTUnwrap(canvas.near[2]).cell
        XCTAssertEqual(roomBefore.place, .usual)
        canvas.setEditing(.init(), animated: false)
        XCTAssertEqual(canvas.stripContainer.layer.opacity, 0.16, accuracy: 0.001)
        XCTAssertTrue(canvas.near.values.allSatisfy { $0.cell.place == .editing })
        XCTAssertNotNil(canvas.shownFocus)

        canvas.setEditing(.init(lifted: "c2"), animated: false)
        XCTAssertNil(canvas.shownFocus)
        XCTAssertEqual(canvas.near[2]?.cell.place, .lifted)
        XCTAssertEqual(canvas.near[2]?.cell.titleLabel.textColor, .black)
        XCTAssertEqual(canvas.near[2]?.strip.isHidden, true)
        XCTAssertEqual(try XCTUnwrap(canvas.near[1]).cell.layer.opacity, 0.42, accuracy: 0.001)

        // Carried one row up: the same view goes with it.
        let lifted = try XCTUnwrap(canvas.near[2]).cell
        var moved = channels
        moved.swapAt(1, 2)
        canvas.apply(LivePlaylistGuideList(items: moved), now: start, animated: true)
        XCTAssertTrue(canvas.near[1]?.cell === lifted)
        XCTAssertEqual(canvas.near[1]?.cell.place, .lifted)
        XCTAssertEqual(canvas.near[2]?.cell.place, .waiting)

        // Under a finger it's held away from its place.
        canvas.liftTravel = 30
        XCTAssertEqual(lifted.layer.position.y, 84 + 30, accuracy: 0.01)
        // Put down, it goes into its place.
        canvas.setEditing(.init(), animated: false)
        XCTAssertEqual(lifted.layer.position.y, 84, accuracy: 0.01)
        XCTAssertEqual(canvas.liftTravel, 0)
        canvas.setEditing(nil, animated: false)
        XCTAssertTrue(canvas.near.values.allSatisfy { $0.cell.place == .usual && $0.cell.layer.opacity == 1 && !$0.strip.isHidden })
        XCTAssertEqual(lifted.titleLabel.textColor, .white)
        XCTAssertTrue(CATransform3DIsIdentity(lifted.layer.transform))
    }

    // MARK: The list itself

    func testFindingAChannelAgain() {
        let broadcasts = (0..<5_000).map { LiveBroadcast(playlistID: "p", streamID: $0 + 10, name: $0 % 100 == 0 ? "### \($0) ###" : "\($0)") }
        let list = LivePlaylistGuideList(broadcasts: broadcasts)
        XCTAssertEqual(list.index(of: "broadcast.p.4010"), 4_000)
        XCTAssertEqual(list.index(of: "broadcast.p.4010", near: 3_990), 4_000)
        XCTAssertEqual(list.index(of: "broadcast.p.4010", near: 90_000), 4_000)
        XCTAssertNil(list.index(of: "broadcast.q.4010"))
        XCTAssertNil(list.index(of: "collection.4010"))
        XCTAssertTrue(list.isHeading(0))
        XCTAssertEqual(list.playable(from: 0), 1)
        XCTAssertEqual(list.playable(from: 9_999), 4_999)
        XCTAssertNil(LivePlaylistGuideList(items: [.init(id: "h", name: "###", kind: .heading)]).playable(from: 0))
        XCTAssertNil(LivePlaylistGuideList.empty.playable(from: 0))
    }

    // MARK: The now line's move

    func testTheNowLineMovesOverEitherGuideAndGoesAway() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.isHidden = false
        defer { window.isHidden = true }
        let canvas = canvas(items(10))
        let own = LiveGuideCanvas(metrics: .television, mirrored: false)
        own.frame = canvas.frame
        own.apply(rows: [LiveGuideRow(id: "a", name: "A", status: .ready, programmes: halfHours("a"))], showsAdd: true, now: start)
        for view in [canvas, own] as [UIView] { window.addSubview(view) }
        let library = LiveNowLineMove.Place(LiveGuideMetrics.television), playlist = LiveNowLineMove.Place(metrics)
        // Vivid's own channels have a playlist's rows, so the line stands in
        // one place for both and nothing slides between them.
        XCTAssertEqual(library, playlist)
        LiveNowLineMove.play(from: playlist, on: canvas)
        LiveNowLineMove.play(from: playlist, on: own)
        XCTAssertFalse(canvas.subviews.contains { $0 is LiveNowLineMove })
        XCTAssertFalse(own.subviews.contains { $0 is LiveNowLineMove })
        try XCTSkipIf(UIAccessibility.isReduceMotionEnabled)
        // From a guide whose line stands elsewhere it still travels.
        var elsewhere = playlist
        elsewhere.line += 196
        elsewhere.clock += 92
        LiveNowLineMove.play(from: elsewhere, on: canvas)
        LiveNowLineMove.play(from: elsewhere, on: own)
        LiveNowLineMove.play(from: elsewhere, on: own)
        for view in [canvas, own] as [UIView] { XCTAssertEqual(view.subviews.filter { $0 is LiveNowLineMove }.count, 1) }
        let gone = expectation(description: "It takes itself away")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { gone.fulfill() }
        wait(for: [gone], timeout: 5)
        for view in [canvas, own] as [UIView] { XCTAssertFalse(view.subviews.contains { $0 is LiveNowLineMove }) }
    }
}
