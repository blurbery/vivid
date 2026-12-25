import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Offline progress sent to Emby and Jellyfin as playback stop reports: what
/// the app's own request turns into, which answers count as a refusal, and
/// how long a refused stop stays queued. The usual request shape is in
/// `EmbyAdapterTests` and `JellyfinAdapterTests`. Whether a live server takes
/// a stop with no earlier start is still unchecked; every reply here is a
/// stub.
final class OfflineStopReportSyncTests: XCTestCase {
    private var session: URLSession?
    private let first = "22222222222222222222222222222222"
    private let second = "44444444444444444444444444444444"

    override func tearDown() {
        session?.invalidateAndCancel()
        session = nil
        StopReportRequestStub.handler = nil
        JellyfinLegacyRoutes.shared.reset()
        super.tearDown()
    }

    func testWatchedChangesClearOnlyCoveredDownloadsWithoutPendingProgress() {
        var state = DownloadStoreFile.empty
        func add(_ id: String, series: String? = nil, season: Int? = nil) {
            state.records[id] = DownloadRecord(
                id: id, contentId: series ?? id, episodeId: series == nil ? nil : id, mediaFileId: 1,
                format: "original", serverStatus: "ready", localStatus: .completed, fileSize: 100, bytesDownloaded: 100,
                mediaFilename: "media.mp4", seasonNumber: season, registeredAt: Date()
            )
            state.localProgress[id] = SavedProgress(position: 600, duration: 2_600, completed: false, updatedAt: Date())
        }
        add("movie")
        add("one", series: "series", season: 1)
        add("pending", series: "series", season: 1)
        add("two", series: "series", season: 2)
        add("other", series: "other-series", season: 1)
        state.progressQueue = [entry("pending")]

        state.applyWatchedChange(.init(contentId: "movie", seriesId: nil, seasonNumber: nil), played: true)
        XCTAssertEqual(state.localProgress["movie"]?.position, 0)
        XCTAssertEqual(state.localProgress["one"]?.position, 600)
        state.applyWatchedChange(.init(contentId: "season", seriesId: "series", seasonNumber: 1), played: true)
        XCTAssertEqual(state.localProgress["one"]?.position, 0)
        XCTAssertEqual(state.localProgress["one"]?.completed, true)
        XCTAssertEqual(state.localProgress["two"]?.position, 600)
        state.applyWatchedChange(.init(contentId: "series", seriesId: "series", seasonNumber: nil), played: false)
        XCTAssertEqual(state.localProgress["one"]?.completed, false)
        XCTAssertEqual(state.localProgress["two"]?.position, 0)
        XCTAssertEqual(state.localProgress["pending"]?.position, 600)
        XCTAssertEqual(state.localProgress["other"]?.position, 600)
        XCTAssertEqual(state.progressQueue.map(\.mediaItemId), ["pending"])
    }

    @MainActor
    func testRewatchSendsTheOutstandingWatchBeforeTheNewStopAndRetriesOnlyWhatFailed() async {
        for legacy in [false, true] {
            var state = DownloadStoreFile.empty
            state.recordOfflineProgress(mediaItemId: first, position: 2_600, duration: 2_600, completed: true)
            state.recordOfflineProgress(mediaItemId: first, position: 600, duration: 2_600, completed: false)
            if legacy {
                state.progressQueue[0].finishedThisViewing = nil
                state.progressQueue[0].needsWatchedWrite = nil
            }
            var calls: [String] = []
            @MainActor func flush(failing: String?) async {
                let completed = DownloadEngine.ProgressRules.watchedWrites(state.progressQueue, local: state.localProgress)
                await DownloadManager.sendProgressQueue(
                    state.progressQueue, completed: completed, isCurrent: { true },
                    readQueue: { state.progressQueue }, saveQueue: { state.progressQueue = $0 },
                    markWatched: { _, _ in
                        calls.append("watch")
                        if failing == "watch" { throw URLError(.timedOut) }
                    },
                    sendPositions: { items in
                        calls.append("stop")
                        XCTAssertEqual(items.map(\.position), [600])
                        if failing == "stop" { throw URLError(.timedOut) }
                        return items.map { SyncProgressResult(mediaItemId: $0.mediaItemId, status: "ok", error: nil) }
                    }
                )
            }
            await flush(failing: "watch")
            XCTAssertEqual(calls, ["watch"])
            XCTAssertEqual(state.progressQueue.count, 1)
            await flush(failing: "stop")
            XCTAssertEqual(calls, ["watch", "watch", "stop"])
            XCTAssertEqual(state.progressQueue.first?.needsWatchedWrite, false)
            await flush(failing: nil)
            XCTAssertEqual(calls, ["watch", "watch", "stop", "stop"])
            XCTAssertTrue(state.progressQueue.isEmpty)
        }
    }

