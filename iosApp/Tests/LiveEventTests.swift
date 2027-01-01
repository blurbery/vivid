import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Names as playlists write them, with the teams and channels made up.
@MainActor
final class LiveEventTests: XCTestCase {
    /// 31 December 2026, 8:43 am GMT.
    private static let evening = Date(timeIntervalSince1970: 1_798_706_580)

    private func event(_ name: String) -> LiveEvent? { LiveEventReader(now: Self.evening).read(name) }

    /// As Vivid names a match whose teams stand either side of its time, in
    /// whichever language the tests run.
    private func versus(_ home: String, _ away: String) -> String { String(localized: "\(home) vs. \(away)") }

    func testEventsInChannelNames() {
        // The channel, the event, its time as written, and whether it's over.
        let read: [(String, String, String?, String?, Bool)] = [
            ("Harbour AU 12: Cricket Mariners v Tides @ Dec 31 6:00PM AEST", "Harbour AU 12", "Cricket Mariners v Tides", "Dec 31 6:00PM AEST", false),
            ("Harbour AU 01: Cricket Women's G3 @ Dec 31 1:40AM AEST", "Harbour AU 01", "Cricket Women's G3", "Dec 31 1:40AM AEST", true),
            ("TIDE NL 01 : Heren | Etappe 2: Ronde @ 31 Dec 09:44 PM CET", "TIDE NL 01", "Heren | Etappe 2: Ronde", "31 Dec 09:44 PM CET", false),
            ("Tide+ 48: Harbour State vs. Albion @ 11 Dec 07:00 PM ET", "Tide+ 48", "Harbour State vs. Albion", "11 Dec 07:00 PM ET", true),
            ("Tide 09 | Harbour College NOV 28 04:00PM ET", "Tide 09", "Harbour College", "NOV 28 04:00PM ET", true),
            ("TIDE BE 01 : Reds - Blues (2025-08-31 13:30:00)", "TIDE BE 01", "Reds - Blues", "2025-08-31 13:30:00", true),
            ("Dock 09 | Match 9", "Dock 09", "Match 9", nil, false),
            ("Harbour AU 50: NO EVENT", "Harbour AU 50", nil, nil, false),
            ("LIVE EVENT 01 - 10am Tide Shootout", "LIVE EVENT 01", "Tide Shootout", "10am", false),
            ("LIVE EVENT 04 - Harbour Slam - Riyadh, Saudi Arabia", "LIVE EVENT 04", "Harbour Slam - Riyadh, Saudi Arabia", nil, false),
            ("LIVE EVENT 27 - Bout 334: Multiview", "LIVE EVENT 27", "Bout 334: Multiview", nil, false),
            ("PPV 12 - Reds v Blues @ 11 Dec 07:00 PM ET", "PPV 12", "Reds v Blues", "11 Dec 07:00 PM ET", true),
            ("LIVE EVENT 06 - NO EVENT", "LIVE EVENT 06", nil, nil, false),
            // It may have started anywhere, so it's over only once it must be.
            ("Tide 02: Harbour Padel @ 30 Dec 10:40 PM Atlantis", "Tide 02", "Harbour Padel", "30 Dec 10:40 PM Atlantis", false),
            ("Tide 02: Harbour Padel @ 29 Dec 10:40 PM Atlantis", "Tide 02", "Harbour Padel", "29 Dec 10:40 PM Atlantis", true)
        ]
        for (name, channel, title, when, isOver) in read {
            let event = event(name)
            XCTAssertEqual(event?.channel, channel, name)
            XCTAssertEqual(event?.title, title, name)
            XCTAssertEqual(event?.when, when, name)
            XCTAssertEqual(event?.stage(at: Self.evening) == .over, isOver, name)
        }
        for name in ["AU: Tide Sports 501", "24/7: 100 Tall Ships", "Old Harbour 98.1 - Docks", "TIDE 101 - Harbour", "USA MY TIDE 50 - CHICAGO",
                     "Harbour 4K", "Formula 9 TESTS", "Wanderers 12:00 Albion", ""] {
            XCTAssertNil(event(name), name)
        }
        // New Year's Eve and the day after it.
        let after = LiveEventReader(now: Self.evening.addingTimeInterval(20 * 3600)).read("Tide 01: Late game @ 31 Dec 11:30 PM ET")
        XCTAssertEqual(after?.stage(at: Self.evening.addingTimeInterval(20 * 3600)), .live)
    }

