import UIKit

/// The left of a playlist's row: its logo, then the channel's name over
/// what's on. Reused as rows come and go, so nothing here is made while the
/// guide moves.
final class LivePlaylistGuideCell: UIView {
    /// How the row stands in Edit Order.
    enum Place: Equatable {
        case usual
        /// The order is being edited: each row has a grip.
        case editing
        /// Another row is picked up.
        case waiting
        case lifted
    }

    let nameLabel: LiveGuideLabel
    let titleLabel: LiveGuideLabel
    private let playGlyph = UIImageView()
    private let logoView = UIImageView()
    private let symbolView = UIImageView()
    private let grip = UIImageView()
    /// Under the words of a row that's picked up. Made the first time one is.
    private var panel: UIView?
    /// Where logos stand on tiles: the tile, and the lighter shape behind
    /// the channel that's playing. Made the first time they're wanted.
    private var tile: UIView?
    private var playingShape: UIView?
    private var hasTiles = false
    /// A picture that fills the tile, for one of Vivid's own channels whose
    /// title has no logo. Made the first time one is shown.
    private var artView: UIImageView?
    /// The channel's name as the playlist has it, and the event that stands
    /// in for it, if any.
    private var itemName = ""
    private(set) var event: LiveEvent?
    /// The mark after the name while that event is on. Made the first time
    /// one is.
    private(set) var liveLabel: LiveGuideLabel?
    private(set) var isLive = false
    /// At the far end of the name's line on a channel whose past can be
    /// played, so down the list they make one straight column. Made the first
    /// time one is.
    private(set) var pastMark: UIImageView?
    private var hasPast = false
    private var pastMarkSize: CGFloat = 0
    /// Before that one, while the channel is being recorded. Made the first
    /// time one is.
    private(set) var recordingMark: UIImageView?
    private var isRecording = false
    private var recordingMarkSize: CGFloat = 0

    private(set) var isTuned = false
    private(set) var isLit = false
    private(set) var place = Place.usual
    private(set) var logoAddress: String?
    private var isHeading = false
    private var tone = LivePlaylistGuideRow.Tone.words
    private var symbolSize: CGFloat = 0
    private let isMirrored: Bool

