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

    /// Two sets are read at once, so neither may hold more than half of what
    /// Live reads.
    func testNoSetIsTooBig() throws {
        for series in [25, 26, 30, 36, 60, 97, 121, 400] {
            let titles = LiveSample(films: 8, series: series, episodes: 1).lineup.titles
            let rotation = try XCTUnwrap(LiveRotation(titles))
            for seed in 0..<100 {
                let sets = rotation.sets(for: titles, seed: UInt64(seed))
                let sizes = Dictionary(grouping: titles.filter { $0.kind == .series }) { sets[$0.id] ?? -1 }.mapValues(\.count)
                XCTAssertTrue(sizes.allSatisfy { (0..<rotation.sets).contains($0.key) && $0.value <= 12 }, "\(series) series, seed \(seed): \(sizes)")
                XCTAssertEqual(sets, rotation.sets(for: titles.reversed(), seed: UInt64(seed)), "However the server sorts them")
            }
        }
    }

    /// Episodes too long for one turn to end where the next could begin.
    func testTurnsNeverOverlap() {
        for (series, length) in [(30, 11 * 3600), (30, 7 * 3600), (44, 5 * 3600), (26, 13 * 3600)] {
            var library = LiveSample(films: 0, series: series, episodes: 6)
            for id in library.lineup.episodes.keys {
                for index in library.lineup.episodes[id]!.indices { library.lineup.episodes[id]![index].seconds = Double(length) }
            }
            for seed in 0..<60 {
                let timeline = library.timeline(seed: UInt64(seed), anchor: Self.now), turn = timeline.channel.rotation!.turn
                let start = timeline.channel.start - Self.now
                let label = "\(series) series of \(length / 3600) hours, seed \(seed)"
                let list = timeline.programmes(from: Self.date(start), to: Self.date(start + 7 * turn))
                XCTAssertTrue(zip(list, list.dropFirst()).allSatisfy { $0.end == $1.start }, label)
                for number in 1..<6 {
                    for hour in stride(from: -3, through: 14, by: 1) {
                        let moment = Self.date(start + number * turn + hour * 3600)
                        let alone = timeline.programme(at: moment)
                        XCTAssertNotNil(alone, label)
                        XCTAssertEqual(alone, list.first { $0.isOn(at: moment) }, "\(label), turn \(number), hour \(hour)")
                    }
                }
            }
        }
    }

    func testASetWithNothingToPlayGivesUpItsTurn() throws {
        var library = LiveSample(films: 0, series: 30)
        let rotation = try XCTUnwrap(LiveRotation(library.lineup.titles))
        let sets = rotation.sets(for: library.lineup.titles, seed: 7)
        for title in library.lineup.titles where sets[title.id] == 1 { library.lineup.episodes[title.id] = [] }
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
                    // The same episodes in the same order, with the new one
                    // where the series ends.
                    let next = episodes(new)
                    XCTAssertEqual(Array(next.filter { $0 != "\(id)x99x1" }.prefix(5)), Array(episodes(old).prefix(5)), "\(label): \(id)")
                    if let added = next.firstIndex(of: "\(id)x99x1"), next.indices.contains(added + 1) {
                        XCTAssertEqual(next[added + 1], library.lineup.episodes[id]![0].id, "\(label): \(id)")
                    }
                }
            }
        }
    }

    /// What's on plays out on every device and after a restart, though only
    /// the channel is saved.
    func testAShuffleSurvivesARestart() throws {
        let films = (0..<3).map { LiveSample.film("f\($0)", seconds: 7200) }
        for seed in 0..<40 {
            for next in 0..<40 where next != seed {
                var library = LiveSample(films: 3, series: 0)
                library.lineup.titles = films
                let old = library.timeline(seed: UInt64(seed), anchor: Self.now)
                var channel = old.channel
                channel.seed = UInt64(next)
                let here = old.following(channel, pools: library.pools(for: channel), now: Self.now)
                let saved = try JSONDecoder().decode(LiveChannel.self, from: JSONEncoder().encode(here.channel))
                let there = LiveTimeline(saved, pools: library.pools(for: saved))
                XCTAssertEqual(there.programme(at: Self.date(0)), old.programme(at: Self.date(0)), "Seed \(seed) to \(next)")
                XCTAssertEqual(there.programmes(from: Self.date(0), to: Self.date(Self.day)),
                               here.programmes(from: Self.date(0), to: Self.date(Self.day)))
            }
        }
    }

    /// The film that's on leaves the collection, or is watched on a channel
    /// that leaves those out. It still plays out after a restart.
    func testATitleThatLeavesWhileItsOnSurvivesARestart() throws {
        let library = LiveSample(films: 8, series: 2), old = library.timeline(anchor: Self.now - 30 * Self.day)
        let onNow = try XCTUnwrap(old.programme(at: Self.date(0)))
        var smaller = library
        smaller.lineup.titles.removeAll { $0.id == onNow.title.id }
        let here = old.changing(to: smaller.pools(for: old.channel), now: Self.now)
        let there = LiveTimeline(here.channel, pools: smaller.pools(for: here.channel),
                                 remembering: library.lineup.programmes(in: here.channel.handover, channelID: here.channel.id))
        XCTAssertEqual(there.programmes(from: Self.date(0), to: Self.date(Self.day)), here.programmes(from: Self.date(0), to: Self.date(Self.day)))
        XCTAssertEqual(there.programme(at: Self.date(0)), onNow)
    }

    /// New titles could move a hand-over that's under way to before or after
    /// what's on, and a set with nothing left gives up its turn.
    func testAChangeDuringAHandOverLeavesNoGap() throws {
        let library = LiveSample(films: 9, series: 30, episodes: 8)
        for seed in 0..<60 {
            let old = library.timeline(seed: UInt64(seed), options: LiveOptions(unwatchedOnly: true), anchor: Self.now)
            let rotation = try XCTUnwrap(old.channel.rotation), turn = old.channel.start + 2 * rotation.turn
            for part in 0..<10 {
                let now = turn + part * rotation.handover / 9 - 60, date = Date(timeIntervalSince1970: TimeInterval(now))
                let onNow = try XCTUnwrap(old.programme(at: date))
                var changed = library
                if part.isMultiple(of: 2) {
                    let id = "s\((seed + part) % 30)"
                    changed.lineup.episodes[id]!.append(LiveSample.episode(id, season: 9, number: 1))
                } else {
                    // Everything in one set has now been watched.
                    let sets = rotation.sets(for: library.lineup.titles, seed: UInt64(seed))
                    for title in library.lineup.titles where sets[title.id] == part % rotation.sets { _ = changed.lineup.setWatched(title.id, true) }
                }
                let new = old.changing(to: changed.pools(for: old.channel), now: now)
                let end = date.addingTimeInterval(TimeInterval(3 * Self.day)), label = "Seed \(seed), part \(part)"
                let list = new.programmes(from: date, to: end)
                XCTAssertEqual(list.first?.id, onNow.id, label)
                XCTAssertEqual(list.first?.contentID, onNow.contentID, label)
                XCTAssertTrue(zip(list, list.dropFirst()).allSatisfy { $0.end == $1.start }, label)
                let again = LiveTimeline(new.channel, pools: changed.pools(for: new.channel),
                                         remembering: changed.lineup.programmes(in: new.channel.handover, channelID: new.channel.id))
                XCTAssertEqual(again.programmes(from: date, to: end).map(\.id), list.map(\.id), label)
                XCTAssertEqual(again.programmes(from: date, to: end).map(\.contentID), list.map(\.contentID), label)
            }
        }
    }

    func testGoingToShuffleNeverRepeatsWhatsOn() throws {
        let library = LiveSample(films: 0, series: 1, episodes: 3)
        for seed in 0..<60 {
            let old = library.timeline(seed: UInt64(seed), options: LiveOptions(playsInOrder: true), anchor: Self.now, isSeries: true)
            var channel = old.channel
            channel.options.playsInOrder = false
            let list = old.following(channel, pools: library.pools(for: channel), now: Self.now + 60)
                .programmes(from: Self.date(60), to: Self.date(Self.day))
            XCTAssertEqual(list[0].contentID, "s0x1x1")
            XCTAssertNotEqual(list[1].contentID, list[0].contentID, "Seed \(seed)")
        }
    }

    /// Two changes while one title is on. The second must not keep the pair
    /// the first held on to.
    func testTwoChangesInARowKeepOnlyWhatsOn() throws {
        let library = LiveSample(films: 0, series: 1, episodes: 24)
        for seed in 0..<200 {
            let old = library.timeline(seed: UInt64(seed), anchor: Self.now, isSeries: true)
            let onNow = try XCTUnwrap(old.programme(at: Self.date(10)))
            // It has to be on for both.
            guard onNow.end > Self.date(60) else { continue }
            var channel = old.channel
            channel.options.unwatchedOnly = true
            let first = old.following(channel, pools: library.pools(for: channel), now: Self.now + 10)
            channel = first.channel
            channel.options.playsInOrder = true
            let list = first.following(channel, pools: library.pools(for: channel), now: Self.now + 20)
                .programmes(from: Self.date(20), to: Self.date(Self.day))
            XCTAssertEqual(list[0], onNow, "Seed \(seed)")
            XCTAssertEqual(list[1].contentID, "s0x1x1", "Seed \(seed)")
            XCTAssertTrue(zip(list, list.dropFirst()).allSatisfy { $0.end == $1.start }, "Seed \(seed)")
        }
    }

    /// One set at a time is all a channel opens with.
    func testAVeryLongEpisodeIsOnWithOnlyItsOwnSet() throws {
        var library = LiveSample(films: 0, series: 30, episodes: 4)
        for id in library.lineup.episodes.keys {
            for index in library.lineup.episodes[id]!.indices { library.lineup.episodes[id]![index].seconds = 11 * 3600 }
        }
        for seed in 0..<40 {
            let whole = library.timeline(seed: UInt64(seed), anchor: Self.now), channel = whole.channel
            for hour in stride(from: 0, to: 1500, by: 3) {
                let date = Date(timeIntervalSince1970: TimeInterval(channel.start + hour * 3600 + 5))
                let sets = LiveTimeline.sets(channel, from: date, to: date.addingTimeInterval(1))
                let part = LiveTimeline(channel, pools: whole.pools.filter { sets.contains($0.key) })
                XCTAssertNotNil(part.programme(at: date), "Seed \(seed), hour \(hour)")
            }
        }
    }

    /// Watched while the title before it is on, it isn't next after all. Seed
    /// 40 is one that swaps its first two to keep one from playing twice.
    func testATitleWatchedBeforeItsTurnDoesntPlay() throws {
        let library = LiveSample(films: 12, series: 3), options = LiveOptions(unwatchedOnly: true)
        for seed in 0..<400 {
            for changesFirst in [false, true] {
                var library = library
                var timeline = library.timeline(seed: UInt64(seed), options: options, anchor: Self.now)
                if changesFirst {
                    library.lineup.titles.append(LiveSample.film("new", seconds: 6000))
                    timeline = timeline.changing(to: library.pools(for: timeline.channel), now: Self.now)
                }
                let list = timeline.programmes(from: Self.date(30), to: Self.date(Self.day)), next = list[1].contentID
                XCTAssertTrue(library.lineup.setWatched(next, true))
                let after = timeline.changing(to: library.pools(for: timeline.channel), now: Self.now + 30)
                    .programmes(from: Self.date(30), to: Self.date(Self.day))
                let label = "Seed \(seed), \(next)"
                XCTAssertEqual(after[0], list[0], label)
                XCTAssertFalse(after.contains { $0.contentID == next }, label)
                XCTAssertNotEqual(after[1].title.id, after[0].title.id, label)
                XCTAssertTrue(zip(after, after.dropFirst()).allSatisfy { $0.end == $1.start }, label)
            }
        }
    }

    /// Added while the last one is on, it's next, and not a whole series away.
    func testAnEpisodeAddedDuringTheLastOneFollowsIt() {
        for count in [1, 2, 7, 24] {
            var library = LiveSample(films: 0, series: 1, episodes: count)
            let old = library.timeline(options: LiveOptions(playsInOrder: true), anchor: Self.now, isSeries: true)
            let last = old.programmes(from: Self.date(0), to: Self.date(2 * Self.day)).first { $0.contentID == library.lineup.episodes["s0"]!.last!.id }!
            library.lineup.episodes["s0"]!.append(LiveSample.episode("s0", season: 9, number: 1))
            let new = old.changing(to: library.pools(for: old.channel), now: Int(last.start.timeIntervalSince1970) + 60)
            let list = new.programmes(from: last.start, to: last.start.addingTimeInterval(TimeInterval(2 * Self.day)))
            XCTAssertEqual(list.prefix(3).map(\.contentID), [last.contentID, "s0x9x1", "s0x1x1"], "\(count) episodes")
        }
    }

    /// Only what's on is kept when a shuffled series goes in order. Seed 67
    /// swaps its first two to keep one from playing twice.
    func testInOrderBeginsRightAfterWhatsOn() {
        let library = LiveSample(films: 0, series: 1)
        for seed in 0..<200 {
            let old = library.timeline(seed: UInt64(seed), anchor: Self.now, isSeries: true)
            for moment in [0, 9 * 3600, 40 * 3600] {
                var channel = old.channel
                channel.options.playsInOrder = true
                let new = old.following(channel, pools: library.pools(for: channel), now: Self.now + moment)
                let list = new.programmes(from: Self.date(moment), to: Self.date(moment + Self.day))
                XCTAssertEqual(list[0], old.programme(at: Self.date(moment)), "Seed \(seed)")
                XCTAssertEqual(list.dropFirst().prefix(3).map(\.contentID), ["s0x1x1", "s0x1x2", "s0x1x3"], "Seed \(seed) at \(moment)")
            }
        }
    }

    /// Logos fill in what's shown without working any of it out again.
    func testLogosFillInPlace() {
        for library in [LiveSample(films: 14, series: 5), LiveSample(films: 9, series: 40)] {
            var timeline = library.timeline(anchor: Self.now)
            let before = timeline.programmes(from: Self.date(0), to: Self.date(2 * Self.day))
            let found = [before[0].title.id: LiveTitleDetail(seconds: nil, logoURL: "logo", readAt: Date()),
                         before[1].title.id: LiveTitleDetail(seconds: nil, logoURL: nil, readAt: Date())]
            timeline.apply(found)
            let after = before.map { $0.filled(from: found) }
            XCTAssertEqual(after[0].title.logoURL, "logo")
            XCTAssertEqual(after, timeline.programmes(from: Self.date(0), to: Self.date(2 * Self.day)))
            XCTAssertEqual(after, timeline.renamed(timeline.channel).programmes(from: Self.date(0), to: Self.date(2 * Self.day)))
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

/// Shuffles for a store under test, the same ones every time.
@MainActor
final class LiveSeeds {
    private var latest: UInt64

    init(from first: UInt64 = 1) { latest = first &- 1 }

    func next() -> UInt64 {
        latest &+= 1
        return latest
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