    /// When each event starts and is taken to end, in GMT, by the clock its
    /// name goes by.
    func testEventsArePlacedAtTheirTimes() throws {
        let format = ISO8601DateFormatter()
        let placed: [(name: String, title: String, start: String, hours: Double)] = [
            ("Tide+ 48: Reds vs. Blues @ 31 Dec 07:00 PM ET", "Reds vs. Blues", "2027-01-01T00:00:00Z", 4),
            ("Tide 02: Reds vs. Blues @ Dec 31 3:35AM ET", "Reds vs. Blues", "2026-12-31T08:35:00Z", 4),
            // Two minutes before the hour is the hour, and six isn't.
            ("NBA 03: Reds vs. Blues @ 30 Dec 07:58 PM ET", "Reds vs. Blues", "2026-12-31T01:00:00Z", 3),
            ("Cup Football 03: Reds FC - Blues @ 31 Dec 07:54 PM London", "Reds FC - Blues", "2026-12-31T19:54:00Z", 2.25),
            ("Harbour AU 12: Cricket Premier League Reds FC v Blues @ Dec 31 6:00PM AEST", "Cricket Premier League Reds FC v Blues", "2026-12-31T08:00:00Z", 4),
            ("TIDE NO 04: Reds - Blues (Premier League) @ 31 Dec 08:30 PM Oslo", "Reds - Blues (Premier League)", "2026-12-31T19:30:00Z", 2.25),
            ("TIDE SE 08: Reds - Blues Dec 31 1:30 PM CET @ 31 Dec 01:30 PM Stockholm", "Reds - Blues", "2026-12-31T12:30:00Z", 4),
            ("Tide 05: Junior Girls Basketball @ 31 Dec 06:00 PM EST", "Junior Girls Basketball", "2026-12-31T23:00:00Z", 3),
            // "EST" in summer is still New York's clock.
            ("Tide 06: Reds vs. Blues @ 1 Jul 06:00 PM EST", "Reds vs. Blues", "2026-07-01T22:00:00Z", 4),
            // A time between two teams is Britain's, and the day comes first.
            ("EPL02: Albion 19:30 Wanderers 30/12", versus("Albion", "Wanderers"), "2026-12-30T19:30:00Z", 2.25),
            ("FA Cup 01 | Albion 15:00 Harbour City 16/05", versus("Albion", "Harbour City"), "2026-05-16T14:00:00Z", 2.25),
            ("EFL04\u{24E7}| Albion 15:00 Harbour United (CH) 19/09", versus("Albion", "Harbour United"), "2026-09-19T14:00:00Z", 2.25),
            ("Tide 01: Game @ 31 Dec 19:30 Amsterdam", "Game", "2026-12-31T18:30:00Z", 4),
            ("Tide 01: Basketball Champions League Albion FC vs Harbour @ 31 Dec 19:30 UTC", "Basketball Champions League Albion FC vs Harbour", "2026-12-31T19:30:00Z", 3),
            ("Tide 01: Ice Hockey Champions League Reds vs Blues @ 31 Dec 19:30 UTC", "Ice Hockey Champions League Reds vs Blues", "2026-12-31T19:30:00Z", 3),
            ("LIVE EVENT 02 - 8pm AEST Harbour Slam", "Harbour Slam", "2026-12-31T10:00:00Z", 4),
            ("LIVE EVENT 02 - 8pm pt Harbour Slam", "Harbour Slam", "2027-01-01T04:00:00Z", 4),
            ("LIVE EVENT 02 - 8pm CET Harbour Slam", "Harbour Slam", "2026-12-31T19:00:00Z", 4),
            // A time by itself is New York's, on the day the list was read.
            ("LIVE EVENT 02 - 8pm Harbour Slam 2026", "Harbour Slam 2026", "2027-01-01T01:00:00Z", 4),
            ("PPV 07: 9:30 PM ET Harbour Slam", "Harbour Slam", "2027-01-01T02:30:00Z", 4),
            ("PPV 08: Men's Basketball Final @ 06:30 pm", "Men's Basketball Final", "2026-12-31T23:30:00Z", 3),
            ("LIVE EVENT 05 - 8pm Thursday Slam", "Thursday Slam", "2027-01-01T01:00:00Z", 4),
            // Another feed has that after the time.
            ("Gridiron Pass 02: Reds vs Blues @ Dec 31 08:15 PM ET - Second Feed", "Reds vs Blues - Second Feed", "2027-01-01T01:15:00Z", 4),
            // The list was read at 3:43 am there, so 11 pm was last night's
            // only for as long as it lasts.
            ("LIVE EVENT 03 - 11pm Late Slam", "Late Slam", "2027-01-01T04:00:00Z", 4)
        ]
        for (name, title, start, hours) in placed {
            let event = try XCTUnwrap(event(name), name)
            XCTAssertEqual(event.title, title, name)
            XCTAssertEqual(event.start.map(format.string), start, name)
            XCTAssertEqual(try XCTUnwrap(event.ends).timeIntervalSince(try XCTUnwrap(event.start)), hours * 3600, name)
        }
        // Read while it's on, last night's is still last night's.
        let late = try XCTUnwrap(format.date(from: "2026-12-31T05:30:00Z"))
        XCTAssertEqual(LiveEventReader(now: Self.evening, listed: late).read("LIVE EVENT 03 - 11pm Late Slam")?.start, format.date(from: "2026-12-31T04:00:00Z"))
        // It stays on the day its list was read, however long ago that was.
        let old = Self.evening.addingTimeInterval(-3 * 24 * 3600)
        XCTAssertEqual(LiveEventReader(now: Self.evening, listed: old).read("LIVE EVENT 02 - 8pm Harbour Slam")?.stage(at: Self.evening), .over)
        // No zone, one that isn't known, or a league's week of games: these
        // can't be placed, and are shown as they're written.
        for name in ["Tide 02: Reds v Blues @ 31 Dec 10:40 PM Atlantis", "Tide 02: Reds v Blues @ 31 Dec 10:40 PM", "Tide 03: Reds v Blues @ 31 Dec 12:40 PM GMT-1",
                     "TIDE BE 01 : Reds - Blues (2026-12-31 13:30:00)", "Dock 02 | 14:00 Reds vs Blues", "Gridiron 04: 1pm Reds at Blues", "UFC 06: Prelims",
                     "Court Men's Basketball 01: Men's Basketball (Semifinals) @ 06:30 pm", "LIVE EVENT 28 - 7PM Saturday Brawl",
                     "LIVE EVENT 02 - 8pm London Harbour Slam", "LIVE EVENT 02 - 8pm IST Harbour Slam", "LIVE EVENT 02 - 8pm GMT-1 Harbour Slam", "LIVE EVENT 02 - 8pm UTC+10 Harbour Slam", "PPV 08: Final @ 13:30 AM", "PPV 08: Final @ 0:30 PM"] {
            XCTAssertEqual(event(name)?.stage(at: Self.evening), .unplaced, name)
        }
        // Still in the list a day after it was first there, nobody knows.
        let again = LiveEventReader(now: Self.evening, listed: old, again: Self.evening).read("LIVE EVENT 02 - 8pm Harbour Slam")
        XCTAssertEqual(again?.stage(at: Self.evening), .unplaced)
        XCTAssertEqual(again?.when, "8pm")
        // Read again that evening, it's only over.
        let first = try XCTUnwrap(format.date(from: "2026-12-30T20:00:00Z"))
        let same = LiveEventReader(now: first + 4 * 3600, listed: first, again: first + 4 * 3600).read("LIVE EVENT 01 - 10am Shootout")
        XCTAssertEqual(same?.stage(at: first + 4 * 3600), .over)
        // Two minutes before midnight is midnight, for how long it lasts too.
        let soon = try XCTUnwrap(format.date(from: "2027-01-01T08:59:00Z"))
        XCTAssertEqual(LiveEventReader(now: soon, listed: soon).read("LIVE EVENT 01 - 11:58pm Harbour Slam")?.start, format.date(from: "2027-01-01T05:00:00Z"))
        // Its day is the one where it is: still that day in Los Angeles, and
        // already Friday in Brisbane.
        let west = try XCTUnwrap(format.date(from: "2027-01-01T15:00:00Z"))
        XCTAssertEqual(LiveEventReader(now: west + 15 * 3600, listed: west, again: west + 15 * 3600).read("LIVE EVENT 01 - 8am PT Harbour Slam")?.stage(at: west + 15 * 3600), .over)
        let east = try XCTUnwrap(format.date(from: "2027-01-01T00:00:00Z"))
        XCTAssertEqual(LiveEventReader(now: east, listed: east).read("LIVE EVENT 01 - 8am AEST Friday Slam")?.stage(at: east), .live)
        XCTAssertEqual(LiveEventReader(now: east, listed: east).read("LIVE EVENT 01 - 8am AEST Thursday Slam")?.stage(at: east), .unplaced)
        XCTAssertEqual(event("LIVE EVENT 02 - 8pm GMT Harbour Slam")?.start, format.date(from: "2026-12-31T20:00:00Z"))
        // What only looks like a zone is the event's own name.
        for name in ["LIVE EVENT 02 - 8pm UFC 300", "LIVE EVENT 02 - 8pm AEW Slam", "LIVE EVENT 02 - 8pm Ist Slam"] { XCTAssertNotNil(event(name)?.start, name) }
        // Less than 30 days ahead by its own time, and not by noon's.
        let january = try XCTUnwrap(format.date(from: "2027-01-01T10:00:00Z"))
        XCTAssertEqual(LiveEventReader(now: january).read("Tide 01: Game @ 31 Jan 09:00 UTC")?.start, format.date(from: "2027-01-31T09:00:00Z"))
        XCTAssertEqual(LiveEventReader(now: january).read("Tide 01: Game @ 31 Jan 11:00 UTC")?.start, format.date(from: "2026-01-31T11:00:00Z"))
        // From a day nobody knows, as a favourite that has left its list is.
        let unknown = LiveEventReader(now: Self.evening, listed: .distantPast, again: .distantFuture).read("LIVE EVENT 02 - 8pm Harbour Slam")
        XCTAssertEqual(unknown?.stage(at: Self.evening), .unplaced)
        XCTAssertEqual(unknown?.when, "8pm")
        let dated = event("Cup 02: Reds FC vs. Blues FC | Saturday, 15 February 2025 15:00")
        XCTAssertEqual(dated?.title, "Reds FC vs. Blues FC")
        XCTAssertEqual(dated?.stage(at: Self.evening), .over)
        for name in ["SERIE 04: Reds 20:45 Blues 30/12", "EPL02: Reds 19:30 Blues 30/13", "EPL02: Reds 25:30 Blues 30/12"] { XCTAssertNil(event(name)?.start, name) }
    }

