import CoreGraphics

/// The sizes of a playlist's guide.
///
/// A row is the shipped one: its height, centre line, box, type and the
/// evening's scale all come from `LiveGuideMetrics`. Only what stands left of
/// the now line differs, so the box that goes around a later title goes
/// around a channel's name and what's on as well.
struct LivePlaylistGuideMetrics: Equatable, Sendable {
    /// The shipped sizes with the now line moved left. `nameWidth` is where
    /// the box starts, and `nameSize` the channel's name over what's on.
    var guide: LiveGuideMetrics
    /// Where a logo goes: its leading edge, and the room it's fitted in. It's
    /// centred on the box. Its tile starts in line with the poster at the top
    /// of the page.
    var logoX: CGFloat
    var logoRoom: CGSize
    /// A row picked up in Edit Order turns light on Apple TV, as focus does
    /// in the app's menus. On touch it lifts onto a panel.
    var liftsLight: Bool
    /// Each logo stands on a tile this size, and the channel that's playing
    /// has its row's left side on a lighter shape, as a playlist's rows do
    /// on iPhone. Nil draws neither.
    var tile: CGSize?
    /// Apple TV has a focus box, which then goes round the tile as well as
    /// the channel's name and what's on, and the playing channel's shape is
    /// that box's own, so the two sit exactly together. With no focus box
    /// the shape is the row's whole left side.
    var boxTakesTile = false

    static let television: LivePlaylistGuideMetrics = {
        var guide = LiveGuideMetrics.television
        guide.pinnedWidth = 618
        guide.nameWidth = 164
        guide.nameSize = 23
        return LivePlaylistGuideMetrics(guide: guide, logoX: 44, logoRoom: CGSize(width: 96, height: 50), liftsLight: true,
                                        tile: CGSize(width: 124, height: 68), boxTakesTile: true)
    }()

    /// iPad, for a page this wide.
    static func pad(width: CGFloat) -> LivePlaylistGuideMetrics {
        var guide = LiveGuideMetrics.pad(width: width)
        guide.pinnedWidth = 428
        guide.nameWidth = 110
        guide.nameSize = 14
        return LivePlaylistGuideMetrics(guide: guide, logoX: 36, logoRoom: CGSize(width: 62, height: 40), liftsLight: false,
                                        tile: CGSize(width: 86, height: 54))
    }

    /// The open iPhone Duo, for a page this wide.
    static func duo(width: CGFloat) -> LivePlaylistGuideMetrics {
        var guide = LiveGuideMetrics.duo(width: width)
        guide.pinnedWidth = 356
        guide.nameWidth = 86
        guide.nameSize = 13
        return LivePlaylistGuideMetrics(guide: guide, logoX: 34, logoRoom: CGSize(width: 46, height: 32), liftsLight: false,
                                        tile: CGSize(width: 66, height: 46))
    }

    /// Larger text takes taller rows. Widths and the evening's scale stay, as
    /// they do for Vivid's own channels.
    func grown(by factor: CGFloat) -> LivePlaylistGuideMetrics {
        guard factor > 1 else { return self }
        func grown(_ value: CGFloat) -> CGFloat { (value * factor).rounded() }
        var metrics = self
        metrics.guide.headerHeight = grown(guide.headerHeight)
        metrics.guide.rowHeight = grown(guide.rowHeight)
        metrics.guide.lineFromBottom = grown(guide.lineFromBottom)
        metrics.guide.nameSize = grown(guide.nameSize)
        metrics.guide.titleSize = grown(guide.titleSize)
        metrics.guide.titleLine = grown(guide.titleLine)
        metrics.guide.smallSize = grown(guide.smallSize)
        metrics.guide.smallLine = grown(guide.smallLine)
        metrics.guide.markSize = grown(guide.markSize)
        metrics.guide.clockSize = grown(guide.clockSize)
        metrics.logoRoom.height = grown(logoRoom.height)
        if let tile { metrics.tile = CGSize(width: tile.width, height: grown(tile.height)) }
        return metrics
    }

    // MARK: Places in a row

    /// The box around a channel's name and what's on: as tall as the one
    /// around a later title, and at the same height.
    var channelBox: CGRect {
        CGRect(x: guide.nameWidth, y: guide.blockFocusTop, width: guide.pinnedWidth - guide.endInset - guide.nameWidth,
               height: guide.rowHeight - guide.blockFocusTop - guide.blockFocusBottom)
    }

    var logoFrame: CGRect {
        CGRect(x: logoX, y: channelBox.midY - logoRoom.height / 2, width: logoRoom.width, height: logoRoom.height)
    }

    /// The tile round a logo, where there is one.
    var tileFrame: CGRect? {
        guard let tile else { return nil }
        let logo = logoFrame
        return CGRect(x: logo.midX - tile.width / 2, y: logo.midY - tile.height / 2, width: tile.width, height: tile.height)
    }

    /// The shape behind the channel that's playing, where logos have tiles.
    var playingFrame: CGRect {
        guard boxTakesTile, let tile = tileFrame else {
            let start = max(4, (tileFrame?.minX ?? 0) - 10)
            return CGRect(x: start, y: 1, width: guide.pinnedWidth - guide.endInset - start, height: guide.rowHeight - 2)
        }
        // As far outside the tile at its end as above and below it.
        let box = channelBox
        let start = tile.minX - (box.height - tile.height) / 2
        return CGRect(x: start, y: box.minY, width: box.maxX - start, height: box.height)
    }

    var playingRadius: CGFloat {
        guard !boxTakesTile, let tile else { return min(guide.focusRadius, channelBox.height / 2) }
        return min(LivePlaylistGuideCell.Tile.radius(height: tile.height) + 6, playingFrame.height / 2)
    }

    /// The focus box round a channel: its name and what's on, and its tile
    /// where the box takes that in.
    var channelFocusBox: CGRect { boxTakesTile ? playingFrame : channelBox }

    /// Where the name and the title start. The clock stands over them.
    var wordsX: CGFloat { guide.nameWidth + guide.inset }

    /// How wide they may be.
    var wordsWidth: CGFloat { channelBox.maxX - guide.inset * 0.75 - wordsX }

    var titleTop: CGFloat { guide.lineY + guide.titleDrop - guide.titleLine / 2 }

    /// What Edit Order's grip takes from the end of the words.
    var gripWidth: CGFloat { guide.titleSize * 1.5 }
}
