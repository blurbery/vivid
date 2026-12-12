import SwiftUI

/// iPhone Duo support. Every Duo-specific layout and orientation change keys
/// off `isDuo`, so other iPhones, iPads and Apple TV keep their existing
/// behaviour. Three things first made for the Duo are shared: its detail
/// design with iPad (`usesDuoDetailDesign`), and its glass
/// (`usesPlatterGlass`) and minimised tab bar with every iPhone and iPad.
/// A later foldable that isn't listed here falls back to the
/// iPhone layout.
enum PhoneDuo {
    static let modelIdentifiers: Set<String> = ["iPhone19,4"]

    #if os(iOS)
    static let isDuo = modelIdentifiers.contains(AppHealthSystem.hardwareModel)
    #else
    static let isDuo = false
    #endif

    /// The glass first made for the Duo, shaded towards the platter behind
    /// its status icons with no colour tint and no rim, is the glass of every
    /// iPhone and iPad on iOS 26 and later. Earlier iOS has no Liquid Glass
    /// and keeps its material and rims; Apple TV keeps its own glass.
    static var usesPlatterGlass: Bool {
        #if os(iOS)
        if #available(iOS 26, *) { true } else { false }
        #else
        false
        #endif
    }

    /// The unfolded inner screen is 669 × 951 points. The cover screen, like
    /// every other iPhone, is under 500 points on its short side. Read this
    /// from the current window size: folding moves the scene between screens.
    static func isInnerScreen(_ size: CGSize) -> Bool {
        isDuo && min(size.width, size.height) > 600
    }

    /// The inner screen has a regular width in both orientations; the cover
    /// screen is compact like other iPhones. The size class follows a fold.
    static func usesWideLayout(_ horizontalSizeClass: UserInterfaceSizeClass?) -> Bool {
        isDuo && horizontalSizeClass == .regular
    }

    /// Page tab bars (For You, Search and Calendar) keep their portrait width
    /// on the inner screen, 669 points less the 16-point margins, instead of
    /// stretching across landscape.
    static func pageTabsMaxWidth(_ horizontalSizeClass: UserInterfaceSizeClass?) -> CGFloat {
        usesWideLayout(horizontalSizeClass) ? 669 - 2 * 16 : .infinity
    }


    /// The side tab bar and the X and back buttons are 50 points across, and
    /// page tabs moved to the bottom are 50 points tall: their segments fill
    /// it less 5 points of padding on each side.
    static let stripControlWidth: CGFloat = 50
    static let pageTabSegmentHeight: CGFloat = stripControlWidth - 2 * 5
    /// The platter behind the camera and status icons starts this far below
    /// the top of the screen. The side tab bar and page tabs moved to the
    /// bottom end the same distance above the bottom of the screen, so the
    /// strip looks even at both ends.
    static let statusPlatterInset: CGFloat = 20

    /// On the inner screen a detail page's actions, synopsis and selectors
    /// sit in one column this wide, centred under the title.
    static let detailColumnWidth: CGFloat = 560

    /// Detail pages and Home's spotlight keep the iPhone portrait design,
    /// with its parallax and artwork glass, at any width on the Duo, though
    /// its inner screen has a regular width like iPad. iPad copies it.
    @MainActor
    static func usesPhoneDetailLayout(_ horizontalSizeClass: UserInterfaceSizeClass?) -> Bool {
        horizontalSizeClass != .regular || usesDuoDetailDesign
    }

    /// iPad detail pages share the inner screen's detail switches, though
    /// their hero copies Apple TV. Detail code checks this rather than
    /// `isDuo`, so the Duo's status strip and other pages stay Duo-only.
    @MainActor
    static var usesDuoDetailDesign: Bool {
        #if os(iOS)
        isDuo || UIDevice.current.userInterfaceIdiom == .pad
        #else
        false
        #endif
    }

    /// The inner screen's centred detail column, also used on iPad.
    @MainActor
    static func usesWideDetailLayout(_ horizontalSizeClass: UserInterfaceSizeClass?) -> Bool {
        usesDuoDetailDesign && horizontalSizeClass == .regular
    }

    /// `GeometryProxy.size` excludes the safe area, so measure the window.
    static func isInnerScreen(_ geometry: GeometryProxy) -> Bool {
        let insets = geometry.safeAreaInsets
        return isInnerScreen(CGSize(
            width: geometry.size.width + insets.leading + insets.trailing,
            height: geometry.size.height + insets.top + insets.bottom
        ))
    }

    /// The status bar strip down one side of the cover screen, and of the
    /// inner screen in landscape.
    struct SideStrip: Equatable {
        let edge: HorizontalEdge
        let width: CGFloat
        let isInnerScreen: Bool
        /// Where controls start, 14 points under the status icons. The time
        /// and connectivity icons end about 100 points down on the inner
        /// screen and 146 on the cover, where the camera sits above them.
        var usualControlsTop: CGFloat { isInnerScreen ? 114 : 160 }
        /// Widgets added to the strip push the controls further down.
        @MainActor var controlsTop: CGFloat { usualControlsTop + DuoStatusArea.shared.growth }
    }

