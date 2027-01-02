#if os(iOS)
import CoreGraphics

/// iPhone, iPad and iPhone Duo. With room at the side the small pictures stand
/// in a column as tall as the large one, as on Apple TV. Upright they stand
/// under it, with the channels below. The size Vivid has decides, so a fold,
/// Split View and a resized window all follow one rule.
extension LiveMultiviewLayout {
    static func touchPlaces(_ count: Int, _ stage: LiveMultiview.Stage, _ style: Style, filling: Int, in room: Room) -> [Place] {
        Touch(room, isDuo: PhoneDuo.isDuo, style: style).places(count, stage, filling: filling)
    }

    struct Touch: Equatable, Sendable {
        enum Shape: Equatable, Sendable {
            /// The channels are a list under the pictures, and always there.
            case upright
            /// The channels are a row along the bottom that comes and goes.
            case side
            /// The iPhone Duo half folded: the side's pictures over the crease,
            /// and upright's list under it.
            case halfFolded
        }

        static let ratio: CGFloat = 16 / 9
        /// A window this wide has room at the side, as on Live's own page.
        static let wide: CGFloat = 700

        let room: Room
        let shape: Shape
        /// On the iPhone Duo pictures run under the strip beside its camera,
        /// as the player's do. Nothing that has to be read or pressed may.
        let isDuo: Bool
        let style: Style

        init(_ room: Room, isDuo: Bool, style: Style = .large) {
            self.room = room
            self.isDuo = isDuo
            self.style = style
            shape = if room.crease != nil { .halfFolded }
                else if room.size.width >= Self.wide || room.size.width > room.size.height { .side }
                else { .upright }
        }

        /// The channels are a list, which nothing puts away.
        var hasList: Bool { shape != .side }

        func places(_ count: Int, _ stage: LiveMultiview.Stage, filling: Int = 0) -> [Place] {
            guard count > 0, room.size.width > 0, room.size.height > 0 else { return [] }
            var places = pictures(count, isChoosing: stage == .choosing)
            if stage == .fullScreen, places.indices.contains(filling) {
                // The iPhone Duo's player keeps to the half over the crease.
                let height = room.crease.map { max(1, $0.minY) } ?? room.size.height
                places[filling] = Place(frame: CGRect(x: 0, y: 0, width: room.size.width, height: height), cornerRadius: 0)
            }
            return places
        }

        private func pictures(_ count: Int, isChoosing: Bool) -> [Place] {
            let isEven = style == .even && count > 1
            let frames = shape == .upright ? (isEven ? evenUprightFrames(count) : uprightFrames(count)) : sideFrames(count, isChoosing: isChoosing, isEven: isEven)
            return frames.enumerated().map { place, frame in
                Place(frame: mirrored(frame), cornerRadius: shape == .upright ? 0 : place == 0 && !isEven ? 14 : 10)
            }
        }

        /// As large as `size` takes them, in the middle of it across and from
        /// its top. Two are side by side, or one over the other in `isStacked`,
        /// and three are two over one.
        private func evenFrames(_ count: Int, in size: CGSize, gap: CGFloat, isStacked: Bool) -> [CGRect] {
            let across: CGFloat = isStacked && count == 2 ? 1 : 2, rows = (CGFloat(count) / across).rounded(.up)
            let width = max(1, min((size.width - gap * (across - 1)) / across, (size.height - gap * (rows - 1)) / rows * Self.ratio))
            let height = width / Self.ratio
            return (0..<count).map { place in
                let row = (CGFloat(place) / across).rounded(.down), inRow = min(across, CGFloat(count) - row * across)
                let left = (size.width - inRow * width - (inRow - 1) * gap) / 2
                return CGRect(x: left + (CGFloat(place) - row * across) * (width + gap), y: row * (height + gap), width: width, height: height)
            }
        }

        /// The frames are worked out with the large one at the left.
        private func mirrored(_ frame: CGRect) -> CGRect {
            guard room.isRightToLeft else { return frame }
            return CGRect(x: room.size.width - frame.maxX, y: frame.minY, width: frame.width, height: frame.height)
        }

