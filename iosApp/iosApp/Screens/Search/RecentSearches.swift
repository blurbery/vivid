import Foundation
import Observation

/// Each saved profile's most recent searches on this device, newest first,
/// which Search offers before anything is typed. The same for Silo, Emby
/// and Jellyfin, since only the typed text is kept.
///
/// Saved in the app's standard defaults, like the Search All Profiles
/// switch: the Top Shelf never reads it and iCloud preference sync leaves it
/// alone, so it stays on this device. On Apple TV the standard defaults
/// belong to the native tvOS user, as the saved profiles do.
@Observable
@MainActor
final class RecentSearches {
    static let shared = RecentSearches()

    // Keep this key stable across app versions.
    static let storageKey = "vivid.search.recent.v1"
    /// How many searches each profile keeps.
    nonisolated static let limit = 6
    /// Longer text is cut to this many characters before it's saved.
    nonisolated static let maximumLength = 100

    @ObservationIgnored private let defaults: UserDefaults
    /// Searches by saved-profile ID.
    private var byProfile: [String: [String]]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        byProfile = defaults.dictionary(forKey: Self.storageKey) as? [String: [String]] ?? [:]
    }

    /// The profile's searches, newest first.
    func queries(for profileID: String?) -> [String] {
        guard let profileID else { return [] }
        return byProfile[profileID] ?? []
    }

    /// Puts the search first, dropping an earlier copy of it and the oldest
    /// search past the limit.
    func record(_ query: String, for profileID: String?) {
        guard let profileID else { return }
        let current = byProfile[profileID] ?? []
        let updated = Self.adding(query, to: current)
        guard updated != current else { return }
        byProfile[profileID] = updated
        persist()
    }

    func remove(_ query: String, for profileID: String?) {
        guard let profileID, let current = byProfile[profileID] else { return }
        let updated = current.filter { $0 != query }
        guard updated != current else { return }
        byProfile[profileID] = updated.isEmpty ? nil : updated
        persist()
    }

    func clear(for profileID: String?) {
        guard let profileID, byProfile.removeValue(forKey: profileID) != nil else { return }
        persist()
    }

    /// Forgets the searches of profiles no longer saved on this device, such
    /// as one deleted on another device through iCloud.
    func keepOnly(profileIDs: Set<String>) {
        let kept = byProfile.filter { profileIDs.contains($0.key) }
        guard kept.count != byProfile.count else { return }
        byProfile = kept
        persist()
    }

    /// The list with `query` first. Blank text leaves it as it is, and a
    /// search that differs only in case or accents replaces the older one.
    nonisolated static func adding(_ query: String, to list: [String], limit: Int = limit) -> [String] {
        let text = String(query.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maximumLength))
        guard !text.isEmpty else { return list }
        let older = list.filter {
            $0.compare(text, options: [.caseInsensitive, .diacriticInsensitive]) != .orderedSame
        }
        return Array(([text] + older).prefix(limit))
    }

    private func persist() {
        if byProfile.isEmpty {
            defaults.removeObject(forKey: Self.storageKey)
        } else {
            defaults.set(byProfile, forKey: Self.storageKey)
        }
    }
}
