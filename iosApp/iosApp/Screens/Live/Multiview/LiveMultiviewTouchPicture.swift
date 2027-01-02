#if os(iOS)
import SwiftUI
import UIKit

/// Where something stands while it moves. It's drawn at every step between two
/// places, so what's in it is laid out for where its picture is and not for
/// where that's going: a button at a picture's corner stays at the corner, a
/// corner's curve turns with it, and words grow with it.
///
/// The host moves the pictures on the same curve from the same turn, so the
/// two are in the same place at every frame.
struct LiveMultiviewTouchPlace<Content: View>: View, Animatable {
    var frame: CGRect
    var radius: CGFloat
    @ViewBuilder let content: (CGSize, CGFloat) -> Content

    typealias Edges = AnimatablePair<CGFloat, CGFloat>

    nonisolated var animatableData: AnimatablePair<AnimatablePair<Edges, Edges>, CGFloat> {
        get { AnimatablePair(AnimatablePair(Edges(frame.minX, frame.minY), Edges(frame.width, frame.height)), radius) }
        set {
            let place = newValue.first
            frame = CGRect(x: place.first.first, y: place.first.second, width: max(0, place.second.first), height: max(0, place.second.second))
            radius = max(0, newValue.second)
        }
    }

    var body: some View {
        content(frame.size, radius)
            .frame(width: frame.width, height: frame.height)
            .position(x: frame.midX, y: frame.midY)
    }
}

/// Puts a picture's layer in its place. A channel that was just added starts
/// where its card is and flies from there.
struct LiveMultiviewTouchStand<Content: View>: View {
    private let place: LiveMultiviewLayout.Place
    private let carried: CGSize
    private let motion: Animation?
    private let content: (CGSize, CGFloat) -> Content
    /// Kept as it was when this was made, as it's only for the start.
    @State private var from: LiveMultiviewLayout.Place?
    @State private var isThere: Bool

    init(_ place: LiveMultiviewLayout.Place, from: LiveMultiviewLayout.Place?, carried: CGSize, motion: Animation?,
         @ViewBuilder content: @escaping (CGSize, CGFloat) -> Content) {
        self.place = place
        self.carried = carried
        self.motion = motion
        self.content = content
        _from = State(initialValue: from)
        _isThere = State(initialValue: from == nil || motion == nil)
    }

    var body: some View {
        let now = isThere ? place : from ?? place
        LiveMultiviewTouchPlace(frame: now.frame, radius: now.cornerRadius, content: content)
            // As one thing: controls that come in on the way would otherwise
            // be where the offset ends, and not where it has got to.
            .geometryGroup()
            // By itself, as the host has it. What a finger carried goes back to
            // nothing just before the place changes, and two changes to one
            // animated value ease its first part twice.
            .offset(carried)
            .onAppear {
                guard !isThere else { return }
                withAnimation(motion) { isThere = true }
            }
    }
}

// MARK: - Over a picture

/// What lies over one picture: why it isn't there, the speaker, and over the
/// large one its controls.
struct LiveMultiviewTouchPicture: View {
    struct Look: Equatable {
        var isLarge: Bool
        var isStopped: Bool
        var showsControls: Bool
        /// The minus in its corner, which every picture has with the controls.
        var showsRemove = false
        var showsSpeaker: Bool
        /// A small one is over it, and letting go changes their places.
        var isTarget: Bool
        var isCarried: Bool
        /// The button that brings the channels back.
        var offersChannels: Bool
        /// It isn't the only one on, so it can go, and leaving says how.
        var hasOthers = false
        /// The closed iPhone Duo's camera, at the screen's left and right.
        var cameraLeft: CGFloat = 0
        var cameraRight: CGFloat = 0
    }

