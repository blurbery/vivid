#if os(iOS)
import SwiftUI
import UIKit

/// The title at the top of a settings page.
struct SettingsPageHeader: View {
    private let title: Text
    private let subtitle: Text
    private let systemImage: String
    private let imageName: String?

    // `tint` is accepted for callers but the icon is always drawn in white.
    init(title: LocalizedStringKey, subtitle: LocalizedStringKey, systemImage: String,
         tint: Color = .white.opacity(0.85), imageName: String? = nil) {
        self.init(title: Text(title), subtitle: Text(subtitle), systemImage: systemImage, tint: tint, imageName: imageName)
    }

    @_disfavoredOverload
    init<T: StringProtocol, S: StringProtocol>(title: T, subtitle: S, systemImage: String,
                                               tint: Color = .white.opacity(0.85), imageName: String? = nil) {
        self.init(title: Text(title), subtitle: Text(subtitle), systemImage: systemImage, tint: tint, imageName: imageName)
    }

    init(title: Text, subtitle: Text, systemImage: String,
         tint: Color = .white.opacity(0.85), imageName: String? = nil) {
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.imageName = imageName
    }

    /// The title alone: the approved design drops the icon tile and the
    /// line under it. The icon and subtitle are still accepted so pages
    /// keep their descriptions for search and Apple TV.
    var body: some View {
        title
            .vividFont(size: 30, weight: .bold, design: .rounded)
            .foregroundStyle(Color.vividOnSurface)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A settings section heading in small rounded capitals.
struct PhoneSettingsSectionHeader: View {
    private let title: Text

    init(_ title: LocalizedStringKey) {
        self.title = Text(title)
    }

    @_disfavoredOverload
    init<S: StringProtocol>(_ title: S) {
        self.title = Text(title)
    }

    var body: some View {
        title
            .vividFont(size: 13, weight: .bold, design: .rounded)
            .tracking(1)
            .foregroundStyle(Color(white: 0.62))
            .textCase(.uppercase)
    }
}

extension View {
    /// Places a page header as the first row of a settings list.
    func settingsPageHeaderRow() -> some View {
        listRowInsets(EdgeInsets(top: 14, leading: 20, bottom: 10, trailing: 20))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }

    /// The settings list look, with the settings navigation chrome.
    func settingsListChrome() -> some View {
        vividGroupedListStyle()
            .vividScrollContentBackgroundHidden()
            .background(SettingsBackdrop())
            .tint(.white)
            .toggleStyle(SwitchToggleStyle(tint: .green))
            .environment(\.defaultMinListRowHeight, 60)
            .settingsNavigationChrome()
            .contentMargins(.top, 0, for: .scrollContent)
    }

    /// A page from elsewhere in the app opened inside Settings, such as My
    /// Requests: beside the iPhone Duo's inner-screen Settings sidebar it
    /// lays out in the space to the sidebar's right, over Settings' backdrop.
    /// Elsewhere it's unchanged.
    func settingsBesideSidebar() -> some View {
        modifier(SettingsBesideSidebar())
    }

    /// The settings navigation bar, the iPad reading column and the Duo
    /// back button.
    func settingsNavigationChrome() -> some View {
        vividNavigationTitleDisplayMode(.inline)
            .vividNavigationBarBackgroundHidden()
            .vividToolbarColorSchemeDark()
            .modifier(MobileTopScrollEdgeModifier())
            .toolbar(.visible, for: .navigationBar)
            .modifier(SettingsReadingColumn())
            .duoStripBackButton()
    }
}

/// See `settingsBesideSidebar()`. Padding rather than safe area, so pages
/// that centre themselves on the whole Duo screen still keep clear.
private struct SettingsBesideSidebar: ViewModifier {
    @Environment(\.settingsContentInset) private var contentInset

    func body(content: Content) -> some View {
        // Modifiers rather than branches, so a fold keeps the page's state.
        content
            .padding(.leading, contentInset)
            .background {
                if contentInset > 0 { SettingsBackdrop().ignoresSafeArea() }
            }
    }
}

/// On iPad, keeps settings content in a 760-point column centred in a wider
/// window, with the backdrop still filling the window.
///
/// The padding comes from the last measured width, and that width is taken
/// outside the padding, once the padded view fills the full width. The
/// padding can never change the width it's worked out from, so the layout
/// settles in one pass.
private struct SettingsReadingColumn: ViewModifier {
    @State private var width: CGFloat = 0
    @Environment(\.settingsContentInset) private var contentInset

    func body(content: Content) -> some View {
        if UIDevice.current.userInterfaceIdiom == .pad {
            content
                .safeAreaPadding(.horizontal, max(0, (width - 760) / 2))
                .frame(maxWidth: .infinity)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
                .background(VividAppBackdrop())
        } else {
            // Beside the iPhone Duo's landscape sidebar.
            content.safeAreaPadding(.leading, contentInset)
        }
    }
}
#endif
