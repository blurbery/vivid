import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Silo's HLS streams and remuxes carry no subtitle streams, so there the
/// player lists the media file's own text subtitles from the files Silo
/// serves for them: rows that read like the engine's embedded rows, fetched
/// only when chosen, never sent to Silo, and carried across reloads by
/// stream index. While the stored file plays the engine lists them itself
/// and none of this applies.
@MainActor
final class SiloEmbeddedSubtitleFileTests: XCTestCase {
    private let request = StreamRequest(url: URL(string: "https://silo.example.test/api/v1/playback/transcode/session-1/master.m3u8")!,
                                        headers: ["Authorization": "Bearer test"], serverUrl: "https://silo.example.test")

    private func sidecarID(_ index: Int) -> Int64 { SubtitleTrackIdSpace.makeSidecarTrackId(urlIndex: index) }

    private func item(_ index: Int, source: String, codec: String = "subrip", language: String? = "en",
                      label: String? = nil, forced: Bool = false, isDefault: Bool = false,
                      hearingImpaired: Bool = false, delivery: String = "sidecar",
                      url: String?? = nil, streamIndex: Int? = nil) -> PlaybackV3SubtitleInventoryItem {
        let pin = streamIndex.map { "&embedded_stream_index=\($0)" } ?? ""
        let defaultURL: String? = delivery == "sidecar" ? "/stream/session-1/subtitles/\(index).vtt?file_id=42\(pin)" : nil
        return PlaybackV3SubtitleInventoryItem(
            trackId: "file:42:subtitle:\(index)", combinedIndex: index, source: source, codec: codec,
            language: language, label: label, forced: forced, default: isDefault, hearingImpaired: hearingImpaired,
            delivery: delivery, url: url ?? defaultURL, fontBundleUrl: nil)
    }

    /// A file beside the media, three of the file's own streams (full
    /// English, forced English, Japanese PGS), a DVD bitmap stream and a
    /// stored subtitle, as Silo's combined index orders them.
    private var inventory: [PlaybackV3SubtitleInventoryItem] {
        [
            item(0, source: "external", codec: "srt", label: "movie.en.srt"),
            item(1, source: "embedded", label: "English", isDefault: true, streamIndex: 2),
            item(2, source: "embedded", label: "Signs", forced: true, streamIndex: 3),
            item(3, source: "embedded", codec: "hdmv_pgs_subtitle", language: "ja", label: "Japanese",
                 url: "/stream/session-1/subtitles/3.sup?file_id=42&embedded_stream_index=4"),
            item(4, source: "embedded", codec: "dvd_subtitle", language: "fr", delivery: "burn_in_only"),
            item(5, source: "downloaded", codec: "srt", label: "Movie.2020.WEB (opensubtitles)"),
        ]
    }

    private func catalogTrack(index: Int?, codec: String, external: Bool = false) -> SubtitleTrack {
        SubtitleTrack(index: index, codec: codec, language: "eng", title: nil, embeddedTitle: nil,
                      forced: false, hearingImpaired: false, isDefault: false, external: external,
                      externalPath: external ? "movie.en.\(codec)" : nil)
    }

    private var version: FileVersion {
        FileVersion(fileId: 42, fileName: "movie.mkv", resolution: "1920x1080", codecVideo: "h264",
                    codecAudio: "aac", hdr: false, container: "mkv", fileSize: 1_000, duration: 120,
                    bitrate: 8_000_000, videoTracks: nil, audioTracks: nil,
                    subtitleTracks: [
                        catalogTrack(index: 2, codec: "subrip"), catalogTrack(index: 3, codec: "subrip"),
                        catalogTrack(index: 4, codec: "hdmv_pgs_subtitle"), catalogTrack(index: 5, codec: "dvd_subtitle"),
                        catalogTrack(index: nil, codec: "srt", external: true),
                    ], chapters: nil)
    }

    /// The vendored Silo plan with its delivery replaced.
    private func plan(delivery: String) throws -> PlaybackV3Plan {
        let url = try PlaybackV3FixtureTestSupport.fixtureURL(named: "decision_response", bundleClass: Self.self)
        var response = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var plan = try XCTUnwrap(response["playback_plan"] as? [String: Any])
        plan["delivery"] = delivery
        response["playback_plan"] = plan
        let decoded = try PlaybackV3FixtureTestSupport.decoder.decode(
            PlaybackV3DecisionResponse.self, from: JSONSerialization.data(withJSONObject: response))
        return try XCTUnwrap(decoded.playbackPlan)
    }

    private func watchDetail() throws -> WatchDetail {
        try PlaybackV3FixtureTestSupport.decoder.decode(WatchDetail.self, from: Data("""
            {"content_id":"film","type":"movie","title":"Film"}
            """.utf8))
    }