    let tile: LiveMultiviewTile
    let look: Look
    let size: CGSize
    let radius: CGFloat
    let logos: LiveChannelLogos
    let hand: LiveMultiviewTouchHand
    let act: (Act) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    enum Act { case backToGuide, close, channels, fullScreen, remove, startAgain }

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: radius, style: .continuous) }

    private var isClosed: Bool { if case .closed = tile.state { true } else { false } }

    var body: some View {
        ZStack {
            LiveMultiviewTouchSlot(tile: tile, size: size, logos: logos)
            // Only how each of these shows is animated here. With Reduce Motion
            // a picture's place changes at once, and they mustn't slide to it.
            Color.black.opacity(0.34)
                .animation(fade) { $0.opacity(look.showsControls && !isClosed ? 1 : 0) }
                .allowsHitTesting(false)
            speaker
            hand
            if look.isLarge || look.showsControls {
                controls
                    .animation(fade) { $0.opacity(look.showsControls ? 1 : 0) }
                    .allowsHitTesting(look.showsControls)
                    .accessibilityHidden(!look.showsControls)
                    .transition(.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.18).delay(reduceMotion ? 0 : 0.06)),
                                            removal: .opacity.animation(.easeOut(duration: 0.12))))
            }
            if look.hasOthers {
                remove
                    .animation(fade) { $0.opacity(look.showsRemove ? 1 : 0) }
                    .allowsHitTesting(look.showsRemove)
                    .accessibilityHidden(!look.showsRemove)
                    .transition(.opacity)
            }
            if look.isLarge, look.isStopped { play.transition(.opacity) }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(.white, lineWidth: 3)
                .animation(.easeOut(duration: 0.18)) { $0.opacity(look.isTarget ? 1 : 0) }
                .allowsHitTesting(false)
        }
        .background { if look.isCarried { shadow.transition(.opacity.animation(.easeOut(duration: 0.18))) } }
    }

    /// It lets the picture under a growing one go quickly, and comes in as
    /// that one nears its place.
    private var fade: Animation {
        look.showsControls ? .easeOut(duration: 0.18).delay(reduceMotion ? 0 : 0.06) : .easeOut(duration: 0.14)
    }

    /// Round the picture and not over it, as this is drawn in front of it.
    private var shadow: some View {
        shape.fill(.black)
            .shadow(color: .black.opacity(0.6), radius: 15, y: 12)
            .overlay { shape.fill(.black).blendMode(.destinationOut) }
            .compositingGroup()
            .allowsHitTesting(false)
    }

    // MARK: The speaker

    private var speaker: some View {
        // 12 points on the smallest pictures, and 16 from about 240 wide.
        let share = min(1, max(0, (size.width - 180) / 60))
        return Image(systemName: "speaker.wave.2.fill")
            .font(.system(size: 12 + 4 * share, weight: .semibold))
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.7), radius: 1.5, y: 1)
            .padding(.leading, 8 + 4 * share)
            .padding(.bottom, 8 + 3 * share)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .animation(.easeOut(duration: 0.18)) { $0.opacity(look.showsSpeaker ? 1 : 0) }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    // MARK: The controls

    /// Even ones on an iPhone have room for the buttons and no more.
    private var isCompact: Bool { size.width < 260 }
    private var inset: CGFloat { Self.inset(size) }
    private static func inset(_ size: CGSize) -> CGFloat { size.width < 260 ? 6 : 12 }

    private var controls: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                close
                LiveMultiviewTouchCaption(tile: tile)
                    .opacity(isClosed || isCompact ? 0 : 1)
                Spacer(minLength: look.hasOthers ? 44 : 0)
            }
            .modifier(LiveMultiviewTouchCamera(left: look.cameraLeft, right: look.cameraRight))
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                if look.offersChannels {
                    button("rectangle.grid.2x2", 17, .medium, LiveMultiviewText.channels) { act(.channels) }
                        .transition(.opacity)
                }
                if !isClosed {
                    button("arrow.down.left.and.arrow.up.right", 17, .medium, LiveMultiviewTouchRules.fullScreen) { act(.fullScreen) }
                }
            }
        }
        .padding(inset)
    }

    /// With others on it asks whether they come back, as Back does on Apple TV.
    @ViewBuilder
    private var close: some View {
        if look.hasOthers {
            Menu {
                Button { act(.backToGuide) } label: { Label { Text(verbatim: LiveMultiviewText.backToGuide) } icon: { Image(systemName: "list.bullet") } }
                Button { act(.close) } label: { Label { Text(verbatim: LiveMultiviewText.close) } icon: { Image(systemName: "xmark") } }
            } label: {
                symbol("xmark", 14, .semibold)
            }
            .menuStyle(.button)
            .buttonStyle(MobilePlayerGlassButtonStyle())
            .accessibilityLabel("Close")
        } else {
            button("xmark", 14, .semibold, LiveMultiviewText.backToGuide) { act(.backToGuide) }
        }
    }

    /// In the far corner from Close, and level with it on the large one.
    private var remove: some View {
        let side: CGFloat = size.width < 240 ? 22 : 28, corner: CGFloat = look.isLarge ? inset : 0
        return Button { act(.remove) } label: {
            Image(systemName: "minus")
                .font(.system(size: side * 0.46, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: side, height: side)
                .background(.black.opacity(0.5), in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Path(CGRect(x: 0, y: 0, width: 44, height: Self.removeReach(in: size, isLarge: look.isLarge))))
        }
        .buttonStyle(LivePhonePressStyle())
        .accessibilityLabel(Text(verbatim: LiveMultiviewTouchRules.remove + ", " + LiveMultiviewText.Words(tile.channel, tile.programme).title))
        .padding(corner)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .modifier(LiveMultiviewTouchCamera(left: look.cameraLeft, right: look.cameraRight))
    }

    /// How far down a tap is the minus's. The large one has Full Screen under
    /// it, which a small iPhone on its side leaves less than 44 points above.
    static func removeReach(in size: CGSize, isLarge: Bool) -> CGFloat {
        isLarge ? min(44, max(22, size.height - 2 * inset(size) - VividTheme.topBarIconHitSize)) : 44
    }

    /// Something outside Vivid stopped every picture. It starts them all.
    private var play: some View {
        Button { act(.startAgain) } label: {
            Image(systemName: "play.fill")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.white)
                .offset(x: 1.5)
                .frame(width: VividTheme.topBarIconHitSize, height: VividTheme.topBarIconHitSize)
        }
        .buttonStyle(MobilePlayerGlassButtonStyle(hitSize: VividTheme.topBarIconHitSize + 36))
        .accessibilityLabel("Play")
    }

    private func button(_ symbol: String, _ size: CGFloat, _ weight: Font.Weight, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { self.symbol(symbol, size, weight) }
            .buttonStyle(MobilePlayerGlassButtonStyle())
            .accessibilityLabel(Text(verbatim: label))
    }

    private func symbol(_ name: String, _ size: CGFloat, _ weight: Font.Weight) -> some View {
        Image(systemName: name)
            .font(.system(size: size, weight: weight))
            .foregroundStyle(.white)
            .frame(width: VividTheme.topBarIconHitSize, height: VividTheme.topBarIconHitSize)
    }
}

