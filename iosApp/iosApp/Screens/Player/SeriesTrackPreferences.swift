import Foundation
import Observation
import SwiftUI

/// Saved account IDs identify one server login and viewing profile. Only
/// language and subtitle matching preferences and the playback speed survive
/// a new viewing. They follow the profile to its other devices through
/// private iCloud (see `SyncedChoices`).
@MainActor
@Observable
final class SeriesTrackPreferences {
    static let shared: SeriesTrackPreferences = {
        let preferences = SeriesTrackPreferences()
        preferences.changed = { ChoicesCloudSync.shared.choicesChanged() }
        return preferences
    }()

    struct Choice: Codable {
        var audio: String?
        var subtitles: PlayerViewModel.PrefsSnapshot?
        /// Missing from what versions before December 2026 saved, and ignored
        /// by them. Never normal speed, which is no choice at all.
        var speed: Double?

        var isEmpty: Bool { audio == nil && subtitles == nil && speed == nil }
    }

    private let defaults: UserDefaults
    private let key = "vivid.seriesTracks.v1"
    private var values: [String: [String: Choice]]
    /// When each choice was last made or forgotten, by profile. Kept beside
    /// the choices, which earlier versions read.
    private let changesKey = "vivid.seriesTracks.changes.v1"
    @ObservationIgnored private var changes: [String: SyncedChoices]
    @ObservationIgnored private var holds: [Hold] = []
    /// Runs after someone changes a choice here, not when one arrives.
    @ObservationIgnored var changed: @MainActor () -> Void = {}

    init(defaults: UserDefaults = .standard, now: Date = Date()) {
        self.defaults = defaults
        values = defaults.data(forKey: key).flatMap {
            try? JSONDecoder().decode([String: [String: Choice]].self, from: $0)
        } ?? [:]
        changes = defaults.data(forKey: changesKey).flatMap {
            try? JSONDecoder().decode([String: SyncedChoices].self, from: $0)
        } ?? [:]
        let before = changes
        let speeds = speedCount
        // Versions from before speeds were remembered drop every one as they
        // save anything, so with none left a missing speed isn't a choice.
        let dropsSpeeds = speeds == 0
        for profile in Set(values.keys).union(changes.keys) {
            followEarlierVersion(profile: profile, dropsSpeeds: dropsSpeeds, now: now)
        }
        if changes != before || speedCount != speeds { save() }
    }

    private var speedCount: Int { values.values.reduce(0) { $0 + $1.values.filter { $0.speed != nil }.count } }

    /// Earlier versions change the choices and leave their dates behind.
    private func followEarlierVersion(profile: String, dropsSpeeds: Bool, now: Date) {
        let saved = values[profile] ?? [:]
        guard var dated = changes[profile] else {
            // Remembered before changes were dated, so any dated one beats it.
            for (series, choice) in saved {
                for (field, value) in choice.synced {
                    changes[profile, default: SyncedChoices()].groups[series, default: [:]][field.rawValue] =
                        SyncedChoices.Entry(value: value, changedAt: SyncedChoices.undated)
                }
            }
            return
        }
        // Since the last change made here, someone went back to an earlier
        // version and changed these.
        var differs = false
        var restored: [String: Choice] = [:]
        for series in Set(saved.keys).union(dated.groups.keys) {
            var choice = saved[series] ?? Choice()
            for field in Choice.Field.allCases {
                let entry = dated.groups[series]?[field.rawValue]
                if field == .speed, dropsSpeeds, choice.speed == nil, entry?.value != nil {
                    choice.set(entry?.value, field: field)
                    restored[series] = choice
                    continue
                }
                var known = Choice()
                known.set(entry?.value, field: field)
                // Only a later version can read it, so it isn't compared.
                if entry?.value != nil, known.isEmpty { continue }
                let value = choice.synced[field]
                guard known.synced[field] != value else { continue }
                dated.set(value, group: series, field: field.rawValue, now: now)
                differs = true
            }
        }
        // All of them gone can be the profile removed there, or signed in to
        // again. What its other devices have is asked for then, rather than
        // every choice being forgotten on them.
        if saved.isEmpty {
            if differs || !restored.isEmpty { changes[profile] = nil }
            return
        }
        for (series, choice) in restored { set(choice, profile: profile, series: series) }
        if differs { changes[profile] = dated }
    }

    func activeChoice(series: String?) -> Choice? {
        guard let series else { return nil }
        return choices(for: TVSavedAccountStore.shared.activeID)[series]
    }

    func choices(for profile: String?) -> [String: Choice] { profile.flatMap { values[$0] } ?? [:] }