    /// The vendored Silo plan, prepared as a load of it would be.
    private func prepared(delivery: String) throws -> PreparedPlayback {
        let plan = try plan(delivery: delivery)
        return PreparedPlayback(
            watchDetail: try watchDetail(), selectedVersion: version,
            session: ApplePlaybackV3PlanAdapter.playbackSession(
                plan: plan, sessionId: "session-1", selectedVersion: version, serverFeatures: []),
            protocolV3: PreparedPlaybackV3(
                playbackAttemptId: "apple:fixture-attempt", planAttemptId: "apple-plan:fixture-attempt",
                planAttemptKey: plan.planAttemptKey, outputContextId: nil,
                serverFeatures: [PlaybackProtocolV3.planFeature], plan: plan))
    }

    /// One embedded subtitle stream at `streamIndex`, as the engine lists it
    /// when it opens the stored file.
    private func engineTrackList(streamIndex: Int) -> [[String: Any]] {
        [["type": "sub", "id": Int64(1), "ff-index": Int64(streamIndex), "title": "Signs", "codec": "subrip",
          "lang": "eng", "external": false, "selected": false]]
    }

    private func withPlayer(_ body: (PlayerViewModel) throws -> Void) async throws {
        let model = PlayerViewModel()
        var failure: Error?
        do { try body(model) } catch { failure = error }
        model.cleanup()
        await model.waitForCleanupCompletion()
        if let failure { throw failure }
    }

    /// Offers `inventory` as a Silo stream without subtitle streams would.
    private func offerTranscode(_ model: PlayerViewModel, _ items: [PlaybackV3SubtitleInventoryItem]? = nil) {
        let items = items ?? inventory
        for entry in items {
            model.offerSiloSidecar(entry, request: request, nativeApiMajor: nil, embeddedIn: (items, version))
        }
    }

    /// Points an offered file at a local WebVTT file, so choosing it reads
    /// the disk rather than the network.
    private func useLocalFile(_ model: PlayerViewModel, index: Int) throws -> URL {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("vivid-embedded-subtitle-test-\(UUID().uuidString).vtt")
        try Data("WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nHello\n".utf8).write(to: file)
        var sidecar = try XCTUnwrap(model.lazySubtitleSidecars[sidecarID(index)])
        sidecar = ExternalSubtitleTrack(
            url: file, name: sidecar.name, language: sidecar.language, isForced: sidecar.isForced,
            isHearingImpaired: sidecar.isHearingImpaired, isDefault: sidecar.isDefault, formatHint: "vtt")
        model.lazySubtitleSidecars[sidecarID(index)] = sidecar
        return file
    }

    private func establishLoad(_ model: PlayerViewModel) {
        let epoch = VividPlaybackController.LoadEpoch(rawValue: 1)
        model.activeVividLoadEpoch = epoch
        model.establishedVividLoadEpoch = epoch
    }

    // MARK: - Which plan items are offered

    func testOnlyTheFilesOwnTextStreamsCountAsEmbeddedFiles() throws {
        XCTAssertEqual(inventory.map(ServerSubtitleSidecars.isSiloEmbeddedSidecar),
                       [false, true, true, false, false, false],
                       "the file's own text streams; not PGS (.sup), burn-in-only, files or stored subtitles")
        // Silo serves every text stream as WebVTT, and ASS or SSA as ASS,
        // whatever the stream's codec.
        XCTAssertTrue(ServerSubtitleSidecars.isSiloEmbeddedSidecar(item(1, source: "embedded", codec: "mov_text")))
        XCTAssertTrue(ServerSubtitleSidecars.isSiloEmbeddedSidecar(
            item(1, source: "embedded", codec: "ass", url: "/api/v2/stream/s/subtitles/1.ass?file_id=42&embedded_stream_index=0")))
        XCTAssertFalse(ServerSubtitleSidecars.isSiloEmbeddedSidecar(item(1, source: "embedded", url: .some(nil))))
        XCTAssertFalse(ServerSubtitleSidecars.isSiloEmbeddedSidecar(
            item(1, source: "embedded", url: "/stream/session-1/subtitles/1?file_id=42")), "no format to read")

        // The vendored Silo plan: an ASS stream, a PGS stream, a DVD stream.
        let silo = try plan(delivery: PlaybackProtocolV3.PlanDelivery.transcodeHLS).subtitle.inventory
        XCTAssertEqual(silo.filter(ServerSubtitleSidecars.isSiloEmbeddedSidecar).map(\.combinedIndex), [1])
    }

    func testOnlyTheStoredFileCarriesItsSubtitleStreams() throws {
        typealias Delivery = PlaybackProtocolV3.PlanDelivery
        XCTAssertFalse(PlayerViewModel.siloStreamOmitsEmbeddedSubtitles(try plan(delivery: Delivery.originalHTTP)))
        for delivery in [Delivery.transcodeHLS, Delivery.remuxHLS, Delivery.remuxProgressive] {
            XCTAssertTrue(PlayerViewModel.siloStreamOmitsEmbeddedSubtitles(try plan(delivery: delivery)), delivery)
        }
    }

