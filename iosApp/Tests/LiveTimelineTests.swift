import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Live's timetable is worked out from the clock, so it has to give the same
/// answer whoever asks, whenever they ask and however much they ask for.
final class LiveTimelineTests: XCTestCase {
    private static let now = 1_798_000_000
    private static let day = 24 * 3600

    // MARK: Always on

    /// Minutes, months and ten years after a channel began, whatever is in it.
    func testAnyWindowIsPartOfALargerOne() throws {
        for library in LiveSample.libraries {
            for age in [5 * 60, 100 * Self.day, 3653 * Self.day] {
                let timeline = library.timeline(anchor: Self.now - age)
                let large = timeline.programmes(from: Self.date(-Self.day), to: Self.date(3 * Self.day))
                let label = "\(library.name), \(age / Self.day) days old"
                XCTAssertTrue(zip(large, large.dropFirst()).allSatisfy { $0.end == $1.start }, "\(label) has a gap")
                XCTAssertLessThanOrEqual(try XCTUnwrap(large.first).start, Self.date(-Self.day), label)
                XCTAssertGreaterThanOrEqual(try XCTUnwrap(large.last).end, Self.date(3 * Self.day), label)
                for (start, length) in [(0, 1), (77, 3600), (-40_000, 5 * 3600), (90_000, 28 * 3600)] {
                    let small = timeline.programmes(from: Self.date(start), to: Self.date(start + length))
                    XCTAssertEqual(small, large.filter { $0.end > Self.date(start) && $0.start < Self.date(start + length) }, label)
                }
            }
        }
    }

    func testEachTitleKeepsItsOwnLength() throws {
        let timeline = LiveSample(films: 5, series: 3).timeline(anchor: Self.now)
        for programme in timeline.programmes(from: Self.date(0), to: Self.date(2 * Self.day)) {
            XCTAssertEqual(programme.seconds, try XCTUnwrap(programme.episode?.seconds ?? programme.title.seconds).rounded())
        }
    }

    func testTheSameTitleNeverPlaysTwiceRunning() {
        for library in LiveSample.libraries where library.films + library.series > 1 {
            for seed in 0..<20 {
                let list = library.timeline(seed: UInt64(seed), anchor: Self.now)
                    .programmes(from: Self.date(0), to: Self.date(20 * Self.day))
                XCTAssertTrue(zip(list, list.dropFirst()).allSatisfy { $0.title.id != $1.title.id }, "\(library.name), seed \(seed)")
            }
        }
    }

    // MARK: Everything has its turn

    func testFilmsAllPlayBeforeAnyRepeats() {
        let list = Self.fromTheStart(LiveSample(films: 60, series: 0).timeline(anchor: Self.now), days: 12).map(\.contentID)
        XCTAssertEqual(Set(list.prefix(60)).count, 60)
        XCTAssertEqual(Set(list[60..<120]).count, 60)
        XCTAssertNotEqual(Array(list.prefix(60)), Array(list[60..<120]), "Each round is shuffled anew")
    }

    func testASeriesPlaysEverySeasonThenBeginsAgain() {
        let library = LiveSample(films: 0, series: 1, episodes: 100)
        let all = library.lineup.episodes["s0"]!.map(\.id)
        var options = LiveOptions()
        options.playsInOrder = true
        let ordered = Self.fromTheStart(library.timeline(options: options, anchor: Self.now, isSeries: true), days: 6).map(\.contentID)
        XCTAssertEqual(Array(ordered.prefix(100)), all, "It begins with its first episode when added")
        XCTAssertEqual(Array(ordered[100..<130]), Array(all.prefix(30)))

        let shuffled = Self.fromTheStart(library.timeline(anchor: Self.now, isSeries: true), days: 6).map(\.contentID)
        XCTAssertEqual(Set(shuffled.prefix(100)), Set(all))
        XCTAssertNotEqual(Array(shuffled.prefix(100)), all)
    }

