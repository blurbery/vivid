import SwiftUI

#if !os(tvOS)
extension EnvironmentValues {
    /// The whole screen behind a detail cover, safe areas included. The iPad
    /// hero sizes itself from it; zero outside a cover.
    @Entry var detailViewportSize: CGSize = .zero
}

/// How far a detail page has scrolled, for the glass title bar. Small
/// movements near the top count as unscrolled, and the value stops growing
/// once the bar is fully shown.
@Observable @MainActor
final class PhoneDetailScrollState {
    private(set) var offset: CGFloat = 0
    @ObservationIgnored private var preparedContentId: String?

    init() {}

    func update(_ rawOffset: CGFloat) {
        let clamped = min(max(rawOffset, 0), MobileScrollChromeMetrics.maximumOffset)
        let value = clamped <= MobileScrollChromeMetrics.restingOffset ? 0 : clamped
        guard abs(value - offset) >= 0.5 else { return }
        offset = value
    }

    /// A new title starts unscrolled. Coming back to the same title, from a
    /// person or a nested page, keeps the bar as it was.
    func prepare(for contentId: String) {
        guard contentId != preparedContentId else { return }
        preparedContentId = contentId
        offset = 0
    }
}

enum MobileScrollChromeMetrics {
    static let restingOffset: CGFloat = 150
    static let maximumOffset: CGFloat = 480

    /// The offset a page reports for its scroll geometry.
    static func reportedOffset(contentOffset: CGFloat, topInset: CGFloat) -> CGFloat {
        let raw = max(0, contentOffset + topInset)
        return raw <= restingOffset ? 0 : min(raw, maximumOffset)
    }

    static func smoothstep(_ value: CGFloat, from lower: CGFloat, to upper: CGFloat) -> CGFloat {
        let progress = min(max((value - lower) / (upper - lower), 0), 1)
        return progress * progress * (3 - 2 * progress)
    }
}

extension View {
    /// Reports a detail page's scroll position to its title bar.
    func reportsDetailScroll(to state: PhoneDetailScrollState) -> some View {
        onScrollGeometryChange(for: CGFloat.self) { geometry in
            MobileScrollChromeMetrics.reportedOffset(
                contentOffset: geometry.contentOffset.y,
                topInset: geometry.contentInsets.top
            )
        } action: { _, offset in
            state.update(offset)
        }
    }
}
#endif

#if os(iOS)
/// The close or back control over a detail page, and on iPhone the glass
/// bar and title that fade in as the page scrolls. On the Duo the control
/// moves beside the status icons and the bar stays off. A page can add one
/// more control, which stands opposite the close or back control: top
/// trailing on iPhone and iPad, and next to it on the Duo.
struct PhoneDetailTopChrome<Accessory: View>: View {
    let title: String
    let isScrollGlassEnabled: Bool
    /// The page draws the bar's glass itself (`MobileTitleBarGlass`), to put
    /// its tabs on it. The bar's title and controls stay here.
    let pageDrawsGlass: Bool
    let scrollState: PhoneDetailScrollState
    let leadingSystemName: String?
    let leadingAccessibilityLabel: String?
    let onLeadingTap: () -> Void
    let accessory: Accessory

    @State private var sideStrip: PhoneDuo.SideStrip?
    @State private var controlCorner: PhoneDuo.ControlCorner?
    /// How wide the page's own control is now, so the title keeps clear.
    @State private var accessoryWidth: CGFloat = 0
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    init(
        title: String,
        isScrollGlassEnabled: Bool,
        pageDrawsGlass: Bool = false,
        scrollState: PhoneDetailScrollState,
        leadingSystemName: String?,
        leadingAccessibilityLabel: String?,
        onLeadingTap: @escaping () -> Void,
        @ViewBuilder accessory: () -> Accessory
    ) {
        self.title = title
        self.isScrollGlassEnabled = isScrollGlassEnabled
        self.pageDrawsGlass = pageDrawsGlass
        self.scrollState = scrollState
        self.leadingSystemName = leadingSystemName
        self.leadingAccessibilityLabel = leadingAccessibilityLabel
        self.onLeadingTap = onLeadingTap
        self.accessory = accessory()
    }

    private var showsScrollGlass: Bool {
        isScrollGlassEnabled && sideStrip == nil && controlCorner == nil
    }

