#if os(tvOS)
import SwiftUI

extension TVSettingsView {
    /// Settings > Home on Apple TV: the Spotlight, the rows under it, and
    /// what Home has saved on this Apple TV.
    struct HomePane: View {
        let focus: FocusState<Focus?>.Binding

        @State private var spotlight = TVHomeSpotlightPreferences.shared
        @State private var sections = HomeSectionPreferences.shared
        @State private var studios = StudiosNetworksStore.shared
        @State private var collections = HomeCollectionsStore.shared
        @State private var tmdb = TVTMDbStore.shared
        @State private var registry = ServerRegistry.shared
        @State private var showsHomeScreen = false
        @State private var showsStudios = false
        @State private var showsHomeSections = false
        @State private var showsCollections = false
        @Environment(AppRouter.self) private var router

        private var provider: MediaServerProvider { MediaServerProvider.forServerID(registry.activeServerId) }

        var body: some View {
            VStack(alignment: .leading, spacing: TVSettingsLayout.scaled(8)) {
                TVSettingsGroup {
                    Button { showsHomeScreen = true } label: {
                        PickerRowLabel(title: "Spotlight",
                                       value: Text(verbatim: SettingsRowValues.spotlight(selectedRowIDs: spotlight.selectedRowIDs)))
                    }
                    .buttonStyle(TVSettingsPaneRowStyle())
                    .focused(focus, equals: .spotlight)
                    Button { showsHomeSections = true } label: {
                        PickerRowLabel(title: "Home Sections",
                                       value: Text(verbatim: SettingsRowValues.homeSections(visibleRows: sections.visibleRowCount)))
                    }
                    .buttonStyle(TVSettingsPaneRowStyle())
                    .focused(focus, equals: .homeSections)
                    Button { showsStudios = true } label: {
                        PickerRowLabel(title: "Studios & Networks",
                                       value: Text(!tmdb.isConfigured ? "Needs sign-in" : studios.isEnabled ? "On" : "Off"))
                    }
                    .buttonStyle(TVSettingsPaneRowStyle())
                    Button { showsCollections = true } label: {
                        PickerRowLabel(title: "Collections", value: Text(collections.isEnabled ? "On" : "Off"))
                    }
                    .buttonStyle(TVSettingsPaneRowStyle())
                    .focused(focus, equals: .collections)
                    if provider == .emby {
                        TVSettingsToggleRow(title: "Combine Next Up with Continue Watching", isOn: sections.combineEmbyNextUp) {
                            sections.setCombineEmbyNextUp(!sections.combineEmbyNextUp)
                        }
                    } else if provider == .jellyfin {
                        TVSettingsToggleRow(title: "Combine Next Up with Continue Watching", isOn: sections.combineJellyfinNextUp) {
                            sections.setCombineJellyfinNextUp(!sections.combineJellyfinNextUp)
                        }
                    }
                }
                TVSettingsSectionHeader("STORAGE")
                TVSettingsGroup {
                    Button { router.path.append(TVSettingsCategory.metadata) } label: {
                        HStack(spacing: TVSettingsLayout.scaled(16)) {
                            TVSettingsRowLabel(title: "Home Cache")
                            Spacer(minLength: TVSettingsLayout.scaled(16))
                            Image(systemName: "chevron.right")
                                .font(.tvSettings(18, weight: .semibold))
                                .opacity(0.55)
                        }
                    }
                    .buttonStyle(TVSettingsPaneRowStyle())
                    .focused(focus, equals: .homeCache)
                }
            }
            .navigationDestination(isPresented: $showsHomeScreen) { HomeScreenPage() }
            .navigationDestination(isPresented: $showsStudios) { TVStudiosNetworksSettingsView() }
            .navigationDestination(isPresented: $showsHomeSections) { HomeSectionsEditorPage() }
            .navigationDestination(isPresented: $showsCollections) { TVHomeCollectionsSettingsView() }
            .onAppear {
                spotlight.refresh()
                sections.refresh()
                tmdb.reloadForCurrentProfile()
                studios.refresh()
                collections.refresh()
            }
            .onChange(of: registry.activeServerId) {
                sections.refresh()
                collections.refresh()
            }
        }
    }
}
#endif
