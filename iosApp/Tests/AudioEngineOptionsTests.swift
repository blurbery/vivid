// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// The Lucid options Vivid builds for Volume Boost, Enhanced Dialogue, Night
/// Mode and Audio Delay, for an engine without the limiter and compressor
/// (Lucid Engine 0.2.0 and earlier) and for one with them, and the property
/// changes that move running playback from one setting to another.
/// `LucidAudioEnhancementTests` plays the same options through Lucid itself.
final class AudioEngineOptionsTests: XCTestCase {
    private let dialogue = VividAudioEnhancement(enhancedDialogue: true)
    private let night = VividAudioEnhancement(nightMode: true)

    private func boost(_ percent: Int) -> VividAudioEnhancement { VividAudioEnhancement(boostPercent: percent) }

    // MARK: - An engine without the limiter and compressor

    func testOptionsWithoutLimiterOrCompressorAreTheOnesLucidEngineZeroPointTwoHas() {
        let none = LucidAudioCapabilities.none
        XCTAssertEqual(VividMPVAudio.spdifCodecs(rate: 1, enhancement: .off), "ac3,eac3")
        XCTAssertEqual(VividMPVAudio.spdifCodecs(rate: 1.5, enhancement: .off), "")
        XCTAssertTrue(VividMPVAudio.enhancementOptions(.off, capabilities: none).isEmpty)
        // 20 log10(percent / 100): 200% doubles the signal level.
        for (percent, decibels) in [(125, "1.94"), (150, "3.52"), (175, "4.86"), (200, "6.02")] {
            XCTAssertEqual(VividMPVAudio.spdifCodecs(rate: 1, enhancement: boost(percent)), "")
            let options = VividMPVAudio.enhancementOptions(boost(percent), capabilities: none)
            XCTAssertEqual(options.map(\.0), ["volume-gain"])
            XCTAssertEqual(options.first?.1, decibels)
        }
        XCTAssertEqual(VividMPVAudio.spdifCodecs(rate: 1, enhancement: dialogue), "")
        let options = VividMPVAudio.enhancementOptions(dialogue, capabilities: none)
        XCTAssertEqual(options.map(\.0), ["af"])
        XCTAssertEqual(options.first?.1, VividMPVAudio.dialogueFilter)
        // mpv ends a bracketed value at the first closing bracket.
        XCTAssertTrue(VividMPVAudio.dialogueFilter.hasPrefix("lavfi=[firequalizer="))
        XCTAssertEqual(VividMPVAudio.dialogueFilter.filter { $0 == "]" }.count, 1)
        XCTAssertTrue(VividMPVAudio.dialogueFilter.hasSuffix("]"))
    }

    func testNoGraphNamesAFilterTheEngineLacks() {
        let everything = VividAudioEnhancement(boostPercent: 200, enhancedDialogue: true, nightMode: true)
        for capabilities in [LucidAudioCapabilities.none, LucidAudioCapabilities(limiter: true),
                             LucidAudioCapabilities(compressor: true), .all] {
            for enhancement in [.off, boost(150), dialogue, night, everything] {
                let graph = VividMPVAudio.filterChain(enhancement, capabilities: capabilities)
                XCTAssertEqual(graph.contains("alimiter"), capabilities.limiter
                    && (enhancement.boostPercent > 100 || (enhancement.nightMode && capabilities.compressor)),
                    "\(enhancement) \(capabilities)")
                XCTAssertEqual(graph.contains("acompressor"), capabilities.compressor && enhancement.nightMode,
                               "\(enhancement) \(capabilities)")
                XCTAssertEqual(graph.contains("firequalizer"), enhancement.enhancedDialogue)
                XCTAssertFalse(graph.contains("loudnorm"), "loudnorm holds audio back for seconds")
                if !graph.isEmpty {
                    XCTAssertTrue(graph.hasPrefix("lavfi=["))
                    XCTAssertTrue(graph.hasSuffix("]"))
                    XCTAssertEqual(graph.filter { $0 == "]" }.count, 1)
                    XCTAssertEqual(graph.filter { $0 == "[" }.count, 1)
                }
            }
        }
        // Night Mode needs the compressor: without one it changes nothing,
        // so it must not end passthrough either.
        XCTAssertEqual(night.supported(by: .none), .off)
        XCTAssertEqual(VividMPVAudio.filterChain(night, capabilities: .none), "")
        XCTAssertEqual(night.supported(by: .all), night)
        XCTAssertEqual(VividMPVAudio.spdifCodecs(rate: 1, enhancement: night), "")
    }

    // MARK: - An engine with them

