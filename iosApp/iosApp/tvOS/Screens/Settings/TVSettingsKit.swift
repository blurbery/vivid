#if os(tvOS)
import SwiftUI

/// Apple TV Settings draws every design value 25% larger, so rows and text
/// read comfortably from across the room.
enum TVSettingsLayout {
    static let scale: CGFloat = 1.25
    static let contentWidth: CGFloat = scaled(812)
    static let pageWidth: CGFloat = contentWidth + scaled(48)

    static func scaled(_ value: CGFloat) -> CGFloat {
        (value * scale).rounded()
    }
}

extension Font {
    /// The system font at a settings design size.
    static func tvSettings(_ size: CGFloat, weight: Font.Weight? = nil, design: Font.Design? = nil) -> Font {
        .system(size: TVSettingsLayout.scaled(size), weight: weight, design: design)
    }
}

enum TVSettingsPalette {
    static let iconFill = Color.white.opacity(0.06)
    static let groupFill = Color(hex: "#1C1C1E")
    static let separator = Color.white.opacity(0.08)
    static let sectionText = Color(white: 0.68)
    static let ink = Color(red: 237 / 255, green: 237 / 255, blue: 237 / 255)
}

private struct JoinedRowsKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Set by a group for its rows, which then drop their own corners and
    /// draw a separator instead.
    fileprivate var tvSettingsJoinedRows: Bool {
        get { self[JoinedRowsKey.self] }
        set { self[JoinedRowsKey.self] = newValue }
    }
}

/// The inset line under a joined row.
private struct RowSeparator: View {
    var body: some View {
        Rectangle()
            .fill(TVSettingsPalette.separator)
            .frame(height: 1)
            .padding(.leading, TVSettingsLayout.scaled(24))
    }
}

// MARK: - Page

/// The symbol in a Settings page header's tile, as on iPhone and iPad.
enum TVSettingsHeaderIcon {
    case symbol(String)
    case asset(String)
}

struct TVSettingsPageHeader<Actions: View>: View {
    private let title: Text
    private let subtitle: Text?
    private let actions: () -> Actions
    private var icon: TVSettingsHeaderIcon?

    init(title: Text, subtitle: Text? = nil, @ViewBuilder actions: @escaping () -> Actions) {
        self.title = title
        self.subtitle = subtitle
        self.actions = actions
    }

    init(title: LocalizedStringKey, subtitle: LocalizedStringKey? = nil, @ViewBuilder actions: @escaping () -> Actions) {
        self.init(title: Text(title), subtitle: subtitle.map { Text($0) }, actions: actions)
    }

    /// Shows the page's symbol in a tile before the title.
    func icon(_ icon: TVSettingsHeaderIcon?) -> Self {
        var header = self
        header.icon = icon
        return header
    }

    var body: some View {
        HStack(spacing: TVSettingsLayout.scaled(24)) {
            if let icon { iconTile(icon) }
            VStack(alignment: .leading, spacing: TVSettingsLayout.scaled(8)) {
                title
                    .font(.tvSettings(40, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                if let subtitle {
                    subtitle
                        .font(.tvSettings(20))
                        .foregroundStyle(.white.opacity(0.68))
                }
            }
            Spacer(minLength: 0)
            actions()
        }
        .padding(.horizontal, TVSettingsLayout.scaled(24))
        .padding(.vertical, TVSettingsLayout.scaled(8))
    }

    /// The iPhone header's tile at Apple TV scale.
    private func iconTile(_ icon: TVSettingsHeaderIcon) -> some View {
        let shape = RoundedRectangle(cornerRadius: TVSettingsLayout.scaled(16), style: .continuous)
        return Group {
            switch icon {
            case .symbol(let name):
                Image(systemName: name)
                    .font(.tvSettings(30, weight: .medium))
            case .asset(let name):
                Image(name).renderingMode(.template).resizable().scaledToFit()
                    .frame(width: TVSettingsLayout.scaled(32), height: TVSettingsLayout.scaled(32))
            }
        }
        .foregroundStyle(.white.opacity(0.85))
        .frame(width: TVSettingsLayout.scaled(64), height: TVSettingsLayout.scaled(64))
        .background(Color(red: 0.12, green: 0.13, blue: 0.15), in: shape)
        .overlay(shape.strokeBorder(.white.opacity(0.12), lineWidth: 1))
        .accessibilityHidden(true)
    }
}

extension TVSettingsPageHeader where Actions == EmptyView {
    init(title: LocalizedStringKey, subtitle: LocalizedStringKey? = nil) {
        self.init(title: Text(title), subtitle: subtitle.map { Text($0) }) { EmptyView() }
    }

    @_disfavoredOverload
    init<S: StringProtocol>(title: S, subtitle: String? = nil) {
        self.init(title: Text(title), subtitle: subtitle.map { Text($0) }) { EmptyView() }
    }

    init(title: Text, subtitle: Text? = nil) {
        self.init(title: title, subtitle: subtitle) { EmptyView() }
    }
}

extension View {
    /// A full-screen settings page on the app's backdrop.
    func tvSettingsPageSurface() -> some View {
        frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(SettingsBackdrop())
            .environment(\.colorScheme, .dark)
            .toolbar(.hidden, for: .navigationBar)
    }
}

// MARK: - Groups and rows

/// Rows joined into one rounded panel.
struct TVSettingsGroup<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content
        }
        .environment(\.tvSettingsJoinedRows, true)
        .background(TVSettingsPalette.groupFill)
        .clipShape(RoundedRectangle(cornerRadius: TVSettingsLayout.scaled(30), style: .continuous))
    }
}

