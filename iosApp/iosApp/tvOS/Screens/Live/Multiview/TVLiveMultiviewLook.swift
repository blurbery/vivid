#if os(tvOS)
import SwiftUI

/// What's drawn on one of the pictures: the ring, the speaker, and what stands
/// there while there's no picture. It belongs to the picture and not to its
/// place, so it goes with it through a swap.
///
/// Every fade in it is of its opacity alone. With `animation(_:value:)` whatever
/// else changed in the same moment would go by the fade's time as well, and a
/// swap changes where the ring is and whether it shows together.
struct TVLiveMultiviewLook: View {
    let tile: LiveMultiviewTile
    let isLarge: Bool
    let size: CGSize
    let cornerRadius: CGFloat
    let isLit: Bool
    let showsSound: Bool
    /// Something outside Vivid stopped them all.
    let showsPlay: Bool
    /// Under the one that fills the screen.
    let isHidden: Bool
    /// The app's own, for the words. The look itself is laid out left to right,
    /// as the pictures' places are.
    let direction: LayoutDirection
    let onClosed: (LiveMultiviewTile.Reason) -> Void

    /// What stood here before the picture came, until it has faded.
    @State private var stood = LiveMultiviewTile.State.opening

    /// From the picture's edge to the ring's outer edge: 5 clear and 4 thick.
    static let ring: CGFloat = 9
    private static let ground = Color(red: 22 / 255, green: 22 / 255, blue: 24 / 255)
    static let logos = LiveChannelLogos(ground: LivePlaylistGuideCell.Tile.ground)

    private static let slowFade = Animation.easeOut(duration: 0.3)

    private var hasPicture: Bool { tile.state == .playing || tile.state == .reconnecting }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            ZStack {
                shape.fill(Self.ground).animation(Self.slowFade) { $0.opacity(hasPicture ? 0 : 1) }
                // The last picture stays, darker, until it's back.
                shape.fill(Color.black).animation(Self.slowFade) { $0.opacity(tile.state == .reconnecting ? 0.6 : 0) }
                inPlace.animation(Self.slowFade) { $0.opacity(tile.state == .playing ? 0 : 1) }
            }
            Image(systemName: "play.fill")
                .font(.system(size: 84, weight: .semibold))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.6), radius: 12, y: 2)
                .animation(LiveMultiviewTVScreen.fade) { $0.opacity(showsPlay ? 1 : 0) }
            sound
            RoundedRectangle(cornerRadius: cornerRadius + Self.ring, style: .continuous)
                .strokeBorder(Color.white, lineWidth: 4)
                .padding(-Self.ring)
                .animation(LiveMultiviewTVScreen.fade) { $0.opacity(isLit ? 1 : 0) }
        }
        .frame(width: size.width, height: size.height)
        .animation(.easeOut(duration: 0.2)) { $0.opacity(isHidden ? 0 : 1) }
        .task(id: tile.state) {
            if tile.state == .playing { try? await Task.sleep(for: .milliseconds(350)) }
            if !Task.isCancelled { stood = tile.state }
        }
        .onChange(of: tile.state) { _, state in
            if case .closed(let reason) = state { onClosed(reason) }
        }
    }

    /// The logo with the dots or the reason, and a small one's at three
    /// quarters of the large one's size. It's scaled, so it grows and shrinks
    /// with the picture and never jumps.
    private var inPlace: some View {
        let scale: CGFloat = isLarge ? 1 : 0.75, state = tile.state == .playing ? stood : tile.state
        return VStack(spacing: size.height / scale * 0.08) {
            if state != .playing, state != .reconnecting {
                TVLiveChannelLogo(address: tile.channel.logoURL, logos: Self.logos, room: CGSize(width: 420, height: 190), isLoadingEnabled: true)
                    .scaleEffect(size.height / scale * 0.3 / 190)
                    .frame(height: size.height / scale * 0.3)
            }
            switch state {
            case .opening, .reconnecting: VividLoadingDots(dotDiameter: 12).foregroundStyle(.white)
            case .closed(let reason): words(reason)
            case .playing: EmptyView()
            }
        }
        .frame(width: size.width / scale, height: size.height / scale)
        .scaleEffect(scale)
        .frame(width: size.width, height: size.height)
    }

    private func words(_ reason: LiveMultiviewTile.Reason) -> some View {
        let words = LiveMultiviewText.words(reason)
        return VStack(spacing: 10) {
            Text(verbatim: words.why).font(.system(size: 32, weight: .semibold)).foregroundStyle(.white.opacity(0.86))
            Text(verbatim: words.action).font(.system(size: 27, weight: .medium)).foregroundStyle(.white.opacity(isLit ? 1 : 0.56))
        }
        .multilineTextAlignment(.center)
        .lineLimit(2)
        .minimumScaleFactor(0.7)
        // The words take another line at once as their place changes. Moving
        // there one by one, they'd cross each other.
        .transaction { $0.animation = nil }
        .padding(.horizontal, size.width * 0.06)
        .environment(\.layoutDirection, direction)
    }

    /// 28 points on the large one and 22 on a small one, in the corner the app
    /// reads from.
    private var sound: some View {
        let isMirrored = direction == .rightToLeft
        return Image(systemName: "speaker.wave.2.fill")
            .font(.system(size: 28, weight: .semibold))
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.7), radius: 3, y: 1)
            .fixedSize()
            .scaleEffect(x: isMirrored ? -1 : 1)
            .scaleEffect(isLarge ? 1 : 22 / 28, anchor: isMirrored ? .bottomTrailing : .bottomLeading)
            .padding(isMirrored ? .trailing : .leading, isLarge ? 26 : 20)
            .padding(.bottom, isLarge ? 24 : 18)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: isMirrored ? .bottomTrailing : .bottomLeading)
            .animation(LiveMultiviewTVScreen.fade) { $0.opacity(showsSound ? 1 : 0) }
    }
}