    func testStreamIndexComesFromTheURLOrTheCatalogue() {
        let items = inventory
        XCTAssertEqual(ServerSubtitleSidecars.siloEmbeddedStreamIndex(items[1], inventory: items, version: version), 2)
        XCTAssertEqual(ServerSubtitleSidecars.siloEmbeddedStreamIndex(items[2], inventory: items, version: nil), 3)
        // An older Silo's URL has no pin: the second embedded plan item is
        // the catalogue's second embedded track.
        let unpinned = item(2, source: "embedded")
        XCTAssertEqual(ServerSubtitleSidecars.siloEmbeddedStreamIndex(unpinned, inventory: items, version: version), 3)
        XCTAssertNil(ServerSubtitleSidecars.siloEmbeddedStreamIndex(unpinned, inventory: items, version: nil))
        XCTAssertNil(ServerSubtitleSidecars.siloEmbeddedStreamIndex(items[0], inventory: items, version: version),
                     "a file beside the media is no stream")
    }

    func testStreamIndexPrefersThePublishedField() throws {
        let json = """
        {"track_id": "file:42:subtitle:1", "combined_index": 1, "source": "embedded", "codec": "subrip",
         "language": "en", "label": "English", "forced": false, "default": false, "hearing_impaired": false,
         "delivery": "sidecar", "url": "/stream/session-1/subtitles/1.vtt?file_id=42&embedded_stream_index=9",
         "stream_index": 6, "container_track_id": "7", "native_selectable": true}
        """
        let published = try PlaybackV3FixtureTestSupport.decoder.decode(PlaybackV3SubtitleInventoryItem.self, from: Data(json.utf8))
        XCTAssertEqual(published.streamIndex, 6)
        XCTAssertEqual(ServerSubtitleSidecars.siloEmbeddedStreamIndex(published, inventory: [published], version: version), 6)
        XCTAssertNil(inventory[1].streamIndex, "an older Silo publishes none, and the URL's pin stands in")
    }

    /// `mountSessionSubtitleFiles` is where a load decides: only a plan that
    /// doesn't play the stored file offers the file's own text subtitles.
    func testLoadOffersEmbeddedFilesOnlyWhenTheStreamHasNoSubtitleStreams() async throws {
        typealias Delivery = PlaybackProtocolV3.PlanDelivery
        // The vendored plan: a file (0), an ASS stream (1), a PGS stream (2),
        // a DVD stream (3) and a stored subtitle (4).
        try await withPlayer { model in
            model.mountSessionSubtitleFiles(prepared: try prepared(delivery: Delivery.originalHTTP), streamRequest: request)
            XCTAssertEqual(Set(model.lazySubtitleSidecars.keys), Set([0, 4].map(sidecarID)))
            XCTAssertTrue(model.siloEmbeddedSubtitleRows.isEmpty, "the engine lists the stored file's own streams")
        }
        for delivery in [Delivery.transcodeHLS, Delivery.remuxHLS, Delivery.remuxProgressive] {
            try await withPlayer { model in
                model.mountSessionSubtitleFiles(prepared: try prepared(delivery: delivery), streamRequest: request)
                XCTAssertEqual(Set(model.lazySubtitleSidecars.keys), Set([0, 1, 4].map(sidecarID)), delivery)
                XCTAssertEqual(Array(model.siloEmbeddedSubtitleRows.keys), [sidecarID(1)], delivery)
                XCTAssertEqual(model.siloEmbeddedSubtitleStreams, [sidecarID(1): 0], delivery)
                XCTAssertEqual(model.lazySubtitleSidecars[sidecarID(1)]?.formatHint, "ass")
            }
        }
    }

    // MARK: - Rows

    func testRowReadsLikeTheEnginesEmbeddedRow() {
        let row = ServerSubtitleSidecars.siloEmbeddedSidecarRow(
            item(2, source: "embedded", label: "Signs", forced: true, hearingImpaired: true), streamIndex: 3)
        XCTAssertEqual(row.trackId, sidecarID(2))
        XCTAssertEqual(row.srcId, 2)
        XCTAssertNil(row.ffIndex, "the engine holds no such stream")
        XCTAssertFalse(row.isExternal)
        XCTAssertEqual(row.codec, "subrip")
        XCTAssertEqual(row.title, "Signs")
        XCTAssertTrue(row.isForced)
        XCTAssertTrue(row.isHearingImpaired)
        XCTAssertEqual(row.attributePillLabels(includeLanguage: false), ["SUBRIP", "Forced", "SDH"], "no External pill")

        // Silo labels an untitled stream with its language.
        let untitled = ServerSubtitleSidecars.siloEmbeddedSidecarRow(item(1, source: "embedded", label: "en"), streamIndex: 2)
        XCTAssertNil(untitled.title)
        XCTAssertEqual(untitled.languageFirstPrimaryLabel, "English")
        // With neither, it's numbered by its stream like an engine track.
        let unnamed = ServerSubtitleSidecars.siloEmbeddedSidecarRow(item(1, source: "embedded", language: nil), streamIndex: 2)
        XCTAssertEqual(unnamed.primaryLabel, "Track 2")
    }