/// A label above a control, such as a text field.
struct TVSettingsFieldRow<Content: View>: View {
    private let title: LocalizedStringResource
    private let detail: LocalizedStringResource
    private let content: Content

    init(title: LocalizedStringResource, detail: LocalizedStringResource, @ViewBuilder content: () -> Content) {
        self.title = title
        self.detail = detail
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: TVSettingsLayout.scaled(12)) {
            TVSettingsRowLabel(title: title, detail: detail)
            content
        }
        .padding(TVSettingsLayout.scaled(24))
        .overlay(alignment: .bottom) { RowSeparator() }
    }
}

/// What a row tells the pane beside the list about itself.
struct TVSettingsRowInfo: Equatable {
    let key: String
    let title: Text
    let detail: Text?
    /// For a row whose words can change while it's on screen, such as a
    /// playlist's once its channels have been counted: anything that differs
    /// when they do, so the pane hears of it. Every other row leaves it out,
    /// and is the same row whatever it says.
    var revision = ""

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.key == rhs.key && lhs.revision == rhs.revision }
}

struct TVSettingsRowInfoKey: PreferenceKey {
    static let defaultValue: TVSettingsRowInfo? = nil
    static func reduce(value: inout TVSettingsRowInfo?, nextValue: () -> TVSettingsRowInfo?) {
        value = value ?? nextValue()
    }
}

extension EnvironmentValues {
    /// True on pages that have the pane beside the list: rows are one line
    /// there, and the pane shows the focused row's description.
    @Entry var tvSettingsHasPane = false
}

/// What the pane beside the Settings list shows: the focused row's symbol,
/// title and description. Never a name, an address or anything typed.
@MainActor
@Observable
final class TVSettingsPaneModel {
    static let shared = TVSettingsPaneModel()

    struct Content: Equatable {
        var symbol: String?
        var asset: String?
        var title: Text
        var detail: Text?
        var key: String
        /// The row's own. The pane draws again when it changes, with the same
        /// picture, as that goes by the key.
        var revision = ""

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.key == rhs.key && lhs.symbol == rhs.symbol && lhs.asset == rhs.asset && lhs.revision == rhs.revision
        }
    }

    private(set) var content: Content?
    /// The page's own symbol, used for rows that have no picture of their own.
    var pageSymbol: String?
    var pageAsset: String?
    /// The page on show, which decides the picture for most of its rows.
    var page: String?

    func show(_ info: TVSettingsRowInfo) {
        content = Content(symbol: pageSymbol, asset: pageAsset, title: info.title, detail: info.detail, key: info.key, revision: info.revision)
    }

    func show(symbol: String?, asset: String?, title: Text, detail: Text?, key: String) {
        content = Content(symbol: symbol, asset: asset, title: title, detail: detail, key: key)
    }

    /// A picture a page draws for itself, such as Subtitles > Appearance's
    /// live preview of the style being edited, in place of the row's own.
    struct Override: Equatable {
        var picture: TVSettingsPanePictureKind
    }

    /// The Settings pages on screen that keep the pane beside their list,
    /// in the order they came on. The shell draws one pane for all of them,
    /// so it stays where it is while one of those pages opens another.
    private(set) var hosts: [UUID] = []
    private var overrides: [UUID: Override] = [:]

    /// The override of the page that came on last, which is the one in view.
    var activeOverride: Override? { hosts.last.flatMap { overrides[$0] } }

    func setHost(_ id: UUID, onScreen: Bool) {
        guard hosts.contains(id) != onScreen else { return }
        if onScreen { hosts.append(id) } else { hosts.removeAll { $0 == id } }
    }

    /// Each page owns its override, so a page leaving late can't clear the
    /// one a page that has just come on set.
    func setOverride(_ override: Override?, for id: UUID) {
        guard overrides[id] != override else { return }
        overrides[id] = override
    }

    /// Forgets every page, as when the whole shell goes (a profile switch
    /// or sign-out), so nothing keeps the pane up over the next one.
    func resetHosts() {
        hosts = []
        overrides = [:]
    }
}