/// Room for a camera that stays at one side of the screen whichever way the
/// words run.
private struct LiveMultiviewTouchCamera: ViewModifier {
    let left: CGFloat
    let right: CGFloat
    @Environment(\.layoutDirection) private var direction

    func body(content: Content) -> some View {
        let isMirrored = direction == .rightToLeft
        content
            .padding(.leading, isMirrored ? right : left)
            .padding(.trailing, isMirrored ? left : right)
    }
}

/// The large picture's channel over what's on it, as the player has them.
private struct LiveMultiviewTouchCaption: View {
    let tile: LiveMultiviewTile

    var body: some View {
        let words = LiveMultiviewText.Words(tile.channel, tile.programme)
        VStack(alignment: .leading, spacing: 1) {
            if let name = words.name {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: name)
                        .vividFont(size: 11, weight: .semibold)
                        .foregroundStyle(.white.opacity(0.7))
                    if words.isLive { LiveMultiviewTouchLive(size: 11).layoutPriority(1) }
                }
            }
            Text(verbatim: words.title)
                .vividFont(size: 14, weight: .semibold)
                .foregroundStyle(.white)
        }
        .lineLimit(1)
        .shadow(color: .black.opacity(0.5), radius: 3, y: 1)
        // The picture never grows for larger text, and nor does its top row.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// "LIVE" in red beside a name, as Live's rows have it.
struct LiveMultiviewTouchLive: View {
    /// The name's.
    let size: CGFloat