    func testLimiterTakesOverTheBoostAndComesLast() {
        let all = LucidAudioCapabilities.all
        // The limiter applies the boost, so mpv's gain, which nothing can
        // limit afterwards, stays at zero.
        let options = VividMPVAudio.enhancementOptions(boost(200), capabilities: all)
        XCTAssertEqual(options.map(\.0), ["af"])
        XCTAssertEqual(options.first?.1,
                       "lavfi=[alimiter=level_in=2.0000:limit=0.95:attack=5:release=50:level=0:latency=1]")
        XCTAssertEqual(VividMPVAudio.volumeGain(boost(200), capabilities: all), VividMPVAudio.defaultVolumeGain)
        XCTAssertTrue(VividMPVAudio.filterChain(boost(125), capabilities: all).contains("level_in=1.2500"))

        let everything = VividAudioEnhancement(boostPercent: 150, enhancedDialogue: true, nightMode: true)
        let graph = VividMPVAudio.filterChain(everything, capabilities: all)
        let stages = ["firequalizer=", ",acompressor=", ",alimiter=level_in=1.5000"].map { graph.range(of: $0)?.lowerBound }
        XCTAssertFalse(stages.contains(nil), graph)
        XCTAssertEqual(stages.compactMap { $0 }, stages.compactMap { $0 }.sorted(), "dialogue, compressor, limiter")

        // Night Mode's make-up gain passes through the limiter, with no boost.
        let nightGraph = VividMPVAudio.filterChain(night, capabilities: all)
        XCTAssertTrue(nightGraph.contains("makeup=2.00"))
        XCTAssertTrue(nightGraph.hasSuffix(",alimiter=level_in=1.0000:limit=0.95:attack=5:release=50:level=0:latency=1]"))
        // Without a limiter behind it the compressor only turns sound down.
        let unlimited = VividMPVAudio.filterChain(night, capabilities: LucidAudioCapabilities(compressor: true))
        XCTAssertTrue(unlimited.contains("makeup=1.00"))
        XCTAssertFalse(unlimited.contains("alimiter"))
        // Enhanced Dialogue never adds gain, so it needs no limiter.
        XCTAssertEqual(VividMPVAudio.filterChain(dialogue, capabilities: all), VividMPVAudio.dialogueFilter)
    }

    // MARK: - Changing them during playback

    private func changes(_ old: VividAudioEnhancement, _ new: VividAudioEnhancement, rate: Float = 1,
                         dolby: Bool = true, _ capabilities: LucidAudioCapabilities = .none) -> [VividMPVAudio.LiveChange] {
        VividMPVAudio.liveChanges(from: old, to: new, rate: rate, passesThroughCodec: dolby, capabilities: capabilities)
    }

    func testTurningTheFirstEnhancementOnEndsPassthroughBeforeAnyFilterOrGain() {
        XCTAssertEqual(changes(.off, boost(150)), [
            .init(name: "audio-spdif", value: "", seeksInPlace: true),
            .init(name: "volume-gain", value: "3.52"),
        ])
        XCTAssertEqual(changes(.off, dialogue), [
            .init(name: "audio-spdif", value: "", seeksInPlace: true),
            .init(name: "af", value: VividMPVAudio.dialogueFilter),
        ])
        XCTAssertEqual(changes(.off, night, .all).map(\.name), ["audio-spdif", "af"])
        XCTAssertEqual(changes(.off, boost(200), .all).map(\.name), ["audio-spdif", "af"])
    }

    func testTurningTheLastEnhancementOffClearsItBeforePassthroughReturns() {
        let both = VividAudioEnhancement(boostPercent: 200, enhancedDialogue: true)
        XCTAssertEqual(changes(both, .off), [
            .init(name: "af", value: ""),
            .init(name: "volume-gain", value: VividMPVAudio.defaultVolumeGain),
            .init(name: "audio-spdif", value: "ac3,eac3", seeksInPlace: true),
        ])
        XCTAssertEqual(changes(both, .off, .all), [
            .init(name: "af", value: ""),
            .init(name: "audio-spdif", value: "ac3,eac3", seeksInPlace: true),
        ])
    }

    func testChangesThatKeepTheOutputSeekNothing() {
        // Already decoded: another enhancement is on.
        XCTAssertEqual(changes(boost(150), boost(200)), [.init(name: "volume-gain", value: "6.02")])
        XCTAssertEqual(changes(dialogue, VividAudioEnhancement(boostPercent: 125, enhancedDialogue: true)),
                       [.init(name: "volume-gain", value: "1.94")])
        XCTAssertEqual(changes(VividAudioEnhancement(boostPercent: 125, enhancedDialogue: true), boost(125)),
                       [.init(name: "af", value: "")])
        XCTAssertEqual(changes(boost(150), boost(200), .all).map(\.name), ["af"])
        // Already decoded: the speed isn't 1x, so `audio-spdif` is empty either way.
        XCTAssertEqual(changes(.off, boost(150), rate: 1.5), [.init(name: "volume-gain", value: "3.52")])
        XCTAssertEqual(changes(dialogue, .off, rate: 2), [.init(name: "af", value: "")])
        // Not an AC-3 or E-AC-3 track: the option still changes for the next
        // track, but no output is swapped, so nothing seeks.
        XCTAssertEqual(changes(.off, dialogue, dolby: false), [
            .init(name: "audio-spdif", value: ""),
            .init(name: "af", value: VividMPVAudio.dialogueFilter),
        ])
        XCTAssertEqual(changes(dialogue, .off, dolby: false).last, .init(name: "audio-spdif", value: "ac3,eac3"))
        // Nothing changed, or only a setting the engine can't apply.
        XCTAssertEqual(changes(boost(150), boost(150)), [])
        XCTAssertEqual(changes(.off, night), [], "no compressor, so passthrough is kept and nothing seeks")
        XCTAssertEqual(changes(night, VividAudioEnhancement(boostPercent: 150, nightMode: true)), [
            .init(name: "audio-spdif", value: "", seeksInPlace: true),
            .init(name: "volume-gain", value: "3.52"),
        ])
    }

