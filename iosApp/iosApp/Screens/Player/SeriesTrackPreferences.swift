import Foundation
import Observation
import SwiftUI

/// Saved account IDs identify one server login and viewing profile. Only
/// language and subtitle matching preferences and the playback speed survive
/// a new viewing.
@MainActor
@Observable
final class SeriesTrackPreferences {
    static let shared = SeriesTrackPreferences()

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

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        values = defaults.data(forKey: key).flatMap {
            try? JSONDecoder().decode([String: [String: Choice]].self, from: $0)
        } ?? [:]
    }

    func activeChoice(series: String?) -> Choice? {
        guard let series else { return nil }
        return choices(for: TVSavedAccountStore.shared.activeID)[series]
    }

    func choices(for profile: String?) -> [String: Choice] {
        guard let profile else { return [:] }
        return values[profile] ?? [:]
    }

    func update(profile: String, series: String, change: (inout Choice) -> Void) {
        var choice = values[profile]?[series] ?? Choice()
        change(&choice)
        values[profile, default: [:]][series] = choice.isEmpty ? nil : choice
        if values[profile]?.isEmpty == true { values[profile] = nil }
        save()
    }

    func clear(profile: String) {
        if values.removeValue(forKey: profile) != nil { save() }
    }

    /// Forgets the speeds alone, for Reset Playback Settings.
    func clearSpeeds(profile: String) {
        let saved = choices(for: profile)
        guard saved.values.contains(where: { $0.speed != nil }) else { return }
        let kept = saved.compactMapValues { choice -> Choice? in
            var choice = choice
            choice.speed = nil
            return choice.isEmpty ? nil : choice
        }
        values[profile] = kept.isEmpty ? nil : kept
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(values) { defaults.set(data, forKey: key) }
    }
}

extension PlayerViewModel {
    func savedTracks(for detail: WatchDetail?) -> SeriesTrackPreferences.Choice? {
        guard detail?.type == "episode", let series = detail?.seriesId else { return nil }
        return seriesTracks.choices(for: seriesProfileID)[series]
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
        series.flatMap { seriesTracks.choices(for: seriesProfileID)[$0]?.speed }.map(PlayerSettings.clampPlaybackSpeed)
    }

    /// Called as each load learns what it opens. A reload of the same episode
    /// keeps the speed it plays at, so a reset made meanwhile waits for the
    /// next start.
    func takeSeriesSpeed(for detail: WatchDetail) {
        if let seriesSpeed, seriesSpeed.contentId == detail.contentId, seriesSpeed.profile == seriesProfileID { return }
        seriesSpeed = SeriesSpeed(profile: seriesProfileID, contentId: detail.contentId,
                                  rate: rememberedSpeed(seriesForSpeed(detail)))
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
        seriesTracks.update(profile: profile, series: series) { $0.speed = isNormal ? nil : speed }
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
                viewModel.seriesTracks.update(profile: profile, series: series) {
                    if audio { $0.audio = audioLanguage }
                    else { $0.subtitles = PlayerViewModel.viewingSubtitlePrefs(for: subtitle) }
                }
                dismiss()
            }
            row(String(localized: "Reset to defaults"),
                enabled: saved?.speed != nil || (audio ? saved?.audio != nil : saved?.subtitles != nil)) {
                viewModel.seriesTracks.update(profile: profile, series: series) {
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
