#if os(iOS)
import SwiftUI
import UIKit

/// The sizes and tones of a playlist's guide on iPhone and the closed iPhone
/// Duo: a bar of times, then full-width rows, each a logo on a tile beside
/// the channel's name, what's on and what's next.
struct LiveTouchPhoneMetrics: Equatable {
    static let tileSize = CGSize(width: 88, height: 62)
    static let tileRadius: CGFloat = 13
    /// The most a logo takes of its tile.
    static let logoRoom = CGSize(width: 62, height: 44)
    /// From the page's edge to the tile, and from the tile to the words.
    static let tileInset: CGFloat = 18
    static let textGap: CGFloat = 14
    static let trailing: CGFloat = 20
    /// The shape behind the channel that's playing.
    static let playingInset: CGFloat = 10
    static let playingRadius: CGFloat = 20
    static let lineGap: CGFloat = 2.5

    /// The time bar, and the room it has above the rows.
    static let barHeight: CGFloat = 42
    static let barInset: CGFloat = 16
    static let barTop: CGFloat = 4
    /// Rows fade out over this much as they pass under the bar.
    static let fade: CGFloat = 10

    static let nameTone = UIColor(white: 1, alpha: 0.55)
    static let titleTone = UIColor.white
    static let nextTimeTone = UIColor(white: 1, alpha: 0.42)
    static let nextTone = UIColor(white: 1, alpha: 0.62)
    /// The tile and the playing channel's shape are the open Duo's too.
    static let tileTone = LivePlaylistGuideCell.Tile.tone
    static let tilePlayingTone = LivePlaylistGuideCell.Tile.playingTone
    static let playingTone = LivePlaylistGuideCell.Tile.shapeTone
    /// How bright a tile is out of 100, for judging a dark logo against it.
    static let tileGround = LivePlaylistGuideCell.Tile.ground

    static let name = VividTextStyle(size: 12.5, weight: .medium)
    static let title = VividTextStyle(size: 16.5, weight: .semibold)
    static let next = VividTextStyle(size: 13.5, weight: .medium)

    let width: CGFloat
    /// The iPhone Duo's strip, when it stands on the leading side.
    let leading: CGFloat
    /// The closed iPhone Duo's strip, when it stands on the trailing side,
    /// with the tab bar in it. Rows run on under it, as the preview does,
    /// but the tabs would take a finger meant for Edit Order's grip, so the
    /// grip and the name before it keep clear. Nothing else moves for it.
    let trailingStrip: CGFloat
    let typeSize: DynamicTypeSize
    let isRightToLeft: Bool
    /// One height for every channel. Larger text makes them all taller.
    let rowHeight: CGFloat

    init(page: LivePhoneGuideMetrics, trailingStrip: CGFloat = 0) {
        width = page.width
        leading = page.leading
        self.trailingStrip = trailingStrip
        typeSize = page.typeSize
        isRightToLeft = page.isRightToLeft
        let lines = Self.name.lineHeight(for: typeSize) + Self.title.lineHeight(for: typeSize) + Self.next.lineHeight(for: typeSize)
        rowHeight = max(78, (lines + 2 * Self.lineGap + 16).rounded(.up))
    }

    /// From the guide's top to its first row, with the time bar between.
    var headerHeight: CGFloat { Self.barTop + Self.barHeight + 2 + Self.fade }
    /// The same with no time bar to make room for.
    var bareHeaderHeight: CGFloat { Self.fade }

    var tileFrame: CGRect {
        let size = Self.tileSize
        return CGRect(x: leading + Self.tileInset, y: ((rowHeight - size.height) / 2).rounded(), width: size.width, height: size.height)
    }

    var textStart: CGFloat { tileFrame.maxX + Self.textGap }
    var textEnd: CGFloat { width - Self.trailing }
    /// Where the mark for a channel's past ends. It keeps clear of the closed
    /// iPhone Duo's strip, as the tabs in it would hide it.
    var pastMarkEnd: CGFloat { width - max(Self.trailing, trailingStrip) }
    /// In Edit Order the name stops before the grip.
    var editEnd: CGFloat { width - trailingStrip - 60 }
    var gripFrame: CGRect { CGRect(x: width - trailingStrip - 18 - 22, y: (rowHeight - 22) / 2, width: 22, height: 22) }
    /// Where a finger picks a row up, from the row's trailing edge.
    var gripZone: CGFloat { trailingStrip + 64 }

