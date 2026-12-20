#if os(tvOS)
import SwiftUI

/// What Home has saved on this Apple TV, one row per section with a bin to
/// clear it.
struct TVHomeMetadataSettingsPane: View {
    @State private var cache = TVHomeMetadataCache.shared

    var body: some View {
        VStack(alignment: .leading, spacing: TVSettingsLayout.scaled(12)) {
            TVSettingsGroup {
                ForEach(cache.statuses) { status in
                    TVHomeMetadataStatusRow(status: status) {
                        cache.clear(status.id)
                        SettingsMiniatureModel.shared.forgetCached(status.id)
                    }
                }
            }
            TVSettingsFooter("Spotlight and your enabled Home rows are saved on this Apple TV for the current server and profile. Each row keeps up to 20 items; Spotlight keeps up to 10 slides.")
            TVSettingsFooter("New Home data replaces stale items automatically. Use a bin to clear a section’s saved metadata and unused artwork. It caches again the next time Home refreshes.")
            if let error = cache.storageError { TVSettingsFooter(error) }
        }
        .onAppear { cache.activate() }
    }
}

private struct TVHomeMetadataStatusRow: View {
    let status: TVHomeMetadataCache.Status
    let clear: () -> Void

    private var summary: String {
        guard let date = status.updatedAt else { return String(localized: "Not cached") }
        let saved = String(localized: "\(status.count) items saved")
        let updated = String(localized: "Updated \(date.formatted(date: .abbreviated, time: .shortened))")
        return [saved, updated].joined(separator: " · ")
    }

    var body: some View {
        Button(action: clear) {
            HStack(spacing: 24) {
                TVSettingsValueLabel(title: Text(verbatim: status.title), subtitle: Text(verbatim: summary))
                Image(systemName: "trash")
                    .font(.tvSettings(24))
                    .opacity(0.68)
            }
        }
        .buttonStyle(TVSettingsPaneRowStyle())
        .accessibilityLabel("Clear \(status.title) cache")
        .accessibilityValue(Text(verbatim: summary))
    }
}
#endif
