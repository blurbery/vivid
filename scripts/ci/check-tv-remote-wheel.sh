#!/bin/bash
# Checks the Siri Remote timeline maths the Apple TV scrubber uses: the swipe
# deadzone and distance, the Left and Right steps, counting each click once and
# the hold-to-seek rate ladder. The script keeps its old name, but circular "wheel" seeking was
# removed so it wouldn't compete with horizontal swipes (see
# docs/playback/README.md); swipes are what it tests now.
set -euo pipefail
cd "$(dirname "$0")/../.."
source_file=iosApp/iosApp/Screens/Player/tvOS/TVPlayerScrubber.swift
wheel_tmp=$(mktemp -d /private/tmp/vivid-wheel-check.XXXXXX)
trap 'rm -rf "$wheel_tmp"' EXIT
block=$(sed -n '/^\/\/ BEGIN TVTimelineScrubMath$/,/^\/\/ END TVTimelineScrubMath$/p' "$source_file")
if [ -z "$block" ]; then
    echo "error: no TVTimelineScrubMath block in $source_file" >&2
    exit 1
fi
{
    echo 'import Foundation'
    printf '%s\n' "$block"
    cat <<'SWIFT'
func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 0.000_001 }

// Replays one drag the way TVPlayerScrubber does: deltas build up until they
// cross the deadzone, then move the preview from wherever it is.
func drag(_ deltas: [CGFloat], from start: Double, duration: Double) -> Double {
    var tracker = TVTimelinePanTracker()
    var time = start
    for delta in deltas {
        guard let translation = tracker.translation(for: delta) else { continue }
        let seconds = TVTimelineScrubMath.panSeconds(forTranslation: translation, duration: duration)
        time = TVTimelineScrubMath.clampedTime(time + seconds, duration: duration)
    }
    return time
}

// Swipes
precondition(drag([3, -2, 4, 2], from: 600, duration: 3600) == 600, "Click jitter inside the deadzone must not move the preview")
precondition(drag([-5, -6.9], from: 600, duration: 3600) == 600, "Jitter just inside the deadzone must not move the preview")
precondition(near(drag([6, 6], from: 600, duration: 3600), 600 + 12.0 / 12000 * 3600), "Crossing the deadzone applies the whole build-up")
precondition(near(drag([-12], from: 600, duration: 3600), 600 - 12.0 / 12000 * 3600), "Leftward drags cross the deadzone too")
precondition(near(drag([12, 1, 1], from: 600, duration: 3600), 600 + 14.0 / 12000 * 3600), "Once engaged, every delta moves the preview")
precondition(near(drag([12, -0.5], from: 600, duration: 3600), 600 + 11.5 / 12000 * 3600), "Once engaged, small deltas are not filtered")
precondition(near(drag(Array(repeating: 100, count: 120), from: 0, duration: 3600), 3600), "12,000 points of drag covers the whole timeline")
precondition(near(drag(Array(repeating: 100, count: 10), from: 0, duration: 7200), 600), "A 1,000 point swipe covers 1/12 of the timeline")
precondition(drag([5000, 5000, 5000], from: 3500, duration: 3600) == 3600, "A drag stops at the end")
precondition(drag([-5000, -5000], from: 100, duration: 3600) == 0, "A drag stops at the start")
var tracker = TVTimelinePanTracker()
precondition(tracker.translation(for: 20) == 20 && tracker.isEngaged, "A large first delta applies at once")
tracker = TVTimelinePanTracker()
precondition(!tracker.isEngaged && tracker.translation(for: 11) == nil, "A new drag starts inside the deadzone")
tracker = TVTimelinePanTracker()
precondition(tracker.translation(for: 15, vertical: -200) == nil && tracker.translation(for: 15, vertical: -200) == nil, "A swipe up that drifts sideways never moves the preview")
tracker = TVTimelinePanTracker()
precondition(tracker.translation(for: 15, vertical: -15) == nil, "An even diagonal waits to turn sideways")
precondition(tracker.translation(for: 25, vertical: -5) == 40, "A drag that turns sideways applies the whole build-up")
precondition(tracker.translation(for: 1, vertical: -300) == 1, "Once engaged, vertical movement is ignored")
tracker = TVTimelinePanTracker()
precondition(tracker.translation(for: 6, vertical: 40) == nil && tracker.translation(for: 12) == 18, "Once a click has moved the preview, earlier vertical movement stops counting")