    /// The same for the title `player` has open, which keeps what its series
    /// had when it opened.
    func choices(for profile: String?, in player: PlayerViewModel) -> [String: Choice] {
        var result = choices(for: profile)
        for hold in holds where hold.profile == profile && hold.player === player && hold.isPlaying {
            result[hold.series] = hold.choice
        }
        return result
    }

    /// `chosen` are the ones the person has just picked or reset, which count
    /// as changed now even when they were that already: another device may
    /// have had a change since that hasn't arrived.
    func update(profile: String, series: String, chosen: Set<Choice.Field> = [], now: Date = Date(),
                change: (inout Choice) -> Void) {
        apply(change, profile: profile, series: series, chosen: chosen, now: now)
        save()
        changed()
    }

    private func apply(_ change: (inout Choice) -> Void, profile: String, series: String, chosen: Set<Choice.Field>, now: Date) {
        let before = values[profile]?[series] ?? Choice()
        var choice = before
        change(&choice)
        set(choice, profile: profile, series: series)
        let old = before.synced, new = choice.synced
        for field in Choice.Field.allCases where chosen.contains(field) || old[field] != new[field] {
            changes[profile, default: SyncedChoices()].set(new[field], group: series, field: field.rawValue, now: now)
        }
        for index in holds.indices where holds[index].profile == profile && holds[index].series == series {
            var held = holds[index].choice ?? Choice()
            change(&held)
            holds[index].choice = held.isEmpty ? nil : held
        }
    }

    private func set(_ choice: Choice, profile: String, series: String) {
        values[profile, default: [:]][series] = choice.isEmpty ? nil : choice
        if values[profile]?.isEmpty == true { values[profile] = nil }
    }

    func clear(profile: String) {
        holds.removeAll { $0.profile == profile }
        let hadChanges = changes.removeValue(forKey: profile) != nil
        if values.removeValue(forKey: profile) != nil || hadChanges { save() }
    }

    /// Forgets the speeds alone, for Reset Playback Settings, which resets
    /// the spoiler options too.
    func clearSpeeds(profile: String, now: Date = Date()) {
        if self === Self.shared, let scope = PlayerSettings.currentScopeIdentifier {
            EpisodeSpoilerChoices.noteReset(scopeID: scope)
        }
        changes[profile, default: SyncedChoices()].reset(field: Choice.Field.speed.rawValue, now: now)
        for (series, var choice) in values[profile] ?? [:] where choice.speed != nil {
            choice.speed = nil
            set(choice, profile: profile, series: series)
        }
        for index in holds.indices where holds[index].profile == profile { holds[index].choice?.speed = nil }
        save()
        changed()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(values) { defaults.set(data, forKey: key) }
        if let data = try? JSONEncoder().encode(changes) { defaults.set(data, forKey: changesKey) }
    }

    // MARK: Other devices

    /// What this profile's devices share, or nil when nothing was ever
    /// remembered here.
    func syncedChoices(for profile: String) -> SyncedChoices? { changes[profile] }

    /// Takes in what the profile's other devices changed. Only a choice whose
    /// latest change came from elsewhere is touched, and one this version
    /// can't read is left as it is here.
    func merge(_ remote: SyncedChoices, profile: String) {
        let saved = changes[profile] ?? SyncedChoices()
        // When the profile was last removed is for the record to say: this
        // device can remember it from another iCloud account.
        var local = saved
        local.resetAt = nil
        let merged = SyncedChoices.merged(local, remote)
        guard merged != saved else { return }
        for series in Set(local.groups.keys).union(merged.groups.keys) {
            var choice = values[profile]?[series] ?? Choice()
            for field in Choice.Field.allCases {
                let entry = merged.groups[series]?[field.rawValue]
                if entry != local.groups[series]?[field.rawValue] { choice.set(entry?.value, field: field) }
            }
            set(choice, profile: profile, series: series)
        }
        changes[profile] = merged
        save()
    }

    /// Keeps what was remembered for the series on screen as it was when its
    /// title opened. A reload of the title reads it again, and must not play
    /// it any differently for a choice that has since arrived from another
    /// device. Changes made here still count.
    func hold(series: String?, for player: PlayerViewModel) {
        release(player)
        guard let series, let profile = player.seriesSpeed?.profile, let title = player.seriesSpeed?.contentId else { return }
        holds.append(Hold(player: player, title: title, profile: profile, series: series, choice: values[profile]?[series]))
    }

    func release(_ player: PlayerViewModel) {
        holds.removeAll { $0.player == nil || $0.player === player }
    }

    private struct Hold {
        weak var player: PlayerViewModel?
        let title: String
        let profile: String
        let series: String
        var choice: Choice?