    func testASeriesInAMixedChannelGivesItsNextEpisodeEachRound() {
        let library = LiveSample(films: 4, series: 2, episodes: 12)
        let list = Self.fromTheStart(library.timeline(anchor: Self.now), days: 14)
        for (id, episodes) in library.lineup.episodes {
            let aired = list.filter { $0.title.id == id }.compactMap { programme in episodes.firstIndex { $0.id == programme.contentID } }
            XCTAssertGreaterThan(aired.count, episodes.count)
            XCTAssertTrue(zip(aired, aired.dropFirst()).allSatisfy { ($0 + 1) % episodes.count == $1 }, id)
        }
    }

    /// More series than play at once take turns, and none is passed over.
    func testABigStudioGetsThroughEverything() {
        let library = LiveSample(films: 6, series: 30, episodes: 10)
        let timeline = library.timeline(anchor: Self.now)
        XCTAssertEqual(timeline.channel.rotation?.sets, 3)
        let list = Self.fromTheStart(timeline, days: 160)
        let every = library.lineup.titles.filter { $0.kind == .movie }.map(\.id) + library.lineup.episodes.values.flatMap { $0.map(\.id) }
        XCTAssertEqual(Set(list.map(\.contentID)), Set(every))
        for (id, episodes) in library.lineup.episodes {
            let aired = list.filter { $0.title.id == id }.compactMap { programme in episodes.firstIndex { $0.id == programme.contentID } }
            // A turn begins at or before where the last one ended.
            XCTAssertFalse(zip(aired, aired.dropFirst()).contains { (2..<(episodes.count - 5)).contains(($1 - $0 + episodes.count) % episodes.count) }, id)
        }
    }

    /// Only the sets on now and next are read, however big the library.
    func testABigStudioNeedsTwoSetsAtMost() {
        let channel = LiveSample(films: 0, series: 300).timeline(anchor: Self.now).channel
        for hour in 0..<(60 * 24) {
            let now = Self.date(hour * 3600)
            XCTAssertLessThanOrEqual(LiveTimeline.sets(channel, from: now, to: now.addingTimeInterval(LiveWindow.ahead)).count, 2)
        }
    }

    func testASetWithNothingToPlayGivesUpItsTurn() throws {
        var library = LiveSample(films: 0, series: 30)
        let rotation = try XCTUnwrap(LiveRotation(library.lineup.titles))
        for title in library.lineup.titles where rotation.set(of: title.id, seed: 7) == 1 { library.lineup.episodes[title.id] = [] }
        let timeline = library.timeline(seed: 7, anchor: Self.now)
        let list = timeline.programmes(from: Self.date(rotation.turn + rotation.turn / 4), to: Self.date(rotation.turn * 3 / 2))
        XCTAssertFalse(list.isEmpty)
        XCTAssertTrue(zip(list, list.dropFirst()).allSatisfy { $0.end == $1.start })
    }

    // MARK: Changes

    /// Whatever happens to the library, what's on plays to its end, nothing
    /// is missed out after it, and each series goes on to its next episode.
    func testAChangeCarriesOnFromWhatsOn() throws {
        for library in LiveSample.libraries where library.films + library.series < 25 {
            for moment in stride(from: 0, to: 40 * 2711, by: 2711) {
                let old = library.timeline(anchor: Self.now - 200 * Self.day)
                let onNow = try XCTUnwrap(old.programme(at: Self.date(moment)))
                var grown = library
                grown.lineup.titles.append(LiveSample.film("new", seconds: 6000))
                for id in library.lineup.episodes.keys { grown.lineup.episodes[id]?.append(LiveSample.episode(id, season: 99, number: 1)) }
                let new = old.changing(to: grown.pools(for: old.channel), now: Self.now + moment)

                let label = "\(library.name) at \(moment)"
                let list = new.programmes(from: Self.date(moment), to: Self.date(moment + 3 * Self.day))
                XCTAssertEqual(list.first?.contentID, onNow.contentID, label)
                XCTAssertEqual(list.first?.end, onNow.end, label)
                XCTAssertTrue(zip(list, list.dropFirst()).allSatisfy { $0.end == $1.start && $0.title.id != $1.title.id }, label)
                for id in library.lineup.episodes.keys {
                    func episodes(_ timeline: LiveTimeline) -> [String] {
                        timeline.programmes(from: Self.date(moment), to: Self.date(moment + 20 * Self.day)).filter { $0.title.id == id }.map(\.contentID)
                    }
                    let next = episodes(new)[1]
                    XCTAssertTrue(next == episodes(old)[1] || next == "\(id)x99x1", "\(label): \(id)")
                }
            }
        }
    }