    @MainActor
    func testCurrentCompletionSendsStopBeforeWatchAndRetriesOnlyTheWatch() async {
        var state = DownloadStoreFile.empty
        state.recordOfflineProgress(mediaItemId: first, position: 2_600, duration: 2_600, completed: true)
        var calls: [String] = []
        for fails in [true, false] {
            await DownloadManager.sendProgressQueue(
                state.progressQueue, completed: [first], isCurrent: { true },
                readQueue: { state.progressQueue }, saveQueue: { state.progressQueue = $0 },
                markWatched: { _, _ in
                    calls.append("watch")
                    if fails { throw URLError(.timedOut) }
                },
                sendPositions: { items in
                    calls.append("stop")
                    return items.map { SyncProgressResult(mediaItemId: $0.mediaItemId, status: "ok", error: nil) }
                }
            )
        }
        XCTAssertEqual(calls, ["stop", "watch", "watch"])
        XCTAssertTrue(state.progressQueue.isEmpty)
    }

    /// Trakt, Simkl and MDBList get the time a download's viewing ended, not
    /// the time the server took it, and never one still to come.
    @MainActor
    func testAnOfflineFinishKeepsItsOwnTimeForTrackers() async throws {
        let friday = Date(timeIntervalSinceNow: -3 * 86_400)
        for alreadyOnServer in [false, true] {
            var state = DownloadStoreFile.empty
            // On Friday, with the device's clock ahead, and one finished on
            // Friday then started again, which kept only the later time.
            state.recordOfflineProgress(mediaItemId: "friday", position: 2_600, duration: 2_600, completed: true, watchedAt: friday)
            state.recordOfflineProgress(mediaItemId: "ahead", position: 2_600, duration: 2_600, completed: true,
                                        watchedAt: Date(timeIntervalSinceNow: 86_400))
            state.recordOfflineProgress(mediaItemId: "again", position: 2_600, duration: 2_600, completed: true, watchedAt: friday)
            state.recordOfflineProgress(mediaItemId: "again", position: 600, duration: 2_600, completed: false,
                                        watchedAt: friday.addingTimeInterval(3_600))
            var dates: [String: Date] = [:]
            let started = Date()
            await DownloadManager.sendProgressQueue(
                state.progressQueue, completed: ["friday", "ahead", "again"], isCurrent: { true },
                readQueue: { state.progressQueue }, saveQueue: { state.progressQueue = $0 },
                watchedOnServer: { alreadyOnServer ? Set($0.map(\.mediaItemId)) : [] },
                noteWatched: { dates[$0] = $1 },
                markWatched: { dates[$0] = $1 },
                sendPositions: { items in
                    items.map { SyncProgressResult(mediaItemId: $0.mediaItemId, status: "ok", error: nil) }
                }
            )
            XCTAssertEqual(dates["friday"], friday)
            for id in ["ahead", "again"] {
                let date = try XCTUnwrap(dates[id])
                XCTAssertTrue(date >= started && date <= Date(), id)
            }
            XCTAssertTrue(state.progressQueue.isEmpty)
        }
    }

    // MARK: - A newer place on the server

    /// Emby and Jellyfin date a stop when it arrives, so an old one would
    /// move the place another device has reached since.
    @MainActor
    func testALateStopNeverReplacesANewerPlaceFurtherOn() async {
        let watched = Date(timeIntervalSince1970: 1_800_000_000)
        func outcome(_ place: ProgressPullItem?, position: Double = 1_800) async -> (stops: [Double], left: Int) {
            var state = DownloadStoreFile.empty
            state.recordOfflineProgress(mediaItemId: first, position: position, duration: 7_200, completed: false, watchedAt: watched)
            let sync = await flush(&state, places: { place.map { [$0] } ?? [] })
            return (sync.stops, state.progressQueue.count)
        }
        let later = watched.addingTimeInterval(3_600)
        let further = await outcome(place(4_800, at: later))
        XCTAssertEqual(further.stops, [], "The place reached on another device stays")
        XCTAssertEqual(further.left, 0, "and the old viewing isn't kept")
        let finished = await outcome(place(0, completed: true, at: later))
        XCTAssertEqual(finished.stops, [])
        XCTAssertEqual(finished.left, 0)

        for (place, why) in [
            (nil, "No row"), (place(4_800, at: nil), "No date"), (place(4_800, at: watched.addingTimeInterval(-60)), "Played earlier"),
            (place(4_800, at: watched.addingTimeInterval(20)), "Within what two clocks can differ by"),
            (place(600, at: later), "Not as far on, so nothing moves back"), (place(1_800, at: later), "This stop, sent before"),
        ] as [(ProgressPullItem?, String)] {
            let sent = await outcome(place)
            XCTAssertEqual(sent.stops, [1_800], why)
            XCTAssertEqual(sent.left, 0, why)
        }
    }

