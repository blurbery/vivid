import SwiftUI
import UIKit

/// The channel's titles side by side as they sit in the collection. They
/// cross over into their new order, then take their times. Changing an
/// option makes them cross again.
///
/// It takes the width it's given and is as tall as its cards and their
/// times need. A series shows its episodes' pictures.
struct LiveLineUpView: View {
    enum Style {
        case television
        /// iPhone and the closed iPhone Duo.
        case touch
        /// iPad and the open iPhone Duo, where the guide is wide.
        case touchWide
    }

    let draft: LiveDraft
    let options: LiveOptions
    let style: Style
    let flight: LiveLineUpFlight

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        LiveLineUpCanvasHost(
            draft: draft, options: options, metrics: metrics, flight: flight,
            mirrored: layoutDirection == .rightToLeft, reduceMotion: reduceMotion)
    }

    private var metrics: LiveLineUpMetrics {
        switch style {
        case .television:
            return LiveLineUpMetrics(layout: .television, textSize: 24)
        case .touch:
            return LiveLineUpMetrics(layout: .phone, textSize: textSize(13))
        case .touchWide:
            return LiveLineUpMetrics(layout: .wide, textSize: textSize(12))
        }
    }

    private func textSize(_ size: CGFloat) -> CGFloat {
        #if os(tvOS)
        size
        #else
        VividTextStyle(size: size).scaledSize(for: dynamicTypeSize)
        #endif
    }
}

private struct LiveLineUpCanvasHost: UIViewRepresentable {
    let draft: LiveDraft
    let options: LiveOptions
    let metrics: LiveLineUpMetrics
    let flight: LiveLineUpFlight
    let mirrored: Bool
    let reduceMotion: Bool

    /// What the order and times depend on. The channel's name isn't part of
    /// it, so typing one doesn't work the timetable out again.
    fileprivate struct Key: Equatable {
        let draft: String
        let seed: UInt64
        let anchor: Date
        let playsInOrder: Bool
        let unwatchedOnly: Bool
        let tonightsFilm: Bool
    }

    @MainActor
    final class Coordinator {
        fileprivate var key: Key?
        var natural: [LiveLineUpCanvas.Entry] = []
        var planned: [LiveLineUpCanvas.Entry] = []
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> LiveLineUpCanvas {
        LiveLineUpCanvas()
    }

    func updateUIView(_ canvas: LiveLineUpCanvas, context: Context) {
        let coordinator = context.coordinator
        let key = Key(draft: draft.id, seed: draft.seed, anchor: draft.anchor, playsInOrder: options.playsInOrder,
                      unwatchedOnly: options.unwatchedOnly, tonightsFilm: options.tonightsFilm)
        if coordinator.key != key {
            coordinator.key = key
            coordinator.natural = LiveLineUp.natural(draft)
            coordinator.planned = LiveLineUp.planned(draft, options: options)
        }
        flight.attach(canvas)
        canvas.configure(natural: coordinator.natural, planned: coordinator.planned, isSeries: LiveLineUp.isSeries(draft),
                         metrics: metrics, mirrored: mirrored, reduceMotion: reduceMotion)
    }

    static func dismantleUIView(_ canvas: LiveLineUpCanvas, coordinator: Coordinator) {
        canvas.stop()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView canvas: LiveLineUpCanvas, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        return CGSize(width: width, height: canvas.height(for: width))
    }
}

/// Which cards a line-up shows, and what's written under them.
@MainActor
enum LiveLineUp {
    static func isSeries(_ draft: LiveDraft) -> Bool { draft.candidate.source.kind == .series }

    /// The first few titles as they sit in the collection, or a series'
    /// first episodes.
    static func natural(_ draft: LiveDraft) -> [LiveLineUpCanvas.Entry] {
        let series = isSeries(draft)
        let limit = LiveLineUpMetrics.limit(isSeries: series)
        if series {
            return draft.episodes.prefix(limit).map { episode in
                LiveLineUpCanvas.Entry(tag: episode.id, artwork: episode.stillURL ?? draft.titles.first?.backdropURL,
                                       isCovered: LiveSpoilers.coversPicture(of: episode))
            }
        }
        return draft.titles.prefix(limit).map { LiveLineUpCanvas.Entry(tag: $0.id, artwork: $0.posterURL) }
    }

    /// The same number of cards in the order they'll play from now, each
    /// title once, with its time.
    static func planned(_ draft: LiveDraft, options: LiveOptions, now: Date = .now) -> [LiveLineUpCanvas.Entry] {
        let series = isSeries(draft)
        let limit = min(LiveLineUpMetrics.limit(isSeries: series), series ? draft.episodes.count : draft.titles.count)
        var seen = Set<String>()
        var entries: [LiveLineUpCanvas.Entry] = []
        for programme in LiveStore.shared.preview(draft, options: options) {
            guard entries.count < limit else { break }
            let tag = series ? (programme.episode?.id ?? programme.title.id) : programme.title.id
            guard series || seen.insert(tag).inserted else { continue }
            let isFirst = entries.isEmpty
            var entry = LiveLineUpCanvas.Entry(tag: tag, programmeID: programme.id)
            if series, let episode = programme.episode {
                entry.artwork = episode.stillURL ?? programme.title.backdropURL
                entry.isCovered = LiveSpoilers.coversPicture(of: episode)
            } else {
                entry.artwork = programme.title.posterURL
            }
            entry.time = isFirst
                ? String(localized: "On now", comment: "Live: under the title a channel is playing at this moment")
                : programme.start.formatted(date: .omitted, time: .shortened)
            entry.note = note(for: programme, isSeries: series, now: now)
            let name = series ? LiveSpoilers.title(of: programme) : programme.title.title
            entry.spoken = [name, entry.time, entry.note].filter { !$0.isEmpty }.joined(separator: ", ")
            entries.append(entry)
        }
        return entries
    }