extension View {
    /// Keeps the shared pane on screen beside this page's list. The page
    /// leaves the pane's 640 points free at its leading side.
    /// `override` replaces the pane's picture while this page is the one
    /// in view.
    @ViewBuilder
    func tvSettingsPaneHost(_ isActive: Bool = true, override: TVSettingsPaneModel.Override? = nil) -> some View {
        if isActive {
            modifier(TVSettingsPaneHost(override: override))
        } else {
            self
        }
    }
}

extension View {
    /// Puts a page's list column (at most `TVSettingsLayout.pageWidth`
    /// wide) on the right, where Settings' own pages have it, and shows the
    /// page's picture and summary in the shared pane beside it. For pages
    /// whose rows keep their own descriptions, so the pane stays on the page.
    /// `key` matches the page's row on the Settings list, so the same words
    /// don't fade over themselves as the page opens.
    func tvSettingsBesidePane(page: String, key: String? = nil, symbol: String?, asset: String? = nil,
                              title: Text, detail: Text) -> some View {
        frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            .padding(.trailing, 88 - TVSettingsLayout.scaled(24))
            .ignoresSafeArea(edges: .horizontal)
            .tvSettingsPaneHost()
            .onAppear {
                let pane = TVSettingsPaneModel.shared
                pane.page = page
                pane.pageSymbol = symbol
                pane.pageAsset = asset
                pane.show(symbol: symbol, asset: asset, title: title, detail: detail, key: key ?? "page." + page)
            }
    }
}

private struct TVSettingsPaneHost: ViewModifier {
    let override: TVSettingsPaneModel.Override?
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .background {
                TVSettingsPaneHostTracker { onScreen in
                    TVSettingsPaneModel.shared.setHost(id, onScreen: onScreen)
                }
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
            }
            .onChange(of: override, initial: true) { _, override in
                TVSettingsPaneModel.shared.setOverride(override, for: id)
            }
            // Backstops for the tracker: a page removed outright, such as
            // on a tab switch, still lets the pane go.
            .onAppear { TVSettingsPaneModel.shared.setHost(id, onScreen: true) }
            .onDisappear {
                TVSettingsPaneModel.shared.setHost(id, onScreen: false)
                TVSettingsPaneModel.shared.setOverride(nil, for: id)
            }
    }
}

/// Reports when its page starts to come on or go off screen. SwiftUI's
/// `onDisappear` comes only once a push has finished, which would leave
/// the pane over a page without one for the whole slide; UIKit's
/// will-appear and will-disappear come as the push or pop begins.
private struct TVSettingsPaneHostTracker: UIViewControllerRepresentable {
    let onChange: (Bool) -> Void

    func makeUIViewController(context: Context) -> Controller {
        Controller(onChange: onChange)
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.onChange = onChange
    }

    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) {
        controller.onChange(false)
    }

    final class Controller: UIViewController {
        var onChange: (Bool) -> Void

        init(onChange: @escaping (Bool) -> Void) {
            self.onChange = onChange
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func loadView() {
            let view = UIView()
            view.isUserInteractionEnabled = false
            self.view = view
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            onChange(true)
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            onChange(false)
        }
    }
}

/// The one Settings pane, drawn by the shell above the pages: 640 by 820,
/// 88 points in and 170 down. It shows while a page that keeps it is on
/// screen, and changes its picture where it stands as focus and pages move.
struct TVSettingsSharedPane: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isShown = false
    /// Moves on with every change in whether a page keeps the pane, so a
    /// hide scheduled for one gap can't cut a later hand-over short.
    @State private var hostChange = 0
    private var model: TVSettingsPaneModel { .shared }

    var body: some View {
        ZStack {
            if isShown {
                TVSettingsContextPane()
                    .environment(\.colorScheme, .dark)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.leading, 88)
        .padding(.top, 170)
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .onChange(of: model.hosts.isEmpty, initial: true) { _, isEmpty in
            hostChange &+= 1
            if !isEmpty {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) { isShown = true }
                return
            }
            // A push or pop tells both pages in the same turn, so a page
            // taking over registers before this runs again. Otherwise the
            // pane goes at once: leaving Settings for Home or Search is
            // instant, and the pane mustn't linger over them.
            let change = hostChange
            Task { @MainActor in
                guard change == hostChange, model.hosts.isEmpty else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) { isShown = false }
            }
        }
        // The shell is going (a profile switch or sign-out): start the next
        // one with no pages left over.
        .onDisappear { model.resetHosts() }
    }
}

/// The pane on the left of Settings: a picture, the focused row's title
/// and what it does. It never takes focus.
struct TVSettingsContextPane: View {
    private var model: TVSettingsPaneModel { .shared }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// This pane, to the room that takes the television's colour.
    @State private var paneID = UUID()

