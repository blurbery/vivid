import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// A channel's past: the service's clock, the addresses it makes, and the
/// list of what has been on.
final class LiveCatchUpTests: XCTestCase {
    private static let login = LivePlaylistLogin(server: URL(string: "http://tv.example:8080")!, username: "harbour", password: "tide-4417")
    private static let hour = 3600

    /// A moment, written as it is in UTC.
    private func at(_ text: String) -> Int { XtreamClock.seconds(text) ?? 0 }
    private func date(_ text: String) -> Date { Date(timeIntervalSince1970: TimeInterval(at(text))) }

    /// A service whose sign-in was read at `moment`, with its clock `ahead`
    /// of UTC and the zone it names.
    private func clock(_ zone: String?, ahead: Int?, read moment: String) -> XtreamClock {
        let stamp = at(moment)
        let text = ahead.map { String(XtreamClock.text(stamp, offset: $0).prefix(10)) + " " + XtreamClock.text(stamp, offset: $0).suffix(5).replacingOccurrences(of: "-", with: ":") + ":00" }
        return XtreamClock(zone: zone, timeNow: text, timestampNow: text == nil ? nil : stamp) ?? XtreamClock()
    }

    // MARK: The clock

    func testTimesAreReadAndWrittenAsText() {
        XCTAssertEqual(at("1970-01-01 00:00:00"), 0)
        XCTAssertEqual(at("2026-12-31 20:00:00"), 1_798_747_200)
        XCTAssertEqual(at(" 2026-12-31T20:00\n"), 1_798_747_200)
        XCTAssertEqual(at("2026-12-31:20-00"), 1_798_747_200)
        // One that says its zone isn't the service's own clock.
        for other in ["", "soon", "2026-12-31", "2026-12-31 20:00:00Z", "2026-12-31 20:00:00 +0100", "2026-13-01 00:00:00", "2026-1-1 1:00:00", "31-12-2026 20:00:00",
                      "1798747200", "2026-12-31 20:00:00.000", "٢٠٢٦-12-31 20:00:00"] {
            XCTAssertNil(XtreamClock.seconds(other), other)
        }
        for moment in ["1970-01-01:00-00", "2024-02-29:23-59", "2026-12-31:20-07", "2027-01-01:00-00", "2027-03-01:05-30", "2100-02-28:12-00", "2100-03-01:12-00"] {
            XCTAssertEqual(XtreamClock.text(at(moment), offset: 0), moment)
        }
        // Across midnight, a year's end and a leap day, both ways.
        XCTAssertEqual(XtreamClock.text(at("2026-12-31 20:00:00"), offset: 5 * Self.hour + 1800), "2027-01-01:01-30")
        XCTAssertEqual(XtreamClock.text(at("2027-01-01 02:00:00"), offset: -5 * Self.hour), "2026-12-31:21-00")
        XCTAssertEqual(XtreamClock.text(at("2028-03-01 00:10:00"), offset: -Self.hour), "2028-02-29:23-10")
    }