    /// A finish still marks the title watched. The mark clears the server's
    /// position, so a newer place goes back after it, on a later sync too.
    @MainActor
    func testAFinishStillMarksWatchedAndKeepsANewerPlace() async {
        let watched = Date(timeIntervalSince1970: 1_780_000_000)
        let later = watched.addingTimeInterval(3_600)
        var state = DownloadStoreFile.empty
        func finish() {
            state = .empty
            state.recordOfflineProgress(mediaItemId: first, position: 7_100, duration: 7_200, completed: true, watchedAt: watched)
        }
        finish()
        let kept = await flush(&state, places: { [self.place(4_800, at: later)] })
        XCTAssertEqual(kept.calls, ["watch", "stop"])
        XCTAssertEqual(kept.stops, [4_800])
        XCTAssertTrue(state.progressQueue.isEmpty)

        finish()
        let cutOff = await flush(&state, places: { [self.place(4_800, at: later)] }, stopFails: true)
        XCTAssertEqual(cutOff.calls, ["watch", "stop"])
        // Emby may date the title by the mark just sent.
        let retried = await flush(&state, places: { [self.place(0, completed: true, at: later.addingTimeInterval(7_200))] })
        XCTAssertEqual(retried.calls, ["stop"], "The mark isn't sent twice, and it isn't taken for a newer viewing")
        XCTAssertEqual(retried.stops, [4_800])
        XCTAssertTrue(state.progressQueue.isEmpty)

        // The mark was taken but its answer never came. The server's own row
        // then looks like a later finish, and the newer place would be lost.
        finish()
        let unanswered = await flush(&state, places: { [self.place(4_800, at: later)] }, markFails: true)
        XCTAssertEqual(unanswered.calls, ["watch"])
        XCTAssertEqual(state.progressQueue.first?.watchedMarkDate, watched, "The trackers still get the real time")
        let settled = await flush(&state, places: { [self.place(0, completed: true, at: later.addingTimeInterval(7_200))] })
        XCTAssertEqual(settled.calls, ["watch", "stop"])
        XCTAssertEqual(settled.stops, [4_800])
        XCTAssertTrue(state.progressQueue.isEmpty)

        // A mark sent before the newer place is on disk could lose it.
        finish()
        let unsaved = await flush(&state, places: { [self.place(4_800, at: later)] }, saveFails: true)
        XCTAssertEqual(unsaved.calls, [])
        let stillUnsaved = await flush(&state, places: { [self.place(4_800, at: later)] }, saveFails: true)
        XCTAssertEqual(stillUnsaved.calls, [], "nor on the next sync")
        let saved = await flush(&state, places: { [self.place(4_800, at: later)] })
        XCTAssertEqual(saved.calls, ["watch", "stop"])
        XCTAssertEqual(saved.stops, [4_800])

        finish()
        let already = await flush(&state, places: { [self.place(0, completed: true, at: later)] })
        XCTAssertEqual(already.calls, ["note"], "Already watched there, so nothing is sent")
        XCTAssertTrue(state.progressQueue.isEmpty)

        for older in [[], [place(4_800, at: watched.addingTimeInterval(-60))], [place(7_100, at: later)]] {
            finish()
            let usual = await flush(&state, places: { older })
            XCTAssertEqual(usual.calls, ["stop", "watch"])
            XCTAssertEqual(usual.stops, [7_100])
            XCTAssertTrue(state.progressQueue.isEmpty)
        }
    }