// Steps
precondition(TVTimelineScrubMath.backwardStep == 10 && TVTimelineScrubMath.forwardStep == 30, "Left steps back 10 seconds and Right forward 30")
precondition(TVTimelineScrubMath.clampedTime(5 - 10, duration: 3600) == 0, "Steps stop at the start")
precondition(TVTimelineScrubMath.clampedTime(3590 + 30, duration: 3600) == 3600, "Steps stop at the end")
precondition(TVTimelineScrubMath.fraction(of: 900, duration: 3600) == 0.25, "Fractions follow the duration")
precondition(TVTimelineScrubMath.fraction(of: 900, duration: 0) == 0, "No duration shows no progress")
precondition(TVTimelineScrubMath.fraction(of: 4000, duration: 3600) == 1, "Progress stops at the end")
precondition(TVTimelineScrubMath.fraction(of: -5, duration: 3600) == 0, "Progress stops at the start")

// Clicks: what the remote does and what the timeline hears, in order, and how
// far the preview moves in all. `down` can be heard later than it happened.
enum Remote {
    case down(Int, Double), up(Int, Double), cancel(Int), hold
    case tap(Int, Double), move(Int, Double)
}
func clicks(_ events: [Remote]) -> Double {
    var filter = TVArrowClickFilter()
    var moved = 0.0
    func hear(_ report: TVArrowClickFilter.Report, _ sign: Int, _ time: Double) {
        guard filter.counts(report, sign: sign, at: 100 + time) else { return }
        moved += sign < 0 ? -TVTimelineScrubMath.backwardStep : TVTimelineScrubMath.forwardStep
    }
    for event in events {
        switch event {
        case .down(let sign, let time):
            if filter.pressBegan(sign: sign, at: 100 + time) {
                moved += sign < 0 ? -TVTimelineScrubMath.backwardStep : TVTimelineScrubMath.forwardStep
            }
        case .up(let sign, let time): filter.pressEnded(sign: sign, at: 100 + time)
        case .cancel(let sign): filter.pressCancelled(sign: sign)
        case .hold: filter = TVArrowClickFilter()
        case .tap(let sign, let time): hear(.tap, sign, time)
        case .move(let sign, let time): hear(.move, sign, time)
        }
    }
    return moved
}
// One press, 0.1 s long, by how it is heard.
func both(_ s: Int, _ t: Double) -> [Remote] { [.down(s, t), .move(s, t), .up(s, t + 0.1), .tap(s, t + 0.1)] }
func tapOnly(_ s: Int, _ t: Double) -> [Remote] { [.down(s, t), .up(s, t + 0.1), .tap(s, t + 0.1)] }
func moveOnly(_ s: Int, _ t: Double) -> [Remote] { [.down(s, t), .move(s, t), .up(s, t + 0.1)] }
func moveLast(_ s: Int, _ t: Double) -> [Remote] { tapOnly(s, t) + [.move(s, t + 0.11)] }