    /// The shape behind the channel that's playing: the whole row.
    var playingFrame: CGRect {
        CGRect(x: leading + Self.playingInset, y: 0, width: max(0, width - leading - 2 * Self.playingInset), height: rowHeight)
    }

    /// Mirrors a frame laid out from the leading edge.
    func place(_ frame: CGRect) -> CGRect {
        guard isRightToLeft else { return frame }
        return CGRect(x: width - frame.maxX, y: frame.minY, width: frame.width, height: frame.height)
    }
}

/// The rows' fonts at one text size, made once.
@MainActor
final class LiveTouchPhoneFonts {
    let name, title, next, nextTime: UIFont

    init(_ metrics: LiveTouchPhoneMetrics) {
        let size = metrics.typeSize
        name = .systemFont(ofSize: LiveTouchPhoneMetrics.name.scaledSize(for: size), weight: .medium)
        title = .systemFont(ofSize: LiveTouchPhoneMetrics.title.scaledSize(for: size), weight: .semibold)
        next = .systemFont(ofSize: LiveTouchPhoneMetrics.next.scaledSize(for: size), weight: .medium)
        // Every digit the same width, so a start time doesn't jitter as it
        // changes.
        nextTime = .monospacedDigitSystemFont(ofSize: LiveTouchPhoneMetrics.next.scaledSize(for: size), weight: .semibold)
    }
}

/// One channel of a playlist, or of Favourites, on iPhone and the closed
/// iPhone Duo: its logo on a tile, and beside it its name, what's on at the
/// chosen time and what follows. It's used again for other channels as the
/// list scrolls, so only the rows near the screen exist.
@MainActor
final class LiveTouchPhoneRow: UIView {
    private(set) var item = LivePlaylistGuideItem(id: "", name: "")
    var index = 0
    /// The guide's revision it was last read at.
    var revision = -1
    /// Which choice of time it was last read for, and the time it was read
    /// at.
    var stamp = -1
    var readAt = Date.distantPast
    private(set) var content = LiveTouchNowNext.nothing
    /// What one of Vivid's own channels says while it has no titles.
    private var message = ""
    /// Its guide hasn't been read yet, so it keeps its lines' places.
    private var isWaiting = false
    /// The chosen time's words, when it isn't now, for VoiceOver.
    private var chosenText: String?
    /// The event in the channel's name, for a channel that has one.
    private(set) var event: Event?
    /// Its service keeps what it has broadcast.
    private(set) var hasPast = false
    /// What's recording or set to, of what's on and of what's next.
    private(set) var recording = Recording()
    private let recordingMark = UIImageView()
    private var recordingType: CGFloat = 0

    struct Recording: Equatable {
        var on: LiveRecordingMark?
        var next: LiveRecordingMark?
    }

    /// What a row says of the event in its channel's name.
    struct Event: Equatable {
        let channel: String
        /// Nil when there's none.
        let title: String?
        /// When it starts or started, or that it's over.
        let line: String?
        let isLive: Bool
        /// Over by the chosen time, so dim.
        let isOver: Bool

        /// `time` is the chosen one, and `now` the clock's.
        init(_ event: LiveEvent, at time: Date, now: Date) {
            channel = event.channel
            isLive = time == now && event.stage(at: now) == .live
            title = event.title
            line = LiveEventText.line(event, at: now)
            isOver = event.stage(at: time) == .over
        }
    }

    private let backing = UIView()
    private let panel = UIView()
    private let tile = UIView()
    private let logo = UIImageView()
    /// A title's backdrop, which fills the tile when the title has no logo.
    private let backdrop = UIImageView()
    private let symbol = UIImageView()
    /// Every word in the row, which fade as one when the time changes.
    private let text = UIView()
    private let name = UILabel()
    private let bars = UIImageView()
    /// After the name while its event is on.
    private let live = UILabel()
    /// At the far end of the name's line on a channel whose past can be
    /// played, so down the list they make one straight column.
    private let past = UIImageView()
    private var pastType: CGFloat = 0
    private let title = UILabel()
    private let later = UILabel()
    private let grip = UIImageView()