    /// Several changes while one title is on, then for a week: never a gap.
    func testChangesInQuickSuccessionLeaveNoGap() throws {
        for seed in 0..<30 {
            var library = LiveSample(films: 9, series: 3)
            var timeline = library.timeline(seed: UInt64(seed), anchor: Self.now - 50 * Self.day)
            for step in 0..<40 {
                let moment = step < 12 ? step * 240 : step * 15_000
                if step.isMultiple(of: 3) {
                    library.lineup.titles.append(LiveSample.film("new\(step)", seconds: 5000 + Double(step)))
                } else if step.isMultiple(of: 5) {
                    var channel = timeline.channel
                    channel.seed = UInt64(step * 100 + seed)
                    timeline = timeline.following(channel, pools: library.pools(for: channel), now: Self.now + moment)
                } else {
                    library.lineup.titles.remove(at: step % 5)
                }
                let onNow = try XCTUnwrap(timeline.programme(at: Self.date(moment)))
                timeline = timeline.changing(to: library.pools(for: timeline.channel), now: Self.now + moment)
                let list = timeline.programmes(from: Self.date(moment), to: Self.date(moment + 2 * Self.day))
                XCTAssertEqual(list.first?.id, onNow.id, "Seed \(seed), step \(step)")
                XCTAssertTrue(zip(list, list.dropFirst()).allSatisfy { $0.end == $1.start }, "Seed \(seed), step \(step) has a gap")
            }
        }
    }

    /// A second device that sees the same library and the synced channel gets
    /// the same timetable, without knowing what the first one saw before.
    func testDevicesAgreeAfterAChange() throws {
        let library = LiveSample(films: 12, series: 5), old = library.timeline(anchor: Self.now - 90 * Self.day)
        var smaller = library
        smaller.lineup.titles.removeAll { $0.id == "f3" }
        let pools = smaller.pools(for: old.channel)
        let here = old.changing(to: pools, now: Self.now)
        XCTAssertNotEqual(here.channel, old.channel)
        let synced = try JSONDecoder().decode(LiveChannel.self, from: JSONEncoder().encode(here.channel))
        let there = LiveTimeline(synced, pools: pools)
        XCTAssertEqual(there.programmes(from: Self.date(4 * 3600), to: Self.date(9 * Self.day)),
                       here.programmes(from: Self.date(4 * 3600), to: Self.date(9 * Self.day)))
        // Its own old titles don't move the channel a second time.
        let behind = LiveTimeline(synced, pools: library.pools(for: old.channel))
        XCTAssertEqual(behind.changing(to: pools, now: Self.now + 5000).channel, synced)
        XCTAssertEqual(here.changing(to: pools, now: Self.now + 9000).channel, here.channel, "The same titles change nothing")
    }

