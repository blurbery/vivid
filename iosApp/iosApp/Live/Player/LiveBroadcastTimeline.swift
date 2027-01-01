#if os(iOS)
import SwiftUI

/// The programme a channel's line is drawn for, and what a finger on it asks
/// for. Plain values, so the rules can be checked by themselves.
struct LiveBroadcastLine: Equatable {
    /// This close to now, letting go means live.
    static let nearLive: TimeInterval = 10
    /// How far before the programme a finger can go, as a share of it. That's
    /// into the one before.
    static let before: Double = 0.35

    let start: Date
    let end: Date

    init?(_ programme: LiveProgramme?) {
        guard let programme, programme.seconds > 0 else { return nil }
        start = programme.start
        end = programme.end
    }

    /// How far along the line a moment is.
    func share(_ date: Date) -> Double {
        min(1, max(0, date.timeIntervalSince(start) / end.timeIntervalSince(start)))
    }

    /// The moment under a finger this far along. What hasn't been broadcast
    /// can't be chosen, nor what the service no longer has.
    func moment(at share: Double, now: Date, oldest: Date?) -> Date {
        let date = start + max(share, -Self.before) * end.timeIntervalSince(start)
        return min(max(date, oldest ?? date), now)
    }

    enum Ask: Equatable {
        case nothing
        case live
        case jump(Date)
    }

    /// What letting go at a moment asks the player for.
    static func ask(for date: Date, standing: LiveStanding) -> Ask {
        guard standing.now.timeIntervalSince(date) < nearLive else { return .jump(date) }
        return standing.isLive ? .nothing : .live
    }
}

/// The line under the bottom row of a channel whose past can be played: the
/// programme from its start to its end, the part that has been broadcast
/// brighter, and filled as far as the viewer is. The whole bar is the handle,
/// as it is for a film.
struct LiveBroadcastTimeline: View {
    let player: LiveBroadcastPlayer
    let isDeck: Bool
    @Binding var isDragging: Bool
    /// A finger is down on it, which keeps the controls up.
    let onHold: (Bool) -> Void

