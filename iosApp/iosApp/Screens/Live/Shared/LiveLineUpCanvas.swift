import UIKit

/// The line-up's sizes on each kind of screen.
struct LiveLineUpMetrics: Equatable {
    enum Layout {
        /// Apple TV: one line of large cards.
        case television
        /// iPad and the open iPhone Duo: one line of small cards.
        case wide
        /// iPhone: five posters across, or a series' episodes two by two.
        case phone
    }

    let layout: Layout
    /// The size of the time under a card, at the viewer's text size.
    let textSize: CGFloat

    /// How many cards a line-up shows at most.
    static func limit(isSeries: Bool) -> Int { isSeries ? 4 : 5 }

    var gap: CGFloat {
        switch layout {
        case .television: 26
        case .wide: 9
        case .phone: 10
        }
    }

    var cornerRadius: CGFloat { layout == .television ? 14 : 8 }

    /// The ring round what's on now. iPhone marks it with its words alone.
    var ring: CGFloat {
        switch layout {
        case .television: 4
        case .wide: 3
        case .phone: 0
        }
    }

    var noteSize: CGFloat { textSize * (layout == .phone ? 0.87 : 0.85) }
    var lineSpacing: CGFloat { layout == .phone ? 1.28 : 1.25 }
    var wordsTop: CGFloat { textSize * 0.6 }
    var timeHeight: CGFloat { textSize * lineSpacing }
    var noteHeight: CGFloat { noteSize * lineSpacing }

    /// The room under a card's picture for its two lines of words.
    var foot: CGFloat {
        (wordsTop + timeHeight + noteHeight).rounded(.up) + (layout == .television ? 0 : 5)
    }

    func columns(isSeries: Bool, count: Int) -> Int {
        layout == .phone ? (isSeries ? 2 : 5) : max(1, count)
    }

    func cardSize(in width: CGFloat, isSeries: Bool, count: Int) -> CGSize {
        let columns = CGFloat(columns(isSeries: isSeries, count: count))
        let most: CGFloat
        switch layout {
        case .television: most = isSeries ? 263 : 196
        case .wide: most = isSeries ? 130 : 76
        case .phone: most = 200
        }
        let cardWidth = max(0, min(most, (width - gap * (columns - 1)) / columns))
        let height = isSeries ? cardWidth * 0.5625 : cardWidth * 1.5
        return CGSize(width: cardWidth, height: layout == .phone ? height.rounded() : height)
    }

    func height(in width: CGFloat, isSeries: Bool, count: Int) -> CGFloat {
        let card = cardSize(in: width, isSeries: isSeries, count: count)
        let rows = layout == .phone ? ceil(CGFloat(max(1, count)) / CGFloat(columns(isSeries: isSeries, count: count))) : 1
        return rows * (card.height + foot)
    }

    /// How far apart the cards leave for the guide.
    var dropStagger: TimeInterval { layout == .phone ? 0.045 : 0.036 }

    /// Where a card goes when its title is off the screen: away to the side,
    /// shrinking as it fades.
    var miss: (x: CGFloat, y: CGFloat, scale: CGFloat) {
        layout == .phone ? (200, 60, 0.5) : (260, 0, 0.7)
    }
}

/// Draws the line-up and moves it with Core Animation, which runs in the
/// render server, so the cards keep their pace while the page behind them
/// plays video or lays itself out.
///
/// The steps and their timings are the approved design's: the cards arrive
/// in the collection's own order, cross over into the order they'll play in,
/// then take their times. A changed option makes them cross again from
/// wherever they are.
@MainActor
final class LiveLineUpCanvas: UIView {
    struct Entry: Equatable {
        /// The title, or the episode for a series channel.
        let tag: String
        var artwork: String?
        /// An episode still the viewer has asked not to see yet.
        var isCovered = false
        var programmeID: LiveProgramme.ID?
        var time = ""
        var note = ""
        /// What VoiceOver reads for this card.
        var spoken = ""
    }

    /// A card as it leaves for the guide.
    struct Lifted {
        let image: UIImage?
        /// In the window's coordinates.
        let frame: CGRect
        let cornerRadius: CGFloat
        let programmeID: LiveProgramme.ID?
    }

