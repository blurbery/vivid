import Foundation

/// Vivid's typed settings for Emby accounts, kept on the device per server
/// and user. Emby has no settings contract of its own, so this answers the
/// `/api/v1/settings/values/*` and contract capability routes with the same
/// shapes a Silo server sends.
///
/// Rows are stored as one JSON object under
/// `vivid.emby.preferences.<server>.<user>`, keyed `<setting>.<scope>`, and
/// resolve device, then family, then profile, then the contract default.
actor EmbyLocalPreferences {
    static let shared = EmbyLocalPreferences()

    private static let scopes = ["profile", "profile_client", "profile_device"]
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// The contract's default values, which also answer Silo's on-device
    /// interface settings.
    // `nonisolated(unsafe)`: `[String: Any]` can't be `Sendable`, but this is
    // parsed once from the literal below into immutable JSON values and is
    // only read after that.
    nonisolated(unsafe) static let contractDefaults = (try? JSONSerialization.jsonObject(with: Data(#"""
{
  "catalog.metadata_language": null,
  "catalog.metadata_language_overrides": {},
  "downloads.default_quality": "original",
  "downloads.keep_watched": false,
  "downloads.wifi_only": true,
  "nav.primary_menu": null,
  "playback.audio_language": null,
  "playback.auto_play_next": true,
  "playback.auto_play_next_preview": false,
  "playback.auto_skip_credits": false,
  "playback.auto_skip_intro": false,
  "playback.auto_skip_recap": false,
  "playback.max_bitrate_kbps": null,
  "playback.next_up_prompt_seconds": 30,
  "playback.preferred_quality": "auto",
  "playback.show_forced_subtitles": true,
  "playback.subtitle_appearance": {
    "backgroundColor": "#000000",
    "backgroundOpacity": 75,
    "backgroundStyle": "shadow",
    "fontColor": "#ffffff",
    "fontFamily": "sans-serif",
    "fontSize": "large",
    "position": "bottom",
    "textOutline": false,
    "textOutlineColor": "#000000"
  },
  "playback.subtitle_language": null,
  "playback.subtitle_mode": "auto",
  "player.audio_sync_ms": 0,
  "player.dolby_vision_enabled": true,
  "player.dv_profile7_hdr10_fallback": false,
  "player.hdr_enabled": true,
  "player.match_frame_rate": false,
  "player.orientation_mode": "landscapeLocked",
  "player.passout_threshold": 3,
  "player.picture_in_picture_enabled": true,
  "player.playback_speed": 1.0,
  "player.resume_rewind_seconds": 7,
  "player.seek_cache_enabled": true,
  "player.sleep_timer_default_minutes": 30,
  "player.subtitle_sync_ms": 0,
  "player.video_gravity": "fit",
  "search.media_scope": "video",
  "subtitle.matches_device": false,
  "ui.card_overlays": null,
  "ui.card_presentation": {
    "caption": "title_metadata",
    "poster_size": "standard"
  },
  "ui.custom_css": null,
  "ui.custom_theme_vars": null,
  "ui.date_format": "auto",
  "ui.disabled_library_ids": null,
  "ui.high_contrast": false,
  "ui.library_order": null,
  "ui.library_page_state": null,
  "ui.next_up_mode": "combined",
  "ui.remember_library_page_state": true,
  "ui.sidebar_pins": null,
  "ui.text_scale": "default",
  "ui.text_weight": "default",
  "ui.theme": "midnight-cinema",
  "ui.time_format": "auto"
}
"""#.utf8))) as? [String: Any] ?? [:]

    nonisolated static func storageKey(serverID: String, userID: String) -> String {
        "vivid.emby.preferences." + serverID + "." + userID
    }

    /// Removes every setting kept on this device for a removed user.
    nonisolated static func forget(serverID: String, userID: String, defaults: UserDefaults = .standard) {
        LocalSettingsWrites.forget(storageKey(serverID: serverID, userID: userID), defaults: defaults)
    }

    func route(connection: EmbyConnection, method: String, path: [String], query: [String: String], body: sending [String: Any]) async throws -> sending Any {
        let generation = LocalSettingsWrites.current
        try await connection.validate()
        guard let account = connection.identity?.account, let user = connection.userID else { throw EmbyError.signInRequired }
        let storageKey = Self.storageKey(serverID: account.serverId, userID: user)
        return try apply(storageKey: storageKey, user: user, method: method, path: path, query: query, body: body, generation: generation)
    }

    /// The account's subtitle and audio settings, for watch details.
    func playbackValues(connection: EmbyConnection) async throws -> sending [String: Any] {
        let keys = "playback.subtitle_language,playback.subtitle_mode,playback.show_forced_subtitles,playback.audio_language"
        let result = try await route(
            connection: connection, method: "GET", path: ["api", "v1", "settings", "values", "effective"],
            query: ["keys": keys], body: [:]
        ) as? [String: Any]
        let pairs = (result?["settings"] as? [[String: Any]] ?? []).compactMap { row -> (String, Any)? in
            guard let key = row["key"] as? String, let value = row["value"] else { return nil }
            return (key, value)
        }
        return Dictionary(pairs) { _, last in last }
    }

    func apply(storageKey: String, user: String, method: String, path: [String], query: [String: String], body: sending [String: Any],
               generation: UInt64 = LocalSettingsWrites.current) throws -> sending Any {
        var rows = try loadRows(storageKey, generation: generation)
        switch path.last {
        case "capabilities":
            return Self.capabilities
        case "effective":
            let keys = (query["keys"] ?? "").split(separator: ",").map(String.init)
            return ["settings": keys.map { Self.effectiveValue($0, rows: rows) }, "revision": SettingKey.revision]
        default:
            break
        }

        guard path.count >= 5, let key = SettingKey(rawValue: path[4]), key != .navShortcuts else {
            throw EmbyError.unsupportedFeature
        }
        let scope = query["scope"] ?? "profile"
        guard Self.scopes.contains(scope) else { throw EmbyError.unsupportedFeature }
        let rowID = key.rawValue + "." + scope

        if method == "DELETE" {
            rows.removeValue(forKey: rowID)
            try save(rows, storageKey, generation: generation)
            return [String: Any]()
        }
        guard method == "PUT" else { throw EmbyError.unsupportedFeature }
        let value = body["value"] ?? NSNull()
        if key == .navPrimaryMenu, !(value is NSNull) {
            let preference: PrimaryMenuPreference = try EmbyAdapter.decode(value)
            guard preference.isValid else { throw EmbyError.invalidResponse }
        }
        var row: [String: Any] = ["key": key.rawValue, "scope": scope, "profile_id": user, "value": value, "revision": 1]
        if let family = query["client_family"] { row["client_family"] = family }
        if let device = query["device_id"] { row["device_id"] = device }
        // A null value clears the scope.
        rows[rowID] = value is NSNull ? nil : row
        try save(rows, storageKey, generation: generation)
        return row
    }

    private static var capabilities: [String: Any] {
        [
            "api_version": 1,
            "revision": SettingKey.revision,
            "contract_etag": "vivid-local-emby",
            "definition_count": contractDefaults.count,
            "scopes": scopes,
            "supports_batched_effective": true,
            "supports_idempotent_writes": true,
            "supports_atomic_shortcuts": false,
        ]
    }

    private static func effectiveValue(_ key: String, rows: [String: [String: Any]]) -> [String: Any] {
        let row = rows[key + ".profile_device"] ?? rows[key + ".profile_client"] ?? rows[key + ".profile"]
        var value: [String: Any] = [
            "key": key,
            "value": row?["value"] ?? contractDefaults[key] ?? NSNull(),
            "source": row?["scope"] ?? "default",
            "constrained": false,
        ]
        for field in ["scope", "profile_id", "client_family", "device_id"] { value[field] = row?[field] }
        return value
    }

    /// The stored rows. Rows for the retired `nav.shortcuts` setting are
    /// dropped, and the store saved without them.
    private func loadRows(_ storageKey: String, generation: UInt64) throws -> [String: [String: Any]] {
        let stored = defaults.data(forKey: storageKey)
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: [String: Any]] } ?? [:]
        let rows = stored.filter { !$0.key.hasPrefix("nav.shortcuts.") }
        if rows.count != stored.count { try save(rows, storageKey, generation: generation) }
        return rows
    }

    private func save(_ rows: [String: [String: Any]], _ storageKey: String, generation: UInt64) throws {
        let data = try JSONSerialization.data(withJSONObject: rows)
        try LocalSettingsWrites.save(data, for: storageKey, defaults: defaults, generation: generation)
    }
}