    func testServerStreamOffersTheFilesTextSubtitlesAndDirectPlayDoesNot() async throws {
        try await withPlayer { model in
            // The stored file: the engine lists its streams, so only files
            // are offered, exactly as before.
            for entry in inventory { model.offerSiloSidecar(entry, request: request, nativeApiMajor: nil) }
            XCTAssertEqual(Set(model.lazySubtitleSidecars.keys), Set([0, 5].map(sidecarID)))
            XCTAssertTrue(model.siloEmbeddedSubtitleRows.isEmpty)
            XCTAssertTrue(model.siloEmbeddedSubtitleStreams.isEmpty)
        }
        try await withPlayer { model in
            offerTranscode(model)
            XCTAssertEqual(Set(model.lazySubtitleSidecars.keys), Set([0, 1, 2, 5].map(sidecarID)),
                           "the file's text streams join the files; bitmap streams have no file to fetch")
            XCTAssertEqual(Set(model.siloEmbeddedSubtitleRows.keys), Set([1, 2].map(sidecarID)))
            XCTAssertEqual(model.siloEmbeddedSubtitleStreams, [sidecarID(1): 2, sidecarID(2): 3])
            let file = try XCTUnwrap(model.lazySubtitleSidecars[sidecarID(1)])
            XCTAssertEqual(file.url.absoluteString,
                           "https://silo.example.test/api/v1/stream/session-1/subtitles/1.vtt?file_id=42&embedded_stream_index=2",
                           "the URL is replayed as Silo sent it")
            XCTAssertEqual(file.httpHeaders?["Authorization"], "Bearer test")
            XCTAssertEqual(file.formatHint, "vtt")

            // Embedded rows lead, where the engine's would be, then the files
            // in combined index order.
            let rows = PlayerViewModel.siloSidecarRows(model.lazySubtitleSidecars, embedded: model.siloEmbeddedSubtitleRows)
            XCTAssertEqual(rows.map(\.trackId), [1, 2, 0, 5].map(sidecarID))
            XCTAssertEqual(rows.map(\.isExternal), [false, false, true, true])
            XCTAssertEqual(Set(rows.map(\.trackId)).count, rows.count, "one row per subtitle")
            XCTAssertTrue(rows[0].isDefault)
            XCTAssertTrue(rows[1].isForced)

            XCTAssertFalse(model.offerSiloSidecar(inventory[1], request: request, nativeApiMajor: nil,
                                                  embeddedIn: (inventory, version)), "offered once")
        }
    }

    func testFetchedEmbeddedFileKeepsItsPlaceAheadOfTheFiles() {
        func row(_ id: Int64, external: Bool) -> PlayerTrack {
            PlayerTrack(trackId: id, kind: .sub, title: nil, lang: "en", codec: nil, audioChannelCount: nil,
                        bitrate: nil, isDefault: false, isForced: false, isHearingImpaired: false,
                        isExternal: external, isSelected: false, ffIndex: nil, srcId: nil)
        }
        let embedded = [sidecarID(1): row(sidecarID(1), external: false), sidecarID(2): row(sidecarID(2), external: false)]
        // The engine lists a fetched file after its own streams and other
        // mounted files; the rest are still waiting.
        let published = [row(7, external: false), row(sidecarID(0), external: true), row(sidecarID(2), external: false),
                         row(sidecarID(1), external: false), row(sidecarID(5), external: true)]
        XCTAssertEqual(PlayerViewModel.orderedSiloEmbeddedRows(published, embedded: embedded).map(\.trackId),
                       [7, sidecarID(1), sidecarID(2), sidecarID(0), sidecarID(5)])
        XCTAssertEqual(PlayerViewModel.orderedSiloEmbeddedRows(published, embedded: [:]), published, "direct play is untouched")
    }

    // MARK: - Picking

    func testEmbeddedFileRowCanBePickedButNeverAsASecondSubtitle() async throws {
        try await withPlayer { model in
            offerTranscode(model)
            let row = try XCTUnwrap(model.siloEmbeddedSubtitleRows[sidecarID(1)])
            XCTAssertTrue(model.isSelectableSubtitle(row))
            XCTAssertFalse(model.canRenderAsSecondarySubtitle(row))
            // A row in the sidecar ID space with no file behind it stays out.
            let stray = ServerSubtitleSidecars.siloEmbeddedSidecarRow(item(9, source: "embedded"), streamIndex: 9)
            XCTAssertFalse(model.isSelectableSubtitle(stray))
        }
    }

