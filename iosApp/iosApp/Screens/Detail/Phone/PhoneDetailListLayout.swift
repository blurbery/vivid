import SwiftUI

#if os(iOS)
/// Where the list page puts everything on this screen. The list has two
/// shapes: rows that open in place on phone-width screens, and rows beside a
/// panel on the iPhone Duo's inner screen and full-width iPad.
struct MobileDetailListMetrics: Equatable {
    enum Screen {
        /// Every other iPhone, and compact iPad windows.
        case phone
        case duoCover
        case duoInner
        case pad
    }

    var screen = Screen.phone
    /// The whole screen or window, safe areas included.
    var size = CGSize(width: 390, height: 844)
    var safeTop: CGFloat = 0
    /// The Duo's status strip.
    var stripEdge: HorizontalEdge?
    var stripWidth: CGFloat = 0
    /// Widgets push the content under the Duo's portrait status icons down.
    var statusGrowth: CGFloat = 0
    /// On an iPad of any window width, which can have a keyboard.
    var isPad = false
    /// iPhone movie and series pages have a glass title bar, which the tabs
    /// join. Everywhere else they stand on a soft edge of their own.
    var joinsTitleBar = false

    // MARK: Tabs

    var isPhoneWidth: Bool { screen == .phone || screen == .duoCover }
    var tabBarHeight: CGFloat { screen == .duoCover ? PhoneDuo.stripControlWidth : 44 }
    var tabPadding: CGFloat { screen == .duoCover ? 5 : 4 }

    /// From the top of the screen to the tabs once they have pinned: under
    /// the title bar on iPhone, on the header's line on the Duo's cover,
    /// level with the clock or under the status icons on its inner screen,
    /// and in the X's own row on iPad.
    var pin: CGFloat {
        switch screen {
        case .phone: safeTop + Self.titleBarHeight
        case .duoCover: PhoneDuo.HeaderLine.top
        case .duoInner: stripEdge == nil ? 86 + statusGrowth : 18
        case .pad: safeTop + 9
        }
    }

    /// Where content starts under the pinned tabs.
    var contentTop: CGFloat { pin + tabBarHeight + contentGap }

    var contentGap: CGFloat {
        switch screen {
        case .phone: 20
        case .duoCover: 12
        case .duoInner: 20
        case .pad: 24
        }
    }

    static let titleBarHeight = VividTheme.topBarIconHitSize + 18
    /// How much taller the title bar's glass gets to take the tabs in.
    var titleBarGrowth: CGFloat { tabBarHeight + 8 }

    // MARK: Margins

    private var margin: CGFloat { screen == .pad ? 44 : 16 }
    /// The Duo's status strip is kept clear all the way down the page, on
    /// whichever side it stands, so nothing moves as the list scrolls past it.
    var leading: CGFloat { margin + (stripEdge == .leading ? stripWidth : 0) }
    var trailing: CGFloat { margin + (stripEdge == .trailing ? stripWidth : 0) }

    var contentWidth: CGFloat { max(0, size.width - leading - trailing) }

    // MARK: Beside a panel

    /// Text at accessibility sizes needs the whole width, so rows open in
    /// place there on every screen, and in an iPad window too narrow for two
    /// columns.
    func isSplit(_ dynamicTypeSize: DynamicTypeSize) -> Bool {
        guard !dynamicTypeSize.isAccessibilitySize else { return false }
        switch screen {
        case .phone, .duoCover: return false
        case .duoInner: return true
        case .pad: return size.width >= 700
        }
    }

    var panelWidth: CGFloat {
        switch screen {
        case .pad: min(max(size.width * 0.399 + 11, 300), 560)
        // Landscape splits on the fold, with the gutter centred on it,
        // whichever side the strip is on.
        case .duoInner where stripEdge != nil: size.width / 2 - gutter / 2 - trailing
        default: 281
        }
    }

    var gutter: CGFloat {
        switch screen {
        case .pad: min(max(size.width * 0.063 - 23, 24), 64)
        case .duoInner where stripEdge != nil: 48
        default: 20
        }
    }

