import Foundation

/// The viewer's own Resume, or Play on a part-watched title, starts a few
/// seconds before the saved place, so it doesn't open mid-sentence.
///
/// Only `loadAndPlay` and a title picked from the queue ask for it, and
/// `beginFreshLoad` doesn't unless told. Next Up, even with Play Now, starts
/// what it prepared, and everything else that carries a position (Prism,
/// AirPlay, another device, Live, quality and audio changes, renewals)
/// starts exactly where it says.
struct ResumeStepBack: Equatable, Sendable {
    static let seconds: Double = 7
    /// A place earlier than this is close enough to the start as it is.
    static let minimumPlace: Double = 60
    /// How far before `start` the first picture's keyframe can be.
    private static let preRoll: Double = 15

    /// The saved place.
    let place: Double
    /// Where playback starts.
    let start: Double

    /// Nil when the place is too near the start, or right after an intro or
    /// recap: it never goes back into one the viewer had already passed.
    init?(place: Double, in version: FileVersion) {
        guard place.isFinite, place >= Self.minimumPlace else { return nil }
        let earliest = place - Self.seconds
        let passed = [version.intro, version.recap].compactMap { $0?.end }.filter { $0 > earliest && $0 <= place }
        let start = passed.max() ?? earliest
        guard start < place else { return nil }
        self.place = place
        self.start = start
    }

    /// Whether `position` is behind the saved place only because of the early
    /// start. One from further back was somebody's choice.
    func isCatchingUp(at position: Double) -> Bool {
        position < place && position >= start - Self.preRoll
    }
}

extension PlayerViewModel {
    /// Whether the title the viewer asked for may start early. A shuffle and
    /// a Prism group keep the exact place, as do a title a phone started here
    /// and one that opens with an AirPlay receiver already chosen.
    var viewerResumeStepsBack: Bool {
        #if os(iOS)
        let isHandedPlace = Self.airPlayRouteID() != nil
        #else
        let isHandedPlace = PlayOnReceiver.shared.isStarting
        #endif
        guard !isHandedPlace, shuffleQueue == nil, programme == nil else { return false }
        return PrismCenter.shared.coordinator == nil && PrismCenter.shared.phase == .idle
    }

    /// `position` as a server, a download or another device should save it.
    /// Until playback is back at the saved place that's the saved place, so
    /// opening a title and closing it again never walks its place back.
    func placeToSave(at position: Double) -> Double {
        guard let resumeStepBack, resumeStepBack.isCatchingUp(at: position) else { return position }
        return resumeStepBack.place
    }

    /// The public intro and recap times arrive after the start, so it can
    /// turn out to have gone back into one that was already passed. Playback
    /// then moves on to its end, once, as an automatic skip would. Not while
    /// the title is on its way to another device, which a seek calls off, nor
    /// where the seek would need a new stream.
    func leaveIntroAlreadyPassed(at time: Double) {
        guard let early = resumeStepBack, early.isCatchingUp(at: time),
              isPlaying, !isLoading, !isScrubbing, !isHoldSeeking, seekTargetTime == nil,
              !suppressHandoffProgress, !DeviceHandoff.shared.isSending,
              !vividPlaybackController.isAirPlayHandOffEngaged,
              let range = openingSkipRanges.first(where: { $0.start <= time && time < $0.end }),
              // A start right at its end can open on a picture inside it.
              range.end >= early.start, range.end <= early.place,
              let timeline = vividPlaybackController.activeSpec?.timeline,
              case .local = timeline.seekDisposition(forSourceTime: range.end),
              let key = currentIntroSkipKey(for: range), autoSkippedIntroKey != key else { return }
        autoSkippedIntroKey = key
        cancelPendingIntroAutoSkip()
        withoutNotingViewer { seekTo(seconds: range.end, revealingControls: false) }
    }
}