    /// How far the picture stands below the pane's top edge.
    static let pictureTop: CGFloat = 160

    /// The picture for what has focus. A page's own row on the overview
    /// shows that page's picture; a row inside a page shows the one for it.
    private var kind: TVSettingsPanePictureKind? {
        if let picture = model.activeOverride?.picture { return picture }
        guard let content = model.content else { return nil }
        return content.key.hasPrefix("page.")
            ? TVSettingsPanePictureKind.forRow("", page: String(content.key.dropFirst(5)))
            : TVSettingsPanePictureKind.forRow(content.key, page: model.page)
    }

    var body: some View {
        let kind = kind
        VStack(spacing: 0) {
            if let content = model.content, let kind {
                // The picture changes only when a different one is due, so
                // moving between rows that share it leaves it running.
                let ownSymbol = content.key == "Language" && model.page == "general" ? "globe" : nil
                let identity = kind.identity(symbol: ownSymbol ?? content.symbol ?? content.asset)
                ZStack {
                    TVSettingsPanePicture(kind: kind, symbol: ownSymbol ?? content.symbol, asset: ownSymbol == nil ? content.asset : nil)
                        .id(identity)
                        .transition(reduceMotion ? .opacity : .asymmetric(insertion: .tvSettingsPull, removal: .opacity))
                }
                .frame(height: 338)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: identity)
                // The words fade over each other in a space of their own, so
                // a longer or shorter description never moves the picture.
                ZStack(alignment: .top) {
                    VStack(spacing: 0) {
                        content.title
                            .font(.system(size: 38, weight: .semibold))
                            .foregroundStyle(TVSettingsPalette.ink)
                            .multilineTextAlignment(.center)
                            .padding(.top, 30)
                        if let detail = content.detail {
                            detail
                                .font(.system(size: 29))
                                .foregroundStyle(TVSettingsPalette.ink.opacity(0.72))
                                .multilineTextAlignment(.center)
                                .lineLimit(6)
                                .frame(maxWidth: 560)
                                .padding(.top, 10)
                        }
                    }
                    .id(content.key)
                    .transition(.opacity)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: model.content)
        // The picture stands at one height whatever the words under it: where
        // centring put it beside a two-line description. Six lines still fit.
        .padding(.top, Self.pictureTop)
        .frame(width: 640, height: 820, alignment: .top)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear { SettingsMiniatureModel.shared.start() }
        .onChange(of: kind?.roomPicture, initial: true) { _, picture in
            TVSettingsRoomModel.shared.show(picture, in: paneID)
        }
        .onDisappear {
            SettingsMiniatureModel.shared.release()
            TVSettingsRoomModel.shared.show(nil, in: paneID)
        }
    }
}

private struct TVSettingsPullBlur: ViewModifier {
    let radius: CGFloat
    func body(content: Content) -> some View { content.blur(radius: radius) }
}

extension AnyTransition {
    /// A new picture comes into the pane out of a blur.
    static var tvSettingsPull: AnyTransition {
        .opacity.combined(with: .modifier(active: TVSettingsPullBlur(radius: 16), identity: TVSettingsPullBlur(radius: 0)))
    }
}

/// A row's title. Beside the pane it is one line and the pane shows its
/// description; on full-width pages the description sits under it. Without
/// a description of its own, a localised or plain-string title takes the
/// standard one for that title, if there is one.
struct TVSettingsRowLabel: View {
    private let title: Text
    private let detail: Text?
    private let key: String
    @Environment(\.tvSettingsHasPane) private var hasPane

    init(title: LocalizedStringResource, detail: LocalizedStringResource? = nil) {
        self.title = Text(title)
        self.detail = detail.map { Text($0) } ?? Self.standardDetail(for: title.key)
        key = title.key
    }

    @_disfavoredOverload
    init<S: StringProtocol>(title: S, detail: String? = nil) {
        self.title = Text(title)
        self.detail = detail.map { Text($0) } ?? Self.standardDetail(for: String(title))
        key = String(title)
    }