    @MainActor
    func testTheQueueWaitsWhenTheServersPlacesCannotBeRead() async {
        var state = DownloadStoreFile.empty
        state.recordOfflineProgress(mediaItemId: first, position: 1_800, duration: 7_200, completed: false)
        let sync = await flush(&state, places: { throw URLError(.timedOut) })
        XCTAssertEqual(sync.calls, [])
        XCTAssertEqual(state.progressQueue.map(\.attempts), [0])
    }

    private func place(_ position: Double, completed: Bool = false, at date: Date?) -> ProgressPullItem {
        ProgressPullItem(mediaItemId: first, positionSeconds: position, durationSeconds: 7_200, completed: completed, updatedAt: date)
    }

    @MainActor
    private func flush(_ state: inout DownloadStoreFile, places: () throws -> [ProgressPullItem],
                       stopFails: Bool = false, markFails: Bool = false,
                       saveFails: Bool = false) async -> (calls: [String], stops: [Double]) {
        var queue = state.progressQueue
        var calls: [String] = []
        var stops: [Double] = []
        let answer = Result { try places() }
        await DownloadManager.sendProgressQueue(
            queue, completed: DownloadEngine.ProgressRules.watchedWrites(queue, local: state.localProgress), isCurrent: { true },
            readQueue: { queue }, saveQueue: { queue = $0 },
            confirmSaved: { if saveFails { throw CocoaError(.fileWriteOutOfSpace) } },
            serverPlaces: { _ in try answer.get() },
            noteWatched: { _, _ in calls.append("note") },
            markWatched: { _, _ in
                calls.append("watch")
                if markFails { throw URLError(.timedOut) }
            },
            sendPositions: { items in
                calls.append("stop")
                if stopFails { throw URLError(.timedOut) }
                stops += items.map(\.position)
                return items.map { SyncProgressResult(mediaItemId: $0.mediaItemId, status: "ok", error: nil) }
            }
        )
        state.progressQueue = queue
        return (calls, stops)
    }

    func testRecordingARewatchCarriesOnlyAnUnsentCompletion() throws {
        var state = DownloadStoreFile.empty
        state.recordOfflineProgress(mediaItemId: first, position: 2_600, duration: 2_600, completed: true)
        let completion = try XCTUnwrap(state.progressQueue.first)
        XCTAssertEqual(completion.needsWatchedWrite, true)
        for retry in [false, true] {
            for legacy in [false, true] {
                state.progressQueue = [completion]
                if legacy { state.progressQueue[0].needsWatchedWrite = nil }
                if retry { state.progressQueue[0].positionSent = true }
                state.recordOfflineProgress(mediaItemId: first, position: 600, duration: 2_600, completed: false)
                let event = try XCTUnwrap(state.progressQueue.first)
                XCTAssertEqual(state.progressQueue.count, 1)
                XCTAssertNotEqual(event.id, completion.id)
                XCTAssertEqual(event.position, 600)
                XCTAssertNil(event.positionSent)
                XCTAssertEqual(event.needsWatchedWrite, true)
            }
        }
        // A flush already in flight can satisfy the carried write without
        // acknowledging the replacement's newer position.
        let accepted = SyncProgressResult(mediaItemId: first, status: "ok", error: nil)
        state.progressQueue = DownloadEngine.ProgressRules.queueAfterFlush(
            state.progressQueue, sent: [completion], results: [first: accepted], watchedFailed: [],
            completed: [first], retryLimit: 4
        )
        XCTAssertEqual(state.progressQueue.first?.needsWatchedWrite, false)
        XCTAssertEqual(state.progressQueue.first?.position, 600)
        XCTAssertNil(state.progressQueue.first?.positionSent)
        // A replacement that finished its own viewing keeps its watched write:
        // the older sync was for an earlier stop.
        state.progressQueue = [completion]
        state.recordOfflineProgress(mediaItemId: first, position: 2_590, duration: 2_600, completed: true)
        state.progressQueue = DownloadEngine.ProgressRules.queueAfterFlush(
            state.progressQueue, sent: [completion], results: [first: accepted], watchedFailed: [],
            completed: [first], retryLimit: 4
        )
        XCTAssertEqual(state.progressQueue.first?.needsWatchedWrite, true)
        XCTAssertEqual(state.progressQueue.first?.finishedThisViewing, true)
        // Watched again, then restarted, before the older sync came back: the
        // partial entry carries the later viewing's write, which still has to
        // be sent.
        state.recordOfflineProgress(mediaItemId: first, position: 300, duration: 2_600, completed: false)
        state.progressQueue = DownloadEngine.ProgressRules.queueAfterFlush(
            state.progressQueue, sent: [completion], results: [first: accepted], watchedFailed: [],
            completed: [first], retryLimit: 4
        )
        XCTAssertEqual(state.progressQueue.first?.finishedThisViewing, false)
        XCTAssertEqual(state.progressQueue.first?.needsWatchedWrite, true)
        XCTAssertEqual(DownloadEngine.ProgressRules.watchedWrites(state.progressQueue, local: state.localProgress), [first])
        state.progressQueue.removeAll()
        state.recordOfflineProgress(mediaItemId: first, position: 610, duration: 2_600, completed: false)
        state.recordOfflineProgress(mediaItemId: first, position: 620, duration: 2_600, completed: false)
        XCTAssertEqual(state.localProgress[first]?.completed, true)
        XCTAssertEqual(state.progressQueue.first?.needsWatchedWrite, false)
    }

