import Foundation
import Observation
import SwiftUI

/// Saved account IDs identify one server login and viewing profile. Only
/// language and subtitle matching preferences survive a new viewing.
@MainActor
@Observable
final class SeriesTrackPreferences {
    static let shared = SeriesTrackPreferences()

    struct Choice: Codable {
        var audio: String?
        var subtitles: PlayerViewModel.PrefsSnapshot?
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
        values[profile, default: [:]][series] = choice.audio == nil && choice.subtitles == nil ? nil : choice
        if values[profile]?.isEmpty == true { values[profile] = nil }
        save()
    }

    func clear(profile: String) {
        if values.removeValue(forKey: profile) != nil { save() }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(values) { defaults.set(data, forKey: key) }
    }
}

extension PlayerViewModel {
    func savedTracks(for detail: WatchDetail?) -> SeriesTrackPreferences.Choice? {
        guard detail?.type == "episode", let series = detail?.seriesId else { return nil }
        return SeriesTrackPreferences.shared.choices(for: seriesProfileID)[series]
    }
}

/// Saving or clearing a default leaves the current playback session alone.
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
                SeriesTrackPreferences.shared.update(profile: profile, series: series) {
                    if audio { $0.audio = audioLanguage }
                    else { $0.subtitles = PlayerViewModel.viewingSubtitlePrefs(for: subtitle) }
                }
                dismiss()
            }
            row(String(localized: "Reset to defaults"), enabled: audio ? saved?.audio != nil : saved?.subtitles != nil) {
                SeriesTrackPreferences.shared.update(profile: profile, series: series) {
                    if audio { $0.audio = nil }
                    else { $0.subtitles = nil }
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