    var body: some View {
        Text(verbatim: LiveEventText.live)
            .vividFont(size: size * 0.88, weight: .bold, relativeTo: VividTextStyle(size: size).relativeTo)
            .tracking(size * 0.035)
            .foregroundStyle(Color(uiColor: LiveEventText.tone))
            .lineLimit(1)
            .fixedSize()
    }
}

// MARK: - In place of a picture

/// What stands where a picture isn't: the channel's logo, and dots while it
/// opens or why it closed. One that's coming back keeps its last picture,
/// dimmed, under the dots. All of it is drawn for the size the place has now.
struct LiveMultiviewTouchSlot: View {
    let tile: LiveMultiviewTile
    let size: CGSize
    let logos: LiveChannelLogos
    @Environment(\.dynamicTypeSize) private var typeSize

    /// Live's tile over black.
    static let ground = Color(white: 0.087)

    var body: some View {
        ZStack {
            switch tile.state {
            case .playing: EmptyView()
            case .reconnecting:
                Color.black.opacity(0.6).transition(.opacity)
                dots.transition(.opacity)
            case .opening:
                Self.ground.transition(.opacity)
                VStack(spacing: size.height * 0.07) {
                    logo
                    dots
                }
                .transition(.opacity)
            case .closed(let reason):
                Self.ground.transition(.opacity)
                VStack(spacing: size.height * 0.07) {
                    logo
                    words(LiveMultiviewText.words(reason))
                }
                .transition(.opacity)
            }
        }
        .frame(width: size.width, height: size.height)
        .animation(.easeOut(duration: 0.3), value: tile.state)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var logo: some View {
        LiveMultiviewTouchLogo(address: tile.channel.logoURL, room: CGSize(width: 180, height: 110), logos: logos)
            .frame(width: size.width * 0.4, height: size.height * 0.28)
    }

    private var dots: some View {
        // 4.5 points across on a small picture, and 7 on a large one.
        VividLoadingDots(compact: true, dotDiameter: 4.5 + 2.5 * min(1, max(0, (size.width - 250) / 250)))
            .foregroundStyle(.white)
    }

    private func words(_ words: (why: String, action: String)) -> some View {
        // The place doesn't grow, so nor do they by much.
        let grown = min(1.25, VividTextStyle(size: 13).scaledSize(for: typeSize) / 13)
        let type = min(size.width >= 800 ? 16 : 15, max(9, size.width * 0.07)) * max(1, grown)
        return VStack(spacing: type * 0.3) {
            Text(verbatim: words.why)
                .font(.system(size: type, weight: .semibold))
                .foregroundStyle(.white.opacity(0.86))
                .lineLimit(2)
            Text(verbatim: words.action)
                .font(.system(size: type * 0.84, weight: .medium))
                .foregroundStyle(.white.opacity(0.56))
                .lineLimit(1)
        }
        .multilineTextAlignment(.center)
        .minimumScaleFactor(0.7)
        .padding(.horizontal, size.width * 0.05)
    }
}

/// A channel's logo, fitted to its place, or Live's faint symbol when it has
/// none. The place is empty while one is read.
struct LiveMultiviewTouchLogo: View {
    let address: String?
    /// What it's made ready for, in points. It's drawn to fit whatever it's
    /// given.
    let room: CGSize
    let logos: LiveChannelLogos
    @State private var image: UIImage?
    @State private var isMissing = false
    @Environment(\.displayScale) private var scale

    var body: some View {
        ZStack {
            if let image = image ?? ready {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: image.size.width, maxHeight: image.size.height)
            } else if isMissing {
                Image(systemName: LiveSidebarModel.librarySymbol)
                    .resizable()
                    .scaledToFit()
                    .fontWeight(.medium)
                    .foregroundStyle(.white.opacity(0.34))
                    .frame(maxWidth: 30, maxHeight: 24)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: address) {
            image = nil
            isMissing = false
            guard let address, !address.isEmpty else { return isMissing = true }
            let found = await logos.image(address, room: room, scale: scale)
            guard !Task.isCancelled else { return }
            image = found
            isMissing = found == nil
        }
    }

    /// One that was made ready before shows from the first frame.
    private var ready: UIImage? {
        if case .ready(let image) = logos.look(address, room: room, scale: scale) { image } else { nil }
    }
}
#endif