    init(title: Text, detail: Text?) {
        self.title = title
        self.detail = detail
        key = "\(title)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: TVSettingsLayout.scaled(6)) {
            title
                .font(.tvSettings(26, weight: .medium))
                .lineLimit(hasPane ? 1 : nil)
            if let detail, !hasPane {
                detail
                    .font(.tvSettings(19))
                    .opacity(0.7)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Beside the pane the description is drawn in the pane, which
        // VoiceOver skips, so the row reads it as its hint instead.
        .accessibilityHint(hasPane ? detail ?? Text(verbatim: "") : Text(verbatim: ""))
        .preference(key: TVSettingsRowInfoKey.self, value: TVSettingsRowInfo(key: key, title: title, detail: detail))
    }

    private static func standardDetail(for title: String) -> Text? {
        switch title {
        case "Spotlight": Text("Choose up to three rows for your discovery spotlight.")
        case "Home Sections": Text("Choose which rows appear on Home and arrange their order.")
        case "Poster Titles": Text("Choose titles and years, titles only, or artwork only.")
        case "Use Profile Default": Text("Restore Title & Year captions.")
        case "Customise Tab Bar": Text("Reorder or hide tabs. Changes save automatically.")
        case "Quality": Text("Preferred playback resolution and bitrate.")
        case "Audio Language": Text("Prefer a matching audio track when available.")
        case "Volume Boost": Text("Play louder than Vivid’s standard volume.")
        case "Boost Level": Text("Choose how much louder Volume Boost plays.")
        case "Enhanced Dialogue": Text("Lower music and effects so voices are easier to hear.")
        case "Night Mode": Text("Turn loud sounds down and quiet sounds up.")
        case "Auto-Play Next Episode": Text("Start the following episode automatically.")
        case "Show Next Up": Text("Choose when the next-episode prompt appears.")
        case "Auto-Skip Intros": Text("Automatically skip intros when timestamps are available.")
        case "Auto-Skip Recaps": Text("Automatically skip recaps when timestamps are available.")
        case "Auto-Skip Credits": Text("Skip credits automatically when timestamps are available.")
        case "Language": Text("Prefer a matching subtitle track when available.")
        case "Behavior": Text("Choose when subtitles should appear.")
        case "Show Forced Subtitles": Text("Allow forced subtitles for translated dialogue and signs. Not used when Behavior is Off.")
        case "Show Subtitles on Skip Back": Text("When subtitles are off, skipping back up to a minute shows them until playback returns to where you were.")
        case "Use Device Settings": Text("Follow this Apple TV’s Accessibility caption settings.")
        case "Custom Subtitle Appearance": Text("Use a custom subtitle style on this Apple TV.")
        case "Font Size": Text("Adjust subtitle text size.")
        case "Font Color": Text("Choose subtitle text colour.")
        case "Background Style": Text("Choose how the subtitle background is drawn.")
        case "Background Opacity": Text("Adjust the opacity of the subtitle box.")
        case "Background Color": Text("Choose the subtitle box colour.")
        case "Position": Text("Adjust where subtitles appear.")
        case "Addresses": Text("View the server’s addresses or add another one.")
        case "Manage Servers": Text("View saved connections or add another server.")
        case "Privacy Policy": Text("Read how Vivid handles your information.")
        case "Sign Out": Text("Keep this profile saved and require credentials next time.")
        case "Add Server": Text("Connect another media server.")
        case "Set PIN": Text("Require four digits when entering this account.")
        case "Change PIN": Text("Replace the four-digit account PIN.")
        case "Remove PIN": Text("Allow entry without a local account PIN.")
        case "Reset Custom Appearance": Text("Restore custom subtitle styling to its defaults.")
        default: nil
        }
    }
}

/// The settings row button: a platter that fills white when focused, or a
/// joined row inside a group.
struct TVSettingsPaneRowStyle: ButtonStyle {
    private let isDestructive: Bool

    init(isDestructive: Bool = false) {
        self.isDestructive = isDestructive
    }

    func makeBody(configuration: Configuration) -> some View {
        RowBody(configuration: configuration, isDestructive: isDestructive)
    }

    private struct RowBody: View {
        let configuration: Configuration
        let isDestructive: Bool
        @Environment(\.isFocused) private var isFocused
        @Environment(\.tvSettingsJoinedRows) private var isJoined
        @Environment(\.tvSettingsHasPane) private var hasPane
        @State private var info: TVSettingsRowInfo?

        var body: some View {
            // Beside the pane a focused row is a rounded fill inside its panel.
            let shape = RoundedRectangle(cornerRadius: isJoined ? (hasPane ? 26 : 0) : TVSettingsLayout.scaled(14), style: .continuous)
            configuration.label
                .onPreferenceChange(TVSettingsRowInfoKey.self) { value in
                    Task { @MainActor in
                        info = value
                        if isFocused, hasPane, let value { TVSettingsPaneModel.shared.show(value) }
                    }
                }
                .onChange(of: isFocused) { _, focused in
                    if focused, hasPane, let info { TVSettingsPaneModel.shared.show(info) }
                }
                .padding(.horizontal, TVSettingsLayout.scaled(24))
                .padding(.vertical, TVSettingsLayout.scaled(17))
                .frame(maxWidth: .infinity, alignment: .leading)
                .foregroundStyle(foreground)
                .background(shape.fill(fill))
                .overlay(shape.strokeBorder(isJoined || isFocused ? Color.clear : Color.vividChromeRestingBorder, lineWidth: 1))
                .overlay(alignment: .bottom) {
                    if isJoined { RowSeparator() }
                }
                .scaleEffect(scale)
                .shadow(color: .black.opacity(isFocused && !isJoined ? 0.2 : 0),
                        radius: isFocused && !isJoined ? TVSettingsLayout.scaled(18) : 0)
                .focusEffectDisabled()
                .animation(.easeOut(duration: 0.12), value: isFocused)
        }

