#if os(iOS) || os(tvOS)
import Foundation

/// Hide Episode Spoilers and its options, as a profile's devices share them.
/// They stay where the player settings keep them, and sync notices a change
/// by comparing them with what it saw last. The settings write every value
/// back as they load, so a value on its own doesn't say anyone chose it.
@MainActor
enum EpisodeSpoilerChoices {
    /// The four choices, all in one group.
    nonisolated static let group = "spoilers"
    private nonisolated static let hide = "hide", content = "what", home = "home", titles = "titles"

    /// The choices as saved for one partition of the player settings.
    private struct Saved: Codable, Equatable {
        var scope = EpisodeSpoilerScope.off.rawValue
        var content = EpisodeSpoilerContent.imagesAndDescriptions.rawValue
        var home = false
        var titles = false

        var fields: [String: SettingJSONValue] {
            [EpisodeSpoilerChoices.hide: .int(scope), EpisodeSpoilerChoices.content: .string(content),
             EpisodeSpoilerChoices.home: .bool(home), EpisodeSpoilerChoices.titles: .bool(titles)]
        }

        /// Takes in the choices this version knows, and leaves the rest.
        mutating func take(_ choices: SyncedChoices) {
            let fields = choices.groups[EpisodeSpoilerChoices.group] ?? [:]
            if case .int(let value)? = fields[EpisodeSpoilerChoices.hide]?.value, EpisodeSpoilerScope(rawValue: value) != nil {
                scope = value
            }
            if case .string(let value)? = fields[EpisodeSpoilerChoices.content]?.value, EpisodeSpoilerContent(rawValue: value) != nil {
                content = value
            }
            if case .bool(let value)? = fields[EpisodeSpoilerChoices.home]?.value { home = value }
            if case .bool(let value)? = fields[EpisodeSpoilerChoices.titles]?.value { titles = value }
        }
    }

    /// `PlayerSettings`' own names within a partition, which can't change.
    private static func key(_ name: String, _ scopeID: String) -> String {
        "player.serverDeviceSettings.\(scopeID).player.\(name)"
    }
    private static let hidesKey = "hideFutureEpisodeSpoilers", hidesAllKey = "hideAllUnwatchedEpisodes"
    private static let contentKey = "episodeSpoilerContent", homeKey = "hideEpisodeSpoilersOnHome"
    private static let titlesKey = "hideFutureEpisodeTitles"
    /// What sync saw last. It's in the partition, so it goes with it.
    private static let recordKey = "syncedSpoilerChoices"

    private struct Record: Codable, Equatable {
        var seen: Saved
        /// When each one changed that isn't in the sync record yet.
        var edits: [String: Date] = [:]
        /// The ones found already chosen that aren't there yet either.
        var undated: Set<String> = []
    }

    /// Nil until the partition's settings have loaded once.
    private static func saved(_ scopeID: String, _ defaults: UserDefaults) -> Saved? {
        guard defaults.object(forKey: key(hidesKey, scopeID)) != nil else { return nil }
        var saved = Saved()
        if defaults.bool(forKey: key(hidesKey, scopeID)) {
            let all = defaults.bool(forKey: key(hidesAllKey, scopeID))
            saved.scope = (all ? EpisodeSpoilerScope.allUnwatched : .later).rawValue
        }
        let content = defaults.string(forKey: key(contentKey, scopeID)).flatMap(EpisodeSpoilerContent.init(rawValue:))
        saved.content = (content ?? .imagesAndDescriptions).rawValue
        saved.home = defaults.bool(forKey: key(homeKey, scopeID))
        saved.titles = defaults.bool(forKey: key(titlesKey, scopeID))
        return saved
    }

    private static func record(_ scopeID: String, _ defaults: UserDefaults) -> Record? {
        defaults.data(forKey: key(recordKey, scopeID)).flatMap { try? JSONDecoder().decode(Record.self, from: $0) }
    }

    private static func save(_ record: Record, _ scopeID: String, _ defaults: UserDefaults) {
        guard Self.record(scopeID, defaults) != record, let data = try? JSONEncoder().encode(record) else { return }
        defaults.set(data, forKey: key(recordKey, scopeID))
    }

    /// Dates the changes made since the last look.
    ///
    /// The first time, there's nothing to compare with. A value nobody set
    /// is no choice, so only hiding, with the options it was used with, and
    /// options that aren't the usual ones count, undated.
    static func noteEdits(scopeID: String, defaults: UserDefaults = .standard, now: Date = Date()) {
        guard let saved = saved(scopeID, defaults) else { return }
        guard var record = record(scopeID, defaults) else {
            let usual = Saved().fields
            let isHiding = saved.scope != EpisodeSpoilerScope.off.rawValue
            let chosen = saved.fields.filter { isHiding || usual[$0.key] != $0.value }.keys
            save(Record(seen: saved, undated: Set(chosen)), scopeID, defaults)
            return
        }
        guard record.seen != saved else { return }
        let before = record.seen.fields
        for (field, value) in saved.fields where before[field] != value {
            record.edits[field] = now
            record.undated.remove(field)
        }
        record.seen = saved
        save(record, scopeID, defaults)
    }