    @MainActor
    private final class Card {
        let view = UIView()
        let shadow = UIView()
        let ring = UIView()
        let picture = UIImageView()
        let words = UIView()
        let time = UILabel()
        let note = UILabel()
        var tag: String
        var artwork: String?
        var isCovered = false
        var load: Task<Void, Never>?

        init(tag: String) { self.tag = tag }
    }

    private(set) var metrics = LiveLineUpMetrics(layout: .phone, textSize: 13)
    private(set) var reduceMotion = false
    private var mirrored = false
    private var isSeries = false
    private var natural: [Entry] = []
    private var planned: [Entry] = []
    private var cards: [Card] = []
    /// The programme each card stands for, once the cards are in order.
    private var slots: [LiveProgramme.ID?]?
    /// Goes up whenever the cards are sent somewhere new, so a step that was
    /// waiting on the old move stands down.
    private var turn = 0
    private var pending: Task<Void, Never>?
    private var hasOpened = false
    private var isTimed = false
    private var laidOutWidth: CGFloat = 0

    private static let arrive = CAMediaTimingFunction(controlPoints: 0.22, 0.8, 0.24, 1)
    private static let cross = CAMediaTimingFunction(controlPoints: 0.4, 0, 0.2, 1)
    private static let ease = CAMediaTimingFunction(controlPoints: 0.25, 0.1, 0.25, 1)
    private static let plate = UIColor(red: 21 / 255, green: 21 / 255, blue: 23 / 255, alpha: 1)
    private static let bright = UIColor(red: 237 / 255, green: 237 / 255, blue: 237 / 255, alpha: 1)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = false
        isAccessibilityElement = true
        accessibilityTraits = .staticText
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: Input

    func configure(natural: [Entry], planned: [Entry], isSeries: Bool, metrics: LiveLineUpMetrics,
                   mirrored: Bool, reduceMotion: Bool) {
        let resized = metrics != self.metrics || mirrored != self.mirrored || isSeries != self.isSeries
        let changed = planned != self.planned
        self.natural = natural
        self.planned = planned
        self.isSeries = isSeries
        self.metrics = metrics
        self.mirrored = mirrored
        self.reduceMotion = reduceMotion
        accessibilityLabel = planned.map(\.spoken).filter { !$0.isEmpty }.joined(separator: ", ")
        if resized || !hasOpened {
            laidOutWidth = 0
            setNeedsLayout()
        }
        if changed, hasOpened { plan() }
    }

    func height(for width: CGFloat) -> CGFloat {
        metrics.height(in: width, isSeries: isSeries, count: max(natural.count, planned.count))
    }