    init(mirrored: Bool) {
        isMirrored = mirrored
        nameLabel = LiveGuideLabel(mirrored: mirrored)
        titleLabel = LiveGuideLabel(mirrored: mirrored)
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        liveGuidePin()
        for view in [playGlyph, symbolView, grip] {
            view.tintColor = .white
            view.contentMode = .center
        }
        playGlyph.contentMode = .scaleAspectFit
        playGlyph.isHidden = true
        grip.isHidden = true
        logoView.contentMode = .scaleToFill
        symbolView.alpha = 0.316
        for view in [symbolView, logoView, nameLabel, playGlyph, titleLabel, grip] { addSubview(view) }
        if mirrored {
            for view in [playGlyph, logoView, symbolView] { view.transform = CGAffineTransform(scaleX: -1, y: 1) }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: Words

    func configure(_ item: LivePlaylistGuideItem, metrics: LivePlaylistGuideMetrics, fonts: LiveGuideFonts) {
        layer.removeAllAnimations()
        isHeading = item.kind == .heading
        logoAddress = item.logoURL
        nameLabel.font = fonts.name
        titleLabel.font = fonts.title
        itemName = item.name
        event = nil
        isLive = false
        hasPast = false
        isRecording = false
        if nameLabel.text != item.name { nameLabel.text = item.name }
        titleLabel.isHidden = isHeading
        let size = metrics.guide.rowHeight
        if symbolSize != size {
            symbolSize = size
            let symbol = UIImage.SymbolConfiguration(pointSize: metrics.channelBox.height * 0.27, weight: .medium)
            symbolView.image = UIImage(systemName: LiveSidebarModel.librarySymbol, withConfiguration: symbol)
            let play = UIImage.SymbolConfiguration(pointSize: metrics.guide.nameSize * 0.6, weight: .semibold)
            playGlyph.image = UIImage(systemName: "play.fill", withConfiguration: play)
            let lines = UIImage.SymbolConfiguration(pointSize: metrics.guide.titleSize * 0.72, weight: .semibold)
            grip.image = UIImage(systemName: "line.3.horizontal", withConfiguration: lines)
        }
        showLogo(nil, isMissing: true, metrics: metrics, animated: false)
        showArtwork(nil, metrics: metrics, animated: false)
        layoutTile(metrics)
        layoutWords(metrics)
        applyTones(animated: false)
    }

    // MARK: Tiles

    /// A tile behind a logo, and the row's shape while it plays.
    enum Tile {
        static let tone = UIColor(white: 1, alpha: 0.085)
        /// Over the playing shape, which leaves the tile darker than the row.
        static let playingTone = UIColor(white: 0, alpha: 0.4)
        static let shapeTone = UIColor(white: 1, alpha: 0.13)
        /// How bright a tile is out of 100, for judging a dark logo against
        /// it.
        static let ground = 9
        /// A tile's corner for its height: 13 on one 62 high.
        static func radius(height: CGFloat) -> CGFloat { (height * 13 / 62).rounded() }

        /// The small still bars after the name of the channel that's playing:
        /// 12.5 by 10 beside 13 point text, and larger beside larger. Drawn
        /// at twice that, so it's sharp at Apple TV's size too.
        static let barsSize = CGSize(width: 12.5, height: 10)
        static let bars: UIImage = {
            let heights: [CGFloat] = [10, 20, 14, 20]
            let size = CGSize(width: 25, height: 20)
            return UIGraphicsImageRenderer(size: size).image { _ in
                UIColor(white: 1, alpha: 0.9).setFill()
                for (place, height) in heights.enumerated() {
                    let bar = CGRect(x: CGFloat(place) * 7, y: size.height - height, width: 4, height: height)
                    UIBezierPath(roundedRect: bar, cornerRadius: 1.6).fill()
                }
            }
        }()
    }

    private func layoutTile(_ metrics: LivePlaylistGuideMetrics) {
        let frame = isHeading ? nil : metrics.tileFrame
        hasTiles = metrics.tile != nil
        guard let frame else {
            tile?.isHidden = true
            playingShape?.isHidden = true
            return
        }
        let shape = playingShape ?? UIView()
        let tile = tile ?? UIView()
        if self.tile == nil {
            self.tile = tile
            self.playingShape = shape
            shape.backgroundColor = Tile.shapeTone
            shape.layer.cornerCurve = .continuous
            shape.alpha = 0
            tile.layer.cornerCurve = .continuous
            insertSubview(tile, at: 0)
            insertSubview(shape, at: 0)
        }
        tile.isHidden = false
        shape.isHidden = false
        tile.frame = frame
        tile.layer.cornerRadius = Tile.radius(height: frame.height)
        shape.frame = metrics.playingFrame
        shape.layer.cornerRadius = metrics.playingRadius
        playGlyph.image = Tile.bars
        applyTile(animated: false)
    }

    private func applyTile(animated: Bool) {
        guard hasTiles, let tile, let playingShape else { return }
        let plays = isTuned && place == .usual
        let tone = plays ? Tile.playingTone : Tile.tone
        let change = {
            playingShape.alpha = plays ? 1 : 0
            tile.backgroundColor = tone
        }
        if animated, !LiveGuideMotion.isReduced {
            UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState], animations: change)
        } else {
            change()
        }
    }

    /// What's on, or what the row says when nothing is. Drawn again only when
    /// the words change.
    func show(title: String?, words: String, tone: LivePlaylistGuideRow.Tone = .words, metrics: LivePlaylistGuideMetrics) {
        guard !isHeading else { return }
        let text = title ?? words, tone = title == nil ? tone : .programme
        if titleLabel.text != text {
            titleLabel.text = text
            layoutTitle(metrics)
        }
        guard tone != self.tone else { return }
        self.tone = tone
        applyTones(animated: false)
    }

    /// The event in the channel's name, or nil for a channel that has none,
    /// which is every other one. The channel goes by its short name for it,
    /// with a mark while it's on.
    func showEvent(_ next: LiveEvent?, isLive: Bool, metrics: LivePlaylistGuideMetrics) {
        guard next != nil || event != nil else { return }
        let name = next?.channel ?? itemName, wasLive = self.isLive
        event = next
        self.isLive = isLive
        if isLive, liveLabel == nil {
            let label = LiveGuideLabel(mirrored: isMirrored)
            liveLabel = label
            insertSubview(label, aboveSubview: nameLabel)
        }
        if nameLabel.text != name || isLive != wasLive {
            nameLabel.text = name
            if isLive { liveLabel?.attributedText = LiveEventText.mark(beside: metrics.guide.nameSize) }
            layoutWords(metrics)
        }
    }

