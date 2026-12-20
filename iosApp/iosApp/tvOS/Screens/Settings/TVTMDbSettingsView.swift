#if os(tvOS)
import SwiftUI

/// TMDb's plugin page. There's nothing to set up: it shows whether TMDb is
/// available and TMDb's required attribution.
struct TVTMDbSettingsView: View {
    @State private var store = TVTMDbStore.shared

    var body: some View {
        TVPluginPage(title: "TMDb") {
            TVSettingsGroup {
                TVSettingsInfoRow(title: "Status",
                                  value: store.isConfigured ? String(localized: "Connected") : String(localized: "Not available"),
                                  showsConnectedDot: store.isConfigured)
            }
            VStack(alignment: .leading, spacing: 0) {
                TVSettingsFooter(TVSettingsScope.footer(
                    String(localized: "Trailers open in the YouTube app, which must be installed on your Apple TV."),
                    String(localized: "Nothing to set up.")))
                TVTMDbAttribution()
            }
            .focusable()
            .focusEffectDisabled()
        }
    }
}

/// TMDb's logo and notice, as its terms require.
struct TVTMDbAttribution: View {
    var body: some View {
        VStack(alignment: .leading, spacing: TVSettingsLayout.scaled(16)) {
            Image("TMDbAttributionLogo").resizable().scaledToFit()
                .frame(width: TVSettingsLayout.scaled(140), height: TVSettingsLayout.scaled(54)).accessibilityLabel("TMDB")
            // TMDB's required notice stays in English.
            Text(verbatim: "This product uses the TMDB API but is not endorsed or certified by TMDB.")
                .font(.tvSettings(19)).foregroundStyle(.secondary)
            Text(verbatim: "themoviedb.org").font(.tvSettings(19)).foregroundStyle(.secondary)
        }
        .padding(TVSettingsLayout.scaled(24))
    }
}
#endif
