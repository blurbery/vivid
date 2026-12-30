import Foundation

/// A quality saved in Settings, in the terms a start needs.
struct SavedQuality: Equatable, Sendable {
    /// An ``ApplePlaybackQuality`` id.
    let id: String
    /// Set for a capped mode, which can step down once while buffering.
    let fallbackMode: PlaybackFallbackMode?
    /// Nil is uncapped.
    let bitrateKbps: Int?
}

extension SavedQuality {
    /// One of Settings' choices, whose ids playback also uses.
    init(_ preset: VividQualityPreset) {
        self.init(id: preset.id, fallbackMode: PlaybackFallbackMode(rawValue: preset.id), bitrateKbps: preset.bitrateKbps)
    }
}

/// What a start takes from Settings > Playback. The playback bridge runs off
/// the main actor, where Settings changes these, so it reads them in one go
/// there rather than while they're being changed.
struct SavedStartSettings: Equatable, Sendable {
    let quality: SavedQuality
    let audioLanguage: String

    @MainActor
    static func current() -> SavedStartSettings {
        let settings = PlayerSettings.shared
        return SavedStartSettings(quality: settings.savedQuality, audioLanguage: settings.audioLanguage)
    }
}

/// Where a title's quality came from. Decided once, as the title starts, and
/// kept with its load, so a retry, seek, renewal or replan never moves it to
/// another quality because the network changed.
struct StartQuality: Equatable, Sendable {
    /// Settings > Playback > Mobile Data, for a title it applied to: one
    /// started on cellular, a Personal Hotspot or a network in Low Data Mode.
    /// Nil follows Settings > Playback > Quality.
    var mobileData: SavedQuality?
    /// The viewer changed the quality in the player, and the change held.
    var isViewersPick = false
}

extension PlayerSettings {
    /// Settings > Playback > Quality.
    var savedQuality: SavedQuality {
        SavedQuality(id: preferredQuality, fallbackMode: fallbackMode, bitrateKbps: maxBitrateKbps)
    }

    /// The Mobile Data choice, or nil for Same as Wi-Fi. An id this
    /// version doesn't offer counts as Same as Wi-Fi, and stays saved.
    var mobileDataPreset: VividQualityPreset? {
        VividQualityPresets.selectable.first { $0.id == mobileDataQualityID }
    }
}

extension PlayerViewModel {
    /// The quality `request` starts with if it starts a title now.
    func startQuality(for request: LoadRequest) -> StartQuality {
        var quality = request.startQuality
        #if os(iOS)
        quality.mobileData = Self.mobileDataQuality(
            settings.mobileDataPreset, isOnMobileData: isOnMobileData(),
            isInPrismSession: PrismCenter.shared.coordinator != nil,
            isDownload: request.offlineDownloadId != nil
        )
        #endif
        return quality
    }

    /// The Mobile Data choice, when it applies to a start. It doesn't to a
    /// download, which plays its own file, or in a Prism session.
    static func mobileDataQuality(
        _ choice: VividQualityPreset?, isOnMobileData: Bool, isInPrismSession: Bool, isDownload: Bool
    ) -> SavedQuality? {
        guard isOnMobileData, !isInPrismSession, !isDownload else { return nil }
        return choice.map { SavedQuality($0) }
    }

    /// What an AirPlay receiver is asked for in place of a Mobile Data choice:
    /// Settings > Playback > Quality, as the receiver fetches the stream
    /// itself. Nil when the title didn't start on one, or the viewer has
    /// picked a quality since.
    var airPlayReceiverSavedQuality: SavedQuality? {
        guard let start = lastLoadRequest?.startQuality, start.mobileData != nil, !start.isViewersPick else { return nil }
        return settings.savedQuality
    }
}