    var body: some View {
        // The body never reads the scroll offset: only the small fade views
        // below do, so the layout, glass and button stay put while scrolling.
        let glassShown = showsScrollGlass
        ZStack(alignment: .top) {
            if glassShown {
                if !pageDrawsGlass {
                    MobileScrollFade(scrollState: scrollState, curve: .strip) {
                        MobileChromeGlassStrip(reduceTransparency: reduceTransparency)
                            .equatable()
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
                MobileScrollFade(scrollState: scrollState, curve: .title) {
                    scrollTitle
                }
                .allowsHitTesting(false)
            }
            HStack {
                if let leadingSystemName, controlCorner == nil {
                    control(systemName: leadingSystemName, glassShown: glassShown)
                }
                Spacer(minLength: 20)
            }
            .padding(.leading, 9)
            .padding(.trailing, 18)
            .padding(.top, 9)
            if let corner = controlCorner, let leadingSystemName {
                control(systemName: leadingSystemName, glassShown: glassShown, size: PhoneDuo.stripControlWidth)
                    .frame(width: 2 * corner.inset)
                    .padding(.top, corner.top)
                    .frame(
                        maxWidth: .infinity,
                        maxHeight: .infinity,
                        alignment: corner.edge == .trailing ? .topTrailing : .topLeading
                    )
                    .ignoresSafeArea()
            }
            // Pages without a control of their own keep the chrome they had.
            if Accessory.self != EmptyView.self {
                accessoryLayer(glassShown: glassShown)
            }
        }
        .onDuo { chrome in
            // Measured within the safe area, so the proxy reports the insets
            // the Duo's side strip shows up in.
            chrome.background {
                GeometryReader { proxy in
                    Color.clear
                        .onChange(of: MobileChromeGeometry(proxy), initial: true) {
                            measureDuoPlacement(proxy)
                        }
                }
            }
        }
        .zIndex(20)
    }

    private func measureDuoPlacement(_ proxy: GeometryProxy) {
        let strip = PhoneDuo.sideStrip(proxy)
        let corner = PhoneDuo.controlCorner(proxy)
        if strip != sideStrip { sideStrip = strip }
        if corner != controlCorner { controlCorner = corner }
    }

    private var scrollTitle: some View {
        Text(verbatim: title)
            .vividFont(size: 17, weight: .semibold)
            .foregroundStyle(.white)
            .lineLimit(1)
            .minimumScaleFactor(0.82)
            // Clear of the controls at both ends, however wide the page's
            // own control has grown.
            .padding(.horizontal, max(96, accessoryWidth + Self.edgeInset + 8))
            .frame(maxWidth: .infinity, minHeight: VividTheme.topBarIconHitSize)
            .padding(.top, 9)
    }

    /// From the screen's edge to the close or back control, and to the
    /// page's own control opposite it.
    private static var edgeInset: CGFloat { 9 }

    /// The page's own control. One view in every placement, so a fold, a
    /// turn or a resized window moves it and an open menu or sheet stays
    /// open. On iPhone and iPad it stands in the top trailing corner, as far
    /// in as the close or back control is from its own. On the Duo it takes
    /// the place Search gives its My Requests shortcut: under that control in
    /// the side strip, moving down with it as the status area grows, and
    /// beside it in portrait, where the status icons have the far corner.
    private func accessoryLayer(glassShown: Bool) -> some View {
        let corner = controlCorner
        let inStrip = corner?.followsStatusArea == true
        let size = corner == nil ? VividTheme.topBarIconHitSize : PhoneDuo.stripControlWidth
        let step = PhoneDuo.stripControlWidth + PhoneDuo.ControlCorner.buttonSpacing
        let edge: HorizontalEdge = corner?.edge ?? .trailing
        let sideInset: CGFloat = corner.map { inStrip ? 0 : $0.inset + step - size / 2 } ?? Self.edgeInset
        let top: CGFloat = corner.map { $0.top + (inStrip ? step : 0) } ?? 9
        // In a stack of its own, so the chrome measures and places one view
        // whether or not the page has its control yet.
        return ZStack { accessory }
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.width
            } action: { width in
                if abs(width - accessoryWidth) > 0.5 { accessoryWidth = width }
            }
            .environment(\.mobileChromeControl, MobileChromeControlContext(
                size: size,
                edge: edge,
                widens: !inStrip,
                scrollState: scrollState,
                fadesGlass: glassShown
            ))
            // Centred on the status icons' line in the strip, like the
            // control above it.
            .frame(width: inStrip ? corner.map { 2 * $0.inset } : nil)
            .padding(edge == .trailing ? .trailing : .leading, sideInset)
            .padding(.top, top)
            .frame(
                maxWidth: .infinity,
                maxHeight: corner == nil ? nil : .infinity,
                alignment: edge == .trailing ? .topTrailing : .topLeading
            )
            .ignoresSafeArea(.all, edges: corner == nil ? [] : .all)
    }

    /// The close or back button. On the Duo, where it stands under the
    /// status icons, it is the strip controls' 50-point circle.
    private func control(systemName: String, glassShown: Bool, size: CGFloat = VividTheme.topBarIconHitSize) -> some View {
        Button(action: onLeadingTap) {
            ZStack {
                // The glass fades out as the bar fades in, and only then.
                MobileScrollFade(scrollState: scrollState, curve: glassShown ? .controlGlass : nil) {
                    MobileChromeGlassCircle(size: size)
                        .equatable()
                }
                Image(systemName: systemName)
                    .font(.system(size: systemName == "chevron.left" ? 17 : 16, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .frame(width: size, height: size)
            .contentShape(Circle())
        }
        .plainOrDuoPressButtonStyle()
        .accessibilityLabel(leadingAccessibilityLabel ?? String(localized: "Back"))
    }
}

extension PhoneDetailTopChrome where Accessory == EmptyView {
    init(
        title: String,
        isScrollGlassEnabled: Bool,
        scrollState: PhoneDetailScrollState,
        leadingSystemName: String?,
        leadingAccessibilityLabel: String?,
        onLeadingTap: @escaping () -> Void
    ) {
        self.init(
            title: title,
            isScrollGlassEnabled: isScrollGlassEnabled,
            scrollState: scrollState,
            leadingSystemName: leadingSystemName,
            leadingAccessibilityLabel: leadingAccessibilityLabel,
            onLeadingTap: onLeadingTap,
            accessory: { EmptyView() }
        )
    }
}

/// What a page's own control in the top chrome matches the close or back
/// control with.
struct MobileChromeControlContext: Equatable {
    /// The control's height, and its width while it is a circle: the close
    /// or back control's 44 points, or its 50 on the Duo.
    let size: CGFloat
    /// The side of the screen the control stands by. It widens, and shows
    /// its messages, away from that side.
    let edge: HorizontalEdge
    /// False in the Duo's side strip, which is only a little wider than the
    /// circle: there the control stays a circle.
    fileprivate(set) var widens: Bool
    /// True for a control inside a `MobileChromePill`, which draws the glass.
    fileprivate(set) var isInPill = false
    fileprivate let scrollState: PhoneDetailScrollState
    /// True on iPhone, where the glass fades out as the title bar fades in.
    fileprivate let fadesGlass: Bool

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.size == rhs.size && lhs.edge == rhs.edge && lhs.widens == rhs.widens && lhs.isInPill == rhs.isInPill
            && lhs.fadesGlass == rhs.fadesGlass && lhs.scrollState === rhs.scrollState
    }
}

extension EnvironmentValues {
    /// Set for the control a detail page adds to its top chrome.
    @Entry var mobileChromeControl: MobileChromeControlContext? = nil
}

/// The face of a page's own control in the top chrome: its glyph on the
/// close or back control's glass, at that control's size, and fading with
/// the scroll exactly as it does. Content wider than the circle makes it a
/// capsule of the same height.
struct MobileChromeControlFace<Content: View>: View {
    @ViewBuilder let content: Content

    @Environment(\.mobileChromeControl) private var context

    var body: some View {
        let size = context?.size ?? VividTheme.topBarIconHitSize
        content
            .frame(minWidth: size)
            .frame(height: size)
            .background {
                if let context, !context.isInPill {
                    MobileScrollFade(scrollState: context.scrollState, curve: context.fadesGlass ? .controlGlass : nil) {
                        MobileChromeGlassCapsule()
                            .equatable()
                    }
                }
            }
            // Neighbours in a pill meet, with no dead corners between them.
            .contentShape(context?.isInPill == true ? AnyShape(Rectangle()) : AnyShape(Capsule()))
            // A long press lifts the control in its own shape.
            .contentShape(.contextMenuPreview, Capsule())
    }
}

/// Two controls in the top chrome on one piece of glass, at the close or
/// back control's size each. `anchor` keeps the end by the screen's edge, or
/// the top of the pill standing in the Duo's side strip, so it never moves
/// when `other` goes. Neither control widens in here.
struct MobileChromePill<Anchor: View, Other: View>: View {
    @ViewBuilder let anchor: Anchor
    @ViewBuilder let other: Other

    @Environment(\.mobileChromeControl) private var context

    /// The strip is only a little wider than one control.
    private var stands: Bool { context?.widens == false }

    var body: some View {
        // One layout in every placement, so a fold or a turn moves the
        // controls and an open menu or sheet stays open.
        MobileChromePillLayout(isVertical: stands, anchorIsFirst: stands || context?.edge == .leading) {
            anchor
            other
        }
        .environment(\.mobileChromeControl, context.map { context in
            var inner = context
            inner.widens = false
            inner.isInPill = true
            return inner
        })
        .background {
            if let context {
                MobileScrollFade(scrollState: context.scrollState, curve: context.fadesGlass ? .controlGlass : nil) {
                    MobileChromeGlassCapsule()
                        .equatable()
                }
            }
        }
    }
}

/// Its two views end to end, touching. One without a size takes no room.
struct MobileChromePillLayout: Layout {
    let isVertical: Bool
    let anchorIsFirst: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let widths = sizes.map(\.width), heights = sizes.map(\.height)
        return isVertical
            ? CGSize(width: widths.max() ?? 0, height: heights.reduce(0, +))
            : CGSize(width: widths.reduce(0, +), height: heights.max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var point = bounds.origin
        for subview in anchorIsFirst ? Array(subviews) : subviews.reversed() {
            let size = subview.sizeThatFits(.unspecified)
            subview.place(at: point, anchor: .topLeading, proposal: ProposedViewSize(size))
            if isVertical { point.y += size.height } else { point.x += size.width }
        }
    }
}

/// How the chrome's parts fade with the scroll offset.
private enum MobileChromeFade {
    case strip, title, controlGlass

    func opacity(at offset: CGFloat) -> CGFloat {
        switch self {
        case .strip:
            MobileScrollChromeMetrics.smoothstep(offset, from: 200, to: 360)
        case .title:
            MobileScrollChromeMetrics.smoothstep(offset, from: 400, to: 480)
        case .controlGlass:
            1 - MobileScrollChromeMetrics.smoothstep(offset, from: 150, to: 260)
        }
    }
}

/// The only part of the chrome that reads the scroll offset. It sets its
/// content's opacity, and hides the title from VoiceOver while it's faint.
/// With no curve it stays opaque and doesn't follow the scroll at all.
private struct MobileScrollFade<Content: View>: View {
    let scrollState: PhoneDetailScrollState
    let curve: MobileChromeFade?
    @ViewBuilder let content: Content

    var body: some View {
        let opacity = curve.map { $0.opacity(at: scrollState.offset) } ?? 1
        content
            .opacity(opacity)
            .accessibilityHidden(curve == .title && opacity < 0.5)
    }
}

/// The bar's 62 points, reaching up through the status bar.
private struct MobileChromeGlassStrip: View, Equatable {
    let reduceTransparency: Bool

    var body: some View {
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: VividTheme.topBarIconHitSize + 18)
            .background(alignment: .bottom) {
                MobileTitleBarFill(reduceTransparency: reduceTransparency).ignoresSafeArea(edges: .top)
            }
    }
}

private struct MobileTitleBarFill: View {
    let reduceTransparency: Bool

    var body: some View {
        if reduceTransparency {
            Color(white: 0.16).opacity(0.98)
        } else {
            Color.clear
                .vividGlass(in: Rectangle(), tint: .black.opacity(0.10))
                .overlay(Color.white.opacity(0.025))
        }
    }
}

/// The title bar's glass, for a page that draws it under its own tabs. It
/// fades in with the scroll as the bar's does.
struct MobileTitleBarGlass: View {
    let scrollState: PhoneDetailScrollState
    /// From the top of the screen.
    let height: CGFloat

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        MobileScrollFade(scrollState: scrollState, curve: .strip) {
            MobileTitleBarFill(reduceTransparency: reduceTransparency)
                .frame(height: height)
        }
        .accessibilityHidden(true)
    }
}

/// The close or back control's own glass circle.
private struct MobileChromeGlassCircle: View, Equatable {
    let size: CGFloat

    var body: some View {
        Color.clear
            .frame(width: size, height: size)
            .vividGlass(in: Circle(), interactive: true)
    }
}

/// The same glass behind a page's own control, at whatever width it has.
private struct MobileChromeGlassCapsule: View, Equatable {
    var body: some View {
        Color.clear
            .vividGlass(in: Capsule(), interactive: true)
    }
}

/// What the Duo placement depends on, so it is measured again only when
/// the chrome's size or insets change.
private struct MobileChromeGeometry: Equatable {
    let size: CGSize
    let insets: EdgeInsets

    init(_ proxy: GeometryProxy) {
        size = proxy.size
        insets = proxy.safeAreaInsets
    }
}
#endif
