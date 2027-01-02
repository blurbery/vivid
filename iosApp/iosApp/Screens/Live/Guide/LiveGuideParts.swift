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

/// The last row: Add Channel, as a row like the others. A plus stands on a
/// fainter tile, and how many channels there are of the most allowed is at
/// its end.
final class LiveGuideAddCell: UIView {
    /// Fainter than a channel's tile, which has something on it.
    static let tileTone = UIColor(white: 1, alpha: 0.045)

    private let tile = UIView()
    private let glyph = UIImageView()
    private let label: LiveGuideLabel
    private let count: LiveGuideLabel
    private var isLit = false

    init(mirrored: Bool) {
        label = LiveGuideLabel(mirrored: mirrored)
        count = LiveGuideLabel(mirrored: mirrored)
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        tile.backgroundColor = Self.tileTone
        tile.layer.cornerCurve = .continuous
        glyph.tintColor = .white
        glyph.contentMode = .center
        for view in [tile, glyph, label, count] { addSubview(view) }
        glyph.alpha = LiveGuideTone.secondary
        label.alpha = LiveGuideTone.secondary
        count.alpha = LiveGuideTone.tertiary
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// `counted` is "5 of 10", or nil while there are no channels yet.
    func configure(metrics: LivePlaylistGuideMetrics, fonts: LiveGuideFonts, counted: String?) {
        let guide = metrics.guide
        label.font = fonts.title
        label.text = String(localized: "Add Channel", comment: "Adds a channel to Live")
        count.font = fonts.small
        count.text = counted
        count.isHidden = counted == nil
        let box = metrics.channelBox
        let frame = metrics.tileFrame ?? metrics.logoFrame
        tile.frame = frame
        tile.layer.cornerRadius = LivePlaylistGuideCell.Tile.radius(height: frame.height)
        tile.isHidden = metrics.tile == nil
        glyph.image = UIImage(systemName: "plus",
                              withConfiguration: UIImage.SymbolConfiguration(pointSize: box.height * 0.27, weight: .medium))
        glyph.bounds = CGRect(origin: .zero, size: frame.size)
        glyph.center = CGPoint(x: frame.midX, y: frame.midY)
        let end = box.maxX - guide.inset * 0.75
        let countWidth = counted == nil ? 0 : count.naturalWidth
        count.place(x: end - countWidth, y: box.midY - guide.smallLine / 2, width: countWidth, height: guide.smallLine)
        let room = end - countWidth - (counted == nil ? 0 : guide.smallSize) - metrics.wordsX
        label.place(x: metrics.wordsX, y: box.midY - guide.titleLine / 2, width: min(label.naturalWidth, max(0, room)), height: guide.titleLine)
    }

    func setFocused(_ focused: Bool, animated: Bool) {
        guard focused != isLit else { return }
        isLit = focused
        let tone = focused ? LiveGuideTone.focused : LiveGuideTone.secondary
        LiveGuideMotion.fade(glyph.layer, to: tone, animated: animated)
        LiveGuideMotion.fade(label.layer, to: tone, animated: animated)
        LiveGuideMotion.fade(count.layer, to: focused ? LiveGuideTone.secondary : LiveGuideTone.tertiary, animated: animated)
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
    /// It's recording, or set to, after its time. Never on My Channels.
    private(set) var recording: LiveRecordingMark?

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

    func configure(_ programme: LiveProgramme, title: String, start: CGFloat, length: CGFloat, recording: LiveRecordingMark? = nil,
                   metrics: LiveGuideMetrics, fonts: LiveGuideFonts) {
        programmeID = programme.id
        self.recording = recording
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
        // The line stops for whatever words it would run through.
        cover.frame = metrics.titleDrop > 0
            ? CGRect(x: 0, y: titleTop - metrics.smallLine, width: max(titleWidth, metaWidth) + pad, height: metrics.smallLine + metrics.titleLine)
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
        if let recording {
            text.append(NSAttributedString(string: " ", attributes: [.font: fonts.small]))
            text.append(recording.inline(font: fonts.small, tone: base))
        }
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
