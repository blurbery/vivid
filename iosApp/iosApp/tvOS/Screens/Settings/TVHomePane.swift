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
                        TVSettingsValueLabel(title: Text("Spotlight"),
                                             value: Text(verbatim: SettingsRowValues.spotlight(selectedRowIDs: spotlight.selectedRowIDs)), link: true)
                            .tvSettingsControl("Spotlight", detail: "Choose up to three Home rows for the Spotlight at the top of Home.")
                    }
                    .buttonStyle(TVSettingsPaneRowStyle())
                    .focused(focus, equals: .spotlight)
                    Button { showsHomeSections = true } label: {
                        TVSettingsValueLabel(title: Text("Home Sections"),
                                             value: Text(verbatim: SettingsRowValues.homeSections(visibleRows: sections.visibleRowCount)), link: true)
                            .tvSettingsControl("Home Sections", detail: "Show, hide and order the rows on Home.")
                    }
                    .buttonStyle(TVSettingsPaneRowStyle())
                    .focused(focus, equals: .homeSections)
                    Button { showsStudios = true } label: {
                        TVSettingsValueLabel(title: Text("Studios & Networks"),
                                             value: !tmdb.isConfigured ? Text("Needs sign-in") : studios.isEnabled ? Text("On") : Text("Off"), link: true)
                            .tvSettingsControl("Studios & Networks", detail: "A row of studio and network logos, pinned under the Spotlight.")
                    }
                    .buttonStyle(TVSettingsPaneRowStyle())
                    Button { showsCollections = true } label: {
                        TVSettingsValueLabel(title: Text("Collections"), value: Text(collections.isEnabled ? "On" : "Off"), link: true)
                            .tvSettingsControl("Collections", detail: "One row of your server’s collections, the last row on Home.")
                    }
                    .buttonStyle(TVSettingsPaneRowStyle())
                    .focused(focus, equals: .collections)
                    if provider == .emby {
                        TVSettingsToggleRow(title: "Combine Next Up with Continue Watching", isOn: sections.combineEmbyNextUp,
                                            detail: "Show one row instead of two.") {
                            sections.setCombineEmbyNextUp(!sections.combineEmbyNextUp)
                        }
                    } else if provider == .jellyfin {
                        TVSettingsToggleRow(title: "Combine Next Up with Continue Watching", isOn: sections.combineJellyfinNextUp,
                                            detail: "Show one row instead of two.") {
                            sections.setCombineJellyfinNextUp(!sections.combineJellyfinNextUp)
                        }
                    }
                }
                TVSettingsFooter(TVSettingsScope.synced)
                TVSettingsSectionHeader("STORAGE")
                TVSettingsGroup {
                    Button { router.path.append(TVSettingsCategory.metadata) } label: {
                        TVSettingsValueLabel(title: Text("Home Cache"), link: true)
                            .tvSettingsControl("Home Cache", detail: "Home rows saved on this device so Home opens quickly.")
                    }
                    .buttonStyle(TVSettingsPaneRowStyle())
                    .focused(focus, equals: .homeCache)
                }
                TVSettingsFooter("Home rows saved for \(TVSettingsScope.profileName) on this Apple TV.")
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