    /// The clock goes from two to three that night, so there's no half past
    /// two to place it at, and it isn't another year's.
    func testATimeTheClockSkipsIsntPlaced() throws {
        let day = try XCTUnwrap(ISO8601DateFormatter().date(from: "2027-03-14T05:00:00Z")), reader = LiveEventReader(now: day, listed: day)
        XCTAssertEqual(reader.read("PPV 01: Final @ 2:30 am")?.stage(at: day), .unplaced)
        XCTAssertNil(reader.read("Tide 01: Game @ 14 Mar 02:30 AM ET")?.start)
        XCTAssertNotNil(reader.read("Tide 01: Game @ 14 Mar 03:30 AM ET")?.start)
    }

    /// A name is only said to have no event by what's surely that.
    func testATitleThatBeginsWithNoIsATitle() {
        for name in ["Tide 01: No Game No Life", "Tide 01: No Match For Me", "Tide 01: No Games Night", "Tide 01: No Event Is Too Big"] { XCTAssertNotNil(event(name)?.title, name) }
        for name in ["Tide 01: NO EVENT", "Tide 01: NO EVENT - CHECK BACK SOON", "Tide 01: No Events Scheduled Today", "Tide 01: No Scheduled Event", "Tide 01: No Game Today", "Tide 01: no matches"] { XCTAssertEqual(event(name)?.stage(at: Self.evening), LiveEvent.Stage.none, name) }
    }