    /// Stops whatever was waiting. The cards stay where they are.
    func stop() {
        turn += 1
        pending?.cancel()
        cards.forEach { $0.load?.cancel() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.width != laidOutWidth else { return }
        laidOutWidth = bounds.width
        if hasOpened {
            settle()
        } else if window != nil, !natural.isEmpty {
            hasOpened = true
            open()
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            stop()
        } else if !hasOpened {
            laidOutWidth = 0
            setNeedsLayout()
        }
    }

    // MARK: Places

    private var cardSize: CGSize {
        metrics.cardSize(in: bounds.width, isSeries: isSeries, count: max(natural.count, planned.count))
    }

    /// Where the card at `index` rests, before mirroring.
    private func place(_ index: Int) -> CGPoint {
        let size = cardSize
        let columns = metrics.columns(isSeries: isSeries, count: max(natural.count, planned.count))
        return CGPoint(x: CGFloat(index % columns) * (size.width + metrics.gap),
                       y: CGFloat(index / columns) * (size.height + metrics.foot))
    }

    /// Turns a place worked out left to right into the view's own, which
    /// runs the other way in a right-to-left language.
    private func actual(_ point: CGPoint) -> CGPoint {
        mirrored ? CGPoint(x: bounds.width - cardSize.width - point.x, y: point.y) : point
    }

    private func presentedOrigin(of card: Card) -> CGPoint {
        card.view.layer.presentation()?.position ?? card.view.layer.position
    }

    private func now(_ layer: CALayer, plus delay: CFTimeInterval) -> CFTimeInterval {
        layer.convertTime(CACurrentMediaTime(), from: nil) + delay
    }

    // MARK: Cards

    private func makeCard(_ entry: Entry) -> Card {
        let card = Card(tag: entry.tag)
        card.view.layer.anchorPoint = .zero
        card.shadow.layer.shadowColor = UIColor.black.cgColor
        card.shadow.layer.shadowOpacity = 0.55
        card.shadow.layer.shadowRadius = 17
        card.shadow.layer.shadowOffset = CGSize(width: 0, height: 12)
        card.shadow.isHidden = metrics.layout != .phone
        card.ring.layer.borderColor = Self.bright.cgColor
        card.ring.layer.cornerCurve = .continuous
        card.ring.isHidden = true
        card.picture.backgroundColor = Self.plate
        card.picture.contentMode = .scaleAspectFill
        card.picture.clipsToBounds = true
        card.picture.layer.cornerCurve = .continuous
        card.words.alpha = 0
        for label in [card.time, card.note] {
            label.textAlignment = .center
            label.adjustsFontSizeToFitWidth = true
            label.minimumScaleFactor = 0.6
            label.baselineAdjustment = .alignCenters
            card.words.addSubview(label)
        }
        card.view.addSubview(card.shadow)
        card.view.addSubview(card.ring)
        card.view.addSubview(card.picture)
        card.view.addSubview(card.words)
        addSubview(card.view)
        size(card)
        show(entry, on: card, after: 0)
        return card
    }

    /// Sizes a card and everything in it for the current width.
    private func size(_ card: Card) {
        let size = cardSize
        let picture = CGRect(origin: .zero, size: size)
        card.view.bounds = CGRect(x: 0, y: 0, width: size.width, height: size.height + metrics.foot)
        card.shadow.frame = picture
        card.shadow.layer.shadowPath = UIBezierPath(roundedRect: picture, cornerRadius: metrics.cornerRadius).cgPath
        card.ring.frame = picture.insetBy(dx: -metrics.ring, dy: -metrics.ring)
        card.ring.layer.borderWidth = metrics.ring
        card.ring.layer.cornerRadius = metrics.cornerRadius + metrics.ring
        card.picture.frame = picture
        card.picture.layer.cornerRadius = metrics.cornerRadius
        card.words.frame = CGRect(x: 0, y: size.height, width: size.width, height: metrics.foot)
        // Words may run a little past a narrow poster, but never into the
        // next card's.
        let room = size.width + metrics.gap - 4
        let left = (size.width - room) / 2
        card.time.frame = CGRect(x: left, y: metrics.wordsTop, width: room, height: metrics.timeHeight)
        card.note.frame = CGRect(x: left, y: metrics.wordsTop + metrics.timeHeight, width: room, height: metrics.noteHeight)
    }

    private func write(_ entry: Entry, on card: Card, isNow: Bool) {
        card.time.text = entry.time
        card.time.font = .monospacedDigitSystemFont(ofSize: metrics.textSize, weight: isNow ? .semibold : .medium)
        card.time.textColor = isNow ? Self.bright : Self.bright.withAlphaComponent(0.72)
        card.note.text = entry.note
        card.note.font = .monospacedDigitSystemFont(ofSize: metrics.noteSize, weight: .regular)
        card.note.textColor = Self.bright.withAlphaComponent(0.5)
        card.ring.isHidden = !isNow || metrics.ring == 0
    }

    /// Loads a card's picture. `delay` holds it back, so a card that's given
    /// another title changes picture part-way through its move.
    private func show(_ entry: Entry, on card: Card, after delay: TimeInterval) {
        guard entry.artwork != card.artwork || entry.isCovered != card.isCovered || card.load == nil else { return }
        card.load?.cancel()
        card.artwork = entry.artwork
        card.isCovered = entry.isCovered
        let replaces = card.picture.image != nil
        let size = cardSize
        let scale = traitCollection.displayScale
        card.load = Task { [weak card] in
            let loading = Task { await LiveLineUpArtwork.image(entry.artwork, size: size, isCovered: entry.isCovered, scale: scale) }
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            let image = await loading.value
            guard !Task.isCancelled, let card else { return }
            if replaces || image == nil {
                card.picture.image = image
            } else {
                UIView.transition(with: card.picture, duration: 0.2, options: [.transitionCrossDissolve, .allowUserInteraction]) {
                    card.picture.image = image
                }
            }
        }
    }

    private func fade(_ layer: CALayer, to value: Float, duration: CFTimeInterval, delay: CFTimeInterval = 0,
                      curve: CAMediaTimingFunction = LiveLineUpCanvas.arrive) {
        let from = layer.presentation()?.opacity ?? layer.opacity
        layer.removeAnimation(forKey: "fade")
        layer.opacity = value
        guard !reduceMotion, from != value else { return }
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = from
        animation.toValue = value
        animation.duration = duration
        animation.beginTime = now(layer, plus: delay)
        animation.fillMode = .backwards
        animation.timingFunction = curve
        layer.add(animation, forKey: "fade")
    }

    private func after(_ delay: TimeInterval, _ step: @escaping (LiveLineUpCanvas) -> Void) {
        let mine = turn
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !Task.isCancelled, self.turn == mine, self.window != nil else { return }
            step(self)
        }
    }

