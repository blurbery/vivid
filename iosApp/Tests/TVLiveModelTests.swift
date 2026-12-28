#if os(tvOS)
import SwiftUI
import XCTest
@testable import VividTV

/// The Apple TV page's state over a real guide: a box that nobody moves, and
/// what happens when something loads or saves late.
@MainActor
final class TVLiveModelTests: XCTestCase {
    private var standIn: LivePageStandIn!
    private var time = Date.now

    override func setUp() async throws { standIn = LivePageStandIn() }

    override func tearDown() async throws { standIn.cleanUp() }

    private func model() -> TVLiveModel {
        let model = TVLiveModel(isRightToLeft: false, store: standIn.store, catalogue: standIn.catalogue)
        time = .now
        model.clockNow = { [unowned self] in self.time }
        model.canvas.frame = CGRect(origin: .zero, size: TVLiveModel.canvasFrame.size)
        addTeardownBlock { @MainActor in model.disappeared() }
        return model
    }

    /// The page as it is after `appeared`, without its own timer's ticks.
    private func open(_ model: TVLiveModel) {
        model.appeared()
        model.canvas.layoutIfNeeded()
        model.guideFocusChanged(true)
    }

    private func wait(_ what: String, until condition: () -> Bool) async throws {
        for _ in 0..<600 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Still waiting: \(what)")
    }

    // MARK: The box

    func testABoxLeftOnALaterTitleStaysInSightWithoutJumping() async throws {
        try await standIn.add(["c1", "c2"])
        let model = model()
        open(model)
        let metrics = model.canvas.metrics
        // A title an hour or more away.
        var focused: LiveProgramme?
        for _ in 0..<20 {
            model.move(TVLiveGuideNavigation.Direction.right)
            if case .programme(let programme) = model.subject, programme.start.timeIntervalSince(time) > 3600 {
                focused = programme
                break
            }
        }
        let programme = try XCTUnwrap(focused)
        let focus = LiveGuideCanvas.Focus.programme(programme.id)
        XCTAssertEqual(model.focus, focus)
        var last = try XCTUnwrap(model.canvas.frame(of: focus)).minX
        // Every second until it starts.
        while time.addingTimeInterval(1) < programme.start {
            time.addTimeInterval(1)
            model.timePassed()
            let frame = try XCTUnwrap(model.canvas.frame(of: focus), "The box lost its title")
            XCTAssertGreaterThanOrEqual(frame.minX, metrics.pinnedWidth - metrics.inset, "Under the names")
            // It drifts with the evening, then stays put. It never jumps.
            XCTAssertLessThanOrEqual(abs(frame.minX - last), 1.01)
            last = frame.minX
        }
        time = programme.start.addingTimeInterval(1)
        model.timePassed()
        XCTAssertEqual(model.focus, .channel(programme.channelID))
        XCTAssertEqual(model.canvas.offset.x, 0)
    }

    func testComingBackLaterFindsTheBoxInSight() async throws {
        try await standIn.add(["c1"])
        let model = model()
        open(model)
        for _ in 0..<3 { model.move(TVLiveGuideNavigation.Direction.right) }
        guard case .programme(let programme) = model.subject else { return XCTFail("No later title") }
        // Away until a minute before it starts, which is one minute's tick.
        time = programme.start.addingTimeInterval(-60)
        model.becameActive()
        let frame = try XCTUnwrap(model.canvas.frame(of: .programme(programme.id)))
        XCTAssertGreaterThanOrEqual(frame.minX, 0)
        XCTAssertGreaterThan(frame.maxX, model.canvas.metrics.pinnedWidth)
        XCTAssertGreaterThanOrEqual(frame.minX, model.canvas.metrics.pinnedWidth - model.canvas.metrics.inset)
    }

    // MARK: What loads late

    func testASearchForgetsThePickThatWasLoading() async throws {
        let model = model()
        open(model)
        model.openPicker()
        for change in [{ model.search("dune") }, { model.choose(kind: .studio) }] {
            standIn.hold()
            model.pick(LivePageStandIn.candidate("slow"))
            XCTAssertEqual(model.loadingCandidateID, "collection.regular.slow")
            change()
            // Another tile can be pressed at once.
            XCTAssertNil(model.loadingCandidateID)
            standIn.release()
            try await Task.sleep(for: .milliseconds(200))
            XCTAssertEqual(model.zone, .picker)
            XCTAssertNil(model.setup)
        }
        model.pick(LivePageStandIn.candidate("wanted"))
        try await wait("the set-up") { model.zone == .setup }
        XCTAssertEqual(model.setup?.draft.candidate.name, "wanted")
    }

    // MARK: A save that's turned down

    func testAChannelThatCannotBeAddedKeepsItsSetUp() async throws {
        try await standIn.add((1...9).map { "c\($0)" })
        let model = model()
        open(model)
        model.openPicker()
        model.pick(LivePageStandIn.candidate("mine"))
        try await wait("the set-up") { model.zone == .setup }
        model.set { $0.name = "My Channel" }
        // Another device's tenth channel arrives.
        try await standIn.add(["theirs"])
        model.commitSetup()
        XCTAssertEqual(model.refusal, .full)
        XCTAssertEqual(model.zone, .setup)
        XCTAssertFalse(model.isLanding)
        XCTAssertEqual(model.setup?.options.name, "My Channel")
        // Once there's room again the same set-up saves.
        standIn.store.remove("collection.regular.theirs")
        model.commitSetup()
        try await wait("the landing") { !model.isLanding }
        XCTAssertNil(model.refusal)
        XCTAssertEqual(model.zone, .guide)
        XCTAssertEqual(standIn.store.channel("collection.regular.mine")?.name, "My Channel")
    }

    // MARK: VoiceOver's list

    /// The list reads this count, so it's drawn again the second a title
    /// ends.
    func testATitleEndingIsNoticedBetweenMinutes() async throws {
        let added = try await standIn.add(["c1"])
        let channel = try XCTUnwrap(added.first)
        let model = model()
        open(model)
        let current = try XCTUnwrap(standIn.store.programme(channel.id, at: time))
        time = current.end.addingTimeInterval(-1)
        model.timePassed()
        let minute = model.minute
        let before = model.handovers
        // The next second, unless that's a new minute as well.
        time = current.end.addingTimeInterval(0.2)
        model.timePassed()
        XCTAssertEqual(model.handovers, before + 1)
        XCTAssertLessThanOrEqual(model.minute, minute + 1)
    }
}
#endif
