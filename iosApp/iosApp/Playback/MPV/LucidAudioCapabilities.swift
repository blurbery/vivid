// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import VividAudioFilterC

/// The optional audio filters the linked Lucid Engine's FFmpeg has.
///
/// Lucid Engine 0.2.0 and earlier have neither. mpv disables a whole `lavfi`
/// graph that names a missing filter, so Vivid leaves a filter out of the
/// graph, and Night Mode out of the interface, unless the engine has it.
/// A later engine turns both on without an app change.
struct LucidAudioCapabilities: Equatable, Sendable {
    /// FFmpeg's `alimiter`, which keeps boosted peaks under full scale.
    var limiter = false
    /// FFmpeg's `acompressor`, which Night Mode needs.
    var compressor = false

    static let none = LucidAudioCapabilities()
    static let all = LucidAudioCapabilities(limiter: true, compressor: true)

    /// What the linked engine has, asked once for the process.
    static let linked = LucidAudioCapabilities(limiter: hasFilter("alimiter"),
                                               compressor: hasFilter("acompressor"))

    /// Whether the linked FFmpeg registers a filter with this name.
    static func hasFilter(_ name: String) -> Bool {
        vivid_audio_filter_available(name) != 0
    }
}
