import UIKit

/// The guide's greys. Every word is drawn in white and takes its shade from
/// its layer's opacity, so a focus change fades a shade on the render server
/// and never draws text again. They match the mock-up's steps over black.
enum LiveGuideTone {
    static let focused: CGFloat = 1
    /// `--t100`
    static let primary: CGFloat = 0.929
    /// `--t92`
    static let strong: CGFloat = 0.855
    /// `--t72`
    static let body: CGFloat = 0.669
    /// `--t60`
    static let secondary: CGFloat = 0.558
    /// `--t50`
    static let tertiary: CGFloat = 0.465
    /// The dim line between later titles.
    static let line: CGFloat = 0.158
    /// The now line.
    static let spine: CGFloat = 0.465
    /// The ring's track.
    static let track: CGFloat = 0.223

    static func white(_ alpha: CGFloat) -> UIColor { UIColor(white: 1, alpha: alpha) }
    /// The focus box's dark glass.
    static let box = UIColor(red: 24 / 255, green: 24 / 255, blue: 26 / 255, alpha: 1)
}

struct LiveGuideFonts {
    let name: UIFont
    let title: UIFont
    let small: UIFont
    let smallStrong: UIFont
    let mark: UIFont
    let markStrong: UIFont
    let clock: UIFont

    init(_ metrics: LiveGuideMetrics) {
        name = .systemFont(ofSize: metrics.nameSize, weight: .semibold)
        title = .systemFont(ofSize: metrics.titleSize, weight: .semibold)
        small = .monospacedDigitSystemFont(ofSize: metrics.smallSize, weight: .medium)
        smallStrong = .monospacedDigitSystemFont(ofSize: metrics.smallSize, weight: .semibold)
        mark = .monospacedDigitSystemFont(ofSize: metrics.markSize, weight: .medium)
        markStrong = .monospacedDigitSystemFont(ofSize: metrics.markSize, weight: .semibold)
        clock = .monospacedDigitSystemFont(ofSize: metrics.clockSize, weight: .bold)
    }
}

extension UIView {
    /// Places the view by its top left corner, so a move is one property.
    func liveGuidePin() {
        layer.anchorPoint = .zero
    }
}