    /// The small line under a time: Tonight's Film, a series' episode, or
    /// the day when it isn't today.
    private static func note(for programme: LiveProgramme, isSeries: Bool, now: Date) -> String {
        if programme.isTonightsFilm {
            return String(localized: "Tonight’s Film", comment: "Live: marks the first film a channel starts after 8:30 pm")
        }
        if isSeries, let episode = programme.episode {
            return String(localized: "S\(String(episode.season)):E\(String(episode.number))",
                          comment: "Season and episode number, for example S1:E3")
        }
        if Calendar.current.isDate(programme.start, inSameDayAs: now) { return "" }
        return programme.start.formatted(.dateTime.weekday(.wide))
    }
}

/// Carries the line-up's cards onto the guide when a channel is added. Each
/// title falls into its own place on the channel's line.
@MainActor
@Observable
final class LiveLineUpFlight {
    /// Set by the guide. Where a programme's title sits, in the window's
    /// coordinates, or nil when it's off screen.
    @ObservationIgnored var target: ((LiveProgramme.ID) -> CGRect?)?
    @ObservationIgnored private weak var canvas: LiveLineUpCanvas?

    private static let duration: TimeInterval = 0.76
    private static let curve = CAMediaTimingFunction(controlPoints: 0.22, 0.8, 0.24, 1)

    func attach(_ canvas: LiveLineUpCanvas) { self.canvas = canvas }

    /// Lifts the cards off the line-up, runs `landing` (which adds the
    /// channel and closes the set-up), waits for the new row and flies each
    /// card to its place. Returns once they've landed. With Reduce Motion it
    /// only runs `landing`.
    func drop(landing: () -> Void) async {
        guard let canvas, let window = canvas.window, !canvas.reduceMotion else {
            landing()
            return
        }
        let metrics = canvas.metrics
        let lifted = canvas.liftOff()
        // The copies go on the window, above the set-up as it closes.
        let layer = UIView(frame: window.bounds)
        layer.isUserInteractionEnabled = false
        layer.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        window.addSubview(layer)
        let copies = lifted.map { card -> UIImageView in
            let copy = UIImageView(image: card.image)
            copy.backgroundColor = UIColor(red: 21 / 255, green: 21 / 255, blue: 23 / 255, alpha: 1)
            copy.contentMode = .scaleAspectFill
            copy.clipsToBounds = true
            copy.layer.cornerRadius = 12
            copy.layer.cornerCurve = .continuous
            copy.layer.anchorPoint = .zero
            copy.layer.bounds = CGRect(origin: .zero, size: card.frame.size)
            copy.layer.position = card.frame.origin
            layer.addSubview(copy)
            return copy
        }
        landing()
        // The row is drawn on the guide's next pass or two. What's on now is
        // always in view once it is, so wait for that, but not for long.
        if let target, let first = lifted.first?.programmeID {
            var passes = 0
            while target(first) == nil, passes < 12 {
                try? await Task.sleep(for: .milliseconds(16))
                passes += 1
            }
        }
        let mirrored = window.effectiveUserInterfaceLayoutDirection == .rightToLeft
        for (index, card) in lifted.enumerated() {
            let copy = copies[index].layer
            let place = card.programmeID.flatMap { target?($0) }
            let end: CGPoint
            let scale: CGFloat
            if let place, card.frame.height > 0 {
                end = place.origin
                scale = place.height / card.frame.height
            } else {
                let miss = metrics.miss
                end = CGPoint(x: card.frame.minX + (mirrored ? -miss.x : miss.x), y: card.frame.minY + miss.y)
                scale = miss.scale
            }
            let move = CAKeyframeAnimation(keyPath: "position")
            move.values = [card.frame.origin, end, end]
            let shrink = CAKeyframeAnimation(keyPath: "transform.scale")
            shrink.values = [1, scale, scale]
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [1, place == nil ? 0 : 1, 0]
            for animation in [move, shrink, fade] { animation.keyTimes = [0, 0.8, 1] }
            let group = CAAnimationGroup()
            group.animations = [move, shrink, fade]
            group.duration = Self.duration
            group.beginTime = copy.convertTime(CACurrentMediaTime(), from: nil) + Double(index) * metrics.dropStagger
            group.fillMode = .both
            group.isRemovedOnCompletion = false
            group.timingFunction = Self.curve
            // If the animation is dropped, in the background say, nothing is
            // left showing.
            copy.opacity = 0
            copy.add(group, forKey: "drop")
        }
        let total = Self.duration + Double(max(0, lifted.count - 1)) * metrics.dropStagger
        try? await Task.sleep(for: .seconds(total))
        layer.removeFromSuperview()
        if canvas.window != nil { canvas.land() }
    }
}