for click in [both, tapOnly, moveOnly, moveLast] {
    precondition(clicks(click(1, 0)) == 30, "One Right click moves 30 seconds, not 60")
    precondition(clicks(click(-1, 0)) == -10, "One Left click moves 10 seconds, not 20")
}
// Every order of delivery, for three quick clicks each way.
let ways = [both, tapOnly, moveOnly, moveLast]
for a in ways { for b in ways { for c in ways {
    precondition(clicks(a(1, 0) + b(1, 0.15) + c(1, 0.3)) == 90, "Three quick clicks count three times, however each is heard")
    precondition(clicks(a(1, 0) + b(-1, 0.15) + c(1, 0.3)) == 50, "Right, Left, Right counts three times, however each is heard")
} } }
precondition(clicks(moveOnly(1, 0) + tapOnly(1, 0.25)) == 60, "Two clicks 250 ms apart through different handlers both count")
// Delayed reports.
precondition(clicks([.down(1, 0), .move(1, 0), .up(1, 0.5), .tap(1, 0.5)]) == 30, "Reports 500 ms apart are still one click")
precondition(clicks(tapOnly(1, 0) + [.move(1, 0.6)]) == 30, "A move 500 ms after release doesn't count again")
precondition(clicks([.move(1, 0.001), .down(1, 0), .up(1, 0.1), .tap(1, 0.1)]) == 30, "A move heard just before its own press is still one click")
// A press whose move is heard before its button, after a click heard as a tap.
for ending in [[Remote.up(1, 0.3)], [.up(1, 0.3), .tap(1, 0.3)], [.move(1, 0.22), .up(1, 0.3), .tap(1, 0.3)]] {
    precondition(clicks(tapOnly(1, 0) + [.move(1, 0.201), .down(1, 0.2)] + ending) == 60, "A move heard before its button still counts after a tap")
}
precondition(clicks(tapOnly(1, 0) + [.move(1, 0.15), .down(1, 0.2), .up(1, 0.3), .tap(1, 0.3)]) == 60, "A late move from before the button went down isn't reclaimed")
precondition(clicks(tapOnly(1, 0) + [.down(1, 0.2), .move(1, 0.21), .up(1, 0.3), .tap(1, 0.3)]) == 60, "A late move during the next click doesn't swallow it")
precondition(clicks(tapOnly(1, 0) + [.down(1, 0.2), .move(1, 0.21), .move(1, 0.22), .up(1, 0.3), .tap(1, 0.3)]) == 60, "Nor does it add to it")
precondition(clicks(tapOnly(1, 0) + tapOnly(1, 0.15) + [.move(1, 0.4), .move(1, 0.41)]) == 60, "Two late moves for two clicks add nothing")
precondition(clicks(tapOnly(1, 0) + [.down(1, 0.2), .up(1, 0.3), .move(1, 0.35)]) == 60, "A click heard only by a late move still counts")
precondition(clicks(tapOnly(1, 0) + [.down(-1, 0.2), .move(1, 0.21), .up(-1, 0.3), .tap(-1, 0.3)]) == 20, "A late Right move during a Left click counts for neither")
for ending in [[Remote.up(1, 0.3), .tap(1, 0.3)], [.move(1, 0.22), .up(1, 0.3)], [.move(1, 0.22), .up(1, 0.3), .tap(1, 0.3)]] {
    precondition(clicks([.down(1, 0), .up(1, 0.1), .down(1, 0.15), .move(1, 0.2)] + ending) == 60, "A click whose only report comes during the next one still counts")
}
// No press behind the move, as from a swipe.
precondition(clicks((0..<6).map { .move(1, Double($0) * 0.08) }) == 180, "Moves with no press all count")
precondition(clicks([.move(1, 0)] + tapOnly(1, 0.05)) == 60, "A click after a move that came before its press counts too")
precondition(clicks(tapOnly(1, 0) + [.move(1, 0.8)]) == 60, "A move long after a click is its own")
precondition(clicks(both(1, 0) + [.move(1, 0.2)]) == 60, "A click that has had its move doesn't claim another")
// Holds, cancelled presses and lost releases.
precondition(clicks([.down(1, 0), .move(1, 0), .hold, .up(1, 1)] + tapOnly(1, 1.1)) == 60, "A hold keeps its first step, and the next click counts")
precondition(clicks([.down(1, 0), .hold, .up(1, 1), .move(1, 1.1)]) == 30, "A hold leaves nothing to swallow a later move")
precondition(clicks([.down(1, 0), .move(1, 0), .cancel(1)] + tapOnly(1, 0.1)) == 60, "A cancelled press leaves the next click alone")
precondition(clicks([.down(1, 0), .move(1, 0)] + tapOnly(1, 0.3)) == 60, "A press whose release was lost leaves the next click alone")