        /// Until the player is closed or asked for another title.
        @MainActor var isPlaying: Bool {
            guard let player, !player.isDisposed else { return false }
            return player.seriesSpeed?.contentId == title && player.seriesSpeed?.profile == profile
        }
    }
}

/// How a remembered choice is written for the profile's other devices.
extension SeriesTrackPreferences.Choice {
    enum Field: String, CaseIterable {
        case audio = "a", subtitles = "s", speed = "p"
    }

    var synced: [Field: SettingJSONValue] {
        var fields: [Field: SettingJSONValue] = [:]
        if let audio { fields[.audio] = .string(audio) }
        if let subtitles, let value = Self.shortened(subtitles) { fields[.subtitles] = value }
        // As a whole number reads back.
        if let speed { fields[.speed] = Int(exactly: speed).map { .int($0) } ?? .double(speed) }
        return fields
    }

    /// Nil forgets the choice.
    mutating func set(_ value: SettingJSONValue?, field: Field) {
        switch (field, value) {
        case (.audio, nil): audio = nil
        case (.audio, .string(let language)): audio = language
        case (.subtitles, nil): subtitles = nil
        case (.subtitles, .object(let fields)): subtitles = Self.restored(fields) ?? subtitles
        case (.speed, nil): speed = nil
        case (.speed, .int(let rate)): speed = PlayerSettings.clampPlaybackSpeed(Double(rate))
        case (.speed, .double(let rate)): speed = PlayerSettings.clampPlaybackSpeed(rate)
        default: break
        }
    }

    /// Everything off. Only what differs from it is sent, so that hundreds
    /// of series fit.
    private static let plainSubtitles: [String: SettingJSONValue] = json(PlayerViewModel.PrefsSnapshot(
        preferredLanguage: nil, additionalPreferredLanguages: [], mode: nil,
        showForced: false, forcedOnly: false, preferAccessibilityTracks: false,
        disableWhenNoLanguageMatch: false, trackSignature: nil
    )) ?? [:]

    private static func json(_ subtitles: PlayerViewModel.PrefsSnapshot) -> [String: SettingJSONValue]? {
        (try? JSONEncoder().encode(subtitles)).flatMap { try? JSONDecoder().decode([String: SettingJSONValue].self, from: $0) }
    }

    private static func shortened(_ subtitles: PlayerViewModel.PrefsSnapshot) -> SettingJSONValue? {
        let plain = plainSubtitles
        return json(subtitles).map { .object($0.filter { plain[$0.key] != $0.value }) }
    }

    private static func restored(_ fields: [String: SettingJSONValue]) -> PlayerViewModel.PrefsSnapshot? {
        let whole = plainSubtitles.merging(fields) { _, sent in sent }
        return (try? JSONEncoder().encode(whole))
            .flatMap { try? JSONDecoder().decode(PlayerViewModel.PrefsSnapshot.self, from: $0) }
    }
}

extension PlayerViewModel {
    func savedTracks(for detail: WatchDetail?) -> SeriesTrackPreferences.Choice? {
        guard detail?.type == "episode", let series = detail?.seriesId else { return nil }
        return seriesTracks.choices(for: seriesProfileID, in: self)[series]
    }

    /// The speed the episode playing has of its own.
    struct SeriesSpeed {
        let profile: String?
        /// Nil while the title loads: its details can still change the rate.
        let contentId: String?
        /// Nil follows the saved speed.
        var rate: Double?
    }

    /// The series a speed is remembered for. A download's own record names it
    /// when its manifest doesn't, as offline Next Up goes by it.
    private func seriesForSpeed(_ detail: WatchDetail) -> String? {
        guard detail.type == "episode" else { return nil }
        if let series = detail.seriesId, !series.isEmpty { return series }
        return offlinePlaybackContext?.seriesKey
    }

    /// Called as a title is asked for. Its speed is its own from here: the
    /// title before it leaves neither its series' speed nor a pick behind.
    /// Cinema intros are part of their movie's start, and a reload asks for
    /// the same title.
    func expectSpeed(for request: LoadRequest) {
        let title = request.cinemaIntro == nil ? request.contentId : cinemaIntroQueue?.feature.contentId
        guard title != speedTitle else { return }
        speedTitle = title
        speedPickedWhileLoading = nil
        // The queue and Next Up name the series before the server does.
        let series = pendingQueueEntry?.contentId == title ? pendingQueueEntry?.seriesId
            : nextUpEpisode?.contentId == title ? nextUpEpisode?.seriesId : nil
        seriesSpeed = SeriesSpeed(profile: seriesProfileID, contentId: nil, rate: rememberedSpeed(series))
    }