    func testRewatchUsesThisEventsCompletionAndLegacyEventsStillDecode() throws {
        let saved = [first: SavedProgress(position: 600, duration: 2_600, completed: true, updatedAt: Date())]
        let data = try JSONEncoder().encode(entry(first))
        var event = try JSONDecoder().decode(DownloadEngine.QueuedProgress.self, from: data)
        XCTAssertNil(event.needsWatchedWrite)
        XCTAssertEqual(DownloadEngine.ProgressRules.watchedWrites([event], local: saved), [first])

        event.needsWatchedWrite = false
        let rewatch = try JSONDecoder().decode(DownloadEngine.QueuedProgress.self, from: JSONEncoder().encode(event))
        XCTAssertTrue(DownloadEngine.ProgressRules.watchedWrites([rewatch], local: saved).isEmpty)
        event.needsWatchedWrite = true
        XCTAssertEqual(DownloadEngine.ProgressRules.watchedWrites([event], local: [:]), [first])
    }

    // MARK: - The app's own request

    /// `SyncProgressRequest`, encoded as `HTTPClient` encodes a body (snake
    /// case keys, ISO 8601 dates) and parsed as the adapters receive it. The
    /// duration, the overwrite flag and the event time stay on the device:
    /// the stop names the item and its position and nothing else. No
    /// `PlaySessionId` (it could end a transcode), no `MediaSourceId` and no
    /// `Failed` flag.
    func testTheAppsOwnRequestBecomesAStopWithOnlyTheItemAndItsPosition() async throws {
        let request = SyncProgressRequest(items: [
            SyncProgressItem(mediaItemId: first, position: 600, duration: 2_600, forceOverwrite: false,
                             updatedAt: Date(timeIntervalSince1970: 1_800_000_000)),
            SyncProgressItem(mediaItemId: second, position: 12.5, duration: 0, forceOverwrite: true),
        ])
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.dateEncodingStrategy = .iso8601
        let encoded = try encoder.encode(request)
        let sent = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let items = try XCTUnwrap(sent["items"] as? [[String: Any]])
        XCTAssertEqual(Set(items[0].keys), ["media_item_id", "position", "duration", "force_overwrite", "updated_at"])

        for server in servers({ _ in (204, [:]) }) {
            let stops = RecordedStops()
            StopReportRequestStub.handler = { request in
                stops.record(request)
                return (204, [:])
            }
            let raw = try await server.sync(try JSONSerialization.jsonObject(with: encoded))
            XCTAssertEqual(stops.bodies, [
                #"{"ItemId":"\#(first)","PositionTicks":6000000000}"#,
                #"{"ItemId":"\#(second)","PositionTicks":125000000}"#,
            ], server.name)
            XCTAssertEqual(stops.paths, Array(repeating: server.stopPath, count: 2), server.name)
            XCTAssertEqual(stops.methods, ["POST", "POST"], server.name)
            let results = try decoded(raw)
            XCTAssertEqual(results.map(\.mediaItemId), [first, second], server.name)
            XCTAssertTrue(results.allSatisfy(\.isOK), server.name)
        }
    }