    func testPickIsCarriedByStreamIndexAndNeverSentToSilo() async throws {
        try await withPlayer { model in
            offerTranscode(model)
            model.selectedSubtitleId = sidecarID(2)
            model.hasExplicitSubtitleChoice = true
            XCTAssertFalse(model.hasDisabledServerSubtitlesForResume)
            XCTAssertEqual(model.resolvedSubtitleTrackIndexForResume(), 3,
                           "the stream's own index, which the stored file and Silo's file for it share")
            XCTAssertNil(model.resolvedSidecarSubtitleTrackIdForResume())
            XCTAssertEqual(model.resolvedProtocolV3SubtitleIndexForResume(), -1, "Silo is asked for no subtitle")

            // A file beside the media is still re-applied by its own row.
            model.selectedSubtitleId = sidecarID(0)
            XCTAssertEqual(model.resolvedSubtitleTrackIndexForResume(), -1)
            // Off stays Off.
            model.selectedSubtitleId = nil
            XCTAssertTrue(model.hasDisabledServerSubtitlesForResume)
            XCTAssertEqual(model.resolvedSubtitleTrackIndexForResume(), -1)
        }
    }

    /// A replacement load that fails after clearing its Silo files leaves
    /// the carried pick unapplied. A route advance then reads the intent
    /// again and must get that pick back, not Off.
    func testCarriedPickSurvivesAReplacementLoadThatFailed() async throws {
        let silo = try prepared(delivery: PlaybackProtocolV3.PlanDelivery.transcodeHLS).protocolV3
        try await withPlayer { model in
            model.activePreparedProtocolV3 = silo
            model.hasExplicitSubtitleChoice = true
            // What the failed load left: the old row still selected, its
            // file maps cleared, and the carried stream index unapplied.
            model.selectedSubtitleId = sidecarID(2)
            model.pendingSubtitleFfIndex = 3
            XCTAssertEqual(model.resolvedSubtitleTrackIndexForResume(), 3)
            // Or the selection already cleared by the failed load's inventory.
            model.selectedSubtitleId = nil
            XCTAssertFalse(model.hasDisabledServerSubtitlesForResume)
            XCTAssertEqual(model.resolvedSubtitleTrackIndexForResume(), 3)
            // An explicit Off replaces it.
            model.pendingSubtitleFfIndex = -1
            XCTAssertTrue(model.hasDisabledServerSubtitlesForResume)
            XCTAssertEqual(model.resolvedSubtitleTrackIndexForResume(), -1)
        }
    }

    func testStreamIndexFindsItsRow() async throws {
        try await withPlayer { model in
            offerTranscode(model)
            model.adoptVividInventory()
            XCTAssertEqual(model.siloEmbeddedSubtitleRow(streamIndex: 3)?.trackId, sidecarID(2))
            XCTAssertNil(model.siloEmbeddedSubtitleRow(streamIndex: 4), "the PGS stream has no file")
            XCTAssertNil(model.siloEmbeddedSubtitleRow(streamIndex: nil))
            XCTAssertEqual(PlayerViewModel.siloEmbeddedSubtitleTrackID(streamIndex: 3, in: [sidecarID(4): 3, sidecarID(2): 3]),
                           sidecarID(2), "a stream named twice resolves the same way every time")
        }
    }

    /// A subtitle chosen on the detail page is named by its stream index
    /// there. On a server stream it lands on Silo's file for that stream,
    /// and a choice of a file beside the media never lands on a stream.
    func testDetailPageChoiceOfAnEmbeddedTrackFindsSilosFile() async throws {
        let plan = try plan(delivery: PlaybackProtocolV3.PlanDelivery.transcodeHLS)
        try await withPlayer { model in
            offerTranscode(model, plan.subtitle.inventory)
            model.adoptVividInventory()
            XCTAssertEqual(model.subtitleRow(forDetailChoice: 0, plan: plan)?.trackId, sidecarID(1),
                           "stream 0 is the ASS track the plan lists at index 1")
            XCTAssertNil(model.subtitleRow(forDetailChoice: 1, plan: plan), "the PGS stream has no file")
            XCTAssertNil(model.subtitleRow(forDetailChoice: sidecarID(1), plan: plan),
                         "a second file beside the media, which this plan doesn't have, isn't the stream at index 1")
        }
    }