        private var foreground: Color {
            if isDestructive { return isFocused ? Color(hex: "#D22F3F") : .vividError }
            return isFocused ? .vividBackground : .vividOnSurface
        }

        private var fill: Color {
            if isFocused { return .vividOnSurface }
            return isJoined ? .clear : TVSettingsPalette.groupFill
        }

        private var scale: CGFloat {
            guard !isJoined else { return 1 }
            if configuration.isPressed { return 0.98 }
            return isFocused ? 1.012 : 1
        }
    }
}

/// One press flips a setting; the trailing text says On or Off.
struct TVSettingsToggleRow: View {
    private let title: LocalizedStringResource
    private let isOn: Bool
    private let detail: LocalizedStringResource?
    private let action: () -> Void

    init(title: LocalizedStringResource, isOn: Bool, detail: LocalizedStringResource? = nil, action: @escaping () -> Void) {
        self.title = title
        self.isOn = isOn
        self.detail = detail
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: TVSettingsLayout.scaled(16)) {
                TVSettingsRowLabel(title: title, detail: detail)
                Spacer(minLength: TVSettingsLayout.scaled(16))
                if isOn {
                    Text("On").font(.tvSettings(24, weight: .semibold)).opacity(0.9)
                } else {
                    Text("Off").font(.tvSettings(24)).opacity(0.55)
                }
            }
        }
        .buttonStyle(TVSettingsPaneRowStyle())
        .accessibilityValue(isOn ? Text("On") : Text("Off"))
        .accessibilityAddTraits(.isToggle)
    }
}

/// A read-only title and value. Never takes focus.
struct TVSettingsInfoRow: View {
    private let title: Text
    private let value: String
    private let showsConnectedDot: Bool
    /// The status light's colour, when it isn't the connected green.
    private var dot: Color?
    @Environment(\.tvSettingsJoinedRows) private var isJoined

    init<V: StringProtocol>(title: LocalizedStringKey, value: V, showsConnectedDot: Bool = false) {
        self.title = Text(title)
        self.value = String(value)
        self.showsConnectedDot = showsConnectedDot
    }

    /// A status row with a light of the given colour, or none.
    init<V: StringProtocol>(title: LocalizedStringKey, value: V, dot: Color?) {
        self.title = Text(title)
        self.value = String(value)
        self.showsConnectedDot = dot != nil
        self.dot = dot
    }

