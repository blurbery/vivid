#if os(iOS)
import SwiftUI

/// Settings > General > Movies & Series: the Silo profile's Show Advisory Age
/// switch, which reads and writes `catalog.show_advisory_age`.
///
/// It's left out, heading and all, until the active server has said it has
/// the setting for this profile: on Emby and Jellyfin, on an older Silo
/// server, and while the first read is slow or has failed.
struct AdvisoryAgeSettingsGroup: View {
    @State private var setting = SiloAdvisoryAgeSetting.shared

    private var footer: String? {
        if setting.saveFailed { return String(localized: "Couldn't save. Try again") }
        return HomeSettingsCopy.profile.map { String(localized: "Applies to \($0) and syncs through your Silo server.") }
    }

    var body: some View {
        // Zero height while the switch isn't offered, so General is as it was.
        VStack(alignment: .leading, spacing: 0) {
            if setting.isOffered {
                HomeSettingsGroup(heading: PhoneSettingsSectionHeader("Movies & Series"), footer: footer) {
                    Toggle(isOn: Binding(get: { setting.showsAge }, set: { value in
                        Task { await setting.setOn(value) }
                    })) {
                        // The same title and caption as Playback's described rows.
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Show Advisory Age")
                            Text("Show a suggested age, such as Common Sense 13+, on movie and series pages when your Silo server has one. It doesn’t limit what this profile can watch.")
                                .font(.caption)
                                .foregroundStyle(SettingsStagePalette.secondary)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .homeSettingsRow()
                }
            }
        }
        .task(id: ServerNextUpMode.currentIdentity) { await setting.refresh() }
    }
}
#endif