    /// Reset Playback Settings chooses the usual value of every one, even of
    /// those that had it already: another device may have changed them since.
    static func noteReset(scopeID: String, defaults: UserDefaults = .standard, now: Date = Date()) {
        guard let saved = saved(scopeID, defaults) else { return }
        save(Record(seen: saved, edits: saved.fields.mapValues { _ in now }), scopeID, defaults)
    }

    /// Dates each change to the settings in use as it's made. Sync can look
    /// much later, by when another device may have had a later change.
    /// `changed` runs when there is one to send.
    static func watch(changed: @escaping @MainActor @Sendable () -> Void) {
        withObservationTracking {
            let settings = PlayerSettings.shared
            _ = (settings.episodeSpoilerScope, settings.episodeSpoilerContent)
            _ = (settings.hideEpisodeSpoilersOnHome, settings.hideFutureEpisodeTitles)
        } onChange: {
            Task { @MainActor in
                if let scopeID = PlayerSettings.currentScopeIdentifier {
                    noteEdits(scopeID: scopeID)
                    if record(scopeID, .standard)?.edits.isEmpty == false { changed() }
                }
                watch(changed: changed)
            }
        }
    }

    /// Adds what was chosen on this device to `known`, what the profile's
    /// devices agreed on last. Nil when there's nothing to add.
    static func changes(since known: @autoclosure () -> SyncedChoices?, scopeID: String,
                        defaults: UserDefaults = .standard, now: Date = Date()) -> SyncedChoices? {
        noteEdits(scopeID: scopeID, defaults: defaults, now: now)
        guard let saved = saved(scopeID, defaults), let record = record(scopeID, defaults),
              !record.edits.isEmpty || !record.undated.isEmpty else { return nil }
        var result = known() ?? SyncedChoices()
        for (field, date) in record.edits { result.set(saved.fields[field], group: group, field: field, now: date) }
        // Merging these with what's known lets any dated one win.
        for field in record.undated {
            result.groups[group, default: [:]][field] = SyncedChoices.Entry(value: saved.fields[field], changedAt: SyncedChoices.undated)
        }
        return result
    }

    /// Called once the changes above are safely in the sync record.
    static func noteSent(scopeID: String, defaults: UserDefaults = .standard) {
        if let saved = saved(scopeID, defaults) { save(Record(seen: saved), scopeID, defaults) }
    }

    /// Saves what the profile's devices agree on, and leaves an option they
    /// have nothing for as it is here. `settings` are the ones in use, when
    /// they are this partition's. Returns whether anything changed.
    @discardableResult
    static func install(_ choices: SyncedChoices, scopeID: String, defaults: UserDefaults = .standard,
                        settings: PlayerSettings? = nil) -> Bool {
        let before = saved(scopeID, defaults)
        var after = before ?? Saved()
        after.take(choices)
        guard before != after, choices.groups[group]?.isEmpty == false else { return false }
        let scope = EpisodeSpoilerScope(rawValue: after.scope) ?? .off
        let content = EpisodeSpoilerContent(rawValue: after.content) ?? .imagesAndDescriptions
        defaults.set(scope == .allUnwatched, forKey: key(hidesAllKey, scopeID))
        defaults.set(content.rawValue, forKey: key(contentKey, scopeID))
        defaults.set(after.home, forKey: key(homeKey, scopeID))
        defaults.set(after.titles, forKey: key(titlesKey, scopeID))
        defaults.set(scope != .off, forKey: key(hidesKey, scopeID))
        save(Record(seen: after), scopeID, defaults)
        if let settings { show(scopeID: scopeID, defaults: defaults, in: settings) }
        return true
    }

    /// Brings the settings in use in line with what's saved for them. Only
    /// these four, so nothing that a video on screen is playing with is read
    /// or written again.
    static func show(scopeID: String, defaults: UserDefaults = .standard, in settings: PlayerSettings) {
        guard let saved = saved(scopeID, defaults) else { return }
        let scope = EpisodeSpoilerScope(rawValue: saved.scope) ?? .off
        let content = EpisodeSpoilerContent(rawValue: saved.content) ?? .imagesAndDescriptions
        if settings.episodeSpoilerScope != scope { settings.episodeSpoilerScope = scope }
        if settings.episodeSpoilerContent != content { settings.episodeSpoilerContent = content }
        if settings.hideEpisodeSpoilersOnHome != saved.home { settings.hideEpisodeSpoilersOnHome = saved.home }
        if settings.hideFutureEpisodeTitles != saved.titles { settings.hideFutureEpisodeTitles = saved.titles }
    }

    /// Two devices that disagree without a date to go by: whichever hides
    /// more, or both when each hides something the other doesn't.
    nonisolated static func moreHidden(_ field: String, _ lhs: SettingJSONValue, _ rhs: SettingJSONValue) -> SettingJSONValue {
        switch (lhs, rhs) {
        case (.int(let left), .int(let right)): return .int(max(left, right))
        case (.bool(let left), .bool(let right)): return .bool(left || right)
        case (.string, .string) where field == content:
            return .string(EpisodeSpoilerContent.imagesAndDescriptions.rawValue)
        default: return SyncedChoices.eitherWay(field, lhs, rhs)
        }
    }
}
#endif
