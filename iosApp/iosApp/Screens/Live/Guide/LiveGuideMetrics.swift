import CoreGraphics
import Foundation

/// The guide's sizes for one layout, in points. Each name carries the
/// mock-up's CSS variable it came from, so the two can be compared.
struct LiveGuideMetrics: Equatable, Sendable {
    /// The time header's height (`--hd`).
    var headerHeight: CGFloat
    /// One channel's row (`--row`).
    var rowHeight: CGFloat
    /// Where a channel's name and what's on begin, less `inset`: the tile
    /// stands before it (`--nm`).
    var nameWidth: CGFloat
    /// Everything left of the now line: the tile, then the channel's name
    /// over what's on (`--left`). The same as a playlist's, so the now line,
    /// the clock and the hours stand still between the two.
    var pinnedWidth: CGFloat
    /// The time-left ring the rows had before they took tiles (`--ringd`).
    /// Settings' small picture of the page still draws one.
    var ringDiameter: CGFloat
    /// The room a focus box needs outside its words (`--in`).
    var inset: CGFloat
    /// The gap a focus box keeps from the now line and from the next title
    /// (`--end`).
    var endInset: CGFloat
    /// From the bottom of a row up to the middle of what's on now, which is
    /// where the channel's line runs (`--ly`).
    var lineFromBottom: CGFloat
    /// How far a later title sits below its channel's line. At zero the line
    /// runs through the title; on Apple TV it meets the middle of the time
    /// and the title together.
    var titleDrop: CGFloat
    /// The focus box around what's on now (`--fh`).
    var focusHeight: CGFloat
    /// The bright line up to the next title (`--th`).
    var waitThickness: CGFloat
    /// The dim line between later titles (`--lh`).
    var lineThickness: CGFloat
    /// The now line (`--spine`).
    var spineWidth: CGFloat
    var nameSize: CGFloat
    /// A title's size and line height (`--ti`, `--tl`).
    var titleSize: CGFloat
    var titleLine: CGFloat
    /// Times and time left (`--su`, `--sl`).
    var smallSize: CGFloat
    var smallLine: CGFloat
    /// The hours along the header (`--mark`).
    var markSize: CGFloat
    var clockSize: CGFloat
    /// How far the Add Channel box sits inside its row (`--fy`).
    var focusInsetY: CGFloat
    var focusRadius: CGFloat
    /// The focus box's rim (`--rim`).
    var rimWidth: CGFloat
    /// How far a new title travels as it crosses the now line (`--cross`).
    var crossDistance: CGFloat
    /// The fade titles slip under beside the now line (`--fade`).
    var fadeWidth: CGFloat
    /// The now line's length while there are no channels (`--wait`).
    var waitHeight: CGFloat
    /// The evening's scale.
    var pointsPerMinute: CGFloat
    /// Between one title's line and the next title.
    var gap: CGFloat
    /// The narrowest later title that keeps its words.
    var tinyWidth: CGFloat
    /// Apple TV's box can land on any title, so there a short one keeps its
    /// words for as long as its time fits, and shows them in the box when it
    /// doesn't.
    var fitsShortTitles: Bool
    /// Above the first row and below the last.
    var rowsTopInset: CGFloat
    var rowsBottomInset: CGFloat
    /// A later title's focus box, from the row's top and bottom edges. It
    /// holds the time as well as the title, so on Apple TV it is a little
    /// taller than the row.
    var blockFocusTop: CGFloat
    var blockFocusBottom: CGFloat
    /// The guide fades to black over this much at its bottom edge.
    var bottomFade: CGFloat
    /// Which screen these are for, which decides the tile's size.
    var family = Family.pad

    enum Family: Sendable {
        case television, pad, duo
    }

    /// What stands left of the now line: a tile, then the channel's name
    /// over what's on, with the sizes a playlist's rows have. Larger text
    /// makes the rows taller, and the tile and what's on it grow with them.
    var rows: LivePlaylistGuideMetrics {
        var rows: LivePlaylistGuideMetrics
        switch family {
        case .television: rows = .television
        case .pad: rows = .pad(width: 0)
        case .duo: rows = .duo(width: 0)
        }
        let growth = rowHeight / rows.guide.rowHeight
        if growth > 1 { rows = rows.grown(by: growth) }
        rows.guide = self
        return rows
    }

    /// How far ahead the guide goes: `LiveStore.hoursAhead`, repeated here
    /// so sizes can be worked out off the main actor.
    static let hours = 28