/// Keeps what's drawn on a picture off the others. The pictures are all under
/// these layers, so without it the ring of the one that's shrinking would show
/// over the one growing in front of it. Where the others are moves with them.
struct TVLiveMultiviewCut: Shape {
    /// The large one, and the one that's growing into its place: nothing is
    /// over it.
    var isInFront: Bool
    var others: Rects

    var animatableData: Rects {
        get { others }
        set { others = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let whole = rect.insetBy(dx: -TVLiveMultiviewLook.ring, dy: -TVLiveMultiviewLook.ring)
        var path = Path(whole)
        guard !isInFront else { return path }
        for other in others.all where other.intersects(whole) { path = path.subtracting(Path(roundedRect: other, cornerRadius: 20, style: .continuous)) }
        return path
    }

    /// Four rectangles that can be part of the way between two places.
    struct Rects: VectorArithmetic, Sendable {
        private var numbers: [Double]

        static let zero = Rects(numbers: Array(repeating: 0, count: 16))
        /// None of them anywhere near the screen.
        static let away = Rects(numbers: (0..<4).flatMap { _ in [6000.0, 6000.0, 0.0, 0.0] })

        var all: [CGRect] {
            (0..<4).map { CGRect(x: numbers[$0 * 4], y: numbers[$0 * 4 + 1], width: numbers[$0 * 4 + 2], height: numbers[$0 * 4 + 3]) }
        }

        mutating func set(_ slot: Int, to rect: CGRect) {
            guard (0..<4).contains(slot) else { return }
            numbers.replaceSubrange(slot * 4..<slot * 4 + 4, with: [rect.minX, rect.minY, rect.width, rect.height].map(Double.init))
        }

        static func + (lhs: Rects, rhs: Rects) -> Rects { Rects(numbers: zip(lhs.numbers, rhs.numbers).map(+)) }
        static func - (lhs: Rects, rhs: Rects) -> Rects { Rects(numbers: zip(lhs.numbers, rhs.numbers).map(-)) }
        mutating func scale(by rhs: Double) { numbers = numbers.map { $0 * rhs } }
        var magnitudeSquared: Double { numbers.reduce(0) { $0 + $1 * $1 } }
    }
}

/// The name of the picture with the ring, and the button for the channels,
/// under the pictures while they're being watched.
struct TVLiveMultiviewCaption: View {
    let words: LiveMultiviewText.Words?
    let isShown: Bool
    /// The remote is on the button.
    let isLit: Bool
    let top: CGFloat

    /// Over the lowest pictures, where they reach down behind it, it's clear of
    /// their speaker.
    static func top(isOverPictures: Bool) -> CGFloat { isOverPictures ? 935 : 961 }

    var body: some View {
        HStack(spacing: 24) {
            ZStack(alignment: .leading) {
                if let words {
                    name(words).id(words.title + (words.name ?? "")).transition(.opacity)
                }
            }
            .animation(LiveMultiviewTVScreen.fade, value: words)
            Spacer(minLength: 0)
            Image(systemName: "rectangle.grid.2x2")
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(isLit ? .black : .white)
                .frame(width: 52, height: 52)
                .background(isLit ? Color.white : Color.white.opacity(0.10), in: Circle())
                .overlay { Circle().strokeBorder(.white.opacity(isLit ? 0 : 0.3), lineWidth: 1) }
                .animation(LiveMultiviewTVScreen.fade, value: isLit)
        }
        .frame(height: 72)
        .padding(.horizontal, 80)
        .padding(.top, top)
        .opacity(isShown ? 1 : 0)
        .animation(LiveMultiviewTVScreen.fade, value: isShown)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func name(_ words: LiveMultiviewText.Words) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if let name = words.name {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(verbatim: name).font(.system(size: 20, weight: .medium)).foregroundStyle(.white.opacity(0.65))
                    if words.isLive { TVLiveMultiviewMark(size: 20) }
                }
            }
            Text(verbatim: words.title).font(.system(size: 36, weight: .semibold)).foregroundStyle(.white)
        }
        .lineLimit(1)
    }
}

/// "LIVE" in red beside a name of `size`, as Live's guide has it.
struct TVLiveMultiviewMark: View {
    let size: CGFloat

    var body: some View {
        let size = (size * 0.88).rounded()
        Text(verbatim: LiveEventText.live)
            .font(.system(size: size, weight: .bold))
            .kerning(size * 0.04)
            .foregroundStyle(Color(uiColor: LiveEventText.tone))
            .fixedSize()
    }
}
#endif