    @_disfavoredOverload
    init<T: StringProtocol, V: StringProtocol>(title: T, value: V, showsConnectedDot: Bool = false) {
        self.title = Text(title)
        self.value = String(value)
        self.showsConnectedDot = showsConnectedDot
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: isJoined ? 0 : TVSettingsLayout.scaled(14), style: .continuous)
        HStack(spacing: TVSettingsLayout.scaled(16)) {
            title
                .font(.tvSettings(26))
                .lineLimit(1)
            Spacer(minLength: TVSettingsLayout.scaled(16))
            if showsConnectedDot {
                Circle()
                    .fill(dot ?? .green)
                    .frame(width: TVSettingsLayout.scaled(10), height: TVSettingsLayout.scaled(10))
                    .accessibilityHidden(true)
            }
            Text(value)
                .font(.tvSettings(24))
                .opacity(0.68)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .padding(.horizontal, TVSettingsLayout.scaled(24))
        .padding(.vertical, TVSettingsLayout.scaled(17))
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(Color.vividOnSurface)
        .background(shape.fill(isJoined ? Color.clear : TVSettingsPalette.groupFill))
        .overlay(shape.strokeBorder(isJoined ? Color.clear : Color.vividChromeRestingBorder, lineWidth: 1))
        .overlay(alignment: .bottom) {
            if isJoined { RowSeparator() }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Small capitals above a group. Callers pass the text already in capitals.
struct TVSettingsSectionHeader: View {
    private let title: Text
    private let topInset: CGFloat

    init(_ title: LocalizedStringKey, topInset: CGFloat = 26) {
        self.title = Text(title)
        self.topInset = topInset
    }

    @_disfavoredOverload
    init<S: StringProtocol>(_ title: S, topInset: CGFloat = 26) {
        self.title = Text(title)
        self.topInset = topInset
    }

    var body: some View {
        title
            .font(.tvSettings(18, weight: .bold, design: .rounded))
            .tracking(1)
            .foregroundStyle(TVSettingsPalette.sectionText)
            .padding(.horizontal, TVSettingsLayout.scaled(24))
            .padding(.top, TVSettingsLayout.scaled(topInset))
            .padding(.bottom, TVSettingsLayout.scaled(6))
    }
}

/// A caption under a group.
struct TVSettingsFooter: View {
    private let text: Text

    init(_ text: LocalizedStringKey) {
        self.text = Text(text)
    }

    @_disfavoredOverload
    init<S: StringProtocol>(_ text: S) {
        self.text = Text(text)
    }

    var body: some View {
        text
            .font(.tvSettings(19))
            .foregroundStyle(Color.vividSecondaryText)
            .padding(.horizontal, TVSettingsLayout.scaled(24))
            .padding(.top, TVSettingsLayout.scaled(4))
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Confirmation and control buttons

/// Asks before something destructive. Focus starts on Cancel, and Menu or
/// a press outside the panel cancels.
struct TVSettingsConfirmationOverlay: View {
    private let title: String
    private let message: String
    private let confirmTitle: String
    private let cancel: () -> Void
    private let confirm: () -> Void
    @FocusState private var cancelFocused: Bool

    init(title: String, message: String, confirmTitle: String,
         cancel: @escaping () -> Void, confirm: @escaping () -> Void) {
        self.title = title
        self.message = message
        self.confirmTitle = confirmTitle
        self.cancel = cancel
        self.confirm = confirm
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.62)
                .ignoresSafeArea()
                .onTapGesture(perform: cancel)
            panel
        }
        .defaultFocus($cancelFocused, true, priority: .userInitiated)
        .onAppear { cancelFocused = true }
        .onExitCommand(perform: cancel)
    }

    private var panel: some View {
        let shape = RoundedRectangle(cornerRadius: TVSettingsLayout.scaled(30), style: .continuous)
        return VStack(spacing: TVSettingsLayout.scaled(28)) {
            VStack(spacing: TVSettingsLayout.scaled(12)) {
                Text(title)
                    .font(.tvSettings(38, weight: .semibold))
                    .foregroundStyle(Color.vividOnSurface)
                Text(message)
                    .font(.tvSettings(22))
                    .foregroundStyle(Color.vividSecondaryText)
            }
            .multilineTextAlignment(.center)
            HStack(spacing: TVSettingsLayout.scaled(16)) {
                Button(action: cancel) {
                    Text("Cancel")
                        .font(.tvSettings(24, weight: .semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(TVSettingsPaneRowStyle())
                .frame(width: TVSettingsLayout.scaled(260))
                .focused($cancelFocused)
                Button(action: confirm) {
                    Text(confirmTitle)
                        .font(.tvSettings(24, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(TVSettingsPaneRowStyle(isDestructive: true))
                .frame(width: TVSettingsLayout.scaled(260))
            }
        }
        .padding(.horizontal, TVSettingsLayout.scaled(48))
        .padding(.vertical, TVSettingsLayout.scaled(42))
        .background {
            shape.fill(TVSettingsPalette.groupFill)
            shape.strokeBorder(Color.vividChromeRestingBorder, lineWidth: 1)
        }
        .focusSection()
    }
}

/// The compact platter used for page actions such as Done and Edit.
struct TVHomeSectionsControlButtonStyle: ButtonStyle {
    private let compact: Bool

    init(compact: Bool = false) {
        self.compact = compact
    }

    func makeBody(configuration: Configuration) -> some View {
        ControlBody(configuration: configuration, compact: compact)
    }

    private struct ControlBody: View {
        let configuration: Configuration
        let compact: Bool
        @Environment(\.isFocused) private var isFocused
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: TVSettingsLayout.scaled(12), style: .continuous)
            configuration.label
                .font(compact ? .tvSettings(24, weight: .semibold) : .tvSettings(20, weight: .semibold))
                .foregroundStyle(foreground)
                .padding(.horizontal, compact ? 0 : TVSettingsLayout.scaled(22))
                .frame(minWidth: TVSettingsLayout.scaled(compact ? 64 : 120), minHeight: TVSettingsLayout.scaled(64))
                .multilineTextAlignment(.center)
                .background(shape.fill(isFocused ? Color.vividOnSurface : TVSettingsPalette.groupFill))
                .overlay(shape.strokeBorder(isFocused ? Color.clear : Color.vividChromeRestingBorder, lineWidth: 1))
                .scaleEffect(configuration.isPressed ? 0.97 : isFocused ? 1.04 : 1)
                .shadow(color: .black.opacity(isFocused ? 0.2 : 0), radius: isFocused ? TVSettingsLayout.scaled(16) : 0)
                .focusEffectDisabled()
                .animation(.easeOut(duration: 0.12), value: isFocused)
        }

        private var foreground: Color {
            if !isEnabled { return Color.vividSecondaryText.opacity(0.5) }
            return isFocused ? .vividBackground : .vividOnSurface
        }
    }
}

// MARK: - Pieces shared by the settings panes

extension TVSettingsView {
    /// The category rail's row: like the pane row, but never bordered and
    /// with the system focus effect left on.
    struct RailRowStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            RailRowBody(configuration: configuration)
        }

        private struct RailRowBody: View {
            let configuration: Configuration
            @Environment(\.isFocused) private var isFocused
            @Environment(\.tvSettingsJoinedRows) private var isJoined

            var body: some View {
                let shape = RoundedRectangle(cornerRadius: isJoined ? 26 : TVSettingsLayout.scaled(14), style: .continuous)
                configuration.label
                    .padding(.horizontal, 30)
                    .padding(.vertical, 21)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .foregroundStyle(isFocused ? Color.vividBackground : Color.vividOnSurface)
                    .background(shape.fill(isFocused ? Color.vividOnSurface : isJoined ? Color.clear : TVSettingsPalette.groupFill))
                    .overlay(alignment: .bottom) {
                        if isJoined { RowSeparator() }
                    }
                    .scaleEffect(scale)
                    .shadow(color: .black.opacity(isFocused && !isJoined ? 0.2 : 0),
                            radius: isFocused && !isJoined ? TVSettingsLayout.scaled(18) : 0)
                    .animation(.easeOut(duration: 0.12), value: isFocused)
            }

            private var scale: CGFloat {
                guard !isJoined else { return 1 }
                if configuration.isPressed { return 0.98 }
                return isFocused ? 1.012 : 1
            }
        }
    }

    /// One choice in an option menu.
    struct MenuOption: Identifiable {
        let id: String
        let label: String
        var detail: String? = nil
    }

    /// The label of the option with `id`, or a dash when there's none.
    static func optionLabel(_ options: [MenuOption], _ id: String) -> String {
        options.first { $0.id == id }?.label ?? "\u{2014}"
    }

    /// A row that opens a system menu of options, with a check on the
    /// current one.
    struct OptionMenu: View {
        let title: LocalizedStringResource
        var detail: LocalizedStringResource? = nil
        let value: String
        let options: [MenuOption]
        let selection: String
        /// The symbol after the value. Rows that sit with page rows can
        /// use the same chevron as them.
        var symbol = "chevron.up.chevron.down"
        let choose: (String) -> Void

        var body: some View {
            Menu {
                ForEach(options) { option in
                    Button { choose(option.id) } label: {
                        if option.id == selection {
                            Label { optionText(option) } icon: { Image(systemName: "checkmark") }
                        } else {
                            optionText(option)
                        }
                    }
                }
            } label: {
                HStack(spacing: TVSettingsLayout.scaled(16)) {
                    TVSettingsRowLabel(title: title, detail: detail)
                    Spacer(minLength: TVSettingsLayout.scaled(16))
                    Text(verbatim: value)
                        .font(.tvSettings(24))
                        .opacity(0.68)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Image(systemName: symbol)
                        .font(.tvSettings(symbol == "chevron.right" ? 18 : 16, weight: .semibold))
                        .opacity(0.55)
                }
            }
            .menuStyle(.button)
            .buttonStyle(TVSettingsPaneRowStyle())
        }

        @ViewBuilder
        private func optionText(_ option: MenuOption) -> some View {
            if let detail = option.detail {
                Text(verbatim: "\(option.label)\n\(detail)")
            } else {
                Text(verbatim: option.label)
            }
        }
    }

    /// A row that pushes a page, with its current value before the chevron.
    struct PickerRowLabel: View {
        let title: LocalizedStringResource
        let value: Text

        var body: some View {
            HStack(spacing: TVSettingsLayout.scaled(16)) {
                TVSettingsRowLabel(title: title)
                Spacer(minLength: TVSettingsLayout.scaled(16))
                value
                    .font(.tvSettings(24))
                    .opacity(0.68)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Image(systemName: "chevron.right")
                    .font(.tvSettings(18, weight: .semibold))
                    .opacity(0.55)
            }
        }
    }

    /// Rows that depend on a parent setting, dimmed while it's off. Each
    /// pane disables the rows themselves.
    struct DependentGroup<Content: View>: View {
        let isEnabled: Bool
        @ViewBuilder let content: Content

        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                content
            }
            .opacity(isEnabled ? 1 : 0.42)
            .accessibilityHint(isEnabled ? Text(verbatim: "") : Text("Turn on the parent setting to make changes"))
        }
    }

    /// The subtitle preview with the settings corners.
    struct SubtitlePreview: View {
        let appearance: SubtitleAppearance

        var body: some View {
            SubtitleAppearancePreview(appearance: appearance)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }
}
#endif