    /// The programme as it was when the finger came down. It can end, and
    /// another begin, before the finger lifts.
    @State private var drag: (line: LiveBroadcastLine, moment: Date)?
    @State private var isHeld = false
    @GestureState private var isTouched = false
    @Environment(\.layoutDirection) private var direction
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let standing = player.standing, let line = drag?.line ?? LiveBroadcastLine(player.programme) {
            HStack(spacing: 12) {
                time(line.start)
                bar(line, standing)
                    .frame(height: MobileTimelineTouch.barHeight)
                time(line.end)
            }
        }
    }

    private func time(_ date: Date) -> some View {
        Text(verbatim: LiveGuideText.time(date))
            .vividFont(size: 11, weight: .medium)
            .monospacedDigit()
            .foregroundStyle(.white.opacity(0.75))
            .lineLimit(1)
            .fixedSize()
            .opacity(drag == nil ? 1 : 0.6)
            .accessibilityHidden(true)
    }

    private func bar(_ line: LiveBroadcastLine, _ standing: LiveStanding) -> some View {
        let touch = MobileTimelineTouch(isDeck: isDeck)
        let isMirrored = direction == .rightToLeft
        return GeometryReader { proxy in
            let width = max(1, proxy.size.width)
            let height: CGFloat = drag == nil ? 6 : 12
            let place = line.share(drag?.moment ?? standing.moment)
            ZStack(alignment: isMirrored ? .trailing : .leading) {
                Capsule().fill(.white.opacity(0.17)).frame(height: height)
                Capsule().fill(.white.opacity(0.3)).frame(width: max(height, width * line.share(standing.now)), height: height)
                Capsule().fill(.white).frame(width: max(height, width * place), height: height)
            }
            .frame(width: width, height: MobileTimelineTouch.barHeight)
            .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: drag == nil)
            .overlay(alignment: .topLeading) {
                if let drag { bubble(drag.moment, line: line, at: isMirrored ? width * (1 - place) : width * place, width: width) }
            }
            .padding(.top, touch.above)
            .padding(.bottom, touch.below)
            .contentShape(Rectangle())
            .gesture(dragging(line, touch: touch, width: width, isMirrored: isMirrored))
            .padding(.top, -touch.above)
            .padding(.bottom, -touch.below)
        }
        // Its sides are the screen's own, whichever way the language reads.
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityElement()
        .accessibilityLabel(Text("Playback Position"))
        .accessibilityValue(Text(verbatim: spoken(standing)))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: player.skip(by: 30)
            case .decrement: player.skip(by: -30)
            @unknown default: break
            }
        }
        // An interrupted drag (a system gesture, an alert, the iPhone Duo
        // folding) is never told that it ended, and goes nowhere.
        .onChange(of: isTouched) { _, touched in if !touched { letGo() } }
        .onDisappear { letGo() }
    }

    private func dragging(_ line: LiveBroadcastLine, touch: MobileTimelineTouch, width: CGFloat, isMirrored: Bool) -> some Gesture {
        func follow(_ value: DragGesture.Value) {
            guard drag != nil || touch.startsScrub(value), let standing = player.standing else { return }
            let held = drag?.line ?? line, share = value.location.x / width
            drag = (held, held.moment(at: isMirrored ? 1 - share : share, now: standing.now, oldest: standing.oldest))
            isDragging = true
        }
        return DragGesture(minimumDistance: 0)
            .updating($isTouched) { _, touched, _ in touched = true }
            .onChanged { value in
                if !isHeld {
                    isHeld = true
                    onHold(true)
                }
                follow(value)
            }
            .onEnded { value in
                // A quick flick can be long enough only here.
                follow(value)
                let moment = drag?.moment
                letGo()
                guard let moment, let standing = player.standing else { return }
                switch LiveBroadcastLine.ask(for: moment, standing: standing) {
                case .nothing: break
                case .live: player.backToLive()
                case .jump(let date): player.jump(to: date)
                }
            }
    }

    private func letGo() {
        drag = nil
        if isDragging { isDragging = false }
        guard isHeld else { return }
        isHeld = false
        onHold(false)
    }

    /// The time on the clock over the finger, with the programme's name once
    /// that's the one before.
    private func bubble(_ date: Date, line: LiveBroadcastLine, at x: CGFloat, width: CGFloat) -> some View {
        let other = date < line.start ? player.channel.flatMap { LivePlaylistStore.shared.guide.programme($0.id, at: date) } : nil
        let title = other.flatMap { $0.isFiller ? nil : $0.title.title }
        let inset: CGFloat = title == nil ? 40 : 110
        return VStack(spacing: 2) {
            Text(verbatim: LiveGuideText.time(date))
                .vividFont(size: 19, weight: .bold)
                .monospacedDigit()
                .foregroundStyle(.white)
            if let title {
                Text(verbatim: title)
                    .vividFont(size: 11, weight: .semibold)
                    .foregroundStyle(.white.opacity(0.65))
                    .frame(maxWidth: 190)
            }
        }
        .lineLimit(1)
        .fixedSize(horizontal: title == nil, vertical: true)
        .padding(.horizontal, 13)
        .padding(.vertical, 8)
        .vividPlayerGlass(in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .position(x: min(max(x, inset), max(width - inset, inset)), y: title == nil ? -34 : -42)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// "8:24 PM, 6 minutes behind live", or "Yesterday, 8:24 PM" in a
    /// programme that's over.
    private func spoken(_ standing: LiveStanding) -> String {
        if let on = player.programme, on.end <= standing.now {
            return [LiveTouchPastText.day(standing.moment, now: standing.now), LiveGuideText.time(standing.moment)].compactMap { $0 }.joined(separator: ", ")
        }
        let place = standing.isBehind ? LiveBehindText.words(player, isSpoken: true) : String(localized: "Live")
        return [LiveGuideText.time(standing.moment), place].compactMap { $0 }.joined(separator: ", ")
    }
}

/// Back to Live over a picture, in words, on the preview and at full screen.
struct LiveTouchBackToLive: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text("Back to Live", comment: "Live: rejoins a channel at the point its timetable has reached")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, 18)
        }
        .buttonStyle(MobilePlayerGlassButtonStyle())
    }
}
#endif
