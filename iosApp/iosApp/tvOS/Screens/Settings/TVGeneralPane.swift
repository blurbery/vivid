#if os(tvOS)
import SwiftUI

extension TVSettingsView {
    /// Settings > General on Apple TV: language, Theme Mode, posters and the
    /// tab bar.
    struct GeneralPane: View {
        let focus: FocusState<Focus?>.Binding

        @State private var language = VividAppLanguage.saved
        @State private var reopenLanguage: VividAppLanguage = .system
        @State private var showsReopen = false
        @AppStorage(TVThemeMode.storageKey) private var themeMode = TVThemeMode.defaultValue
        @State private var preferences = UICustomizationPreferences.shared
        @State private var cards = TVHomeCardPreferences.shared
        @State private var showsTabBar = false
        @Environment(\.scenePhase) private var scenePhase

        private var languageOptions: [MenuOption] {
            VividAppLanguage.allCases.map {
                MenuOption(id: $0.rawValue, label: $0 == .system ? String(localized: "System") : $0.nativeName ?? $0.rawValue)
            }
        }

        var body: some View {
            VStack(alignment: .leading, spacing: TVSettingsLayout.scaled(8)) {
                TVSettingsSectionHeader("LANGUAGE")
                TVSettingsGroup {
                    OptionMenu(title: "Language", detail: "Vivid follows this Apple TV’s language unless you choose one.",
                               value: TVSettingsView.optionLabel(languageOptions, language.rawValue),
                               options: languageOptions, selection: language.rawValue, choose: chooseLanguage)
                        .focused(focus, equals: .generalLanguage)
                }
                TVSettingsFooter("A new choice takes effect after you close Vivid in the app switcher and open it again.")
                TVSettingsSectionHeader("APPEARANCE")
                TVSettingsGroup {
                    OptionMenu(title: "Theme Mode", detail: themeMode.detail,
                               value: themeMode.title,
                               options: TVThemeMode.allCases.map { MenuOption(id: $0.rawValue, label: $0.title) },
                               selection: themeMode.rawValue, symbol: "chevron.right") { id in
                        if let choice = TVThemeMode(rawValue: id) { themeMode = choice }
                    }
                }
                if preferences.capabilityState != .checking, let message = preferences.capabilityMessage {
                    TVSettingsSectionHeader("SERVER SUPPORT")
                    TVSettingsFooter(message)
                }
                TVSettingsSectionHeader("POSTER CONFIGURATION")
                TVSettingsGroup {
                    OptionMenu(title: "Captions", value: cards.presentation.caption.title,
                               options: CardCaptionStyle.allCases.map { MenuOption(id: $0.rawValue, label: $0.title) },
                               selection: cards.presentation.caption.rawValue) { id in
                        if let caption = CardCaptionStyle(rawValue: id) { cards.setCaptionStyle(caption) }
                    }
                    Button { cards.reset() } label: { TVSettingsRowLabel(title: "Use Profile Default") }
                        .buttonStyle(TVSettingsPaneRowStyle())
                }
                TVSettingsSectionHeader("TAB BAR")
                TVSettingsGroup {
                    Button { showsTabBar = true } label: {
                        HStack(spacing: TVSettingsLayout.scaled(16)) {
                            TVSettingsRowLabel(title: "Customise Tab Bar")
                            Spacer(minLength: TVSettingsLayout.scaled(16))
                            Text("\(tabBarItemCount) items")
                                .font(.tvSettings(24))
                                .opacity(0.68)
                            chevron
                        }
                    }
                    .buttonStyle(TVSettingsPaneRowStyle())
                    .focused(focus, equals: .customiseTabBar)
                    .disabled(!preferences.allowsEditing)
                }
                if let error = preferences.syncErrorMessage, error != preferences.capabilityMessage {
                    TVSettingsFooter(error)
                }
            }
            .navigationDestination(isPresented: $showsTabBar) { TabBarEditorPage() }
            .task { await preferences.refresh() }
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active else { return }
                Task { await preferences.refresh() }
            }
            .tvSystemAlert("Reopen Vivid", isPresented: $showsReopen, message: reopenMessage, buttons: [.cancel("OK")])
        }

        private var chevron: some View {
            Image(systemName: "chevron.right")
                .font(.tvSettings(18, weight: .semibold))
                .opacity(0.55)
        }

        private var tabBarItemCount: Int {
            // Home and Library always show.
            2
        }

        private var reopenMessage: LocalizedStringResource {
            if reopenLanguage == .system {
                return "Vivid will use this Apple TV’s language the next time it opens. Press the TV button twice, swipe up on Vivid, then open it again."
            }
            let name = reopenLanguage.nativeName ?? ""
            return "Vivid will use \(name) the next time it opens. Press the TV button twice, swipe up on Vivid, then open it again."
        }

        private func chooseLanguage(_ id: String) {
            guard let choice = VividAppLanguage(rawValue: id) else { return }
            language = choice
            VividAppLanguage.save(choice)
            if VividAppLanguage.needsReopen(for: choice) {
                reopenLanguage = choice
                showsReopen = true
            }
        }
    }

    /// The saved tabs the Apple TV editor arranges: Home, and the tab that
    /// places Library (see `tvTabBarLibraryAnchor`). The other saved tabs
    /// stay in the menu for clients that still show them.
    static func tabBarItems(_ items: [PrimaryMenuItem]) -> [PrimaryMenuItem] {
        let anchor = tvTabBarLibraryAnchor(in: items)
        return items.filter { $0.isHome || $0 == anchor }
    }

    /// What the Apple TV tab bar calls a saved tab: Home, or Library for
    /// the tab that places it.
    static func tabBarTitle(_ item: PrimaryMenuItem) -> String {
        item.isHome ? item.title : TVMainTabView.Root.library.title
    }

    static func tabBarSymbol(_ item: PrimaryMenuItem) -> String {
        item.isHome ? item.navigationIcon : TVMainTabView.Root.library.symbol
    }
}
#endif