    /// `position_seconds` is read before `position` when a body has both.
    func testPositionSecondsIsReadBeforePosition() async throws {
        for server in servers({ _ in (204, [:]) }) {
            let stops = RecordedStops()
            StopReportRequestStub.handler = { request in
                stops.record(request)
                return (204, [:])
            }
            _ = try await server.sync(["items": [
                ["media_item_id": first, "position_seconds": 30.0, "position": 600.0] as [String: Any],
            ]])
            XCTAssertEqual(stops.bodies, [#"{"ItemId":"\#(first)","PositionTicks":300000000}"#], server.name)
        }
    }

    func testAnEmptyBatchAsksNothingOfTheServer() async throws {
        for server in servers({ _ in (204, [:]) }) {
            let stops = RecordedStops()
            StopReportRequestStub.handler = { request in
                stops.record(request)
                return (204, [:])
            }
            let raw = try await server.sync(["items": [[String: Any]]()])
            XCTAssertTrue(try decoded(raw).isEmpty, server.name)
            XCTAssertTrue(stops.bodies.isEmpty, server.name)
        }
    }

    /// The item ID goes into the stop as it is, so one that isn't a plain ID
    /// fails the batch before any request names it.
    func testAnItemIDThatIsNotAPlainIDNeverReachesTheServer() async {
        for server in servers({ _ in (204, [:]) }) {
            for id in ["../users", "a/b", "id with space", ""] {
                let stops = RecordedStops()
                StopReportRequestStub.handler = { request in
                    stops.record(request)
                    return (204, [:])
                }
                do {
                    _ = try await server.sync(["items": [["media_item_id": id, "position": 600.0] as [String: Any]]])
                    XCTFail("\(server.name) took \(id)")
                } catch {
                    XCTAssertTrue(stops.bodies.isEmpty, "\(server.name) \(id)")
                }
            }
        }
    }

    // MARK: - Refusals and failures

    /// A 4xx other than 401, 408 and 429 is the server refusing that stop
    /// outright: it's reported as an error, so the queue can use up its
    /// retries, and the stops behind it still go.
    func testEachOutrightRefusalIsReportedAndTheRestStillSend() async throws {
        for status in [400, 403, 404, 405, 409, 410, 422] {
            for server in servers({ _ in (204, [:]) }) {
                let stops = RecordedStops()
                let refused = first
                StopReportRequestStub.handler = { request in
                    (stops.record(request) == refused ? status : 204, [:])
                }
                let raw = try await server.sync(body([first, second]))
                let results = try decoded(raw)
                XCTAssertEqual(results.map(\.mediaItemId), [first, second], "\(server.name) \(status)")
                XCTAssertEqual(results.map(\.isOK), [false, true], "\(server.name) \(status)")
                XCTAssertEqual(stops.bodies.count, 2, "\(server.name) \(status)")
            }
        }
    }

    /// A timeout, rate limiting or a server error says nothing about the
    /// stop. With nothing accepted yet the whole batch fails and stays
    /// queued; after an accepted stop the batch ends there, so the accepted
    /// one is never sent twice and nothing behind the failure is tried.
    func testATemporaryFailureIsNeverReportedAsARefusal() async throws {
        let third = "55555555555555555555555555555555"
        for status in [408, 429, 500, 502, 503] {
            for server in servers({ _ in (204, [:]) }) {
                let stops = RecordedStops()
                var failing = first
                StopReportRequestStub.handler = { [failing] request in
                    (stops.record(request) == failing ? status : 204, [:])
                }
                do {
                    _ = try await server.sync(body([first, second]))
                    XCTFail("\(server.name) \(status): nothing was accepted, so nothing may be reported")
                } catch HTTPError.http(let got, _) {
                    XCTAssertEqual(got, status, server.name)
                }
                XCTAssertEqual(stops.bodies.count, 1, "\(server.name) \(status): the batch stops at the failure")

                let later = RecordedStops()
                failing = second
                StopReportRequestStub.handler = { [failing] request in
                    (later.record(request) == failing ? status : 204, [:])
                }
                let raw = try await server.sync(body([first, second, third]))
                let results = try decoded(raw)
                XCTAssertEqual(results.map(\.mediaItemId), [first], "\(server.name) \(status)")
                XCTAssertTrue(results.allSatisfy(\.isOK), "\(server.name) \(status)")
                XCTAssertEqual(later.bodies.count, 2, "\(server.name) \(status): the third is left for the next sync")
            }
        }
    }

    /// A 401 is an expired sign-in, not a verdict on the stop.
    func testAnExpiredSignInFailsTheBatchInsteadOfBeingReported() async {
        let emby = servers({ _ in (401, [:]) })[0]
        do {
            _ = try await emby.sync(body([first, second]))
            XCTFail("Emby's 401 must not be reported as a refused stop")
        } catch EmbyError.signInRequired {
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        let jellyfin = servers({ _ in (401, [:]) })[1]
        do {
            _ = try await jellyfin.sync(body([first, second]))
            XCTFail("Jellyfin's 401 must not be reported as a refused stop")
        } catch JellyfinError.signInRequired {
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testOnlyA4xxOtherThan401And408And429IsAnOutrightRefusal() {
        for status in [400, 402, 403, 404, 405, 409, 410, 422, 451, 499] {
            XCTAssertTrue(HTTPError.http(statusCode: status, body: nil).isPermanentRejection, "\(status)")
        }
        for status in [200, 204, 301, 304, 399, 401, 408, 429, 500, 502, 503, 504, 599] {
            XCTAssertFalse(HTTPError.http(statusCode: status, body: nil).isPermanentRejection, "\(status)")
        }
        let others: [HTTPError] = [
            .invalidResponse, .requestIdentityChanged, .serverUrlNotConfigured, .invalidURL("x"),
            .network(underlying: URLError(.timedOut)), .network(underlying: URLError(.notConnectedToInternet)),
        ]
        for error in others {
            XCTAssertFalse(error.isPermanentRejection, "\(error)")
        }
    }

    // MARK: - The queue

    /// A stop the server keeps refusing is retried on four more flushes and
    /// then dropped, unless the item was watched to the end, which is never
    /// dropped.
    func testARefusedStopLeavesTheQueueAfterItsRetriesUnlessTheItemWasFinished() {
        var queue = [entry("refused"), entry("finished")]
        let refusals = Dictionary(uniqueKeysWithValues: ["refused", "finished"].map {
            ($0, SyncProgressResult(mediaItemId: $0, status: "error", error: nil))
        })
        var flushes = 0
        while queue.contains(where: { $0.mediaItemId == "refused" }), flushes < 20 {
            queue = DownloadEngine.ProgressRules.queueAfterFlush(
                queue, sent: queue, results: refusals, watchedFailed: [], completed: ["finished"], retryLimit: 4)
            flushes += 1
            if flushes < 5 {
                XCTAssertEqual(queue.map(\.attempts), [flushes, flushes], "After flush \(flushes)")
                XCTAssertTrue(queue.allSatisfy { $0.positionSent != true }, "A refused position was never accepted")
            }
        }
        XCTAssertEqual(flushes, 5, "The first refusal and four retries")
        XCTAssertEqual(queue.map(\.mediaItemId), ["finished"])
        XCTAssertEqual(queue.first?.attempts, 5)
    }

    /// Once a stop is acknowledged and saved as sent, only the watched write
    /// is waited on: the entry stays, marked as sent, through any number of
    /// failed watched writes and leaves on the first that succeeds. A flush
    /// that got no answer at all changes nothing.
    func testAnAcknowledgedStopWaitsOnlyForItsWatchedWrite() {
        let acknowledged = SyncProgressResult(mediaItemId: "finished", status: "ok", error: nil)
        var queue = [entry("finished")]

        queue = DownloadEngine.ProgressRules.queueAfterFlush(
            queue, sent: queue, results: [:], watchedFailed: [], completed: ["finished"], retryLimit: 4)
        XCTAssertEqual(queue.map(\.attempts), [0], "No answer isn't an attempt")
        XCTAssertNil(queue.first?.positionSent)

        queue = DownloadEngine.ProgressRules.queueAfterFlush(
            queue, sent: queue, results: ["finished": acknowledged], watchedFailed: ["finished"],
            completed: ["finished"], retryLimit: 4)
        XCTAssertEqual(queue.first?.positionSent, true)

        // Later flushes don't send the position again, so there's no result.
        for flush in 2...8 {
            queue = DownloadEngine.ProgressRules.queueAfterFlush(
                queue, sent: queue, results: [:], watchedFailed: ["finished"], completed: ["finished"], retryLimit: 4)
            XCTAssertEqual(queue.map(\.mediaItemId), ["finished"], "Flush \(flush): past the retry limit and still kept")
            XCTAssertEqual(queue.first?.positionSent, true, "Flush \(flush)")
            XCTAssertEqual(queue.first?.attempts, flush, "Flush \(flush)")
        }
        queue = DownloadEngine.ProgressRules.queueAfterFlush(
            queue, sent: queue, results: [:], watchedFailed: [], completed: ["finished"], retryLimit: 4)
        XCTAssertTrue(queue.isEmpty, "The watched write went through")
    }

    // MARK: - Helpers

    private struct Server {
        let name: String
        let stopPath: String
        let sync: (Any?) async throws -> Any
    }

    /// Emby and Jellyfin adapters on one stubbed session, each answering
    /// `POST /api/v1/sync/progress`.
    private func servers(_ handler: @escaping (URLRequest) throws -> (Int, Any)) -> [Server] {
        StopReportRequestStub.handler = handler
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StopReportRequestStub.self]
        let session = URLSession(configuration: configuration)
        self.session?.invalidateAndCancel()
        self.session = session
        let emby = EmbyAdapter(connection: EmbyConnection(
            serverURL: "https://media.example.test", token: "test-token", userID: "user-1", identity: nil,
            sessionOverride: session))
        let jellyfin = JellyfinAdapter(connection: JellyfinConnection(
            serverURL: "https://media.example.test/jellyfin", token: "test-token",
            userID: "11111111111111111111111111111111", identity: nil, sessionOverride: session))
        return [
            Server(name: "Emby", stopPath: "/emby/Sessions/Playing/Stopped") { body in
                try await emby.route(method: "POST", path: "/api/v1/sync/progress", query: [:], body: body)
            },
            Server(name: "Jellyfin", stopPath: "/jellyfin/Sessions/Playing/Stopped") { body in
                try await jellyfin.route(method: "POST", path: "/api/v1/sync/progress", query: [:], body: body)
            },
        ]
    }

    private func body(_ ids: [String]) -> [String: Any] {
        ["items": ids.map { ["media_item_id": $0, "position": 600.0] as [String: Any] }]
    }

    private func decoded(_ raw: Any) throws -> [SyncProgressResult] {
        let data = try JSONSerialization.data(withJSONObject: raw)
        return try HTTPClient.makeJSONDecoder().decode(SyncProgressResultsResponse.self, from: data).results
    }

    private func entry(_ id: String) -> DownloadEngine.QueuedProgress {
        DownloadEngine.QueuedProgress(id: UUID(), mediaItemId: id, position: 600, duration: 2_600,
                                      updatedAt: Date(timeIntervalSince1970: 100), attempts: 0, positionSent: nil)
    }
}

/// The stop reports a stubbed server received, gathered from the stub's
/// thread.
private final class RecordedStops: @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [(method: String, path: String, body: String)] = []

    /// Notes the request and returns the `ItemId` its body names.
    @discardableResult
    func record(_ request: URLRequest) -> String? {
        let object = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any]
        let sorted = object.flatMap { try? JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys]) }
        lock.lock(); defer { lock.unlock() }
        requests.append((request.httpMethod ?? "", request.url?.path ?? "", sorted.map { String(decoding: $0, as: UTF8.self) } ?? ""))
        return object?["ItemId"] as? String
    }

