import AVFoundation
import MediaAccessibility
import UIKit
import os

/// Whether the person has asked this device for audio description (Settings
/// > Accessibility > Audio Descriptions). Kept in memory, because the audio
/// choice is worked out for every Continue Watching card, off the main actor
/// too. Read again when it changes and when Vivid becomes active.
enum AudioDescriptionPreference {
    static var isOn: Bool { shared.value.withLock { $0 } }

    /// Whether the audible characteristics MediaAccessibility lists ask for
    /// described video.
    static func asksForDescription(_ characteristics: [String]) -> Bool {
        characteristics.contains(AVMediaCharacteristic.describesVideoForAccessibility.rawValue)
    }

    private static let shared = Store()

    private final class Store: Sendable {
        let value = OSAllocatedUnfairLock(initialState: false)

        init() {
            refresh()
            let settingsChanged = Notification.Name(kMAAudibleMediaSettingsChangedNotification as String)
            for name in [settingsChanged, UIApplication.didBecomeActiveNotification] {
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                    self?.refresh()
                }
            }
        }

        private func refresh() {
            let preferred = MAAudibleMediaCopyPreferredCharacteristics().takeRetainedValue() as? [String]
            let isOn = AudioDescriptionPreference.asksForDescription(preferred ?? [])
            value.withLock { $0 = isOn }
        }
    }
}