    func testAChangeAfterAPartWrittenOneWritesEveryProperty() {
        func rewrite(_ old: VividAudioEnhancement, _ new: VividAudioEnhancement) -> [VividMPVAudio.LiveChange] {
            VividMPVAudio.liveChanges(from: old, to: new, rate: 1, passesThroughCodec: true,
                                      capabilities: .none, rewritingAll: true)
        }
        // Lucid may still hold a filter the last full state doesn't describe,
        // so Off clears everything before passthrough returns.
        XCTAssertEqual(rewrite(.off, .off), [
            .init(name: "af", value: ""),
            .init(name: "volume-gain", value: VividMPVAudio.defaultVolumeGain),
            .init(name: "audio-spdif", value: "ac3,eac3", seeksInPlace: true),
        ])
        XCTAssertEqual(rewrite(.off, boost(150)), [
            .init(name: "audio-spdif", value: "", seeksInPlace: true),
            .init(name: "af", value: ""),
            .init(name: "volume-gain", value: "3.52"),
        ])
    }

    func testLiveChangesWithTheLimiterAndCompressorWriteTheGraphAlone() {
        // The engine the app pins has both filters: Volume Boost and Night
        // Mode live in `af`, and `volume-gain` stays at its default.
        let nightAndBoost = VividAudioEnhancement(boostPercent: 200, nightMode: true)
        let graph = { VividMPVAudio.filterChain($0, capabilities: .all) }
        XCTAssertEqual(changes(.off, night, .all), [
            .init(name: "audio-spdif", value: "", seeksInPlace: true),
            .init(name: "af", value: graph(night)),
        ])
        XCTAssertEqual(changes(night, .off, .all), [
            .init(name: "af", value: ""),
            .init(name: "audio-spdif", value: "ac3,eac3", seeksInPlace: true),
        ])
        // Already decoded either side: only the graph changes, and nothing seeks.
        XCTAssertEqual(changes(night, nightAndBoost, .all), [.init(name: "af", value: graph(nightAndBoost))])
        XCTAssertEqual(changes(nightAndBoost, boost(200), .all), [.init(name: "af", value: graph(boost(200)))])
        XCTAssertTrue(graph(nightAndBoost).hasSuffix(",alimiter=level_in=2.0000:limit=0.95:attack=5:release=50:level=0:latency=1]"))
        // After a change that stopped part-way, every property is written,
        // with the default gain, because the boost is in the graph.
        let rewritten = VividMPVAudio.liveChanges(from: .off, to: nightAndBoost, rate: 1, passesThroughCodec: true,
                                                  capabilities: .all, rewritingAll: true)
        XCTAssertEqual(rewritten, [
            .init(name: "audio-spdif", value: "", seeksInPlace: true),
            .init(name: "af", value: graph(nightAndBoost)),
            .init(name: "volume-gain", value: VividMPVAudio.defaultVolumeGain),
        ])
    }

    // MARK: - Audio Delay

    func testAudioDelayIsBoundedSteppedAndWrittenInSeconds() {
        XCTAssertEqual(VividMPVAudio.audioDelay(milliseconds: 0), "0.000")
        XCTAssertEqual(VividMPVAudio.audioDelay(milliseconds: 50), "0.050")
        XCTAssertEqual(VividMPVAudio.audioDelay(milliseconds: -1_250), "-1.250")
        XCTAssertEqual(VividMPVAudio.audioDelay(milliseconds: 2_000), "2.000")
        // mpv doesn't check the range.
        XCTAssertEqual(VividMPVAudio.audioDelay(milliseconds: 60_000), "2.000")
        XCTAssertEqual(VividMPVAudio.audioDelay(milliseconds: Int.min), "-2.000")
        XCTAssertEqual(VividAudioDelay.snapped(24), 0)
        XCTAssertEqual(VividAudioDelay.snapped(26), 50)
        XCTAssertEqual(VividAudioDelay.label(0), "0 ms")
        XCTAssertEqual(VividAudioDelay.label(150), "+150 ms")
        XCTAssertEqual(VividAudioDelay.label(-50), "-50 ms")
    }

    func testSettingsFooterNamesOnlyWhatTheEngineCanDo() {
        let old = AudioSettingsCopy.footer(.none)
        XCTAssertTrue(old.hasPrefix("Changes apply straight away"))
        XCTAssertFalse(old.contains("Night Mode"))
        XCTAssertTrue(old.contains("distort"))
        let new = AudioSettingsCopy.footer(.all)
        XCTAssertTrue(new.contains("Night Mode"))
        XCTAssertFalse(new.contains("distort"))
    }
}