    private func rememberedSpeed(_ series: String?) -> Double? {
        series.flatMap { seriesTracks.choices(for: seriesProfileID, in: self)[$0]?.speed }.map(PlayerSettings.clampPlaybackSpeed)
    }

    /// Called as each load learns what it opens. A reload of the same episode
    /// keeps the speed it plays at, so a reset made meanwhile waits for the
    /// next start.
    func takeSeriesSpeed(for detail: WatchDetail) {
        if let seriesSpeed, seriesSpeed.contentId == detail.contentId, seriesSpeed.profile == seriesProfileID { return }
        let series = seriesForSpeed(detail)
        seriesTracks.release(self)
        seriesSpeed = SeriesSpeed(profile: seriesProfileID, contentId: detail.contentId, rate: rememberedSpeed(series))
        seriesTracks.hold(series: series, for: self)
    }

    /// Whether the title loaded has reached its first picture or sound, so a
    /// speed picked now can be saved.
    var titleHasOpened: Bool {
        currentWatchDetail != nil && activeVividLoadEpoch != nil && startedVividLoadEpoch == activeVividLoadEpoch
    }

    /// Saves a speed picked for the title that has opened: its series', or
    /// the saved speed.
    func saveSpeed(_ speed: Double) {
        speedPickedWhileLoading = nil
        if !rememberSeriesSpeed(speed) { settings.setPlaybackSpeed(speed) }
    }

    /// Remembers a speed picked during an episode for its series, leaving the
    /// saved speed to everything else. Normal speed forgets it, and is saved
    /// as well so that the next episode is normal too. False for a film, or
    /// without a profile to remember it for: the pick is then the saved speed.
    private func rememberSeriesSpeed(_ speed: Double) -> Bool {
        guard let profile = seriesProfileID, let detail = currentWatchDetail,
              let series = seriesForSpeed(detail) else { return false }
        seriesSpeed = SeriesSpeed(profile: profile, contentId: detail.contentId, rate: speed)
        // Another profile was chosen while this one's episode plays on in
        // Picture in Picture: the pick is for this episode only.
        guard profile == viewingProfile() else { return true }
        let isNormal = PlaybackSpeedOptions.isSame(speed, 1)
        seriesTracks.update(profile: profile, series: series, chosen: [.speed]) { $0.speed = isNormal ? nil : speed }
        if isNormal { settings.setPlaybackSpeed(1) }
        return true
    }
}

/// Saving or clearing a default leaves the current playback session alone.
/// Either menu's reset forgets the series' speed too.
struct SeriesTrackActions: View {
    let viewModel: PlayerViewModel
    let audio: Bool
    /// Plain menu buttons, for Apple TV's Subtitles menu.
    var menuButtons = false
    var dismiss: () -> Void = {}

    var body: some View {
        if let profile = viewModel.seriesProfileID, profile == TVSavedAccountStore.shared.activeID,
           let detail = viewModel.currentWatchDetail, detail.type == "episode",
           let series = detail.seriesId, !series.isEmpty {
            let saved = viewModel.savedTracks(for: detail)
            let audioLanguage = viewModel.audioTracks.first { $0.trackId == viewModel.selectedAudioId }
                .flatMap { viewModel.viewingAudioLanguage(for: $0) }
            let subtitle = viewModel.subtitleTracks.first { $0.trackId == viewModel.viewerSubtitleId }
            let canRemember = audio ? audioLanguage != nil : (viewModel.viewerSubtitleId == nil || subtitle != nil)
            row(String(localized: "Remember for this series"), enabled: canRemember) {
                viewModel.seriesTracks.update(profile: profile, series: series, chosen: [audio ? .audio : .subtitles]) {
                    if audio { $0.audio = audioLanguage }
                    else { $0.subtitles = PlayerViewModel.viewingSubtitlePrefs(for: subtitle) }
                }
                dismiss()
            }
            row(String(localized: "Reset to defaults"),
                enabled: saved?.speed != nil || (audio ? saved?.audio != nil : saved?.subtitles != nil)) {
                viewModel.seriesTracks.update(profile: profile, series: series, chosen: [audio ? .audio : .subtitles, .speed]) {
                    if audio { $0.audio = nil }
                    else { $0.subtitles = nil }
                    $0.speed = nil
                }
                dismiss()
            }
        }
    }

    @ViewBuilder
    private func row(_ name: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        #if os(tvOS)
        if menuButtons {
            Button(name, action: action).disabled(!enabled)
        } else {
            TVPlayerInfoHUD.HUDTrackRow(name: name, attributes: nil, isSelected: false, isDisabled: !enabled, action: action)
        }
        #else
        TrackSelectionRow(name: name, attributes: nil, isSelected: false, isDisabled: !enabled, action: action)
        #endif
    }
}
