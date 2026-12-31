import UIKit

/// The now line's move between Vivid's own channels and a playlist.
///
/// It stands in a different place on each, so choosing a section makes it
/// travel: the old rows go, and the line, the clock and the hours slide to
/// their new place over black while the new rows come up and each bright wait
/// draws out of the line.
///
/// It's drawn over whichever guide has just been put on the page and takes
/// itself away as it lands on what that guide draws, so neither guide has to
/// know about it. That's how it works on `LiveGuideCanvas` with nothing
/// changed there. Nothing moves with Reduce Motion.
@MainActor
final class LiveNowLineMove: UIView {
    /// The sizes that differ between two guides.
    struct Place: Equatable, Sendable {
        /// Where the now line stands, and the clock.
        var line: CGFloat
        var clock: CGFloat

        init(_ metrics: LiveGuideMetrics) {
            line = metrics.pinnedWidth
            clock = metrics.inset + metrics.nameWidth
        }

        init(_ metrics: LivePlaylistGuideMetrics) { self.init(metrics.guide) }
    }

    static let slide: CFTimeInterval = 0.52

    /// Over the guide of one of the playlists, or Favourites. Between two
    /// sections whose line is in the same place the rows come up from faint
    /// and nothing slides.
    static func play(from old: Place, on canvas: LivePlaylistGuideCanvas) {
        guard old != Place(canvas.metrics) else {
            canvas.play(.change)
            return
        }
        canvas.layoutIfNeeded()
        play(from: old, over: canvas, metrics: canvas.guide, now: canvas.now, offsetY: canvas.offset.y, rows: canvas.list.count,
             waits: canvas.rowsOnScreen.compactMap { canvas.near[$0]?.wait }, isMirrored: canvas.isMirrored)
    }

    /// Over the guide of Vivid's own channels, which is only read.
    static func play(from old: Place, on canvas: LiveGuideCanvas) {
        // Its line stands where a playlist's does now, so nothing slides and
        // the rows come up from faint.
        guard old != Place(canvas.metrics) else {
            canvas.play(.change)
            return
        }
        canvas.layoutIfNeeded()
        play(from: old, over: canvas, metrics: canvas.metrics, now: canvas.now, offsetY: canvas.offset.y, rows: canvas.rows.count,
             waits: canvas.rowViews.map(\.wait), isMirrored: canvas.isMirrored)
    }

    private static func play(from old: Place, over guide: UIView, metrics: LiveGuideMetrics, now: Date, offsetY: CGFloat, rows: Int,
                             waits: [CALayer], isMirrored: Bool) {
        for view in guide.subviews where view is LiveNowLineMove { view.removeFromSuperview() }
        guard !LiveGuideMotion.isReduced, guide.window != nil, !guide.bounds.isEmpty else { return }
        let move = LiveNowLineMove(frame: guide.bounds)
        move.draw(metrics: metrics, now: now, offsetY: offsetY, rows: rows, isMirrored: isMirrored)
        guide.addSubview(move)
        move.run(from: old, to: Place(metrics))
        for wait in waits {
            LiveGuideMotion.run(wait, "transform.scale.x", values: [0, 1], duration: 0.44, delay: 0.26)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + slide) { [weak move] in move?.removeFromSuperview() }
    }

    private let content = UIView()
    /// Hides the guide's own clock and hours until this lands on them.
    private let top = UIView()
    /// Black over the rows, which goes as they come up.
    private let cover = UIView()
    private let marks = UIView()
    private let line = CALayer()
    private var clock: UIView?

    private func draw(metrics: LiveGuideMetrics, now: Date, offsetY: CGFloat, rows: Int, isMirrored: Bool) {
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        clipsToBounds = true
        content.frame = bounds
        addSubview(content)
        if isMirrored { content.transform = CGAffineTransform(scaleX: -1, y: 1) }
        let header = metrics.headerHeight, height = bounds.height
        cover.backgroundColor = .black
        cover.frame = CGRect(x: 0, y: header, width: bounds.width, height: max(0, height - header))
        content.addSubview(cover)

        let place = Place(metrics)
        let lineX = place.line - metrics.spineWidth
        let lineTop = max(header, header + metrics.rowsTopInset - offsetY)
        let lineBottom = min(height - metrics.bottomFade, header + metrics.rowsTopInset - offsetY + CGFloat(rows) * metrics.rowHeight)
        // The guide's own line stays hidden until this one reaches it.
        let resting = UIView(frame: CGRect(x: lineX, y: header, width: metrics.spineWidth, height: max(0, height - header)))
        resting.backgroundColor = .black
        content.addSubview(resting)

        top.backgroundColor = .black
        top.clipsToBounds = true
        top.frame = CGRect(x: 0, y: 0, width: bounds.width, height: header)
        content.addSubview(top)
        let fonts = LiveGuideFonts(metrics)
        marks.frame = top.bounds
        top.addSubview(marks)
        var time = (now.timeIntervalSinceReferenceDate / 3600).rounded(.up) * 3600
        while true {
            let date = Date(timeIntervalSinceReferenceDate: time)
            let x = place.line + metrics.distance(from: now, to: date)
            guard x < bounds.width else { break }
            let label = LiveGuideHeaderText.mark(at: date, fonts: fonts, mirrored: isMirrored)
            label.place(x: x, y: 0, width: label.naturalWidth, height: header)
            marks.addSubview(label)
            time += 3600
        }
        let clock = LiveGuideLabel(mirrored: isMirrored)
        clock.font = fonts.clock
        clock.text = LiveGuideText.time(now)
        clock.alpha = LiveGuideTone.primary
        clock.place(x: place.clock, y: 0, width: clock.naturalWidth, height: header)
        top.addSubview(clock)
        self.clock = clock

        line.backgroundColor = LiveGuideTone.white(LiveGuideTone.spine).cgColor
        line.frame = CGRect(x: lineX, y: lineTop, width: metrics.spineWidth, height: max(0, lineBottom - lineTop))
        content.layer.addSublayer(line)
    }

    private func run(from old: Place, to new: Place) {
        for layer in [marks.layer, line] {
            LiveGuideMotion.run(layer, "transform.translation.x", values: [old.line - new.line, 0], duration: Self.slide)
        }
        if let clock {
            LiveGuideMotion.run(clock.layer, "transform.translation.x", values: [old.clock - new.clock, 0], duration: Self.slide)
        }
        cover.layer.opacity = 0
        LiveGuideMotion.run(cover.layer, "opacity", values: [1, 0], duration: 0.3, delay: 0.17,
                            timing: CAMediaTimingFunction(name: .easeOut))
    }
}