    // MARK: Steps

    /// The titles arrive side by side as they sit in the collection.
    private func open() {
        turn += 1
        cards.forEach { $0.load?.cancel(); $0.view.removeFromSuperview() }
        slots = nil
        isTimed = false
        cards = natural.map(makeCard)
        for (index, card) in cards.enumerated() {
            let rest = place(index)
            let layer = card.view.layer
            layer.position = actual(rest)
            guard !reduceMotion else { continue }
            let move = CABasicAnimation(keyPath: "position")
            move.fromValue = actual(CGPoint(x: rest.x * 0.2 + 30, y: rest.y))
            move.toValue = layer.position
            let appear = CABasicAnimation(keyPath: "opacity")
            appear.fromValue = 0
            appear.toValue = 1
            let group = CAAnimationGroup()
            group.animations = [move, appear]
            group.duration = 0.52
            group.beginTime = now(layer, plus: Double(index) * 0.032)
            group.fillMode = .backwards
            group.timingFunction = Self.arrive
            layer.add(group, forKey: "move")
        }
        after(reduceMotion ? 0.06 : 0.82) { $0.plan() }
    }

    /// The cards cross over into the order they'll play in, from wherever
    /// they are, then take their times.
    private func plan() {
        turn += 1
        // With nothing to play there's no order to show: the titles stay
        // where they are, with no times and nothing on now.
        guard !planned.isEmpty else { return clearTimes() }
        let plan = planned
        var free = cards
        var used = [Card?](repeating: nil, count: plan.count)
        for (index, entry) in plan.enumerated() {
            guard let match = free.firstIndex(where: { $0.tag == entry.tag }) else { continue }
            used[index] = free.remove(at: match)
        }
        var fresh: [ObjectIdentifier] = []
        for (index, entry) in plan.enumerated() where used[index] == nil {
            if free.isEmpty {
                let card = makeCard(entry)
                fresh.append(ObjectIdentifier(card))
                used[index] = card
            } else {
                used[index] = free.removeFirst()
            }
        }
        for card in free {
            card.load?.cancel()
            fade(card.view.layer, to: 0, duration: 0.26)
            let view = card.view
            let wait = reduceMotion ? 0 : 0.28
            Task {
                try? await Task.sleep(for: .seconds(wait))
                view.removeFromSuperview()
            }
        }
        let ordered = used.compactMap { $0 }
        let lift = cardSize.height * 0.16
        for (index, card) in ordered.enumerated() {
            let entry = plan[index]
            let layer = card.view.layer
            let end = actual(place(index))
            fade(card.words.layer, to: 0, duration: 0.4, delay: Double(index) * 0.04, curve: Self.ease)
            if card.tag != entry.tag {
                card.tag = entry.tag
                show(entry, on: card, after: reduceMotion ? 0 : 0.34)
            }
            layer.zPosition = CGFloat(20 - index)
            if fresh.contains(ObjectIdentifier(card)) {
                layer.position = end
                layer.opacity = 0
                fade(layer, to: 1, duration: 0.26)
                continue
            }
            let start = presentedOrigin(of: card)
            layer.removeAnimation(forKey: "move")
            layer.position = end
            guard !reduceMotion, hypot(end.x - start.x, end.y - start.y) > 2 else { continue }
            let move = CAKeyframeAnimation(keyPath: "position")
            // Alternate cards pass over and under one another.
            let middle = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2 + (index % 2 == 1 ? lift : -lift))
            move.values = [start, middle, end]
            move.keyTimes = [0, 0.5, 1]
            let shrink = CAKeyframeAnimation(keyPath: "transform.scale")
            shrink.values = [1, 0.94, 1]
            shrink.keyTimes = [0, 0.5, 1]
            let group = CAAnimationGroup()
            group.animations = [move, shrink]
            group.duration = 0.78
            group.beginTime = now(layer, plus: Double(index) * 0.026)
            group.fillMode = .backwards
            group.timingFunction = Self.cross
            layer.add(group, forKey: "move")
        }
        cards = ordered
        slots = plan.map(\.programmeID)
        isTimed = false
        after(reduceMotion ? 0.04 : 0.86) { $0.time() }
    }

    private func clearTimes() {
        pending?.cancel()
        slots = nil
        isTimed = false
        for card in cards {
            card.ring.isHidden = true
            fade(card.words.layer, to: 0, duration: 0.4, curve: Self.ease)
        }
    }

    /// Each card takes its time, one after another.
    private func time() {
        isTimed = true
        for (index, card) in cards.enumerated() where index < planned.count {
            write(planned[index], on: card, isNow: index == 0)
            fade(card.words.layer, to: 1, duration: 0.4, delay: Double(index) * 0.04, curve: Self.ease)
        }
    }

    /// Puts every card where it rests, without moving it there: for a new
    /// width or text size.
    private func settle() {
        for (index, card) in cards.enumerated() {
            size(card)
            card.view.layer.removeAnimation(forKey: "move")
            card.view.layer.position = actual(place(index))
            if isTimed, index < planned.count { write(planned[index], on: card, isNow: index == 0) }
        }
    }

    // MARK: Leaving for the guide

    /// Hands over each card's picture and where it is right now, and hides
    /// the pictures here so the copies that fly are the only ones.
    func liftOff() -> [Lifted] {
        turn += 1
        pending?.cancel()
        guard window != nil else { return [] }
        let keys = slots ?? planned.map(\.programmeID)
        let size = cardSize
        let lifted = cards.enumerated().map { index, card -> Lifted in
            let origin = presentedOrigin(of: card)
            let frame = convert(CGRect(origin: origin, size: size), to: nil)
            return Lifted(image: card.picture.image, frame: frame, cornerRadius: metrics.cornerRadius,
                          programmeID: index < keys.count ? keys[index] : nil)
        }
        for card in cards {
            card.picture.isHidden = true
            card.shadow.isHidden = true
            card.ring.isHidden = true
        }
        return lifted
    }

    /// Shows the pictures again, for a set-up that stayed open after its
    /// cards left.
    func land() {
        for (index, card) in cards.enumerated() {
            card.picture.isHidden = false
            card.shadow.isHidden = metrics.layout != .phone
            card.ring.isHidden = !(isTimed && index == 0) || metrics.ring == 0
        }
    }
}

