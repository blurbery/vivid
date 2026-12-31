import UIKit

/// The guide's timings, from the mock-up.
@MainActor
enum LiveGuideMotion {
    /// `cubic-bezier(.22, .8, .24, 1)`, the curve most of Live moves on.
    static let ease = CAMediaTimingFunction(controlPoints: 0.22, 0.8, 0.24, 1)
    /// One step through the guide.
    static let glide: CFTimeInterval = 0.34
    static var isReduced: Bool { UIAccessibility.isReduceMotionEnabled }

    /// Changes a layer's opacity, fading from whatever is on screen now.
    static func fade(_ layer: CALayer, to value: CGFloat, animated: Bool, duration: CFTimeInterval = 0.2) {
        let target = Float(value)
        let shown = animated ? (layer.presentation()?.opacity ?? layer.opacity) : layer.opacity
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.opacity = target
        CATransaction.commit()
        layer.removeAnimation(forKey: "tone")
        guard animated, !isReduced, shown != target else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = shown
        fade.toValue = target
        fade.duration = duration
        fade.timingFunction = CAMediaTimingFunction(name: .default)
        layer.add(fade, forKey: "tone")
    }

    /// A one-off animation that holds its first value until it begins.
    static func run(_ layer: CALayer, _ keyPath: String, values: [Any], keyTimes: [NSNumber]? = nil,
                    duration: CFTimeInterval, delay: CFTimeInterval = 0, timing: CAMediaTimingFunction = ease) {
        let animation = CAKeyframeAnimation(keyPath: keyPath)
        animation.values = values
        animation.keyTimes = keyTimes
        animation.duration = duration
        animation.timingFunction = timing
        animation.fillMode = .backwards
        if delay > 0 { animation.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + delay }
        layer.add(animation, forKey: "arrival.\(keyPath)")
    }
}

extension LiveGuideCanvas {
    // MARK: Gliding

    /// A glide is still on its way.
    var isGliding: Bool { CACurrentMediaTime() < glideEnd }

    /// Where the guide is on screen right now, part-way through a glide or
    /// at rest.
    var shownOffset: CGPoint {
        guard CACurrentMediaTime() < glideEnd, let shown = stripContainer.layer.presentation() else { return offset }
        let position = shown.position
        return CGPoint(x: metrics.pinnedWidth - position.x - glideDrift, y: metrics.rowsTopInset - position.y)
    }

    /// One glide from wherever the guide is to `target`, eased out the way
    /// the mock-up's is. The whole path is worked out here and handed to
    /// the render server, words held beside the now line included, so
    /// nothing runs per frame.
    func glide(to target: CGPoint) {
        var from = shownOffset
        // A long way off: only the last stretch is drawn on the way there,
        // so a jump back to now doesn't draw hours of titles it flies past.
        let reach = max(bounds.width, 1) * 1.5
        if abs(target.x - from.x) > reach { from.x = target.x + (from.x > target.x ? reach : -reach) }
        endGlide()
        commitOffset(target)
        guard abs(from.x - target.x) > 0.25 || abs(from.y - target.y) > 0.25 else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layoutScroll()
            CATransaction.commit()
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layoutScroll(reachingFrom: from)
        CATransaction.commit()

        let steps = 24
        let nowPlace = drift
        var offsets: [CGPoint] = []
        offsets.reserveCapacity(steps + 1)
        for step in 0...steps {
            let progress = CGFloat(step) / CGFloat(steps)
            let eased = 1 - pow(1 - progress, 3)
            offsets.append(CGPoint(x: from.x + (target.x - from.x) * eased, y: from.y + (target.y - from.y) * eased))
        }
        let strip = offsets.map { stripPosition(at: $0, drift: nowPlace) }
        add(strip.map { NSValue(cgPoint: $0) }, "position", to: stripContainer.layer)
        add(strip.map { NSValue(cgPoint: CGPoint(x: 0, y: $0.y)) }, "position", to: pinnedContainer.layer)
        add(strip.map { NSValue(cgPoint: CGPoint(x: $0.x, y: 0)) }, "position", to: marksContainer.layer)

        // Words that are held beside the line, or let go of, on the way.
        let edges = offsets.map { stickyEdge(at: $0.x) }
        let furthest = max(edges[0], edges[steps])
        for row in rowViews {
            for block in row.blocks.values where !block.words.isHidden && block.start < furthest {
                let first = block.wordsOffset(forEdge: edges[0])
                let last = block.wordsOffset(forEdge: edges[steps])
                let middle = block.wordsOffset(forEdge: edges[steps / 2])
                if first == last, middle == last { continue }
                add(edges.map { NSNumber(value: Double(block.wordsOffset(forEdge: $0))) }, "position.x", to: block.words.layer)
                glidingBlocks.append(block)
            }
        }
        glideDrift = nowPlace
        glideEnd = CACurrentMediaTime() + LiveGuideMotion.glide
        // Once it has come to rest, the titles a screen either side are
        // drawn, ready for the next step. A step before then starts this
        // wait again, so a held direction never pays for them.
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(fillWhenAtRest), object: nil)
        perform(#selector(fillWhenAtRest), with: nil, afterDelay: LiveGuideMotion.glide + 0.06, inModes: [.common])
    }