    func testWatchingOnlyWhatsNewLeavesOutTheRestInTurn() throws {
        let library = LiveSample(films: 0, series: 1, episodes: 10)
        var options = LiveOptions(playsInOrder: true)
        options.unwatchedOnly = true
        var timeline = library.timeline(options: options, anchor: Self.now, isSeries: true)
        var watched = library
        XCTAssertEqual(timeline.programme(at: Self.date(1))?.episode?.number, 1)
        for number in [1, 2, 5] { XCTAssertTrue(watched.lineup.setWatched("s0x1x\(number)", true)) }
        timeline = timeline.changing(to: watched.pools(for: timeline.channel), now: Self.now + 10)
        let list = timeline.programmes(from: Self.date(10), to: Self.date(Self.day))
        XCTAssertEqual(list.prefix(6).compactMap(\.episode?.number), [1, 3, 4, 6, 7, 8], "What's on stays to its end")
        for number in 1...10 { _ = watched.lineup.setWatched("s0x1x\(number)", true) }
        XCTAssertTrue(LiveTimeline(timeline.channel, pools: watched.pools(for: timeline.channel)).isEmpty)
        XCTAssertTrue(watched.lineup.isPlayable, "So the page can say it's all been watched")
    }

    func testShuffleAgainWaitsForWhatsOn() throws {
        let old = LiveSample(films: 20, series: 2).timeline(anchor: Self.now - Self.day)
        var channel = old.channel
        channel.seed = 4242
        let new = old.following(channel, pools: old.pools.mapValues { $0.shuffled(4242) }, now: Self.now)
        let before = old.programmes(from: Self.date(0), to: Self.date(Self.day)), after = new.programmes(from: Self.date(0), to: Self.date(Self.day))
        XCTAssertEqual(after.first, before.first)
        XCTAssertEqual(after[1].start, before[0].end)
        let earlier = new.programmes(from: Self.date(-Self.day), to: Self.date(1))
        XCTAssertEqual(earlier.last, before.first)
        XCTAssertGreaterThan(earlier.count, 5, "What was on before is still there to look back at")
        XCTAssertTrue(zip(earlier, earlier.dropFirst()).allSatisfy { $0.end <= $1.start })
        XCTAssertNotEqual(after.map(\.contentID), before.map(\.contentID))
    }

    func testATitleThatWontPlayIsReplacedInPlace() throws {
        for library in [LiveSample(films: 8, series: 0), LiveSample(films: 3, series: 3)] {
            var timeline = library.timeline(anchor: Self.now)
            let before = timeline.programmes(from: Self.date(0), to: Self.date(Self.day)), broken = before[1].contentID
            timeline.block([broken])
            let after = timeline.programmes(from: Self.date(0), to: Self.date(Self.day))
            XCTAssertEqual(after.map(\.start), before.map(\.start))
            XCTAssertFalse(after.contains { $0.contentID == broken })
            XCTAssertEqual(zip(before, after).filter { $0.contentID != broken && $0 != $1 }.count, 0)
            for programme in after {
                XCTAssertEqual(timeline.programmes(from: programme.start, to: programme.end), [programme], "Asked for alone, it's the same")
            }
        }
        var only = LiveSample(films: 1, series: 0).timeline(anchor: Self.now)
        only.block(["f0"])
        XCTAssertEqual(only.programme(at: Self.date(0))?.contentID, "f0", "With nothing else to play, it isn't left out")
    }

    // MARK: Clocks