    /// The other direction: a pick made on a server stream is carried by
    /// stream index, so when the stored file plays next (Original quality, a
    /// route change) it finds the engine's own track, and no file is offered.
    func testPickMovesFromSilosFileToTheEnginesTrack() async throws {
        try await withPlayer { model in
            offerTranscode(model)
            model.selectedSubtitleId = sidecarID(2)
            model.hasExplicitSubtitleChoice = true
            let carried = model.resolvedSubtitleTrackIndexForResume()
            XCTAssertEqual(carried, 3)
            // An AirPlay hand-off sends the same index, which the bridge
            // turns into the plan's combined index for the receiver.
            XCTAssertEqual(ApplePlaybackV3PlanAdapter.serverCombinedSubtitleIndex(ffmpegStreamIndex: 3, in: version), 2)

            // The next load plays the stored file.
            model.selectedSubtitleId = nil
            model.lazySubtitleSidecars = [:]
            model.siloEmbeddedSubtitleRows = [:]
            model.siloEmbeddedSubtitleStreams = [:]
            for entry in inventory { model.offerSiloSidecar(entry, request: request, nativeApiMajor: nil) }
            model.vividPlaybackController.engine.debugReceiveProperty("track-list", value: engineTrackList(streamIndex: 3))
            model.pendingSubtitleFfIndex = carried
            establishLoad(model)
            model.adoptVividInventory()
            XCTAssertEqual(model.selectedSubtitleId, 3, "the engine's own track for the stream")
            XCTAssertNil(model.pendingSubtitleFfIndex)
            XCTAssertEqual(model.subtitleTracks.map(\.trackId), [3, sidecarID(0), sidecarID(5)], "one row for it")
            XCTAssertEqual(model.resolvedSubtitleTrackIndexForResume(), 3)
        }
    }

    /// A row whose stream can't be named (an older Silo, no catalogue track)
    /// still works; it's remembered like Silo's other files instead.
    func testRowWithoutAStreamIndexIsRememberedAsAFile() async throws {
        var file: URL?
        defer { if let file { try? FileManager.default.removeItem(at: file) } }
        try await withPlayer { model in
            let unpinned = item(1, source: "embedded", label: "English")
            let bare = FileVersion(fileId: 42, fileName: "movie.mkv", resolution: nil, codecVideo: "h264",
                                   codecAudio: "aac", hdr: false, container: "mkv", fileSize: 1_000, duration: 120,
                                   bitrate: 8_000_000, videoTracks: nil, audioTracks: nil, subtitleTracks: nil, chapters: nil)
            XCTAssertTrue(model.offerSiloSidecar(unpinned, request: request, nativeApiMajor: nil, embeddedIn: ([unpinned], bare)))
            XCTAssertNotNil(model.siloEmbeddedSubtitleRows[sidecarID(1)])
            XCTAssertTrue(model.siloEmbeddedSubtitleStreams.isEmpty)
            file = try useLocalFile(model, index: 1)
            model.currentWatchDetail = try watchDetail()
            model.currentSelectedVersion = bare
            model.adoptVividInventory()
            let row = try XCTUnwrap(model.subtitleTracks.first { $0.trackId == sidecarID(1) })
            XCTAssertFalse(row.isExternal)
            model.selectSubtitle(row)
            XCTAssertEqual(model.selectedSubtitleId, sidecarID(1))
            XCTAssertEqual(model.localExternalSubtitlePick?.trackID, sidecarID(1))
            XCTAssertEqual(model.localExternalSubtitlePick?.contentID, "film")
            XCTAssertEqual(model.resolvedSubtitleTrackIndexForResume(), -1)
        }
    }