    @objc func fillWhenAtRest() {
        guard fillAtRest, CACurrentMediaTime() >= glideEnd else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layoutScroll()
        CATransaction.commit()
    }

    private func add(_ values: [Any], _ keyPath: String, to layer: CALayer) {
        let animation = CAKeyframeAnimation(keyPath: keyPath)
        animation.values = values
        animation.calculationMode = .linear
        animation.duration = LiveGuideMotion.glide
        layer.add(animation, forKey: "glide")
    }

    /// Stops a glide where the next one will pick it up from.
    func endGlide() {
        guard glideEnd > 0 else { return }
        glideEnd = 0
        for layer in [stripContainer.layer, pinnedContainer.layer, marksContainer.layer] {
            layer.removeAnimation(forKey: "glide")
        }
        for block in glidingBlocks { block.words.layer.removeAnimation(forKey: "glide") }
        glidingBlocks.removeAll(keepingCapacity: true)
    }

    // MARK: Rows changing place

    /// After a channel was moved or removed: rows glide from where they
    /// were.
    func glideRows(from oldTops: [String: CGFloat]) {
        guard window != nil, !LiveGuideMotion.isReduced else { return }
        for row in rowViews {
            let top = CGFloat(row.index) * metrics.rowHeight
            guard let old = oldTops[row.id], abs(old - top) > 1 else { continue }
            for layer in [row.cell.layer, row.strip.layer] {
                LiveGuideMotion.run(layer, "position.y", values: [old, top], duration: 0.42)
            }
        }
    }

    // MARK: Arrivals

    func play(_ arrival: Arrival) {
        guard !LiveGuideMotion.isReduced else { return }
        guard window != nil, !bounds.isEmpty else {
            // Not on screen yet: it plays as soon as the guide is.
            waitingArrival = arrival
            return
        }
        switch arrival {
        case .opening:
            for row in rowViews {
                let delay = Double(row.index) * 0.045
                rise(row.cell.layer, delay: delay)
                draw(row, delay: delay)
            }
            if let addCell { rise(addCell.layer, delay: Double(rowViews.count) * 0.045) }
        case .added(let id):
            guard let row = row(id) else { return }
            draw(row, delay: 0)
            // Its words wait for the cards to land.
            for view in row.cell.subviews where view !== row.cell.nameLabel && !view.isHidden {
                let shade = view.layer.opacity
                LiveGuideMotion.run(view.layer, "opacity", values: [0, 0, shade], keyTimes: [0, 0.6, 1],
                                    duration: 0.9, timing: CAMediaTimingFunction(name: .linear))
            }
        case .reshuffled(let id):
            guard let row = row(id) else { return }
            draw(row, delay: 0)
            let title = row.cell.titleLabel.layer
            LiveGuideMotion.run(title, "opacity", values: [0, title.opacity], duration: 0.52)
            slide(title, by: 60, duration: 0.52)
        case .change:
            LiveGuideMotion.run(content.layer, "opacity", values: [0.25, 1], duration: 0.26, timing: CAMediaTimingFunction(name: .easeOut))
        }
    }

    /// A name arriving from just below.
    private func rise(_ layer: CALayer, delay: CFTimeInterval) {
        LiveGuideMotion.run(layer, "opacity", values: [0, 1], duration: 0.48, delay: delay)
        LiveGuideMotion.run(layer, "transform.translation.y", values: [14, 0], duration: 0.48, delay: delay)
    }

    /// A channel's line drawn out of the now line, its titles appearing
    /// along it in turn.
    private func draw(_ row: Row, delay: CFTimeInterval) {
        LiveGuideMotion.run(row.wait, "transform.scale.x", values: [0, 1], duration: 0.7, delay: delay + 0.16)
        let nowPlace = drift
        for block in row.blocks.values {
            let along = block.start - nowPlace
            guard along < 2400 else { continue }
            LiveGuideMotion.run(block.layer, "opacity", values: [0, 1], duration: 0.42,
                                delay: delay + 0.26 + Double(max(0, along)) * 0.00022)
        }
    }

    /// One title handing over to the next: the new one comes across the
    /// line, and the new wait grows out of it.
    func cross(_ row: Row) {
        guard window != nil, !LiveGuideMotion.isReduced else { return }
        let title = row.cell.titleLabel.layer
        LiveGuideMotion.run(title, "opacity", values: [0, title.opacity], duration: 0.62)
        slide(title, by: metrics.crossDistance, duration: 0.62)
        LiveGuideMotion.run(row.wait, "transform.scale.x", values: [0, 0, 1], keyTimes: [0, 0.3, 1], duration: 0.9)
    }

    private func slide(_ layer: CALayer, by distance: CGFloat, duration: CFTimeInterval) {
        LiveGuideMotion.run(layer, "transform.translation.x", values: [distance, 0], duration: duration)
    }
}