    private var metrics: LiveTouchPhoneMetrics
    private var fonts: LiveTouchPhoneFonts
    private(set) var isTuned = false
    private var isEditing = false
    /// The logo the tile wants: a playlist channel's own, or the logo of the
    /// title that's on one of Vivid's channels.
    var logoAddress: String?
    /// The backdrop that stands in when that title has no logo.
    var backdropAddress: String?

    weak var guide: LiveTouchPhoneGuideView?

    init(metrics: LiveTouchPhoneMetrics, fonts: LiveTouchPhoneFonts) {
        self.metrics = metrics
        self.fonts = fonts
        super.init(frame: .zero)
        backing.alpha = 0
        backing.backgroundColor = LiveTouchPhoneMetrics.playingTone
        backing.layer.cornerRadius = LiveTouchPhoneMetrics.playingRadius
        backing.layer.cornerCurve = .continuous
        addSubview(backing)
        panel.isHidden = true
        panel.backgroundColor = UIColor(white: 1, alpha: 0.11)
        panel.layer.cornerRadius = LiveTouchPhoneMetrics.playingRadius
        panel.layer.cornerCurve = .continuous
        addSubview(panel)
        tile.backgroundColor = LiveTouchPhoneMetrics.tileTone
        tile.layer.cornerRadius = LiveTouchPhoneMetrics.tileRadius
        tile.layer.cornerCurve = .continuous
        tile.clipsToBounds = true
        addSubview(tile)
        logo.contentMode = .center
        backdrop.contentMode = .scaleAspectFill
        backdrop.clipsToBounds = true
        tile.addSubview(backdrop)
        symbol.contentMode = .center
        symbol.tintColor = UIColor(white: 1, alpha: 0.34)
        tile.addSubview(symbol)
        tile.addSubview(logo)
        bars.image = LivePlaylistGuideCell.Tile.bars
        bars.contentMode = .scaleAspectFit
        bars.isHidden = true
        for label in [name, title, later] {
            label.lineBreakMode = .byTruncatingTail
            text.addSubview(label)
        }
        text.addSubview(bars)
        live.isHidden = true
        text.addSubview(live)
        past.contentMode = .center
        past.isHidden = true
        text.addSubview(past)
        text.isUserInteractionEnabled = false
        addSubview(text)
        title.textColor = LiveTouchPhoneMetrics.titleTone
        grip.contentMode = .center
        grip.tintColor = LivePhoneGuideInk.secondary
        grip.isHidden = true
        addSubview(grip)
        isAccessibilityElement = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: Content

    /// Takes another channel, or the same one at another size.
    func configure(_ item: LivePlaylistGuideItem, index: Int, metrics: LiveTouchPhoneMetrics, fonts: LiveTouchPhoneFonts, isEditing: Bool) {
        layer.removeAllAnimations()
        text.layer.removeAllAnimations()
        transform = .identity
        alpha = 1
        self.item = item
        self.index = index
        self.metrics = metrics
        self.fonts = fonts
        self.isEditing = isEditing
        logoAddress = item.kind == .broadcast ? item.logoURL : nil
        backdropAddress = nil
        backdrop.image = nil
        revision = -1
        stamp = -1
        content = .nothing
        message = ""
        isWaiting = item.kind != .heading
        chosenText = nil
        event = nil
        hasPast = false
        recording = Recording()
        isTuned = false
        backing.alpha = 0
        tile.backgroundColor = LiveTouchPhoneMetrics.tileTone
        follow(0)
        setLifted(false, animated: false)
        // One of Vivid's own channels has its tile once what's on is known.
        showLogo(nil, isMissing: logoAddress == nil && item.kind != .own)
        name.text = item.name
        symbol.image = UIImage(systemName: LiveSidebarModel.librarySymbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .medium))
        grip.image = UIImage(systemName: "line.3.horizontal", withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold))
        layoutFrames()
        showWords()
        accessibilityTraits = item.kind == .heading ? .staticText : .button
    }

    /// What's on at the chosen time and what follows, swapped in where the
    /// words stand with a short fade. Nothing else in the row changes.
    ///
    /// - Parameters:
    ///   - isWaiting: its guide hasn't been read yet, so there's nothing to
    ///     say and the name keeps its place for when there is.
    ///   - chosen: the chosen time's words when it isn't now.
    ///   - event: the event its name carries, which the row then says at
    ///     every time, as it has no other.
    ///   - hasPast: its past can be played, which is so at every time too.
    func show(_ content: LiveTouchNowNext, message: String, isWaiting: Bool, chosen: String?, event: Event? = nil, hasPast: Bool = false, recording: Recording = Recording(), animated: Bool) {
        chosenText = chosen
        // The whole programme, as a guide that's corrected keeps a title's
        // place and time and changes its words.
        let isSame = content.on == self.content.on && content.next == self.content.next
            && message == self.message && isWaiting == self.isWaiting && event == self.event && hasPast == self.hasPast && recording == self.recording
        self.content = content
        guard !isSame else { return }
        self.message = message
        self.isWaiting = isWaiting
        self.event = event
        self.hasPast = hasPast
        self.recording = recording
        if animated, window != nil, !UIAccessibility.isReduceMotionEnabled {
            UIView.transition(with: text, duration: 0.2, options: [.transitionCrossDissolve, .allowUserInteraction, .beginFromCurrentState]) {
                self.showWords()
            }
        } else {
            showWords()
        }
    }

    func setEditing(_ editing: Bool) {
        guard editing != isEditing else { return }
        isEditing = editing
        layoutFrames()
        refreshTuned()
        showWords()
    }

    /// The words follow a finger a little way as it swipes to another time.
    func follow(_ offset: CGFloat) {
        let move = offset == 0 ? CGAffineTransform.identity : CGAffineTransform(translationX: offset, y: 0)
        title.transform = move
        later.transform = move
    }

    private var isHeading: Bool { item.kind == .heading }
    /// Only the tile and the channel's name show.
    private var isBare: Bool { isEditing || isHeading }

    private func layoutFrames() {
        backing.frame = metrics.place(metrics.playingFrame)
        panel.frame = backing.frame
        tile.frame = metrics.place(metrics.tileFrame)
        tile.isHidden = isHeading
        logo.frame = tile.bounds
        backdrop.frame = tile.bounds
        symbol.frame = tile.bounds
        grip.frame = metrics.place(metrics.gripFrame)
        grip.isHidden = !isEditing || isHeading
    }

    /// Sets the words and stands them, three lines at most, against the
    /// middle of the tile. Called when they change, never as the list
    /// scrolls.
    private func showWords() {
        // The event is what's on, whether it's on yet or not. A channel with
        // none leaves the main line to the name.
        let hasTitle = !isBare && (event.map { $0.title != nil } ?? (content.on != nil || isWaiting))
        // With nothing on, the channel's name is the row's main line.
        let isPromoted = !hasTitle && !isHeading
        // A channel named for an event goes by its own short name.
        name.text = event?.channel ?? item.name
        // Before the words, as setting it after would undo a mark's own type.
        title.font = fonts.title
        title.textColor = event?.isOver == true ? LiveTouchPhoneMetrics.nextTimeTone : LiveTouchPhoneMetrics.titleTone
        if isBare {
            title.text = nil
        } else if let event {
            title.text = event.title
        } else {
            title.text = content.on.map { guide?.titleText($0, in: item) ?? $0.title.title }
            // Tonight's Film keeps its mark while it's what's on.
            if let words = title.text, content.on?.isTonightsFilm == true {
                let marked = NSMutableAttributedString(string: words, attributes: [.font: fonts.title, .foregroundColor: LiveTouchPhoneMetrics.titleTone])
                marked.append(NSAttributedString(string: "  \(LivePhoneText.tonightsFilm)", attributes: [.font: fonts.next, .foregroundColor: LiveTouchPhoneMetrics.nextTone]))
                title.attributedText = marked
            }
        }
        title.isHidden = !hasTitle
        let line = event.map { event in
            event.line.map { NSAttributedString(string: $0, attributes: [.font: fonts.next, .foregroundColor: LiveTouchPhoneMetrics.nextTone]) }
        }
        later.attributedText = isBare ? nil : line ?? nextWords
        let hasNext = !isBare && (later.attributedText != nil || isWaiting)
        later.isHidden = !hasNext
        name.font = isPromoted ? fonts.title : fonts.name
        name.textColor = isHeading ? LivePhoneGuideInk.secondary : isPromoted ? LiveTouchPhoneMetrics.titleTone : LiveTouchPhoneMetrics.nameTone
        let showsBars = isTuned && !isBare
        bars.isHidden = !showsBars

        let start = isHeading ? metrics.leading + LiveTouchPhoneMetrics.tileInset : metrics.textStart
        let room = max(0, (isEditing ? metrics.editEnd : metrics.textEnd) - start)
        text.frame = metrics.place(CGRect(x: start, y: 0, width: room, height: metrics.rowHeight))
        let alignment: NSTextAlignment = metrics.isRightToLeft ? .right : .left
        for label in [name, title, later] { label.textAlignment = alignment }

        let gap = LiveTouchPhoneMetrics.lineGap
        let nameHeight = ceil(name.font.lineHeight)
        let titleHeight = hasTitle ? ceil(fonts.title.lineHeight) : 0
        let nextHeight = hasNext ? ceil(fonts.next.lineHeight) : 0
        let lines = [nameHeight, titleHeight, nextHeight].filter { $0 > 0 }
        let total = lines.reduce(0, +) + CGFloat(lines.count - 1) * gap
        var top = ((metrics.rowHeight - total) / 2).rounded()

        let barsSize = LivePlaylistGuideCell.Tile.barsSize
        // The bars' room is kept in every row, so a name is cut at the same
        // place whether its channel is playing or not.
        let barsRoom = isBare ? 0 : barsSize.width + 6
        live.isHidden = isBare || event?.isLive != true
        if !live.isHidden { live.attributedText = LiveEventText.mark(beside: name.font.pointSize) }
        let liveWidth = live.isHidden ? 0 : ceil(live.intrinsicContentSize.width), liveRoom = live.isHidden ? 0 : liveWidth + 6
        past.isHidden = isBare || !hasPast
        if !past.isHidden, pastType != fonts.name.pointSize {
            pastType = fonts.name.pointSize
            let size = UIImage.SymbolConfiguration(pointSize: pastType * 0.94, weight: .medium)
            past.image = UIImage(systemName: LivePlaylistGuideCell.pastSymbol, withConfiguration: size)
        }
        past.tintColor = name.textColor
        let pastWidth = past.isHidden ? 0 : ceil(past.image?.size.width ?? 0), pastStart = metrics.pastMarkEnd - start - pastWidth
        let recordingWidth = layoutRecording(endsAt: past.isHidden ? metrics.pastMarkEnd - start : pastStart - 6, top: top, height: nameHeight, room: room)
        // A long name is cut before it, and every other runs on as it always has.
        let nameRoom = (past.isHidden ? recordingWidth == 0 ? room : min(room, metrics.pastMarkEnd - start - 8) : min(room, pastStart - 8)) - recordingWidth
        let nameWidth = min(ceil(name.intrinsicContentSize.width), max(0, nameRoom - barsRoom - liveRoom))
        name.frame = inText(x: 0, y: top, width: nameWidth, height: nameHeight, room: room)
        live.frame = inText(x: nameWidth + 6, y: top, width: liveWidth, height: nameHeight, room: room)
        bars.frame = inText(x: nameWidth + liveRoom + 6, y: top + ((nameHeight - barsSize.height) / 2).rounded(), width: barsSize.width, height: barsSize.height, room: room)
        past.frame = inText(x: pastStart, y: top, width: pastWidth, height: nameHeight, room: room)
        top += nameHeight + gap
        if hasTitle {
            setFrame(title, CGRect(x: 0, y: top, width: room, height: titleHeight))
            top += titleHeight + gap
        }
        if hasNext { setFrame(later, CGRect(x: 0, y: top, width: room, height: nextHeight)) }
    }

    /// The mark of what's on, before the one for its past. Gives back the room
    /// it takes.
    private func layoutRecording(endsAt end: CGFloat, top: CGFloat, height: CGFloat, room: CGFloat) -> CGFloat {
        let mark = isBare ? nil : recording.on
        recordingMark.isHidden = mark == nil
        guard let mark else { return 0 }
        if recordingMark.superview == nil {
            recordingMark.contentMode = .center
            text.addSubview(recordingMark)
        }
        if recordingType != fonts.name.pointSize {
            recordingType = fonts.name.pointSize
            recordingMark.image = LiveRecordingMark.image(recordingType * 0.94)
        }
        recordingMark.tintColor = mark.colour(beside: name.textColor)
        let width = ceil(recordingMark.image?.size.width ?? 0)
        recordingMark.frame = inText(x: end - width, y: top, width: width, height: height, room: room)
        return width + 6
    }

    private func inText(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat, room: CGFloat) -> CGRect {
        CGRect(x: metrics.isRightToLeft ? room - x - width : x, y: y, width: width, height: height)
    }

    /// These two may be following a finger, so their frames can't be set.
    private func setFrame(_ label: UILabel, _ frame: CGRect) {
        label.bounds = CGRect(origin: .zero, size: frame.size)
        label.center = CGPoint(x: frame.midX, y: frame.midY)
    }

    /// "5:00 PM  Halle Highlights": when it starts, then its name, quieter.
    /// One of Vivid's own channels says here why it has no titles.
    private var nextWords: NSAttributedString? {
        guard let programme = content.next else {
            guard !message.isEmpty, content.on == nil else { return nil }
            return NSAttributedString(string: message, attributes: [.font: fonts.next, .foregroundColor: LiveTouchPhoneMetrics.nextTone])
        }
        let time = guide?.timeText(programme.start) ?? LivePhoneText.time(programme.start)
        let words = NSMutableAttributedString(string: time, attributes: [.font: fonts.nextTime, .foregroundColor: LiveTouchPhoneMetrics.nextTimeTone])
        if let mark = recording.next {
            words.append(NSAttributedString(string: "  ", attributes: [.font: fonts.nextTime]))
            words.append(mark.inline(font: fonts.nextTime, tone: LiveTouchPhoneMetrics.nextTimeTone))
        }
        if programme.isTonightsFilm {
            words.append(NSAttributedString(string: "  \(LivePhoneText.tonightsFilm)", attributes: [.font: fonts.next, .foregroundColor: LiveTouchPhoneMetrics.titleTone]))
        }
        let title = guide?.titleText(programme, in: item) ?? programme.title.title
        words.append(NSAttributedString(string: "  \(title)", attributes: [.font: fonts.next, .foregroundColor: LiveTouchPhoneMetrics.nextTone]))
        return words
    }

    // MARK: Logo

    /// The logo, already at the size it's drawn. `isMissing` shows Live's
    /// symbol, faint, in its place; neither leaves the tile empty while one
    /// is still being read.
    func showLogo(_ image: UIImage?, isMissing: Bool, animated: Bool = false) {
        let hadLogo = logo.image != nil
        let changes = logo.image !== image || backdrop.image != nil
        logo.image = image
        backdrop.image = nil
        symbol.isHidden = image != nil || !isMissing || isHeading
        guard animated, changes, !UIAccessibility.isReduceMotionEnabled else { return }
        if hadLogo || item.kind == .own {
            // Another title's logo takes the place of the last.
            UIView.transition(with: tile, duration: 0.2, options: [.transitionCrossDissolve, .allowUserInteraction], animations: nil)
        } else if image != nil {
            LivePhoneMotion.run(logo.layer, "opacity", from: 0, to: 1, duration: 0.2)
        }
    }

    /// A title with no logo has its backdrop fill the tile.
    func showBackdrop(_ image: UIImage, animated: Bool) {
        guard backdrop.image !== image || logo.image != nil else { return }
        logo.image = nil
        symbol.isHidden = true
        backdrop.image = image
        if animated, !UIAccessibility.isReduceMotionEnabled {
            UIView.transition(with: tile, duration: 0.2, options: [.transitionCrossDissolve, .allowUserInteraction], animations: nil)
        }
    }

    /// For tests: what the tile shows.
    var tileShows: (logo: Bool, backdrop: Bool, symbol: Bool) { (logo.image != nil, backdrop.image != nil, !symbol.isHidden) }

    // MARK: State

    /// The channel in the preview has the whole row on a lighter shape, a
    /// darker tile and the bars after its name.
    func setTuned(_ tuned: Bool, animated: Bool) {
        guard tuned != isTuned else { return }
        isTuned = tuned
        if animated, !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) { self.refreshTuned() }
        } else {
            refreshTuned()
        }
        showWords()
        accessibilityTraits = isHeading ? .staticText : tuned ? [.button, .selected] : .button
    }

    /// Edit Order takes the playing shape away, and gives it back after.
    private func refreshTuned() {
        let shows = isTuned && !isEditing
        backing.alpha = shows ? 1 : 0
        tile.backgroundColor = shows ? LiveTouchPhoneMetrics.tilePlayingTone : LiveTouchPhoneMetrics.tileTone
    }

    /// Picked up in Edit Order, the row stands on a lighter panel with a
    /// shadow under it.
    func setLifted(_ lifted: Bool, animated: Bool) {
        let change = { [self] in
            panel.alpha = lifted ? 1 : 0
            layer.shadowOpacity = lifted ? 0.5 : 0
        }
        if lifted { panel.isHidden = false }
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowRadius = 18
        layer.shadowOffset = CGSize(width: 0, height: 10)
        if animated, !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction], animations: change)
        } else {
            change()
        }
    }

    /// Where a title's words are in the row, for the cards of a new line-up
    /// to fly to. Nil when the row doesn't show it.
    func titleRect(_ id: LiveProgramme.ID) -> CGRect? {
        let label: UILabel? = content.on?.id == id && !title.isHidden ? title : content.next?.id == id && !later.isHidden ? later : nil
        return label.map { $0.frame.offsetBy(dx: text.frame.minX, dy: text.frame.minY) }
    }

    /// Brings the words in, as a new or edited channel's titles land.
    func arrive() {
        LivePhoneMotion.run(text.layer, "opacity", from: 0, to: 1, duration: 0.6, key: "arrive")
    }

    /// Fades the row in, as a section opens.
    func appear(delay: CFTimeInterval) {
        LivePhoneMotion.run(layer, "opacity", from: 0, to: 1, duration: 0.3, delay: delay, key: "appear")
    }

    /// For tests: what the row says, line by line. Nil where a line isn't
    /// shown.
    var says: (name: String?, title: String?, next: String?, isNameMain: Bool) {
        (name.text, title.isHidden ? nil : title.text, later.isHidden ? nil : later.attributedText?.string, name.font == fonts.title)
    }

    /// For tests: whether the event in its name is marked as on.
    var isMarkedLive: Bool { !live.isHidden }

    /// For tests: where the mark for its past stands, and where the name ends,
    /// in the row. Nil with no mark.
    var pastMark: (frame: CGRect, nameEnd: CGFloat)? {
        past.isHidden ? nil : (past.frame.offsetBy(dx: text.frame.minX, dy: text.frame.minY), name.frame.maxX + text.frame.minX)
    }

    /// For tests: around the words, in the row.
    var wordsFrame: CGRect {
        [title, later].filter { !$0.isHidden }.reduce(name.frame) { $0.union($1.frame) }.offsetBy(dx: text.frame.minX, dy: text.frame.minY)
    }

    // MARK: VoiceOver

    // One item: the channel, what's on, what's next and when, and whether
    // it's playing, which is the selected trait.

    override var accessibilityLabel: String? {
        get { event?.channel ?? item.name }
        set { super.accessibilityLabel = newValue }
    }

    override var accessibilityValue: String? {
        get {
            guard !isBare else { return nil }
            if let event {
                // The channel, its event and when that is.
                return [event.isLive ? LiveEventText.live : nil, event.title, event.line, recording.on?.spoken, hasPast ? LiveTouchPastText.catchUp : nil]
                    .compactMap { $0 }.joined(separator: ", ")
            }
            var parts: [String] = []
            if let programme = content.on {
                let title = guide?.spokenTitle(programme, in: item) ?? programme.title.title
                parts.append(chosenText.map { LiveTouchText.at($0, title) } ?? title)
                if programme.isTonightsFilm { parts.append(LivePhoneText.tonightsFilm) }
                if let mark = recording.on { parts.append(mark.spoken) }
            } else {
                if !message.isEmpty { parts.append(message) }
                if let mark = recording.on { parts.append(mark.spoken) }
            }
            if let programme = content.next {
                let title = guide?.spokenTitle(programme, in: item) ?? programme.title.title
                parts.append(LiveTouchText.next(LivePhoneText.time(programme.start), title))
                if let mark = recording.next { parts.append(mark.spoken) }
            }
            if hasPast { parts.append(LiveTouchPastText.catchUp) }
            return parts.isEmpty ? nil : parts.joined(separator: ", ")
        }
        set { super.accessibilityValue = newValue }
    }

    override var accessibilityCustomActions: [UIAccessibilityCustomAction]? {
        get { guide?.accessibilityActions(for: self) }
        set { super.accessibilityCustomActions = newValue }
    }

    override func accessibilityActivate() -> Bool {
        guide?.press(self)
        return true
    }
}