    /// Whatever a service sends, a name is read at once: this is done for the
    /// rows on screen as they come.
    func testALongNameIsReadAtOnce() {
        let names = ["PPV 01: A" + String(repeating: " ", count: 375) + "B", "PPV 01: " + String(repeating: "1 Jan 1:00 ", count: 34), "EPL01: " + String(repeating: "A 1:00 ", count: 54),
                     "LIVE EVENT 01 - " + String(repeating: "@ 1pm ", count: 62), String(repeating: "a 1 ", count: 97) + ":", "Tide 01: " + String(repeating: "- @ ", count: 95),
                     String(repeating: "event 1 ", count: 48) + "- A", "FA Cup 01 | " + String(repeating: "1 1:11 1/1 ", count: 34)]
        let clock = ContinuousClock()
        for name in names {
            XCTAssertLessThan(name.utf8.count, 400)
            XCTAssertLessThan(clock.measure { _ = event(name) }, .milliseconds(150), String(name.prefix(24)))
        }
    }

    /// Two games of one competition at once are told apart by who's playing.
    func testOnlyItsOwnEntryDescribesAnEvent() throws {
        let game = try XCTUnwrap(event("Tide 01: UEFA Champions League Albion vs Harbour @ 31 Dec 19:30 UTC")), start = Int(try XCTUnwrap(game.start).timeIntervalSince1970)
        func entry(_ title: String) -> XtreamListing { XtreamListing(start: start, end: start + 7200, title: title, overview: title) }
        XCTAssertNil(game.entry(in: [entry("UEFA Champions League Reds vs Blues")]))
        let versus = try XCTUnwrap(event("Tide 01: Reds versus Blues @ 31 Dec 19:30 UTC"))
        XCTAssertNil(versus.entry(in: [entry("Greens versus Golds")]))
        XCTAssertEqual(game.entry(in: [entry("UEFA Champions League Reds vs Blues"), entry("UCL: Harbour at Albion")])?.title, "UCL: Harbour at Albion")
    }

