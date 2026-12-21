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

    private var answer: (identity: String, combines: Bool)?
    /// Only the latest read may answer, so a slow reply for another profile
    /// can't land after a newer one.
    @ObservationIgnored private var generation = 0

    /// Nil until the server answers for the current server and profile.
    var serverCombines: Bool? {
        guard let answer, answer.identity == Self.currentIdentity else { return nil }
        return answer.combines
    }

    /// The server and profile a Settings page should read again for.
    static var currentIdentity: String {
        "\(ServerRegistry.activeServerIDSnapshot ?? "")|\(AuthService.shared.profileId ?? "")"
    }

    func refresh() async {
        generation += 1
        let request = generation
        let requested = Self.currentIdentity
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
            guard request == generation, Self.currentIdentity == requested else { return }
            answer = (requested, combines)
        } catch {
            // Unknown: Vivid's own switch becomes available, unless a newer
            // read or another profile has answered since.
            guard request == generation, Self.currentIdentity == requested else { return }
            answer = nil
        }
    }

    /// As Silo reads it: only "separate" splits the rows; an absent value
    /// has always meant combined.
    nonisolated static func isCombined(_ value: SettingJSONValue?) -> Bool {
        if case .string("separate")? = value { return false }
        return true
    }
}