    /// Whether the channel's service keeps what it has broadcast. The mark is
    /// out of the way in Edit Order, where the grip stands.
    func showPast(_ next: Bool, metrics: LivePlaylistGuideMetrics) {
        let size = metrics.guide.nameSize
        guard next != hasPast || (next && pastMarkSize != size) else { return }
        hasPast = next
        if next {
            let mark = pastMark ?? UIImageView()
            if pastMark == nil {
                pastMark = mark
                mark.contentMode = .center
                if isMirrored { mark.transform = CGAffineTransform(scaleX: -1, y: 1) }
                addSubview(mark)
            }
            if pastMarkSize != size {
                pastMarkSize = size
                mark.image = UIImage(systemName: Self.pastSymbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: size * Self.pastShare, weight: .medium))
            }
            mark.layer.opacity = nameLabel.layer.opacity
            mark.tintColor = nameLabel.textColor
        }
        layoutWords(metrics)
    }

    /// Whether the viewer's server is recording the channel.
    func showRecording(_ next: Bool, metrics: LivePlaylistGuideMetrics) {
        let size = metrics.guide.nameSize
        guard next != isRecording || (next && recordingMarkSize != size) else { return }
        isRecording = next
        if next {
            let mark = recordingMark ?? UIImageView()
            if recordingMark == nil {
                recordingMark = mark
                mark.contentMode = .center
                mark.tintColor = LiveRecordingMark.recording.colour(beside: .white)
                addSubview(mark)
            }
            if recordingMarkSize != size {
                recordingMarkSize = size
                mark.image = LiveRecordingMark.image(size * Self.pastShare)
            }
        }
        layoutWords(metrics)
    }

    /// A clock running back, wherever a channel's past is offered.
    nonisolated static let pastSymbol = "clock.arrow.circlepath"
    /// Its size for the name's: 20 beside Apple TV's 23.
    private static let pastShare: CGFloat = 0.87

    private func layoutWords(_ metrics: LivePlaylistGuideMetrics) {
        let guide = metrics.guide
        let hasGrip = place != .usual
        let room = max(0, metrics.wordsWidth - (hasGrip ? metrics.gripWidth : 0))
        let glyphSide = hasTiles ? max(Tile.barsSize.width, guide.nameSize * 0.74) : guide.nameSize * 0.62
        let glyphGap = guide.nameSize * 0.45
        // The mark comes first, then the one for what's playing.
        let liveWidth = isLive ? liveLabel?.naturalWidth ?? 0 : 0, liveRoom = liveWidth > 0 ? liveWidth + glyphGap : 0
        // And the one for its past at the far end, which all of them clear.
        let pastSize = hasPast && !hasGrip ? pastMark?.image?.size ?? .zero : .zero, pastRoom = pastSize.width > 0 ? pastSize.width + glyphGap : 0
        let recordingSize = isRecording && !hasGrip ? recordingMark?.image?.size ?? .zero : .zero, recordingRoom = recordingSize.width > 0 ? recordingSize.width + glyphGap : 0
        let nameRoom = (isTuned ? room - glyphSide - glyphGap : room) - liveRoom - pastRoom - recordingRoom
        let nameWidth = min(nameLabel.naturalWidth, max(0, nameRoom))
        // A heading stands alone on the middle of its row.
        let nameTop = isHeading ? metrics.channelBox.midY - guide.smallLine / 2 : metrics.titleTop - guide.smallLine
        nameLabel.place(x: metrics.wordsX, y: nameTop, width: nameWidth, height: guide.smallLine)
        liveLabel?.isHidden = liveWidth == 0
        if liveWidth > 0 { liveLabel?.place(x: metrics.wordsX + nameWidth + glyphGap, y: nameTop, width: liveWidth, height: guide.smallLine) }
        pastMark?.isHidden = pastRoom == 0
        if pastRoom > 0 {
            pastMark?.bounds = CGRect(origin: .zero, size: pastSize)
            pastMark?.center = CGPoint(x: metrics.wordsX + room - pastSize.width / 2, y: nameTop + guide.smallLine / 2)
        }
        recordingMark?.isHidden = recordingRoom == 0
        if recordingRoom > 0 {
            recordingMark?.bounds = CGRect(origin: .zero, size: recordingSize)
            recordingMark?.center = CGPoint(x: metrics.wordsX + room - pastRoom - recordingSize.width / 2, y: nameTop + guide.smallLine / 2)
        }
        playGlyph.bounds = CGRect(x: 0, y: 0, width: glyphSide, height: glyphSide)
        playGlyph.center = CGPoint(x: metrics.wordsX + nameWidth + liveRoom + glyphGap + glyphSide / 2, y: nameTop + guide.smallLine / 2)
        let side = guide.titleSize
        grip.bounds = CGRect(x: 0, y: 0, width: side, height: side)
        grip.center = CGPoint(x: metrics.channelBox.maxX - guide.inset * 0.75 - side / 2, y: metrics.channelBox.midY)
        let logo = metrics.logoFrame
        symbolView.bounds = CGRect(origin: .zero, size: logo.size)
        symbolView.center = CGPoint(x: logo.midX, y: logo.midY)
        layoutTitle(metrics)
    }

    private func layoutTitle(_ metrics: LivePlaylistGuideMetrics) {
        let room = max(0, metrics.wordsWidth - (place == .usual ? 0 : metrics.gripWidth))
        titleLabel.place(x: metrics.wordsX, y: metrics.titleTop, width: min(titleLabel.naturalWidth, room), height: metrics.guide.titleLine)
    }

    // MARK: Logo

    /// The logo, at the size it was made ready for. `isMissing` shows Live's
    /// symbol in its place, and neither leaves the place empty.
    func showLogo(_ image: UIImage?, isMissing: Bool, metrics: LivePlaylistGuideMetrics, animated: Bool) {
        symbolView.isHidden = isHeading || image != nil || !isMissing
        guard logoView.image !== image else { return }
        logoView.image = image
        logoView.layer.removeAnimation(forKey: "tone")
        guard let image else { return }
        logoView.bounds = CGRect(origin: .zero, size: image.size)
        logoView.center = CGPoint(x: metrics.logoFrame.midX, y: metrics.logoFrame.midY)
        guard animated, !LiveGuideMotion.isReduced else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.duration = 0.2
        logoView.layer.add(fade, forKey: "tone")
    }

    /// A picture that fills the tile in place of a logo, or nil to take it
    /// away. Vivid's own channels show their title's backdrop this way when
    /// the title has no logo.
    func showArtwork(_ image: UIImage?, metrics: LivePlaylistGuideMetrics, animated: Bool) {
        guard artView?.image !== image else { return }
        guard let image, let frame = metrics.tileFrame else {
            artView?.image = nil
            artView?.isHidden = true
            return
        }
        let view = artView ?? UIImageView()
        if artView == nil {
            artView = view
            view.contentMode = .scaleAspectFill
            view.clipsToBounds = true
            view.layer.cornerCurve = .continuous
            if isMirrored { view.transform = CGAffineTransform(scaleX: -1, y: 1) }
            if let tile { insertSubview(view, aboveSubview: tile) } else { insertSubview(view, at: 0) }
        }
        view.bounds = CGRect(origin: .zero, size: frame.size)
        view.center = CGPoint(x: frame.midX, y: frame.midY)
        view.layer.cornerRadius = Tile.radius(height: frame.height)
        view.image = image
        view.isHidden = false
        view.layer.removeAnimation(forKey: "tone")
        guard animated, !LiveGuideMotion.isReduced else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.duration = 0.2
        view.layer.add(fade, forKey: "tone")
    }

    var hasArtwork: Bool { artView?.image != nil }

    /// Whether the row still waits for its logo.
    var isWaitingForLogo: Bool { !isHeading && logoAddress != nil && logoView.image == nil && symbolView.isHidden }
    var hasLogo: Bool { logoView.image != nil }
    var showsSymbol: Bool { !symbolView.isHidden }

    // MARK: Tones

    func setTuned(_ tuned: Bool, metrics: LivePlaylistGuideMetrics, animated: Bool) {
        guard tuned != isTuned else { return }
        isTuned = tuned
        playGlyph.isHidden = !tuned
        layoutWords(metrics)
        applyTones(animated: animated)
        applyTile(animated: animated)
    }

    func setFocused(_ focused: Bool, animated: Bool) {
        guard focused != isLit else { return }
        isLit = focused
        applyTones(animated: animated)
    }

    /// An event that's over, a little under the words for one to come.
    static let overTone: CGFloat = 0.39

    private func applyTones(animated: Bool) {
        let isOnLight = place == .lifted && panel?.backgroundColor == Self.light
        let name: CGFloat = if isOnLight {
            0.62
        } else if isTuned {
            LiveGuideTone.primary
        } else if isHeading {
            LiveGuideTone.tertiary
        } else {
            isLit ? LiveGuideTone.strong : LiveGuideTone.secondary
        }
        let title: CGFloat = switch tone {
        case .programme: isOnLight ? 1 : LiveGuideTone.primary
        case .words: isOnLight ? 0.5 : LiveGuideTone.secondary
        case .over: isOnLight ? 0.4 : Self.overTone
        }
        LiveGuideMotion.fade(nameLabel.layer, to: name, animated: animated)
        LiveGuideMotion.fade(playGlyph.layer, to: name, animated: animated)
        if let pastMark { LiveGuideMotion.fade(pastMark.layer, to: name, animated: animated) }
        LiveGuideMotion.fade(titleLabel.layer, to: title, animated: false)
        LiveGuideMotion.fade(grip.layer, to: isOnLight || isLit ? 1 : LiveGuideTone.tertiary, animated: animated)
        let ink: UIColor = isOnLight ? .black : .white
        if nameLabel.textColor != ink {
            nameLabel.textColor = ink
            titleLabel.textColor = ink
            playGlyph.tintColor = ink
            pastMark?.tintColor = ink
            grip.tintColor = ink
        }
    }

    // MARK: Edit Order

    static let light = UIColor(red: 236 / 255, green: 236 / 255, blue: 236 / 255, alpha: 1)
    static let raised = UIColor(red: 38 / 255, green: 38 / 255, blue: 41 / 255, alpha: 1)

    /// Gives the row its grip, picks it up, or steps it back while another is
    /// up. `width` is the guide's, which the row grows from.
    func setPlace(_ next: Place, metrics: LivePlaylistGuideMetrics, width: CGFloat, animated: Bool) {
        guard next != place else { return }
        let old = place
        place = next
        grip.isHidden = next == .usual
        if (old == .usual) != (next == .usual) { layoutWords(metrics) }
        LiveGuideMotion.fade(layer, to: next == .waiting ? 0.42 : 1, animated: animated)
        layer.zPosition = next == .lifted ? 4 : 0
        if next == .lifted { showPanel(metrics) } else { panel?.isHidden = true }
        applyTones(animated: false)
        applyTile(animated: animated)
        let target = next == .lifted ? Self.lift(metrics, width: width) : CATransform3DIdentity
        let from = layer.presentation()?.transform ?? layer.transform
        layer.transform = target
        guard animated, !LiveGuideMotion.isReduced, !CATransform3DEqualToTransform(from, target) else { return }
        let grow = CABasicAnimation(keyPath: "transform")
        grow.fromValue = from
        grow.toValue = target
        grow.duration = 0.24
        grow.timingFunction = LiveGuideMotion.ease
        layer.add(grow, forKey: "lift")
    }

    /// Grown a little from a fifth of the way along the row, where its words
    /// are. The layer is pinned by its corner, so the growth is moved there.
    private static func lift(_ metrics: LivePlaylistGuideMetrics, width: CGFloat) -> CATransform3D {
        let scale: CGFloat = metrics.liftsLight ? 1.035 : 1.02
        let x = width * 0.2, y = metrics.guide.rowHeight / 2
        let grown = CATransform3DMakeScale(scale, scale, 1)
        return CATransform3DConcat(grown, CATransform3DMakeTranslation(x * (1 - scale), y * (1 - scale), 0))
    }

    private func showPanel(_ metrics: LivePlaylistGuideMetrics) {
        let panel = panel ?? UIView()
        if self.panel == nil {
            self.panel = panel
            panel.layer.cornerCurve = .continuous
            panel.layer.shadowColor = UIColor.black.cgColor
            insertSubview(panel, at: 0)
        }
        let guide = metrics.guide
        if metrics.liftsLight {
            panel.frame = metrics.channelBox
            panel.backgroundColor = Self.light
            panel.layer.cornerRadius = min(guide.focusRadius, metrics.channelBox.height / 2)
            panel.layer.shadowOpacity = 0.7
            panel.layer.shadowRadius = 30
            panel.layer.shadowOffset = CGSize(width: 0, height: 26)
        } else {
            // In from the edge, so it isn't cut off once it has grown.
            panel.frame = CGRect(x: 8, y: 0, width: guide.pinnedWidth - 14, height: guide.rowHeight)
            panel.backgroundColor = Self.raised
            panel.layer.cornerRadius = 14
            panel.layer.shadowOpacity = 0.6
            panel.layer.shadowRadius = 18
            panel.layer.shadowOffset = CGSize(width: 0, height: 14)
        }
        panel.layer.shadowPath = UIBezierPath(roundedRect: panel.bounds, cornerRadius: panel.layer.cornerRadius).cgPath
        panel.isHidden = false
    }
}