/// A label that only ever moves once its words are set.
final class LiveGuideLabel: UILabel {
    init(mirrored: Bool) {
        super.init(frame: .zero)
        textColor = .white
        lineBreakMode = .byTruncatingTail
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        // The guide is drawn left to right and flipped whole for a
        // right-to-left language, so each label flips back to read normally.
        if mirrored { transform = CGAffineTransform(scaleX: -1, y: 1) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    var naturalWidth: CGFloat { ceil(intrinsicContentSize.width) }

    /// Frames are set through the centre and bounds, so a flipped label
    /// keeps its place.
    func place(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) {
        bounds = CGRect(x: 0, y: 0, width: max(0, width), height: height)
        center = CGPoint(x: x + max(0, width) / 2, y: y + height / 2)
    }
}

/// What's on now on one channel: its name, the title and the time left,
/// pinned left of the now line.
final class LiveGuideCell: UIView {
    let nameLabel: LiveGuideLabel
    let titleLabel: LiveGuideLabel
    let leftLabel: LiveGuideLabel
    private let playGlyph = UIImageView()
    private let ring = UIView()
    private let track = CAShapeLayer()
    private let progress = CAShapeLayer()

    private(set) var isTuned = false
    private(set) var isLit = false
    private(set) var hasProgramme = false
    private var shownPercent = -1
    private var shownMinutes = -1

    init(mirrored: Bool) {
        nameLabel = LiveGuideLabel(mirrored: mirrored)
        titleLabel = LiveGuideLabel(mirrored: mirrored)
        leftLabel = LiveGuideLabel(mirrored: mirrored)
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        playGlyph.tintColor = .white
        playGlyph.contentMode = .scaleAspectFit
        playGlyph.isHidden = true
        if mirrored { playGlyph.transform = CGAffineTransform(scaleX: -1, y: 1) }
        track.fillColor = nil
        track.strokeColor = LiveGuideTone.white(LiveGuideTone.track).cgColor
        progress.fillColor = nil
        progress.strokeColor = LiveGuideTone.white(LiveGuideTone.strong).cgColor
        progress.strokeEnd = 0
        ring.layer.addSublayer(track)
        ring.layer.addSublayer(progress)
        for view in [nameLabel, playGlyph, titleLabel, leftLabel, ring] { addSubview(view) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// The title's own box, for a card that lands on it.
    var titleFrame: CGRect { titleLabel.frame }

    func configure(name: String, title: String?, message: String?, metrics: LiveGuideMetrics, fonts: LiveGuideFonts) {
        nameLabel.font = fonts.name
        titleLabel.font = fonts.title
        leftLabel.font = fonts.small
        if nameLabel.text != name { nameLabel.text = name }
        let words = title ?? message ?? ""
        if titleLabel.text != words { titleLabel.text = words }
        hasProgramme = title != nil
        ring.isHidden = !hasProgramme
        leftLabel.isHidden = !hasProgramme
        if !hasProgramme {
            shownMinutes = -1
            shownPercent = -1
        }
        let diameter = metrics.ringDiameter
        let path = UIBezierPath(arcCenter: CGPoint(x: diameter / 2, y: diameter / 2), radius: diameter * 9.5 / 24,
                                startAngle: -.pi / 2, endAngle: .pi * 1.5, clockwise: true).cgPath
        for shape in [track, progress] {
            shape.path = path
            shape.lineWidth = diameter * 3.2 / 24
        }
        playGlyph.image = UIImage(systemName: "play.fill",
                                  withConfiguration: UIImage.SymbolConfiguration(pointSize: metrics.nameSize * 0.56, weight: .semibold))
        applyTones(animated: false)
        layout(metrics)
    }

    /// The time left and how far through the title is. Draws the words
    /// again only when the minute changes.
    func update(minutesLeft: Int, progress fraction: Double, metrics: LiveGuideMetrics) {
        guard hasProgramme else { return }
        let percent = max(3, Int((fraction * 100).rounded()))
        if percent != shownPercent {
            shownPercent = percent
            progress.strokeEnd = CGFloat(percent) / 100
        }
        if minutesLeft != shownMinutes {
            shownMinutes = minutesLeft
            leftLabel.text = LiveGuideText.left(minutes: minutesLeft)
            layout(metrics)
        }
    }

    func setTuned(_ tuned: Bool, metrics: LiveGuideMetrics, animated: Bool) {
        guard tuned != isTuned else { return }
        isTuned = tuned
        playGlyph.isHidden = !tuned
        layout(metrics)
        applyTones(animated: animated)
    }

    func setFocused(_ focused: Bool, animated: Bool) {
        guard focused != isLit else { return }
        isLit = focused
        applyTones(animated: animated)
    }

    private func applyTones(animated: Bool) {
        let name = isLit ? LiveGuideTone.focused : isTuned ? LiveGuideTone.primary : LiveGuideTone.secondary
        let left = isLit || isTuned ? LiveGuideTone.primary : LiveGuideTone.secondary
        let title = hasProgramme ? LiveGuideTone.primary : LiveGuideTone.secondary
        LiveGuideMotion.fade(nameLabel.layer, to: name, animated: animated)
        LiveGuideMotion.fade(playGlyph.layer, to: name, animated: animated)
        LiveGuideMotion.fade(leftLabel.layer, to: left, animated: animated)
        LiveGuideMotion.fade(titleLabel.layer, to: title, animated: false)
    }

    private func layout(_ metrics: LiveGuideMetrics) {
        let centre = metrics.lineY
        let line = metrics.titleLine
        let top = centre - line / 2
        let glyphSide = metrics.nameSize * 0.62
        let glyphGap = metrics.nameSize * 0.42
        var nameRoom = metrics.nameWidth - metrics.nameSize * 0.7
        if isTuned { nameRoom -= glyphSide + glyphGap }
        let nameWidth = min(nameLabel.naturalWidth, max(0, nameRoom))
        nameLabel.place(x: metrics.inset, y: top, width: nameWidth, height: line)
        playGlyph.bounds = CGRect(x: 0, y: 0, width: glyphSide, height: glyphSide)
        playGlyph.center = CGPoint(x: metrics.inset + nameWidth + glyphGap + glyphSide / 2, y: centre)

        let right = metrics.pinnedWidth - metrics.inset - metrics.endInset
        let titleX = metrics.inset + metrics.nameWidth
        var titleRoom = right - titleX
        if hasProgramme {
            let diameter = metrics.ringDiameter
            ring.frame = CGRect(x: right - diameter, y: centre - diameter / 2, width: diameter, height: diameter)
            let leftWidth = leftLabel.naturalWidth
            let leftX = right - diameter - metrics.smallSize * 0.5 - leftWidth
            leftLabel.place(x: leftX, y: top, width: leftWidth, height: line)
            titleRoom = leftX - metrics.smallSize - titleX
        }
        titleLabel.place(x: titleX, y: top, width: min(titleLabel.naturalWidth, max(0, titleRoom)), height: line)
    }
}

/// The last row: Add Channel.
final class LiveGuideAddCell: UIView {
    private let glyph = UIImageView()
    private let label: LiveGuideLabel
    private var isLit = false

    init(mirrored: Bool) {
        label = LiveGuideLabel(mirrored: mirrored)
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        glyph.tintColor = .white
        glyph.contentMode = .center
        addSubview(glyph)
        addSubview(label)
        glyph.alpha = LiveGuideTone.secondary
        label.alpha = LiveGuideTone.secondary
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(metrics: LiveGuideMetrics, fonts: LiveGuideFonts) {
        label.font = fonts.name
        label.text = String(localized: "Add Channel", comment: "Adds a channel to Live")
        glyph.image = UIImage(systemName: "plus",
                              withConfiguration: UIImage.SymbolConfiguration(pointSize: metrics.nameSize * 0.74, weight: .semibold))
        let side = metrics.nameSize * 0.92
        let centre = metrics.rowHeight / 2
        glyph.bounds = CGRect(x: 0, y: 0, width: side, height: side)
        glyph.center = CGPoint(x: metrics.inset + side / 2, y: centre)
        let x = metrics.inset + side + metrics.nameSize * 0.42
        let room = metrics.pinnedWidth - metrics.inset - metrics.endInset - x
        label.place(x: x, y: centre - metrics.titleLine / 2, width: min(label.naturalWidth, room), height: metrics.titleLine)
    }

    func setFocused(_ focused: Bool, animated: Bool) {
        guard focused != isLit else { return }
        isLit = focused
        let tone = focused ? LiveGuideTone.focused : LiveGuideTone.secondary
        LiveGuideMotion.fade(glyph.layer, to: tone, animated: animated)
        LiveGuideMotion.fade(label.layer, to: tone, animated: animated)
    }
}

/// A later title on its channel's line: its time above its name at its
/// start, and the line carrying on to the next title. Pooled.
final class LiveGuideBlock: UIView {
    /// The words, which stay beside the now line while their title is
    /// part-way under it.
    let words = UIView()
    private let line = CALayer()
    private let cover = CALayer()
    private let metaLabel: LiveGuideLabel
    private let titleLabel: LiveGuideLabel

    private(set) var programmeID = ""
    /// Where the title starts along the evening, and how long it runs.
    private(set) var start: CGFloat = 0
    private(set) var length: CGFloat = 0
    /// The words' own width, so they can be held inside the title.
    private(set) var wordsWidth: CGFloat = 0
    /// How long the focus box draws it: longer than it runs when it's too
    /// short for its words.
    private(set) var focusLength: CGFloat = 0
    /// Too short for its time, so its words wait for the focus box.
    private var isCramped = false
    private(set) var isLit = false
    private var metaParts: (time: String, extra: String?, strongExtra: Bool) = ("", nil, false)
    private var fonts: LiveGuideFonts?

    init(mirrored: Bool) {
        metaLabel = LiveGuideLabel(mirrored: mirrored)
        titleLabel = LiveGuideLabel(mirrored: mirrored)
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        liveGuidePin()
        words.liveGuidePin()
        line.backgroundColor = LiveGuideTone.white(LiveGuideTone.line).cgColor
        cover.backgroundColor = UIColor.black.cgColor
        layer.addSublayer(line)
        words.layer.addSublayer(cover)
        words.addSubview(metaLabel)
        words.addSubview(titleLabel)
        addSubview(words)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(_ programme: LiveProgramme, title: String, start: CGFloat, length: CGFloat,
                   metrics: LiveGuideMetrics, fonts: LiveGuideFonts) {
        programmeID = programme.id
        self.start = start
        self.length = length
        self.fonts = fonts
        isLit = false
        layer.removeAllAnimations()
        words.layer.removeAllAnimations()
        line.removeAllAnimations()
        layer.opacity = 1
        layer.zPosition = 0
        bounds = CGRect(x: 0, y: 0, width: length, height: metrics.rowHeight)
        layer.position = CGPoint(x: start, y: 0)

        let thickness = metrics.lineThickness
        line.frame = CGRect(x: 0, y: metrics.lineY - thickness / 2, width: length, height: thickness)
        line.cornerRadius = thickness / 2
        line.opacity = 1

        focusLength = length
        isCramped = false
        words.layer.opacity = 1
        let isShort = metrics.fitsShortTitles && length < metrics.tinyWidth * 2
        let tiny = length < metrics.tinyWidth && !isShort
        words.isHidden = tiny
        guard !tiny else {
            wordsWidth = 0
            return
        }
        var extra: String?
        if programme.isTonightsFilm, !isShort {
            extra = LiveGuideText.tonightsFilm
        } else if let episode = programme.episode, length > metrics.tinyWidth * 2 {
            extra = LiveGuideText.episodeLabel(episode)
        }
        metaParts = (LiveGuideText.time(programme.start), extra, programme.isTonightsFilm)
        metaLabel.attributedText = metaText(focused: false)
        titleLabel.font = fonts.title
        // A series' own channel has no room for the names of short episodes,
        // which often start alike, so they go by their numbers.
        if isShort, let episode = programme.episode, LiveGuideText.isOwnSeries(programme) {
            titleLabel.text = LiveGuideText.episodeLabel(episode)
        } else {
            titleLabel.text = title
        }
        titleLabel.layer.opacity = Float(LiveGuideTone.body)

        let pad = metrics.titleSize * 0.5
        let natural = max(metaLabel.naturalWidth, titleLabel.naturalWidth + pad)
        let room: CGFloat
        if isShort {
            isCramped = metaLabel.naturalWidth > length
            room = min(natural, isCramped ? metrics.tinyWidth * 2 : length)
            wordsWidth = room
            focusLength = max(length, room + metrics.endInset)
            if isCramped { words.layer.opacity = 0 }
        } else {
            wordsWidth = min(natural + metrics.endInset, length)
            room = max(0, wordsWidth - metrics.endInset)
        }
        let titleTop = metrics.lineY + metrics.titleDrop - metrics.titleLine / 2
        let titleWidth = min(titleLabel.naturalWidth, max(0, room - pad))
        let metaWidth = min(metaLabel.naturalWidth, room)
        metaLabel.place(x: 0, y: titleTop - metrics.smallLine, width: metaWidth, height: metrics.smallLine)
        titleLabel.place(x: 0, y: titleTop, width: titleWidth, height: metrics.titleLine)
        // The line stops for whatever words it would run through. On Apple TV
        // only the line itself is covered, so no dark patch shows where the
        // artwork fades out behind the first row.
        cover.frame = metrics.titleDrop > 0
            ? CGRect(x: 0, y: metrics.lineY - thickness / 2 - 1, width: max(titleWidth, metaWidth) + pad, height: thickness + 2)
            : CGRect(x: 0, y: titleTop, width: titleWidth + pad, height: metrics.titleLine)
        // What's left of a short one's line would only be a speck.
        if isShort, length - cover.frame.width < metrics.gap * 1.5 { cover.frame.size.width = length }
        cover.isHidden = false
        words.bounds = CGRect(x: 0, y: 0, width: wordsWidth, height: metrics.rowHeight)
        words.layer.position = .zero
    }

    /// Where the words sit inside the title when the now line's edge is at
    /// `edge` along the evening: at the title's start, held beside the line
    /// while the start is under it, then carried out with the title's end.
    func wordsOffset(forEdge edge: CGFloat) -> CGFloat {
        min(max(0, edge - start), max(0, length - wordsWidth))
    }

    func setFocused(_ focused: Bool, animated: Bool) {
        guard focused != isLit else { return }
        isLit = focused
        layer.zPosition = focused ? 2 : 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cover.isHidden = focused
        CATransaction.commit()
        if !words.isHidden { metaLabel.attributedText = metaText(focused: focused) }
        if isCramped { LiveGuideMotion.fade(words.layer, to: focused ? 1 : 0, animated: animated) }
        LiveGuideMotion.fade(titleLabel.layer, to: focused ? LiveGuideTone.focused : LiveGuideTone.body, animated: animated)
        LiveGuideMotion.fade(line, to: focused ? 0 : 1, animated: animated)
    }

    private func metaText(focused: Bool) -> NSAttributedString {
        guard let fonts else { return NSAttributedString() }
        let base = LiveGuideTone.white(focused ? LiveGuideTone.body : LiveGuideTone.tertiary)
        let text = NSMutableAttributedString(string: metaParts.time, attributes: [.font: fonts.small, .foregroundColor: base])
        if let extra = metaParts.extra {
            text.append(NSAttributedString(string: " · ", attributes: [.font: fonts.small, .foregroundColor: base]))
            let attributes: [NSAttributedString.Key: Any] = metaParts.strongExtra
                ? [.font: fonts.smallStrong, .foregroundColor: LiveGuideTone.white(LiveGuideTone.primary)]
                : [.font: fonts.small, .foregroundColor: base]
            text.append(NSAttributedString(string: extra, attributes: attributes))
        }
        return text
    }
}

/// The one focus box: dark glass with a bright rim.
final class LiveGuideFocusBox: CALayer {
    override init() {
        super.init()
        backgroundColor = LiveGuideTone.box.cgColor
        cornerCurve = .continuous
        opacity = 0
        actions = ["position": NSNull(), "bounds": NSNull(), "opacity": NSNull(), "borderColor": NSNull(), "zPosition": NSNull()]
    }

    override init(layer: Any) { super.init(layer: layer) }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