    func testTonightsFilmIsTheFirstFromHalfPastEight() throws {
        var library = LiveSample(films: 20, series: 3)
        library.options.tonightsFilm = true
        for zone in ["Australia/Sydney", "Europe/London", "America/New_York", "Asia/Kolkata"] {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = try XCTUnwrap(TimeZone(identifier: zone))
            // Across both changes to and from daylight saving.
            for month in [3, 4, 10, 11] {
                let start = try XCTUnwrap(calendar.date(from: DateComponents(year: 2027, month: month, day: 1)))
                let timeline = library.timeline(anchor: Int(start.timeIntervalSince1970) - Self.day)
                let list = timeline.programmes(from: start, to: start.addingTimeInterval(TimeInterval(32 * Self.day)), calendar: calendar)
                // Whole days only: the first and last evenings are cut short.
                let evenings = Dictionary(grouping: list) { calendar.startOfDay(for: $0.start) }.sorted { $0.key < $1.key }
                for (_, evening) in evenings.dropFirst().dropLast() {
                    let films = evening.filter { programme in
                        let time = calendar.dateComponents([.hour, .minute], from: programme.start)
                        return programme.episode == nil && time.hour! * 60 + time.minute! >= 20 * 60 + 30
                    }
                    XCTAssertEqual(evening.filter(\.isTonightsFilm), films.first.map { [$0] }?.map { film in
                        var film = film
                        film.isTonightsFilm = true
                        return film
                    } ?? [], "\(zone), \(evening[0].start)")
                }
                // The same film whichever part of the evening is asked for.
                for film in list where film.isTonightsFilm {
                    XCTAssertEqual(timeline.programmes(from: film.end.addingTimeInterval(-60), to: film.end, calendar: calendar), [film])
                }
            }
        }
    }

    /// A clock set back past the channel's start still finds something on.
    func testAClockSetBackStillHasSomethingOn() {
        let timeline = LiveSample(films: 5, series: 2).timeline(anchor: Self.now)
        XCTAssertNotNil(timeline.programme(at: Self.date(-400 * Self.day)))
    }

    /// Ten years on it's still one short search, so a scrolling guide could
    /// ask every frame.
    func testFindingWhatsOnIsCheapYearsLater() {
        let timeline = LiveSample(films: 300, series: 24).timeline(anchor: Self.now - 3653 * Self.day)
        measure { for minute in 0..<200 { _ = timeline.programme(at: Self.date(minute * 60)) } }
    }

    // MARK: Lengths

    func testUnknownLengths() {
        var library = LiveSample(films: 1, series: 1, episodes: 3)
        library.lineup.titles[0].seconds = nil
        library.lineup.episodes["s0"]![1].seconds = nil
        let pool = LivePool(library.lineup, variant: .init(isSeries: false, options: .init()), seed: 1)
        XCTAssertTrue(pool.singles.isEmpty, "A film of unknown length is left out")
        XCTAssertEqual(Set(pool.strands[0].items.map(\.seconds)).count, 2, "An episode takes its season's usual length")
        XCTAssertNil(LiveTitle.usableSeconds(0))
        XCTAssertNil(LiveTitle.usableSeconds(5))
        XCTAssertNil(LiveTitle.usableSeconds(90_000))
        XCTAssertEqual(LiveTitle.usableSeconds(5400), 5400)
    }

    /// What Caches holds for 300 films and for a ten-season series, with
    /// overviews and links of the usual length.
    func testSavedLineUpsStaySmall() throws {
        let films = try LiveDiskCache.pack(LiveSample(films: 300, series: 0, hasText: true).lineup)
        let series = try LiveDiskCache.pack(LiveSample(films: 0, series: 1, episodes: 200, hasText: true).lineup)
        print("Live line-ups on disk: 300 films \(films.count) bytes, 200 episodes \(series.count) bytes")
        XCTAssertLessThan(films.count, 400_000)
        XCTAssertLessThan(series.count, 200_000)
        XCTAssertEqual(try LiveDiskCache.unpack(LiveLineup.self, series).episodes["s0"]?.count, 200)
    }

    private static func date(_ seconds: Int) -> Date { Date(timeIntervalSince1970: TimeInterval(now + seconds)) }

    private static func fromTheStart(_ timeline: LiveTimeline, days: Int) -> [LiveProgramme] {
        let start = Date(timeIntervalSince1970: TimeInterval(timeline.channel.start))
        return timeline.programmes(from: start, to: start.addingTimeInterval(TimeInterval(days * day)))
    }
}

/// A made-up library with titles of all lengths.
struct LiveSample {
    let films: Int
    let series: Int
    var lineup: LiveLineup
    var options = LiveOptions()