/// Loads a line-up card's picture through the app's image pipeline, the way
/// `CachedAsyncImage` asks for it, so a poster the picker has just shown is
/// already there.
@MainActor
enum LiveLineUpArtwork {
    static func image(_ link: String?, size: CGSize, isCovered: Bool, scale: CGFloat) async -> UIImage? {
        guard let link, !link.isEmpty, size.width > 0 else { return nil }
        let base = MediaServerProvider.active == .silo ? URL(string: ServerRegistry.shared.activeServerRoute) : nil
        guard let url = SiloAPICompatibility.artworkURL(link, relativeTo: base) else { return nil }
        let drawn = isCovered ? EpisodeSpoilerPolicy.coveredStillDecodeSize : size
        let pixels = CGSize(width: drawn.width * scale, height: drawn.height * scale)
        let scope = VividCacheScope.artwork
        guard let sized = PosterImageCache.displayArtwork(for: url, pixelSize: pixels, fills: true, cacheScope: scope).url else {
            return nil
        }
        let request = PosterImageCache.displayRequest(
            url: sized, pixelSize: pixels, cacheScope: scope,
            softening: isCovered ? EpisodeSpoilerPolicy.coveredStillSoftening : nil)
        return try? await VividImagePipeline.shared.image(for: request)
    }
}