    /// Apple TV, 1920 by 1080. Everything in a row shares one centre line, so
    /// every focus box sits at the same height and is as tall as the next.
    static let television = LiveGuideMetrics(
        headerHeight: 58, rowHeight: 84, nameWidth: 164, pinnedWidth: 618, ringDiameter: 27,
        inset: 30, endInset: 14, lineFromBottom: 42, titleDrop: 13, focusHeight: 86,
        waitThickness: 4, lineThickness: 2, spineWidth: 2,
        nameSize: 23, titleSize: 28, titleLine: 36, smallSize: 23, smallLine: 27, markSize: 23, clockSize: 34,
        focusInsetY: -1, focusRadius: 30, rimWidth: 4,
        crossDistance: 120, fadeWidth: 56, waitHeight: 380,
        pointsPerMinute: 5.5, gap: 12, tinyWidth: 110, fitsShortTitles: true,
        rowsTopInset: 9, rowsBottomInset: 28,
        blockFocusTop: -1, blockFocusBottom: -1, bottomFade: 28, family: .television
    )

    /// iPad, for a page this wide.
    static func pad(width: CGFloat) -> LiveGuideMetrics {
        LiveGuideMetrics(
            headerHeight: 40, rowHeight: 68, nameWidth: 110, pinnedWidth: 428, ringDiameter: 18,
            inset: 24, endInset: 12, lineFromBottom: 28, titleDrop: 0, focusHeight: 52,
            waitThickness: 3, lineThickness: 1.5, spineWidth: 1.5,
            nameSize: 14, titleSize: 18, titleLine: 24, smallSize: 14, smallLine: 18, markSize: 14, clockSize: 20,
            focusInsetY: 3, focusRadius: 22, rimWidth: 2,
            crossDistance: 80, fadeWidth: 40, waitHeight: 360,
            pointsPerMinute: width < 1000 ? 3.5 : 4.6, gap: 9, tinyWidth: 52, fitsShortTitles: false,
            rowsTopInset: 0, rowsBottomInset: 110,
            blockFocusTop: 3, blockFocusBottom: 3, bottomFade: 0, family: .pad
        )
    }

    /// The open iPhone Duo, for a page this wide.
    static func duo(width: CGFloat) -> LiveGuideMetrics {
        var metrics = pad(width: width)
        metrics.rowHeight = 60
        metrics.family = .duo
        metrics.nameWidth = 86
        metrics.pinnedWidth = 356
        metrics.smallSize = 13
        metrics.smallLine = 17
        metrics.ringDiameter = 16
        metrics.focusHeight = 48
        metrics.lineFromBottom = 25
        metrics.titleLine = 22
        metrics.titleSize = 15
        metrics.nameSize = 13
        return metrics
    }

    // MARK: Places

    /// The evening's whole length.
    var timelineWidth: CGFloat { CGFloat(Self.hours) * 60 * pointsPerMinute }

    /// How far along the evening `date` is from `origin`.
    func distance(from origin: Date, to date: Date) -> CGFloat {
        CGFloat(date.timeIntervalSince(origin) / 60) * pointsPerMinute
    }

    /// The top of row `index`, from the top of the guide's content.
    func rowTop(_ index: Int) -> CGFloat {
        headerHeight + rowsTopInset + CGFloat(index) * rowHeight
    }

    /// Where a channel's line runs, from its row's top.
    var lineY: CGFloat { rowHeight - lineFromBottom }

    /// The whole guide: every row, and the evening to its end.
    func contentSize(rows: Int) -> CGSize {
        CGSize(width: pinnedWidth + timelineWidth,
               height: headerHeight + rowsTopInset + CGFloat(rows) * rowHeight + rowsBottomInset)
    }

    /// The shape round a channel's tile, its name and what's on, in its row:
    /// Apple TV's focus box, and the lighter shape behind the channel that's
    /// playing on every screen.
    var channelFocusFrame: CGRect { rows.playingFrame }

    /// The same round Add Channel, which is a row like the others.
    var addFocusFrame: CGRect { rows.playingFrame }

    /// That shape's corner.
    var channelFocusRadius: CGFloat { rows.playingRadius }

    /// The focus box around a later title that starts at `x` and is `width`
    /// long, in its row.
    func blockFocusFrame(x: CGFloat, width: CGFloat) -> CGRect {
        CGRect(x: x - inset, y: blockFocusTop, width: width + inset, height: rowHeight - blockFocusTop - blockFocusBottom)
    }
}
