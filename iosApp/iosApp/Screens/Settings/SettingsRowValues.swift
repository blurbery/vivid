import Foundation

/// What a Settings row shows at its trailing edge, and the Requests page's
/// note for a Silo profile, worked out from saved values. Nothing here
/// stores anything.
enum SettingsRowValues {
    /// The Spotlight row: Automatic until a choice is saved, Off for a saved
    /// choice of no rows, otherwise how many of the three places are used.
    static func spotlight(selectedRowIDs: [String]?) -> String {
        guard let selectedRowIDs else { return String(localized: "Automatic") }
        if selectedRowIDs.isEmpty { return String(localized: "Off") }
        return String(localized: "\(selectedRowIDs.count) of \(spotlightRows)",
                      comment: "Settings row value: how many are chosen, of how many can be, such as 2 of 3 or 10 of 12")
    }

    /// The Home Sections row: how many rows show on Home, of the limit.
    static func homeSections(visibleRows: Int) -> String {
        String(localized: "\(visibleRows) of \(HomeSectionPreferences.maximumVisibleRows)",
               comment: "Settings row value: how many are chosen, of how many can be, such as 2 of 3 or 10 of 12")
    }

    /// The most Home rows the Spotlight draws from.
    static let spotlightRows = 3

    /// Whether a Silo profile's server is set up to take requests: the
    /// light on the Requests page.
    enum SiloRequestsStatus {
        case configured, notConfigured, checking
        /// The check itself failed, so whether Silo takes requests isn't known.
        case unchecked

        var label: String {
            switch self {
            case .configured: String(localized: "Configured")
            case .notConfigured: String(localized: "Not configured")
            case .checking: String(localized: "Checking…")
            case .unchecked: String(localized: "Couldn’t check", comment: "Settings > Requests: Silo's request check failed, so Vivid doesn't know whether it takes requests")
            }
        }

        /// Green or red only for an answer; no light while checking or after a failed check.
        var showsLight: Bool { self == .configured || self == .notConfigured }
    }

    /// Nil for a profile that isn't on Silo, which has no such service.
    /// Green only when Silo has requests on, set up and allowed for this
    /// profile; still checking, or a check that failed, shows no light.
    static func siloRequestsStatus(availability: RequestsFeatureStore.Availability, isSilo: Bool) -> SiloRequestsStatus? {
        guard isSilo else { return nil }
        switch availability {
        case .usable: return .configured
        case .unknown: return .checking
        case .failed: return .unchecked
        case .unavailable, .denied: return .notConfigured
        }
    }

    /// The line under the Seerr connection on a Silo profile whose server
    /// answers for requests itself, or refuses this profile. Nil when the
    /// Seerr connection is what requests use, or would be.
    static func seerrNote(availability: RequestsFeatureStore.Availability, isSilo: Bool, serverName: String) -> String? {
        guard isSilo else { return nil }
        switch availability {
        case .usable:
            return String(localized: "Requests from this profile go to \(serverName). Seerr is used only when Vivid can’t confirm that \(serverName) takes requests.",
                          comment: "Settings > Requests, under the Seerr connection, on a Silo profile whose server takes requests itself. Both placeholders are the server's name")
        case .denied:
            return String(localized: "This server doesn’t let this profile make requests.",
                          comment: "Settings > Requests, under the Seerr connection, on a Silo profile the server refuses requests for")
        case .unknown, .failed, .unavailable:
            return nil
        }
    }
}