// Hold to seek
precondition(TVTimelineScrubMath.autoSeekBaseStep == 2, "Each 100 ms tick seeks 2 seconds times the rate")
precondition(TVTimelineScrubMath.autoSeekRate(from: 1, delta: 1) == 2, "Right speeds up a forward seek")
precondition(TVTimelineScrubMath.autoSeekRate(from: 1, delta: -1) == -1, "Left from 1x reverses without stopping at 0")
precondition(TVTimelineScrubMath.autoSeekRate(from: -1, delta: 1) == 1, "Right from -1x reverses without stopping at 0")
precondition(TVTimelineScrubMath.autoSeekRate(from: 32, delta: 1) == 32, "The ladder stops at 32x")
precondition(TVTimelineScrubMath.autoSeekRate(from: -32, delta: -1) == -32, "The ladder stops at -32x")
precondition(TVTimelineScrubMath.autoSeekRate(from: 0, delta: 1) == nil, "A rate off the ladder doesn't change")
precondition(TVTimelineScrubMath.autoSeekRate(from: 3, delta: 1) == nil, "A rate off the ladder doesn't change")

// The same inputs through the maths TVPlayerScrubber used before it moved
// into TVTimelineScrubMath must give the same answers.
func previousDrag(_ deltas: [CGFloat], from start: Double, duration: Double) -> Double {
    var engaged = false
    var accumulated: CGFloat = 0
    var time = start
    for deltaX in deltas {
        var translation = deltaX
        if !engaged {
            accumulated += deltaX
            guard abs(accumulated) >= 12 else { continue }
            engaged = true
            translation = accumulated
        }
        let deltaSeconds = Double(translation / 12000) * duration
        time = min(max(time + deltaSeconds, 0), duration)
    }
    return time
}
func previousRate(_ rate: Int, _ delta: Int) -> Int? {
    let rates = [-32, -16, -8, -4, -2, -1, 1, 2, 4, 8, 16, 32]
    guard let index = rates.firstIndex(of: rate) else { return nil }
    return rates[max(0, min(rates.count - 1, index + delta))]
}
var seed: UInt64 = 0x5eed
func random(_ range: ClosedRange<Double>) -> Double {
    seed = seed &* 6364136223846793005 &+ 1442695040888963407
    return range.lowerBound + Double(seed >> 11) / Double(1 << 53) * (range.upperBound - range.lowerBound)
}
for _ in 0..<2000 {
    let duration = random(1...14_400)
    let start = random(0...duration)
    let deltas = (0..<Int(random(1...40))).map { _ in CGFloat(random(-400...400) * random(0...1) * random(0...1)) }
    precondition(drag(deltas, from: start, duration: duration) == previousDrag(deltas, from: start, duration: duration), "Swipe maths changed")
    let base = random(-100...15_000)
    for delta in [-10.0, 30.0, -64.0, 64.0] {
        precondition(TVTimelineScrubMath.clampedTime(base + delta, duration: duration) == min(max(base + delta, 0), duration), "Step maths changed")
    }
    precondition(TVTimelineScrubMath.fraction(of: base, duration: duration) == min(max(base / duration, 0), 1), "Progress maths changed")
}
for rate in -40...40 {
    for delta in [-2, -1, 1, 2] {
        precondition(TVTimelineScrubMath.autoSeekRate(from: rate, delta: delta) == previousRate(rate, delta), "Rate ladder changed")
    }
}
print("Remote timeline checks passed: swipe deadzone and distance, clamping, steps, clicks counted once, the rate ladder, and agreement with the previous maths.")
SWIFT
} > "$wheel_tmp/check.swift"
xcrun swiftc "$wheel_tmp/check.swift" -o "$wheel_tmp/check"
"$wheel_tmp/check"
