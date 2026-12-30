#if os(tvOS)
import SwiftUI

/// Footers use the name shown in the profile switcher.
@MainActor
enum TVSettingsScope {
    static var profileName: String {
        TVSavedAccountStore.shared.activeAccount?.displayName
            ?? CurrentProfileStore.shared.profile?.name ?? String(localized: "Profile")
    }

    static var device: String { String(localized: "Applies to every profile on this Apple TV.") }
    static var profile: String { String(localized: "Applies to \(profileName) on this Apple TV.") }
    static var synced: String { String(localized: "Applies to \(profileName) and syncs through iCloud.") }

    static func footer(_ sentences: String?...) -> String {
        sentences.compactMap { $0 }.joined(separator: " ")
    }
}

extension View {
    /// Publish the label and help text, never the current value. The two
    /// Colour menus and the Theme Mode, Spotlight Layout, Detail Pages and
    /// Episodes & Extras explanations, which change with the choice, need
    /// distinct keys.
    func tvSettingsControl(_ title: LocalizedStringResource, detail: LocalizedStringResource?) -> some View {
        transformPreference(TVSettingsRowInfoKey.self) { info in
            let changesDetail = ["Colour", "Theme Mode", "Spotlight Layout", "Detail Pages", "Episodes & Extras", "Hide Episode Spoilers"].contains(title.key)
            let key = changesDetail ? title.key + (detail?.key ?? "") : title.key
            info = TVSettingsRowInfo(key: key,
                                     title: Text(title), detail: detail.map { Text($0) })
        }
        .accessibilityHint(detail.map { Text($0) } ?? Text(verbatim: ""))
    }

    func tvSettingsEnabled(_ enabled: Bool) -> some View {
        disabled(!enabled).opacity(enabled ? 1 : 0.45)
    }
}

/// Only explicit metadata such as a report date takes a second line.
struct TVSettingsValueLabel: View {
    let title: Text
    var subtitle: Text? = nil
    var value: Text? = nil
    var link = false
    @Environment(\.isFocused) private var focused

    var body: some View {
        HStack(spacing: 24) {
            VStack(alignment: .leading, spacing: 0) {
                TVSettingsRowLabel(title: title, detail: nil)
                if let subtitle {
                    subtitle.font(.tvSettings(19)).opacity(0.6)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 14) {
                if let value {
                    value.font(.tvSettings(24))
                        .monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.7)
                        .opacity(focused ? 0.62 : 0.68)
                }
                if link {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 26, weight: .semibold))
                        .opacity(focused ? 0.62 : 0.68)
                        .accessibilityHidden(true)
                }
            }
            .layoutPriority(1)
        }
    }
}

/// Leave focus and keyboard presentation with the native field.
struct TVSettingsInlineField<Content: View>: View {
    let title: LocalizedStringResource
    var detail: LocalizedStringResource? = nil
    @ViewBuilder let content: Content
    @Environment(\.tvSettingsHasPane) private var hasPane
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 24) {
            Text(title).font(.tvSettings(26, weight: .medium)).layoutPriority(1)
            content
                .font(.tvSettings(24))
                .multilineTextAlignment(.trailing)
                .accessibilityLabel(Text(title))
                .accessibilityHint(detail.map { Text($0) } ?? Text(verbatim: ""))
                .focused($focused)
                .onChange(of: focused, initial: true) { _, active in
                    if active && hasPane {
                        TVSettingsPaneModel.shared.show(TVSettingsRowInfo(
                            key: title.key, title: Text(title), detail: detail.map { Text($0) }))
                    }
                }
        }
        .padding(.horizontal, 30)
        .frame(minHeight: 84)
    }
}

extension TVSettingsView {
    /// Native checked menu with a value only. Keep stored values outside
    /// the available presets as checked, read-only entries.
    struct ChoiceRow: View {
        let title: LocalizedStringResource
        var detail: LocalizedStringResource? = nil
        let value: String
        let options: [MenuOption]
        let selection: String
        var storedOnly: String? = nil
        let choose: (String) -> Void

        var body: some View {
            Menu {
                ForEach(options) { option in
                    let label = Text(verbatim: [option.label, option.detail].compactMap { $0 }.joined(separator: "\n"))
                    Button { choose(option.id) } label: {
                        if option.id == selection {
                            Label { label } icon: { Image(systemName: "checkmark") }
                        } else {
                            label
                        }
                    }
                    .disabled(option.id == storedOnly)
                }
            } label: {
                TVSettingsValueLabel(title: Text(title), value: Text(verbatim: value))
                    .tvSettingsControl(title, detail: detail)
            }
            .menuStyle(.button)
            .buttonStyle(TVSettingsPaneRowStyle())
        }
    }

    /// Settings > General on Apple TV: language, Theme Mode, the Spotlight
    /// and detail page layouts, posters and the tab bar.
    struct GeneralPane: View {
        let focus: FocusState<Focus?>.Binding