    func testTheServicesClockIsMeasured() throws {
        func ahead(_ server: String) throws -> Int? {
            try XtreamReply.account(Data(#"{"user_info":{"auth":1},"server_info":\#(server)}"#.utf8)).clock.map { $0.offset(at: at("2027-01-01 12:00:00")) }
        }
        // 1798804800 is noon on New Year's Day in UTC.
        XCTAssertEqual(try ahead(#"{"timezone":"Europe/Paris","time_now":"2027-01-01 13:00:00","timestamp_now":1798804800}"#), 3600)
        XCTAssertEqual(try ahead(#"{"timezone":null,"time_now":"2027-01-01 13:00:00","timestamp_now":"1798804800"}"#), 3600)
        // Half an hour and three quarters, and a reply that took a while.
        XCTAssertEqual(try ahead(#"{"time_now":"2027-01-01 17:30:02","timestamp_now":1798804800}"#), 19_800)
        XCTAssertEqual(try ahead(#"{"time_now":"2027-01-01 17:43:10","timestamp_now":1798804800}"#), 20_700)
        XCTAssertEqual(try ahead(#"{"time_now":"2027-01-01 08:30:00","timestamp_now":1798804800}"#), -12_600)
        // The zone is wrong, and its own clock says so.
        XCTAssertEqual(try ahead(#"{"timezone":"Africa/Abidjan","time_now":"2027-01-01 13:00:00","timestamp_now":1798804800}"#), 3600)
        // Only a zone.
        XCTAssertEqual(try ahead(#"{"timezone":" Asia/Kolkata "}"#), 19_800)
        XCTAssertEqual(try ahead(#"{"timezone":"UTC"}"#), 0)
        // The two don't go together, so they say nothing and the zone does.
        for odd in [#""2027-01-01 13:07:30","timestamp_now":1798804800"#, #""2027-01-03 13:00:00","timestamp_now":1798804800"#, #""now","timestamp_now":1798804800"#,
                    #""2027-01-01 13:00:00","timestamp_now":0"#, #""2027-01-01 13:00:00""#] {
            XCTAssertEqual(try ahead(#"{"timezone":"Europe/Helsinki","time_now":\#(odd)}"#), 7200, odd)
        }
        // Nothing to go by. A short name can mean two places.
        for nothing in ["[]", "{}", "null", "7", #"{"timezone":"Nowhere/Land"}"#, #"{"timezone":"BST"}"#, #"{"timezone":""}"#, #"{"timezone":"Local","time_now":[]}"#] {
            XCTAssertNil(try ahead(nothing), nothing)
        }
        XCTAssertEqual(XtreamClock().offset(at: at("2026-07-01 12:00:00")), 0)
    }

    /// London's clocks went back at 01:00 UTC on 25 October 2026 and go on at
    /// the same time on 28 March 2027. What was measured on one side isn't the
    /// clock of a programme from the other.
    func testANightTheClocksChange() {
        let autumn = clock("Europe/London", ahead: 0, read: "2026-10-26 12:00:00")
        XCTAssertEqual(XtreamClock.text(at("2026-10-24 19:00:00"), offset: autumn.offset(at: at("2026-10-24 19:00:00"))), "2026-10-24:20-00")
        XCTAssertEqual(autumn.offset(at: at("2026-10-25 00:59:00")), 3600)
        XCTAssertEqual(autumn.offset(at: at("2026-10-25 01:00:00")), 0)
        let spring = clock("Europe/London", ahead: 3600, read: "2027-03-28 08:00:00")
        XCTAssertEqual(spring.offset(at: at("2027-03-28 00:59:00")), 0)
        XCTAssertEqual(spring.offset(at: at("2027-03-28 01:00:00")), 3600)
        // Measured before the change, and asked about after it.
        XCTAssertEqual(clock("Europe/London", ahead: 0, read: "2027-03-27 20:00:00").offset(at: at("2027-03-28 09:00:00")), 3600)
        // Half an hour, on Lord Howe Island.
        let island = clock("Australia/Lord_Howe", ahead: 39_600, read: "2027-01-01 00:00:00")
        XCTAssertEqual(island.offset(at: at("2026-10-01 00:00:00")), 37_800)
        // A zone its clock doesn't keep to is no help on either side.
        let wrong = clock("Europe/London", ahead: 7200, read: "2026-10-26 12:00:00")
        XCTAssertEqual(wrong.offset(at: at("2026-10-24 19:00:00")), 7200)
        // Always UTC, as Dispatcharr is.
        XCTAssertEqual(clock("UTC", ahead: 0, read: "2026-10-26 12:00:00").offset(at: at("2026-07-24 19:00:00")), 0)
    }

    private func listing(_ start: String, _ end: String, _ title: String = "A", written: String? = nil, isKept: Bool? = nil) -> XtreamPastListing {
        XtreamPastListing(start: at(start), end: at(end), title: title, overview: nil, offset: written.flatMap { XtreamClock.offset(of: $0, at: at(start)) }, isKept: isKept)
    }

    /// The time written beside a programme is believed before the clock,
    /// within an hour of it.
    func testAProgrammesOwnTimeComesFirst() {
        // No zone to ask, so only the programmes know of the change.
        let clock = clock(nil, ahead: 0, read: "2026-10-26 12:00:00")
        let listings = [
            listing("2026-10-24 23:00:00", "2026-10-25 00:30:00", written: "2026-10-25 00:00:00"),
            listing("2026-10-25 00:30:00", "2026-10-25 01:30:00", written: "2026-10-25 01:30:00"),
            listing("2026-10-25 01:30:00", "2026-10-25 03:00:00", written: "2026-10-25 01:30:00"),
            // Five hours out: some other zone.
            listing("2026-10-25 03:00:00", "2026-10-25 04:00:00", written: "2026-10-24 22:00:00"),
            listing("2026-10-25 04:00:00", "2026-10-25 05:00:00", written: "2026-10-25 04:07:00"),
            listing("2026-10-25 05:00:00", "2026-10-25 06:00:00"),
        ]
        func ahead(_ moment: String, _ clock: XtreamClock) -> Int { clock.offset(at: at(moment), in: listings) }
        XCTAssertEqual(ahead("2026-10-24 23:00:00", clock), 3600)
        XCTAssertEqual(ahead("2026-10-25 00:10:00", clock), 3600)
        XCTAssertEqual(ahead("2026-10-25 00:30:00", clock), 3600)
        XCTAssertEqual(ahead("2026-10-25 01:30:00", clock), 0)
        for other in ["2026-10-24 22:00:00", "2026-10-25 03:00:00", "2026-10-25 04:00:00", "2026-10-25 05:00:00", "2026-10-25 09:00:00"] {
            XCTAssertEqual(ahead(other, clock), 0, other)
        }
        // Part-way through the one that was on as they changed, the zone
        // knows which side of it a moment is.
        let london = self.clock("Europe/London", ahead: 0, read: "2026-10-26 12:00:00")
        XCTAssertEqual(ahead("2026-10-25 00:50:00", london), 3600)
        XCTAssertEqual(ahead("2026-10-25 01:10:00", london), 0)
        // The same when the next says nothing, or there's none.
        let last = [listing("2026-10-25 00:30:00", "2026-10-25 02:30:00", written: "2026-10-25 01:30:00")]
        for night in [last, last + [listing("2026-10-25 02:30:00", "2026-10-25 03:00:00")]] {
            XCTAssertEqual(london.offset(at: at("2026-10-25 00:50:00"), in: night), 3600)
            XCTAssertEqual(london.offset(at: at("2026-10-25 01:30:00"), in: night), 0)
            XCTAssertEqual(clock.offset(at: at("2026-10-25 01:30:00"), in: night), 3600, "No zone knows when")
        }
        // With no clock at all, what's written is all there is.
        XCTAssertEqual(ahead("2026-10-24 23:00:00", XtreamClock()), 3600)
        XCTAssertEqual(ahead("2026-10-25 03:00:00", XtreamClock()), -5 * Self.hour)
        XCTAssertEqual(ahead("2026-10-25 05:00:00", XtreamClock()), 0)
        // The night they go on, with a zone that's wrong.
        let spring = self.clock("Africa/Abidjan", ahead: 3600, read: "2027-03-28 08:00:00")
        let night = [listing("2027-03-28 00:00:00", "2027-03-28 01:00:00", written: "2027-03-28 00:00:00"),
                     listing("2027-03-28 01:00:00", "2027-03-28 02:00:00", written: "2027-03-28 02:00:00")]
        XCTAssertEqual(night.map { spring.offset(at: $0.start, in: night) }, [0, 3600])
        // Part-way through the first, its own time still says, as the zone
        // never knew of the change.
        for moment in ["2027-03-28 00:01:00", "2027-03-28 00:20:00", "2027-03-28 00:59:00"] {
            XCTAssertEqual(spring.offset(at: at(moment), in: night), 0, moment)
        }
    }

    // MARK: Addresses

    func testAddressesForAStretch() {
        let span = LiveArchiveSpan(start: date("2026-12-31 20:00:00"), end: date("2026-12-31 21:00:00"))
        func addresses(_ formats: [String], _ login: LivePlaylistLogin = Self.login) -> [String] {
            XtreamArchive.addresses(login, streamID: 1001, span, offset: 3600, formats: formats).map(\.absoluteString)
        }
        let path = "http://tv.example:8080/timeshift/harbour/tide-4417/60/2026-12-31:21-00/1001"
        let page = "http://tv.example:8080/streaming/timeshift.php?username=harbour&password=tide-4417&stream=1001&start=2026-12-31:21-00&duration=60"
        XCTAssertEqual(addresses(["m3u8", "ts", "rtmp"]), [path + ".ts", path + ".m3u8", page])
        XCTAssertEqual(addresses([]), [path + ".ts", path + ".m3u8", page])
        XCTAssertEqual(addresses(["m3u8"]), [path + ".m3u8", page])
        XCTAssertEqual(addresses(["ts"]), [path + ".ts", page])

        let odd = LivePlaylistLogin(server: URL(string: "https://tv.example/tv/")!, username: "od d+user", password: "p@ss/w%rd?&=#é+1")
        let user = "od%20d%2Buser", password = "p%40ss%2Fw%25rd%3F%26%3D%23%C3%A9%2B1"
        XCTAssertEqual(addresses(["ts"], odd), ["https://tv.example/tv/timeshift/\(user)/\(password)/60/2026-12-31:21-00/1001.ts",
                                               "https://tv.example/tv/streaming/timeshift.php?username=\(user)&password=\(password)&stream=1001&start=2026-12-31:21-00&duration=60"])
    }

    func testAStretchIsWholeMinutes() {
        func stretch(_ start: String, _ seconds: TimeInterval) -> [String] {
            let start = date(start)
            return XtreamArchive.stretch(LiveArchiveSpan(start: start, end: start.addingTimeInterval(seconds))).map { [XtreamClock.text($0.start, offset: 0), String($0.minutes)] } ?? []
        }
        XCTAssertEqual(stretch("2026-12-31 20:00:00", 1800), ["2026-12-31:20-00", "30"])
        // From the minute it's in, and still to the end.
        XCTAssertEqual(stretch("2026-12-31 20:07:30", 1800), ["2026-12-31:20-07", "31"])
        XCTAssertEqual(stretch("2026-12-31 20:07:59", 1), ["2026-12-31:20-07", "1"])
        XCTAssertEqual(stretch("2026-12-31 20:00:00", 11 * 3600 + 55 * 60), ["2026-12-31:20-00", "715"])
        XCTAssertEqual(stretch("2026-12-31 20:00:00", 3 * 86_400), ["2026-12-31:20-00", "720"])
        XCTAssertEqual(stretch("2026-12-31 20:00:00", 0), [])
        XCTAssertEqual(stretch("2026-12-31 20:00:00", -60), [])
        // The five minutes for one that runs over are added once.
        let hour = LiveArchiveSpan.stretch(from: date("2026-12-31 20:00:00"), programmeEnds: date("2026-12-31 21:00:00"))
        XCTAssertEqual(XtreamArchive.stretch(hour)?.minutes, 65)
    }

    func testOnlyOneChannelsTableCanBeAskedFor() throws {
        let page = "http://tv.example/player_api.php?username=a&password=b&action=get_simple_data_table"
        XCTAssertTrue(XtreamClient.isAllowed(try XCTUnwrap(URL(string: page + "&stream_id=7"))))
        for more in ["", "&limit=4", "&stream_id=7&limit=4", "&stream_id=7&stream_id=8", "&stream_id=7&vod_id=1", "&stream_id=7&action=get_vod_streams", "&stream_id=7&action=get_live_streams"] {
            XCTAssertFalse(XtreamClient.isAllowed(try XCTUnwrap(URL(string: page + more))), more)
        }
        // And how many days of its past, for one that has to be told.
        XCTAssertTrue(XtreamClient.isAllowed(try XCTUnwrap(URL(string: page + "&stream_id=7&prev_days=7"))))
        for more in ["&prev_days=7", "&stream_id=7&prev_days=0", "&stream_id=7&prev_days=15", "&stream_id=7&prev_days=all", "&stream_id=7&prev_days=", "&stream_id=7&prev_days=7&prev_days=8"] {
            XCTAssertFalse(XtreamClient.isAllowed(try XCTUnwrap(URL(string: page + more))), more)
        }
        for other in ["", "&action=get_short_epg&stream_id=7", "&action=get_live_streams"] {
            let address = "http://tv.example/player_api.php?username=a&password=b" + other + "&prev_days=7"
            XCTAssertFalse(XtreamClient.isAllowed(try XCTUnwrap(URL(string: address))), other)
        }
        let request = try XCTUnwrap(XtreamClient.request(.table, Self.login, [("stream_id", "7")])?.url)
        XCTAssertEqual(request.absoluteString, "http://tv.example:8080/player_api.php?username=harbour&password=tide-4417&action=get_simple_data_table&stream_id=7")
    }

    // MARK: Replies

    private func packed(_ text: String) -> String { Data(text.utf8).base64EncodedString() }

    func testATableIsRead() throws {
        let json = """
        {"epg_listings":[
          {"title":"\(packed("Café  Kerosene &amp; Co"))","description":"\(packed("Two words"))","start":"2026-12-31 21:00:00","start_timestamp":"1798747200","stop_timestamp":1798750800,"has_archive":1,"now_playing":0},
          {"title":"Plain Words","start":"2026-12-31 22:07:00","start_timestamp":1798750800,"stop_timestamp":"1798754400","has_archive":"0"},
          {"title":"","start_timestamp":1798754400,"stop_timestamp":1798758000,"has_archive":false},
          {"start":"soon","start_timestamp":1798758000,"stop_timestamp":1798761600,"has_archive":null},
          {"title":"Backwards","start_timestamp":1798761600,"stop_timestamp":1798754400}, null, 7, "x", {"title":"No times"},
          {"title":"Three days","start_timestamp":1798761600,"stop_timestamp":1799020800}]}
        """
        let listings = try XtreamReply.table(Data(json.utf8))
        XCTAssertEqual(listings.map(\.title), ["Café Kerosene & Co", "Plain Words", "", ""])
        XCTAssertEqual(listings.map(\.overview), ["Two words", nil, nil, nil])
        XCTAssertEqual(listings.map(\.offset), [3600, nil, nil, nil])
        XCTAssertEqual(listings.map(\.isKept), [true, false, false, nil])
        for nothing in ["", "[]", "{}", "false", "null", #"{"epg_listings":[]}"#, #"{"epg_listings":false}"#, #"{"epg_listings":null}"#,
                        // It doesn't know the request, and the login is fine.
                        #"{"user_info":{"auth":1,"status":"Active"},"server_info":{}}"#] {
            XCTAssertEqual(try XtreamReply.table(Data(nothing.utf8)), [], nothing)
        }
        for (bad, failure) in [(#"{"user_info":{"auth":0}}"#, XtreamClient.Failure.wrongLogin), ("<html>busy</html>", .refused), (#"{"epg_listings":[{"title":"cut o"#, .refused),
                               (#"{"error":"busy"}"#, .refused), (#"{"epg_listings":"busy"}"#, .refused), (#"{"epg_listings":{"error":"busy"}}"#, .refused)] {
            XCTAssertThrowsError(try XtreamReply.table(Data(bad.utf8)), bad) { XCTAssertEqual($0 as? XtreamClient.Failure, failure) }
        }
    }

    /// Nor is an error sent as its only entry an empty table.
    func testATableWithNothingToReadIsRefused() throws {
        XCTAssertThrowsError(try XtreamReply.table(Data(#"{"epg_listings":[{"error":"busy"}]}"#.utf8)))
        XCTAssertEqual(try XtreamReply.table(Data(#"{"epg_listings":[]}"#.utf8)), [])
    }

    func testAHugeTableIsRefused() async {
        let huge = Data(#"{"epg_listings":[]}"#.utf8) + Data(repeating: 0x20, count: XtreamClient.largestTable)
        let client = XtreamClient(send: { _ in (huge, 200) }, wait: { _ in })
        do {
            _ = try await client.table(Self.login, streamID: 7)
            XCTFail("It should have been refused")
        } catch { XCTAssertEqual(error as? XtreamClient.Failure, .refused) }
    }

    // MARK: The list

    func testHowFarBack() {
        XCTAssertNil(LivePast.reach(days: nil))
        XCTAssertEqual(LivePast.reach(days: 7), 7 * 86_400 - 600)
        XCTAssertEqual(LivePast.reach(days: 1), 86_400 - 600)
        XCTAssertEqual(LivePast.reach(days: 30), 14 * 86_400 - 600)
        // It doesn't say, or says something that can't be days.
        for odd in [0, -3, 60, 10_080, .max] { XCTAssertEqual(LivePast.reach(days: odd), 86_400 - 600, String(odd)) }
    }

    private func past(_ table: [XtreamPastListing], guide: [XtreamListing] = [], reach: TimeInterval = 86_400 - 600, now: String, hourOffset: Int = 0) -> [LivePastProgramme] {
        LivePast.programmes(LivePlaylistTimeline.tidy(table), guide: guide, reach: reach, now: date(now), hourOffset: hourOffset)
    }

    private func text(_ programmes: [LivePastProgramme]) -> [String] {
        programmes.map { programme in
            let time = String(XtreamClock.text(Int(programme.start.timeIntervalSince1970), offset: 0).suffix(5))
            return "\(time) \(programme.title ?? "-")\(programme.isKept ? "" : " x")"
        }
    }

    /// When an open list has more to say: by the table, whatever the guide has.
    func testWhenWhatsOnNowEnds() {
        let table = LivePlaylistTimeline.tidy([listing("2026-12-31 20:00:00", "2026-12-31 20:30:00"), listing("2026-12-31 20:30:00", "2026-12-31 21:30:00")])
        XCTAssertEqual(LivePast.nextEnd(table, guide: [], now: date("2026-12-31 20:10:00")), date("2026-12-31 20:30:00"))
        XCTAssertEqual(LivePast.nextEnd(table, guide: [], now: date("2026-12-31 22:10:00"), hourOffset: 0), date("2026-12-31 23:00:00"))
    }

    /// The table, then the guide kept here, then hours. What's on now isn't
    /// in it, nor anything later or from before the edge.
    func testThePastIsPutTogether() {
        let table = [listing("2026-12-31 15:30:00", "2026-12-31 17:00:00", "Too old"), listing("2026-12-31 20:00:00", "2026-12-31 21:00:00", "One"),
                     listing("2026-12-31 21:00:00", "2026-12-31 21:30:00", ""), listing("2026-12-31 21:30:00", "2026-12-31 22:30:00", "On now"),
                     listing("2026-12-31 22:30:00", "2026-12-31 23:30:00", "Later")]
        let guide = [XtreamListing(start: at("2026-12-31 18:00:00"), end: at("2026-12-31 19:00:00"), title: "From the guide", overview: "Words"),
                     XtreamListing(start: at("2026-12-31 20:10:00"), end: at("2026-12-31 20:50:00"), title: "Not this", overview: nil)]
        let programmes = past(table, guide: guide, reach: 6 * 3600, now: "2026-12-31 22:00:00")
        XCTAssertEqual(text(programmes), ["21-00 -", "20-00 One", "19-00 -", "18-00 From the guide", "17-00 -"])
        XCTAssertEqual(programmes.map(\.overview), [nil, nil, nil, "Words", nil])
        XCTAssertEqual(Set(programmes.map(\.id)).count, programmes.count)
        // Nothing but hours, none of them unfinished, by a clock on the half.
        XCTAssertEqual(text(past([], reach: 3 * 3600, now: "2026-12-31 22:10:00", hourOffset: 1800)), ["20-30 -", "19-30 -"])
        XCTAssertEqual(text(past([], reach: 3 * 3600, now: "2026-12-31 22:00:00")), ["21-00 -", "20-00 -", "19-00 -"])
    }

    /// A no is only believed beside a yes.
    func testWhatIsNotKept() {
        func list(_ kept: Bool?...) -> [String] {
            text(past(kept.enumerated().map { listing("2026-12-31 1\($0.offset):00:00", "2026-12-31 1\($0.offset + 1):00:00", "P", isKept: $0.element) },
                      reach: 3 * 3600, now: "2026-12-31 13:00:00"))
        }
        XCTAssertEqual(list(false, false, false), ["12-00 P", "11-00 P", "10-00 P"])
        XCTAssertEqual(list(false, nil, true), ["12-00 P", "11-00 P", "10-00 P x"])
        XCTAssertEqual(list(nil, nil, nil), ["12-00 P", "11-00 P", "10-00 P"])
    }

    /// Repeats, overlaps, one that lasts days and a great many: in order, none
    /// over another and each with a start of its own.
    func testAnUntidyTable() {
        let now = at("2026-12-31 22:00:00")
        var table = (0..<1000).map { place -> XtreamPastListing in
            let start = now - 1000 * 900 + place * 900
            return XtreamPastListing(start: start, end: start + 900 + (place % 3 == 0 ? 400 : 0), title: "P\(place)", overview: nil)
        }
        table.append(table[500])
        table.append(XtreamPastListing(start: now - 40 * 3600 - 450, end: now - 3600, title: "Days", overview: nil))
        table.reverse()
        let programmes = past(table, reach: 14 * 86_400 - 600, now: "2026-12-31 22:00:00")
        XCTAssertGreaterThan(programmes.count, 1000)
        for (later, earlier) in zip(programmes, programmes.dropFirst()) {
            XCTAssertLessThanOrEqual(earlier.end, later.start)
            XCTAssertLessThan(earlier.start, later.start)
        }
        // Still on after a day and a half, so it's for Start Over.
        XCTAssertEqual(past([listing("2026-12-30 10:00:00", "2027-01-01 08:00:00", "Long")], now: "2026-12-31 22:00:00").count, 0)
    }

    /// By the viewer's own days, one of which has 25 hours in it.
    func testDaysAreTheViewers() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/London"))
        // 23:00 UTC on the 24th is midnight in London, and the 25th's ends at
        // midnight UTC.
        let days = LivePast.days(past([], reach: 47 * 3600, now: "2026-10-26 01:00:00"), calendar: calendar)
        XCTAssertEqual(days.map(\.date), [date("2026-10-26 00:00:00"), date("2026-10-24 23:00:00"), date("2026-10-23 23:00:00")])
        XCTAssertEqual(days.map(\.programmes.count), [1, 25, 21])
        XCTAssertEqual(days[1].programmes.first?.start, date("2026-10-25 23:00:00"))
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Kolkata"))
        XCTAssertEqual(LivePast.days(past([listing("2026-12-31 18:00:00", "2026-12-31 19:00:00")], reach: 5 * 3600, now: "2026-12-31 21:00:00"), calendar: calendar)
            .map(\.programmes.count), [2, 3])
        XCTAssertEqual(LivePast.days([], calendar: calendar), [])
    }
}

/// The store over a service that keeps some channels' past.
@MainActor
final class LiveCatchUpStoreTests: XCTestCase {
    private var service: CatchUpService!
    private var saved: [LiveScope: Data] = [:]
    private var passwords: [String: String] = [:]
    private var scope: LiveScope? = LiveScope(server: "server-a", profile: "one")
    private var isOn = true
    /// 2027-01-15 08:00:00 UTC.
    private var now = Date(timeIntervalSince1970: 1_800_000_000)
    private static let form = LivePlaylistForm(address: "http://tv.example:8080", username: "harbour", password: "tide-4417")

    override func setUp() async throws { service = CatchUpService() }

    private func makeStore() -> LivePlaylistStore {
        LivePlaylistStore(environment: LivePlaylistEnvironment(
            scope: { [weak self] in self?.scope }, isOn: { [weak self] in self?.isOn ?? false }, now: { [weak self] in self?.now ?? Date() },
            client: service.client, disk: LivePlaylistDiskCache(folder: nil),
            load: { [weak self] in self?.saved[$0] }, save: { [weak self] in self?.saved[$1] = $0 },
            password: { [weak self] in self?.passwords[$0] },
            savePassword: { [weak self] password, id in
                self?.passwords[id] = password
                return self != nil
            },
            removePassword: { [weak self] in self?.passwords[$0] = nil }))
    }

    private func wait(_ what: String, for condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Still waiting for \(what)", file: file, line: line)
    }

    private func added() async throws -> (LivePlaylistStore, channels: [LiveBroadcast]) {
        let store = makeStore(), playlist = try await store.add(Self.form)
        let channels = store.broadcasts(in: .playlist(id: playlist.id))
        // The guide that's read behind it.
        try await wait("the refresh") { store.refreshState(of: playlist.id)?.running == nil }
        service.clear()
        return (store, channels)
    }

    private func span(_ hoursAgo: Double, _ hours: Double = 1) -> LiveArchiveSpan {
        LiveArchiveSpan(start: now.addingTimeInterval(-hoursAgo * 3600), end: now.addingTimeInterval((hours - hoursAgo) * 3600))
    }

    func testReachIsOnlyForChannelsThatKeepTheirPast() async throws {
        let (store, channels) = try await added()
        let reaches: [TimeInterval?] = [604_200, nil, 85_800, nil]
        XCTAssertEqual(channels.map { store.reach(of: $0) }, reaches)
        // As a favourite was saved, before its channel kept any.
        var old = channels[0]
        old.catchUpDays = nil
        XCTAssertEqual(store.reach(of: old), 7 * 86_400 - 600)
        XCTAssertEqual(service.actions, [])
        store.remove(channels[0].playlistID)
        XCTAssertNil(store.reach(of: channels[0]))
    }

    /// A channel with no past costs nothing, whoever asks about it.
    func testNothingIsAskedForWithoutCatchUp() async throws {
        let (store, channels) = try await added()
        let none = await store.archive(for: channels[1], span(3))
        XCTAssertEqual(none, [])
        XCTAssertNil(store.startOver(of: channels[1]))
        let list = LivePastProgrammes(channels[1], store: store)
        list.open()
        try await wait("the list") { list.state == .empty }
        XCTAssertEqual(service.actions, [])
    }

    func testAnArchiveIsAskedForByTheServicesClock() async throws {
        let (store, channels) = try await added()
        var addresses = await store.archive(for: channels[0], span(3)).map(\.absoluteString)
        XCTAssertEqual(addresses, ["http://tv.example:8080/timeshift/harbour/tide-4417/60/2027-01-15:10-30/1.ts", "http://tv.example:8080/timeshift/harbour/tide-4417/60/2027-01-15:10-30/1.m3u8",
                                   "http://tv.example:8080/streaming/timeshift.php?username=harbour&password=tide-4417&stream=1&start=2027-01-15:10-30&duration=60"])
        addresses = await store.archive(for: channels[0], span(-1)).map(\.absoluteString)
        XCTAssertEqual(addresses, [], "It hasn't been on yet")
        XCTAssertEqual(service.actions, [])
        // Nothing with the login in it is saved.
        let text = saved.values.map { String(decoding: $0, as: UTF8.self) }.joined()
        XCTAssertTrue(text.contains("clock"))
        XCTAssertFalse(text.contains("tide-4417") || text.contains("timeshift"))
    }

    /// Saved before the clock was kept: it opens, and the clock is asked for
    /// once, when it's first needed.
    func testAPlaylistSavedBeforeThisStillOpens() async throws {
        let (_, channels) = try await added()
        let owner = try XCTUnwrap(scope)
        var document = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(saved[owner])) as? [String: Any])
        document["entries"] = try XCTUnwrap(document["entries"] as? [[String: Any]]).map { $0.filter { $0.key != "clock" } }
        saved[owner] = try JSONSerialization.data(withJSONObject: document)
        let store = makeStore()
        XCTAssertEqual(store.playlists.count, 1)
        // Not answering, it says nothing rather than something wrong.
        service.status = 404
        let none = await store.archive(for: channels[0], span(3))
        XCTAssertEqual(none, [])
        service.status = 200
        for _ in 0..<2 {
            let addresses = await store.archive(for: channels[0], span(3)).map(\.absoluteString)
            XCTAssertEqual(addresses.first, "http://tv.example:8080/timeshift/harbour/tide-4417/60/2027-01-15:10-30/1.ts")
        }
        XCTAssertEqual(service.actions, ["", ""])
    }

    func testThePastIsListedByDay() async throws {
        let (store, channels) = try await added()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let list = LivePastProgrammes(channels[0], store: store, calendar: calendar)
        XCTAssertEqual(service.actions, [], "Nothing until it opens")
        list.open()
        list.open()
        try await wait("the list") { list.state == .listed }
        XCTAssertEqual(service.actions, ["get_simple_data_table"])
        XCTAssertEqual(list.days.count, 8)
        XCTAssertEqual(list.days[0].programmes.first?.title, "Night Ferry")
        XCTAssertEqual(list.days[0].programmes.first?.start, now.addingTimeInterval(-5400))
        XCTAssertTrue(list.days.dropFirst(2).allSatisfy { $0.programmes.allSatisfy { $0.title == nil } })
        // Its own time says half an hour more than the clock does.
        let addresses = await store.archive(for: channels[0], LiveArchiveSpan(start: now.addingTimeInterval(-5400), end: now.addingTimeInterval(-1800))).map(\.absoluteString)
        XCTAssertEqual(addresses.first?.contains("/60/2027-01-15:12-30/"), true)

        // Opened again soon, it's listed from memory. Later, it's asked for.
        let again = LivePastProgrammes(channels[0], store: store, calendar: calendar)
        again.open()
        try await wait("the list again") { again.state == .listed }
        XCTAssertEqual(again.days, list.days)
        XCTAssertEqual(service.actions.count, 1)
        now += 400
        again.tryAgain()
        try await wait("a new table") { service.actions.count == 2 && again.state == .listed }
    }

    /// Dispatcharr leaves out what has been on unless it's told how many days
    /// are wanted, and says 0 of everything that isn't over.
    func testAServiceThatHasToBeAskedForThePast() async throws {
        service.keepsPastBack = true
        let (store, channels) = try await added()
        let list = LivePastProgrammes(channels[0], store: store)
        list.open()
        try await wait("the list") { list.state == .listed }
        XCTAssertEqual(service.actions, ["get_simple_data_table", "get_simple_data_table"])
        XCTAssertEqual(service.days, ["", "7"])
        let named = list.days.flatMap(\.programmes).filter { $0.title != nil }
        XCTAssertEqual(named.map(\.title), ["Night Ferry", "The Tide Tables"])
        XCTAssertTrue(named.allSatisfy(\.isKept))
    }

    /// What's on joins the list as it ends, and can be played.
    func testWhatWasOnWhenItWasAskedIsKept() async throws {
        service.keepsPastBack = true
        let listings = try await service.client.table(.init(server: URL(string: "http://tv.example:8080")!, username: "harbour", password: "tide-4417"),
                                                      streamID: 1, days: 7, now: now)
        XCTAssertEqual(listings.map(\.isKept), [true, true, nil])
        let past = LivePast.programmes(listings, guide: [], reach: 86_400, now: now + 1_860)
        XCTAssertEqual(past.first?.title, "Slow Boat to Nowhere")
        XCTAssertEqual(past.first?.isKept, true)
    }

    /// The first table stands when the second can't be had, and the viewer isn't
    /// told of it.
    func testASecondAskThatFailsLosesNothing() async throws {
        service.keepsPastBack = true
        service.refusesDays = true
        let (store, channels) = try await added()
        let list = LivePastProgrammes(channels[0], store: store)
        list.open()
        try await wait("the list") { list.state == .listed }
        XCTAssertEqual(service.days, ["", "7"])
        XCTAssertFalse(list.days.isEmpty, "Plain hours, and no word of a failure")
        let listings = try await service.client.table(.init(server: URL(string: "http://tv.example:8080")!, username: "harbour", password: "tide-4417"),
                                                      streamID: 1, days: 7, now: now)
        XCTAssertEqual(listings.map(\.title), ["Slow Boat to Nowhere"], "what the first one said is kept")
    }

    func testAServiceThatDoesntAnswer() async throws {
        let (store, channels) = try await added()
        service.status = 503
        let list = LivePastProgrammes(channels[0], store: store)
        list.open()
        try await wait("the failure") { list.state == .failed(.unreachable) }
        XCTAssertFalse(list.days.isEmpty, "The hours may still play")
        service.status = 200
        list.tryAgain()
        XCTAssertEqual(list.state, .loading)
        try await wait("the list") { list.state == .listed }
        // One with no such page still has its hours.
        now += 400
        service.status = 404
        list.tryAgain()
        try await wait("the hours") { list.state == .listed }
        XCTAssertFalse(list.days.isEmpty)
        // Something else in its place isn't the same as having none.
        service.status = 200
        service.isBroken = true
        list.tryAgain()
        try await wait("the broken table") { list.state == .failed(.unreachable) }
        XCTAssertFalse(list.days.isEmpty)
        service.isBroken = false
        // And one that no longer takes the login has nothing to play.
        service.status = 401
        list.tryAgain()
        try await wait("the login") { list.state == .failed(.wrongLogin) }
        XCTAssertEqual(list.days, [])
    }

    /// Never two at once. A list that closes, another that opens, a profile
    /// that switches and a playlist that goes all stop the one under way, and
    /// what it says afterwards isn't used.
    func testOneIsReadAtATimeAndStopsWhenItsNotWanted() async throws {
        let (store, channels) = try await added()
        service.hold = true
        let first = LivePastProgrammes(channels[0], store: store), second = LivePastProgrammes(channels[2], store: store)
        first.open()
        try await wait("the first") { service.held == 1 }
        first.close()
        try await wait("it to stop") { service.held == 0 }
        XCTAssertEqual(first.state, .loading)
        first.open()
        try await wait("the first again") { service.held == 1 }
        second.open()
        try await wait("the second") { service.actions.count == 3 && service.held == 1 }
        XCTAssertEqual(service.mostHeld, 1)

        scope = LiveScope(server: "server-a", profile: "two")
        _ = store.playlists
        try await wait("the profile") { service.held == 0 && second.state == .empty }
        XCTAssertEqual(second.days, [])

        scope = LiveScope(server: "server-a", profile: "one")
        second.open()
        try await wait("the next") { service.held == 1 }
        store.remove(channels[2].playlistID)
        try await wait("the playlist") { service.held == 0 && second.state == .empty }
        XCTAssertEqual(service.mostHeld, 1)
    }

    /// The same numbers are other channels on another account.
    func testAnAnswerForTheAccountBeforeIsntUsed() async throws {
        let (store, channels) = try await added()
        service.hold = true
        service.ignoresCancelling = true
        let list = LivePastProgrammes(channels[0], store: store)
        list.open()
        try await wait("the request") { service.held == 1 }
        var other = Self.form
        other.username = "lantern"
        try await store.signIn(channels[0].playlistID, other)
        service.hold = false
        try await wait("the answer") { service.held == 0 && list.state == .empty }
        XCTAssertEqual(list.days, [])
        list.tryAgain()
        try await wait("the new account's") { list.state == .listed }
        XCTAssertEqual(service.users.last, "lantern")
    }

    func testStartOverNeedsAStartWithinReach() async throws {
        let (store, channels) = try await added()
        XCTAssertNil(store.startOver(of: channels[0]), "The guide hasn't been read")
        store.guide.show([channels[0].id, channels[2].id])
        try await wait("the guide") { store.startOver(of: channels[0]) != nil }
        XCTAssertEqual(store.startOver(of: channels[0]), LiveArchiveSpan(start: now.addingTimeInterval(-1800), end: now.addingTimeInterval(1800)))
        store.guide.show([])
        now += 1801
        XCTAssertNil(store.startOver(of: channels[0]), "Nothing is known of what's on now")
    }
}

/// An Xtream service with two channels that keep their past and two that
/// don't. Its clock is five and a half hours ahead of UTC.
private final class CatchUpService: @unchecked Sendable {
    private let lock = NSLock()
    private var asked: [(user: String, action: String, days: String)] = []
    private var holding = 0, most = 0
    private var _status = 200, _hold = false, _ignores = false, _isBroken = false, _keepsPastBack = false, _refusesDays = false

    /// What everything is answered with.
    var status: Int { get { lock.withLock { _status } } set { lock.withLock { _status = newValue } } }
    /// Tables wait until this is false, or they're cancelled.
    var hold: Bool { get { lock.withLock { _hold } } set { lock.withLock { _hold = newValue } } }
    var ignoresCancelling: Bool { get { lock.withLock { _ignores } } set { lock.withLock { _ignores = newValue } } }
    /// Tables are a web page.
    var isBroken: Bool { get { lock.withLock { _isBroken } } set { lock.withLock { _isBroken = newValue } } }
    /// Tables are as Dispatcharr's: nothing that's over without `prev_days`.
    var keepsPastBack: Bool { get { lock.withLock { _keepsPastBack } } set { lock.withLock { _keepsPastBack = newValue } } }
    var refusesDays: Bool { get { lock.withLock { _refusesDays } } set { lock.withLock { _refusesDays = newValue } } }
    var days: [String] { lock.withLock { asked.map(\.days) } }
    var held: Int { lock.withLock { holding } }
    var mostHeld: Int { lock.withLock { most } }
    var actions: [String] { lock.withLock { asked.map(\.action) } }
    var users: [String] { lock.withLock { asked.map(\.user) } }
    func clear() { lock.withLock { asked = [] } }

    var client: XtreamClient {
        XtreamClient(send: { [self] request in
            let items = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: true)?.queryItems } ?? []
            func value(_ name: String) -> String { items.first { $0.name == name }?.value ?? "" }
            lock.withLock { asked.append((value("username"), value("action"), value("prev_days"))) }
            if value("action") == "get_simple_data_table" {
                lock.withLock { holding += 1; most = max(most, holding) }
                defer { lock.withLock { holding -= 1 } }
                while hold { if ignoresCancelling { await Self.nap() } else { try await Task.sleep(for: .milliseconds(5)) } }
            }
            if isBroken, value("action") == "get_simple_data_table" { return (Data("<html>busy</html>".utf8), 200) }
            if keepsPastBack, status == 200, value("action") == "get_simple_data_table" {
                let days = value("prev_days")
                return !days.isEmpty && refusesDays ? (Data(), 503) : (Data(Self.dispatcharr(withPast: !days.isEmpty).utf8), 200)
            }
            return status == 200 ? (Data(Self.answer(value("action")).utf8), 200) : (Data(), status)
        }, wait: { _ in })
    }

    /// Goes on through a cancellation, as an answer already on its way does.
    private static func nap() async { await Task.detached { try? await Task.sleep(for: .milliseconds(5)) }.value }

    /// As Dispatcharr 0.35 writes it: stamps as text, titles packed, UTC, and
    /// an archive only of what's over.
    private static func dispatcharr(withPast: Bool) -> String {
        func entry(_ title: String, _ start: Int, _ stop: Int, _ written: String, _ kept: Int) -> String {
            #"{"id":"\#(start)","epg_id":"12","title":"\#(Data(title.utf8).base64EncodedString())","lang":"","start":"\#(written)","end":"","description":"","channel_id":"12","start_timestamp":"\#(start)","stop_timestamp":"\#(stop)","stream_id":"1","now_playing":\#(1 - kept),"has_archive":\#(kept)}"#
        }
        let over = [entry("The Tide Tables", 1_799_991_000, 1_799_994_600, "2027-01-15 05:30:00", 1), entry("Night Ferry", 1_799_994_600, 1_799_998_200, "2027-01-15 06:30:00", 1)]
        let on = entry("Slow Boat to Nowhere", 1_799_998_200, 1_800_001_800, "2027-01-15 07:30:00", 0)
        return #"{"epg_listings":["# + ((withPast ? over : []) + [on]).joined(separator: ",") + "]}"
    }

    private static func answer(_ action: String) -> String {
        switch action {
        case "": #"{"user_info":{"auth":1,"status":"Active","exp_date":"1900000000","max_connections":"1","allowed_output_formats":["m3u8","ts"]},"server_info":{"timezone":"Asia/Kolkata","timestamp_now":1800000000,"time_now":"2027-01-15 13:30:00"}}"#
        case "get_live_categories": #"[{"category_id":"1","category_name":"Docks"}]"#
        case "get_live_streams": #"[{"stream_id":1,"name":"Harbour One","category_id":"1","tv_archive":1,"tv_archive_duration":"7"},{"stream_id":2,"name":"Lantern","category_id":"1","tv_archive":0,"tv_archive_duration":0},{"stream_id":3,"name":"Tide","category_id":"1","tv_archive":1,"tv_archive_duration":0},{"stream_id":4,"name":"Gull","category_id":"1"}]"#
        // On now, since half past seven.
        case "get_short_epg": #"{"epg_listings":[{"title":"Slow Boat to Nowhere","start_timestamp":1799998200,"stop_timestamp":1800001800}]}"#
        case "get_simple_data_table": #"{"epg_listings":[{"title":"Night Ferry","start":"2027-01-15 12:30:00","start_timestamp":1799994600,"stop_timestamp":1799998200,"has_archive":0},{"title":"Slow Boat to Nowhere","start":"2027-01-15 13:00:00","start_timestamp":1799998200,"stop_timestamp":1800001800,"has_archive":0}]}"#
        default: "[]"
        }
    }
}