        // MARK: Upright

        private static let uprightGap: CGFloat = 6

        private func uprightFrames(_ count: Int) -> [CGRect] {
            let gap = Self.uprightGap, small = count - 1, top = max(0, room.top)
            // One or two are the size two would be. A wider window has room
            // for three in a line, and they don't change size as they're added.
            let across = CGFloat(max(small, room.size.width >= 600 ? 3 : 2))
            func height(_ width: CGFloat) -> CGFloat {
                let large = width / Self.ratio
                return small == 0 ? large : large + gap + (width - gap * (across - 1)) / across / Self.ratio
            }
            // From edge to edge, but the list keeps a good third of a window
            // that's hardly taller than it's wide.
            let most = max(1, (room.size.height - top) * 0.64), whole = height(room.size.width)
            let width = whole > most ? room.size.width * most / whole : room.size.width
            let left = (room.size.width - width) / 2
            let large = CGRect(x: left, y: top, width: width, height: width / Self.ratio)
            let each = (width - gap * (across - 1)) / across
            let row = CGFloat(small) * each + CGFloat(max(0, small - 1)) * gap
            return [large] + (0..<small).map { place in
                CGRect(x: left + (width - row) / 2 + CGFloat(place) * (each + gap), y: large.maxY + gap, width: each, height: each / Self.ratio)
            }
        }

        /// With the same share of the window as the others have.
        private func evenUprightFrames(_ count: Int) -> [CGRect] {
            let top = max(0, room.top), most = max(1, (room.size.height - top) * 0.64)
            return evenFrames(count, in: CGSize(width: room.size.width, height: most), gap: Self.uprightGap, isStacked: true).map { $0.offsetBy(dx: 0, dy: top) }
        }

        // MARK: At the side

        /// An iPhone on its side, or a window as low as one.
        var isShort: Bool { min(room.size.width, room.size.height) < 500 }
        /// The open iPhone Duo, and an iPad window about as wide.
        var isMiddling: Bool { !isShort && room.size.width < 1_000 }

        var gap: CGFloat { isShort || shape == .halfFolded ? 8 : isMiddling ? 10 : 12 }
        private var margin: CGFloat { isShort || shape == .halfFolded ? 10 : isMiddling ? 12 : 16 }

        /// What the system keeps at the side where the large one stands, and
        /// at the other. They change over when the picture does.
        private var sides: (large: CGFloat, small: CGFloat) {
            guard !isDuo else { return (0, 0) }
            return room.isRightToLeft ? (room.right, room.left) : (room.left, room.right)
        }

