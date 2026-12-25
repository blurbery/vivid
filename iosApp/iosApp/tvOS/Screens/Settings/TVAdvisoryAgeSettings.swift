#if os(tvOS)
import SwiftUI

/// Settings > General > Movies & Series on Apple TV: the Silo profile's Show
/// Advisory Age switch, which reads and writes `catalog.show_advisory_age`.
///
/// Its header, row and footer go straight into General's own stack, and
/// nothing does until the active server has said it has the setting for
/// this profile: on Emby and Jellyfin, on an older Silo server, and while
/// the first read is slow or has failed, General is as it was.
struct TVAdvisoryAgeSettingsSection: View {
    @State private var setting = SiloAdvisoryAgeSetting.shared

    private var footer: String {
        if setting.saveFailed { return String(localized: "Couldn't save. Try again") }
        return String(localized: "Applies to \(TVSettingsScope.profileName) and syncs through your Silo server.")
    }

    var body: some View {
        if let isOn = setting.isOn {
            TVSettingsSectionHeader(String(localized: "Movies & Series").uppercased())
            TVSettingsGroup {
                TVSettingsToggleRow(
                    title: "Show Advisory Age", isOn: isOn,
                    detail: "Show a suggested age, such as Common Sense 13+, on movie and series pages when your Silo server has one. It doesn’t limit what this profile can watch."
                ) {
                    Task { await setting.setOn(!isOn) }
                }
            }
            TVSettingsFooter(footer)
        }
    }
}
#endif