    /// A file Silo couldn't deliver is forgotten: subtitles go off with a
    /// notice, the row is offered again, and picking it fetches it again.
    /// Files added with the load (Emby, Jellyfin, downloads) aren't touched.
    func testFailedFileGoesOffAndCanBePickedAgain() async throws {
        let model = PlayerViewModel()
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("vivid-embedded-subtitle-test-\(UUID().uuidString).vtt")
        defer { try? FileManager.default.removeItem(at: file) }
        offerTranscode(model)
        // The file isn't there yet, as when Silo stops partway through.
        model.lazySubtitleSidecars[sidecarID(2)] = ExternalSubtitleTrack(url: file, name: "Signs", language: "en", formatHint: "vtt")
        establishLoad(model)
        model.adoptVividInventory()
        let row = try XCTUnwrap(model.subtitleTracks.first { $0.trackId == sidecarID(2) })
        model.selectSubtitle(row)
        XCTAssertEqual(model.selectedSubtitleId, sidecarID(2))
        var failures: [Int] = []
        let subscription = model.vividPlaybackController.engine.externalSubtitleFailed.sink { failures.append($0) }
        defer { subscription.cancel() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while failures.isEmpty && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(failures.count, 1)

        // A file that isn't one of Silo's fetched-on-demand files is left alone.
        model.handleSubtitleFileFailure(sidecarID(40))
        XCTAssertEqual(model.selectedSubtitleId, sidecarID(2))
        XCTAssertNil(model.activeNotice)

        model.handleSubtitleFileFailure(sidecarID(2))
        XCTAssertNil(model.selectedSubtitleId)
        XCTAssertNotNil(model.activeNotice)
        XCTAssertFalse(model.vividPlaybackController.containsSubtitle(appTrackID: sidecarID(2)))
        XCTAssertNil(model.vividPlaybackController.engine.activeSubtitleTrackIndex)
        XCTAssertEqual(model.subtitleTracks.map(\.trackId), [1, 2, 0, 5].map(sidecarID), "the row is still offered")
        XCTAssertNil(model.pendingSubtitleFfIndex, "nothing fetches it again by itself")
        model.adoptVividInventory()
        XCTAssertFalse(model.vividPlaybackController.containsSubtitle(appTrackID: sidecarID(2)))
        // Handling it twice changes nothing more.
        model.handleSubtitleFileFailure(sidecarID(2))
        XCTAssertNil(model.selectedSubtitleId)

        // Picking the row again fetches the file again.
        try Data("WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nHello\n".utf8).write(to: file)
        let again = try XCTUnwrap(model.subtitleTracks.first { $0.trackId == sidecarID(2) })
        XCTAssertTrue(model.isSelectableSubtitle(again))
        model.selectSubtitle(again)
        XCTAssertEqual(model.selectedSubtitleId, sidecarID(2))
        XCTAssertTrue(model.vividPlaybackController.containsSubtitle(appTrackID: sidecarID(2)))
        let engine = model.vividPlaybackController.engine
        let loaded = ContinuousClock.now.advanced(by: .seconds(3))
        while engine.isLoadingSubtitles && ContinuousClock.now < loaded { try await Task.sleep(for: .milliseconds(5)) }
        engine.debugReceivePlaybackTime(1.5)
        XCTAssertEqual(engine.subtitleCues.count, 1)
        XCTAssertEqual(failures.count, 1)
        model.cleanup()
        await model.waitForCleanupCompletion()
    }

    /// The detail page keeps the engine's subtitle list as the file's own
    /// for five minutes. A server stream lists none of the file's streams,
    /// so only a load of the stored file may be kept.
    func testOnlyAStoredFileLoadIsKeptAsTheFilesSubtitleList() {
        XCTAssertTrue(PlayerViewModel.recordsFileSubtitleInventory(sessionReady: true, playsStoredFile: true))
        XCTAssertFalse(PlayerViewModel.recordsFileSubtitleInventory(sessionReady: true, playsStoredFile: false),
                       "a Silo HLS stream or remux, or an Emby or Jellyfin transcode")
        XCTAssertFalse(PlayerViewModel.recordsFileSubtitleInventory(sessionReady: true, playsStoredFile: nil), "no load")
        XCTAssertFalse(PlayerViewModel.recordsFileSubtitleInventory(sessionReady: false, playsStoredFile: true))
        typealias Delivery = PlaybackProtocolV3.PlanDelivery
        let stored = URL(string: "https://silo.example.test/api/v1/stream/session-1")!
        XCTAssertTrue(VividLoadSpec.playsStoredFile(url: stored, delivery: Delivery.originalHTTP,
                                                    isLegacyDirect: false, nativeRemoteHLS: false))
        for delivery in [Delivery.transcodeHLS, Delivery.remuxHLS] {
            XCTAssertFalse(VividLoadSpec.playsStoredFile(url: stored, delivery: delivery,
                                                         isLegacyDirect: false, nativeRemoteHLS: true), delivery)
        }
        XCTAssertFalse(VividLoadSpec.playsStoredFile(url: stored, delivery: Delivery.remuxProgressive,
                                                     isLegacyDirect: false, nativeRemoteHLS: false))
        // Emby and Jellyfin: the stored file with Static=true, or an HLS transcode.
        let direct = URL(string: "https://emby.example.test/Videos/1/stream.mkv?Static=true")!
        let transcode = URL(string: "https://emby.example.test/Videos/1/master.m3u8")!
        XCTAssertTrue(VividLoadSpec.playsStoredFile(url: direct, delivery: Delivery.originalHTTP,
                                                    isLegacyDirect: true, nativeRemoteHLS: false))
        XCTAssertFalse(VividLoadSpec.playsStoredFile(url: transcode, delivery: Delivery.originalHTTP,
                                                     isLegacyDirect: true, nativeRemoteHLS: true))
    }

    /// The whole path on a server stream: a pick carried in by stream index
    /// (from the detail page, a quality change or a renewal) selects Silo's
    /// file for that stream, the row stays where it was and reads the same,
    /// picking it again changes nothing, and Off turns it off. No replan is
    /// involved at any point.
    func testCarriedPickSelectsSilosFileForTheStream() async throws {
        var file: URL?
        defer { if let file { try? FileManager.default.removeItem(at: file) } }
        try await withPlayer { model in
            offerTranscode(model)
            file = try useLocalFile(model, index: 2)
            model.hasExplicitSubtitleChoice = true
            model.pendingSubtitleFfIndex = 3

            // Startup inventory: held until the load is established.
            model.adoptVividInventory()
            XCTAssertNil(model.selectedSubtitleId)
            XCTAssertEqual(model.pendingSubtitleFfIndex, 3)
            XCTAssertFalse(model.vividPlaybackController.containsSubtitle(appTrackID: sidecarID(2)), "nothing fetched yet")
            XCTAssertEqual(model.subtitleTracks.map(\.trackId), [1, 2, 0, 5].map(sidecarID))

            establishLoad(model)
            model.adoptVividInventory()
            XCTAssertEqual(model.selectedSubtitleId, sidecarID(2))
            XCTAssertNil(model.pendingSubtitleFfIndex)
            XCTAssertTrue(model.vividPlaybackController.containsSubtitle(appTrackID: sidecarID(2)))
            XCTAssertNil(model.localExternalSubtitlePick, "carried by stream index, not as a device-only file")
            XCTAssertNil(model.protocolV3ReplanTask)

            // The engine now lists the fetched file; the row keeps its place
            // and its look, and there is still one row per subtitle.
            model.adoptVividInventory()
            XCTAssertEqual(model.subtitleTracks.map(\.trackId), [1, 2, 0, 5].map(sidecarID))
            let row = try XCTUnwrap(model.subtitleTracks.first { $0.trackId == sidecarID(2) })
            XCTAssertTrue(row.isSelected)
            XCTAssertFalse(row.isExternal)
            XCTAssertEqual(row.title, "Signs")
            XCTAssertEqual(row.codec, "subrip")
            XCTAssertTrue(row.isForced)
            XCTAssertEqual(model.subtitleTracks.filter(\.isSelected).count, 1)
            XCTAssertEqual(model.selectedSubtitleId, sidecarID(2))
            XCTAssertEqual(model.resolvedSubtitleTrackIndexForResume(), 3)
            XCTAssertTrue(model.availableSecondarySubtitleTracks.isEmpty, "the engine holds no stream to show second")

            // Picking the selected row again fetches nothing and reloads nothing.
            let engineTracks = model.vividPlaybackController.engine.subtitleTracks.count
            model.selectSubtitle(row)
            XCTAssertEqual(model.selectedSubtitleId, sidecarID(2))
            XCTAssertEqual(model.vividPlaybackController.engine.subtitleTracks.count, engineTracks)
            XCTAssertNil(model.protocolV3ReplanTask)

            model.disableSubtitles()
            XCTAssertNil(model.selectedSubtitleId)
            XCTAssertNil(model.vividPlaybackController.engine.activeSubtitleTrackIndex)
            XCTAssertNil(model.protocolV3ReplanTask)
            XCTAssertEqual(model.resolvedSubtitleTrackIndexForResume(), -1)
        }
    }

    /// Auto reads the same rows, so it picks the file's own track on a
    /// server stream as it does when the file plays directly, without asking
    /// Silo for anything.
    func testAutoPicksTheFilesOwnTrackOnAServerStream() async throws {
        var file: URL?
        defer { if let file { try? FileManager.default.removeItem(at: file) } }
        try await withPlayer { model in
            offerTranscode(model)
            file = try useLocalFile(model, index: 1)
            model.prefsForCurrentItem = .init(
                preferredLanguage: "en", additionalPreferredLanguages: [], mode: .always,
                showForced: true, forcedOnly: false, preferAccessibilityTracks: false,
                disableWhenNoLanguageMatch: true, trackSignature: nil)
            establishLoad(model)
            model.adoptVividInventory()
            XCTAssertEqual(model.selectedSubtitleId, sidecarID(1),
                           "the full English stream, ahead of the English file beside the media and the stored one")
            XCTAssertFalse(model.hasExplicitSubtitleChoice)
            XCTAssertNil(model.protocolV3ReplanTask)

            // Later inventory updates leave the choice alone.
            model.adoptVividInventory()
            XCTAssertEqual(model.selectedSubtitleId, sidecarID(1))
        }
    }

    /// A stream with no file to fetch (PGS, DVD) stays unlisted, so a pick
    /// carried in for it selects nothing rather than another track.
    func testCarriedPickOfABitmapStreamSelectsNothing() async throws {
        try await withPlayer { model in
            offerTranscode(model)
            model.hasExplicitSubtitleChoice = true
            model.pendingSubtitleFfIndex = 4
            establishLoad(model)
            model.adoptVividInventory()
            XCTAssertNil(model.selectedSubtitleId)
            XCTAssertFalse(model.subtitleTracks.contains { $0.trackId == sidecarID(3) || $0.trackId == sidecarID(4) })
        }
    }
}