        @State private var language = VividAppLanguage.saved
        @State private var reopenLanguage: VividAppLanguage = .system
        @State private var showsReopen = false
        @AppStorage(TVThemeMode.storageKey) private var themeMode = TVThemeMode.defaultValue
        @AppStorage(TVSpotlightStyle.storageKey) private var spotlightStyle = TVSpotlightStyle.defaultValue
        @AppStorage(TVDetailPageStyle.storageKey) private var detailPageStyle = TVDetailPageStyle.defaultValue
        @AppStorage(TVDetailExtrasStyle.storageKey) private var detailExtrasStyle = TVDetailExtrasStyle.defaultValue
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
                    ChoiceRow(title: "Language", detail: "The language Vivid uses for its own text.",
                              value: TVSettingsView.optionLabel(languageOptions, language.rawValue),
                              options: languageOptions, selection: language.rawValue, choose: chooseLanguage)
                        .focused(focus, equals: .generalLanguage)
                }
                TVSettingsFooter(TVSettingsScope.footer(String(localized: "Takes effect after you reopen Vivid."), TVSettingsScope.device))
                TVSettingsSectionHeader("APPEARANCE")
                TVSettingsGroup {
                    ChoiceRow(title: "Theme Mode", detail: themeMode.detail,
                              value: themeMode.title,
                              options: TVThemeMode.allCases.map { MenuOption(id: $0.rawValue, label: $0.title) },
                              selection: themeMode.rawValue) { id in
                        if let choice = TVThemeMode(rawValue: id) { themeMode = choice }
                    }
                    ChoiceRow(title: "Spotlight Layout", detail: spotlightStyle.detail,
                              value: spotlightStyle.title,
                              options: TVSpotlightStyle.allCases.map { MenuOption(id: $0.rawValue, label: $0.title) },
                              selection: spotlightStyle.rawValue) { id in
                        if let choice = TVSpotlightStyle(rawValue: id) { spotlightStyle = choice }
                    }
                    ChoiceRow(title: "Detail Pages", detail: detailPageStyle.detail,
                              value: detailPageStyle.title,
                              options: TVDetailPageStyle.allCases.map { MenuOption(id: $0.rawValue, label: $0.title) },
                              selection: detailPageStyle.rawValue) { id in
                        if let choice = TVDetailPageStyle(rawValue: id) { detailPageStyle = choice }
                    }
                    ChoiceRow(title: "Episodes & Extras", detail: detailExtrasStyle.detail,
                              value: detailExtrasStyle.title,
                              options: TVDetailExtrasStyle.allCases.map { MenuOption(id: $0.rawValue, label: $0.title) },
                              selection: detailExtrasStyle.rawValue) { id in
                        if let choice = TVDetailExtrasStyle(rawValue: id) { detailExtrasStyle = choice }
                    }
                }
                TVSettingsFooter(TVSettingsScope.device)
                TVSettingsSectionHeader("POSTERS")
                TVSettingsGroup {
                    ChoiceRow(title: "Poster Titles", detail: "The text under posters in Home, Library and Search.",
                              value: cards.presentation.caption.title,
                              options: CardCaptionStyle.allCases.map { MenuOption(id: $0.rawValue, label: $0.title) },
                              selection: cards.presentation.caption.rawValue) { id in
                        if let caption = CardCaptionStyle(rawValue: id) { cards.setCaptionStyle(caption) }
                    }
                    Button { cards.reset() } label: { TVSettingsRowLabel(title: "Use Profile Default", detail: "Go back to Title & Year.") }
                        .buttonStyle(TVSettingsPaneRowStyle())
                }
                TVSettingsFooter(TVSettingsScope.synced)
                TVSettingsSectionHeader("TAB BAR")
                TVSettingsGroup {
                    Button { showsTabBar = true } label: {
                        TVSettingsValueLabel(title: Text("Customise Tab Bar"), link: true)
                            .tvSettingsControl("Customise Tab Bar", detail: "Choose which tabs show and their order.")
                    }
                    .buttonStyle(TVSettingsPaneRowStyle())
                    .focused(focus, equals: .customiseTabBar)
                    .tvSettingsEnabled(preferences.allowsEditing)
                }
                TVSettingsFooter(TVSettingsScope.footer(preferences.capabilityMessage,
                    preferences.syncErrorMessage == preferences.capabilityMessage ? nil : preferences.syncErrorMessage,
                    TVSettingsScope.synced))
            }
            .navigationDestination(isPresented: $showsTabBar) { TabBarEditorPage() }
            .task { await preferences.refresh() }
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active else { return }
                Task { await preferences.refresh() }
            }
            .tvSystemAlert("Reopen Vivid", isPresented: $showsReopen, message: reopenMessage, buttons: [.cancel("OK")])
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
