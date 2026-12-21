import Foundation
import Observation

/// Whether the server already puts Next Up inside Continue Watching for the
/// current profile. Vivid only reads it. When the server merges the rows,
/// Settings shows Combine Next Up with Continue Watching as on and locked;
/// otherwise Vivid can merge the two rows itself.
///
/// - Silo: the profile's `ui.next_up_mode` (`combined` unless `separate`).
/// - Emby before server-defined Home sections (4.10.0.4): Resume includes
///   Next Up when Next Up isn't one of the user's own Home sections.
/// - Newer Emby and Jellyfin give no reliable signal, so this stays false.
@Observable @MainActor
final class ServerNextUpMode {
    static let shared = ServerNextUpMode()

    /// Nil until the server answers for the current server and profile.
    private(set) var serverCombines: Bool?

    @ObservationIgnored private var identity: String?

    private var currentIdentity: String {
        "\(ServerRegistry.activeServerIDSnapshot ?? "")|\(AuthService.shared.profileId ?? "")"
    }

    func refresh() async {
        let requested = currentIdentity
        if identity != requested {
            identity = requested
            serverCombines = nil
        }
        do {
            let combines: Bool
            switch MediaServerProvider.active {
            case .silo:
                let response = try await VividAPI.shared.getEffectiveValues(keys: [.uiNextUpMode])
                combines = Self.isCombined(response.settings.first { $0.key == SettingKey.uiNextUpMode.rawValue }?.value)
            case .emby:
                combines = try await VividAPI.shared.homeNextUpMode().combined
            default:
                combines = false
            }
            guard currentIdentity == requested else { return }
            serverCombines = combines
        } catch {
            // Unknown: Vivid's own switch stays available.
        }
    }

    /// As Silo reads it: only "separate" splits the rows; an absent value
    /// has always meant combined.
    nonisolated static func isCombined(_ value: SettingJSONValue?) -> Bool {
        if case .string("separate")? = value { return false }
        return true
    }
}