    /// Short names where five full ones don't fit.
    var usesShortTabNames: Bool { isPhoneWidth }

    @MainActor
    init(_ proxy: GeometryProxy, sizeClass: UserInterfaceSizeClass?, joinsTitleBar: Bool) {
        let insets = proxy.safeAreaInsets
        size = CGSize(width: proxy.size.width + insets.leading + insets.trailing,
                      height: proxy.size.height + insets.top + insets.bottom)
        safeTop = insets.top
        isPad = UIDevice.current.userInterfaceIdiom == .pad
        self.joinsTitleBar = joinsTitleBar
        if PhoneDuo.isDuo {
            let strip = PhoneDuo.sideStrip(proxy)
            screen = PhoneDuo.isInnerScreen(size) ? .duoInner : .duoCover
            stripEdge = strip?.edge
            stripWidth = strip?.width ?? 0
            statusGrowth = DuoStatusArea.shared.growth
        } else if isPad, sizeClass == .regular {
            screen = .pad
        }
    }

    init() {}
}

/// Scrolls a detail page for the list. The page's scroll view follows
/// `position`; the rest is measured as it changes and never redraws anything.
@Observable @MainActor
final class MobileDetailListScroller {
    var position = ScrollPosition()
    /// The page has reached the tabs, and they stay where they are.
    var isPinned = false
    @ObservationIgnored var offset: CGFloat = 0
    /// The top of the list's tabs in the page's content.
    @ObservationIgnored var tabsTop: CGFloat = 0

    /// Brings the tabs to where they pin.
    func scrollToTabs(pin: CGFloat) {
        position.scrollTo(y: max(0, tabsTop - pin))
    }

    /// Past the pin, a new tab or season starts at its own top. Above it,
    /// nothing moves.
    func startAtTop(pin: CGFloat) {
        guard offset > tabsTop - pin else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { scrollToTabs(pin: pin) }
    }
}

enum MobileDetailListSpace {
    /// The page's scroll view, whose top is the top of the screen.
    static let scroll = "phone-detail-scroll"
    /// Everything the scroll view scrolls.
    static let content = "phone-detail-list-content"
}

extension EnvironmentValues {
    @Entry var mobileDetailListMetrics = MobileDetailListMetrics()
}

extension View {
    /// Attach to a detail page's scroll view. With no scroller, as with the
    /// shelves, the page keeps the scroll view it had.
    @ViewBuilder
    func detailListScroll(_ scroller: MobileDetailListScroller?) -> some View {
        if let scroller {
            modifier(MobileDetailListScroll(scroller: scroller))
        } else {
            self
        }
    }

    /// Measures the screen for the list page. Attach it outside the page's
    /// own scroll view, which ignores the safe area.
    func measuresDetailList(isEnabled: Bool, joinsTitleBar: Bool) -> some View {
        modifier(MobileDetailListMeasure(isEnabled: isEnabled, joinsTitleBar: joinsTitleBar))
    }
}

private struct MobileDetailListScroll: ViewModifier {
    @Bindable var scroller: MobileDetailListScroller

    func body(content: Content) -> some View {
        content
            .scrollPosition($scroller.position)
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top
            } action: { _, offset in
                scroller.offset = offset
            }
    }
}

private struct MobileDetailListMeasure: ViewModifier {
    let isEnabled: Bool
    let joinsTitleBar: Bool

    @State private var metrics = MobileDetailListMetrics()
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    func body(content: Content) -> some View {
        content
            .environment(\.mobileDetailListMetrics, metrics)
            .background {
                if isEnabled {
                    GeometryReader { proxy in
                        Color.clear
                            .onChange(of: MobileDetailListMetrics(proxy, sizeClass: horizontalSizeClass, joinsTitleBar: joinsTitleBar),
                                      initial: true) { _, measured in
                                metrics = measured
                            }
                    }
                }
            }
    }
}
#endif