    var name: String { "\(films) films and \(series) series" }

    static let libraries = [
        LiveSample(films: 1, series: 0), LiveSample(films: 2, series: 0), LiveSample(films: 3, series: 0),
        LiveSample(films: 1, series: 1), LiveSample(films: 0, series: 2), LiveSample(films: 14, series: 5),
        LiveSample(films: 200, series: 0), LiveSample(films: 9, series: 40),
    ]

    init(films: Int, series: Int, episodes: Int = 24, hasText: Bool = false) {
        self.films = films
        self.series = series
        lineup = LiveLineup(titlesReadAt: Date())
        lineup.titles = (0..<films).map { Self.film("f\($0)", seconds: 4830 + Double($0 * 37 % 70) * 60, hasText: hasText) }
        for index in 0..<series {
            lineup.titles.append(LiveTitle(id: "s\(index)", kind: .series, title: "Series \(index)"))
            lineup.episodes["s\(index)"] = (0..<(episodes + (series > 1 ? index % 7 : 0))).map {
                Self.episode("s\(index)", season: 1 + $0 / 20, number: 1 + $0 % 20, hasText: hasText)
            }
            lineup.episodesReadAt["s\(index)"] = Date()
        }
    }

    static func film(_ id: String, seconds: Double, hasText: Bool = false) -> LiveTitle {
        var title = LiveTitle(id: id, kind: .movie, title: "Film \(id)", year: 2020, seconds: seconds)
        guard hasText else { return title }
        title.overview = text(id)
        title.genres = ["Drama", "Adventure"]
        title.posterURL = link(id, "Primary")
        title.backdropURL = link(id, "Backdrop")
        title.logoURL = link(id, "Logo")
        return title
    }

    static func episode(_ series: String, season: Int, number: Int, hasText: Bool = false) -> LiveEpisode {
        let id = "\(series)x\(season)x\(number)", length = Double(1300 + (season * 131 + number * 17) % 1400)
        return LiveEpisode(id: id, seriesID: series, season: season, number: number, title: "Episode \(number)",
                           overview: hasText ? text(id) : nil, seconds: length, stillURL: hasText ? link(id, "Primary") : nil)
    }

    /// Text that differs from title to title, so it compresses as real
    /// overviews do.
    private static func text(_ id: String) -> String {
        (0..<34).map { String(LiveHash.mix(LiveHash.of(id) &+ UInt64($0)) % 60_466_176, radix: 36) }.joined(separator: " ")
    }

    private static func link(_ id: String, _ kind: String) -> String {
        let tag = String(LiveHash.of(id + kind), radix: 16) + String(LiveHash.mix(LiveHash.of(id + kind)), radix: 16)
        return "https://media.example.test:8096/emby/Items/\(LiveHash.of(id) % 1_000_000)/Images/\(kind)?maxWidth=1920&quality=90&tag=\(tag)"
    }

    func timeline(seed: UInt64 = 11, options: LiveOptions? = nil, anchor: Int, isSeries: Bool = false) -> LiveTimeline {
        let channel = LiveChannel(
            source: isSeries ? .series(id: "s0") : .collection(id: "c1", kind: .regular, libraryID: 1), sourceName: "Channel",
            options: options ?? self.options, seed: seed, anchor: Date(timeIntervalSince1970: TimeInterval(anchor)),
            rotation: isSeries ? nil : LiveRotation(lineup.titles)
        )
        return LiveTimeline(channel, pools: pools(for: channel))
    }

    func pools(for channel: LiveChannel) -> [Int: LivePool] {
        Dictionary(uniqueKeysWithValues: (0..<(channel.rotation?.sets ?? 1)).map {
            ($0, LivePool(lineup, variant: LiveVariant(channel), seed: channel.seed, rotation: channel.rotation, set: $0))
        })
    }
}