    var bodies: [String] { lock.lock(); defer { lock.unlock() }; return requests.map(\.body) }
    var paths: [String] { lock.lock(); defer { lock.unlock() }; return requests.map(\.path) }
    var methods: [String] { lock.lock(); defer { lock.unlock() }; return requests.map(\.method) }
}

private final class StopReportRequestStub: URLProtocol {
    // Read and written only while `lock` is held. Not a `Mutex`, because the
    // handler is a test's closure returning `Any`, which isn't Sendable.
    private static let lock = NSLock()
    nonisolated(unsafe) private static var storedHandler: ((URLRequest) throws -> (Int, Any))?
    static var handler: ((URLRequest) throws -> (Int, Any))? {
        get { lock.lock(); defer { lock.unlock() }; return storedHandler }
        set { lock.lock(); defer { lock.unlock() }; storedHandler = newValue }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            // A request still in flight after its test's tearDown cleared the
            // handler fails on its own instead of asserting into the next test.
            guard let handler = Self.handler else { throw URLError(.cancelled) }
            // URLSession hands a POST body to the protocol as a stream.
            var request = request
            if request.httpBody == nil, let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var data = Data()
                var buffer = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let count = stream.read(&buffer, maxLength: buffer.count)
                    guard count >= 0 else { throw URLError(.cannotDecodeContentData) }
                    if count == 0 { break }
                    data.append(contentsOf: buffer.prefix(count))
                }
                request.httpBody = data
            }
            let (status, body) = try handler(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                           headerFields: ["Content-Type": "application/json"])!
            let data = try JSONSerialization.data(withJSONObject: body, options: [.fragmentsAllowed])
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }
    override func stopLoading() {}
}