/// The last row of Vivid's own channels: Add Channel, on a fainter tile with
/// a plus, and how many of the ten are taken at its end.
@MainActor
final class LiveTouchPhoneAddRow: UIView {
    private let tile = UIView()
    private let plus = UIImageView()
    private let label = UILabel()
    private let count = UILabel()
    /// VoiceOver's own press. The row takes no touches: a finger's tap is
    /// the list's, which can be under something else where VoiceOver would
    /// aim one.
    var activate: () -> Bool = { false }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        tile.backgroundColor = UIColor(white: 1, alpha: 0.05)
        tile.layer.cornerRadius = LiveTouchPhoneMetrics.tileRadius
        tile.layer.cornerCurve = .continuous
        addSubview(tile)
        plus.contentMode = .center
        plus.tintColor = UIColor(white: 1, alpha: 0.7)
        plus.image = UIImage(systemName: "plus", withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .medium))
        tile.addSubview(plus)
        label.text = String(localized: "Add Channel")
        label.textColor = UIColor(white: 1, alpha: 0.86)
        count.textColor = LiveTouchPhoneMetrics.nameTone
        addSubview(label)
        addSubview(count)
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(channels: Int, metrics: LiveTouchPhoneMetrics, fonts: LiveTouchPhoneFonts) {
        tile.frame = metrics.place(metrics.tileFrame)
        plus.frame = tile.bounds
        label.font = fonts.title
        count.font = fonts.nextTime
        // The first channel has nothing to count yet.
        count.text = channels == 0 ? nil : String(localized: "\(channels) of \(LiveStore.maxChannels)")
        let alignment: NSTextAlignment = metrics.isRightToLeft ? .right : .left
        label.textAlignment = alignment
        count.textAlignment = metrics.isRightToLeft ? .left : .right
        let countWidth = ceil(count.intrinsicContentSize.width)
        let end = metrics.textEnd
        count.frame = metrics.place(CGRect(x: end - countWidth, y: 0, width: countWidth, height: metrics.rowHeight))
        label.frame = metrics.place(CGRect(x: metrics.textStart, y: 0, width: max(0, end - countWidth - 12 - metrics.textStart), height: metrics.rowHeight))
        accessibilityLabel = label.text
        accessibilityValue = count.text
    }

    override func accessibilityActivate() -> Bool { activate() }
}
#endif