        private func sideFrames(_ count: Int, isChoosing: Bool, isEven: Bool) -> [CGRect] {
            let size = room.size, sides = sides, folds = shape == .halfFolded
            let left = max(margin, sides.large), width = max(1, size.width - left - max(margin, sides.small))
            let top: CGFloat, bottom: CGFloat, middle: CGFloat
            if let crease = room.crease {
                top = max(12, room.top)
                bottom = max(top + 1, crease.minY - 3)
                middle = (top + bottom) / 2
            } else if isChoosing {
                let tray = tray
                top = max(isShort ? 10 : isMiddling ? 14 : 24, room.top)
                bottom = max(top + 1, tray.top - (isShort ? 8 : 14))
                // A tall window has more than the pictures need, and they
                // stand nearer its top than the channels.
                middle = top + (bottom - top) * (size.height >= Self.wide ? 0.4 : 0.5)
            } else {
                top = max(margin, room.top)
                bottom = max(top + 1, size.height - max(margin, room.bottom))
                middle = size.height / 2
            }
            let gap = gap, small = CGFloat(count - 1)
            if isEven {
                let frames = evenFrames(count, in: CGSize(width: width, height: bottom - top), gap: gap, isStacked: false)
                let height = frames.map(\.maxY).max() ?? 0
                let y = folds ? middle - height / 2 : min(max(top, middle - height / 2), max(top, bottom - height))
                return frames.map { $0.offsetBy(dx: left, dy: y) }
            }
            // One or two small ones are each half as tall as the large one, and
            // three are a third, less the gaps between them.
            let shares: CGFloat = count < 2 ? 0 : count < 4 ? 2 : 3
            var height = bottom - top
            if shares == 0 {
                height = min(height, width / Self.ratio)
            } else {
                let room = width - gap + Self.ratio * gap * (shares - 1) / shares
                height = min(height, room / (Self.ratio * (1 + 1 / shares)))
            }
            height = max(1, height)
            let each = shares == 0 ? 0 : max(1, (height - gap * (shares - 1)) / shares)
            let whole = height * Self.ratio + (shares == 0 ? 0 : gap + each * Self.ratio)
            let x = left + (width - whole) / 2
            let y = folds ? middle - height / 2 : min(max(top, middle - height / 2), max(top, bottom - height))
            let large = CGRect(x: x, y: y, width: height * Self.ratio, height: height)
            let column = small * each + max(0, small - 1) * gap
            return [large] + (0..<(count - 1)).map { place in
                CGRect(x: large.maxX + gap, y: y + (height - column) / 2 + CGFloat(place) * (each + gap), width: each * Self.ratio, height: each)
            }
        }

        // MARK: The channels

        /// Along the bottom: the categories, then a card for each channel.
        struct Tray: Equatable, Sendable {
            /// Of the categories, from the top of the screen.
            var top: CGFloat
            var barHeight: CGFloat
            /// Of the cards, from the top of the screen.
            var cards: CGFloat
            var tile: CGSize
            var tileRadius: CGFloat
            var nameSize: CGFloat
            var titleSize: CGFloat
            /// Before the first card and after the last.
            var inset: CGFloat
            var cardGap: CGFloat { (tile.width * 0.09).rounded() }
        }

        /// At the usual text size. Larger text grows it upwards, into what the
        /// pictures leave, and never makes them smaller.
        var tray: Tray {
            let bottom = room.size.height
            func tray(_ top: CGFloat, _ bar: CGFloat, _ cards: CGFloat, _ width: CGFloat, _ height: CGFloat, _ radius: CGFloat,
                      _ name: CGFloat, _ title: CGFloat, _ inset: CGFloat) -> Tray {
                Tray(top: bottom - top, barHeight: bar, cards: bottom - cards, tile: CGSize(width: width, height: height), tileRadius: radius,
                     nameSize: name, titleSize: title, inset: inset)
            }
            let sides = sides, side = max(sides.large, sides.small)
            if isShort { return tray(170, 36, 124, 120, 67, 11, 11, 13, max(16, side)) }
            if isMiddling { return tray(209, 40, 155, 168, 94, 14, 12, 15, max(24, side)) }
            return tray(242, 42, 184, 200, 112, 14, 13, 17, max(32, side))
        }

        /// How far down the lowest picture reaches while choosing, which the
        /// channels never come over.
        func lowest(_ count: Int) -> CGFloat {
            places(max(1, count), .choosing).map(\.frame.maxY).max() ?? 0
        }

        /// Where upright's list starts.
        func listTop(_ count: Int) -> CGFloat {
            if let crease = room.crease { return crease.maxY + 4 }
            return lowest(count) + 12
        }

        // MARK: The camera

        /// What the closed iPhone Duo's camera takes of the large picture's
        /// top row, at the screen's left and right. It doesn't mirror.
        var camera: (left: CGFloat, right: CGFloat) {
            guard isDuo, shape == .upright else { return (0, 0) }
            return (room.left >= 60 ? 70 : 0, room.right >= 60 ? 70 : 0)
        }

        /// The open iPhone Duo's camera covers the end of the row of cards at
        /// the screen's right, so there's room to bring every one clear of it.
        var rowRoom: CGFloat { isDuo && shape == .side ? 70 : 0 }
    }
}
#endif