    func testAnEventIsToComeThenLiveThenOver() throws {
        let event = try XCTUnwrap(event("NBA 03: Reds vs. Blues @ 31 Dec 07:00 PM ET")), start = try XCTUnwrap(event.start)
        let after: [TimeInterval] = [-1, 0, 3 * 3600 - 1, 3 * 3600]
        XCTAssertEqual(after.map { event.stage(at: start.addingTimeInterval($0)) }, [.upcoming, .live, .live, .over])
        XCTAssertEqual(try XCTUnwrap(self.event("NBA 08: NO EVENT")).stage(at: start), .none)
    }

    func testAGuideThatOnlyCountsDownSaysNothing() {
        for title in ["Live in 9 days: Reds @ Blues", "Live in 1 hour: Reds @ Blues", "Next Event: Reds at Blues at 06:00PM EST on Dec 30", "No Event Today", "Signing Off", "OFF AIR"] {
            XCTAssertTrue(LiveEvent.saysNothing(title), title)
        }
        for title in ["Live in Concert", "Next Level Chef", "Live in 3 Acts: The Opera", "The Big Event", "No Game No Life"] { XCTAssertFalse(LiveEvent.saysNothing(title), title) }
    }

    func testANameIsShownOverAGuideOnlyWhenItKnowsBetter() throws {
        let placed = try XCTUnwrap(event("Tide 01: Reds v Blues @ 31 Dec 07:00 PM ET")), nothing = try XCTUnwrap(event("Tide 02: NO EVENT"))
        let written = try XCTUnwrap(event("Tide 01: Reds v Blues @ 31 Dec 07:00 PM")), bare = try XCTUnwrap(event("Channel 441: Harbour Sports Pack"))
        let blanks = try ["TIDE SE 04 :", "EPL03:", "LIVE EVENT 31 -", "FA Cup 04 |"].map { try XCTUnwrap(event($0), $0) }
        let silent = ["No EVENT Today", "No EVENT Today", "Signing Off"], real = ["News", "Weather", "Sport"], same = ["Football", "football", "Football"]
        // With a time that's placed, or said to have none, whatever its guide
        // says: that's often another channel's.
        for event in [placed, nothing] { for titles in [[], silent, real, same, ["Reds v Blues"]] { XCTAssertEqual(event.beside(titles), event) } }
        // A time that can't be placed gives way to different programmes.
        for titles in [[], silent, same] { XCTAssertEqual(written.beside(titles), written) }
        for titles in [real, ["Reds v Blues"]] { XCTAssertNil(written.beside(titles)) }
        // So does a name with no time, which is still shown over a guide that
        // says nothing is on.
        for titles in [[], silent] { XCTAssertEqual(bare.beside(titles), bare) }
        for titles in [real, same] { XCTAssertNil(bare.beside(titles)) }
        // A channel with nothing after it has none, unless its guide knows.
        for (blank, channel) in zip(blanks, ["TIDE SE 04", "EPL03", "LIVE EVENT 31", "FA Cup 04"]) {
            XCTAssertEqual(blank.channel, channel)
            for titles in [[], silent] { XCTAssertEqual(blank.beside(titles)?.stage(at: Self.evening), LiveEvent.Stage.none) }
            XCTAssertNil(blank.beside(real))
        }
    }
}