    @MainActor static func sideStrip(_ geometry: GeometryProxy) -> SideStrip? {
        guard let edge = sideBarEdge(geometry) else { return nil }
        return SideStrip(
            edge: edge,
            width: edge == .trailing ? geometry.safeAreaInsets.trailing : geometry.safeAreaInsets.leading,
            isInnerScreen: isOnInnerScreen(geometry)
        )
    }

    /// A small view, such as a page's top controls, can't tell the screen
    /// from its own size, so this checks the window as well.
    @MainActor private static func isOnInnerScreen(_ geometry: GeometryProxy) -> Bool {
        isInnerScreen(geometry) || windowSize.map(isInnerScreen) == true
    }

    /// The window's own bottom safe area, for the home indicator. Unlike a
    /// view's, it never includes the keyboard.
    @MainActor static var windowBottomInset: CGFloat {
        #if os(iOS)
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }?
            .keyWindow?.safeAreaInsets.bottom ?? 0
        #else
        0
        #endif
    }

    @MainActor private static var windowSize: CGSize? {
        #if os(iOS)
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }?
            .coordinateSpace.bounds.size
        #else
        nil
        #endif
    }

    /// Where a page's X or back button stands on the Duo: centred on the
    /// same line as the status icons, which iOS keeps 48 points in from the
    /// screen's edge, 14 points under the connectivity icon. That's in the
    /// side strip on the cover and in landscape, and the top corner on the
    /// inner screen in portrait, where the icons end about 62 points down.
    /// Widgets added to the status bar push it further down.
    struct ControlCorner: Equatable {
        let edge: HorizontalEdge
        let usualTop: CGFloat
        @MainActor var top: CGFloat { usualTop + DuoStatusArea.shared.growth }
        static let centreFromEdge: CGFloat = 48
    }

    @MainActor static func controlCorner(_ geometry: GeometryProxy) -> ControlCorner? {
        guard isDuo else { return nil }
        if let strip = sideStrip(geometry) {
            return ControlCorner(edge: strip.edge, usualTop: strip.usualControlsTop)
        }
        return isOnInnerScreen(geometry) ? ControlCorner(edge: .trailing, usualTop: 76) : nil
    }

    /// The cover screen, and the inner screen in landscape, put the status
    /// bar in a strip down one side. Vivid's tab bar stands in that strip.
    static func sideBarEdge(_ geometry: GeometryProxy) -> HorizontalEdge? {
        guard isDuo else { return nil }
        let insets = geometry.safeAreaInsets
        if insets.trailing >= 60 { return .trailing }
        if insets.leading >= 60 { return .leading }
        return nil
    }
}

extension View {
    /// Applies `transform` only on the iPhone Duo, so other devices keep the
    /// exact view they had. `isDuo` never changes while the app runs, so this
    /// never swaps a view's identity.
    @ViewBuilder
    func onDuo(@ViewBuilder _ transform: (Self) -> some View) -> some View {
        if PhoneDuo.isDuo {
            transform(self)
        } else {
            self
        }
    }

    /// Applies `transform` wherever detail pages use the Duo's design: on
    /// the Duo and on iPad. Neither changes while the app runs.
    @MainActor @ViewBuilder
    func onDuoDetail(@ViewBuilder _ transform: (Self) -> some View) -> some View {
        if PhoneDuo.usesDuoDetailDesign {
            transform(self)
        } else {
            self
        }
    }
}

/// The band iOS keeps clear at the top of the Duo's side strip, or of its top
/// corner in portrait, for the camera, the status icons and any widgets
/// added there. `DuoStatusAreaView` measures it on iOS 27.1.
@MainActor @Observable
final class DuoStatusArea {
    static let shared = DuoStatusArea()

    /// How much further down than usual the band ends. The strip's controls
    /// and tab bar move down by this much. Stays 0 when the band can't be
    /// read.
    private(set) var growth: CGFloat = 0

    func update(bandBottom: CGFloat, screen: CGSize) {
        guard PhoneDuo.isDuo else { return }
        // With just the time and connectivity icons the band ends 170 points
        // down on the cover, 120 in the inner screen's landscape strip and 82
        // in its portrait corner.
        let usualBottom: CGFloat = PhoneDuo.isInnerScreen(screen)
            ? (screen.width > screen.height ? 120 : 82)
            : 170
        let growth = max(0, (bandBottom - usualBottom).rounded())
        if growth != self.growth { self.growth = growth }
    }
}

extension EnvironmentValues {
    /// True while the tab bar sits in the Duo's side strip. For You and
    /// Search then move their page tabs into the free space at the bottom.
    @Entry var usesDuoSideTabBar = false
    /// The Duo's status bar strip beside the tab view and the pages it
    /// pushes.
    @Entry var duoSideStrip: PhoneDuo.SideStrip? = nil
    /// Where X and back buttons stand on the Duo, beside or under the status
    /// icons.
    @Entry var duoControlCorner: PhoneDuo.ControlCorner? = nil
    /// The open tab bar's length beside the Duo's side strip. A page's own
    /// tabs are capped to it there, so the two pills match while the bar is open.
    @Entry var duoTabBarLength: CGFloat? = nil
    /// Set by a page that hides its back button, so the strip shows none.
    @Entry var duoStripBackHidden = false
}
