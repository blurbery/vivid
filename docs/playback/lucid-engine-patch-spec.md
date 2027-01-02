<p align="center">
  <img src="../branding/vivid-mark-silver.png" width="96" height="96" alt="Vivid silver logo">
</p>
<p align="center"><strong>Vivid</strong></p>
<h1 align="center">Lucid Engine Patch Specification</h1>
<p align="center">Behaviour contract for Vivid's own mpv and FFmpeg patches.</p>
<p align="center"><a href="../../README.md">Home</a> · <a href="../README.md">Documentation</a> · <a href="../../CONTRIBUTING.md">Contributing</a> · <a href="https://github.com/blurbery/vivid/releases">Releases</a></p>

---

This guide specifies, by behaviour, every change Lucid Engine needs on top of pristine upstream mpv and FFmpeg.
It is written for a clean-room reimplementation and is the implementer's only description of how the engine it replaced behaves.

Contents:

1. [Purpose, status, licence and reading rules](#1-purpose-status-licence-and-reading-rules)
2. [Frozen interface shared with Vivid](#2-frozen-interface-shared-with-vivid)
3. [Audio output](#3-audio-output)
4. [Video output](#4-video-output)
5. [Dolby Vision and FFmpeg VideoToolbox](#5-dolby-vision-and-ffmpeg-videotoolbox)
6. [Other kept behaviour](#6-other-kept-behaviour)
7. [Dropped patches, omissions and deliberate differences](#7-dropped-patches-omissions-and-deliberate-differences)
8. [Build and CI provenance](#8-build-and-ci-provenance)
9. [Constants, parity hazards, tests and device checklist](#9-constants-parity-hazards-tests-and-device-checklist)
10. [Harness rewrites](#10-harness-rewrites)
11. [Decisions, open items and documents to update](#11-decisions-open-items-and-documents-to-update)
12. [Amendments after implementation](#12-amendments-after-implementation)
13. [Amendments after the fix rounds and the library work](#13-amendments-after-the-fix-rounds-and-the-library-work)
14. [Lucid Engine 0.4.0](#14-lucid-engine-040)

## 1. Purpose, status, licence and reading rules

### 1.1 What this document covers

Lucid Engine is libmpv 0.41.0 with FFmpeg n8.0.4 for iPhone, iPad and Apple TV.
When this document was written, the engine Vivid shipped came from the previous third-party package.
It carried that package's own GPL-3.0 Apple patch series, plus three Vivid patches on top, and linked the previous third-party build of the libraries listed in 8.3.
Where the sections below compare engines, "today" and "today's engine" mean that one (13.6).
The app replaced it with release `0.1.0` of `blurbery/lucid-engine` and now links release `0.5.3`, which is built with the patches described here.

Vivid now builds the engine itself from pristine upstream sources, with its own patch series, in its engine build pipeline (`engine/`, described in `docs/cores/lucid-engine-build.md`; it was developed on the branch `experiment/lucid-engine-build`).
When this document was first written, that series held four patches (8.2).
The patches this document specifies are the rest, written to apply on top of that series, and all of them are now implemented, reviewed and in the series (8.2, 12, 13):

- the AVFoundation audio output (section 3);
- the AVFoundation video output (section 4);
- Dolby Vision decoding in FFmpeg's VideoToolbox path (section 5);
- a libdovi change that turns its aborts into errors (5.13);
- a small set of other mpv and FFmpeg changes (section 6).

Section 7 lists what is not carried over, what is omitted and what deliberately changes.
Section 8 states what the build pipeline must prove about the result.
Section 13 adds the libass series and the libraries the pipeline now also builds from upstream source.
Section 14 covers release `0.4.0` and lists the earlier statements it supersedes.

### 1.2 Status and baseline

| Item | Value |
| --- | --- |
| mpv | Upstream tag `v0.41.0`, commit `41f6a645068483470267271e1d09966ca3b9f413` |
| FFmpeg | Upstream tag `n8.0.4`, commit `254f19d922331abe208bd4f0b7df0fb0d493fd4a` (`n8.0.1` up to release `0.5.0`) |
| libass | Upstream tag `0.17.5`, commit `4a05d8127f525943ebf45fdc6497c9e665947f0d`, built with upstream libass commit `057a5334`, upstream libass pull request #951 at `f96a521` and Vivid's own patches `0010`, `0011` and `0012` (13.4) |
| dav1d | Upstream tag `1.5.3`, commit `b546257f770768b2c88258c533da38b91a06f737`, built unpatched |
| FreeType, FriBidi, HarfBuzz, libunibreak, libplacebo, uavs3d, uchardet | 2.15.0 (2.12.1 up to release `0.5.0` and 2.14.3 up to `0.5.2`), 1.0.12, 8.1.1, 6.1, 7.351.0, 1.2 and 0.0.8. Vivid's pipeline builds them from upstream source, in place of the previous third-party build of these libraries; only FreeType, with fifteen upstream fixes and one patch of Vivid's own, and uavs3d, with Vivid's own patch, are patched (13.4, 13.5) |
| Little CMS (lcms2), MoltenVK, shaderc, libbluray | 2.17, 1.4.1, 2025.5 and 1.4.0. Built by the pipeline up to release `0.3.0` and dropped in `0.4.0` (14.3). With the seven above, they are the "eleven libraries" of sections 1 to 13 |
| libdovi | `dolby_vision` crate 3.3.2 (tag `libdovi-3.3.2` of `quietvoid/dovi_tool`, MIT). Vivid's pipeline now builds it from source with Vivid's own patch, in place of the prebuilt it used to pin (5.13, 8.3, 12.6) |
| Build | Vivid's pipeline: `engine/lucid.py`, `engine/pins.ini`, `engine/patches/<library>/series`, `.github/workflows/lucid-engine.yml`; Xcode 26.6; minimum OS 14.0 for Vivid's own libraries, while the eleven libraries above keep today's per-library minimum OS (13.5); four arm64 slices (2.11) |
| Target behaviour | The engine in Vivid device builds today: upstream plus the third-party common and Apple series plus Vivid's three old patches. blurbery describes playback as perfect, so any observable difference not listed in section 7, 12 or 13 is a regression. |

Upstream behaviour that this document does not mention must stay exactly as upstream has it.

### 1.3 Licence target

- Every new patch to mpv and FFmpeg is Vivid-owned and licensed `LGPL-2.1-or-later`, written by clean implementers against the pristine sources in 1.2 plus Vivid's existing series.
- That includes the video output, whatever licence header the old file carried.
- Use the header form of Vivid's existing patches in `engine/patches/`: author `blurbery` with the account's noreply address, a subject line, a plain description of the change, and a closing licence paragraph naming LGPL-2.1-or-later.
- mpv's upstream commit `1388a453950f202a29d1c0346797d730a9710d72` is already in the series unchanged, with its upstream attribution (6.3).
- The libdovi patch (5.13) is Vivid-owned too, with the same header form.
  Because libdovi itself is MIT, the patch is under MIT rather than LGPL-2.1-or-later (11.2 item 6).
- The libass series carries two upstream libass changes unchanged, with their upstream attribution, and Vivid's own libass patches `0010`, `0011` and `0012`, licensed ISC like libass (13.4).
  Vivid's own uavs3d patch is `BSD-3-Clause`, and its libbluray patch, carried up to release `0.3.0`, was `LGPL-2.1-or-later`, each under its library's licence (13.5).

### 1.4 Clean-room reading rules

**Clean implementers may read:**

| Source | Notes |
| --- | --- |
| This document | The only description of the current engine's behaviour. |
| `docs/playback/player-bridge-spec.md` | The bridge side of the same contract (sections 6.3, 6.18, 6.19, 7.1 to 7.6, 8). Where the two differ, this document wins for engine behaviour; 11.3 and the bridge editor's correction list cover the differences. |
| Vivid's engine build pipeline | Everything under `engine/` (`lucid.py`, `pins.ini`, `config/`, `patches/` with its series files and patches, `tests/`), `.github/workflows/lucid-engine.yml`, `docs/cores/lucid-engine-build.md` and `docs/cores/lucid-engine-libs-build-facts.md` (the audited facts for the eleven libraries of 8.3). Both guides link to the build facts document, and some pipeline comments (in `engine/pins.ini`, for example) cite its sections: do not follow those links or look up those citations. |
| Pristine upstream mpv at `v0.41.0`, and upstream mpv history | |
| Pristine upstream FFmpeg at `n8.0.4` (and `n8.0.1`, for comparison with releases up to `0.5.0`), libass `0.17.5` and dav1d `1.5.3`; upstream libass commit `057a5334` and pull request #951 at `f96a521`; the upstream sources of the eleven libraries of 8.3 at their pinned versions | Any file. |
| libdovi 3.3.2 source and its public C header | MIT. |
| Apple developer documentation and SDK headers | AVFoundation, AVFAudio, CoreMedia, CoreVideo, CoreImage, CoreGraphics, QuartzCore, Metal, IOSurface, VideoToolbox, UIKit, Security. |
| Vivid's app source, tests and documentation | Except the files listed below. |

**Clean implementers must not read:**

- anything from the previous third-party package (its build repository and its binary package repository) or from the build repositories that produced the previous third-party build of its libraries, other than mpv's four public headers inside the binary package: no patch files, series files, harness scripts, build scripts, sources or documents, in the repositories, their history or a resolved SwiftPM checkout;
- forks of mpv, FFmpeg, libass or the previous third-party package, by that package's author or by any other third party;
- the third-party media app from which Vivid's old player bridge was derived, in any form;
- Vivid's old bridge files (`MpvPlayerCoreBase.swift`, `MpvPlayerCore.swift`, `ExternalDisplayManager.swift`) or any history that shows them;
- Vivid's old `patches/` folder at the repository root (`patches/mpv/`, the unrebased `patches/ffmpeg/` file and the subfolder of patches for the previous third-party build) on `main` and `fix/lgpl-media-engine`;
- `scripts/tests/compressed-audio-recovery-tests.py`;
- `scripts/tests/playback-end-recovery-tests.py`;
- `.github/workflows/mpv-audio-driver.yml`;
- `docs/cores/lucid-engine-build-facts.md`, a dirty-side fact sheet about the old binaries, which these patches do not need;
- the dirty side's working notes, drafts and audits.

If something here seems incomplete or contradictory, ask the spec editor.
Do not look at the current engine or its patches to settle it.

### 1.5 How to read this document

- **Names.**
  Upstream mpv, FFmpeg, libdovi and Apple names are used exactly, because the implementer may read those sources.
  Every other name (functions, fields, files, macros, queues, test cases) is the implementer's choice, except where section 2 freezes it.
  Nothing here asks for any particular split into helper functions.
- **Requirements.**
  "Must" is required for parity.
  "Should" is a recommendation.
  Where an ordering is stated, it is observable and must be kept; anything given as a set may happen in any order.
- **Ranges.**
  Option ranges are inclusive.
  "At least" is inclusive; "below" and "less than" are exclusive.
  Boundaries such as "1 s minus 1 ns" in the test vectors matter.
- **Times.**
  Seconds unless marked ms or ns.
- **Platforms.**
  Vivid ships iOS and iPadOS 18 and later and tvOS 26 and later, and runs in the iOS and tvOS simulators.
  "iOS" below includes iPadOS. macOS, Mac Catalyst and visionOS are not Vivid targets (2.11).
- **No code.**
  Arithmetic that decides pixel or timing parity is given as equations in prose.
  Any faster implementation (for example vectorised) must give bit-identical results.

### 1.6 Terms

| Term | Meaning |
| --- | --- |
| AO | The audio output driver named `avfoundation`. |
| VO | The video output driver named `avfoundation`. |
| PCM sink | The AO's `AVSampleBufferAudioRenderer` and `AVSampleBufferRenderSynchronizer` path for decoded audio. |
| Compressed sink | The AO's `AVPlayer` path for AC-3 and E-AC-3 passthrough. |
| Carrier rate | The sample rate mpv opens the AO with for an spdif format. Codec rate: the audio rate of the AC-3 or E-AC-3 bitstream inside it. |
| Burst | One IEC 61937 data burst as FFmpeg's `spdif` muxer emits it: an 8-byte preamble, the payload, then padding up to the repetition period. |
| Carry-over buffer | Bytes read from mpv that have not yet been resolved into accepted bursts or discarded. |
| Stream window | The elementary-stream bytes the AO can still hand to `AVPlayer`, indexed by their offset from the start of the item's stream. Write head: the offset just past the newest byte. |
| Fed duration | How much audio the item's stream holds: one burst period for every payload accepted into the window. |
| Consumed carrier frames | How many carrier frames `ao_read_data` has returned for the current item. |
| Dropped duration | One burst period for every payload that was read from mpv but rejected. |
| Compressed clock | The item's playhead, read as in 3.4.8. Engaged: the compressed clock is strictly above zero. |
| Rate requested | `AVPlayer` has been asked for rate 1 for the current item. |
| Recovery seek | The single seek to time zero of 3.4.10. Fallback: giving up on the compressed sink so mpv reopens audio as decoded PCM (3.4.13). |
| Passthrough block | The record, one for each mpv instance and format, that turns the reload a fallback asked for into decoded PCM (3.2.3). |
| Initial-start mode | The AO state that shortens the first recovery deadline until the AO's first engagement (3.4.10). |
| AO queue | The AO's private serial dispatch queue. |
| Detail window | The 8 s after any `trace edge` line, during which diagnostics are logged more often. |
| Host layer | The `AVSampleBufferDisplayLayer` whose address Vivid passes as `wid`. |
| Subtitle layer | The second, transparent `AVSampleBufferDisplayLayer` the VO creates for subtitles. |
| Host time | mpv's monotonic clock, `mp_time_ns()`, in nanoseconds. Media time: a frame's timestamp on mpv's playback timeline (`mp_image.pts`, seconds). |
| DV | Dolby Vision. VT: VideoToolbox. Profile numbers are Dolby Vision bitstream profiles. |
| The bridge | Vivid's Swift layer between its adapter (`VividMPVPlayer`) and libmpv, specified in `docs/playback/player-bridge-spec.md`. |
| Trial build | A Vivid build with the `VIVID_P8_TRIAL` compilation condition, which only the tvOS Debug configuration defines. It switches engine logs to level `v`. Every other build, iOS Debug included, uses `warn` (2.8). |

### 1.7 What Vivid does with the engine, for context

**Options set before `mpv_initialize`** (with `mpv_set_option_string` unless stated):

| Option | Value | Condition |
| --- | --- | --- |
| `wid` | the host layer's address, as `MPV_FORMAT_INT64` with `mpv_set_option` | always |
| `vo` | `avfoundation` | always |
| `avfoundation-composite-osd` | `no` | always, every platform and simulator |
| `avfoundation-presentation` | `host` | tvOS devices only (not the tvOS simulator) |
| `hwdec` | `videotoolbox` on devices, `no` in simulators | |
| `hwdec-codecs` | `all` | always |
| `hwdec-software-fallback` | `yes` (the value 1) | always |
| `target-colorspace-hint` | `auto` | always; the VO never reads it |
| `keep-open` | `yes` | always |
| `ao` | `avfoundation` | always, but for a silent channel in [multiview](../live-multiview.md) where only one output is heard: `null` |
| `audio-spdif` | `ac3,eac3` when the initial rate is exactly 1 and none of Volume Boost, Enhanced Dialogue and Night Mode is on, otherwise the empty string | Night Mode counts only when the linked FFmpeg has `acompressor` |
| `volume-gain` | the Volume Boost gain in dB, from `1.94` to `6.02` | only while Volume Boost is on and the linked FFmpeg has no `alimiter`, as with Lucid Engine 0.2.0 and earlier |
| `af` | one `lavfi` graph: Enhanced Dialogue's `firequalizer`, then Night Mode's `acompressor`, then the `alimiter`, which applies Volume Boost and also follows Night Mode alone at `level_in=1.0000` | only while one of those stages is needed and the linked FFmpeg has its filter; with Lucid Engine 0.2.0 and earlier, only the `firequalizer` while Enhanced Dialogue is on |
| `audio-delay` | the saved Audio Delay in seconds, from `-2.000` to `2.000` in steps of `0.050` | always; `0.000` by default |
| `ao-avfoundation-manage-audio-session` | `no` | always |
| `audio-exclusive` | `yes` | always |
| `audio-channels` | `7.1,5.1,stereo` on tvOS when the route is AirPlay at load, otherwise `auto-safe` | |
| `ao-avfoundation-max-lookahead` `4`, `ao-avfoundation-compressed-anchor-start` `yes`, `ao-avfoundation-compressed-start-grace` `1`, `ao-avfoundation-compressed-first-start-grace` `0.25`, `ao-avfoundation-compressed-anchor-resume` `yes`, `ao-avfoundation-compressed-buffer` `1.25` | | tvOS, AirPlay route at load only; never on iOS |
| `osd-level` | `0` | always, so the OSD carries subtitles only |
| `pause` | `no` when autoplaying, otherwise `yes` | |
| `start` | the start position in seconds | |
| `hr-seek` | `no` when the start position is above 0 (a resume starts on the keyframe at or before it), otherwise `default` | |
| `speed` | the initial rate | |
| `volume` | the initial volume × 100 | |
| `sid`, `secondary-sid` | `no` | always |
| `cache` | `yes` | always |
| `demuxer-max-bytes`, `demuxer-max-back-bytes` | the device's split from `VividDemuxerCacheBudget`, from 192 and 80 MiB to 256 MiB each, shrunk at load on a device when it exceeds a third of `os_proc_available_memory` (the Simulator has no limit and keeps the split), never below 64 MiB ahead and 16 MiB behind | always; a memory warning lowers `demuxer-max-back-bytes` to 16 MiB and sets `demuxer-donate-buffer=no`, once per load (see [Buffering and quality](../cores/player-engine.md#buffering-and-quality)) |
| `cache-secs` | `60` | tvOS only |
| `alang` | the preferred audio languages, comma-separated | |
| `config`, `load-scripts`, `input-default-bindings`, `input-vo-keyboard`, `terminal` | `no` | always; an engine built with `-Dcplugins=disabled` (and without Lua and JavaScript) has no `load-scripts` option, and the app ignores only that refusal |
| `http-header-fields` | a string array, with `mpv_set_option` and `MPV_FORMAT_NODE`; an empty array when the server needs no headers | every load; the result is not checked |
| `deinterlace` | `auto` | always; set again for each file in `on_preloaded` (14.1) |
| `network-timeout` | `30` | loads of a stored file; server streams keep mpv's default of a minute |
| `stream-lavf-o` | `reconnect=1,reconnect_delay_max=7`, then `max_redirects=0` for a load that follows no redirect | every load except on Silo's direct path, and there only for the second part |
| `vid` | `no` | audio-only loads |
| `tls-verify` | `yes` | only where the linked FFmpeg's configuration string contains `--enable-securetransport`, which every build of Vivid's pipeline does; applied in both mpv contexts below |

Vivid also registers its own `vividstream` protocol with `mpv_stream_cb_add_ro` when its managed reader is used.

No GPU context is configured on iOS or tvOS: the old bridge sets `gpu-api` `vulkan` and `gpu-context` `moltenvk` only in its macOS branch, which iOS and tvOS builds do not compile, and the new bridge sets neither.
The `avfoundation` video output never uses a GPU context.
The new engine has no MoltenVK context and rejects `gpu-context=moltenvk`; it must not accept that value as a no-op (8.8).

**Run-time writes and commands.**

- Straight after `mpv_initialize` and before `loadfile`, the adapter sends the subtitle style as asynchronous property writes, and sends the same set again whenever the viewer changes subtitle appearance or timing, at any moment, mid-play and while paused included: `sub-ass-override` and `secondary-sub-ass-override` `no`; `sub-font`; `sub-bold`; `sub-font-size`; `sub-color`; `sub-border-style` `background-box` or `outline-and-shadow`; `sub-back-color`; `sub-outline-color`; `sub-outline-size`; `sub-shadow-offset` (negative for a raised edge); `sub-align-y` `top` or `bottom`; `sub-margin-x`; `sub-margin-y`; `sub-pos` and `secondary-sub-pos`; `sub-scale-with-window` `no`; `sub-use-margins` `no`; `avfoundation-sub-brightness`, unless the engine already has that value (100 for a new one); plus `sub-delay` and `secondary-sub-delay`.
  The style values are worked out from the text overlay's own sizes (`LucidSubtitleStyle` in the adapter), and when the shown video changes size or shape (a layout pass, new video parameters or Picture in Picture starting or stopping) the adapter writes again only the style keys whose values changed.
  A new kind of video (SDR, HDR or Dolby Vision) can change `avfoundation-sub-brightness` the same way.
  Selecting a primary subtitle track writes `sid` and `sub-delay`, and selecting a secondary one writes `secondary-sid` and `secondary-sub-delay`; clearing either writes only its own `sid` or `secondary-sid` (`no`).
  Each such change must show on the next frame or redraw, in both subtitle modes.
- `avfoundation-pip-composite-osd` `yes` or `no` (iOS only), as an asynchronous property write whenever the Picture in Picture flag is assigned.
- `pause`, `aid` and `volume` at any time.
  Vivid's mute is `volume` 0, which has no effect during passthrough (3.4.14).
- `ao-mute` `yes` or `no`, and `deinterlace` `no` or `auto`, only for a channel in Live's [multiview](../live-multiview.md).
  A silenced one is told again each time its audio output parameters change, and has `volume` 0 until the output takes the mute.
  Where only one output is heard at a time, on Apple TV and over AirPlay, a silenced one has `ao` `null` instead, from its load or as it's silenced, and `avfoundation` again when it's heard.
  No other load writes any of them while it plays; every file still has its `deinterlace` set as it preloads (14.1).
- `hr-seek` `default` at the first `playback-restart` of a resumed load.
- `vid` `no` on entering the background without Picture in Picture, and `vid` `auto` on every return to the foreground and, on iOS, on every scene activation (Control Centre, banners, alerts, app-switcher peeks), whether or not the load is audio-only.
- Commands: `loadfile`; `seek <t> absolute+exact`; `seek 0 relative+exact` (the paused redraw, and before some `audio-spdif` changes, below); `sub-add <path> auto` for external subtitle files added during playback (ASS sidecars, and on iOS an unselected copy of a plain-text sidecar once it's chosen, for Picture in Picture).
  An `on_preloaded` hook may write `aid` synchronously.
- **Speed changes.**
  Every change of rate writes both `speed` and `audio-spdif`: towards 1x, `speed` first and then `audio-spdif` `ac3,eac3`; away from 1x, `audio-spdif` empty first and then `speed`.
  So `audio-spdif` changes value on every crossing of 1x, whatever the audio codec.
  The exception is while Volume Boost, Enhanced Dialogue or Night Mode is on: `audio-spdif` is empty and every speed write keeps it empty, so no crossing changes it and the adapter queues no seek for it.
  It is an `UPDATE_AD` option: upstream mpv answers every write that changes it by tearing down and rebuilding the audio decoder and filter chain, for every codec.
  What the engine does depends on the track:
  - on an AC-3 or E-AC-3 track the crossing switches between passthrough and decoded PCM, so the chain is rebuilt and mpv closes the AO and opens a new one, which starts again from `init` (3.1);
  - on any other track (DTS, TrueHD, AAC and the rest, decoded to PCM either way) the write changes nothing since mpv patch `0019` when it meets every condition of 6.9, not the codec alone: mpv runs the write's callback at once (true of every property write, so of the adapter's), the track does not come from a timeline, decoding runs on the player thread, and the new list (`ac3,eac3` or empty) selects no passthrough decoder for its codec.
    For that `audio-spdif` write the decoder, the filters, the AO and everything it has queued stay, with no rebuild, no `audio-reconfig` event, no `init`, no driver `reset`, no fresh sink and no `start` or `start-fresh` edge.
    The separate `speed` write can still reset queued PCM on audio-only playback (6.10).
    A write that misses a condition rebuilds the chain on the same AO, as every such write does in releases up to `0.3.0` (mpv's default weak gapless handling keeps the AO, since the output format does not change), and the picture then stands until the audio queued before the write has played (6.9).
    This includes timelines such as a Matroska file with ordered chapters, and any title with a separate audio decoder thread.
  - on an AC-3 or E-AC-3 track that mpv decodes because passthrough failed (3.4.13), the chain is rebuilt as upstream does, to try passthrough again.

  Only when the active track is AC-3 or E-AC-3 and the change crosses 1x does the adapter queue `seek 0 relative+exact` just before the `audio-spdif` write.
  On iOS, touch-and-hold 2x makes two crossings in quick succession.
- **Audio setting changes.**
  When the viewer changes Volume Boost, its level, Enhanced Dialogue or Night Mode during playback, the adapter writes `af`, `volume-gain` and `audio-spdif` as asynchronous property writes, and only the ones whose value differs.
  After a change that stopped part-way, on a failed write or because an AirPlay video hand-off began between its writes, the next change writes all three, with the seek in place on an AC-3 or E-AC-3 track, and a speed change that returns to passthrough first clears `af` and `volume-gain`.
  During a hand-off the adapter writes none of them, a change already queued included.
  At 1x, turning the first of them on writes `audio-spdif` empty first and then `af` and `volume-gain`; turning the last one off clears `af` (the empty string) and `volume-gain` (`0.00`) first and then writes `audio-spdif` `ac3,eac3`.
  That `audio-spdif` write follows the speed-change rule above: the adapter queues `seek 0 relative+exact` just before it only when the active track is AC-3 or E-AC-3, where the AO is replaced, and on any other track the write changes nothing when it meets the conditions of 6.9, as above (otherwise, and up to release `0.3.0`, the decoder and filters are rebuilt and the AO is kept).
  At any other speed, with another of them already on, or when only the level changes, `audio-spdif` keeps its value and is not written, and nothing seeks.
  These writes run in the same serial task as speed changes, after any that is pending, and a failed write stops the rest of that change.
  An `af` write rebuilds mpv's filter chain and keeps the AO.
  `volume-gain` reaches the samples as the driver reads them, so on bounded tvOS PCM a change is heard after the audio already enqueued, up to the four-second look-ahead.
- **Audio Delay.**
  `audio-delay` is written as a plain property write whenever the viewer changes Audio Delay during playback.
  mpv applies it by rescheduling video against the audio clock (`mpctx->delay`); the AO never reads it and gets no `reset`, `init` or `start` edge from it, for PCM or passthrough.

**A second mpv context.**
Vivid's subtitle probe opens its own headless context, possibly while a player is alive in the same process.
It sets `config`, `load-scripts` and `terminal` `no`; `vo` and `ao` `null`; `track-auto-selection`, `vid`, `aid` and `sid` `no`; `pause`, `idle` and `keep-open` `yes`; `cache` `no`; `network-timeout` `10`; `demuxer-max-bytes` `4194304`; `http-header-fields` (as above, unchecked); and `tls-verify` as above.
A rejected option among the others, `tls-verify` included, or a failed `mpv_initialize` aborts the probe, except that `load-scripts` may be missing: an engine built with `-Dcplugins=disabled`, as well as without Lua and JavaScript, has no script options, and the probe goes on without it.
It reads `track-list` after `file-loaded`.
Upstream's `null` audio and video outputs must therefore stay available.
The probe never selects the `avfoundation` outputs, so it never touches the AO's passthrough block.

**Audio session.**
"AirPlay" is decided once per load on tvOS: the current `AVAudioSession` route has an output whose port type is AirPlay.
Vivid activates the shared session itself (category playback, mode moviePlayback, route-sharing policy longFormVideo on iOS and longFormAudio on tvOS) before creating each player, and deactivates it only after every retired player has finished tearing down.

**Never used.**
Vivid never sets `video-zoom`, `video-pan-x`, `video-pan-y`, `video-scale-x`, `video-scale-y`, `panscan`, `video-aspect-override`, `video-rotate`, `avfoundation-queue-lead-ms`, `avfoundation-osd-max-height`, `avfoundation-osd-video-res`, `audio-buffer`, `audio-device`, `ao-volume`, `mute`, `ao-avfoundation-accept-compressed`, `ao-avfoundation-compressed-lead`, `sub-video-rect-aspect`, `hwdec-image-format`, `tone-mapping`, any `target-*` option other than `target-colorspace-hint`, `vf`, `lavfi-complex`, `display-fps`, `override-display-fps`, `video-sync` or `force-window`.
It has set `deinterlace` since the work for Lucid Engine 0.4.0 (14.1).
Its app code sends no `cycle`, `add`, `set`, `af`, `vf`, `ao-reload` or `script-message` command (the new bridge's own tests send a `set`), sets no process environment variable on iOS or tvOS, and has no viewer zoom.

## 2. Frozen interface shared with Vivid

Everything in this section is depended on by Vivid's app code, scripts, CI or documentation, or by mpv's own player logic.
A change here is a regression even if playback looks and sounds the same.

### 2.1 Driver identity and registration

**Audio output.**

- Driver name `avfoundation`, selected with `ao=avfoundation`. mpv derives the log prefix `ao/avfoundation` from it; Vivid filters log messages on that exact prefix.
- Options prefix `ao-avfoundation` (upstream's `options_prefix` mechanism), so every option in 2.2 is `ao-avfoundation-<name>` and can be set with `mpv_set_option_string` before initialisation.
- Pull-based driver with `init`, `uninit`, `control`, `reset`, `start` and `set_pause`, and no `write` or `get_state`.
  Because `set_pause` exists, mpv uses the hardware-pause branch of `ao_set_paused` for this driver, including its end-time bookkeeping across pause and resume.
  Every `set_pause` path returns true.
- On iOS and tvOS the driver has no `list_devs`: Vivid's existing build patch (`engine/patches/mpv/0002-ao_avfoundation-build-for-ios-and-tvos.patch`) leaves it out wherever the CoreAudio HAL is missing, and the AO patch must keep it that way. mpv then lists the driver itself as one device in `audio-device-list` (7.4).
  `audio-device` is ignored.
- The description string is free.

**Video output.**

- Driver name `avfoundation`, selected with `vo=avfoundation`.
  Log prefix `vo/avfoundation`.
- Registered in `video/out/vo.c` at the head of mpv's video output list, before `gpu-next`.
  With `vo` unset, autoprobe tries it first; its creation fails cleanly without `wid`, so autoprobe moves on.
- Compiled when the meson feature option `vo-avfoundation` (type feature, default `auto`) is enabled.
  That name is frozen: the build configuration passes `-Dvo-avfoundation=enabled` once the VO patch is in the series (8.4).
  It is separate from upstream's existing `avfoundation` feature, which is the audio output.
- The feature depends on the Apple frameworks AVFoundation, CoreMedia, CoreVideo, CoreImage, QuartzCore, Metal and UIKit, and the VO also calls CoreGraphics and IOSurface.
  The meson option, the meson feature and the registration in `vo.c` are the only changes outside the VO source file.
  The file's name and location under `video/out/` are free.
  Upstream mpv compiles Objective-C without ARC; the rewrite may use either memory model if it keeps the ownership rules in 4.16.
- Its options are global options in one sub-option group with the prefix `avfoundation`, registered through `vo_driver.global_opts` (2.3).
  `vo_driver.options` is empty, so there are no `--vo=avfoundation:...` sub-options.
- The description string is free.

**Hardware decoding device.**
At creation the VO adds one entry to `vo->hwdec_devs` with driver name `avfoundation`, an `av_device_ref` to a libavutil VideoToolbox device (`AV_HWDEVICE_TYPE_VIDEOTOOLBOX`, allocated and initialised) and `hw_imgfmt` `IMGFMT_VIDEOTOOLBOX`.
This is what lets `hwdec=videotoolbox` decode straight into frames the VO accepts.
`hwdec-interop` then reports `avfoundation`, and `hwdec-current` reports `videotoolbox` while the VideoToolbox hwaccel is in use.

### 2.2 Audio output options

| Option | Type | Default | Range | Exists on | Vivid's value |
| --- | --- | --- | --- | --- | --- |
| `ao-avfoundation-accept-compressed` | flag | `yes` | | iOS, tvOS | not set |
| `ao-avfoundation-manage-audio-session` | flag | `yes` | | iOS, tvOS (acts only there) | `no`, every platform |
| `ao-avfoundation-compressed-lead` | double, seconds | 8 | 1 to 30 | iOS, tvOS | not set |
| `ao-avfoundation-compressed-start-grace` | double, seconds | 2 | 1 to 30 | iOS, tvOS | `1` on tvOS AirPlay, which sits on the minimum, so the minimum must stay inclusive |
| `ao-avfoundation-compressed-first-start-grace` | double, seconds | 2 | 0 to 30 | iOS, tvOS | `0.25` on tvOS AirPlay |
| `ao-avfoundation-compressed-buffer` | double, seconds | 2 | 0.5 to 2 | iOS, tvOS | `1.25` on tvOS AirPlay |
| `ao-avfoundation-compressed-anchor-start` | flag | `no` | | iOS, tvOS | `yes` on tvOS AirPlay |
| `ao-avfoundation-compressed-anchor-resume` | flag | `no` | | iOS, tvOS | `yes` on tvOS AirPlay |
| `ao-avfoundation-max-lookahead` | double, seconds | 0 | 0 to 10 | **tvOS only; it must not exist on iOS** | `4` on tvOS AirPlay |
| `ao-avfoundation-compressed-hold` | flag | `no` | | iOS, tvOS | on tvOS AirPlay, `yes` for three seconds after the recovery seek, so a slow start isn't given up on; not set for interruptions or route changes yet, and 3.4.16 says when the app should set it, together with pausing mpv, and what the stall watch does after it is cleared (rate-1 requests only, until a clock has been seen moving) |

What each one controls (sections 3.2 to 3.4 give the detail):

- `accept-compressed`: off makes `init` refuse every spdif format before touching the audio session.
- `manage-audio-session`: on, the AO sets the session's category and mode and activates and deactivates it; off, it does none of those three.
  The multichannel declaration and the preferred channel count happen either way.
- `compressed-lead`: how far the stream is kept filled ahead of the compressed clock in steady state, and with it the stream window's size.
  Before the clock moves, the target is twice this.
- `compressed-start-grace`: the ordinary supervision deadline (3.4.10): before the recovery seek, between it and fallback, and for each slow-source extension.
- `compressed-first-start-grace`: the shorter deadline used in initial-start mode, capped at `compressed-start-grace`.
- `compressed-buffer`: the AO's `ao->device_buffer` for the compressed sink, in seconds of carrier frames. mpv's queue in front of the AO is the larger of that and `audio-buffer`, so with Vivid's settings it is `compressed-buffer`, and mpv starts audio only once that queue is full.
- `compressed-anchor-start` and `compressed-anchor-resume`: extra small reads that keep mpv's audio clock on an `AVPlayer` playhead that has not started moving, at start-up and after an unpause (3.4.11).
- `max-lookahead`: on tvOS, a value above 0 switches the PCM sink to the bounded mode of 3.3.3; 0 leaves it unbounded, whatever `audio-buffer` says.
- `compressed-hold` (mpv patch `0017`): the one option the AO reads while it runs; every other option is read once, at `init`.
  The app should set it with `mpv_set_property_string` while a system pause or a route change is in progress.
  That is a requirement on the app's integration, not what Vivid does today: the app sets it only for three seconds after an AirPlay start's recovery seek (see [slow AirPlay starts](../cores/player-engine.md#slow-airplay-starts)), never for an interruption or a route change (3.4.16).
  While it is on, stall supervision does nothing and start-up supervision takes no recovery seek and no fallback; the park timer and start-up deadlines, including the allowance for an item that is not ready, restart at the first evaluation after it goes off.
  An event window already running keeps its remaining time and any request already made (3.4.16).
  The hold is also an event for the stall watch, while it is set and at the first evaluation after it is cleared.
  So after a hold the watch asks for rate 1 at most once in each event window, and makes no fallback, until it has seen a clock moving for 500 ms (3.4.16).
  It does not stop the sink's ordinary transport: an mpv unpause (mpv's own included, when it leaves its cache pause) and a `start` still ask the player for rate 1, as in releases up to `0.3.0`.
  So during an interruption the app must pause mpv as well as set the hold, and it keeps the hold set until it decides that playback should go on.
  It has no update flag, so setting it reloads nothing, and the compressed sink sees a change at its next feed step.
  Nothing else in the engine reads it, and the PCM sink ignores it.

Setting an option that does not exist fails with mpv's "option not found" error; Vivid's error check only logs it to the console and set-up continues.
Keeping `max-lookahead` absent on iOS is exact parity: Vivid never sets it there.

### 2.3 Video output options

All are global options with the prefix `avfoundation`.
They exist whenever the VO is compiled in, even while another video output is in use, and can be set before `mpv_initialize` and at run time as properties (flag values `yes` and `no`).
The VO reads them through an `m_config_cache` whose wakeup callback calls `vo_wakeup`, and applies changes on the VO thread at the next `VOCTRL_CHECK_EVENTS` or `VOCTRL_VO_OPTS_CHANGED` (4.14.9).

| Option | Type and range | Default | Effect | Vivid |
| --- | --- | --- | --- | --- |
| `avfoundation-composite-osd` | flag | `no` | Registered only so that Vivid's `no` is accepted. `yes` is accepted and has no effect (7.2). | `no` before init, every platform. |
| `avfoundation-pip-composite-osd` | flag | `no` | `yes` burns subtitles into the video samples on the frame's own pixel grid (4.14.7). | Written at run time on iOS. |
| `avfoundation-queue-lead-ms` | integer, 0 to 1000 | 128 | How long before a frame's display time mpv hands it to `flip_page`, applied with `vo_set_queue_params(lead in ns, 1)` at creation and whenever it changes. | Default. |
| `avfoundation-presentation` | choice `media` or `host` | `host` when built for tvOS (device and simulator), otherwise `media` | Timing model (4.8). Read once per VO, at creation. | `host` on tvOS devices; the tvOS simulator gets `host` through the default; iOS keeps `media`. |
| `avfoundation-sub-brightness` | integer, 0 to 100 | 100 | Brightness, in percent, of everything the VO draws over the video: text, ASS and bitmap subtitles, on the separate layer and in Picture in Picture composites (4.14.5). 100 leaves every pixel as drawn. | 40 to 100, written at load and at run time, but only when it differs from what the engine has. |

`avfoundation-osd-max-height` and `avfoundation-osd-video-res` are not registered (7.2).

### 2.4 `wid`

- `wid` is the upstream option (int64, default -1, flagged `UPDATE_VO`).
  The bridge writes the host layer's object address as an int64 before `mpv_initialize`.
  The option holds only the address, so the bridge keeps the layer alive from then until `mpv_terminate_destroy` has returned.
- The VO reads `wid` once, at creation.
  With -1, creation logs an error and fails, so mpv reports a video output failure for any file with video.
  Any other value is taken, without validation, to be the address of an `AVSampleBufferDisplayLayer` (a subclass is fine).
- The VO keeps its own strong reference to the host layer from creation to teardown, so the host may remove the layer from its tree while the VO is alive.
  The bridge relies on this when it disposes a player.
- That reference does not cover the time before a VO exists or between two VOs.
  mpv creates a VO from the stored address on its own threads, at file start and after every `vid=auto` (4.16.1), at any moment until it is destroyed, so the host must not release the layer before then.
  The bridge holds the layer until its queued `mpv_terminate_destroy` has returned, then releases it on main.
  Without that hold, closing a player while it returned to the foreground freed the layer on main while mpv was creating a VO from its address.
- Because `wid` is `UPDATE_VO`, writing it at run time rebuilds the VO.
  The bridge never does this.

### 2.5 The host layer: what the VO does, and what it requires

**The VO does:** set and clear the layer's `controlTimebase`; enqueue to and flush the layer's sample buffer renderer; insert the subtitle layer into the host layer's superlayer (or into the host layer itself when it has none); add and remove key-value observers for `bounds` and `contentsScale`.

**The VO never** changes the host layer's `frame`, `bounds`, `position`, `transform`, `videoGravity`, `contentsScale`, opacity, background, `preferredDynamicRange` or `wantsExtendedDynamicRangeContent`, and never removes it from its superlayer.

**The VO requires of the host:**

| Requirement | Detail |
| --- | --- |
| The host layer is an `AVSampleBufferDisplayLayer`, alive from the moment `wid` is set until `mpv_terminate_destroy` has returned. | 2.4. The VO takes its own reference only at creation, and mpv can create a VO at any moment before it is destroyed (4.16.1). |
| The host layer has a superlayer whenever the VO is created. | The subtitle layer goes into that superlayer as a sibling. Without one, it goes inside the host layer and a warning is logged; subtitles still work, but the system can no longer present the video layer directly. The VO is created again after every `vid=no` then `vid=auto` cycle (4.16.1), so this must hold then too. The one exception is a VO that mpv creates after the bridge has started disposing: the bridge has already taken the container out of the view tree, so that VO gets the fallback and its warning, which nobody sees because mpv is being destroyed. |
| Move the parent, never the host layer alone. | The subtitle layer stays in whichever superlayer it was put in at creation. The bridge moves the container view, which carries both layers. |
| Geometry is read from `bounds` and `contentsScale`. | Output pixel width is the larger of 1 and the integer part (truncated) of `bounds.size.width × scale + 0.5`, where the multiplication and the addition are one fused multiply-add in double precision, rounded once; the same for height. `scale` is `contentsScale` when it is above 0, otherwise `UIScreen.main.scale` (not `nativeScale`). If either bounds dimension is 0 or negative, `frame.size` is used instead. The read is a synchronous hop to main. |
| `bounds` and `contentsScale` are written only with final values, with animations disabled. | A notification counts as a change unless its old and new values are both present and equal, so a missing value counts too (4.15.2). While subtitles are on the separate layer, a change makes the VO resync subtitle geometry and flush the subtitle layer with removal, which briefly blanks a displayed subtitle; while compositing, it does nothing more. Writing an identical value does nothing. |
| `position` is not observed. | The subtitle layer copies the host layer's `frame` whenever a resync runs. The bridge always sets `bounds` and `position` together. |
| Main must stay responsive and must never wait on mpv. | The VO blocks on main at the points listed in 4.16.6. |
| The host never touches `controlTimebase`. | The VO owns it. |
| The host may flush the host renderer on iOS activation. | On every iOS scene activation without Picture in Picture, the bridge calls the host layer's `flush` (never flush-and-remove) when `requiresFlushToResumeDecoding` is set or `status` is failed, and then issues the paused redraw seek. The VO is not told. Its readiness and recovery logic (4.10, 4.11) must cope with a flush made between its own enqueues. |
| `videoGravity`, `transform`, EDR and dynamic range belong to the host. | The VO sets `videoGravity` only on its own subtitle layer (always `AVLayerVideoGravityResize`). |

**Two things Vivid's app tests already rely on.**
`PlayerSurfaceLayoutTests` (run on the iOS simulator) loads a short H.264 and AAC file and needs: the host layer's `isReadyForDisplay` to become true once the VO has enqueued frames, and to stay true through resizes and rotations; a paused position to stay put through resizes; `currentTime` never to go backwards during resizes; and a following load to reach its first frame.
So frames the VO enqueues must make the host report `isReadyForDisplay`, and a host resize must never flush the host layer.

### 2.6 What the VO reports back

| Output | Detail |
| --- | --- |
| `vo->dwidth`, `vo->dheight`, `vo->monitor_par` | The host layer's pixel size (2.5) with `monitor_par` 1.0, updated on every geometry read. Upstream derives the OSD resolution and related properties from these. |
| Drop count | Each frame the VO drops at its readiness deadline (4.10) adds exactly 1 through `vo_increment_drop_count`. Subtitle sample drops are not counted. |
| `vo->want_redraw` | Set after a real host resize while subtitles are on the separate layer (4.15.2), and when `avfoundation-sub-brightness` changes while a subtitle is present (4.14.9). |
| Capabilities | `vo_driver.caps` is 0: no `VO_CAP_ROTATE90`, no `VO_CAP_FRAMEDROP`, no untimed or no-retain flags, no film grain, no vertical flip. |
| Not implemented | `get_vsync`, `get_image`, `wait_events`, `wakeup`, and every `VOCTRL_*` request not listed in 4.16.4, including `VOCTRL_GET_DISPLAY_FPS`, display resolution queries and `VOCTRL_SCREENSHOT`. Implementing any of them would change `display-fps`, `vo-delayed-frame-count`, `frame-drop-count` or the filter chain. |
| Events | The VO raises no `VO_EVENT_*` of its own. |

### 2.7 Properties, events and statistics Vivid reads

All are upstream mpv properties and events.
The engine must leave each producing the same values at the same moments as today.

| Property or event | Reader | What the engine decides, and what must hold |
| --- | --- | --- |
| `audio-out-params` | adapter (`format`, `channel-count` only) | `format` is upstream's `spdif-ac3` or `spdif-eac3` during passthrough, with the 2-channel carrier reported as is. For PCM, as upstream: a planar format becomes its interleaved equivalent (3.3.1) and the AO changes nothing else. The E-AC-3 carrier rate (four times the codec rate, 6.4) is engine parity, not something Vivid reads. |
| `hwdec-current` | adapter | `videotoolbox` while the VideoToolbox hwaccel is in use, including after FFmpeg's internal retry with a plain HEVC session (5.3), which mpv cannot see; `no` after mpv's software fallback and in simulators. |
| `video-params`, `video-out-params` | adapter and bridge | `w`, `h`, `par`, `gamma`, `sig-peak`, `primaries`, `colormatrix`. `video-out-params` depends on the VO's accepted format set (4.1). |
| `track-list` and `current-tracks/video`: `dolby-vision-profile`, `dolby-vision-level` | adapter and bridge | Upstream values from the container record. Profile 7 stays 7: the converted profile is never reported. |
| `dolby-vision-compatibility-id` | adapter, as a key of the selected video track's `track-list` entry | No `track-list` or `current-tracks/video` entry may carry this key, and no such property may exist. The adapter then labels profile 8 "DV Profile 8", profile 5 "DV Profile 5" and profile 7 "DV Profile 8.1". |
| `time-pos`, `avsync` | adapter (position; the statistics overlay and the session report's maximum and seconds over 100 ms) | Both follow from the end times the AO hands mpv (3.3.1, 3.4.8), the compressed clock and anchoring. They must match today. |
| `paused-for-cache` | adapter (buffering state, rebuffer and stall counts) | The prefetch guards (3.3.3, 3.4.9) exist to keep it false while enough audio is queued. |
| `eof-reached`, `end-file` (reason and error) | adapter | Their timing follows AO end of file and drain. |
| `playback-restart` | adapter and bridge | Sets the first-frame flag and is where the bridge takes its Match Content snapshot. |
| `MPV_EVENT_VIDEO_RECONFIG` | bridge | Where it reads `video-out-params`, `current-tracks/video`, `container-fps`, `estimated-vf-fps` and `deinterlace-active`. Emitted when the VO is destroyed and whenever the video configuration changes (upstream). |
| `frame-drop-count` | adapter | Upstream core drops plus the VO's deadline drops, one each. |
| `decoder-frame-drop-count`, `vo-delayed-frame-count` | adapter | Upstream; the latter comes from upstream's fallback timing, because the VO reports no vsync. |
| `display-fps` | adapter | Unavailable: the VO does not implement `VOCTRL_GET_DISPLAY_FPS` and Vivid never sets `override-display-fps`. |
| `seeking`, `pause`, `file-loaded`, `aid`, `sid`, `secondary-sid`, `audio-codec-name`, `chapter-list`, `demuxer-cache-state`, `demuxer-cache-duration`, `container-fps`, `estimated-vf-fps`, `deinterlace-active`, `video-bitrate`, `width`, `height`, `video-params/sig-peak` | adapter and bridge | Upstream; the engine patches must not change them. |
| `hwdec-interop` | nobody today | `avfoundation`, frozen as the device name (2.1). |

Vivid also calls FFmpeg's public `avformat_configuration()` by symbol name and turns on `tls-verify` only when the returned string contains `--enable-securetransport`.
Vivid's pipeline checks that flag (8.5).

### 2.8 Log levels and how Vivid consumes logs

- The bridge requests `warn` when it creates the mpv context.
  The adapter then requests `v` in trial builds and `warn` in every other build.
  Only lines at or above the requested level reach the app as `log-message` events, so **the level of every engine log line is part of the interface**.
- The bridge drops every `log-message` while the app is in the background, so nothing logged then is recorded (for example AO faults during iOS background audio).
- mpv maps FFmpeg levels as follows: `AV_LOG_ERROR` becomes `error`, `AV_LOG_WARNING` becomes `warn`, `AV_LOG_INFO` becomes `v`, `AV_LOG_VERBOSE` becomes `debug`.
  FFmpeg decoder messages arrive with the prefix `ffmpeg/video`. mpv's video decoder wrapper logs as `vd`.
- The adapter trims whitespace from each message and then decides, in this order of precedence:
  1. for any prefix, a message beginning `Too many packets in the demuxer packet queues:` is a fault;
  2. for prefix `ao/avfoundation`, the exact line `resuming compressed feed after audio EOF` is an event;
  3. for prefixes `demux`, `demuxer`, `cplayer`, `ad`, `ffmpeg`, anything beginning `ffmpeg/` and anything beginning `demux/`, a message containing (case-sensitive) `Too many packets`, `queue overflow`, `EOF`, `End of file`, `timed out`, `Connection reset`, `Error decoding` or `Invalid data` is a fault, and nothing else is looked at;
  4. for prefix `ao/avfoundation`: the remaining exact strings, then the eight anchored patterns, then the fault substrings, all in 2.9.
     A line that matches an exact string or a pattern is never checked against the fault substrings; whether it is a fault is fixed by its own row in 2.9;
  5. every other prefix, including `vo/avfoundation` and `vd`, is ignored.
- Fault labels feed Vivid's playback session recorder in every build, and every matched line is also written to the device's unified log.
  Pipeline snapshots fire whenever a heartbeat, item-status, PCM transport or trace-edge line arrives, which in practice means at level `v`.
  Raising or lowering a line's level therefore changes both fault recording and log volume.

### 2.9 Log lines other code consumes

All lines in this table come from the AO and carry the prefix `ao/avfoundation`.
Each row is one log line: do not merge or split lines.

**Number formats are part of the interface.**
Every `%.3f` must print digits, a point and digits, whatever the locale, and no consumed value may print `inf` or `-nan`.
Lowercase `nan` is accepted only in the flush-time line.
That line's flush time is also the one value allowed to print `inf` or `-inf`, for an infinite flush time, as today; the line then fails its pattern and is dropped (12.1).
Negative values such as `-0.000` and `-1.000` occur and are accepted.
The heartbeat's `status` and `tc`, `anchors` in the engaged and resumed lines, and `pos` in the time-control line must be non-negative.
`seeked` and `current` print exactly 0 or 1. A line that fails its pattern is then checked against the fault substrings.

| Exact format | Level | Consumer |
| --- | --- | --- |
| `trace edge %s: clock %.3f, fed %.3f, latency %.3f` | verbose | Anchored pattern; the edge is one of `start`, `start-fresh`, `pause`, `resume`, `reset`, `restart`. The format must literally begin `trace edge %s: clock` (2.10). |
| `first start recovery after %.3f s` | verbose | Binary marker only. |
| `resuming compressed feed after audio EOF` | verbose | Exact match; binary marker. |
| `compressed clock engaged after %.3f s, seeked %d, anchors %d` | verbose | Anchored pattern. |
| `compressed clock resumed after %.3f s, anchors %d` | verbose | Anchored pattern. |
| `item status %d -> %d, time control %d -> %d, pos %.3fs, fed %.3fs` | verbose | Anchored pattern. |
| `heartbeat: raw pos %.3fs, clamped %.3fs, fed %.3fs, status %d, tc %d, reader gap %lld B` | verbose | Anchored pattern (the reader-gap part is optional in the pattern). |
| `pcm: clock %.3f, fed %.3f, ahead %.3f, rate %.3f, status %d, latency %.3f, sufficient %d` | verbose | Anchored pattern (latency and sufficient optional; status non-negative). |
| `notification name: %s` | verbose | Prefix `notification name: ` plus the substring `AVSampleBufferAudioRendererWasFlushedAutomatically` or `AVSampleBufferAudioRendererOutputConfigurationDidChange`. The `%s` is the notification's name. Upstream string. |
| `notification flush time %.3f, current %d` | verbose | Anchored pattern. |
| `pcm fresh sink after reset` | verbose | Exact match. |
| `pcm fresh sink failed; requesting audio reload` | warn | Exact match; fault. |
| `pcm renderer failed; requesting audio reload` | warn | Exact match; fault. |
| `restarting due to system notification; this will cause desync` | warn | Exact match; fault. Upstream string. |
| `elementary stream window overflow; falling back to PCM` | error | Substring `elementary stream window overflow`; fault; binary marker. |
| `discarding burst with odd payload length` | warn | Substring; fault. |
| `discarding burst without syncframe` | warn | Substring; fault. |
| `skipping unexpected IEC 61937 data type 0x%x` | warn | Substring `skipping unexpected IEC 61937 data type`; fault. |
| `skipping burst with invalid payload length %d` | warn | Substring `skipping burst with invalid payload length`; fault. |
| `no IEC 61937 sync found in %d bytes; falling back to PCM` | error | Substring `no IEC 61937 sync found`; fault. |
| `loader requested offset %lld below the retained window at %lld` | error | Substring `loader requested offset`; fault. |
| `playback did not engage; seeking to the stream start` | warn | Substring `playback did not engage`; fault. |
| `native compressed playback did not start; falling back to PCM` | error | Substring `native compressed playback did not start`; fault. |
| `player rejected the compressed stream: %s (%s:%ld)` | error | Substring `player rejected the compressed stream`; fault. The arguments are the error's localised description, domain and code. |
| `falling back to PCM` | error | Substring `falling back to PCM`; fault. A separate line logged straight after the rejection line, so that a rejection records two faults. |
| `compressed clock stalled at %.3fs, delivered %.3fs, fed %.3fs, time control %d, waiting reason %d; requesting rate 1 again` | warn | Not consumed today (3.4.16). It matches no anchored pattern and no exact string and contains no fault substring. It can appear without its rate-1 request (below). |
| `compressed clock stayed stalled; falling back to PCM` | error | Substring `falling back to PCM`; fault (3.4.16). It contains no earlier fault substring, so Vivid records `pcm_fallback`. It can appear without its fallback (below). |
| `time control: %s reason=%s pos=%.3f` | warn | Anchored pattern (3.4.15, mpv patch `0018`): the state is one of `paused`, `waiting`, `playing`, the reason one of 3.4.15's words and the position digits, a point and digits. Vivid's adapter records it for the latest-playback report. It matches no exact string and contains no fault substring, so it is never a fault. |

The fault substrings are checked in this order and the first match wins: `elementary stream window overflow`, `discarding burst with odd payload length`, `discarding burst without syncframe`, `skipping unexpected IEC 61937 data type`, `skipping burst with invalid payload length`, `no IEC 61937 sync found`, `loader requested offset`, `playback did not engage`, `native compressed playback did not start`, `player rejected the compressed stream`, `falling back to PCM`.
Because of that order, the three other lines containing `falling back to PCM` that carry an earlier substring (window overflow, lost sync and playback that did not start) are recorded only under their own fault.
The stall error of 3.4.16 carries none of those earlier substrings, so the match for `falling back to PCM` records `pcm_fallback`.
None of the time-control line's words (3.4.15) holds a fault substring, whatever the state and the reason.

The two stall lines can each appear without their action.
The stall watch reads everything it goes on again before it logs the line and once more after it, straight before the rate-1 request or the fallback (the commit step of 3.4.16).
When the final check no longer allows that action, the line stands and the action is dropped, to come up again at a later evaluation if it is still due.
That is the hold being set, a player that begins to report playing or waiting, a clock that shows a change (for the fallback, one that has moved by a millisecond), the end of the stream arriving in mpv's queue before a fallback, or any notification the observers have counted and not yet delivered: an interruption, a lost route, a route change or an item's time jump.
So the warning can stand with no rate 1 requested, and the error with no fallback and no reload after it.
A consumer must not take the error line alone as proof that the output was reloaded as PCM.

**Rules for every other line (wording free, constraints frozen):**

- Other AO lines exist and nothing parses them: an info line at compressed `init` naming the route's first output port type (or `none`) and the maximum output channel count; a verbose line when compressed input is refused by option; a verbose line per loader request (whether it has content-information and data parts, the offset, the length and the to-end flag) and per cancelled request; a verbose line for each refused request beyond the write head (offset and write head); a trace line per served chunk; a warning when the tvOS PCM timer cannot be created; a fatal line when a format is refused by the passthrough block (naming the format as `af_fmt_to_str` prints it, for example `spdif-eac3`); a fatal line for an unsupported spdif format; fatal lines when the player, timer, queue, renderer, synchroniser, block buffer, sample buffer or format description cannot be created.
  Where upstream follows a fatal creation line with a verbose detail line, keep it (the three CoreMedia ones carry the `OSStatus`); the player and feed-timer failures have none.
  Their wording is free, but each must keep its level and information, and none may contain a fault substring, begin with `notification name: `, match an anchored pattern or equal an exact string above.
  For example, the block's refusal line fires on every fallback reload and reaches Release builds; if it said "falling back to PCM", every fallback would record a second fault.
- Upstream's fatal `avfoundation does not support SPDIF` no longer exists.
  Upstream's fatal `please use coreaudio_exclusive instead` stays, but only where `HAVE_COREAUDIO` is true, which excludes iOS and tvOS.
- FFmpeg messages added or changed by section 5 and 6.6, and mpv messages added or changed by section 6 with the prefixes `ad`, `cplayer`, `demux` or `demuxer`, must contain none of the fault substrings in 2.8.
  Today's lines contain none.
  Their levels are fixed in 5.9 and section 6.
- VO lines (`vo/avfoundation`) and mpv's `vd` lines are not consumed.
  Their wording is free; keep each message's level (4.18).

### 2.10 Binary markers checked by scripts and CI

The install script and the two old workflows in this table have been removed (8.7), so of these checkers only Vivid's pipeline, the last row, still runs.
The other rows record which strings the new driver had to keep.

Only `first start recovery after` and `trace edge %s` (together with the licence strings) were checked in the linked app binary, where they proved the new engine was present.
Every other marker below is for standalone Libmpv binaries only: most of them also appear in Vivid's Swift code or its compiled option strings, so finding them in the app would prove nothing.

| Checker | Where it looks | Strings |
| --- | --- | --- |
| `scripts/release/use-patched-libmpv.sh install` | the artefact's Libmpv for the slice | `first start recovery after`, `trace edge %s`, `-Dgpl=false` |
| `scripts/release/use-patched-libmpv.sh verify` | one candidate binary (the app executable, its Debug `.debug.dylib`, or a Libmpv framework) | `first start recovery after`, `trace edge %s`, `LGPL version 2.1 or later` and `-Dgpl=false` all present, and `GPL version 3 or later` absent |
| The old audio-driver workflow | on `main` and `fix/lgpl-media-engine`, every rebuilt Libmpv; on `fix/lgpl-media-engine` only, all eight rebuilt frameworks (Libmpv and the seven FFmpeg libraries) | on both branches, the five driver markers: `resuming compressed feed after audio EOF`, `manage-audio-session` followed by a NUL byte, `trace edge %s: clock`, `compressed-anchor-start` followed by a NUL byte and `first start recovery after`. On `fix/lgpl-media-engine` only: no OpenSSL symbol prefixes and no `_SecIdentityCreate` in any of the eight, `-Dgpl=false` in Libmpv, the LGPL licence string (and no GPL one) in each FFmpeg library, no `delogo` in Libavfilter and `--enable-securetransport` in Libavformat |
| `.github/workflows/mpv-experiment.yml` | the Libmpv SwiftPM resolves | `elementary stream window overflow`, `compressed-lead` |
| Vivid's pipeline (`engine/lucid.py check`) | every slice | see 8.5; 8.6 adds the strings of 2.9 (28 with the two of 3.4.16 and the time-control line of 3.4.15), the markers above and `compressed-hold` followed by a NUL byte |

Notes:

- The option-name markers hold because the option table stores the short name (`manage-audio-session`), as upstream's `options_prefix` mechanism does.
- `mpv-experiment.yml` checks the binary package SwiftPM resolves, so today it proves only that the old package has the old driver.
  Keep both strings so it would also pass on a package built by Vivid's pipeline.
- On `main` the install script still matches workflow runs on `patches/mpv` only and checks no licence strings; on `fix/lgpl-media-engine` it matches the whole `patches/` folder.
  The script must be updated for the pipeline's slice names and artefacts before it can install them (8.7).

### 2.11 Build requirements

- **Pipeline.**
  Patches are built by `engine/lucid.py` for four slices, each arm64 only: `ios-arm64`, `ios-arm64-simulator`, `tvos-arm64` and `tvos-arm64-simulator`.
  There is no arm64e, x86_64, macOS, Mac Catalyst or visionOS slice.
  Every Vivid patch must compile and link for all four.
- **Deployment target.**
  The pipeline compiles with a minimum OS of 14.0, although Vivid itself requires iOS 18 and tvOS 26. Every API newer than 14.0 therefore needs an availability check; 7.2 says what happens below the floors this document relies on.
- **mpv meson options** (from `engine/config/mpv-meson.txt`, in alphabetical order): `-Daudiounit=enabled`, `-Davfoundation=enabled`, `-Dcplayer=false`, `-Dcplugins=disabled`, `-Dgl=enabled`, `-Dgpl=false`, `-Diconv=enabled`, `-Dios-gl=enabled`, `-Djavascript=disabled`, `-Djpeg=disabled`, `-Dlcms2=disabled`, `-Dlibbluray=disabled`, `-Dlibmpv=true`, `-Dlua=disabled`, `-Dplain-gl=enabled`, `-Drubberband=disabled`, `-Dshaderc=disabled`, `-Dspirv-cross=disabled`, `-Dswift-build=disabled`, `-Duchardet=enabled`, `-Dvapoursynth=disabled`, `-Dvideotoolbox-gl=disabled`, `-Dvideotoolbox-pl=disabled`, `-Dvo-avfoundation=enabled`, `-Dvulkan=disabled`, `-Dzimg=disabled`.
  Releases up to `0.3.0` had `libbluray`, `videotoolbox-pl` and `vulkan` enabled (14.3).
  `cocoa` and `coreaudio` are left to auto-detection.
  `-Dcplugins=disabled` (decided by blurbery on 5 November 2026) removes mpv's C plugin loader, its `-rdynamic` link flag and, with Lua and JavaScript already off, the `script`, `script-opt`, `scripts`, `script-opts` and `load-scripts` options; release `0.1.0` was built before it and still has them, and releases from `0.2.0` onwards were built with it.
  The meson option `vo-avfoundation` comes from the VO patch (8.4).
- **Feature truth in the shipped slices**, checked by the pipeline's feature list (`engine/config/expected-mpv-features.txt`):
  - `HAVE_COREAUDIO` is false: there is no `coreaudio` feature and no `audio_out_coreaudio` symbol.
  - `HAVE_MACOS_11_3_FEATURES` and `HAVE_MACOS_12_FEATURES` are true.
    Upstream mpv derives them from the build host's macOS SDK, not the target SDK, and upstream's AO already uses them to guard the delayed-rate-change setting and the output-configuration notification.
    The behaviour they gate (3.2.4, 3.3.1) is required on iOS and tvOS.
    The clean AO may keep upstream's guards plus `@available`, or use `@available` alone; either way the shipped result must be "enabled".
- **Platform macros.**
  `TARGET_OS_IPHONE` is true on iOS and tvOS.
  This document's "iOS and tvOS" audio-session behaviour is keyed on it; the tvOS-only behaviour (bounded PCM, `max-lookahead`, the `host` default) is keyed on `TARGET_OS_TV`.
- **Applying on top of the series.**
  The pipeline applies each series in order with `patch -p1` and zero fuzz, refuses a patch whose SHA-256 differs from its series line, and fails if the files a series changes differ from the files its patches name.
  Each new patch must therefore apply with zero fuzz to the tree that the existing series (8.2) produces.
- **What remains for the AO to guard.**
  Vivid's existing mpv patch `0002` already keeps the CoreAudio HAL helpers (device lists, device selection, HAL properties, the device channel-map queries and the HostTime latency branch) out of iOS and tvOS, keeps the AO's output-device selection macOS-only, and leaves the AO's `list_devs` out where the HAL is missing.
  The rewritten AO must keep all of that, must call no HAL helper on iOS or tvOS, and needs only its own guards: `AVAudioSession` code behind `TARGET_OS_IPHONE`, the tvOS-only behaviour behind `TARGET_OS_TV`, and availability checks for every API above the 14.0 floor.
  The channel-layout helpers it uses (`ca_get_acl`, `ca_find_standard_layout`, `ca_log_layout`, `ca_fill_asbd`) stay available.
- **`0002` builds the string helpers.**
  Upstream's AO calls `cfstr_get_cstr` (from `osdep/utils-mac.c`) when it logs a notification name, and upstream builds that file only with the macOS-only `cocoa` feature.
  Since commit `546e11f`, Vivid's `0002` builds `osdep/utils-mac.c` whenever `cocoa` is off, so the helper exists on all four slices, and the pipeline's link checks (8.5) show that Libmpv links.
  Write the AO patch on top of that `0002`.
  The AO must still log the frozen verbose line `notification name: %s` (2.9) with the notification's full name, on iOS and tvOS, in the order 3.3.1 and 3.3.3 give.
  The pipeline's check for that format (8.5) and the 28-string check (8.6) only prove the format string exists, so a device or unit test must also check the printed name.

## 3. Audio output

The file in scope is upstream's `audio/out/ao_avfoundation.m` at `v0.41.0`, as Vivid's existing patch `0002` leaves it (2.11).
Upstream plays decoded PCM through `AVSampleBufferAudioRenderer` and refuses every spdif format.
The required AO keeps upstream's PCM path almost unchanged and adds a compressed passthrough sink for AC-3 and E-AC-3 through `AVPlayer`, a bounded PCM mode for tvOS, control over the shared audio session, and diagnostics.

### 3.1 Overview

| Path | When | Summary |
| --- | --- | --- |
| PCM sink | Any non-spdif format | Upstream's renderer and synchroniser, with the session rules of 3.2.4 and a `reset` trace edge. On tvOS with `max-lookahead` above 0, the bounded mode of 3.3.3. |
| Compressed sink | `AF_FORMAT_S_AC3` or `AF_FORMAT_S_EAC3`, `accept-compressed` on, format not blocked | Turns the IEC 61937 stream back into a plain AC-3 or E-AC-3 bitstream and serves it to `AVPlayer` through an `AVAssetResourceLoader` delegate (3.4). |
| Refusal | Any other spdif format (DTS, DTS-HD, TrueHD, AAC, MP3), or a blocked format | `init` fails with a fatal line, so mpv falls back to decoded PCM. |

On tvOS only `AVPlayer` renders the Atmos objects carried in E-AC-3 (as Dolby MAT over HDMI), while the sample-buffer renderer would give the channel bed alone, so all AC-3 and E-AC-3 passthrough goes through `AVPlayer`.

Whenever mpv reopens the audio output (a reload, a fallback, or a change of output format), a new AO starts from `init`.
Vivid's speed changes cause that at every crossing of 1x on an AC-3 or E-AC-3 track, where passthrough and decoded PCM swap, so everything below starts again from `init` at each such crossing, on every route.
Except for the audio-only refresh in 6.10, on any other track a crossing keeps the same AO (1.7): no `init`, no `reset`, no fresh sink and no `start-fresh` edge.
In releases up to `0.3.0` the crossing rebuilds mpv's decoder and filter chain on that AO, with at most one plain `start` if mpv's queue ran dry meanwhile.
Since mpv patch `0019` a crossing that meets the conditions in 6.9 skips the rebuild and has no `start` edge.
Timelines and threaded audio decoders still rebuild.

### 3.2 Shared infrastructure

#### 3.2.1 AO queue

- Each AO instance creates one serial dispatch queue at quality of service user-interactive, as upstream does.
  The queue carries queue-specific data identifying its AO, so code can tell whether it is already running there.
- `init` creates the queue straight after the session steps (3.2.4), before any sink object and before a refused format is detected, whatever the sink.
  Upstream creates it later, after the renderer and synchroniser.
  Failing to create it is fatal (2.9).
- All compressed-sink state, and on bounded tvOS all PCM-sink state, is touched only on this queue.
- Work requested from the AO queue itself runs inline; work requested from anywhere else is dispatched synchronously.
  This matters for a reset started by a notification that is being handled on the queue.
  Upstream already dispatches `reset` synchronously; keep that and add the same-queue check.
- The resource loader delegate is attached to this queue, so loader callbacks, feed timer ticks and transport calls never overlap.

#### 3.2.2 Timers

- **Compressed sink.**
  One repeating dispatch timer source on the AO queue, created during `init` and resumed straight away.
  It stays resumed until it is cancelled (Apple's dispatch documentation does not allow releasing a suspended source).
  "Idle" means rescheduled to fire never.
  "Armed" means first fire 50 ms from now, then every 50 ms, with 25 ms leeway.
  `start` and unpause arm it; pause, `reset` and fallback idle it.
- **Bounded PCM on tvOS.**
  One dispatch timer source on the AO queue with the same lifetime rules, used as in 3.3.3.
  If it cannot be created, a warning is logged and the PCM sink runs unbounded.
- Before `uninit` returns, every timer is cancelled from a block on the AO queue and only then released, so no handler outlives the AO.

#### 3.2.3 Passthrough block (one for each mpv instance and format)

The block exists for one purpose: to turn the reload that a fallback asked for into decoded PCM.
Since mpv patch `0017` it is bound to that reload.

- One record for the process, behind a lock, of at most eight blocks, each belonging to one mpv instance.
  Each holds its owner, the format (AC-3 or E-AC-3), a generation number, whether it is armed, and an expiry time.
- **The owner** names one mpv instance.
  mpv 0.41 has no identifier for an instance, only the addresses of its structures, which a later instance can be given again.
  So the bindings make the name: the first time an instance opens this output they hang a small allocation on its `mpv_global` (of which mpv has one for each instance) and use its address.
  When the instance is destroyed the allocation is freed with it, and its destructor clears the instance's blocks, so no later instance can inherit them.
  An instance has that one name for its whole life.
  The bindings keep a list, behind a lock, that maps each `mpv_global` to its allocation, and every open looks the name up there.
  Neither the allocation nor the list entry can fail and return: like the rest of mpv they abort the process when memory runs out, so there is no second name an open could be given, and a fallback and its reload always meet under the same owner.
- A fallback (3.4.13) **records** a block for its owner and the format that failed, replacing an earlier one for the same owner and format.
  A recorded block refuses nothing yet.
- What happens to it depends on mpv's reload event for the output that fell back (`AO_EVENT_RELOAD` in `ao->events_`).
  mpv clears that event when it takes the reload, in `fill_audio_out_buffers`, and only then does `reload_audio_output` reset and close the output.
  - The output is closed (3.2.6) with the event cleared: mpv took the reload.
    The block is **armed**, and stands for 5 s from the close.
  - The output is reset or closed with the event still pending: mpv is abandoning the stream it failed on before taking the reload.
    The block is **dropped**.
    That is a seek, a stop, or a title replaced by another: with gapless audio (mpv's default, which Vivid keeps) mpv resets the output for the new title and keeps it, and the pending event is then taken in the new title's loop.
    The event itself is left alone: the reload still happens, and opens passthrough again under fresh supervision.
  - A reset or a close only touches the block its own fallback recorded (the generation tells them apart).
- `init` with an spdif format: when the same owner's armed block for that format stands, `init` fails with a fatal line naming the format, so the reload that the fallback requested ends in decoded PCM.
  That `init` consumes the block, so it refuses once.
- `init` with any non-spdif format clears the same owner's blocks, for both formats, before anything else that could fail (the `accept-compressed` check applies only to spdif), so even a PCM `init` that later fails has cleared them.
- An `init` from another owner neither honours nor clears a block.
- **The 5 s** are the time a reload that mpv has taken needs to reach its `init`: mpv seeks back to the playback position and decodes the first frames.
  On a macOS build of the patched tree playing a local file, the refused `init` came 1 ms after the fallback.
  A reload whose seek needs the network can take longer and has not been measured; if it takes more than 5 s the block has expired and the reload tries passthrough once more, under fresh supervision.
  The expiry is there for the one case nothing else catches: mpv took the reload, closed the output, and playback stopped before the `init`.
- **Eight records** are four mpv instances failing on both formats at once.
  Vivid runs one playing instance (and one more, without audio output, to list subtitles).
  With all eight in use, a ninth takes the place of one that has expired, and only when none has, of the oldest, whose reload then tries passthrough again.
  So a record still waiting for its reload is never pushed out while an expired one remains.
- Observable outcomes: the reload after a fallback opens PCM; after that PCM `init`, the next track, reload or playback session tries passthrough again, as before.
  A seek, a stop or a new title before mpv takes the reload leaves no block, with or without gapless audio, so the next passthrough attempt is not refused.
  A second mpv instance in the process can open PCM or passthrough at any time without changing the first one's block, and is never refused because of it.
  A new title that starts within 5 s of a fallback whose reload mpv took but never finished is refused passthrough once, and plays as PCM.
- **A known limit, looked at and left.**
  When mpv has taken a reload and then abandons it before reopening the output (playback stops between the close and the `init`), the block is armed and nothing drops it.
  A new title of the same instance that opens the same format within the 5 s is then refused passthrough once, and plays as PCM.
  The sink cannot see that the reload was abandoned, because no output exists between the close and the next `init`; the expiry bounds the case to 5 s and to one refusal.
- Releases up to `0.3.0` kept two process-wide flags, one for each format: a fallback set its flag, an spdif `init` with the flag set failed, and any non-spdif `init`, from any mpv instance, cleared both.
  There a stop between the fallback and the PCM `init` left the flag set, so the next title's first passthrough attempt was refused, and another instance's PCM `init` could clear the flag before the reload, which then went back to the passthrough that had just failed.

#### 3.2.4 Audio session (iOS and tvOS)

Inside `init`, before any sink is created, in this order.
Each step can change what the next one sees: the category, mode and multichannel declaration must be in place before activation, and the maximum channel count is read from the session as configured and activated.

1. If `manage-audio-session` is on: set category `AVAudioSessionCategoryPlayback` and mode `AVAudioSessionModeMoviePlayback`, ignoring errors.
2. On iOS and tvOS 15 and later: if the format is spdif or the channel count is above 2, call `setSupportsMultichannelContent:error:` with YES, ignoring errors.
   This happens whatever `manage-audio-session` says, and the AO never sets it back to NO.
3. If `manage-audio-session` is on: activate with `setActive:YES withOptions:0`.
4. Read `maximumOutputNumberOfChannels`.
5. For spdif: log the info route line (the port type of the first current route output, or `none`, and the maximum channel count).
   Set no preferred channel count.
6. For PCM: call `setPreferredOutputNumberOfChannels:error:` with the smaller of the maximum and the AO's channel count, ignoring errors, whatever `manage-audio-session` says.

Deactivation, both on the `init` error path and in `uninit`: only when `manage-audio-session` is on, `setActive:NO withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation`.
With it off, as Vivid sets it, no AO ever activates or deactivates the session: not a failed `init` probe, and not an old AO being torn down after its replacement has started.
If one did, the next episode in a Next Up chain could start silent.

Upstream, for comparison, always sets category, mode and activation, always sets the preferred channel count, and never declares multichannel content.

#### 3.2.5 `init`

Orderings that must hold:

- With an spdif format and `accept-compressed` off, `init` fails at once with a verbose note, before any session call or allocation.
- A non-spdif `init` clears its mpv instance's passthrough blocks first, and no other instance's (3.2.3).
- The session steps (3.2.4) come before any sink object is created.
  A refused format (unsupported or blocked) is detected after them, so it has already declared multichannel content and, when managing, set the category and activated.
- An spdif `init` that succeeds creates no PCM object at all: no renderer, synchroniser, format description or notification observer.

The PCM objects are created as upstream does it, with the tvOS bound and its timer (3.3.3) set up after the renderer and synchroniser exist.
The compressed sink's objects are listed in 3.4.3.
Its option cache for `compressed-hold` and its observers (the audio session's on iOS and tvOS, and the time-jumped one on every platform, 3.4.16) are created last, after everything that can fail, so a failed `init` never has them to undo.

On any failure `init` releases whatever it created (cancelling timers first, and invalidating the loader before releasing it), runs the conditional deactivation of 3.2.4, and returns an error.
On this path the cancelling and invalidating may run on the calling thread or on the AO queue: nothing can be running on the queue yet, so the choice is not observable.

#### 3.2.6 `uninit`

- It first runs the driver's own `reset`, which for the compressed sink tears the item down (3.4.4).
- Compressed sink: the feed timer is cancelled and the loader invalidated, both on the AO queue, before either is released; after invalidation the delegate refuses new requests and forgets pending ones.
  The player and the queue are then released.
- Compressed sink, the audio session and time-jumped observers (3.4.16): they are removed from the notification centre first, on mpv's thread, so no new notification is taken.
  Then, in the same block on the AO queue as the timer and the loader, the observer object is marked stopped and the passthrough block is armed or dropped (3.2.3).
  A notification that was already being handled may still put its block on the AO queue; it runs after the stop, finds the object stopped and touches no sink state.
  The observer object holds the queue, and each of its blocks holds the object, so both outlive the AO for as long as a block is waiting.
  The option cache is released after that block, when nothing on the queue can read it any more.
- PCM sink: the bounded timer, if any, is cancelled on the AO queue before release.
  The restart observer follows the compressed sink's pattern (mpv `0051`): it is removed from the notification centre first, then, in the same block on the AO queue as the timer, data requests stop, the rate goes to 0 and the observer is marked stopped.
  The observer holds the queue, and its blocks and the renderer's feed block hold the observer, so a block that runs later finds it stopped and touches no sink state.
  The renderer, synchroniser, queue and format description are released after that block.
- Finally, the conditional deactivation of 3.2.4.

### 3.3 PCM path

#### 3.3.1 Common to iOS and tvOS

Unchanged from upstream unless stated:

- Only interleaved formats are used: planar formats are converted with `af_fmt_from_planar`; failure is fatal (`planar audio formats are unsupported`).
- The `AudioStreamBasicDescription` comes from `ca_fill_asbd`, the channel layout from `ca_get_acl`, and the format description from `CMAudioFormatDescriptionCreate`.
- `ao->device_buffer` is 2 s of frames.
- Each feed asks `ao_read_data` for up to 100 ms (`samplerate / 10` frames), blocking and without silence padding.
  The new buffer's position on the renderer timeline is the later of the last enqueued end and the synchroniser's current time.
  The end time passed to mpv is now plus (that position minus the synchroniser time) plus the duration of the requested 100 ms.
  The samples go into a block buffer and a ready sample buffer whose presentation time is that position (nanosecond timescale) and whose per-sample duration is one frame.
  After enqueueing, the end advances by the frames actually returned.
  Failing to create either buffer is fatal and requests a reload.
- The last enqueued end starts at 0 when the AO is created.
  Only the unbounded `start`, the bounded `reset` and a fresh sink set it to −1 ns, so the first lines after `init` print `fed 0.000`.
- On end of file from `ao_read_data`: stop requesting media data and call `ao_stop_streaming` (plus the bounded additions in 3.3.3).
- The synchroniser has the renderer added and, on iOS and tvOS 14.5 and later, `setDelaysRateChangeUntilHasSufficientMediaData:NO`.
- Observers for `AVSampleBufferAudioRendererWasFlushedAutomaticallyNotification` and (iOS and tvOS 15 and later) `AVSampleBufferAudioRendererOutputConfigurationDidChangeNotification`, scoped to the renderer object, trigger a restart: `reset` then `start`.
  Only the PCM sink has them.
  The observer hands each notification to the AO queue without waiting, in both modes.
- What a notification does depends on what mpv last asked of the output (mpv `0051`).
  A playing output restarts.
  A paused one is reset only, with the verbose line `restarting at the unpause`, and the unpause then runs `start`: mpv returns no data while paused, so a restart then would run the clock and have AVFoundation ask for data without end.
  An unpause of a stopped output runs `start` too, for audio that follows an end of file reached before the pause.
  One that has not started, was reset or has reached the end is left alone, with the verbose line `not restarting: the output is stopped`.
- The driver's `reset`, on the AO queue: stop requesting media data, flush the renderer, set the synchroniser rate to 0. **New:** before that it logs a `trace edge` line with edge `reset` (clock = the synchroniser time; fed = the last enqueued end, which may be −1 ns and print as `-0.000`; latency = `AVAudioSession` `outputLatency`) and opens the detail window.
  This applies on iOS too.

#### 3.3.2 iOS, and tvOS without a bound

Apart from 3.2.4, the `reset` trace edge and the same-queue check, the PCM sink behaves exactly as upstream on iOS, and on tvOS whenever `max-lookahead` is 0 (Vivid's case on every non-AirPlay route, HDMI included):

- no bound, no timer, no prefetch guard, no fresh sink, no `pcm:` line;
- feeding driven by readiness callbacks (`requestMediaDataWhenReadyOnQueue:usingBlock:` on the AO queue);
- `start` sets the end to −1 and the rate to 1;
- pause and resume set the synchroniser rate to 0 and 1, and like `start` run on the AO queue since mpv `0051`;
- volume and mute are applied directly;
- no `start`, `pause` or `resume` trace edges.

`audio-buffer` plays no part here.

#### 3.3.3 tvOS with a bound (Vivid: AirPlay, bound 4 s)

Purpose: a short, timer-driven renderer queue (mpv applies volume as samples leave it, so a short queue makes volume changes prompt), and a new renderer for every seek.

**When it applies.**
On tvOS only, when `max-lookahead` is above 0 at `init` and the timer could be created.

**Bound.**
The larger of `max-lookahead` and mpv's `audio-buffer` option (default 0.2 s); `audio-buffer` can only raise it.
"Ahead" means the renderer's last enqueued end minus the synchroniser's current time.

**Feeding.**
Readiness callbacks are never used in this mode.
A repeating timer on the AO queue (period 50 ms, leeway 5 ms) refills the renderer while feeding is on.
Turning feeding on or off always cancels any outstanding readiness request and idles the timer; turning it on then restarts the timer with an immediate first fire.
`start` and unpause turn feeding on; pause, `reset`, end of file and renderer failure turn it off.

**One tick** makes at most four 100 ms reads, and stops early as soon as feeding is off, the renderer is not `readyForMoreMediaData`, "ahead" (measured again before every read) is at or above the bound, or a read did not move the enqueued end forward.
Before asking mpv for data, each read must also pass the prefetch guard of 3.4.9 with "ahead" as the reserve and one 100 ms request as the planned read.
A read that passes is the common feed of 3.3.1.

**Renderer failure.**
A tick that finds the renderer's `status` failed logs the warning `pcm renderer failed; requesting audio reload`, turns feeding off and requests a reload, and enqueues nothing.

**Transport line.**
A tick with feeding on logs the `pcm:` line (2.9) when at least 2 s have passed since the previous one, or 250 ms inside the detail window.
The time of the previous line is mpv's clock origin (`mp_time_ns()` 0, which is the start of the first mpv context in the process) when the AO is created, and goes back to it at a fresh sink, so the first such tick after either logs at once unless the process started less than the interval ago.
The fields are the synchroniser time, the last enqueued end, ahead, the synchroniser rate, the renderer `status` (`AVQueuedSampleBufferRenderingStatus` as an integer), `AVAudioSession` `outputLatency`, and `hasSufficientMediaDataForReliablePlaybackStart` as 0 or 1 (tvOS 14.5 and later; −1 otherwise).
The line comes before the failure check, so a failed status still appears in it.

**End of file.**
In addition to 3.3.1, feeding is turned off.
The renderer, synchroniser and enqueued end are kept.

**Transport calls**, all on the AO queue:

| Call | Effect |
| --- | --- |
| `reset` | The common reset of 3.3.1, then enqueued end −1, a fresh sink marked pending, feeding off. |
| `start` | If a fresh sink is pending, replace the renderer and synchroniser first (below); if that fails, do nothing else. Then trace edge `start-fresh` after a replacement or `start` otherwise, synchroniser rate 1 (or a waiting clock, below), feeding on. A start with no replacement keeps the renderer and the enqueued end: the first after `init`, one after end of file, and one after mpv's queue ran dry while the AO was kept, as when mpv rebuilds the decoder on a decoded track (1.7), which therefore logs a plain `start` edge, never `start-fresh`. Releases up to `0.3.0` rebuild it at every speed change that crosses 1x; since mpv patch `0019` only where 6.9 keeps the rebuild. |
| `set_pause` | While a fresh sink is pending, ignored entirely: no trace edge, no rate change, no feeding change. Otherwise trace edge `pause` or `resume`, synchroniser rate 0 or 1 (a waiting clock stays at 0), feeding off or on. Returns true. |
| `control` (volume, mute) | On the AO queue (inline if already there), so it never overlaps a replacement. |

**Waiting clock** (mpv patch `0053`):

- A `start` that finds the synchroniser at rate 0 with nothing queued past its time leaves it there, and the first buffer enqueued sets rate 1.
- AirPlay speakers play the first buffer they are given as if the clock had not moved yet, so a clock started over an empty renderer leaves the sound early.
- A `reset` ends the wait, a pause and an unpause leave it standing, and an end of file that brings no audio sets rate 1.
- A clock that is already running, as after an end of file or a queue that ran dry, is left alone.
  Whether the sound stays in place there has not been measured.

**Fresh sink** (renderer replacement):

- Only a `reset` leads to one; pause and end of file never do.
  The format description is reused.
- The renderer and the synchroniser are both new objects.
  If either cannot be created, whichever was created is released, the warning `pcm fresh sink failed; requesting audio reload` is logged, a reload is requested, and the old objects stay installed with the replacement still pending.
- The new renderer starts with the old renderer's `volume` and `muted`.
- The new synchroniser has the new renderer added and delayed rate change turned off (tvOS 14.5 and later).
- Every observer registration for the old renderer is removed before the old objects are released, and the two restart notifications (`OutputConfigurationDidChange` from tvOS 15) are registered for the new renderer.
- Afterwards the enqueued end is −1, the transport-line time is back at mpv's clock origin, the pending mark is cleared, and the verbose line `pcm fresh sink after reset` is logged.

**Restart notifications in this mode**, handled on the AO queue:

1. Log the verbose line `notification name: %s`.
   If the notification's user info has `AVSampleBufferAudioRendererFlushTimeKey`, also log the verbose line `notification flush time %.3f, current %d` (the time through `CMTimeGetSeconds`, unchanged, so it prints `inf` or `-inf` for an infinite time and `nan` for an invalid or indefinite one, 12.1; current = whether the notification came from the current renderer).
2. Nothing more happens if it came from a renderer other than the current one, or if a fresh sink is pending; a paused, stopped or ended output is handled as in 3.3.1.
3. Otherwise log trace edge `restart`, then the warning `restarting due to system notification; this will cause desync`, then run `reset` and `start` inline, which continues the log with trace edge `reset`, `pcm fresh sink after reset` and trace edge `start-fresh`.

Outside this mode, upstream's order stays for a restart: the warning, then the notification name, then `reset` and `start`.

### 3.4 Compressed passthrough (AC-3 and E-AC-3 through `AVPlayer`)

#### 3.4.1 Acceptance

- Only `AF_FORMAT_S_AC3` and `AF_FORMAT_S_EAC3` are accepted, and only when `accept-compressed` is on and that format is not blocked (3.2.3).
- `init` must leave `ao->samplerate`, `ao->format` and `ao->channels` as mpv opened it. mpv's `reinit_audio_filters_and_output` (in `player/audio.c`) compares them afterwards and treats any change as "Passthrough format unsupported".
- Any other spdif format fails `init` with a fatal line (wording free, 2.9).
- `audio-exclusive` has no effect: the AO never reads `ao->init_flags`.
- The AO does not negotiate or alter the channel map in either sink.
  The PCM format description follows whatever layout mpv opened it with (upstream).

#### 3.4.2 Per-format parameters

| | AC-3 | E-AC-3 |
| --- | --- | --- |
| IEC 61937 data type (low 7 bits of Pc) | 0x01 | 0x15 |
| Codec rate used for timing | the carrier rate | the carrier rate divided by 4 |
| Burst repetition size | 6144 bytes | 24576 bytes |
| Unit of the Pd value | bits | bytes |
| Uniform type identifier declared to AVFoundation | `public.ac3-audio` | `public.enhanced-ac3-audio` |
| Stream URL path extension | `ac3` | `eac3` |
| Duration credited per accepted burst | 1536 frames at the codec rate (32 ms at 48 kHz) | 1536 frames at the codec rate (32 ms at 48 kHz, about 34.83 ms at 44.1 kHz) |

The divide-by-4 must agree with the carrier rate set in 6.4.

#### 3.4.3 Player, asset and item

**Created at `init`:** one `AVPlayer` (plain initialiser) with `automaticallyWaitsToMinimizeStalling` NO, so that start-up is decided by 3.4.10 alone, and `allowsExternalPlayback` NO, so that AirPlay audio stays on the system route; the loader delegate; the feed timer, idle and resumed; the carry-over buffer and the stream window (3.4.6); `ao->device_buffer` from `compressed-buffer`; initial-start mode on; no pending resume.

**Nothing else is configured.**
No other `AVPlayer` property is set.
The asset is an `AVURLAsset` with options nil, the item is created from it with AVFoundation's plain initialiser, so the default automatically loaded keys (`duration`) apply (12.1), and the item's only property set is `canUseNetworkResourcesForLiveStreamingWhilePaused` YES.
The content-information request gets exactly the three values in 3.4.4.
Everything else keeps AVFoundation's default.

**Item creation.**
A new asset and item are made on `start` whenever there is no current item: the first start, and every start after a `reset`.
Each item's stream begins at byte 0 and time 0; an item is never reused across a reset.
The asset's URL uses a custom, non-network scheme, so AVFoundation must ask the delegate for its bytes, and its path ends in the per-format extension; the scheme and host are the implementer's choice, and every item of a format uses the same URL (12.1).
The order is: create the asset; attach the delegate on the AO queue; create the item; set its property; make it current with `replaceCurrentItemWithPlayerItem:`.
The delegate must be attached before the item exists, so that AVFoundation's first loading request reaches it, and the property is set before the item becomes current, so that it applies from the first load.

**State lifetimes:**

| Lifetime | State | Starting value |
| --- | --- | --- |
| Process | The passthrough blocks (3.2.3) | none |
| AO | Initial-start mode | on until the AO's first engagement |
| AO, cleared by every `start`, unpause and `reset` | System pause latch (3.4.16) | clear |
| AO, set by every `start`, unpause and `reset` | When mpv last made one of those three calls; a notification that was posted before it is dropped when it arrives (3.4.16) | 0, mpv's clock origin |
| AO | The event wait, the start of its current window and whether that window's rate-1 request has been made; the hold as the last evaluation saw it (3.4.16) | off (on from the first `start`, which is an event); not held |
| AO | The generation of the block its fallback recorded (3.2.3) | none |
| AO | Fallback requested | no, never cleared once set |
| AO | Heartbeat counter | 0, never reset |
| AO | Detail window | none; every trace edge extends it |
| Item (reset when an item is created or torn down) | Carry-over buffer contents; stream window contents and base offset; fed duration, consumed carrier frames and dropped duration; rate requested; seek attempted; fill watermark; supervision deadline; pending resume | empty; base offset 0; all 0; no; no; 0; none; none |
| Item (reset when an item is created or torn down) | The delivered offset and duration, and the window's burst index (3.4.4, 3.4.6); the stall watch's record of each clock (the reading the next one is compared with, and its still and moving runs), its park time, last evaluation, the park's request and the end-of-stream request (3.4.16) | 0; empty; none |
| Item, also cleared by every `start` | End-of-file state | clear |
| Item, also cleared by pause | Pending resume | none |
| Set when rate 1 is first requested for the item; an unpause never changes it | Rate-1 time | |
| Set at AO creation; reset when rate 1 is first requested for an item and at every later unpause | Anchor pacing time, anchor count | mpv's clock origin (`mp_time_ns()` 0, 3.3.3), 0 |
| Reset only when an item is created | Last logged item status and time-control status | −1 |
| Set by `start` and unpause, cleared by pause and `reset` | Desired playing state | |

The anchor pacing time's starting value is mpv's clock origin itself, the time 0, not a minimum-value sentinel.
The 100 ms test of 3.4.11 measures from it, so the first anchor read after it is reset is eligible at once, unless mpv's clock started less than 100 ms earlier.

#### 3.4.4 Resource loader

Delegate behaviour, all on the AO queue.
The delegate object also guards its own state with a lock and, once invalidated, refuses every request by returning NO.

- `resourceLoader:shouldWaitForLoadingOfRequestedResource:`: if there is a content-information request, set `contentType` to the per-format uniform type identifier, `contentLength` to `INT32_MAX` (2147483647) and `byteRangeAccessSupported` to NO. Log the request at verbose.
  A request with a data request is added to the pending list and one feed step (3.4.7) runs at once; any other request is finished at once.
  Return YES.
- `resourceLoader:didCancelLoadingRequest:`: remove it from the pending list and log it at verbose.

**Serving**, at the end of every feed step, for each pending request in arrival order:

| Request's current offset | Outcome |
| --- | --- |
| Below the window's base offset | Log the error `loader requested offset %lld below the retained window at %lld`, finish the request with `NSPOSIXErrorDomain` code `ESPIPE`, drop it. The item then fails, which leads to fallback (3.4.7). |
| Below the write head | Respond with the bytes from the current offset up to the smaller of the write head and the request's end (unbounded when the request asks for everything to the end of the resource, otherwise the requested offset plus the requested length). |
| Equal to the write head | Wait. |
| Above the write head | **Never answer it with data.** Log it at verbose, finish it with `NSPOSIXErrorDomain` code `ENOTSUP`, drop it. AVFoundation would later play whatever bytes it was given for those offsets. |
| At the requested end of a bounded request | Finish and drop it. |

After the pass, trim the history: the low-water mark is the smaller of the write head and every remaining request's current offset, and bytes more than 2 MiB (2097152 bytes) below it are discarded, moving the base offset up.

The delivered offset is the end of the stream's contiguous prefix that the loader has responded with.
A response with bytes extends it only when it starts at or below the offset and ends above it; bytes past a gap do not count until the gap is filled.
A response that starts past the offset is remembered as a stretch (its start and end), joined with any stretch it touches or overlaps.
When a response extends the prefix, the prefix also takes in every remembered stretch it now reaches.
At most eight stretches are kept.
With no room for a ninth, the furthest one is forgotten, which is the new one when it is the furthest; that can only make the delivered duration smaller, so it can only delay the stall watch, and the forgotten bytes count again when the loader is given them again.
A new item starts with no stretches and a delivered offset of 0.
The delivered duration grows by one burst period for each burst of the index (3.4.6) that now ends at or below the offset, and is set to the fed duration whenever the offset reaches the write head.
The stall watch reads both (3.4.16); nothing else does.

**Item teardown** (on `reset`, and so in `uninit`):

- set the player's rate to 0;
- finish every pending request that is neither finished nor cancelled with `NSURLErrorDomain` `NSURLErrorCancelled`, and empty the list; this happens before the next step;
- detach the delegate (`setDelegate:nil queue:nil`), replace the player's current item with nil, release the item and asset;
- return the per-item state to its starting values (3.4.3).
  Per-AO state and the passthrough block are untouched.

#### 3.4.5 From IEC 61937 to the elementary stream

**Reading from mpv.**
Each read asks `ao_read_data` for `samplerate / 10` carrier frames (100 ms), or fewer when the carry-over buffer has less room (no read at all when it has none), after the prefetch guard (3.4.9).
Each carrier frame is 4 bytes (two 16-bit channels); the bytes returned join the carry-over buffer and count towards the consumed carrier frames.
End of file from `ao_read_data` sets the end-of-file state and calls `ao_stop_streaming`.
A read is "successful" only when it returned frames, did not report end of file and did not lead to a fallback.

**Scanning.**
Positions in the carry-over buffer are examined in order, but only positions with at least 8 bytes after them; whatever lies in the last 7 bytes (or all of the buffer, if it is shorter) stays for the next read.
A position that does not hold the preamble bytes 0x72 0xF8 0x1F 0x4E (Pa 0xF872 and Pb 0x4E1F as little-endian words) is skipped and its byte discarded.
At a preamble, these tests run in this order:

1. **Data type** (byte 4 masked with 0x7F) must be the format's (3.4.2).
   Otherwise log the warning `skipping unexpected IEC 61937 data type 0x%x` and resume the scan one byte after the preamble's first byte.
2. **Payload length** must be at least 8 bytes and at most the burst size minus 8 (both bounds inclusive).
   The length is Pd (bytes 6 and 7, little-endian) divided by 8 and rounded down for AC-3, and Pd itself for E-AC-3.
   Otherwise log the warning `skipping burst with invalid payload length %d` (with the length in bytes) and resume one byte on.
3. **Completeness:** the 8-byte preamble plus the payload rounded up to an even length must all be in the buffer.
   Otherwise stop scanning; the burst, from its preamble on, stays for the next read.

A burst that passes all three goes to the stream window (below), and the scan resumes after its 8 bytes plus its even-rounded payload, whether the payload was accepted or rejected.
If a payload causes a fallback, processing of that read stops at once.

**Lost sync.**
After the bytes resolved by a read have been removed from the carry-over buffer, if it still holds more than three burst sizes (18432 bytes for AC-3, 73728 for E-AC-3), log the error `no IEC 61937 sync found in %d bytes; falling back to PCM`, empty the buffer and fall back.
With the scanning rules above the buffer can never be that full at this point, so this check never fires today.
Keep it where it is and keep it unchanged; do not move it before the trim or turn it into a count of scanned bytes.
Garbage without preambles is therefore discarded silently: no warning, no fallback and no growth of the fed duration.

**Payload rules**, in this order.
A payload gets exactly one outcome, and when it has more than one fault the order decides which, and so which line is logged:

1. An odd length is rejected: log the warning `discarding burst with odd payload length` and add one burst period to the dropped duration.
2. A payload that does not fit in the window's free space: log the error `elementary stream window overflow; falling back to PCM` and fall back.
   The backpressure rule of 3.4.6 means this cannot happen today; keep it as is.
3. The payload is byte-swapped in 16-bit words (the muxer writes little-endian words; AVFoundation needs the bitstream's own byte order).
4. If the swapped payload does not begin with the AC-3 syncword 0x0B 0x77, it is rejected: log the warning `discarding burst without syncframe` and add one burst period to the dropped duration.
5. Otherwise it is written at the write head; the write head moves on by its length and the fed duration by one burst period.

#### 3.4.6 Buffer sizes and backpressure

- **Carry-over buffer:** 100 ms of carrier bytes plus four burst sizes.
  For 192 kHz E-AC-3 that is 76800 + 98304 = 175104 bytes; for 176.4 kHz, 168864; for 48 kHz AC-3, 19200 + 24576 = 43776.
- **Stream window:** 2 MiB of history + 1 MiB of slack + 2 × the steady lead × 786432 bytes per second (768 KiB/s, which is E-AC-3's maximum of 6.144 Mb/s), truncated to an integer.
  With the default 8 s lead: 15728640 bytes.
- **Burst index:** with each payload written (rule 5 of 3.4.5), the window records the stream offset at which that burst ends, in a ring with room for the start-up lead plus 5 s of bursts and 64 more.
  The delivered duration is counted from it (3.4.4, 3.4.16), and bursts leave it as the delivered prefix passes them; stretches past a gap (3.4.4) take none out.
  A burst that finds the ring full is not recorded, which can only make the delivered duration smaller until everything written has been delivered.
- **Backpressure:** a read (filling or anchoring) is attempted only when the window's free space is at least the whole carry-over buffer's size.
- **`ao->device_buffer`** for this sink is `compressed-buffer` seconds of carrier frames (2.2).
  It does not set how far ahead the stream is kept; the lead does.

#### 3.4.7 Feed step

A feed step runs on every feed timer tick (50 ms), on every new loader data request, at the end of `start` and at the end of an unpause.
With a fallback already requested, or with no item, it does nothing.

Its parts:

- **Diagnostics:** the status-change line, the time-control line and the heartbeat (3.4.15).
- **Failure detection:** when the item's status is failed or the player has an error, log the error `player rejected the compressed stream: %s (%s:%ld)` (the error's localised description, domain and code, from the item's error when present, otherwise the player's; `unknown`, `-` and 0 when there is none), then the error `falling back to PCM` as a separate line, fall back, and end the step there: nothing else in it runs (no read, anchoring, resume detection, serving or supervision).
- **Filling:** read (3.4.5) until the fed duration is at least the target ahead of the feed position (3.4.8).
  The target is the steady lead while the feed position is above 0 and twice the steady lead while it is 0. Filling also stops at end of file, when the window's free space is below the carry-over buffer's size, after a read that was not successful, or after 64 reads in one step.
- **Anchoring** (3.4.11): start anchoring, then resume detection, then resume anchoring.
- **Serving** the loader (3.4.4).
- **Supervision** (3.4.10).

These orderings are observable and must be kept:

1. Diagnostics and failure detection come before any read, so a rejected item is never fed again.
2. Anchor reads are considered only after filling has stopped in the same step.
3. A rejection found by failure detection ends the step at once, so resume detection does not run after it and a pending resume stays pending.
   A fallback requested by a read earlier in the same step (window overflow or lost sync during filling or the start-anchor read, 3.4.5) makes the step skip the remaining anchor reads, serving and supervision, but resume detection still runs: if the clock has moved past the recorded value, the `compressed clock resumed after %.3f s, anchors %d` line is logged and the pending resume ends.
4. Serving comes after the reads of the same step, and supervision comes last.
5. In compressed `start`, the end-of-file state is cleared before anything can read from mpv (3.4.12).
6. In bounded tvOS PCM `start`, the renderer replacement completes before rate 1 and feeding.
7. Observer registrations for a replaced PCM renderer are removed before it is released.
8. Timers are cancelled, and the loader invalidated, on the AO queue before release (on `init`'s error path, either thread, 3.2.5).
9. Item teardown finishes outstanding loader requests before the delegate is detached.
10. In `init`, the `accept-compressed` refusal comes before any session call, and a PCM `init` clears its mpv instance's passthrough blocks first.

Measured fact behind the 8 s default: with a 2 s lead, tvOS E-AC-3 passthrough had brief dropouts about every 1.8 s; with 8 s it had none.

#### 3.4.8 Clocks and what mpv is told

- **Compressed clock.**
  With no item, 0. Otherwise the item's `timebase` read with `CMTimebaseGetTime`; if there is no timebase or its time is not numeric, the item's `currentTime`; if that is not numeric either, 0. Converted to nanoseconds and clamped to the range 0 to the fed duration.
- **Feed position** (used only to pace filling and for the prefetch guard): the later of the compressed clock and the item's `currentTime` (when numeric), clamped to 0 to the fed duration.
  Pacing against the earlier reading leaves too little queued on some HDMI routes.
- **End time given to `ao_read_data`.** mpv takes it as its audio clock, and video follows it.
  It is now plus (written duration minus compressed clock) plus the duration of the requested read, where the written duration is the consumed carrier frames before this read, converted at the carrier rate, minus the dropped duration.
  The fed duration must not be used here: it moves in whole burst periods, and video would show those steps.
- **Rounding.**
  Every conversion from frames to nanoseconds uses CoreMedia's default rounding at a nanosecond timescale.
  Burst periods are converted to whole nanoseconds once each and then accumulated (fed and dropped durations); the written duration is converted from the total frame count each time.
  Option values in seconds, and `compressed-buffer` in frames, are truncated.
- Reads never pad with silence and always block on mpv's buffer lock, which is safe because the AO queue never holds that lock.

#### 3.4.9 Prefetch guard (both sinks)

Before any read that would ask mpv for data, the guard skips the read (treating it as "no data this time", without calling `ao_read_data`) when both of these hold:

- the reserve is at least 1 s (compressed sink: the fed duration minus the feed position; bounded PCM: "ahead");
- the number of frames waiting in mpv's AO input queue (upstream's `mp_async_queue_get_samples` applied to the queue that `ao_get_queue` returns) is below the planned read.

Short reads would make mpv pause to rebuffer although audio is still queued downstream.
With less than 1 s in reserve, the read goes ahead even if it will come back short.
The very first compressed read of an item, with nothing fed yet, is never skipped.

#### 3.4.10 Supervision

Supervision runs at the end of each feed step, and only while the desired state is playing, an item exists and no fallback has been requested.
It keeps one deadline per item.
Once that deadline is cleared, the same evaluation runs the stall watch of 3.4.16 instead.
Vectors in 9.3.1 pin the exact outcomes.

**Rule precedence.**
Each evaluation applies the first row that matches, top to bottom, and nothing after it.
The precedence is a requirement: engagement must win over every deadline, and progress after the seek must win over the deadline, so a later row never runs in the same evaluation as an earlier one.

| # | Condition | Outcome |
| --- | --- | --- |
| 1 | Rate 1 not yet requested, and the stream is not primed (fed duration below 1 s and no end of file) | Deadline = now + ordinary grace. |
| 2 | Rate 1 not yet requested, and the stream is primed | Request rate 1 on the player (whether or not the item reports ready). Record the rate-1 time; reset the anchor pacing time to mpv's clock origin (0, 3.4.3) and the anchor count to 0. Deadline = now + initial grace in initial-start mode, otherwise now + ordinary grace. |
| 3 | Deadline already cleared for this item | Nothing from this table: the stall watch (3.4.16). |
| 4 | Compressed clock above 0 | Clear the deadline for good (a later clock of 0 changes nothing to this table); end initial-start mode for this AO; start the stall watch (3.4.16), for which engagement is an event and whose park is timed from the first comparison that shows a clock standing; log `compressed clock engaged after %.3f s, seeked %d, anchors %d` (time since the rate-1 time, whether the recovery seek was attempted, anchor reads since rate 1). |
| 5 | Seek attempted, and the fed duration is above the fill watermark and below the start-up lead | Watermark = fed duration; deadline = now + ordinary grace. |
| 6 | Now is before the deadline | Nothing. |
| 7 | Seek not attempted, initial-start mode, the item is not `AVPlayerItemStatusReadyToPlay`, and less than the ordinary grace has passed since the rate-1 time, or since the first evaluation after `compressed-hold` was cleared when that is later | Nothing. |
| 8 | Seek not attempted | The recovery seek (below). |
| 9 | Otherwise | Log the error `native compressed playback did not start; falling back to PCM` and fall back (3.4.13). |

Here "ordinary grace" is `compressed-start-grace` and "initial grace" is the smaller of `compressed-first-start-grace` and `compressed-start-grace`.
The fill watermark starts at 0 for each item and is not changed by the seek.
An unpause also moves the deadline (3.4.12).

**While `compressed-hold` is set** (2.2, 3.4.16), rows 1 to 4 apply as above and one row takes the place of rows 5 to 9: deadline = now + the initial grace in initial-start mode before the recovery seek, otherwise now + the ordinary grace.
So a held start-up still requests rate 1 and still engages, but makes no recovery seek and no fallback.
At the first evaluation that finds the hold cleared, before any row runs, the deadline is set again in the same way, so a deadline that came due while the sink was held or not running is not acted on.
Row 7's allowance for an item that is not ready starts again at that evaluation too, so a held item that is still not ready gets the ordinary grace from the release, not only the initial grace.
The hold stops rows 5 to 9 only: an unpause or a `start` while it is set still requests rate 1 (3.4.12).
With the option never set, the table is unchanged.

**The recovery seek** has these effects, as a set: the seek is marked attempted; the deadline becomes now + ordinary grace; the item is sought to `kCMTimeZero` with `seekToTime:completionHandler:` and a nil handler (12.1); rate 1 is requested again.
Its log lines come in this order: in initial-start mode only, the verbose `first start recovery after %.3f s` (time since the rate-1 time); then the warning `playback did not engage; seeking to the stream start`.

**No other player or item calls.**
Apart from reading the item's status and the clock, supervision requests rate 1 (once at row 2 and again at the seek, so at most two requests per item before engagement), makes the one seek, and the fallback sets rate 0. After engagement the stall watch requests rate 1 at most once for each park (and at most once in each event window while its event wait is on), and its fallback sets rate 0 (3.4.16).
It makes no other call on the player or the item, and the stall watch never reads from mpv.

**Initial-start mode** is on when the AO is created and ends only at the AO's first engagement.
It survives resets, so an item created after a seek that came before the first engagement still uses the initial grace.
Items created after that use `compressed-start-grace` throughout.

On AirPlay to HomePod speakers, Vivid's own measurements on Apple TV 4K found that a new item's clock does not move after rate 1 until the recovery seek runs, and then moves about 0.85 s later, while seeks and resumes in the middle of a title move it in about 0.5 to 0.6 s without the seek.
That is why Vivid's AirPlay graces are short.

#### 3.4.11 Anchoring mpv's clock to a stationary playhead

Purpose: while `AVPlayer`'s playhead still sits where mpv last heard it was, small extra reads stop mpv's audio clock from advancing on its own (3.4.8), so video holds instead of getting ahead of the sound.

**Start anchoring**, once per feed step after filling: one read when all of these hold:

- `compressed-anchor-start` is on;
- rate 1 has been requested;
- no end of file;
- the compressed clock is exactly 0;
- the fed duration is below the start-up lead plus 4 s;
- at least 100 ms since the last anchor read;
- no fallback requested;
- the window's free space is at least the carry-over buffer's size.

**Resume detection**, once per feed step after start anchoring, while a resume is pending: if the compressed clock is strictly above the value recorded at the unpause, log the verbose line `compressed clock resumed after %.3f s, anchors %d` (time since the unpause, anchor count) and end the pending resume.
This does not depend on `compressed-anchor-resume`.
It runs even when a read earlier in the same step has requested a fallback, but never after a rejection, which ends the step before it (3.4.7).

**Resume anchoring**, after resume detection: one read when a resume is still pending and all of these hold:

- `compressed-anchor-resume` is on;
- no end of file;
- the compressed clock is at or below the recorded value;
- less than 2 s since the unpause;
- at least 100 ms since the last anchor read;
- no fallback requested;
- the window's free space is at least the carry-over buffer's size.

Both kinds of anchor read share the pacing time and the count.
The pacing time is recorded before the read; the count goes up only when the read was successful.
Every anchor read still passes through the prefetch guard (3.4.9).
A pending resume is recorded only by an unpause after rate 1 was requested, as the compressed clock at that moment (0 is a valid value) and the time.
Pause, item creation and teardown clear it.

#### 3.4.12 Start, pause, resume, reset and end of file

All of these run on the AO queue (inline when already there).

| Call | Effect |
| --- | --- |
| `start` | Desired state playing; clear the system pause latch, which is also an event for the stall watch (3.4.16). If end of file had been reached, log the verbose line `resuming compressed feed after audio EOF`. Clear the end-of-file state before anything can read from mpv: mpv calls `start` again, with no reset, when audio arrives after the AO reported end of file. Then, with no item, create one (3.4.3); with an item whose rate 1 was already requested, request rate 1 again (same item, same stream) and time the stall watch from that moment (3.4.16), `compressed-hold` or not. Log trace edge `start`, arm the feed timer, run one feed step. All of this also happens after a fallback was requested (12.1). |
| `reset` | Log trace edge `reset`, desired state not playing, clear the system pause latch (an event for the stall watch, 3.4.16), idle the feed timer, tear the item down (3.4.4). |
| `set_pause(true)` | Desired state not playing; trace edge `pause`; idle the feed timer; player rate 0; clear any pending resume. The item, the window and supervision are kept. Returns true. |
| `set_pause(false)` | Desired state playing; clear the system pause latch, which is also an event for the stall watch (3.4.16); trace edge `resume`. If rate 1 was already requested: request it again, `compressed-hold` or not; if the deadline is not cleared, deadline = now + ordinary grace (in initial-start mode too); record the pending resume (the compressed clock, read again after the rate-1 request, and the time; 12.1); time the stall watch from that moment (3.4.16); reset the anchor pacing time to mpv's clock origin and the count to 0. The rate-1 time is not changed. If rate 1 was not yet requested, nothing more (today's engine also sets an item-ready deadline here, omitted under 7.2). Then arm the feed timer and run one feed step. All of this also happens after a fallback was requested (12.1). Returns true. |

**End of file from mpv:** the end-of-file state stops filling and anchoring and counts as primed.
The timer keeps running, so loader requests are still served and supervision continues, and `AVPlayer` plays out what was written.
With the end-of-file state set, the stall watch may still ask for rate 1, once, but never falls back (3.4.16, which also sets out what mpv does at the end of a title).

**End of file queued in mpv and not read:** with a full lead behind a parked player the sink is not reading, so it does not see an end of file that mpv has already queued, and mpv goes on counting the output as playing.
There too the stall watch asks for rate 1 once and never falls back (rows 8 and 11 of 3.4.16).
It never reads from mpv: the sink reads only as the lead and the prefetch guard (3.4.9) allow, as in releases up to `0.3.0`.
So the end-of-file state is set only when one of the feed's own reads reaches the end of file, and mpv ends the title by its own timing ("The end of a title" in 3.4.16).
In Vivid, which sets `keep-open=yes` and loads one file into each mpv core, `eof-reached` does not wait for the output: mpv marks audio as ended when its decoder has output the last of it, and the property turns yes when video ends.

Trace-edge lines in this sink report the compressed clock as `clock` and the fed duration as `fed`.

#### 3.4.13 Fallback to PCM

- Triggers: item failure or player error (3.4.7), window overflow or lost sync (3.4.5, neither reachable today), supervision row 9 (3.4.10), and the stall watch (row 14 of 3.4.16): a stall time after the rate-1 request it made in the same park, when no event has happened since the watch last saw a clock moving, at least one clock has a record and every recorded clock has been compared within 250 ms of the last getter’s answer and has stayed still for the whole stall time, all of it after the request, the player does not report playing, the stream is not ending, mpv holds at least one read, and the commit step finds all of that unchanged straight before the fallback.
  The stall watch's error line can appear without the fallback, when an interruption or a route change is counted while it is being logged (2.9).
- At most once per AO.
- It records the passthrough block for this mpv instance and the current format, not yet armed (3.2.3), sets the player's rate to 0, idles the feed timer and calls `ao_request_reload`.
  Every later feed step does nothing, so supervision stops; `start` and unpause still act as 3.4.12 says until the reload (12.1).
- mpv's `reload_audio_output` reruns `init`, which fails for the blocked format, and mpv continues with decoded PCM through its existing "Falling back to PCM output" path.
  6.2 keeps the audio chain from stalling after that reload.
- If the output is reset or closed before mpv takes that reload (a seek, a stop, a new file, a change of format), the block is dropped (3.2.3).

#### 3.4.14 Volume and mute

In the compressed sink, `control` maps `AOCONTROL_GET_MUTE`, `AOCONTROL_GET_VOLUME`, `AOCONTROL_SET_MUTE` and `AOCONTROL_SET_VOLUME` onto the player's `muted` and `volume` (mpv's value ÷ 100), directly on mpv's thread, not on the AO queue.
Other commands are unknown. mpv's `volume` property is software gain and has no effect in passthrough (upstream).
In the PCM sink, `ao-volume` and `ao-mute` set the renderer's `volume` and `muted` (upstream), carried across a replacement (3.3.3).

#### 3.4.15 Diagnostics

- **Status changes.**
  At the start of each feed step, when the item status (`AVPlayerItemStatus` as an integer) or the player's `timeControlStatus` differs from the last logged pair, log the verbose line `item status %d -> %d, time control %d -> %d, pos %.3fs, fed %.3fs` (old and new values, compressed clock, fed duration) and remember the new pair.
  The first step after item creation logs from −1.
- **Time control** (mpv patch `0018`).
  Straight after the status-change check, in the same feed step and on the AO queue, the sink logs the warning `time control: %s reason=%s pos=%.3f`: the player's state, why it waits, and the compressed clock.
  It is a warning so that it reaches Vivid in every build (2.8): the status-change line and the heartbeat carry `timeControlStatus` at verbose level only, and otherwise only the stall warning of 3.4.16 carries the state and the reason, as numbers, when the watch acts.
  It is diagnostics only.
  Nothing in the sink reads what the line remembers, and with the line taken out of the trace the sink's player calls and log lines are the same as without the patch.
  - **State.**
    The `timeControlStatus` reading that the status-change check has just taken: `paused` (0), `waiting` (1, waiting to play at the specified rate) or `playing` (2).
    Any other value prints as `unknown`; AVFoundation defines none today, and such a line fails the pattern of 2.9.
  - **Reason.**
    `reasonForWaitingToPlay`, through the binding of 3.4.16, asked for only while the state is waiting; in any other state the reason is `none` without asking, as AVFoundation documents the property to be nil then.

    | `reasonForWaitingToPlay` | Word |
    | --- | --- |
    | nil, or the state is not waiting | `none` |
    | `AVPlayerWaitingToMinimizeStallsReason` | `minimize_stalls` |
    | `AVPlayerWaitingWhileEvaluatingBufferingRateReason` | `evaluating_buffering_rate` |
    | `AVPlayerWaitingWithNoItemToPlayReason` | `no_item_to_play` |
    | `AVPlayerWaitingDuringInterstitialEventReason` | `interstitial` |
    | `AVPlayerWaitingForCoordinatedPlaybackReason` | `coordinated_playback` |
    | any other string | `other` |

    The first three constants exist from iOS and tvOS 10.
    The last two exist from iOS and tvOS 15, above the engine's minimum of 14.0, so the binding compares with them only behind an availability check, and on iOS and tvOS 14 those two reasons print as `other`.
    These five are every reason the iOS and tvOS SDK headers of Xcode 27.3 declare; a reason a later system adds prints as `other` until the sink names it.
    The stall line of 3.4.16 keeps its numbers: it prints the two newer reasons as 4.
  - **When.**
    On the first feed step after an item is created, whatever the state, and after that whenever the state's word or the reason's word differs from the last line logged for that item.
    A moving clock alone logs nothing, and two values that print as the same word (two unknown reasons, two unknown states) are not a change.
    Every `start` that creates an item begins again with a first reading, so each seek logs one; a `start` that keeps its item (3.4.12) does not.
  - **What it does not see.**
    The state is sampled at feed steps, not observed.
    A change that comes and goes between two steps (50 ms apart while the timer runs) is not logged.
    While mpv has the output paused the feed timer is idle, so the player's own pause is logged only if a loader request runs a step during it; when the player is playing again by the step that ends the unpause, a pause and resume log nothing.
    A step that does nothing (a fallback already requested, or no item, 3.4.7) logs nothing, and supervision evaluations alone log nothing.
    In the step that finds a rejected item the line comes before the rejection line.
  - **Volume.**
    At most one line for each feed step that runs.
    Measured on the build host, not on a device: a title played through a host libmpv and the real `AVPlayer` on macOS (start, a pause and resume, a seek, the end of the stream) logged six lines, two at the start (`paused`, `playing`), none for the pause and resume, three for the seek (`paused`, `waiting reason=no_item_to_play`, `playing`) and one at the end (`paused`); at warning level they were the only lines the output sent.
    The same title against the fake player of the trace comparison logged six lines when that player reports paused before its clock moves and nine when it reports waiting.
    Across the 1,500 generated scenarios of the trace comparison, which start a new item about every 15 s, pause, and stop the clock often, the sink logged 26,082 lines for 7,609 items in 112,130 simulated seconds: 3.4 lines for each item and 14 a minute on average, and 58 in the busiest scenario, which lasts 100 simulated seconds and stops the clock again and again.
  - **Consumer.**
    Vivid's adapter matches the line with an anchored pattern (2.9) and keeps the state and reason for the latest-playback report's first audio steps; nothing acts on it.
    It holds no fault substring in any state or reason, so it is never recorded as a fault.
- **Heartbeat.**
  The AO's heartbeat counter goes up on every feed step that runs, of any kind (timer ticks, loader-triggered steps, the steps at the end of `start` and unpause), and is never reset.
  A step that does nothing because a fallback was already requested or there is no item (3.4.7) does not count.
  The heartbeat line is logged when the counter is a multiple of 100, or of 5 inside the detail window.
  Fields: raw position = the item's `currentTime` in seconds, or −1.000 when not numeric; clamped = the compressed clock; fed duration; item status; time-control status; reader gap = the smallest distance from the write head back to the current offset of a pending data request at or behind the write head, or −1 if there is none.
- **Trace edges.**
  Every edge sets the detail window to end 8 s later.
  `latency` is `AVAudioSession` `outputLatency`.

#### 3.4.16 Stall supervision after engagement

Added with mpv patch `0017`, after a report from an iPhone: E-AC-3 passthrough on the built-in speaker froze for about 74 s while mpv reported playing and not buffering.
The item-status line showed `time control 2 -> 0` at 109.65 s with 117.7 s fed, and nothing after it.
Until then supervision did nothing once an item's deadline was cleared, and `automaticallyWaitsToMinimizeStalling` is off (3.4.3), so a player that stopped was never asked to play again and never fell back.
A harness built from the shipped sink reproduced it: 74 s parked with no read, no rate-1 request, no seek, no reload and no fallback.

The stall watch is supervision's row 3 (3.4.10): it runs at the end of a feed step once the item's deadline is cleared, and so only while the desired state is playing, an item exists and no fallback has been requested.
It never seeks and never reads from mpv.
Without a stall, and with `compressed-hold` never set, the sink makes the same player calls and logs the same lines as releases up to `0.3.0`, apart from the time-control line that mpv patch `0018` adds (3.4.15); it only reads more of the player's properties.

**What the watch is for, and how far it goes.**
The shipped sink never acts after engagement, so everything the watch does is new behaviour.
A recovery the watch misses leaves playback no worse than releases up to `0.3.0` leave it.
A rate-1 request to a player that is working, or a fallback from one, would be a regression.
So every rule leans towards leaving passthrough alone, and there are three levels:

- **The request.**
  A clock that has stood for one stall time since its park was timed ("The park and the request" below), with at least a second of audio delivered to the player past it and nothing more being delivered, gets rate 1 again, once for the park, unless the player reports that it is playing.
- **The fallback.**
  It is held to a much higher standard.
  The watch must itself have seen a clock moving since the last event, so the player did play on this route.
  Then, after a request made in the same park, every clock that can be read must be read at least every 250 ms and must not move by a millisecond for a whole stall time ("What the fallback needs" below).
  A stream that is ending never gets it.
- **Everything else** leaves the sink in passthrough, as the shipped one does.

**What each evaluation reads**

| Input | Where it comes from | Why |
| --- | --- | --- |
| The two clocks | The item's timebase and its `currentTime`, each read once per supervision snapshot with its own validity (numeric or not). Start-up prefers the timebase, pacing takes the later valid time, and movement uses both raw readings. Each commit check takes a fresh snapshot. | Each clock is compared with its own earlier reading and never with the other, so that a switch between two clocks that differ is never taken for movement. A timebase that stands still under an advancing item time is not parked: the item time changes, as it does for the feed. |
| Pacing clock, with its validity | The feed position of 3.4.8: the later of those two, clamped to 0 to the fed duration. It is unknown when neither is numeric (the feed position reads 0 then). | The position the delivered duration is compared with, and the one the stall line prints. Start-up supervision and the feed read what they read before. |
| Delivered offset and delivered duration | The delivered offset is the end of the stream's contiguous prefix that the resource loader has responded with for this item (3.4.4). Responses past a gap are remembered as stretches, at most eight, and join the prefix when the gap is filled. The delivered duration is one burst period for each whole burst that ends at or below that offset, counted from the stream window's burst index (3.4.6); it is exactly the fed duration when everything written has been delivered. | The fed duration is what the sink holds, not what `AVPlayer` holds, and a stream's bytes do not map to time at a fixed rate. Part of a burst cannot be played, and bytes past a gap are no use to a player that is missing the bytes before them. |
| Source dry | mpv's AO input queue holds fewer frames than one read (3.4.5), the measure the prefetch guard uses (3.4.9). | A slow source: a reload would have nothing to start from. |
| End of file, and end of file queued | The sink's end-of-file state (3.4.12); and whether the newest frame in mpv's AO input queue is an end of file (6.8), read under the queue's lock. | The stream is ending. With a full lead the sink has stopped reading, so it has not seen an end of file that mpv has already queued behind audio. Audio of a following file queued behind that end of file (gapless playback) makes the stream go on, and the queue no longer ends with it. A stream that is ending gets one rate-1 request and nothing else (rows 8 and 11). |
| Time control and waiting reason | `AVPlayer` `timeControlStatus`, and `reasonForWaitingToPlay` while that is `AVPlayerTimeControlStatusWaitingToPlayAtSpecifiedRate`. Both exist from iOS and tvOS 10, below the engine's minimum. | A player that begins to report waiting is an event, and it stays in the event wait for as long as it reports waiting. A player that reports playing gets no request and no fallback for as long as it says so. The reason is only logged. |
| Time jumped | `AVPlayerItemTimeJumpedNotification` for the sink's current item, on every platform. | The player says that the item's time does not follow from its last value: the clock was moved, not played. It is an event like any other. |
| Hold | `ao-avfoundation-compressed-hold` as it is set now (2.2). | The app knows about system pauses and route changes that the engine cannot tell from a broken clock. |
| System pause, and the pending notifications | The latch is set by the notifications below. Three counts of notifications that have been posted and have not reached the sink yet: one for a pause (an interruption or a lost route), one for any route change and one for a time jump. They are kept in one word, so a lost route counts as a pause and a route change in the same step, and the commit step samples all three with one read, last, straight before an action. | A notification that has been counted when a feed step's action is about to be taken must cancel that action, though its block has not reached the sink yet. |
| Event wait | Turned on by every event ("Events and the event wait" below). | What the clocks did before an event says nothing about what they do after it. |

**State.**
Per item, for each of the two clocks: the reading the next one is compared with (its earlier reading) and when it was read, since when the clock has been still, and the host time of its unbroken run of forward comparisons (all below).
Per item: the last valid pacing clock reading; whether the park is still to be timed from the first comparison that shows a clock standing (after a comparison that showed a change, after an event and after engagement); whether the player was waiting at the last evaluation; when the park or its rate-1 request began; when the last evaluation ran; the delivered offset at the last evaluation; whether rate 1 was requested in this park (the park's request, forgotten whenever the park is timed again); and whether rate 1 was requested while the stream was ending (the end-of-stream request, "The end of a title" below).
Per AO: the system pause latch, when mpv last asked for playback itself (a `start`, an unpause or a `reset`), the event wait with the start of its current window, its last update time and whether its request has been made, and the hold as the last evaluation saw it.
Engagement (row 4 of 3.4.10), every unpause after rate 1 was requested, and every `start` on an item whose rate 1 was requested, time the park from that moment with no request made, start both clocks' records afresh and clear the end-of-stream request.
Each of the three is also an event.
At engagement the clocks' readings are recorded as their first, and the park is timed again from the first comparison that shows a clock standing.
After an unpause or a `start` the park is timed from mpv's own rate-1 request.
Item creation and teardown clear the per-item state.

**Comparisons.**
Each clock is followed by itself: a valid reading is judged against that clock's own earlier reading, and the two clocks are never compared with each other.
An unknown reading is skipped: it is not a change and it does not restart the park.
The first valid reading after a clock's record was started afresh only records where the clock is; the clock's still run starts there.
Every later valid reading is taken through these steps, where the difference is how far the reading is from the earlier one, in either direction, and the host time for movement and coalescing runs between the starts of the two evaluations.
The watch widens the readings to signed 128-bit integers before subtracting, taking the magnitude or scaling the difference.
For the gap test it uses the longest possible interval, from the start of the earlier comparison sample to the return of the current evaluation's last player getter.
It checks that interval before replacing the earlier timestamp or coalescing a reading.
A new still run starts when the getters finish, so time spent waiting for them cannot count as evidence.

1. A difference of 1 ms or more ends the clock's still run, which starts again at this reading.
2. The reading shows a **change** when the difference is at least 1 ms and at least a tenth of the host time.
3. A reading that shows no change, has no gap and comes less than 100 ms after the earlier reading is **coalesced**: nothing more is done with it, and the earlier reading stays where it is.
4. Any other reading is **compared**, and becomes the earlier reading for the next one.
   A reading that shows a change is always compared, however soon it comes.
5. A possible interval over 250 ms is a **gap**, including time spent in a slow getter.
   It ends the clock's still run and its moving run, and shows neither a standing clock nor a moving one.
   If the clock reads differently across it (step 2), that is still a change.

What a comparison that is not a gap shows:

| Result | When | What it is used for |
| --- | --- | --- |
| Changed | The difference is at least 1 ms and at least a tenth of the host time, forwards or backwards. A gap can show this too. | It restarts the park (row 2). A clock that is somewhere else is not parked, wherever it went. |
| Standing | Compared, 100 ms to 250 ms after the earlier reading, and not changed. | A park can be timed from it (row 4). It ends the clock's moving run. |
| Still | Every reading since the still run began, the coalesced ones included, was less than 1 ms from the reading it was judged against, and no comparison was a gap. | The evidence the fallback needs. |
| Creeping | A difference of 1 ms or more that is less than a tenth of the host time. It is standing, and it is not still. | The park and its request go on; it is no evidence for the fallback. |
| Forward | Changed, and the clock gained at least half the host time. | It adds the host time to the clock's moving run. Any other comparison, and a gap, ends the run. |
| Moving | The clock's moving run has reached 500 ms. | It ends the event wait (below). |

Feed steps come every 50 ms, so a clock that stands is compared every 100 ms, and a clock that plays shows a forward change at every step.
Coalescing is there because evaluations can fall microseconds apart (a loader request runs a feed step at once, 3.4.7) and because a clock can advance in steps: neither must be taken for a clock that stands.
None of these is a change or movement: a clock creeping 1 ns per evaluation; two standing clocks that differ, read in turn; known and unknown readings of a standing clock in turn.

**The park and the request.**
A clock is parked while no comparison shows a change, the delivered offset does not grow, and at least 1 s is delivered past the last valid pacing clock reading.
The park is timed from the latest of these:

- the first comparison that shows a clock standing after one that showed a change, after an event, or after engagement (row 4).
  The park begins at that evaluation, not at the last one that saw the clock change and not at the event;
- every event ("Events and the event wait" below).
  Until a comparison shows a clock standing, the park is timed from the event itself;
- mpv's own rate-1 request at an unpause or a `start`;
- every evaluation while the hold is set and the first one after it, every evaluation while the system pause is latched, the evaluation at which an event window ends, and an evaluation that comes more than 1 s after the one before it (row 1);
- the last evaluation that saw the delivered offset differ, or less than 1 s delivered past the clock (rows 3 and 5).

Each of these except the first forgets the park's request, and so does a comparison that shows a change (row 2).
The first comes only after a change, an event or engagement, and keeps a request made since then, which can only be one made while no clock could be compared.
So every park needs its own request: one made before a change, an event, a hold, a system pause, a window's end or a gap between evaluations never counts after it.

Any comparison that shows a change restarts the park, forwards or backwards (row 2).
A clock that keeps changing before the stall time elapses never parks.
A jump followed by a long enough stop starts a new park (9.3.10 J3 and J5).
Readings that cannot be compared do not restart it: a park made only of unknown readings is still a park for the request, judged at the last valid pacing clock reading.

After one stall time the watch can ask the player for rate 1 again, once for the park (row 10).
A player that reports `timeControlStatus` playing gets no request, and nothing after one, for as long as it says so (row 7).

**After the request: an ordinary evaluation, straight away.**
Straight after the player call the watch takes a fresh host timestamp.
The park's request time and each clock's still run are counted from that timestamp, and each clock's moving run is ended.
So the stall time that the fallback waits for, and the stall time the clocks must have been still for, both lie after the request.
The clocks' records are kept: each clock's earlier reading stays as the commit step left it straight before the request, so the readings that follow are compared across the request.
A clock that moves at the request therefore shows a change, which restarts the park (row 2), and that park needs its own request before any fallback.

Then, still in the same step, the watch reads everything again, in the commit step's order (below), and runs one ordinary evaluation on it, with every effect an evaluation has.
A player that now reports waiting, a hold, a hold's release or a clock that has changed is taken in exactly as at any other evaluation, before anything is made of the request.
No action can come of that evaluation, because the stall time has just begun, and its result is not used.
The pending counts are not sampled there: a notification's own block applies it.

**What the timing guarantees about a short stop.**
An action is due no earlier than one stall time after the park was timed.
Straight before the action the commit step reads both clocks again, and a clock that shows a change against the reading it is compared with (1 ms and a tenth of the host time between the two) cancels the action.
So a stop that the watch first saw standing less than a stall time ago gets nothing.
A stop that has ended gets nothing once its clock has gained enough to show a change: the larger of 1 ms and a tenth of the host interval, at most 25 ms within the 250 ms comparison limit.
That is not a promise about every stop shorter than the stall time.
It does not cover:

- a clock that resumes within that margin of the action, so that it has not yet gained enough to show a change;
- a clock that cannot be read when it resumes;
- a stop that began before a park that was timed from mpv's unpause or `start` (which is also what ends a system pause), the release of the hold, the end of an event window, or an evaluation more than 1 s after the one before it (a suspension).
  There the stall time runs from that moment, not from the first comparison that showed the clock standing.

The **stall time** is 2 s, or `compressed-start-grace` when that is longer.
With the defaults, and with Vivid's AirPlay options (grace 1 s), a clock that stands gets rate 1 again 2 s after the first comparison that shows it standing, and, when everything below holds, the fallback 2 s after that.

**Rules.**
Five things come before the table at every evaluation, in this order:

1. A player that reports waiting to play, at the first evaluation after one whose player did not, is an event (below).
2. A stream is ending when the sink has read mpv's end of file or the end of file is the newest frame in mpv's queue.
   When the stream is not ending, the end-of-stream request is cleared.
3. The event window stops during a hold, on release, during a system or mpv pause and across a gap longer than 1 s.
   Each evaluation, including start-up, and each explicit mpv request advances the window's last update time and shifts its start forward by any stopped interval.
   The window keeps both timestamps and its spent request through a seek, so even a pause before the new item engages leaves the same active time to run.
4. The hold is an event at every evaluation that finds it set, and at the first one that finds it cleared.
5. If the event wait is on and its window has run out, the next window begins at this evaluation, with its own request unmade.

Then each evaluation applies the first row that matches.
Rows marked "not a way out" change state and go on down the table.

| # | Condition | Outcome | Why |
| --- | --- | --- | --- |
| 1 | The hold is set, or this is the first evaluation after it was; or the system pause is latched; or an event window has just ended with the event wait still on; or more than 1 s has passed since the last evaluation | Time the park from now and forget the request made for it. Nothing else: the clocks are not read into their records. | The app or the system has the player, or the sink was not running. None of that time is a park. |
| (not a way out) | Always, once row 1 has not matched | Read both clocks into their records ("Comparisons" above). If a clock is moving and the player does not report waiting, the event wait ends and the end-of-stream request is cleared. | The player has been seen to play since the last event. |
| 2 | A comparison shows a change | The park is over: time it from now and forget the request. The next park is timed from the first comparison that shows a clock standing. | A clock that is somewhere else is not parked. |
| 3 | The delivered offset differs from the last evaluation's | Time the park from now and forget the request. | A player that is still taking data is pre-rolling or reconnecting, not parked. |
| 4 | (not a way out) No comparison has shown a clock standing since the last change, the last event or engagement, and one does at this evaluation | The park is timed from now. | The clock stopped somewhere before this evaluation, and this is the first proof of it. A stop from before a change or an event does not count. |
| 5 | No valid pacing clock reading yet, or the delivered duration is less than 1 s past the last valid one | Time the park from now and forget the request. | The player has run out of data: a slow source, a loader request the sink cannot answer yet, or the end of the stream. |
| 6 | Less than the stall time has passed since the park was timed, or since the watch's request in this park | Nothing. | An ordinary wait for a clock. |
| 7 | The player reports `timeControlStatus` playing | Nothing: no request and no fallback. | The status is the player's own word that it is playing. |
| 8 | No request made in this park; the stream is ending and the end-of-stream request stands | Nothing: no second request. | One request for a parked tail, however often the park is timed again. |
| 9 | No request made in this park; the event wait is on and this window's request has been made | Nothing. | One request in each event window. |
| 10 | No request made in this park | The request, through the commit step (below). Commit. Log the warning `compressed clock stalled at %.3fs, delivered %.3fs, fed %.3fs, time control %d, waiting reason %d; requesting rate 1 again` (last valid pacing clock, delivered duration, fed duration, `timeControlStatus`, and the reason as 0 none, 1 to minimise stalls, 2 evaluating the buffering rate, 3 no item, 4 any other, which includes the two reasons that only the time-control line of 3.4.15 names). Commit again. Then mark the park's request made; if the stream is ending, set the end-of-stream request; with the event wait on, mark the window's request made; request rate 1 on the player; take a fresh host timestamp, count the park's request time and both clocks' still runs from it and end both clocks' moving runs; then read everything again and run one ordinary evaluation, whose result is not used ("After the request" above). | A request is harmless to a player that is paused, and a request that works needs no second one. |
| 11 | (request made in this park) The stream is ending | Nothing: never a fallback, and nothing is read from mpv. | A reload there could only replay or cut the end of the title, and mpv ends the title by its own timing, as it does without the watch. |
| 12 | The event wait is on; or the evidence is missing: not every clock with a record has been compared within 250 ms of when the player's getters last answered and has been still for the stall time, or no clock has a record, or the player's getters took more than 250 ms to answer, so their readings may be of a moment that long before the evaluation's time | Nothing. | No fallback without positive evidence, from a player the watch has seen play since the last event. |
| 13 | The source is dry | Nothing. | With less than one read queued in mpv a reload has nothing to start from. |
| 14 | Otherwise | The fallback, through the commit step. Commit. Log the error `compressed clock stayed stalled; falling back to PCM`. Commit again. Fall back (3.4.13). | A clock that ignores the request made in its own park, on all the evidence, is treated like a start that never engaged. |

**Events and the event wait.**
An event is anything outside the watch that touches the player or its route.
These are the events:

- every `AVAudioSessionRouteChangeNotification` except one for a route whose device went away (iOS and tvOS);
- `AVPlayerItemTimeJumpedNotification` for the sink's current item;
- the hold: every evaluation that finds it set, and the first one that finds it cleared;
- mpv's own `start`, unpause (`set_pause(false)`) and `reset`, which also clear the system pause latch;
- the start of a waiting status: the first evaluation whose player reports waiting to play after one whose player did not;
- engagement itself (row 4 of 3.4.10).

An interruption and a lost route are not events themselves: they latch the system pause ("System pauses" below).
Only mpv's own `start`, unpause or `reset` end the latch, and each of those is an event, so a system pause is always followed by the event wait.

Every event does the same four things:

- both clocks' records are dropped, so only readings taken after the event are compared: movement from before it can neither end the wait nor count as evidence;
- the park starts afresh: it is timed from the event and its request is forgotten.
  It is timed again from the first comparison after the event that shows a clock standing, the same rule as after a comparison that shows a change (row 4).
  So a stop from before an event never counts towards a stop after it, and a request made before an event never counts after it;
- the event wait is turned on;
- if the wait was off, an event window begins at the event with its request unmade.
  A wait that is already on keeps its window's start and its request, so events that keep coming bring no second request in one window.

Two kinds of event time the park themselves, in place of the first standing comparison: mpv's own `start` and unpause time it from their rate-1 request, and the hold times it from every evaluation that finds it set and from the first one after it (row 1).

The event window and its limit of one request are separate from the park's timer.
A window that is running is not moved by a new event; the park is timed again by every one.
So events that keep arriving less than a stall time apart keep the request away entirely, for as long as they keep arriving.
That is intended: a player that something else keeps touching is left alone.

While the event wait is on the watch is request-only.
It asks for rate 1 at most once in each event window (row 9), which is harmless for a player that is already trying.
It never falls back (row 12), however long the park lasts.
The window is 15 s, or the stall time plus 1 s when that is longer, so that the window's request can come due inside it.
With the defaults the request comes 2 s into each 15 s window; with `compressed-start-grace` 15 the window is 16 s and the request comes 15 s into it.
When a window ends with the wait still on, the next begins and the park is timed again (row 1).
A window does not run while the hold is set, the system pause is latched or the sink is not running, so a hold that begins outside a window leaves a fresh window at its release, and one that begins inside a window, like an mpv pause inside one, leaves it as long as it had.
At the end of a stream there is one request in all, across the windows, for as long as the end-of-stream request stands (row 8).

The event wait ends in one way only: a clock has been seen moving.
That is a moving run of 500 ms on one clock: comparisons that each gained at least half the host time between them, one after another with no gap, all read after the latest event.
It does not end at an evaluation where the player still reports waiting.
Engagement does not end it: engagement shows that the clock left 0, not that the player plays on.
Every playback begins with a `start`, so every item begins in the event wait, and about half a second of ordinary playback after engagement ends it.
After the wait has ended, a later park is an ordinary one, with its request and its fallback.

What this guarantees, and what it does not:

- the watch falls back only from a player it has itself seen play for half a second since the last event;
- a park that follows an event never ends in PCM by the watch, so a slow reconnect of any length cannot lose passthrough;
- it also means a clock that an event has really broken stays silent, as in releases up to `0.3.0`, until the viewer pauses and plays, seeks, or the app acts.
  The watch only repeats its request, once in each window;
- a route change the system does not announce, with a player that reports paused and clocks that stand still, is an ordinary park once the clock has been seen moving: rate 1 after one stall time and PCM after two.
  The app's hold is the cover for transitions it knows about.

A route that is changing can leave the clock parked for longer than the stall time while nothing is wrong: an AirPlay receiver reconnecting, a Bluetooth device taking over, an HDMI mode change.
How long is not known, and no time limit is safe, which is why the wait has none.
With `automaticallyWaitsToMinimizeStalling` off, Apple documents that the player does not wait to minimise stalls, so a waiting status is expected to be rare here and a notification is what usually starts the wait.
The 15 s between requests and the 500 ms of movement that ends the wait are judgements, not measurements; device checks 79 to 81 and 87 to 88 (14.2) record what real events do.

**What the fallback needs.**
The fallback needs all of this:

- the watch's rate-1 request was made in this park, a stall time ago or more (rows 6 and 10).
  It must be a request the watch really made in the park that is being judged.
  Nothing stands in for it: not the end-of-stream request, not a window's request, and not a request made before the park was last timed by a change, an event, a hold, a system pause, a window's end or a gap;
- the stream is not ending (row 11);
- the event wait is off: no event since a clock was last seen moving (row 12);
- the hold is not set and the system pause is not latched (row 1);
- the player does not report `timeControlStatus` playing (row 7);
- since the request no comparison has shown a change and the delivered offset has not grown, and at least 1 s is delivered past the clock (rows 2, 3 and 5);
- every clock that has a record has been compared within 250 ms of when the player's getters last answered, and has been still, with no gap, for the last stall time, counted to the evaluation's own time, and at least one clock has a record (row 12).
  A clock has a record once it has given a valid reading since the last event (engagement, an unpause and a `start` among them).
  The request does not start the records afresh; it starts each clock's still run at the timestamp taken straight after it, so the whole stall time lies after the request.
  A clock that was readable and then went out of sight keeps the fallback away until it has been read again and has stood still for a stall time.
  Clocks that cannot be read at all are no evidence;
- at least one read is queued in mpv (row 13);
- the commit step finds all of this unchanged straight before the fallback.

**The commit step.**
The request and the fallback are taken only through one step, straight before the player call or the fallback:

1. It takes the host time, reads the timebase and item time once each, then asks for the item's status, `timeControlStatus` and, only while waiting, the waiting reason.
   It takes the host time again after the last answer to check for gaps and stale readings.
2. It then samples what does not come from the player and can change while the player is being asked: the delivered offset and duration, the sink's own end of file, whether the source is dry and the queued end of file (both from one read of mpv's queue, under its lock, so a seek that clears the queue can't leave a full queue from before it beside an end of file from after it), and last the hold (through its option cache, "The hold" below).
3. It runs the whole evaluation again on those values, the five steps before the table included, with every effect an evaluation has.
   The evaluation calls nothing: not the player, and not mpv.
   A reading that shows a change restarts the park, a difference of 1 ms ends a still run, a hold or a new waiting status is an event, and a player that now reports playing gets nothing.
   With almost no host time between two readings, a difference of 1 ms is a change.
4. It samples the three pending counts, in one read, last ("System pauses" below).
   A route change that is pending cancels the action, and becomes an event only when its own block on the AO queue runs and finds it current: a notification posted before mpv's last `start`, unpause or `reset` is dropped there, and never starts an event wait.
   An interruption or a lost route that is pending cancels the action and times the park again, but does not latch the system pause: the count carries no time, so it may be a notification posted before mpv's last `start`, unpause or `reset`, which its own block drops. A fresh one latches when its block runs.
   A pending time jump cancels the action too.
   Only its own block on the AO queue can apply it, and only for the sink's item.
5. The action is taken only if the evaluation asked for the same action again and nothing was pending.
   Otherwise nothing is done and nothing more is logged, and whatever is still due comes up again at a later evaluation.

So no player call lies between the samples of the hold, mpv's queue and the pending counts and the action.
What remains unseen is a change that happens after its own sample: a clock that moves after it was read, an end of file that mpv queues after the queue was sampled, a hold that is set after the hold was sampled, a notification that is counted after the counts were sampled.
The step cannot see those; the next evaluation takes them in.

The step runs twice for each action: once before the line is logged, so that no line is logged for an action that is already off, and once after it, because logging takes time and takes locks.
So the warning can appear without its request, and the error without its fallback, when something changes while the line is being logged (2.9).
The step is not run while no action is due.

The watch does not put a due action off to wait for signs of life.
Two things do that work.
A comparison that shows a change restarts the park, so a clock that has begun to move again is no longer parked when an action would be due.
And the commit step drops a request or a fallback when a clock shows a change against its earlier reading, and drops a fallback when a clock has moved by 1 ms, which ends its still run.

**Why each number is what it is:**

- **2 s.**
  It is the default `compressed-start-grace` and the resume anchoring cap (3.4.11): the longest the sink already treats as an ordinary wait for a clock to move.
  Vivid's measurements on AirPlay put a mid-title resume or seek at about 0.5 to 0.6 s and a new item at about 0.85 s after the recovery seek (3.4.10), all inside it.
  The watch is never less patient than start-up supervision: a longer `compressed-start-grace` lengthens it, a shorter one does not shorten it.
- **A tenth of the host time, and 1 ms (a change).**
  A clock that plays runs at 1; a tenth of that is the least the watch takes for a clock that has gone somewhere else.
  The 1 ms floor is there because evaluations can run microseconds apart, and a difference of a microsecond between two such readings is no sign of anything.
  Both are judgements, not measurements.
- **100 ms and 250 ms (coalescing and the comparison limit).**
  100 ms is two feed intervals: a clock that the player updates in 100 ms steps, read every 50 ms, then shows its step at every comparison and is never compared standing in between.
  250 ms is five feed intervals: a comparison across more than that has missed readings, and proves nothing about the time in between.
  Both are judgements too.
- **Half real time for 500 ms (moving).**
  Half real time separates a playing clock, which runs at 1, from one that is not playing; 500 ms is ten feed intervals.
- **Delivery still advancing (row 3).**
  A player that is still taking data is pre-rolling or reconnecting, not parked.
  The sink stops reading once the stream is a full lead ahead of a stationary clock, so delivery cannot advance for long by itself.
- **A second delivered (row 5).**
  The same amount that primes rate 1 at start-up.
  With `automaticallyWaitsToMinimizeStalling` off, a player that runs out of data plays up to what it was given and stops there: that is a slow source or a rebuffer, which mpv handles, or a loader request the sink cannot answer yet, and not a park.
  The fed duration alone would not show it: after the player drops its request, the sink goes on filling the window with bytes the player does not have.
  If more is delivered while the player stays stopped, the park is timed from the evaluation that saw it.
- **Evaluations more than 1 s apart (row 1).**
  Feed steps come every 50 ms.
  A longer gap means the sink was not running (the app was suspended in the background, or the AO queue was held), and the time in between is not counted as a park.
- **Pause.**
  Supervision does not run while the desired state is not playing, and the unpause times the park from its own rate-1 request, so the 2 s resume anchoring window of 3.4.11 always fits before the watch can act.
- **Seek, reset and reload.**
  A reset tears the item down and clears the watch; the next item is under start-up supervision (3.4.10) until it engages, so the graces, the recovery seek, the slow-source extensions and start anchoring are unchanged.
  A speed change away from 1x and a fallback replace the AO.
- **One request, then the fallback on evidence (rows 10 to 14).**
  A request that works needs no second one; each later park gets its own.
  A clock that ignores the request, on the evidence above, is treated like a start that never engaged: the format is blocked for the reload, mpv reloads audio as PCM (3.4.13), and the PCM `init` clears the block (3.2.3).
- **A player that reports playing (row 7).**
  This is a deliberate choice: the status is the player's own word that it is playing, and the shipped sink never acted on such a player.
- **The end of a stream (rows 8 and 11).**
  A reload there would refresh-seek and replay or cut the end of the title (see "The end of a title" below).
  Rate 1 may be asked for once, so that a tail the player already holds can play, and once only, whatever restarts the park's timing in between.
  Nothing follows the request: the watch does not fall back and does not read from mpv, and mpv ends the title by its own timing, as it does with the shipped sink.
- **A dry source (row 13).**
  With less than one read queued in mpv a reload has nothing to start from.
  When a whole read is queued again and the clock is still parked, the fallback follows at the next evaluation.

**System pauses.**
A call, Siri, an alarm or an unplugged headphone pauses `AVPlayer` on purpose.
The watch must not restart such a player, and must not take it for a broken clock.
On iOS and tvOS the compressed sink observes two `AVAudioSession` notifications, for the shared session, from a successful `init` until `uninit`:

- `AVAudioSessionInterruptionNotification` of type began latches the system pause.
  Before iOS 16 a began notification could also report, late, that the app had been suspended (`AVAudioSessionInterruptionWasSuspendedKey` true up to 14.5, `AVAudioSessionInterruptionReasonKey` `AVAudioSessionInterruptionReasonAppWasSuspended` after it); that one is ignored, because no pause is in progress.
  The SDK's headers say the reason has not been sent since iOS 16, so on the systems Vivid supports the check never fires; it stays for the engine's own minimum of 14.
  The two keys are read by their names, because the first has been deprecated since 14.5 and the second is not declared for tvOS.
- `AVAudioSessionRouteChangeNotification` with reason `AVAudioSessionRouteChangeReasonOldDeviceUnavailable` latches it too.
  It is not an event as other route changes are, and does not need to be: the latch stops the watch, and what ends the latch is an event.

The iOS and tvOS 27 SDKs deprecate `AVAudioSessionInterruptionNotification` and its type key in favour of `AVAudioSessionDidBecomeInactiveNotification`, which exists from iOS and tvOS 27 only.
The engine is built with Xcode 26.6 (`engine/pins.ini`), whose SDK does not declare the new notification, and Vivid's minimums are iOS 18 and tvOS 26, where only the older one exists, so the sink observes the older one.
A deprecated notification is still posted; whether iOS and tvOS 27 do so is device check 85 (14.2).
When the pinned Xcode reaches 27, the sink should also observe the new notification, taking a deactivation whose source is the system as a pause.

While the system pause is latched the watch makes no request and no fallback (row 1), and an event window that is running stands still.
The latch is not an event by itself, but only mpv's own `start`, unpause or `reset` end it, and each of those is an event.
So once mpv has cleared the latch the watch is in the event wait: requests, and no fallback until a clock has been seen moving.
A notification arrives on whatever thread posts it and reaches the sink through a block on the AO queue, which may be waiting behind a feed step that is already running.
So the observer also counts it at once, on the posting thread, until that block has run.
There are three counts: one for a pause (an interruption, or a lost route), one for any route change, and one for a time jump (below); a lost route raises the first two.
The commit step samples them last, straight before every rate-1 request and every fallback.
A notification whose count was raised before that sample cancels the step's action, whichever it is: a route change is taken as an event at once, and a pause times the park again and is latched by its own block, if it is not stale.
A notification that is posted after that sample is not seen by that step, and takes effect when its block runs.

The observer also records when each notification was posted, on the clock the sink reads.
It takes that timestamp first, before it raises the count.
Each observer stamps its notification with the host time as its first step, before it reads the notification. A notification stamped before mpv's last own `start`, unpause or `reset` is dropped when its block reaches the AO queue: mpv's request is the newer of the two, so an interruption whose observer ran before an unpause cannot latch the system pause after it.
Because the stamp comes first, a `start`, an unpause or a `reset` that runs on the AO queue after the stamp is the later of the two, and the notification is dropped.
That holds for the route change and time-jumped notifications too.
The boundary is the observer's own start: a notification carries no time of its own, so one that the system posted before an unpause but that reaches its observer only after it is stamped after the unpause and taken as new. An interruption like that latches the system pause until mpv's next `start`, unpause or `reset`, which leaves playback as the shipped sink leaves it; the app's hold is the authoritative input for interruptions.
A notification that has been stamped and not yet counted is not visible to a commit step, and takes effect when its block runs.

Only mpv's own `start`, `set_pause(false)` or `reset` clear the latch.
The end of an interruption does not: the app decides whether to resume, and tells the engine by unpausing mpv.
The AO cannot tell why mpv unpauses.
mpv also unpauses its output by itself when it leaves its own buffering pause (`player/playloop.c`, the cache pause), and that clears the latch like any other unpause; the shipped sink already asks `AVPlayer` for rate 1 at every unpause, so this is not new behaviour from the watch.
The hold does not change that: it stops the watch, not mpv's own transport calls ("The hold" below).
Start-up supervision (rows 1 to 9 of 3.4.10) does not look at the latch; the hold covers start-up too.

**The time-jumped observer.**
On every platform the sink also observes `AVPlayerItemTimeJumpedNotification`, from a successful `init` until `uninit`.
It is registered for any object, because the sink's current item may be read only on the AO queue: the observer passes the notification's item to the AO queue, which compares it with the sink's current item there and ignores a notification for any other item.
For the current item it is an event like any other: the clock was moved, not played.
It has a pending count like the session notifications, raised on the posting thread, after the timestamp is taken, until its block has run.
That count cannot tell whose item jumped, for the same reason, so a jump of any item of any player in the process counts as pending until its block has run.
Like the session notifications, it is stamped as its observer's first step, and one stamped before mpv's last own `start`, unpause or `reset` is dropped.
A pending jump only stops the action that is due at that moment, which comes up again at a later evaluation if nothing else has changed; it becomes an event only when its block finds that it was for the sink's item.
The three observers share one object, whose lifetime is in 3.2.6.

**The hold.**
`ao-avfoundation-compressed-hold` is the app's way to say that a system pause or a route change is in progress.
It is an option group of its own (mpv's `global_opts` for an AO driver), so the sink can follow it through an `m_config_cache`, which it creates at `init` and updates every time supervision samples the hold (at every supervision evaluation, in every commit step and in the evaluation that follows a request), on the AO queue only; the other options are a copy made at `init`.
It has no update flag, so setting it reloads nothing in mpv.
While it is set:

- the stall watch times the park from every evaluation (row 1), so it makes no request and no fallback, and it does not read the clocks into their records;
- every such evaluation is an event for the watch, and an event window that was already running stands still for as long as the hold lasts;
- start-up supervision still requests rate 1 once the stream is primed (row 2 of 3.4.10) and still engages (row 4), but in place of rows 5 to 9 it sets the deadline again at every evaluation, to now plus the grace that applied (the initial grace in initial-start mode before the recovery seek, the ordinary grace otherwise), so there is no recovery seek and no fallback.

The hold does not stop the sink's ordinary transport.
An mpv unpause, including mpv's own when it leaves its cache pause, and a `start` still request rate 1 on the player, exactly as the shipped sink does, and clear the system pause latch (3.4.12).
So the hold alone does not keep the player paused: during an interruption the app must pause mpv as well as set the hold.

The sink remembers the hold as its last evaluation saw it.
At the first evaluation that finds it cleared, before any row runs, the start-up deadline is set again from that moment, the allowance for an item that is not ready yet (row 7 of 3.4.10) starts again from it, the watch's park is timed from it, and the release is an event for the watch.
So nothing that came due while the sink was held, or while it was not running at all, is acted on, and what a clock did during the hold counts for nothing: a clock that advanced only while the sink was held has not been seen moving.
Before engagement, a recovery seek therefore comes one grace after that evaluation, and start-up's fallback one more after that.
After engagement, a rate-1 request comes one stall time after that evaluation if the clock is parked, unless the hold began inside an event window that has already had its request; no fallback follows until a clock has been seen moving.
A held item that is not ready gets the ordinary grace from the release, not the initial grace: with Vivid's AirPlay graces (1 s and 0.25 s) and the hold released at 10.05 s, the recovery seek comes at 11.05 s, not at 10.30 s.
The hold does not clear the system pause latch and does not give an event window that was already running a second request: that window goes on from where it stood.
A fallback for another reason (a rejected item, 3.4.7) is not held back.

**How Vivid should use `compressed-hold`.**
The hold stops the stall watch, and stops start-up supervision's recovery seek and fallback.
It pauses nothing, and it does not stop mpv's own transport: if mpv unpauses or starts the output while the hold is set, the sink asks the player for rate 1 as it always has.
So for an interruption the app must do both: set the hold and pause mpv.

- Set it to `yes` when an audio session interruption begins, together with pausing mpv; when the app starts a route change itself, or learns that one is in progress; and before it pauses mpv for an unplugged device.
- Keep it set until the app itself decides that playback should go on: after the interruption has ended and the app has chosen to resume, or once the route has settled.
  Keep mpv paused for as long as the player must stay paused.
  Do not rely on the sink's own latch in place of the two: when the app has not paused mpv, mpv unpauses its output by itself as it leaves its cache pause, and that unpause clears the latch and asks the player for rate 1.
- Clear it together with the app's own resume (setting it to `no` straight before or straight after unpausing mpv).
  Left set, it only delays the recovery of a real stall.
- After it is cleared the watch is request-only until it has seen a clock moving for 500 ms: one rate-1 request in each event window if the clock is parked, and no fallback.
  So a hold never leads to PCM by itself, and a player that does not come back after a hold stays in passthrough, silent, until it plays, the viewer acts or the app does.
- Set it with `mpv_set_property_string(handle, "ao-avfoundation-compressed-hold", "yes")`; it can be set at any time, with or without an audio output open, and it lasts until it is set again.
- If the app never sets it, nothing changes at start-up, and after engagement the watch relies on the notifications and the event wait alone.
  An interruption or an unplug then leaves the sink waiting for mpv's unpause, as releases up to `0.3.0` do for every park.
- Pausing mpv when an interruption begins and unpausing it when the app decides to resume is what clears the latch; without that, passthrough stays silent after an interruption until the viewer pauses and plays, exactly as before this patch.

**The end of a title.**
This is from mpv 0.41's source (`player/audio.c`, `player/loadfile.c`, `audio/out/buffer.c`), with `gapless-audio` at its default `weak`, which Vivid leaves alone, and from runs of macOS builds of earlier revisions of the patched tree.

- mpv's audio delay for this sink (`ao_get_delay`) is two parts: the end time given with the last read (3.4.8) less the time since, counted down in real time whatever `AVPlayer` does and never below 0; plus the audio still on mpv's side, which is the samples in its AO input queue and in the frame its buffer is part-way through, at the output's rate.
- When mpv's decoder has output the stream's last audio, mpv marks audio as ended at once (`fill_audio_out_buffers`: with gapless audio it does not wait for the output) and video runs on by its own timing.
  The sink goes on reading what mpv has queued and `AVPlayer` plays it out.
- The queue now ends with an end of file.
  With a full lead the sink is not reading, so its own end-of-file state stays unset for as long as that lasts; when less than one read is left, the prefetch guard (3.4.9) also holds the last read back until less than 1 s is in reserve.
  The last read comes back short with end of file; mpv, which has already marked audio as ended, does not reset the output for it.
- The title ends when video ends.
  mpv keeps the output for the next file when the format is the same; when it closes it instead (another format, or playback stopping), `uninit_audio_out` first runs `ao_drain` if the output still counts as playing, which waits once for the delay above plus 250 ms and then resets the output.
- With gapless audio and a next file of the same format, that file's audio is queued behind the end of file and the same item goes on playing it; the queue no longer ends with an end of file, and the stream is not ending.
- With a next file that has video, mpv holds that file's audio back for as long as the output still counts as playing the previous file (`player/audio.c`, the verbose line `blocked, waiting for old audio to play`).
  The output stops counting as playing when its read reaches the end of the stream in mpv's queue (`audio/out/buffer.c`).
  With a parked player and a full lead the sink does not make that read, and neither does the watch, so the next file waits for as long as the player stays parked.
  That needs a next file in mpv's playlist, which Vivid never has (below).
- With `keep-open=yes` and no next file, `eof-reached` turns yes when video and audio have both ended (`player/command.c`), and with gapless audio that does not wait for the output.
  mpv's own pause at the end of a file kept open (`keep-open-pause`, on by default) does wait for the output to stop counting as playing (`player/playloop.c`, `handle_keep_open`).
  Behind a parked tail it therefore does not come until a read of the sink's reaches the end of file or the output is reset.

So a clock that parks in a title's last seconds meets rows 8 and 11, by an end of file that is queued or one that the sink has read:

- with a second delivered past it, it gets rate 1 once; if it moves, the title ends as it always has;
- if it stays parked, the sink does nothing more: no fallback, and nothing is read from mpv (row 11).
  The sink goes on serving loader requests, and its feed reads from mpv again only if the clock moves far enough for the lead to allow it.
  mpv ends the title by its own timing, exactly as the shipped sink leaves it.
  What was left in `AVPlayer` is not heard;
- the request is made once in each end-of-stream park: mpv's own `start` or unpause clears it, so a tail that parks again after one gets its own request (mpv's unpause also requests rate 1 itself, 3.4.12, apart from the watch).
  The end-of-stream request stands through every later timing of the park (a clock that stirred and stopped again, a little more delivered, a hold, an event, the end of an event window), so none of them brings a second request (row 8);
- the end-of-stream request is cleared when the stream is no longer ending (audio was queued after the end of file), when a clock has been seen moving, and by engagement and mpv's own `start` or unpause.
  A tail that parks after that gets one request again;
- in the event wait it is the same: one request, and mpv goes on waiting for the tail, as with the shipped sink; if the route plays, the tail is heard;
- there is never a fallback at the end of a stream;
- if a following file's audio arrives behind the end of file (gapless audio, no video) and the clock is still parked, the stream is no longer ending and the park is an ordinary one again.
  The end-of-stream request never stands in for the request of a park.
  A park that was timed again after it makes its own request first, and can fall back only a stall time after that, on all the evidence.
  A park that has not been timed again since the watch made its request keeps that request, as any park does.

Measured on 19 December 2026 on macOS host builds of earlier revisions of this patch, with silent 30 s E-AC-3 files and the real `AVPlayer`, parked at 22 s by test instrumentation (it sets the player's rate to 0) that also drops rate-1 requests where the case says so.
The present code has not been run for these cases.
What is kept here was measured on a revision that, like the present code, read nothing from mpv at the end of a stream, or in a run where no such read was made.
On that host a rate of 0 set this way brought no time-jumped notification that the watch took as an event; what a device's player posts when the system parks it is not known (14.2, checks 84 and 87).

- **An audio-only file with no successor, requests dropped.**
  mpv's drain timed out and reset the output about 8 s after the park (10 s after the file's audio was decoded).
  The unplayed tail is not heard.
- **Two videos in mpv's own playlist, requests dropped.**
  The second title stayed at `time-pos` 0 with `core-idle` yes for as long as the run went on.
  A player that never plays is not taken to PCM there.
- **The same with the request honoured.**
  mpv waited for the old audio (the `blocked` lines, for about 1.2 s) and the second title played on in passthrough, with no fallback.
- **An audio-only gapless successor.**
  An ordinary park, because the stream is no longer ending and nothing has happened since the clock was last seen moving: with requests dropped it fell back 4.2 s after the park and the next file went on as PCM, and with the request honoured the same item played on into the next file.

In Vivid today every load makes a new mpv core, issues one `loadfile` with `replace` on it and sets `keep-open=yes`, and the app ends an episode from mpv's `eof-reached` property.
So mpv never has a next file queued in Vivid, and mpv's playlist successor cases do not arise there: no next file waits on the parked output, and no following file's audio is queued behind the end of file.
What arises is the `keep-open` case, which the watch leaves as the shipped sink leaves it: `eof-reached` when video ends, a parked tail that is not heard, and mpv's own pause at the end waiting on the output.
How long mpv takes to end a title behind a parked tail has been measured only for the audio-only case above.

A fallback at a title's end would add a reload and a refresh seek to a title that is ending, which could replay or cut its last seconds.
With `gapless-audio=no`, which Vivid does not set, mpv would instead wait for the output's short last read before ending audio, and reset the output at once when it came; with a parked clock and a full lead the sink does not make that read, so audio would not end until the clock moved or the output was reset, as with the shipped sink.
That setting has not been run.
None of this has been checked on a device (14.2, check 84).

**What the watch deliberately does not handle.**
In each of these the sink stays in passthrough and playback is left as releases up to `0.3.0` leave it.
That is safe because the shipped sink never acts after engagement: a recovery the watch misses is no worse than today, while a wrong request or a wrong fallback would break playback that works.

- **A clock that swings between two values.**
  A swing that amounts to a change at every comparison restarts the park every time, so such a clock gets neither the request nor the fallback.
  A swing of 1 ms or more that is too small to be a change is a creep (next): the request only.
  Only a swing slow enough to rest on one value for a stall time is parked there, and only one that then rests for another stall time gets the fallback.
- **A slow creep.**
  A clock that gains less than 1 ms from one compared reading to the next is still, and is treated as parked: the request, then the fallback.
  A clock that gains 1 ms or more in a comparison, but less than a tenth of the host time, gets the request and nothing more: it has not changed, so it is parked, and it is not still, so there is no evidence for the fallback.
  With comparisons 100 ms apart that is a clock running at between 1% and 10% of real time.
- **A player that reports playing.**
  It gets no request and no fallback for as long as it says so, whatever its clocks do.
  Once it stops saying so, the request comes at the next evaluation, and the fallback can follow.
- **A park after any event.**
  Until a clock has been seen moving for 500 ms after the event, the watch only asks for rate 1 once in each event window.
  A route, a hold or an unpause that leaves the player parked for good therefore never ends in PCM by the watch.
- **A time jump in answer to the watch's own request.**
  If the player posts `AVPlayerItemTimeJumpedNotification` when the watch's rate-1 request reaches a parked player, that park is in the event wait from then on: requests, and never the fallback.
  Whether the player does so is device check 87 (14.2).
- **Clocks that cannot be read.**
  They get the request, judged at the last valid pacing clock reading, and never the fallback.
  A clock that goes out of sight after the request keeps the fallback away until it has been read again and has stood still for a stall time.
- **Less than a second delivered past the clock.**
  The watch does not act, even if the sink holds more that the player never asked for.
- **A player that answers each request by moving a little and parking again.**
  Each change restarts the park, so it gets a request for each park and never the fallback.
- **Events that keep arriving less than a stall time apart.**
  Every event times the park again, so no request comes due while they last.
- **A tail that stays parked at the end of a title.**
  One request and nothing else: no fallback and no read from mpv.
  mpv ends the title by its own timing, as it does with the shipped sink ("The end of a title" above).

**Limits.**

- The warning and the error can each appear without their action.
- The numbers above (a tenth of the host time, 1 ms, 100 ms, 250 ms, half real time for 500 ms, 15 s) are judgements, not measurements.
- The device trials of patch `0017` did not cover the full checklist (14.2).
  Checks 76 to 88 cover what parks the clock in the first place, whether rate 1 is honoured in each such case, whether a parked player's clocks read as standing still, and whether each system pause, route change and time jump arrives as the notifications above describe.

**The passthrough block.**
A fallback by the watch records the passthrough block for its mpv instance, like any other fallback.
How that block is bound to the reload it exists for, and when it is dropped, is in 3.2.3.

Vectors in 9.3.10 pin the outcomes.

### 3.5 Threading

- mpv's core thread calls `init`, `uninit`, `control`, `reset`, `start` and `set_pause`, outside mpv's AO buffer lock for pull drivers.
  The AO queue runs feed steps, the loader delegate, PCM readiness callbacks and timers.
  Renderer notifications arrive on whatever thread posts them.
- Compressed sink: all state except volume and mute lives on the AO queue, and `ao_read_data` is called only from there.
  Audio session and time-jumped notifications (3.4.16) arrive on whatever thread posts them and are passed to the AO queue asynchronously, never by waiting on it.
  The three counts of notifications still on their way (one for a pause, which is an interruption or a lost route, one for any route change and one for a time jump) are atomic: the posting thread raises them, the block on the AO queue lowers them once it has run, and the stall watch's commit step reads them.
  `AVPlayerItemTimeJumpedNotification` is observed for any object: its block passes the notification's item to the AO queue, the only place the sink's current item may be read, and the comparison is made there.
  Its count is raised before that comparison can be made, so it counts a jump of any item until the block has run.
  `uninit` removes the observers first and then stops the observer object on the AO queue; a block that reaches the queue later finds it stopped and touches nothing, and the blocks hold the object and the queue (3.2.6).
  The `compressed-hold` option cache is created in `init`, before anything runs on the queue, and from then on is updated, read and left alone only there.
  The passthrough blocks (3.2.3) and the list of block owners are the state shared between AO instances, each behind its own lock, which is never held across a call into mpv or AVFoundation.
- PCM on iOS and unbounded tvOS: upstream's threading.
- Bounded PCM on tvOS: every state change, tick, notification and control runs on the AO queue.
- Anything that can be reached while already on the AO queue runs inline.
- Teardown: timers cancelled on the queue before release; the loader invalidated on the queue before release; for a fresh sink, observers removed before the old renderer is released (`uninit` keeps upstream's order, 3.2.6).

### 3.6 Where the audio behaviour came from

These behaviours came from Vivid's old audio-driver patch (blurbery) rather than the third-party series.
They are in today's shipped binaries, and that patch cannot apply to pristine mpv or to Vivid's series, so **the new AO must carry every one of them, with their options, log lines and binary markers.
None of them is optional**:

- the end-of-file restart in the compressed sink and its log line (3.4.12);
- `manage-audio-session` and the session rules when it is off (3.2.4);
- `compressed-start-grace`, `compressed-first-start-grace` with the readiness hold and initial-start mode (3.4.10), and `compressed-buffer` (2.2, 3.4.6);
- both anchoring options, resume detection and its log line (3.4.11);
- the recovery seek no longer postponed by progress, with slow-source extensions only after it (3.4.10);
- the prefetch guard in both sinks (3.4.9);
- the bounded tvOS PCM mode (3.3.3);
- the trace edges, the detail window, the faster heartbeat, the engagement and initial-start lines and the PCM transport line.

## 4. Video output

The VO is new: pristine mpv 0.41.0 has no `avfoundation` video output.
It puts decoded frames, hardware or software, on the host layer as timed sample buffers, owns that layer's timebase, and draws subtitles either on its own sibling layer or, during Picture in Picture on iOS, into the frames.
It never scales, tone-maps or re-renders the picture apart from the Picture in Picture subtitle composite.

### 4.1 Accepted image formats (`query_format`)

Accept exactly these and refuse every other, so that upstream's automatic conversion handles the rest:

- `IMGFMT_VIDEOTOOLBOX`;
- `IMGFMT_NV12`;
- `IMGFMT_420P`;
- `IMGFMT_P010`;
- the two formats mpv maps from `AV_PIX_FMT_YUV420P10` and `AV_PIX_FMT_YUV420P12` through upstream `pixfmt2imgfmt` (upstream has no named constant for them).

This set decides whether mpv inserts a converter, and therefore what `video-out-params` reports to the bridge for Match Content.
Keep it exactly.
`IMGFMT_VIDEOTOOLBOX` is accepted whatever CoreVideo pixel format the buffer holds (8-bit or 10-bit, 4:2:0, 4:2:2 or 4:4:4).

### 4.2 Hardware (VideoToolbox) frames

- As upstream does, the decoded `CVPixelBufferRef` sits in plane 3 of the `mp_image`.
  The VO enqueues that same buffer, with no copy and no conversion.
- The buffer keeps whatever colour attachments VideoToolbox and FFmpeg gave it (primaries, transfer, matrix, colour space, mastering display, content light level, chroma siting, clean aperture). **The VO must not tag hardware buffers from mpv's parameters**: Dolby Vision profile 5 in particular must keep primaries and matrix unset.
- Before enqueueing, the VO changes the decoder's buffer in at most three ways: the pixel-aspect attachment (4.5); a missing transfer function on Dolby Vision frames (4.4); and, while Picture in Picture compositing is on and a subtitle is showing, the subtitle composite (4.14.7 and 7.3).

### 4.3 Software frames: upload and colour tags

Software frames occur in the simulators (Vivid sets `hwdec=no` there), after a software fallback on a device, and for embedded cover art (4.16.1).

**Destination format.**
Every software frame is copied into a biplanar CoreVideo buffer:

| mpv format | CoreVideo format |
| --- | --- |
| `IMGFMT_NV12`, `IMGFMT_420P` | `kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange` (`420v`) |
| `IMGFMT_P010`, 10-bit planar 4:2:0, 12-bit planar 4:2:0 | `kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange` (`x420`) |

The video-range codes are used even for full-range sources.
Keep this (hazard V14).

**Upload pool.**

- One `CVPixelBufferPool` for uploads, keyed on width, height and format, sized to the image's `w` and `h`.
  When any of the three changes, the old pool's excess buffers are flushed and a new pool replaces it.
- Pool attributes: minimum buffer count 3, maximum buffer age 1.0 s.
- Buffer attributes: the pixel format, width and height, `kCVPixelBufferMetalCompatibilityKey` true, and an empty `kCVPixelBufferIOSurfacePropertiesKey` dictionary (so buffers are IOSurface-backed).
- Every pool the VO creates (upload, subtitle, composite output) uses these attributes.

**Copy rules.**
Chroma dimensions are half the luma dimensions, rounded up.

- 8-bit planar 4:2:0: luma copied row by row, `w` bytes per row, or as one block when source and destination strides are equal.
  Each chroma output row interleaves the U and V rows sample by sample, U first, for ceil(w/2) samples over ceil(h/2) rows.
- 10-bit planar 4:2:0: every 16-bit sample (luma, U and V) is shifted left by 6 bits, so the 10 significant bits sit at the top of the word; chroma is interleaved as above.
- 12-bit planar 4:2:0: as 10-bit, but shifted left by 4 bits, so the 2 extra low bits stay in the word.
- NV12 and P010: each destination plane is copied row by row for the destination plane's height, each row copying the smaller of the two strides in bytes, or the whole plane as one block when the strides are equal.
  Missing source planes are skipped.

**Failures** (an unsupported format, pool creation failure, no buffer from the pool) log at error level and skip the frame: nothing is enqueued for that flip and the drop counter does not change.

**Colour tags.**
After the upload, from the held image's own `mp_image_params` (per frame, not `vo->params`):

| mpv value | Attachment set |
| --- | --- |
| Primaries BT.709 | `kCVImageBufferColorPrimariesKey` = `kCVImageBufferColorPrimaries_ITU_R_709_2` |
| Primaries BT.2020 | `kCVImageBufferColorPrimariesKey` = `kCVImageBufferColorPrimaries_ITU_R_2020` |
| Transfer sRGB | `kCVImageBufferTransferFunctionKey` = `kCVImageBufferTransferFunction_sRGB` |
| Transfer BT.1886 | `kCVImageBufferTransferFunctionKey` = `kCVImageBufferTransferFunction_ITU_R_709_2` |
| Transfer PQ | `kCVImageBufferTransferFunctionKey` = `kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ` |
| Transfer HLG | `kCVImageBufferTransferFunctionKey` = `kCVImageBufferTransferFunction_ITU_R_2100_HLG` |
| Colour system BT.601 | `kCVImageBufferYCbCrMatrixKey` = `kCVImageBufferYCbCrMatrix_ITU_R_601_4` |
| Colour system BT.709 | `kCVImageBufferYCbCrMatrixKey` = `kCVImageBufferYCbCrMatrix_ITU_R_709_2` |
| Colour system BT.2020 non-constant, BT.2020 constant, BT.2100 PQ, BT.2100 HLG | `kCVImageBufferYCbCrMatrixKey` = `kCVImageBufferYCbCrMatrix_ITU_R_2020` |
| Any other primaries, transfer or colour system | nothing for that key |

- All attachments use `kCVAttachmentMode_ShouldPropagate`.
- If at least one of the three was set, a colour space made from the buffer's propagatable attachments with `CVImageBufferCreateColorSpaceFromAttachments` is attached as `kCVImageBufferCGColorSpaceKey`, when that succeeds.
- The VO only adds tags; it never removes one it cannot map.
- No mastering display, content light level or chroma siting metadata is added: a software-decoded HDR10 frame carries only primaries, transfer, matrix and colour space.

### 4.4 Dolby Vision transfer repair

**Detection key (cross-component contract).**
A pixel buffer is a Dolby Vision passthrough frame when it carries a CoreVideo attachment whose key is the string `DolbyVisionRPUData`.
That attachment is VideoToolbox's own: no public constant names it and nothing in the engine creates it.
It appears on frames from the native Dolby Vision HEVC sessions that section 5 sets up.
The string must match exactly.

**Repair.**
For hardware frames whose buffer is the decoder's own (including one composited in place) or a YUV composite copy made under 7.3, never for the Core Image composite output.
All three must hold:

1. the held image's own parameters (per frame) give the colour system as Dolby Vision (`PL_COLOR_SYSTEM_DOLBYVISION`, which upstream mpv sets from the frame's Dolby Vision metadata);
2. the buffer carries `DolbyVisionRPUData`;
3. the buffer has no `kCVImageBufferTransferFunctionKey`.

Then set the transfer function from the image's transfer value with the table in 4.3 (PQ for Dolby Vision), or nothing if the value has no mapping.
Primaries and matrix are never touched here.
The repair comes after the pixel-aspect step and before the format description is chosen.
In practice it is the only PQ tag profile 5 frames keep, since FFmpeg's attachment step removes the transfer VideoToolbox gave them when their VUI leaves it unspecified (5.7, 12.4).

### 4.5 Pixel aspect

For the buffer about to be enqueued, after any composite, using `vo->params`:

- when `vo->params` is absent, the buffer is left as it is;
- **attach** `kCVImageBufferPixelAspectRatioKey` when the buffer's width and height equal `vo->params` `w` and `h`, `p_w` and `p_h` are both positive, and they differ.
  The value is a dictionary with `kCVImageBufferPixelAspectRatioHorizontalSpacingKey` = `p_w` and `kCVImageBufferPixelAspectRatioVerticalSpacingKey` = `p_h`, propagatable;
- **otherwise remove** that attachment.

Without the attachment the layer shows non-square pixels as square.
Removing it elsewhere stops a pool buffer from keeping an earlier frame's value.

### 4.6 Format descriptions and sample buffers

- **Video format description.**
  One cached `CMVideoFormatDescriptionRef`, reused while `CMVideoFormatDescriptionMatchesImageBuffer` is true for the buffer and otherwise replaced by a new one from `CMVideoFormatDescriptionCreateForImageBuffer`.
  The description therefore follows the buffer's size, format and attachments.
  No codec-specific extensions are added (no `dvcC`, `dvvC` or `hvcC`).
  If creation fails, log an error and skip the frame.
- **Video sample.**
  Created with `CMSampleBufferCreateReadyWithImageBuffer`.
  The presentation time is in nanoseconds (timescale 1,000,000,000), chosen per presentation mode (4.8).
  Duration and decode time are invalid.
  No sample attachments are set.
  If creation fails, log an error and skip the frame.
- **Subtitle buffers and samples** carry no attachments of any kind (no colour space, primaries, transfer, matrix or pixel aspect), on the buffer or the sample.
  A subtitle sample gets a new format description every time (not cached), and its presentation time equals that flip's video sample time.

### 4.7 Use of the sample buffer renderer

- Every renderer operation goes through the layer's `sampleBufferRenderer` (`AVSampleBufferVideoRenderer`, iOS and tvOS 17 and later): `enqueueSampleBuffer:`, `isReadyForMoreMediaData`, `status`, `requiresFlushToResumeDecoding`, `flush`, and `flushWithRemovalOfDisplayedImage:YES completionHandler:nil`.
- Enqueues, readiness polls, the reset and teardown flushes, and the subtitle-layer flushes for a consumed resize and a composite-mode change run on the VO thread.
  Recovery flushes and the status reads made during recovery run on main (4.11).
  `controlTimebase` is assigned and cleared on main.
- Below iOS 17 and tvOS 17 the VO is not supported (7.2).

### 4.8 Presentation clock

**One timebase per VO.**

- Created at VO creation with `CMTimebaseCreateWithSourceClock` on `CMClockGetHostTimeClock()`.
  If creation fails, log an error, drop the host layer reference and fail creation.
- The same timebase is the host layer's `controlTimebase` (set at creation, on main, synchronously) and the subtitle layer's (set when it is created).
  At teardown it is cleared from both (on main, synchronously) and released.
- The mode is read from `avfoundation-presentation` once, when the VO is created.
- **Reading the timebase.**
  A timebase time is converted to nanoseconds with `CMTimeConvertScale` at a nanosecond timescale and `kCMTimeRoundingMethod_Default`; a time that is not numeric reads as 0.

#### 4.8.1 Host mode (tvOS)

- At creation and at every reset (4.13), the timebase time is set to the current host time (`mp_time_ns()` as a nanosecond CMTime) and its rate to 1.0.
  From then on the timebase reads the same value as `mp_time_ns()`.
- Each sample's presentation time is the frame's target display time (`vo_frame.pts`) if positive, otherwise the host time at `draw_frame`.
  Redraws arrive with `pts` 0 and so present at once.
- No anchoring, no rate changes after the reset.
  `VOCTRL_PAUSE` and `VOCTRL_RESUME` are ignored, so frames already handed over (up to the queue lead, 128 ms) still show after a pause.

#### 4.8.2 Media mode (iOS)

- At creation and at every reset, the timebase time is set to 0 and its rate to 0.
- Each sample's presentation time is the frame's media time in nanoseconds, when `pts` is valid (not `MP_NOPTS_VALUE` and finite): `pts` × 1,000,000,000 plus 0.5 (minus 0.5 when `pts` is negative), evaluated in double precision as one fused multiply-add, rounded once, and then truncated towards zero.
  A finite value outside the int64 range is still valid and saturates to the int64 limits (12.2).
  Otherwise the best earlier media time: the last media time the VO anchored or followed; else the timebase's current time; else 0.
- Media mode exists for Picture in Picture, which reads the layer's timebase; Vivid's source there reports a range of 0 to the duration in seconds.

**Anchoring** is `CMTimebaseSetRateAndAnchorTime` with the rate, the frame's media time, and a source time equal to the timebase source clock's current time plus (target host time minus `mp_time_ns()` now), where that `mp_time_ns()` reading is taken straight after the source clock is read (12.2).
The source clock's time comes from `CMTimebaseCopySource` and `CMSyncGetTime`, or from the host time clock with `CMClockGetTime` if that is not numeric.
If the call fails, log a warning.

**Per enqueued frame**, after the readiness wait succeeds and before the samples go to the layers, the VO either anchors or adjusts the rate.
Frames without a valid media time leave the timebase alone.

*Nominal rate.*
The VO keeps a nominal playback rate, reading any value of 0 or below as 1.0.
It changes only when an anchor stores the rate it used, or when the frame carries a rate estimate (4.8.3) that differs from the nominal rate by more than 1% of it while playback is not paused; the estimate then becomes the nominal rate and the frame anchors.

*Anchor or slew.*
The frame anchors when any of these holds: no valid anchor exists (after creation, a reset, a recovery or a resume); playback is paused or the timebase is marked paused (the anchor rate is then 0); the nominal rate has just changed; or the phase error is above 50 ms in either direction (logged at verbose in milliseconds; the nominal rate stays).
Otherwise it slews.

*State after an anchor:*

- the servo starts over: integral 0, no previous evaluation time, last rate write = now;
- the remembered nominal rate and the applied rate both equal the anchor rate (so an anchor while paused stores 0, which later reads as 1.0);
- the anchor is valid, and the timebase's paused mark equals playback's paused state;
- the anchor counts towards the pacing summary.

*Phase error.*
With *A* the rate currently applied to the timebase (the nominal rate if none is recorded): *e* = frame media time − (timebase time now + projection), where the projection is (target host time − now) × *A*, computed in double precision and truncated towards zero to whole nanoseconds before it is added.
Positive *e* means the timebase is behind.
The largest |*e*| is kept for the pacing summary, sampled only on the frames that reach this decision: a valid anchor, neither playback nor the timebase marked paused, and no nominal-rate change on that frame.
A frame whose |*e*| is above 50 ms after a valid anchor is still sampled, before it re-anchors (4.18, 13.1).

*Slewing.*
With horizon *H* = 2 s, integral time *Ti* = 8 s and limit *L* = 0.015:

- *P* = clamp(*e* ÷ *H*, −*L*, +*L*);
- the integral gains *P* × Δ ÷ *Ti* (Δ and *Ti* in nanoseconds, multiplied before dividing, 12.2) and is clamped to ±*L*, where Δ is the host-clock interval back to the previous evaluation, only when 0 < Δ ≤ 500 ms (the first evaluation after an anchor adds nothing);
- *R* = nominal × (1 + clamp(*P* + integral, −*L*, +*L*)).

*Rate writes.*
`CMTimebaseSetRate` with *R* only when |*R* − *A*| > 0.0001 × nominal and at least 200 ms have passed since the last rate write or anchor; *R* then becomes the applied rate and counts as a rate update.
Otherwise the rate stays, though the integral has been updated.

In every case, the frame's media time becomes the last media time.

**Pause** (`VOCTRL_PAUSE`, media mode only): playback is marked paused; the timebase is anchored at rate 0 at its own current time with source time "now" (if the timebase time is not numeric: the held frame's media time when valid, otherwise the VO's last media time, otherwise 0), with a warning if that fails; the applied rate becomes 0 and the timebase is marked paused.

**Resume** (`VOCTRL_RESUME`, media mode only): playback and the timebase are marked not paused and the anchor becomes invalid, so the next frame anchors at the nominal rate.

#### 4.8.3 Estimating the playback rate

The estimator divides how far media time advanced by how long mpv says those frames last at the current speed.
It runs in `draw_frame` in both modes; only media mode uses the result.

**Inputs per frame with a valid media time:** the media time *m* in nanoseconds; a duration *d*, which is `ideal_frame_duration` × 10⁹ truncated towards zero when the frame is display-synced and `ideal_frame_duration` is positive (a result of 0 is then an unusable duration, 12.2), otherwise `vo_frame.duration` rounded to the nearest nanosecond with ties to even when positive, otherwise 0; and the nominal rate *n* (1.0 if 0 or below).

**State:** the previous sample (*m₀*, *d₀*), a fast window (media and duration sums, and a count), and an averaging window (media and duration sums).
Let Δ = *m* − *m₀* and *r* = Δ ÷ *d₀*.

**Outcome by input class.**
The classes are tested in the order given, and the first that applies decides; a zero step must leave the stored sample untouched, and a discontinuity must clear the windows before any ratio is used.

| Class | Condition | Previous sample | Windows | Estimate |
| --- | --- | --- | --- | --- |
| Unusable duration | *d* ≤ 0 | unchanged | unchanged | none |
| First sample | no previous sample | becomes this frame | unchanged | none |
| No media step | Δ = 0 | unchanged | unchanged | none |
| Discontinuity | Δ < 0; or \|*d* − *d₀*\| > max(250 µs, \|*d₀*\| div 100) with integer division; or *r* outside 0.05 to 8.0 | becomes this frame | both emptied | none |
| Near nominal | \|*r* − *n*\| ≤ 4% of *n* | becomes this frame | fast emptied; averaging gains (Δ, *d₀*) | when the averaging duration sum reaches 500 ms: averaging media sum ÷ duration sum, and only the averaging window is emptied |
| Far from nominal | \|*r* − *n*\| > 4% of *n* | becomes this frame | if the fast window already holds samples whose ratio differs from *r* by more than 4% of the window's own ratio (12.2), it is emptied first; then the fast window gains (Δ, *d₀*) | if the fast window now holds 2 or more samples: fast media sum ÷ fast duration sum, and both windows are emptied. Otherwise the averaging window also gains (Δ, *d₀*) and may complete as in the row above |

Any estimate outside 0.05 to 8.0 counts as none.
Every reset (4.13) clears the estimator completely, previous sample included.

**An estimate belongs to its frame.**
It is used only if that frame reaches the timebase step above with playback not paused.
If the frame is dropped or skipped, or playback is paused, the estimate is discarded at the next `draw_frame` and never carried forward.

### 4.9 Per-frame sequence

Upstream background, unchanged: without display sync (Vivid keeps mpv's default `video-sync=audio`), the core calls `draw_frame` when it takes a new frame, waits until the frame's target time minus the queue lead, then calls `flip_page`.
Repeat frames are not sent in this mode.
The core may drop late frames before `draw_frame`.
Redraws call `draw_frame` and then `flip_page` at once, with `pts` 0, `duration` −1, `repeat` false and `redraw` true, except that a redraw arrives with `redraw` false when the previous frame was dropped; the VO treats both alike.

**`draw_frame`** releases any image held from before.
If the frame has no current image, or is a repeat that is not a redraw, it holds nothing, sets the target time to now, marks the media time invalid and the estimate absent, and succeeds.
Otherwise it holds a new reference to the current image (failing if that fails); takes the media time from the image's `pts`, or the frame's current image `pts` if the image has none; takes the target host time from `vo_frame.pts` if positive, otherwise now; and runs the estimator.

**`flip_page`.**
These orderings are required:

1. A pending presentation resync (4.12) runs its forced recovery (4.11) before anything is enqueued.
2. With an image held, subtitles are rendered for that image (4.14.4) before the video sample is built, and the subtitle sample (if one is due on the separate layer) is enqueued immediately before the video sample, with the same presentation time, which keeps every cue on its own frame.
3. The video sample is built as: upload or pass-through; the Picture in Picture composite if it applies; pixel aspect; Dolby Vision repair; format description; sample.
4. The readiness wait (4.10) comes before the timebase step (media mode, 4.8.2), which comes before the enqueues.
   On a drop nothing is enqueued and the timebase is not touched.
5. If the subtitle layer's renderer is not ready, the subtitle sample is dropped (verbose line, counted for statistics) and the video sample is still enqueued.
   If a subtitle sample was due but not enqueued, change tracking is reset so the next frame renders again; the pending mark stays.
   This holds whatever the reason, including a video sample that could not be built and a deadline drop (12.2).

Also in every `flip_page`, in any order: the pacing summary is updated (4.18); every 60th call (whether or not an image was held) flushes excess buffers (`kCVPixelBufferPoolFlushExcessBuffers`) in the composite output, subtitle and upload pools and forgets dirty-tracking entries idle for more than 2 s (4.14.5); the subtitle performance summary is emitted when due; the samples and the held image are released.

### 4.10 Readiness wait, drops and high speed

**Before enqueueing:**

- If the host layer's renderer needs recovery (`status` failed, or `requiresFlushToResumeDecoding`), run a throttled recovery with the reason "layer recovery request".
- If the renderer is ready, the not-ready run is cleared and the frame proceeds.
- Otherwise the frame may wait until 4 ms before its target host time.
  If that moment is now or already past, the frame is dropped (verbose line with the remaining milliseconds).
  Otherwise the VO polls every 1 ms (the order of the checks in each round, and where the sleep falls, are in 12.2) until the renderer is ready (proceed, and record the wait for the pacing summary), the moment arrives (drop), or the renderer needs recovery (run a throttled recovery with the reason "not-ready wait"; if the renderer still needs recovery afterwards, whether the recovery ran or the throttle suppressed it, drop; otherwise keep polling).
  A redraw's target is now, so a redraw with the renderer not ready is dropped at once.

**A drop** adds exactly 1 to mpv's VO drop count (`vo_increment_drop_count`), counts in the pacing summary and in the not-ready run, and enqueues nothing (neither subtitle nor video sample).

**Not-ready run.**
A drop more than 500 ms after the previous drop restarts the run at 0 before adding 1. On every drop at which the run is 3 or more, and either nothing has been enqueued yet or the last video enqueue was at least 500 ms ago, a throttled recovery with the reason "repeated not-ready drops" is attempted.
The run goes back to 0 in four ways: a recovery that actually runs (one suppressed by the throttle does not); a ready renderer; a drop more than 500 ms after the previous drop, which then counts as 1; and `VOCTRL_RESET` (4.13).

**Speed changes and high speed.**
Host mode needs nothing special.
In media mode, when a new speed is adopted follows from the table in 4.8.3 and the 1% rule of 4.8.2:

- a change of more than 4% is adopted on the third frame at the new frame duration when that duration is under 500 ms: the first of those frames is a discontinuity, and the next two fill the fast window.
  At 500 ms or more it is adopted on the second frame (12.2);
- a change of more than 1% and at most 4% is adopted when an averaging window of 500 ms of frame duration completes.
  For example, with frames under 500 ms, that takes about 520 to 580 ms of frame time when the change in frame duration restarts the window, and about 710 ms at 59.94 fps for changes of 1.1% to 1.5%, whose duration step stays inside the 250 µs gate, so the window does not restart.
  A frame of 500 ms or more completes the window on its own, so such a change is adopted on the second frame (12.2);
- a change of less than 1% is never adopted: the nominal rate stays, and the servo slews to absorb it.
  At exactly 1%, rounding in the estimate decides.

Until a change is adopted, the old rate stays applied, so after a slow-down to less than about half the old speed each widely spaced frame can be more than 50 ms out and re-anchor at the old rate; such a change can take three anchors in all.

Ratios and estimates are accepted from 0.05 to 8.0 inclusive, so a speed at either end is tracked only as far as its ratios round inside that range: at exactly 0.05×, the ratios that round below 0.05 are rejected.
Above 8× the nominal rate stays, and the servo re-anchors whenever the error exceeds 50 ms.

### 4.11 Display layer recovery

- **Throttle.**
  Unless forced, at most once per 500 ms, measured from the previous recovery.
  `VOCTRL_RESET` lifts the throttle.
- **On main, synchronously:** read the host renderer's status, `requiresFlushToResumeDecoding` and readiness and the timebase's time and rate; flush the host layer's renderer **without** removing its displayed image; flush the subtitle layer's renderer the same way.
- **Log** a warning with the reason, the status, both flags, the media time, the timebase time and the rate (wording free).
- **Afterwards:** the not-ready run, the last drop time and the last enqueue time are reset; the anchor becomes invalid (media mode re-anchors on the next frame); the timebase's paused mark follows playback; subtitle change tracking and the pending subtitle mark are reset, so a showing subtitle is rendered and enqueued again on the next frame.
  Nothing else of the subtitle cache is cleared.
- **Triggers:** forced, for a pending resync after the app becomes active (4.12); throttled, for renderer failure or `requiresFlushToResumeDecoding` seen before or during the readiness wait; throttled, for a run of not-ready drops (4.10).

### 4.12 App-active resync

- **Registration**, at creation, on main and synchronously: two block observers on the default notification centre, object nil, delivered on the main operation queue.
  `UIApplicationWillResignActiveNotification` marks presentation as suspended; `UIApplicationDidBecomeActiveNotification`, if suspended, clears the mark, sets a pending-resync flag atomically and calls `vo_wakeup`.
- **Consumption.**
  Whichever comes first, the next `VOCTRL_CHECK_EVENTS` or the next `flip_page`, consumes the flag and runs a forced recovery with the reason "presentation resume".
- Becoming inactive pauses the layer's presentation without raising `requiresFlushToResumeDecoding`.
- **Removal.**
  Both observers are removed at teardown, on main and synchronously, before any VO state is freed.
- This applies to every VO, including one created for an audio-only title's cover art (4.16.1), whenever the app resigns and regains active state without the VO being destroyed (Control Centre, banners, alerts, app-switcher peeks).
  The bridge's own activation handling (2.5) is in addition.

### 4.13 Seek, reset and redraw

**`VOCTRL_RESET`** (upstream's `vo_seek_reset`, at each seek and at track changes and stops):

- Subtitle state is cleared: the cache (4.14.4) is cleared, the bounding box emptied.
  No flush is queued on main (mpv `0027`): one that ran after the next cue was enqueued would remove it.
- The not-ready run, the last drop time, the last recovery time (lifting the throttle) and the last enqueue time are cleared.
- Media timing is reset: next and last media times cleared, the anchor invalid, the servo (integral, evaluation time, last rate write) and the estimator reset; the nominal rate kept (1.0 if not positive); the applied rate set to the nominal rate; playback's paused state kept and the timebase's paused mark set to match.
- The host layer's renderer is flushed **without** removing its displayed image and the subtitle layer's renderer **with** removal, both on the VO thread.
- The timebase is reseeded: host mode, time = now (`mp_time_ns()`) and rate 1.0; media mode, time 0 and rate 0.

All the state changes above happen before the two flushes and the reseed.
Outcomes: the old picture stays until a frame from after the seek is shown, so a seek never goes black; subtitles vanish at the reset; in media mode the first new frame anchors, at rate 0 when paused, so a paused seek and the bridge's paused redraw (`seek 0 relative+exact`) show and hold the new frame.

**`VOCTRL_REDRAW`:** change tracking is reset so subtitles are rendered again.
Upstream then calls `draw_frame` and `flip_page` with a redraw frame, which enqueues the current image again: in host mode at the current host time; in media mode at the image's media time (paused: an anchor at rate 0).

### 4.14 Subtitles

Vivid sets `osd-level=0`, so in practice the OSD carries subtitles only: the primary subtitle and, when the viewer selects one, the secondary subtitle.

#### 4.14.1 Modes

| Mode | Condition | Where subtitles go |
| --- | --- | --- |
| Separate layer | `avfoundation-pip-composite-osd=no` | Timed BGRA samples on the subtitle layer, laid out in display space (host layer pixels). Every platform, default. |
| Frame-space composite | `avfoundation-pip-composite-osd=yes` | Burned into the video samples, laid out on the frame's own pixel grid. iOS while Picture in Picture is starting or active. |

While compositing, the subtitle layer stays in the tree; it is flushed with removal when the mode switches, so it shows nothing.

#### 4.14.2 The subtitle layer

**Creation**, at VO creation, on main and synchronously.
A plain `AVSampleBufferDisplayLayer` with `backgroundColor` nil, `opaque` NO, `videoGravity` `AVLayerVideoGravityResize`, `anchorPoint` (0.5, 0.5), `controlTimebase` = the VO's timebase, `contentsScale` = the host layer's if positive (otherwise the main screen's `scale`) and `frame` = the host layer's `frame`.
If the host layer has a superlayer, the subtitle layer is added to it with `addSublayer:` (so above the existing siblings) and then given the host layer's `zPosition` + 1. Otherwise it is added inside the host layer, its `frame` set to the host layer's `bounds`, and a warning logged.
No `CATransaction` wraps creation; all properties are set before insertion except `zPosition` (sibling case) and `frame` (nested case).

**Sync** runs at reconfiguration, at an option change (4.14.9), at `VOCTRL_SET_PANSCAN` and at a real host resize while subtitles are on the separate layer:

1. On the VO thread: re-read the host geometry synchronously on main (2.5) and mark the canvas geometry invalid.
2. Only if subtitles are on the separate layer: queue an **asynchronous** block on main that, inside one `CATransaction` with actions disabled, sets the subtitle layer's `frame` (to the host layer's `bounds` if nested, otherwise to the host layer's `frame`, and then its `zPosition` to the host's + 1), copies `contentsScale` (the main screen's `scale` if the host's is not positive) and sets `videoGravity` to resize.

**Teardown.**
Flushed with removal, `controlTimebase` cleared, removed from its superlayer on main synchronously, and released (4.16.5).

#### 4.14.3 Subtitle canvas and geometry

The canvas is the pixel grid subtitles are drawn into.

- **Caching.**
  The canvas geometry is invalid at creation and after every subtitle-layer sync, and otherwise cached.
  The first `flip_page` that holds an image after it became invalid recomputes it, and before doing so re-reads the host geometry with a synchronous hop to main (updating `dwidth`, `dheight` and `monitor_par`).
  This happens in both modes, before any of the rendering skip checks below, and whether or not a subtitle track is selected.
- **Separate layer.**
  Upstream `vo_get_src_dst_rects` with the host layer's pixel size as `dwidth` × `dheight` and `monitor_par` 1.0.
  The canvas is that OSD resolution: the layer's pixels, mpv's letterbox bars as margins, and mpv's `display_par`. mpv's letterbox always assumes an aspect fit inside the layer (plus `panscan`, alignment, margins and crop), whatever `videoGravity` the host chose, so with `fill` or `stretch` subtitles are still placed against the aspect-fit rectangle.
- **Frame space.**
  The canvas is the held image's pixel grid (or `vo->params` `w` and `h` if there is no image).
  Source and destination rectangles are both the whole frame, all margins 0, and `display_par` is `p_h ÷ p_w` from `vo->params` (1.0 if either is missing), as upstream's `osd_res_from_image_params` computes it.
  A frame size that is not positive gives an empty geometry.
  With no margins, `sub-pos` is measured against the frame.
- **Canvas change.**
  When the OSD resolution differs from the one used for the previous render (upstream `osd_res_equals`), change tracking is reset so subtitles render again.

#### 4.14.4 Rendering on each frame

For every held image, redraws included, on the VO thread inside `flip_page` (4.9).
Skipped with no state change if mpv has no OSD state, if subtitles are on the separate layer but no subtitle layer exists, or if the canvas geometry is empty.

1. Ask upstream for the frame's subtitle bitmaps with `osd_render`, passing the OSD state, the canvas resolution, the image's media time in seconds (as mpv gave it, which may be `MP_NOPTS_VALUE`), draw flags 0, and the accepted formats `SUBBITMAP_LIBASS` and `SUBBITMAP_BGRA` only.
   It returns every OSD object that has content, in mpv's object order (primary subtitle, secondary subtitle, then OSD and external objects).
   Keep that list until drawing and the bounding box (4.14.5) are finished, then free it.
   `osd_draw` must not be used: the skip check in step 4 needs every object's `render_index` and `change_id` before anything is drawn, but `osd_draw` frees its list as soon as its callbacks return, so objects kept from its callbacks would be used after they are freed, and drawing inside each callback cannot skip the whole set.
2. **All objects are drawn, into one canvas, in that order**, later objects painted over earlier ones (deliberate difference 3, 7.3).
   When exactly one object has content, the result must be identical to drawing that object alone.
3. **Nothing to draw.**
   If the call produced no object and a subtitle is cached: drop the cached image and buffer, mark no subtitle present, reset change tracking and, on the separate layer, mark a transparent subtitle sample as pending.
4. **Skip check.**
   Rendering is skipped when the objects are the same as last rendered, position by position, by `render_index`, each with the same `change_id` (each object's own `sub_bitmaps` value; 0 never counts as a match), a subtitle is present, and every cached item the mode needs exists.
5. **Render.**
   Compositing needs a CoreGraphics image and a BGRA buffer; the separate layer needs only the BGRA buffer.
   Each item is replaced only if it was rendered.
   The render counts as successful if either item was made; if neither was, nothing changes.
   After a successful render: record the objects and their `change_id` values, mark a subtitle present and, on the separate layer, mark a subtitle sample as pending.
   The bounding box (4.14.5), and the buffer's dirty record, are updated only when the buffer was rendered.
6. A render taking more than 8 ms is logged at verbose, at most once per second and only when verbose logging is enabled.

**Clearing the subtitle cache**, wherever this document says so: release the cached image and buffer, mark no subtitle present, forget the recorded objects and `change_id` values, clear the pending-sample mark and empty the bounding box.
Clearing flushes no layer.
`VOCTRL_VO_OPTS_CHANGED` and `VOCTRL_SET_PANSCAN` clear and sync but add no flush of their own (only 4.14.9 step 3 flushes, when the composite flag has just changed), so the separate layer keeps showing its last sample; if that cue has ended by the next frame, the next render finds nothing to draw and nothing cached, and the old cue remains visible until the following cue change, reset or flush.
Keep this.

#### 4.14.5 Rasterising

**The BGRA buffer.**
From the subtitle pool: `kCVPixelFormatType_32BGRA` at the canvas size, with the pool attributes of 4.3.
The pool is recreated when the canvas size changes, and all dirty-tracking entries are dropped then.
Before drawing, the buffer is cleared using dirty tracking (below).

**Path per object.**
An object is drawn on the direct path when its format is `SUBBITMAP_LIBASS` or `SUBBITMAP_BGRA` and every part that is not skipped (below; 12.3) is drawn at its own size (`dw` and `dh` equal `w` and `h`, a `dw` or `dh` of 0 or below counting as `w` or `h`); otherwise on the CoreGraphics path.
Both paths write into the same buffer, object after object.
Parts with no bitmap, or a width or height of 0 or below, are skipped on both paths.

**Direct libass blend**, for each part at its (`x`, `y`) position, clipped to the buffer:

- The part colour is 0xRRGGBBTT, where TT is transparency.
  Let *a* = 255 − TT.
  If *a* is 0, skip the part.
- For each covered pixel with mask value *m*: skip it if *m* is 0; let *A* = *a* · *m* and *I* = 65025 − *A*; each of B, G and R becomes (*m* · *c* · *a* + *d* · *I* + 32512) div 65025, where *c* is the part's channel value and *d* the existing one; alpha becomes (*A* · 255 + *d*ₐ · *I* + 32512) div 65025.
  "div" is integer division rounding towards zero.
- The result is premultiplied BGRA.

**Direct BGRA blend.**
Parts are premultiplied BGRA.
For each covered pixel: skip it if the source alpha is 0; copy the source pixel if its alpha is 255 or the destination pixel is all zero; otherwise each of the four channels becomes min(255, *s* + (*d* · (255 − *sₐ*) + 127) div 255).

**CoreGraphics path.**

- A bitmap context over the buffer's memory: device RGB, `kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little`, the buffer's stride.
  Nothing else is set on the context: interpolation quality, antialiasing and blend mode keep their defaults.
- Each part is drawn in the rectangle with origin (`x`, canvas height − `y` − `dh`) and size `dw` × `dh` (y flipped), using the part's own `dw` and `dh` as they are, with no defaulting (12.3).
- BGRA parts are drawn as images made with `CGImageCreate` (8 bits per component, 32 per pixel, the part's stride, device RGB, premultiplied first, 32-bit little-endian, a null decode array, `shouldInterpolate` false, default rendering intent).
- libass parts are drawn as masks made with `CGImageMaskCreate` (8 bits, the part's stride, an inverted decode so that 255 paints, `shouldInterpolate` false).
  The rectangle is clipped to the mask and filled with the colour R ÷ 255, G ÷ 255, B ÷ 255, alpha 1 − TT ÷ 255, inside a saved and restored graphics state.

**Bounding box.**
The union, over every object drawn, of every drawn part's destination rectangle from (`x`, `y`) to (`x` + `dw`, `y` + `dh`) with the same defaulting rule, each of its four edges clamped to the canvas separately before the union is taken (12.3).
If no part qualifies, the box is empty (x0 = canvas width, y0 = canvas height, x1 = y1 = 0).
Any box with x1 ≤ x0 or y1 ≤ y0 is empty and behaves the same, whichever form an empty box is given (all zeros after a clear, or the form above).

**Dirty tracking:**

- up to 4 IOSurfaces are tracked, each by its `IOSurfaceRef` with a retain held; a fifth replaces the least recently used;
- a surface seen for the first time is cleared entirely; a known surface only within the rectangle last drawn into it, clamped to the canvas; a buffer with no IOSurface entirely;
- after clearing, the recorded rectangle is empty; after drawing, it is the bounding box;
- at the 60-flip maintenance, entries unused for more than 2 s are dropped; all entries are dropped when the pool is recreated, and at teardown.

**CoreGraphics image (compositing only).**
An RGBA bitmap at the canvas size (device RGB, `kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big`, stride width × 4), cleared, drawn with the CoreGraphics path for every object in order, then snapshotted into a `CGImage`.

**Brightness.**
When `avfoundation-sub-brightness` (*p*) is below 100, the finished canvas is dimmed once, after every object is blended and before the buffer is unlocked, inside the bounding box only.
Each premultiplied B, G and R becomes (*c* · *p* + 50) div 100, and alpha keeps its value, so no more of the picture shows through than before and colour never exceeds alpha.
The CoreGraphics image is dimmed the same way, inside the same box, before it is snapshotted.
Only a freshly rendered canvas is ever dimmed, never the cached one, so dimming cannot build up.
At 100 this pass does not run, and the pixels are exactly those described above.

Faster versions of the two direct blends, the dimming and the upload copies are allowed if bit-identical.

#### 4.14.6 Timed subtitle samples (separate layer)

- Built only when a subtitle change is pending: from the cached BGRA buffer if a subtitle is present, otherwise from a freshly cleared pool buffer, so that the change clears the screen.
- The presentation time is the flip's video presentation time.
  The subtitle layer shares the host layer's timebase, so a subtitle change shows on the same frame as its video.
- Enqueued immediately before the video sample, and only if the subtitle renderer is ready.
  The pending mark clears only when the sample is enqueued.
- The subtitle layer is flushed with removal at every reset (on the VO thread only), at every reconfiguration (asynchronously on main), at every composite-mode change, at every real host resize while subtitles are on the separate layer, and at teardown.

#### 4.14.7 Compositing into video samples (Picture in Picture)

**When.**
Compositing is on and a subtitle is present.

**Biplanar YUV sources** (`420v`, `420f`, `x420`, `xf20`: 8-bit and 10-bit, video and full range) use the integer YUV blend below; 7.3 decides which buffer it writes into.
If the blend produces nothing, the Core Image fallback is used.
"Produces nothing" covers: no cached buffer, an empty bounding box, a zero size, a blend rectangle that misses the frame, and a lock or pool failure.

**Blend rectangle.**

- The subtitle bounding box, in canvas coordinates, is intersected with the destination rectangle and with the canvas.
- It is mapped into frame pixels through the source and destination rectangles: start = src origin + floor((box start − dst origin) · src size ÷ dst size) − 1; end = src origin + ceil((box end − dst origin) · src size ÷ dst size) + 1, one pixel of slack on each side.
  In frame space both rectangles are the whole frame.
- The result is clamped to the source rectangle, itself clamped to the frame.
  If any rectangle involved is empty, or the result is, the blend produces nothing.

**Per-pixel YUV blend.**
For each frame pixel (*x*, *y*) in the blend rectangle:

- Nearest subtitle sample, with 64-bit integer division: *sx* = clamp(dst.x0 + ((*x* − src.x0) · dst width) div src width, 0, canvas width − 1); *sy* = clamp(dst.y0 + ((*y* − src.y0) · dst height) div src height, 0, canvas height − 1).
- Its premultiplied B, G, R and alpha, each divided by 255.
  Skip the pixel if alpha (*α*) is 0 or below.
- Coefficients from the frame buffer's `kCVImageBufferYCbCrMatrixKey`: BT.2020 gives *Kr* 0.2627, *Kb* 0.0593; BT.601 gives *Kr* 0.299, *Kb* 0.114; anything else or missing gives *Kr* 0.2126, *Kb* 0.0722. *Kg* = 1 − *Kr* − *Kb*.
- Luma: *Y′* = *Kr*·R + *Kg*·G + *Kb*·B, from the premultiplied values with no transfer-function conversion.
  New luma = old · (1 − *α*) + *Yoff* · *α* + *Yrange* · *Y′*.
- Chroma, only where both *x* and *y* are even, from that pixel's sample: *Cb′* = (B − *Y′*) ÷ (2(1 − *Kb*)), *Cr′* = (R − *Y′*) ÷ (2(1 − *Kr*)).
  New Cb = old · (1 − *α*) + *Ccentre* · *α* + *Crange* · *Cb′*, likewise Cr.
  The sample written is at row *y* ÷ 2, positions (*x* ÷ 2)·2 and (*x* ÷ 2)·2 + 1 of the interleaved plane.
- Rounding: every written value is rounded by adding 0.5 and truncating towards zero, then clamped to 0 to 255 (8-bit) or 0 to 1023 (10-bit).
  10-bit samples are read as the 16-bit value shifted right by 6 and written back shifted left by 6.
- Range comes from the pixel format code (full-range codes are full range), not from attachments.

**Evaluation order.**
The equations above must be evaluated in this exact order for the result to be bit for bit today's. All of it is IEEE 754 double precision with round-to-nearest-even.
Below, fma(*a*, *b*, *c*) means *a*·*b* + *c* computed with one rounding (a fused multiply-add), and every other operation rounds on its own.
Write the fused steps as explicit fused multiply-adds; do not rely on the compiler contracting expressions, because that depends on build flags.

1. B, G, R and *α* are each the byte divided by 255, and 1 − *α* is rounded once.
2. *Kr* and *Kb* are the doubles nearest the decimal values above, and *Kg* is (1 − *Kr*) − *Kb*, two rounded subtractions.
3. *Y′* = fma(*Kb*, B, fma(*Kr*, R, *Kg*·G)), where *Kg*·G is rounded on its own first.
4. New luma, before rounding = fma(*Yrange*, *Y′*, fma(old, 1 − *α*, *Yoff*·*α*)), where *Yoff*·*α* is rounded on its own first and old is the stored sample (after the 10-bit shift) as a double.
5. *Cb′* = (B − *Y′*) ÷ (2 × (1 − *Kb*)) and *Cr′* = (R − *Y′*) ÷ (2 × (1 − *Kr*)), each operation rounded.
6. New Cb, before rounding = fma(*Crange*, *Cb′*, fma(old, 1 − *α*, *Ccentre*·*α*)), where *Ccentre*·*α* is rounded on its own first; Cr likewise with *Cr′*.
7. The 0.5 of the rounding rule is a separate addition, never fused, before truncation and clamping.

Evaluating every operation separately instead gives a result one code value different in a small fraction of samples (up to about 2 in 100,000 for some formats and matrices).
The bit-exact tests (9.4) use the order above.

| Format | *Yoff* | *Yrange* | *Ccentre* | *Crange* |
| --- | --- | --- | --- | --- |
| 8-bit video range | 16 | 219 | 128 | 224 |
| 8-bit full range | 0 | 255 | 128 | 255 |
| 10-bit video range | 64 | 876 | 512 | 896 |
| 10-bit full range | 0 | 1023 | 512 | 1023 |

**Core Image fallback** (non-biplanar sources such as 4:2:2 or 4:4:4 hardware buffers, or when the YUV blend produced nothing):

- Needs the cached CoreGraphics image, a Core Image context and a video buffer that Core Image can wrap as an image; when it cannot, there is no composite and the frame goes out without the subtitle (12.3).
- Output size: the canvas size (in frame space, the frame size).
  Output format: `kCVPixelFormatType_64RGBAHalf` for `x420` and `xf20` sources only, otherwise `kCVPixelFormatType_32BGRA` (12.3), from the composite output pool, which is recreated on any size or format change.
- Steps: copy the metadata (below); wrap the video buffer as a `CIImage` with its own colour space (`CVImageBufferGetColorSpace`), or sRGB if it has none; crop it to the source rectangle (y flipped: origin at frame height − src.y1), move it to the origin, scale it to the destination size, move it to (dst.x0, output height − dst.y1); composite it over opaque black cropped to the output; scale the subtitle image to the output size if it differs and composite it over; render into the output buffer with bounds equal to the output and the video buffer's colour space (or none).
  All inside an autorelease pool.

**Metadata copy** (YUV copies and the Core Image output):

1. Propagate the source's attachments to the destination (`CVBufferPropagateAttachments`).
2. For each of these keys, copy it with its mode, or remove it from the destination if the source lacks it: `kCVImageBufferCGColorSpaceKey`, `kCVImageBufferICCProfileKey`, `kCVImageBufferGammaLevelKey`, `kCVImageBufferColorPrimariesKey`, `kCVImageBufferTransferFunctionKey`, `kCVImageBufferYCbCrMatrixKey`, `kCVImageBufferMasteringDisplayColorVolumeKey`, `kCVImageBufferContentLightLevelInfoKey`, `kCVImageBufferChromaLocationTopFieldKey`, `kCVImageBufferChromaLocationBottomFieldKey`, `kCVImageBufferChromaSubsamplingKey`, `kCVImageBufferCleanApertureKey`, `kCVImageBufferPreferredCleanApertureKey`, `kCVImageBufferPixelAspectRatioKey`.
3. For a non-biplanar destination, remove the matrix, and derive a colour space from the attachments if none is present.

7.3 adds a stronger rule for YUV composites of hardware frames.

**Frame-space size guard.**
If a composite's width or height differs from the original frame's, the composite is discarded and the frame shown without the subtitle, with a warning once per VO lifetime.

**Core Image context.**
Created on demand on `MTLCreateSystemDefaultDevice()`, with `kCIContextHighQualityDownsample` NO and `kCIContextUseSoftwareRenderer` NO. If the device or context cannot be made, an error is logged and the frame goes out without the subtitle; a failed context drops the device too (12.3), and creation of both is tried again, and the error logged again, each time the fallback is reached.
Released when an option refresh finds `avfoundation-pip-composite-osd` off, and at teardown.

#### 4.14.8 Frame-space requirements

- In Picture in Picture the window shows the enqueued samples, not the layer tree, so subtitles must be inside the samples.
- The sample size must be the same whether or not a cue is showing.
  Frame space guarantees this: the canvas is the frame, so the YUV blend always fits it, and even the Core Image output is frame-sized.
- While frame space is on, host resizes do not resync the subtitle layer (4.15.2).

#### 4.14.9 Option changes at run time

**On every `VOCTRL_CHECK_EVENTS`**, after the resync and resize checks (4.16.4):

1. Refresh the option cache; stop if nothing changed.
2. If the queue lead changed, call `vo_set_queue_params(new lead in ns, 1)`.
   If `avfoundation-sub-brightness` changed: record the new value, reset change tracking so the next frame renders its subtitles again from scratch, and set `vo->want_redraw` if a subtitle is present.
   The cached canvas is not written and no layer is flushed.
3. If `avfoundation-pip-composite-osd` changed: log the new value at verbose; clear the subtitle cache; if it is now off, release the Core Image context; flush the subtitle layer's renderer with removal (VO thread); sync the subtitle layer (4.14.2).
   Nothing else: no video buffer is written, so a decoder buffer that carries a composited cue keeps it (13.1).

**On `VOCTRL_VO_OPTS_CHANGED`:** the same refresh (steps 1 to 3, so a composite flag that changed at that moment still gets step 3, flush included), then clear the subtitle cache and sync the subtitle layer, whatever changed.
It adds no flush of its own.

**On `VOCTRL_SET_PANSCAN`:** clear the subtitle cache and sync the subtitle layer.
No flush.

**A brightness change while paused.**
`vo->want_redraw` makes upstream's VO thread wake the player, which calls `vo_redraw` from `handle_osd_redraw`; the VO thread then sends `VOCTRL_REDRAW` and draws the current frame again (4.13).
Nothing is flushed, so the cue never disappears.
In host presentation the new sample has a new time and shows.
In media presentation it has the time of the sample already on the layer, and an iOS 27.2 simulator ignored such repeats: often only the first change in a pause showed, and the old level could stay until the next cue, a seek or a new output.
Other subtitle style changes made while paused behave the same way, and did before this option.
Vivid's iPhone and iPad player has no brightness control, and Apple TV uses host presentation.
The request is made once per changed value, so it cannot loop, and not at all when no subtitle is present: before the first cue, or once a cue has ended.
During normal playback upstream leaves the request pending and the next video frame carries the new brightness; the pending request then causes one ordinary redraw at the next pause.
The value belongs to the option, not to the output, so a new VO reads it at creation and its first cue already has it.

**No redraw is requested** by any other option change.
Turning compositing on while paused shows no subtitle until the next frame or redraw; turning it off while paused leaves the last composited sample, with its burned-in cue, visible until the following frame or redraw (hazard V15).

**Buffers that may be on screen (13.1).**
Switching compositing off touches no buffer: a decoder buffer composited in place (12.3) is not written at the switch.
Its original rows, kept from the composite, are written back only immediately before that same buffer is presented again, so that sample carries no cue.
If a different buffer is presented first, or the VO is torn down, the kept rows are released and the composited buffer is not written.
A same-buffer redraw while compositing is on builds the new composite away from the buffer and then writes into it only the rows whose bytes change, so the displayed picture never passes through a state without its cue.

The bridge also re-lays out the host on every Picture in Picture flag change, which leads to a redraw only if `bounds` or `contentsScale` really changed and subtitles are on the separate layer.

### 4.15 Geometry

#### 4.15.1 Who places the picture

- The VO enqueues frames at their decoded size and never scales the picture.
- Placement, scaling, letterboxing and fill come from the host layer's `videoGravity`, which Vivid sets to `.resizeAspect`, `.resizeAspectFill` or `.resize`.
- The subtitle layer always uses resize gravity over the same frame as the host layer, so its canvas maps pixel for pixel onto the host layer.

#### 4.15.2 Following host layer size changes

- **Observation.**
  At creation, an observer object is registered on main, synchronously, for key-value observation of `bounds` and `contentsScale` on the host layer, with old and new values.
  Notifications arrive on the thread that made the change (main in Vivid).
  One whose old and new values are both present and equal is ignored; any other sets a pending-resize flag atomically and calls `vo_wakeup`.
- **Consumption,** at the next `VOCTRL_CHECK_EVENTS`, on the VO thread.
  With subtitles on the separate layer: log at verbose; clear the subtitle cache; flush the subtitle layer's renderer with removal; sync the subtitle layer; set `vo->want_redraw`, so that upstream draws the current frame again even when paused.
  While compositing: nothing more, because composited subtitles travel inside the samples.
- **Equal values must be filtered** (every resync blanks the subtitle on screen).
- **Removal** at teardown, on main and synchronously, before the observer object or any VO state is released.

#### 4.15.3 Upstream geometry options and host transforms

- `panscan`, `video-aspect-override`, `video-unscaled`, `video-align-*`, `video-margin-ratio-*`, `video-crop`, `video-zoom`, `video-pan-x`, `video-pan-y`, `video-scale-x` and `video-scale-y` never change the picture: every frame reaches the layer untouched (7.2).
  They do change the rectangles upstream `vo_get_src_dst_rects` returns, and so where separate-layer subtitles are placed: for example a non-default zoom would move subtitles away from the picture.
  A change triggers `VOCTRL_SET_PANSCAN` and `VOCTRL_VO_OPTS_CHANGED` upstream (4.14.9).
- A `transform` on the host layer does not change its `bounds`, so the VO does not notice it.
  The subtitle layer is a sibling and does not inherit it, but the next subtitle-layer sync copies the host layer's transformed `frame`, after which subtitles are scaled with the video, and they stay scaled after the transform is removed until a later sync.
- Neither case is reachable today: Vivid never sets those options and has no viewer zoom.

#### 4.15.4 Rotation and capabilities

The VO declares no rotation capability, so rotated sources get upstream's handling for outputs that cannot rotate.
Keep `caps` 0.

### 4.16 Lifecycle and threading

#### 4.16.1 When mpv creates and destroys the VO (upstream behaviour)

| Moment | Upstream path | In Vivid |
| --- | --- | --- |
| Created | The core first builds a video chain for a selected video track (`reinit_video_chain_src` in `player/video.c` calls `init_best_video_out`, which calls `vo_create`). | At file start for a file with video, before the first decoded frame. Also for an audio-only load whenever `vid=auto` selects embedded cover art: mpv's default `audio-display` is `embedded-first`, and the bridges write `vid=auto` on every return to the foreground and every iOS activation, with no audio-only check. |
| Kept | Across files in the same context while the next file has video. | One mpv context per load, so one VO per load plus rebuilds. |
| Destroyed by deselecting video | Track switch to none: `uninit_video_chain`, then `handle_force_window(mpctx, true)`, which with `force-window` off calls `uninit_video_out` and so `vo_destroy`. | The bridge's background `vid=no` (iOS without Picture in Picture, and tvOS): picture removed (the host layer shows its black background), subtitle layer removed, `controlTimebase` cleared, observers removed. |
| Created again | Selecting video again (`vid=auto`) runs `reinit_video_chain_src` with no VO. | Everything in 4.16.2 runs again, including the superlayer check and the main-thread hops. |
| Destroyed with mpv | `mp_destroy` calls `uninit_video_out`. | The bridge's queued `mpv_terminate_destroy`. |
| Rebuilt on option change | `vo` and `wid` are `UPDATE_VO`. | Never after init. |

`uninit_video_out` tears down the video chain, decoder included, before `vo_destroy`.

**Cover art.**
A VO made for an embedded still image behaves as for any software frame: upstream decodes it in software and converts it to an accepted format, the VO uploads it (4.3), mpv delivers one frame with no regular cadence, and presentation then rests on that frame.

#### 4.16.2 Creation (`preinit`)

Orderings that must hold:

- `wid` is checked first: with −1, log an error and fail.
  Below iOS 17 or tvOS 17, log an error and fail (7.2).
  Neither failure leaves anything behind.
- The timebase is created before anything is put on the host layer; if it cannot be, log an error, drop the host layer reference and fail.
- The presentation mode is latched, media timing reset (as in 4.13, with nominal rate 1.0) and the timebase seeded (host mode: time = now, rate 1.0; media mode: time 0, rate 0) before the timebase becomes the host layer's `controlTimebase`, which happens before any frame can be enqueued.
- The host geometry is read before the subtitle layer is created.

Creation must also, in any order consistent with the above:

- allocate the option cache for the `avfoundation` group with `vo_wakeup` as its wakeup callback;
- take a strong reference to the host layer and log, at verbose, the layer address and the composite flag;
- call `vo_set_queue_params(queue lead in ns, 1)`;
- create the subtitle layer (4.14.2);
- create `vo->hwdec_devs` and add the VideoToolbox entry (2.1); if the device cannot be allocated or initialised, log an error and still add the entry, without a device;
- register the two app-state observers (4.12) and the key-value observers on the host layer (4.15.2).

The main-thread work (setting `controlTimebase`, reading geometry, creating the subtitle layer, registering each kind of observer) is done as separate synchronous hops; nothing guarantees a layout pass cannot happen between them.

#### 4.16.3 Reconfiguration (`reconfig`)

Log the new size at verbose; clear the subtitle cache and queue an asynchronous flush with removal of the subtitle layer on main; sync the subtitle layer (synchronous geometry read, asynchronous frame copy); succeed.
The host layer is not flushed and the timebase is untouched; frames in the new format are simply enqueued, and the cached format description follows them (4.6).

#### 4.16.4 Control requests (`control`)

| Request | Action | Result |
| --- | --- | --- |
| `VOCTRL_CHECK_EVENTS` (every VO thread loop iteration) | In order: a pending resync runs a forced recovery (4.11); a pending resize is handled (4.15.2); options are refreshed (4.14.9). | `VO_TRUE` |
| `VOCTRL_PAUSE`, `VOCTRL_RESUME` | Media mode: 4.8.2. Host mode: nothing. | `VO_TRUE` |
| `VOCTRL_REDRAW` | Reset subtitle change tracking (4.13). | `VO_TRUE` |
| `VOCTRL_RESET` | 4.13. | `VO_TRUE` |
| `VOCTRL_SET_PANSCAN` | Clear the subtitle cache, sync the subtitle layer, no flush. | `VO_TRUE` |
| `VOCTRL_UPDATE_WINDOW_TITLE` | Nothing. | `VO_TRUE` |
| `VOCTRL_VO_OPTS_CHANGED` | Refresh options (4.14.9), clear the subtitle cache, sync the subtitle layer; no flush beyond the refresh's own. | `VO_TRUE` |
| Anything else | Nothing. | `VO_NOTIMPL` |

#### 4.16.5 Teardown (`uninit`)

Orderings that must hold:

- Both kinds of observer are removed, on main and synchronously, before any state their callbacks touch is freed.
- The host layer's renderer is flushed **with** removal of its displayed image, and the subtitle layer's renderer likewise (VO thread), before `controlTimebase` is cleared on both layers (on main, synchronously); the timebase is released after that.
  The host layer then shows its own background (black in Vivid) until a new VO enqueues.
- The subtitle layer is removed from its superlayer on main, synchronously, before it is released.
- The VideoToolbox entry is removed from `vo->hwdec_devs` (`hwdec_devices_remove`) and its device reference released before the list itself is destroyed (`hwdec_devices_destroy`, 7.3).

Teardown must also, in any order consistent with the above: emit the subtitle performance summary (verbose, if any renders happened); release the held image; release the cached subtitle image and buffer; release the three pools (dropping every dirty-tracking entry and its surface retain); release the cached format description; release the Core Image context and the Metal device; drop the host layer reference (the host layer is never removed from its superlayer); free the option cache.
The final releases of both layers happen on main (12.3).

#### 4.16.6 Thread map

| Work | Where it runs |
| --- | --- |
| `preinit`, `reconfig`, `control`, `draw_frame`, `flip_page`, `uninit` | mpv's VO thread |
| Synchronous main hops | Creation: setting `controlTimebase`, the geometry read, subtitle layer creation, registering each kind of observer. Every geometry read: reconfiguration, option or `panscan` changes, a consumed resize, a composite-mode change, and the first `flip_page` with an image after creation and after any subtitle-layer sync (4.14.3). Every recovery: status reads and both non-removing flushes. Teardown: removing both kinds of observer, clearing `controlTimebase`, removing the subtitle layer. |
| Asynchronous main hops | The subtitle layer frame copy (4.14.2); the subtitle-layer flush with removal queued at reconfiguration; the final release of both layers at teardown (12.3). |
| Directly on the VO thread | Every enqueue to both layers; readiness polls; the reset and teardown flushes; the subtitle-layer flushes with removal for a consumed resize and a composite-mode change; every timebase time, rate and anchor change; all pixel work and Core Image renders. |
| Key-value observer callback | The thread that changed the layer (main in Vivid); only sets an atomic flag and calls `vo_wakeup`. |
| App-state notification blocks | The main operation queue; only set a flag (and, on becoming active, an atomic flag plus `vo_wakeup`). |

A synchronous hop runs inline if already on main, otherwise with `dispatch_sync` to the main queue.
The VO thread is never main, so in practice every synchronous hop blocks the VO thread until main has run it.

#### 4.16.7 Deadlock rule

- The core waits on the VO thread while the VO is created (until `preinit` finishes), during every reconfiguration and other synchronous VO calls, and at destruction (joining the VO thread, which runs `uninit`).
- The VO waits on main at the points in 4.16.6.
- So main must never wait on the core: no synchronous libmpv call that needs the core may run on main, nor `mpv_terminate_destroy` or `mpv_destroy`, and main must not wait on a queue that is doing either.
  The risk exists at file start, every reconfiguration, every `vid=auto`, every `vid=no`, option and geometry changes, recoveries, the first frame after any subtitle-layer sync, and final destruction.
  The bridge queues `mpv_terminate_destroy` on its own serial queue and makes blocking reads only there (bridge spec 5.3, 6.17).
- The hops must stay synchronous: `controlTimebase` must be set before the first enqueue, observers must be gone before state is freed, and geometry must be current when the canvas is computed.

#### 4.16.8 Ownership

| Object | Owner and lifetime |
| --- | --- |
| Host layer | App-owned, and kept alive by the app until mpv is destroyed (2.4); the VO holds a strong reference from creation to teardown. |
| Subtitle layer | VO-owned; created at creation, removed and released at teardown. |
| Timebase | VO-owned; both layers' `controlTimebase` until teardown clears it. |
| Pools, cached format description, cached subtitle image and buffer | VO-owned; released at teardown. |
| Dirty-tracking entries | Each holds a retain on its `IOSurfaceRef`; released on eviction, pruning, pool recreation and teardown. |
| Core Image context and Metal device | VO-owned; created on demand; released when compositing switches off and at teardown. |
| Observers | Registered at creation; removed synchronously on main at teardown. |
| VideoToolbox device and the device list | Created at creation; entry removed, reference released and list destroyed at teardown. |
| Held image | A new reference per `draw_frame`; released after `flip_page`, at the next `draw_frame` and at teardown. |

### 4.17 What the VO relies on from FFmpeg

- VideoToolbox buffers arrive untouched by mpv; the VO sets or removes the pixel aspect itself (4.5), whatever FFmpeg's attachment step did (5.7, 12.4).
- `DolbyVisionRPUData` exists only if FFmpeg opens `dvh1` sessions, forwards RPUs in-band and enables per-frame HDR metadata propagation (5.2 to 5.5).
  If any of the three regresses, the repair silently stops firing and profile 5 loses its PQ tag.
- Profile 7: mpv's frame parameters describe the source profile 7 RPU (no Dolby Vision mapping, because its `disable_residual_flag` is 0), while VideoToolbox renders the converted 8.1 RPU.
  The VO must not try to reconcile them.
- VideoToolbox destination buffers request Metal compatibility (5.10), as the VO's own pools do (4.3).
- The VO has no Vulkan or MoltenVK dependency.

### 4.18 VO log messages

Nothing in Vivid parses `vo/avfoundation` lines.
Wording is free; keep each message's level, because the requested level (`warn`, or `v` in trial builds) decides which ones reach the app.

| Level | Messages |
| --- | --- |
| Error | No layer given through `wid` (verbose instead while mpv is autoprobing video outputs, which Vivid never makes it do, 13.1); system below iOS 17 or tvOS 17; timebase creation failed; VideoToolbox device allocation or initialisation failed; a pool could not be created (naming it); no buffer from a pool (upload, subtitle, YUV composite, Core Image composite); an unsupported software format or a failed upload; format description or sample buffer creation failed (video or subtitle); the Metal device or Core Image context could not be created (each time it is tried); the kept rows of a composite could not be written back because the buffer could not be locked (13.1). |
| Warning | The host layer has no superlayer at creation; a timebase anchor or pause failed; every display layer recovery (reason, status, flags, media time, timebase time, rate); once per VO, a frame-space composite discarded for changing the sample size. |
| Verbose | The creation summary; the reconfiguration size; a pool created (name, size, format); a nominal rate change; a re-anchor (error in ms); deadline drops (already past, reached while waiting, unrecovered layer); a subtitle sample dropped because its layer was not ready; a host resize resync; a composite-mode change; the slow subtitle render line; the pacing summary; the subtitle performance summary. |

The two summaries should keep their cadence, so trial traces stay comparable:

- **Pacing summary,** when a 5 s window ends with a non-zero count of readiness waits, deadline drops, anchors or rate writes, or a non-zero largest phase error.
  Recoveries alone never trigger it, although the line may report them.
  The largest phase error is sampled only on frames that reach the slew decision of 4.8.2 (a valid anchor, neither playback nor the timebase marked paused, and no nominal-rate change on that frame); a frame whose error is above the 50 ms re-anchor limit after a valid anchor still counts.
  So the first frame after creation, a reset, a resume or a recovery, every paused frame and the frame that adopts a new nominal rate are not sampled (12.2 says when the first window opens; 13.1).
  The line gives how often and how long frames waited for readiness, deadline drops, anchors, rate writes and the resulting offset from nominal in ppm (applied ÷ nominal − 1, × 10⁶), and the largest phase error in ms.
- **Subtitle performance summary,** when at least 32 renders have accumulated, or at least 1 render and 300 frames, and at teardown: canvas size, render count with average and maximum render time and the split between clearing, blending, CoreGraphics and the bounding box, skipped and empty renders, enqueue time, video sample and wait time per frame, subtitle enqueue margin (average and minimum), and subtitle sample drops.
  Counters always accumulate; the text is built only when verbose logging is on.
  Exactly what the skipped and empty counters count is free.

## 5. Dolby Vision and FFmpeg VideoToolbox

Summary: for HEVC streams with a usable Dolby Vision configuration of profile 5, 7 or 8, FFmpeg opens a `dvh1` decode session (Apple's Dolby Vision HEVC decoder) instead of an HEVC one.
Profile 7 is presented to VideoToolbox as profile 8.1: a rewritten configuration record, RPUs converted per frame by libdovi, and no enhancement layer.
Per-frame RPUs are sent in-band.
The session asks VideoToolbox for per-frame HDR metadata.
Decoded buffers get pristine FFmpeg's attachments, as they do in today's shipped engine (5.7, 12.4).
When VideoToolbox refuses the Dolby Vision session and the stream has an HDR-compatible base (5.1), FFmpeg makes one more attempt with an ordinary HEVC session.
Every other path is pristine, apart from the explicit sample size in 5.5, which applies to all codecs.

All of this apart from 5.13, which patches libdovi, lives in `libavcodec/videotoolbox.c` (and, if needed, `libavcodec/vt_internal.h`) and is written to apply on top of Vivid's existing FFmpeg series (8.2), whose `0002` already makes the destination buffers Metal-compatible (5.10).
Nothing reads a new option, user default or environment variable: the behaviour below is unconditional.

### 5.1 Inputs and classification

**Inputs.**

| Input | Source | Rule |
| --- | --- | --- |
| Coded side data `AV_PKT_DATA_DOVI_CONF` on the `AVCodecContext` (`coded_side_data`), payload `AVDOVIDecoderConfigurationRecord` | mpv's Matroska demuxer (from the `dvcC`/`dvvC` block addition mapping) or libavformat (MP4 `dvcC`/`dvvC`/`dvwC`, Matroska through lavf, the MPEG-TS Dolby Vision descriptor), carried onto the codec context by `avcodec_parameters_to_context` | Treated as absent unless its size is at least `sizeof(AVDOVIDecoderConfigurationRecord)`. It may be looked up at session start or at each use; coded side data does not change after the decoder opens, so both give the same result. Per-packet `AV_PKT_DATA_DOVI_CONF` is never consulted for these decisions. |
| Record fields | `dv_version_major`, `dv_version_minor`, `dv_profile`, `dv_level`, `rpu_present_flag`, `el_present_flag`, `bl_present_flag`, `dv_bl_signal_compatibility_id` | `dv_md_compression` is ignored (5.2). |
| The HEVC decoder's NAL list for the current input packet | The raw escaped bytes of each NAL, header included | RPUs are the NALs of type 62, selected by type alone (5.5). |
| `AVCodecContext.codec_id` | | Only `AV_CODEC_ID_HEVC` is affected, apart from the sample-size rule (5.5). |

**Classification**, HEVC only.
A record is "usable" when it is present, large enough, and has both `rpu_present_flag` and `bl_present_flag` set.

| Class | Condition | Session codec type | Notes |
| --- | --- | --- | --- |
| Native, profile 5 | usable, `dv_profile` 5 | `dvh1` | No colour extensions, no fallback. |
| Native, profile 8 | usable, `dv_profile` 8 | `dvh1` | Every compatibility id qualifies. |
| Converted, profile 7 | usable, `dv_profile` 7 | `dvh1` | Presented as 8.1 (5.2, 5.5, 5.6). Always converted; there is no other profile 7 mode. |
| Plain HEVC | anything else: no record, record too small, RPU or BL flag clear (any profile, 7 included), or profile 4, 9, 10 or any other | `kCMVideoCodecType_HEVC` | Pristine behaviour throughout. |

`dvh1` is CoreMedia's `kCMVideoCodecType_DolbyVisionHEVC`; the literal four-character code may be used to avoid SDK availability guards.

Two derived predicates:

- **HDR-compatible base:** profile 8 (any compatibility id), or profile 7 with RPU and BL flags set.
  Profile 5 never qualifies, because its base layer is not a picture a plain HDR decode can show.
- **HLG base:** profile 8 with compatibility id 4. The rest of the HDR-compatible set is treated as PQ, including profile 8 with compatibility id 2 (an SDR base) or 0 (hazard D3).

A verbose line says which path was chosen, for Dolby Vision sessions only, once per session start (the first start and every restart), before the first creation attempt; a plain HEVC retry gets only its warning (5.3).
Plain HEVC logs nothing here.

### 5.2 Session description for Dolby Vision sessions

The format description extensions and the decoder specification are the same dictionary, as in pristine FFmpeg.

1. **Hardware.**
   `kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder` true, as pristine does for HEVC; never the Require key.
2. **Atoms.**
   Inside `kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms`: pristine FFmpeg's `hvcC` (its existing builder, unchanged) and one Dolby Vision configuration atom:
   - key `dvvC` when the effective profile is above 7 (profile 8, and converted profile 7); `dvcC` otherwise (profile 5);
   - a 24-byte `DOVIDecoderConfigurationRecord` laid out as ETSI TS 103 572 defines it: byte 0 `dv_version_major`; byte 1 `dv_version_minor`; bytes 2 and 3, big-endian, from the most significant bit: profile (7 bits), level (6 bits), `rpu_present_flag`, `el_present_flag`, `bl_present_flag` (1 bit each); byte 4: `dv_bl_signal_compatibility_id` in the top 4 bits, then the 2-bit metadata compression field, then 2 reserved bits; bytes 5 to 23 zero;
   - version, level, RPU flag and BL flag come from the source record.
     Profile and level are masked to their field widths, the three presence flags are written as 0 or 1, and the compatibility id is masked to 4 bits;
   - profiles 5 and 8 keep their profile, EL flag and compatibility id;
   - converted profile 7 writes profile 8, EL flag 0 and compatibility id 1;
   - **the compression field and the reserved bits are always 0.** VideoToolbox refuses a record with a non-zero compression value (`kVTVideoDecoderUnsupportedDataFormatErr`, -12910), and FFmpeg's MPEG-TS demuxer can report compression 3 for some files.
3. **Colour extensions**, only for an HDR-compatible base (so never for profile 5), at the dictionary's top level next to the atoms: `kCMFormatDescriptionExtension_ColorPrimaries` = `kCMFormatDescriptionColorPrimaries_ITU_R_2020`; `kCMFormatDescriptionExtension_TransferFunction` = `kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ` (`kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG` for an HLG base); `kCMFormatDescriptionExtension_YCbCrMatrix` = `kCMFormatDescriptionYCbCrMatrix_ITU_R_2020`.

### 5.3 Session creation and fallback

- The session is created as pristine does it, with the Dolby Vision description.
- **One retry.**
  If creation fails with any non-zero status, the session was `dvh1` and the stream has an HDR-compatible base: log a warning with the status and make exactly one more attempt with a plain HEVC description (codec type `kCMVideoCodecType_HEVC`, `hvcC` only, no Dolby Vision atom, no colour extensions, the Enable-hardware key), the same destination buffer attributes and the same callback.
  The status that reaches pristine's status-to-error mapping is the retry's, or the original one if the plain description could not be built.
- Profile 5 never retries.
  A refused profile 5 session returns the pristine error and mpv's software fallback takes over (`hwdec-current` becomes `no`).
- After a retry, the session counts as plain HEVC for every per-frame decision (5.5 item 2); only the profile 7 NAL filter (5.5 item 1) follows the stream class instead.

### 5.4 Session properties

Only when the final session is `dvh1` (never after a retry):

- `kVTDecompressionPropertyKey_PropagatePerFrameHDRDisplayMetadata` true where the OS has it (iOS and tvOS 14 and later);
- `kVTDecompressionPropertyKey_GeneratePerFrameHDRDisplayMetadata` true where the OS has it (iOS and tvOS 17 and later).

Both are kept; which of them `DolbyVisionRPUData` depends on was never isolated.
Each failure is logged at verbose and otherwise ignored.
Both are gated by OS availability, so the code builds at the 14.0 deployment target.

### 5.5 Building each compressed sample

Pristine HEVC sample assembly is unchanged: parameter-set and slice NALs are each appended as a 4-byte big-endian length followed by the NAL bytes.
On top of that:

1. **Profile 7 NAL filter.**
   For converted profile 7 streams (by stream class, retry or not), a NAL reaching the slice submission path is dropped instead of appended when its type is 62 (`HEVC_NAL_UNSPEC62`, RPU) or 63 (`HEVC_NAL_UNSPEC63`, enhancement layer).
   The type is the 6 bits after the first bit of the first header byte.
   NALs shorter than 2 bytes pass through unchanged. hevcdec never routes these types to the slice path in practice, and it skips type 63 itself, so no enhancement layer reaches VideoToolbox either way.
2. **RPU forwarding.**
   At the end of every HEVC frame, before the sample is submitted, when the session is `dvh1` and the stream is native or converted Dolby Vision:
   - every NAL of type 62 in the current input packet whose escaped size, header included, is more than 2 bytes is appended in packet order, after the slices: unchanged (2-byte header included) for native profiles 5 and 8, or converted (5.6) for profile 7;
   - a NAL whose append or conversion fails is skipped with the warnings of 5.9, and the frame is still submitted; RPU handling never makes FFmpeg fail a frame (how VideoToolbox answers a frame without its RPU is in 12.4);
   - when the frame's bitstream is still empty at frame end, no RPU is appended and nothing is submitted (an accepted difference, 12.4);
   - after submission, the bitstream buffer is reset as in pristine FFmpeg;
   - the "session is `dvh1`" test uses the session as it stands at frame end, before pristine's pending-restart check runs.
     So the frame that triggers a restart carries RPUs according to the session that is being replaced.
   - This forwards every type-62 NAL; it does not use hevcdec's own choice of RPU (last NAL, layer 0, temporal id 0).
3. **Explicit sample size (all codecs).**
   Every sample handed to VideoToolbox is created with `CMSampleBufferCreate` with one sample, no timing entries, and a one-entry sample-size array equal to the whole bitstream length; pristine passes no size array.
   The `dvh1` decoder is reported to fail samples without it with `kCMBlockBufferBadLengthParameterErr`.
   This applies to H.264, HEVC, AV1, VP9, MPEG and ProRes alike.

### 5.6 Profile 7 to 8.1 RPU conversion (libdovi 3.3.2, mode 2)

The conversion calls libdovi's public C API (header `libdovi/rpu_parser.h`): `dovi_parse_unspec62_nalu`, `dovi_rpu_get_error`, `dovi_convert_rpu_with_mode`, `dovi_write_unspec62_nalu`, `dovi_data_free` and `dovi_rpu_free`. libdovi stays linked, built from source with Vivid's patch (5.13); do not reimplement the conversion.
On this path only RPUs from streams classified as converted profile 7 (5.1) reach libdovi, whatever profile their own RPU header gives.
(mpv also hands every RPU that hevcdec exports to libplacebo, which parses it with libdovi; 5.13 covers that path.)

Contract:

- **Input:** the escaped type-62 NAL exactly as it appears in the packet, 2-byte header included.
- **Guard (deliberate difference 4, 7.3).**
  Before calling libdovi, the RPU is skipped as a parse failure, without calling libdovi, when all of these hold: it is at least 25 bytes long; its first five bytes are 0x7C 0x01 0x19 0x08 0x09; and, after dropping the 2-byte header, removing every 0x03 byte whose two preceding bytes in that header-less input are both 0x00 (the first two bytes are always kept), and then dropping the run of 0x00 bytes at the end, 5 or fewer bytes remain.
  Unpatched libdovi 3.3.2 aborts the whole process on such input, because its library is built to abort on a panic.
  Vivid's patched libdovi (5.13) would return an error instead, but the guard stays: it is exact, costs almost nothing and does not depend on which libdovi build is linked.
- **Transformation:** libdovi 3.3.2 conversion mode 2 ("To81").
- **Output:** the escaped NAL that libdovi writes for the converted RPU, appended length-prefixed like any other NAL.
  It begins with `0x7C 0x01`.
  The bytes must be identical to libdovi 3.3.2's for every RPU.
- **Failure:** if parsing, conversion or writing fails for any reason (including an output longer than a 32-bit length can describe, and the guard above), that RPU is skipped (5.5).
  With Vivid's patched libdovi, every input that unpatched libdovi 3.3.2 aborts on fails here instead and is skipped the same way (deliberate difference 4, 7.3).
- **What "skipped" means.**
  The RPU's NAL is not appended to the sample.
  Any other type-62 NAL in the same packet is still handled separately, and the frame is still submitted, with the slices and whichever RPUs succeeded.
  The log gets the warnings of 5.9 for that RPU: the stage line (with libdovi's error text, or the guard's own text), then the stripped line.
  Nothing else changes in FFmpeg: the session, the next frames and hevcdec's frame side data are untouched (VideoToolbox's own response is in 12.4).

What mode 2 does in libdovi 3.3.2, as a parity reference.
It follows the RPU's own header, not the container record: an RPU whose header says profile 7 or 8 is changed as below; one whose header says profile 5 gets libdovi's profile 5 to 8.1 conversion; a header profile of 0 or 4 fails conversion, which is a failure as above.
For profile 7: the header's enhancement-layer spatial resampling filter flag is cleared and `disable_residual_flag` is set; the mapping's NLQ method, pivots and NLQ data are removed and the partition fields become 0, which means one partition; only when the source enhancement layer is FEL are the luma and chroma reshaping curves replaced by libdovi's identity ("empty 8.1") mapping, while MEL keeps its curves; in display management the Y'CbCr-to-RGB and RGB-to-LMS coefficient sets, their offsets included, become libdovi's fixed profile 8.1 values and `signal_color_space` becomes 0; the input's trailing zero bytes are kept; the CRC is recomputed and the trailing `0x80` written. libdovi rejects inputs shorter than 25 bytes (header included) and inputs whose first bytes are not a recognised RPU start, and those count as failures.

Mode numbering and meaning differ between libdovi releases, so the version is part of the contract (hazard D7).
The conversion runs once per frame on the decode thread and changes only the bytes sent to VideoToolbox; hevcdec still parses the original profile 7 RPU for frame side data (5.11).

**Linking.**
FFmpeg's `configure` has no libdovi switch.
The build passes libdovi's include path and `-ldovi` through FFmpeg's compiler and linker flags, and the static `libavcodec` keeps undefined `dovi_*` references that the app link resolves against the libdovi archive the pipeline provides, Vivid's own patched build (5.13).
The pipeline has passed these flags since the Dolby Vision patch landed with them (8.4, 13.3).

### 5.7 Decoded frame attachments

Replaced after implementation (12.4).
At frame output every VideoToolbox frame, from a `dvh1` session or any other, gets pristine FFmpeg's post-processing, including `av_vt_pixbuf_set_attachments`, which sets or removes primaries, transfer, matrix, gamma, chroma location, pixel aspect ratio and a derived colour space from the `AVFrame` fields.
This holds at every decoder thread count, and nothing Dolby Vision specific happens at frame output.
That is what today's shipped engine gives every frame, because Vivid decodes with mpv's default of 4 frame threads, under which today's engine never runs its Dolby Vision output step.
Crop handling, `data[3]` and `hw_frames_ctx` are as pristine.

### 5.8 Restarts and reconfiguration

- Classification, codec type, atoms and the retry all happen inside pristine session start, which runs on hwaccel init and again on every pristine restart: reconfiguration when the callback delivers no image for any reason other than a missing reference frame, after a malfunction or invalid-session decode status, and after parameter changes that reinitialise the hwaccel.
- Each restart classifies again, tries `dvh1` first and may retry again.
- Per-frame decisions follow the session as 5.5 says.
  Frame attachments do not depend on the session (5.7).

### 5.9 FFmpeg log levels for this section

| Message (wording free) | Level |
| --- | --- |
| The path chosen, for Dolby Vision sessions, once per session start, before the first creation attempt (a retry logs only the warning below) | `AV_LOG_VERBOSE` |
| A session property could not be set (one line per property) | `AV_LOG_VERBOSE` |
| The Dolby Vision session was refused (with the status); one plain HEVC attempt follows | `AV_LOG_WARNING` |
| The Dolby Vision configuration could not be added to the decoder specification: at most once per failed Dolby Vision session start, followed by pristine FFmpeg's own decoder specification error; no plain HEVC retry follows, and the line contains no fault substring of 2.8 (13.2) | `AV_LOG_ERROR` |
| A profile 7 RPU could not be parsed, converted or written (including the 7.3 guard, whose line has its own single-line text, wording free), with libdovi's error text (or "unknown error") | `AV_LOG_WARNING` |
| An RPU was stripped; the line says "convert" for converted profile 7 streams and "append" for native ones, whatever stage failed | `AV_LOG_WARNING` |

Warning count per failed RPU, for exact parity: when libdovi parses the NAL but reports an error, or conversion or writing fails, or the guard skips it, two lines are logged (the stage line, then the stripped line).
When libdovi returns nothing at all from parsing, when the converted NAL is too long, when appending a converted RPU fails, or when a native RPU cannot be appended, only the stripped line is logged. libdovi's error text for unrecognised start bytes contains one line break, so mpv delivers that stage line as exactly two `warn` events, three with the stripped line.
An input that Vivid's libdovi patch turns from an abort into an error (5.13) has a single-line error text, so it gives exactly two `warn` events.

These levels are interface (2.8): `AV_LOG_ERROR` becomes `error` and `AV_LOG_WARNING` becomes `warn`, both of which Release builds receive, and `AV_LOG_VERBOSE` becomes `debug`, which no Vivid build receives.
None of these messages, libdovi's error texts included, may contain the fault substrings of 2.8; today's do not, and the error texts that Vivid's libdovi patch adds (5.13) must not either.

### 5.10 Metal compatibility for VideoToolbox output buffers

VideoToolbox's destination buffer attributes ask for `kCVPixelBufferMetalCompatibilityKey` true and for neither OpenGL compatibility key.
Vivid's existing FFmpeg patch `0002` already does this, in place of the third-party build's unrecorded source edit.
The Dolby Vision patch applies on top of it, must keep it, and must not reintroduce `kCVPixelBufferOpenGLESCompatibilityKey` or `kCVPixelBufferIOSurfaceOpenGLTextureCompatibilityKey`.
The pipeline checks both (8.5).

### 5.11 Contract with mpv, the VO and the bridge

- `dolby-vision-profile` and `dolby-vision-level` come from the container record through upstream mpv.
  Profile 7 stays 7. No `dolby-vision-compatibility-id` key or property exists (2.7).
- Frame side data `AV_FRAME_DATA_DOVI_METADATA` and `AV_FRAME_DATA_DOVI_RPU_BUFFER` come from pristine hevcdec, from the source RPU, and stay unconverted for profile 7. mpv's `mp_image_from_av_frame` applies Dolby Vision mapping only when the RPU header's `disable_residual_flag` is set, so profile 7 frames keep `repr.sys` from the VUI. hevcdec must not export the converted RPU.
- The bridge requests profile 8 with compatibility id 1 for profile 7 sources (filling missing tags with PQ, BT.2020 and BT.2020 non-constant), which relies on the conversion always being on.
- The VO's transfer repair and Dolby Vision recognition depend on 5.2, 5.4 and 5.5 together (4.17).

### 5.12 Outcome by source

| Source | VideoToolbox session | Bytes VideoToolbox sees | FFmpeg buffer tags | mpv `dolby-vision-profile` | Notes |
| --- | --- | --- | --- | --- | --- |
| Profile 5 (`dvcC`, compatibility 0) | `dvh1`, no colour extensions | slices + native RPUs | none (VideoToolbox's only) | 5 | A refused session goes to mpv's software fallback. The VO adds PQ. |
| Profile 7 FEL | `dvh1` as 8.1 (`dvvC` profile 8, EL 0, compatibility 1) | base-layer slices + converted RPUs (mapping made identity) | BT.2020 / PQ / BT.2020 where absent, plus colour space | 7 | If refused, decodes as plain HEVC (base layer, HDR10). Frame side data stays profile 7. |
| Profile 7 MEL | as FEL | base-layer slices + converted RPUs (mapping kept) | as FEL | 7 | |
| Profile 8.1 (compatibility 1) | `dvh1`, `dvvC` | slices + native RPUs | BT.2020 / PQ / BT.2020 where absent | 8 | Retry gives an HDR10 hardware decode. |
| Profile 8.4 (compatibility 4) | `dvh1`, `dvvC` | slices + native RPUs | BT.2020 / HLG / BT.2020 where absent | 8 | Retry gives an HLG hardware decode. |
| Profile 8.2 (compatibility 2) or compatibility 0 | `dvh1`, `dvvC` | slices + native RPUs | BT.2020 / PQ / BT.2020 where absent (hazard D3) | 8 | |
| Dolby Vision in MPEG-TS with compression bits 3 | as its profile | as its profile | as its profile | its profile | Accepted because the bits are written as 0. |
| Dolby Vision without a container record | plain HEVC | slices only | pristine | absent | Plays as HDR10 or HLG from the VUI; RPUs not sent. |
| Profile 4, 9 (AVC), 10 (AV1) | pristine | pristine | pristine | its profile | |
| HDR10 or SDR HEVC without Dolby Vision | plain HEVC | pristine | pristine | absent | HDR10+ SEI messages reach VideoToolbox in the sample (5.14). |

The "FFmpeg buffer tags" column is superseded by 5.7 and 12.4: every row gets pristine FFmpeg's attachments from the frame's own colour fields (so the tags follow the VUI, and on Apple TV no frame carries a colour space).

### 5.13 libdovi: errors instead of aborts

This is a patch to libdovi 3.3.2 itself (Rust, MIT), not to FFmpeg.
Vivid's pipeline builds libdovi from source with it and links that build in place of the prebuilt (8.3, 8.4).

**Why.**
Unpatched libdovi 3.3.2 is built to abort the process on any panic, and several kinds of malformed RPU make its parser or writer panic.
Two callers in the engine hand it RPUs taken from the media: FFmpeg's profile 7 conversion (5.6), and libplacebo, whose `pl_hdr_metadata_from_dovi_rpu` mpv calls for every frame that carries an RPU buffer from hevcdec, whatever the Dolby Vision profile.
So today a malformed RPU in any Dolby Vision title can end the app. blurbery chose to fix this now (deliberate difference 4, 7.3).

**Entry points covered:** exactly those that FFmpeg and libplacebo call: `dovi_parse_unspec62_nalu`, `dovi_rpu_get_error`, `dovi_rpu_get_header`, `dovi_rpu_get_vdr_dm_data`, `dovi_convert_rpu_with_mode`, `dovi_write_unspec62_nalu`, `dovi_data_free`, `dovi_rpu_free`, `dovi_rpu_free_header` and `dovi_rpu_free_vdr_dm_data`.
(libplacebo 7.351.0, today's build and the one Vivid's pipeline now builds from source alike (13.5), references the parse, header and display-management queries and the three matching frees.)
Other entry points may stay as they are.

**Required behaviour:**

1. For any input bytes of any length, no call to a covered entry point aborts the process, and no panic unwinds across the C boundary.
   The existing preconditions on pointers stay: callers never pass a null buffer or a foreign pointer.
2. Where unpatched 3.3.2 would abort, the call reports an error through the channel the API already has, and never returns null where the API has always returned an object:
   - parsing always returns an object; on failure it carries the error, whose text `dovi_rpu_get_error` returns, and the header and display-management queries return null for it;
   - conversion returns −1 and records the error; writing returns null and records the error;
   - the header query returns null if it cannot finish, and also whenever the display-management query for the same object would fail although the header says display-management data is present. libplacebo 7.351.0 checks the header for null but reads the display-management result without checking it (seen in its compiled code), so after a header with `vdr_dm_metadata_present_flag` set, that query must never return null;
   - the free functions accept whatever the others returned, null included.
3. Every input on which unpatched 3.3.2 does not abort gives the same result as before: the same success or failure, the same output bytes and the same structures.
   Error texts stay the same too, except where a check added by the patch fires before an existing error would.
   The header rule in item 2 is the one exception, in a case neither caller reaches (12.5).
4. Every error text the patch adds is a single line (no line break), contains none of the fault substrings of 2.8, and is otherwise free.
5. Allocation failure ends a Rust program whatever its panic setting, so a count read from the RPU (an extension-block count, a pivot count, a piece count and the like) must be checked against what the rest of the input could hold, or against a fixed limit no valid RPU reaches, before memory is reserved for it.
   A count that fails the check is a parse error.
   12.5 adds a related writing case.
6. How is free: for example, catching a panic at each covered entry point (which needs the library built to unwind rather than abort), removing each panic site, or both.
   Whatever is chosen must satisfy 1 to 5.

**What "skipped" means for each caller.**
In FFmpeg's conversion the RPU is skipped as in 5.6: its NAL is left out of the sample, the frame is still submitted, and the stage and stripped warnings are logged (5.9).
In libplacebo the header query returns null, and libplacebo then skips the RPU, so mpv fills nothing from it into the frame's HDR metadata and keeps whatever the stream's other metadata gave; nothing is logged.

**Abort classes known in 3.3.2.**
The test corpus (9.4) must hold at least one RPU of each:

- a reshaping mapping-method code of 2 or more;
- the linear-interpolation flag set in a first-order polynomial piece;
- the class FFmpeg's guard already skips (5.6), which unpatched libdovi aborts on when it computes the CRC range;
- a CM v4.0 level 8, 9 or 10 extension block whose length libdovi does not know;
- a very large Exp-Golomb count (the extension-block count, or a pivot or piece count) that overflows a capacity or fails an allocation (which values abort depends on the platform, 12.5);
- when writing, a reshaping curve whose pieces mix the polynomial and MMR methods, in an RPU whose curves the conversion keeps (any profile 7 or 8 header except FEL).

All six have since been confirmed by running unpatched 3.3.2 (12.5).
For every class, the tests first show that unpatched 3.3.2 aborts on the corpus entry (in a separate process), so that the corpus really reaches each abort site; if an entry does not abort there, report it to the spec editor (1.4) instead of dropping it. libdovi has other panic sites, such as unchecked unwraps of optional data, and rule 1 covers them all, listed or not.

### 5.14 HDR10+ metadata

No patch is needed for HDR10+ (SMPTE ST 2094-40) metadata carried in HEVC SEI messages, the way HEVC streams carry it.
Pristine FFmpeg passes every prefix and suffix SEI NAL unit to the hardware accelerator through `decode_params`, as it does the parameter sets, so each one reaches the VideoToolbox sample in packet order (prefix SEI ahead of the slices, where HDR10+ is carried), in `dvh1` and plain HEVC sessions alike.
VideoToolbox's `kVTDecompressionPropertyKey_PropagatePerFrameHDRDisplayMetadata` defaults to true, and it then copies the metadata to the decoded buffer as its `HDR10PlusData` attachment.
The VO keeps the decoder's buffer with its own attachments (4.17), so `AVSampleBufferDisplayLayer` receives it.

- The SEI messages of the first access unit after the decoder opens arrive before the hardware accelerator exists, so that one frame goes to VideoToolbox without them; every later frame, after seeks too, has its own.
- HDR10+ carried outside the bitstream (Matroska block additions, as VP9 in WebM uses) is not passed to VideoToolbox.
- AV1 metadata OBUs reach the sample with the rest of the temporal unit (pristine `videotoolbox_av1.c` copies every OBU from the first one), but whether VideoToolbox reads HDR10+ from them was not checked.
- Nothing here changes a Dolby Vision path: the profile 7 filter of 5.5 drops only types 62 and 63.

Evidence, observed on macOS 27 on Apple silicon with a real VideoToolbox HEVC Main 10 session: a frame encoded with PQ and BT.2020 signalling and decoded with a length-prefixed HDR10+ prefix SEI NAL unit in front of its slices came back with `HDR10PlusData` holding that message (`B5 00 3C 00 01 04` first); the same frame without the SEI came back without it.
The same held with a trailing zero byte after the SEI NAL unit, as FFmpeg passes it when a 4-byte start code follows.
A first probe whose stream was tagged BT.709 and whose payload was not a valid ST 2094-40 message got no attachment, so VideoToolbox reads the metadata only from a valid message, and possibly only for an HDR stream.
It was not observed on iPhone, iPad or Apple TV hardware, and whether a display uses the metadata is device behaviour (14.2).
An improvement review had concluded that HDR10+ was dropped outside `dvh1` sessions; the review read only the session properties of 5.4, not the SEI path or VideoToolbox's default.

The VideoToolbox glue test (9.4) keeps this from regressing: with an HDR10+ SEI message of its own first in every access unit, it checks that every sample after the first carries exactly that access unit's SEI NAL unit, unchanged and before the slices, in plain HEVC, across a restart, in profile 8.1 and converted profile 7 `dvh1` sessions and after the plain HEVC retry of 5.3.

## 6. Other kept behaviour

### 6.1 mpv: tolerate a short burst of hardware decode errors (`video/decode/vd_lavc.c`)

Pristine `vd_lavc` counts consecutive decode errors while hwdec is in use; when the count reaches `hwdec-software-fallback` (N), hwdec is marked failed and mpv moves to the next hwdec, here software, for the rest of the file; a decoded frame resets the count.
Vivid sets N to `yes`, which `OPT_CHOICE` maps to 1, so with pristine mpv a single VideoToolbox error after playback has started would end hardware decoding (and Dolby Vision output) for the title.

Required behaviour:

1. A second counter counts keyframe packets during an error run: when a packet with the keyframe flag is accepted by `avcodec_send_packet` (any return other than `AVERROR(EAGAIN)` or `AVERROR_EOF`, errors included) while hwdec is in use and the consecutive-error counter is above zero, it goes up by one, before that packet's own error, if any, is counted.
2. When an error brings the consecutive counter to N or above: if mpv's existing `hwdec_notified` flag is not set (no frame has been output since the last full decoder reinit, as during initial probing), hwdec is marked failed at once, as pristine does.
   Otherwise only when at least 2 keyframes have been counted during this run, or the consecutive counter has reached 240.
3. Both counters are reset only by a successfully received frame (which logs, when the run was non-zero, a warning that hardware decoding recovered and how many frames had failed; wording free, prefix `vd`, not consumed) and by tearing down the decoder context.
   Neither counter is reset by a decoder flush: not by a seek, a decoder reset or the flush for a hwaccel reinit request.
   A run that spans a seek carries on.
4. The copy-back failure path, which forces the counter close to `INT_MAX`, still fails over at once because it exceeds 240.

What happens after hwdec is marked failed (packet requeue only while probing) is pristine.
Upstream mpv does not contain this change.

### 6.2 mpv: output chain after a hard reset (`filters/f_output_chain.c`)

At the end of `mp_output_chain_reset_harder`, after the pristine reset work (including the audio-specific clearing), call `mp_filter_wakeup` on the output chain's own filter.
Otherwise a chain reset through `reset_harder` can sit idle, with a request from downstream still pending, until some unrelated wakeup arrives.

`reset_harder` runs on `reload_audio_output` (the `ao-reload` command, an AO reload request such as the AO's fallback or renderer-failure reloads, and audio option changes that reload the output), on mpv's spdif-to-PCM fallback in `reinit_audio_filters_and_output`, and on video's hardware-fallback path.
Vivid depends on it after every reload the AO requests: each passthrough fallback (3.4.13) and each renderer-failure or fresh-sink failure reload on bounded tvOS PCM (3.3.3).
Upstream mpv does not contain this change.

### 6.3 mpv: recreate the S/PDIF muxer on reset (upstream commit `1388a45`)

Already in Vivid's mpv series as `0001`, unchanged from upstream commit `1388a453950f202a29d1c0346797d730a9710d72` and keeping its upstream attribution; the clean side has nothing to write.
Its behaviour, for reference: on decoder reset the spdif muxer is discarded and recreated on the next usable packet; codec parameters (profile, sample rate) probed from the first packet are cached and reused; TrueHD packets are dropped until an access unit with a major sync arrives, with a periodic warning meanwhile.
6.4 uses its cached sample rate.

Patch `0052` is Vivid's own: a packet the muxer refuses is dropped and the next one is asked for.
Reporting a failure left the filter's output request pending with nothing to run it again, so passthrough stayed silent until the next seek.
A failure to open the muxer is still reported as one.
Only the first failure of a run and every 500th after it are logged, as mpv reads ahead through a stream of nothing else very quickly.

### 6.4 mpv: E-AC-3 carrier rate (`audio/decode/ad_spdif.c`)

Required, on top of 6.3: when building the muxer for E-AC-3, the carrier sample rate is four times the codec rate cached for the stream, or 4 × 48000 when that rate is unknown.
The muxer's stream rate and the output frame format both use it.
AC-3 keeps upstream behaviour (carrier = codec rate, 48000 when unknown), the channel count stays 2, and no log line is added.
The AO divides the E-AC-3 carrier by 4 (3.4.2), so the two must agree.
Upstream mpv does not contain this change.

Background: upstream uses a 192000 Hz carrier for all E-AC-3, which meets the rule above only for streams coded at 48 kHz; with a 44.1 kHz stream, mpv's audio timestamps then run about 9% fast.

### 6.5 mpv: CoreAudio HAL guards for iOS and tvOS

Already covered by Vivid's mpv series `0002` (2.11): it keeps every CoreAudio HAL helper out of iOS and tvOS builds and makes the AO's device list and device selection macOS-only.
The clean AO patch keeps those guards and adds only the platform guards listed in 2.11.
The required outcome, which the pipeline checks: the iOS and tvOS slices build with `HAVE_COREAUDIO` false and contain no `audio_out_coreaudio` symbol.

### 6.6 FFmpeg: two hevcdec log levels (`libavcodec/hevc/hevcdec.c`)

- The upstream message `Multiple Dolby Vision RPUs found in one AU. Skipping previous.` is logged at `AV_LOG_VERBOSE` instead of `AV_LOG_WARNING`.
  Parsing is unchanged.
- The upstream message `Skipping NAL unit %d` is logged at `AV_LOG_VERBOSE` instead of `AV_LOG_INFO`.
  Decoding is unchanged.

The second fires once per skipped NAL, so at least once per profile 7 frame (type 63).
At the pristine levels, mpv would deliver these to the app as `warn` and `v` events once or more per frame.
Pristine hevcdec's other messages, such as the warning `Error parsing DOVI NAL unit.`, keep their pristine levels.

### 6.7 FFmpeg: Secure Transport without the private identity call

Already in Vivid's FFmpeg series as `0001`, rebased onto pristine n8.0.4.
On iOS and tvOS (`HAVE_SECITEMIMPORT` 0) the client-certificate path, which needs the private `SecIdentityCreate`, is compiled out; loading a client certificate then fails with `AVERROR_PATCHWELCOME`, as pristine already does there, and server trust evaluation is unchanged.
The pipeline checks `HAVE_SECITEMIMPORT` 0, `--enable-securetransport` and the absence of `_SecIdentityCreate` (8.5).

### 6.8 mpv: whether the AO queue ends with an end of file (`filters/f_async_queue.c`)

Added with mpv patch `0017`.
`mp_async_queue_ends_with_eof()` returns whether the newest frame buffered in an `mp_async_queue` is an end-of-file frame, read under the queue's own lock like upstream's `mp_async_queue_get_samples()` beside it.
When given a sample count pointer it returns the queued sample count under the same lock.
A seek cannot split those two observations.
The call leaves every frame in place.
The AVFoundation audio output asks it about mpv's AO input queue (`ao_get_queue`), so that the stall watch knows a stream has ended before the sink has read that far (3.4.16).
The end-of-file flag rules out fallback at the tail (row 11 of 3.4.16) and limits the watch to one rate-1 request there (row 8).
The sample count rules out fallback when less than one read is queued (row 13).
Nothing is read from the queue on the strength of it.
Upstream's `eof_count` cannot say whether more audio follows an end-of-file frame.
The accessor checks the newest frame at index 0.
LGPL-2.1-or-later, like the file.

### 6.9 mpv: an `audio-spdif` write that leaves the decoder as it is (`player/command.c`)

Added with mpv patch `0019`, after measurements of Vivid's live audio changes: on a track the engine decodes, every speed change across 1x and every first or last enhancement toggle froze the picture for 3.4 to 3.7 s while the sound played on, and lip sync then took 5 to 10 s or more to settle.

**Cause, in upstream mpv `v0.41.0`.**
`audio-spdif` carries `UPDATE_AD` (`filters/f_decoder_wrapper.c`), and `mp_option_run_callback` answers that flag with `uninit_audio_chain` and `reinit_audio_chain`, whatever the track.
On a decoded track the new chain selects the same decoder and gives the same output format, so `reinit_audio_filters_and_output` keeps the AO, with everything it has queued, and the new decoder reads on from where the old one stopped: the sound is continuous.
But `reinit_audio_chain_src` calls `reset_audio_state`, which sets `mpctx->delay` to 0.
That count is the audio written ahead of the picture, and `update_avsync_before_frame` (`player/video.c`) schedules each frame at `ao_get_delay() - mpctx->delay / video_speed`.
With the count zeroed and the AO still holding its queue, the next frame waits until all of that queue has played, and the frames after it then come early until the count is true again.
An output that queues mpv's default `audio-buffer` of 0.2 s shows a blip.
The AVFoundation output's device buffer is 2 s, in upstream's own `ao_avfoundation.m` as well as here, and its renderer takes more ahead of its clock (3.3), so the wait was 3.4 to 3.7 s in the iPhone simulator and 3.8 s on a Mac.

**The change.**
`mp_option_change_callback` takes `UPDATE_AD` off a write of `audio-spdif` when all of these hold, so `mp_option_run_callback` rebuilds nothing for it, and logs one verbose `cplayer` line, `audio-spdif leaves the audio decoder as it is; keeping the audio chain`, instead:

1. the write is of `audio-spdif` and mpv runs its callback at once, in `mp_option_change_callback` (every property write from a client, Vivid's included).
   A callback that mpv queued (options from a configuration file or from `input-commands`) always rebuilds: mpv keeps one queued callback for each set of flags, so the one that runs may stand for a write of another `UPDATE_AD` option that it replaced, and a later write can clear the option's `coalesce` mark before the queued callback runs.
   The test is therefore made only on the immediate branch, never in `mp_option_run_callback`;
2. the audio chain has a track with a decoder (a chain without a track, as with `lavfi-complex`, rebuilds);
3. decoding runs on the player thread and the track's demuxer is not mpv's timeline demuxer: `track->demuxer->desc` is not `demuxer_desc_timeline` (below);
4. the chain is not on mpv's PCM fallback from a failed passthrough attempt (`spdif_failed`), which a rebuild tries again;
5. the playing decoder is not a passthrough one: its name does not begin `spdif_`;
6. `select_spdif_codec` finds no passthrough decoder for the track's codec in the new list.

**Why a timeline always rebuilds.**
Conditions 5 and 6 read the track's codec, `track->stream->codec`, and the decoder name stored in it.
For a title mpv plays as a timeline (an EDL, a CUE sheet, a Matroska file with ordered chapters) that codec describes the track layout mpv chose, which can come from any segment, not necessarily the one playing.
`demux/demux_timeline.c` marks its packets as segmented and gives each the codec of its own segment, and the decoder wrapper changes codec and decoder at a segment boundary by itself (`filters/f_decoder_wrapper.c`), on its own thread when `ad-queue-enable` is on, without telling the player.
The track's codec can then say AAC while an AC-3 passthrough decoder runs.
That demuxer is the only place in mpv `v0.41.0` that marks a packet as segmented, and every timeline source is opened through it (`demux_open` wraps whatever `timeline_load` returns in `demuxer_desc_timeline`, and that is the demuxer the track holds), so the test covers every case where the decoder can change without the player.
It is wider than it needs to be, on purpose: a timeline whose segments share one codec, or one that does not clip its segments, rebuilds too, and shows the hold of releases up to `0.3.0`.

**Why a threaded decoder always rebuilds.**
Even on a single segment, `audio/decode/ad_lavc.c` calls `mp_codec_info_from_av` while receiving frames.
It writes both `codec` and `decoder`, so reading either from the player thread can race with a decoder thread.
Before reading them, the callback asks `mp_decoder_wrapper_is_threaded` whether the live wrapper has a decoder dispatch queue.
The wrapper sets that pointer at creation and keeps it for its lifetime, even if `ad-queue-enable` changes.
A threaded wrapper takes upstream's rebuild path, which can still hold the picture while queued audio plays.
The default audio wrapper has no decoder thread.

When all six conditions hold, a rebuild would select the same decoder, with the same `ad` options, build the same filters from the same `af` and speed, and keep the same AO, so skipping it loses nothing: the decoder, the filters, the AO, its queue, `mpctx->delay` and the audio status all stay as they are.
The write itself still lands: the property reads the new value and its observers are told.

**Unchanged.**
Everything else rebuilds exactly as upstream:

- a write that adds the active track's codec to the list or removes it (Vivid: every crossing on an AC-3 or E-AC-3 track), including `dts` against `dts-hd`;
- any write while the passthrough decoder runs or after a fallback to PCM;
- the other `UPDATE_AD` options (`ad` and the `ad-lavc-*` options), which Vivid never writes;
- every write on a track from a timeline or with a threaded decoder, and every queued callback (conditions 1 and 3);
- every later selection: a track switch, a new title, and an output reload after mpv's own passthrough fallback build or reinitialise the decoder from the option's current value, as before, so a list written while a decoded track played applies in full to whatever plays next.
  An ordinary output reload on a decoded track reopens the output and keeps the decoder, as upstream does.

The skipped rebuild also sent three `audio-reconfig` events; nothing in the engine waits for them, and the adapter must not wait for one after an `audio-spdif` write on a decoded track.
The line is a `cplayer` line at verbose level and contains none of the fault substrings of 2.8.

**Not changed by this patch: `speed` on a deep AO queue.**
A `speed` write alone still moves the picture, in upstream and here.
Audio already in the AO plays at the speed it was written at, while `update_avsync_before_frame` divides the whole of `mpctx->delay` by the new video speed.
With a queue of `B` seconds written at the old speed, the next frame waits `B * (1 - old/new)` when the speed rises (measured: 1.1 to 1.3 s from 1x to 1.5x, 1.9 s to 2x), and when it falls the frames come early by `B * (old/new - 1)` (measured `avsync`: 1.8 s from 1.5x, 3.7 s from 2x), until that queue has played.
Neither is a fault in the arithmetic: the audio in the queue cannot change speed, so only dropping it makes a speed change immediate and in sync.
A `seek 0 relative+exact` queued before the `speed` write does that (hold 0.05 to 0.06 s, `avsync` 0.000 in the host measurements).
The adapter owns that choice for video playback (1.7).
For audio-only playback see 6.10.

**Threaded decoder vectors.**
Run [the host client](../../engine/tests/audio_spdif_vectors.c) against a macOS build of the patched libmpv and a single-track AAC file.
After playback starts, the client writes `ac3,eac3` to an empty `audio-spdif` list with video disabled and `ao=null`.
It repeats both cases after toggling `ad-queue-enable` just before the write.

| Queue at creation | Queue at write | Expected |
| --- | --- | --- |
| Off | Off or on | One AAC selection and the line confirming the chain was kept |
| On | On or off | Two AAC selections and no line about keeping the chain |

All four passed on the host.
Removing the thread check failed both cases that started with the queue enabled.

**Proof.**
A macOS host build of libmpv from the whole series (`0001` to `0040`) with and without `0019` (`ao=avfoundation` muted, `vo=null`), driven over a 30 fps stereo AAC title and 10 fps AC-3 and E-AC-3 titles with the adapter's writes, measuring the longest time `time-pos` kept one value in the 9 s after each change and the largest `avsync`:

| Change | Without `0019` | With `0019` |
| --- | --- | --- |
| none, AAC, four windows each | 0.050 to 0.059 s; 0.000 | 0.050 to 0.059 s; 0.000 to 0.001 |
| AAC, `audio-spdif` alone | three writes: 3.763, 3.798 and 3.806 s; 3.747 to 3.991 | 21 writes: 0.045 to 0.176 s, 19 of them at most 0.066 s; 0.000 to 0.057 |
| AAC, Night Mode on and off (`audio-spdif`, `af`) | 3.791 and 3.797 s; 3.780 and 3.952 | 0.050 and 0.050 s; 0.000 and 0.005 |
| AAC, speed 1x to 1.5x and back (`audio-spdif`, `speed`) | 3.787 and 3.767 s; 3.780 and 5.687 | 1.264 and 0.061 s; 0.000 and 1.829, the `speed` effect above |
| AAC, `speed` alone 1.5x and back | 1.246 and 0.063 s; 0.000 and 1.840 | 1.266 and 0.060 s; 0.000 and 1.838 |
| AAC, seek in place then `speed` | 0.057 and 0.051 s; 0.000 | 0.048 and 0.050 s; 0.000 |
| AC-3 and E-AC-3, speed and Night Mode with the adapter's seek, 24 changes each | 0.077 to 0.198 s | 0.075 to 0.191 s |

Two of the 21 writes with `0019` held longer than 0.066 s: 0.082 and 0.176 s.
Neither hold began at the write (both 7.8 s after it; across all 21, the longest hold began 0.5 to 8.2 s after the write), and in both the client itself went longer than usual between two reads of `time-pos` (0.052 and 0.150 s, against 0.013 to 0.018 s in the other 19), which points at the host and not at mpv.
Their cause was not established, and an earlier set of the same 21 writes had three such holds (0.100, 0.141 and 0.215 s).
On the passthrough titles both builds rebuilt the chain, replaced the AO and restarted once per change, with the same events and the same decoders.
The return to 1x on a passthrough title, 16 runs over the two builds: 9 logged a desynchronisation warning (4 without `0019`, 5 with it), and in 3 of those (2 without, 1 with) the client also read an `avsync` of 1.8 s; in the other 13 runs the largest `avsync` read was 0.017 s.
Both come from the `speed` write reaching mpv a moment before the seek that follows it, in either build; with the seek queued first, none of 4 runs logged the warning and the largest `avsync` was 0.013 s.
A two-track title showed the later selections: after `audio-spdif` writes on its AAC track, a switch to its AC-3 track opened passthrough with `ac3,eac3` and the decoder with the empty list, and a write that then named `ac3` rebuilt into passthrough.

The queued callback and timeline guards came from review, and each was reproduced first on the host build of `0019` without it (`ao=null`, `vo=null`):

- A timeline: an EDL of 1 s of AAC and then 20 s of AC-3, and the same with E-AC-3, each with `ad-queue-enable` off and on.
  The track's codec read `aac` throughout while the output was `spdif-ac3` or `spdif-eac3` in the second segment.
  Without the guard, clearing `audio-spdif` there kept the chain and left passthrough running, and restoring `ac3,eac3` on a title started with the empty list kept the chain and left PCM playing.
  With it, all six runs match the build without `0019`: PCM after the clear, passthrough after the restore, and no `keeping the audio chain` line.
- A queued callback: on an AAC title, `input-commands` of `set ad aac_fixed`, `set audio-spdif ac3` and `set audio-spdif ac3; show-text OK`.
  The first `audio-spdif` write replaces the queued callback of `ad` (same flags), and the second, run inside a command list, clears the `coalesce` mark without changing the value.
  Without the guard the queued callback kept the chain: `ad` read `aac_fixed` while the `aac` decoder went on.
  With it, mpv selects `aac` and then `aac_fixed`, as the build without `0019` does.

`vo=null` takes each frame when mpv schedules it, so these are mpv's own scheduling without a display or the AVFoundation video output's re-anchoring.
These are host measurements (see check 90 of 14.2 for the device procedure).

Upstream mpv does not contain this change.
LGPL-2.1-or-later, like the file.

### 6.10 mpv: speed changes with queued PCM and no video (`0050`)

Patch `0050` ships from `0.4.1` and is absent from `0.4.0`.
With no timed video, `handle_playback_time` takes the position from `playing_audio_pts`, which subtracts the output delay multiplied by the current audio speed from `last_out_pts`.
That speed applies to new samples, but the device and software queues still hold samples timed at the old speed.
With a queue of D seconds at 1x, a change to 0.5x moves the reported time forward by 0.5D and a change from 0.5x to 2x moves it back by 1.5D for the same queue.
Patch `0019` exposes this on the first change by retaining the last written timestamp across the `audio-spdif` write.
The earlier rebuild invalidated that timestamp but could keep the output queue, so a later speed write could still miscount it.

In `player/command.c` a change of speed queues an exact absolute seek to the position known before the update.
It requires a fully seekable demuxer, no video chain or only sparse video such as cover art, a PCM output with a known written timestamp, a known position, audio short of EOF and no queued seek.
The seek discards the old queue and refills it at the requested speed.
An existing seek takes priority.
Until the refresh runs, `playing_audio_pts` returns the existing playback timestamp so a client reading `audio-pts` immediately after the speed write cannot see the old queue at the new speed.
On a return to 1x from PCM on an audio-only AC-3 or E-AC-3 track, the adapter can request its own seek for the subsequent output switch after the refresh has run.
The guard checks the demuxer’s seek flags.
Unseekable and partially seekable live sources retain upstream behaviour, including the risk of a clock jump.
A live event or growing recording that advertises full seeking can still qualify.
In `audio/out/buffer.c` every push PCM device reset that calls the driver’s reset function clears the saved pre-pause state under the output lock.
Otherwise a restart while paused reads the delay of discarded samples until Play, and a second change can seek to the wrong time.

The [host vectors](../../engine/tests/audio_speed_vectors.c) use a two-second null device buffer and mono PCM in Matroska.
They change from 1x to 0.5x, pause, then apply 2x either before Play or 100 ms after it, covering the adapter's asynchronous writes.
Check the paused position, backwards movement through restart and two seconds of playback once the clock advances.
See the [build guide](../cores/lucid-engine-build.md#patch-series) for commands.

## 7. Dropped patches, omissions and deliberate differences

### 7.1 Third-party patches not carried over

Everything not listed here is carried over as behaviour: the third-party mpv patches 0004, 0006 to 0009, 0011, 0012 and 0014 to 0024, with Vivid's old audio-driver patch, as sections 3 and 4; mpv 0003 as 6.5 (already covered by Vivid's `0002`); mpv 0025 as 6.1; mpv 0026 as the upstream commit in 6.3 (already Vivid's `0001`); mpv 0027 as 6.4; mpv 0102 as 6.2; FFmpeg 0002 to 0005, 0008, 0009 and 0012 to 0014 as section 5; FFmpeg 0010 and 0015 as 6.6; Vivid's old Secure Transport patch as 6.7 (Vivid's FFmpeg `0001`); and the third-party build's Metal key edit as 5.10 (Vivid's FFmpeg `0002`).
The numbering is the third-party pool's.

| Component | Patch | What it did | Evidence for dropping it |
| --- | --- | --- | --- |
| mpv | 0001 | Added a MoltenVK GPU context and a meson option for it. | Vivid uses `vo=avfoundation` only and never sets `gpu-api` or `gpu-context` on iOS or tvOS. Upstream meson rejects the option, so Vivid's build configuration no longer passes it. Vulkan and MoltenVK stayed linked up to release `0.3.0` (`-Dvulkan=enabled`, `-Dvideotoolbox-pl=enabled`), and the pipeline's four green slices showed that builds without the patch; release `0.4.0` drops both (14.3). |
| mpv | 0002 | Reverted a macOS Swift static-build choice. | Only the macOS Swift build reads it; iOS and tvOS pass `-Dswift-build=disabled`. |
| mpv | 0005 | Made `ao_audiounit` refuse spdif formats. | Vivid sets `ao=avfoundation` with no fallback list, and the subtitle probe uses `ao=null` with `aid=no`, so `ao_audiounit` never initialises. |
| mpv | 0013 | Gated MoltenVK presentation on a hidden layer. | Patched only 0001's context file. |
| mpv | 0201 | Added the option `sub-video-rect-aspect`. | Never set on any branch, a no-op at its default, and `config=no` stops user configuration setting it. The VO never read it. |
| FFmpeg | 0001 | Guarded the OpenGL buffer keys for visionOS and Catalyst. | No effect on iOS or tvOS, and 5.10 removes those keys anyway. |
| FFmpeg | 0011 | Disabled PEM import for Catalyst in the Secure Transport backend. | No effect on iOS or tvOS, where `HAVE_SECITEMIMPORT` is already 0. |
| FFmpeg | 0020 | Sized libavfilter audio frame pools exactly to each request. | Only libavfilter audio graphs reach it. Vivid now sets `af` for Enhanced Dialogue and, with an engine that has the filters, Night Mode and the Volume Boost limiter (1.7), so its graphs do reach the unpatched pools. The patch stays out: it changed only how the pools are sized, the graphs play correctly without it (`LucidAudioEnhancementTests`), and its effect on memory or speed has not been measured. Measure that before restoring it. |
| libass | 0001 | Opt-in narrow blur kernels, behind a new feature flag. | Opt-in; nothing enables it. |
| libass | 0002 | Parser and rasteriser speed-ups, no API change. | Same output intended; covered by the subtitle device checks (9.5). |
| libass | 0003 | Thread-safe caches, threaded event rendering with a new public threading call, an image pool, opt-in layout and motion caches, and a meson `threads` option. | mpv never calls the new API and the build passes no `threads` option. The patched library did default to rendering on every CPU, so today's app renders ASS multithreaded; upstream renders on one thread. Output should match; speed may not: today's library gives byte-identical output with its threading on and off (13.4). This is a measured device check (9.5), not a behaviour to emulate. |

None of the three third-party libass patches is carried over.
The integrated parity check later found that dropping them changes no pixel but costs more on static events, and that today's library also behaves as a later upstream symbol-font change does. libass `0.17.5` is therefore built with two upstream libass changes and Vivid's own patch, which restore today's change reports, pixels and font behaviour without today's patches; rendering stays on one thread (13.4). dav1d is built from upstream `1.5.3` with no patches.

### 7.2 Behaviour omitted from carried-over areas

Each item exists in today's engine but is unreached by Vivid or has no observable effect.
Evidence was checked on `main`, on `experiment/vivid-player-bridge` (both bridges) and on `fix/lgpl-media-engine`, through options, run-time properties, commands, gestures, environment variables, schemes and configuration files.
Indirect routes are closed: Vivid sets `config=no`, `input-default-bindings=no` and `input-vo-keyboard=no`, and mpv is built with `-Dlua=disabled`, so no configuration file, key binding, on-screen control or script can set an option.

| Omitted | Evidence and what replaces it |
| --- | --- |
| A five-second item-ready deadline in the compressed sink, set when an item is created and by an unpause before rate 1 is requested | Unobservable: a feed step, and with it supervision, follows each of those at once, and before rate 1 every evaluation overwrites the deadline, row 1 with the ordinary grace and row 2 with the initial or ordinary grace (3.4.10). |
| macOS audio paths (a bounded PCM mode for macOS, output-device selection, latency branches for platforms without `AVAudioSession`) | Exist today, unreached, not carried over. Vivid builds no macOS slice; `max-lookahead` exists on tvOS only. |
| `ao_audiounit` spdif refusal | mpv 0005 (7.1). |
| Display-space compositing (`avfoundation-composite-osd=yes`) | Vivid sets `no` on every path and nothing writes `yes`. The option stays registered so `no` is accepted; `yes` is accepted and ignored, the subtitle layer is always created, and the Core Image context is created only when 4.14.7 needs it. |
| The Core Image geometry render for `video-zoom`, `video-pan-x`, `video-pan-y`, `video-scale-x` and `video-scale-y`, and its Dolby Vision exception | Exist today, unreached, not carried over: nothing sets those options and Vivid has no viewer zoom (iOS pinch only cycles gravity). Frames always reach the layer untouched; the options still move separate-layer subtitles through upstream's rectangles (4.15.3). |
| `avfoundation-osd-max-height`, `avfoundation-osd-video-res` | No reference anywhere. Not registered; setting one fails with "option not found". |
| Renderer fallbacks below iOS 17 and tvOS 17 | Vivid requires iOS 18 and tvOS 26. The VO checks availability and, below iOS 17 or tvOS 17, logs an error and fails creation (4.16.2). |
| macOS video branches (an AppKit screen-scale lookup, an autoresizing mask) | No macOS slice. |
| Alternative profile 7 modes selected by a process environment variable | Vivid sets no environment variable on iOS or tvOS (its last writes were removed in commit `d5108a5`). Profile 7 is always converted to 8.1 (5.1). |

### 7.3 Deliberate differences

These four changes are intentional.
12.3 and 13.1 record how item 1 is implemented, and 12.8 and 13.8 list the differences accepted after implementation.
Everything else must match today's engine.

**1. Picture in Picture subtitles are blended exactly once per displayed image.**

Today the YUV composite writes into the decoder's own buffer, so when mpv presents the same image again (a redraw while paused, after a subtitle change, after a host resize, or after compositing is switched off) the subtitle is blended again over pixels that already carry it: a heavier subtitle, a stale cue under a new one, or a burned-in cue under the separate-layer subtitle after Picture in Picture ends.
This was found by reading the code and has not been seen on a device.

The rewrite must guarantee all of the following; how is the implementer's choice (for example, always compositing into a pool buffer, or keeping the original pixels of the blended region so they can be restored first):

- every sample enqueued while compositing is on shows the decoded picture with the current subtitle blended exactly once, by the arithmetic of 4.14.7, with no trace of any earlier cue;
- every sample enqueued while compositing is off shows the decoded picture with no burned-in subtitle;
- the sample keeps the frame's coded size;
- for hardware frames, the composited sample carries exactly the attachments the decoder's buffer would carry after 4.5 and 4.4, with the same modes, including `DolbyVisionRPUData` when present and the transfer repair.
  This also covers a composite copy, which today misses the repair in the rare case where the decoder's buffer cannot be locked;
- the Core Image fallback is unchanged;
- a buffer that may be on screen is written only as 4.14.9 and 13.1 say: never when compositing switches off, and on a same-buffer redraw only row by row from a composite built elsewhere;
- a copy's buffer comes from a pool with the attributes of 4.3, covered by the 60-flip maintenance (no copy is made since 12.3).

**2. The hardware device list is freed at teardown.**
Today the VO removes its VideoToolbox entry but never frees the list.
The rewrite destroys the list after removing the entry and releasing the device reference (4.16.5), as upstream's other hardware-device VOs do.
`uninit_video_out` tears the decoder down before `vo_destroy`, and FFmpeg's frames hold their own references to the device.

**3. Every subtitle object is drawn.**
Today, when more than one OSD object has content in the same frame (in Vivid, a primary and a secondary subtitle shown together), the VO treats each object as a complete replacement of the last, so only the secondary subtitle is visible, in both subtitle modes, and both objects are re-rendered (and on the separate layer re-enqueued) on every frame. blurbery chose to show both.
The rewrite draws all objects with content into one canvas, in mpv's object order, later objects over earlier ones, in the separate layer and in the Picture in Picture composite alike, with one bounding box and one subtitle sample per change (4.14.4, 4.14.5).
It re-renders only when the set of objects or one of their `change_id` values changes, apart from the change-tracking resets in 4.9, 4.11, 4.13, 4.14.3 and 4.14.9.
When exactly one object has content, the output must be identical to today's.

Two consequences, both accepted:

- Today, when one object's cue ends on the same frame that another object's cue starts and the two carry an equal `change_id`, the new cue is skipped and the old one stays visible until something else changes.
  The rewrite, which also compares `render_index`, renders the new cue.
  This is a harmless fix.
- In the Picture in Picture composite, two cues far apart (a primary at the top and a secondary at the bottom) make the union bounding box, and so the YUV blend rectangle, cover most of the frame: measured on a Mac, about 3.2 ms per 4K frame instead of about 0.5 ms for one cue, with identical output.
  The implementation may instead blend only within each object's own mapped rectangle, computed from that object's parts as 4.14.7 computes the blend rectangle, provided every sample is identical to blending the union.
  Device check 44 measures this.

**4. No RPU can make libdovi abort the app.**
Unpatched libdovi 3.3.2 aborts the process on any panic, and several kinds of malformed RPU make it panic, both in FFmpeg's profile 7 conversion and in libplacebo, which mpv calls with every RPU hevcdec exports, for any Dolby Vision profile (5.13).
Today such an RPU ends the app. blurbery chose to fix this now, in two parts:

- FFmpeg keeps an exact guard for zero-filled or truncated profile 7 RPUs: one that, after its header, emulation-prevention bytes and trailing zero bytes are removed, holds 5 bytes or fewer is skipped as a parse failure without calling libdovi (5.6).
- Vivid's pipeline builds libdovi 3.3.2 from source with a Vivid-owned patch that makes every entry point FFmpeg and libplacebo use return an error instead of aborting, for any input (5.13).

So every RPU that libdovi cannot parse, convert or write is skipped.
On the conversion path the frame goes to VideoToolbox without it, after the stage and stripped warnings (5.6, 5.9).
On libplacebo's path, mpv takes nothing from it into the frame's HDR metadata, silently.
Every RPU on which today's libdovi does not abort, including every malformed RPU it rejects without aborting, is handled exactly as today, apart from the libdovi error text that 5.13 allows to change in a stage warning.

### 7.4 Differences already in Vivid's series and build

Vivid's existing series and pipeline already differ from today's engine in ways nothing in Vivid reads.
They are accepted; the clean patches neither add nor undo them:

| Difference | Effect |
| --- | --- |
| The AO has no `list_devs` on iOS and tvOS (mpv `0002`) | `audio-device-list` also lists the driver itself, as `avfoundation`: today it holds `auto` and `audiounit`, and with `0002` it holds `avfoundation` as well. Vivid never reads it and never sets `audio-device`, so the difference is harmless. |
| Version strings | FFmpeg reports `8.0.4` instead of today's `n8.0.1`, and mpv `v0.41.0` instead of `v0.41.0-dirty`. Vivid reads neither. |
| FFmpeg components | No `delogo` filter (GPL-only), and no `whip` muxer or `dtls`, `ffrtmpcrypt`, `rtmpe` and `rtmpte` protocols (they need OpenSSL). Vivid uses none of them. |
| Slices | arm64 only; the tvOS device slice is `tvos-arm64`, not arm64 plus arm64e. |
| libdovi linking | Resolved: FFmpeg has been given libdovi again since the Dolby Vision patch landed, and its libdovi references equal today's (8.4, 13.3). |
| The eleven libraries of 8.3 | Built from upstream source with Xcode 26.6 instead of today's older toolchain; the differences are accepted in 13.5. |

One later difference is not of this kind, because the app does read it.
The pipeline also enables FFmpeg's `alimiter` and `acompressor` filters, for Volume Boost's limiter and Night Mode; release `0.3.0` is the first with them, and earlier releases have neither.
The app asks the linked libavfilter which it has through `LucidAudioCapabilities` and names neither filter with an engine that lacks them; see the [player engine core](../cores/player-engine.md#filters-the-engine-has).

## 8. Build and CI provenance

### 8.1 Scope and who does the work

Vivid's engine pipeline (`engine/lucid.py`, `engine/pins.ini`, `engine/config/`, `engine/patches/`, `.github/workflows/lucid-engine.yml`, described in `docs/cores/lucid-engine-build.md`) already builds every slice from pinned upstream sources plus Vivid's series and checks the result.
Clean implementers may read and change it.
What this section asks for is the configuration and checks that must arrive with the new patches.

Retiring the old workflows and scripts that embed or extract the old engine's source (`.github/workflows/mpv-audio-driver.yml`, `scripts/tests/compressed-audio-recovery-tests.py`) needs someone who may read them: the dirty side or blurbery (11.2).

### 8.2 Series

Each library's `engine/patches/<library>/series` lists its patches in order, one line per patch with the patch's SHA-256 and file name.
The pipeline applies them in order with `patch -p1` and zero fuzz, refuses a patch whose hash differs, and fails if the files a series changes differ from the files its patches name.
Each new patch is written against the tree that the patches before it in the series produce, and is listed with its hash.
A new patch goes after the last patch that touches the same files, which need not be the end of the series: mpv's `0017`, `0018` and `0019` sit after `0016` and before `0020`.
Every prefix of a series must apply with no offsets and no fuzz.

The source series includes the library changes in section 13 and the removals in section 14.

| Library | In the series now | To add |
| --- | --- | --- |
| mpv `v0.41.0` | `0001` upstream `1388a45` (6.3); `0002` build for iOS and tvOS, including mpv's CoreFoundation string helpers since `546e11f` (2.11, 6.5); `0010` the E-AC-3 carrier rate (6.4); `0011` the output-chain wake (6.2); `0012` to `0016` the AO (section 3) and `0017` its stall supervision, the `compressed-hold` option, the scoped passthrough block and the queue's end-of-file accessor (3.4.16, 3.2.3, 6.8); `0018` the time-control line (3.4.15); `0019` the `audio-spdif` write that leaves the decoder as it is (6.9); `0020` to `0025` the VO (section 4), `0025` with its meson option and `vo.c` registration, `0026` the subtitle brightness (4.14.5, 4.14.9) and `0027` the single subtitle flush at a reset (4.13); `0040` the hardware decode error tolerance (6.1), `0050` the queued PCM refresh (6.10), `0051` the PCM output's restart and close (3.2.6, 3.3.1), `0052` the spdif packet that cannot be muxed (6.3) and `0053` the PCM output's waiting clock (3.3.3) | nothing |
| FFmpeg `n8.0.4` | `0001` Secure Transport without the private identity call (6.7); `0002` Metal-compatible VideoToolbox buffers (5.10); `0003` and `0004` two upstream HEVC memory fixes from `release/8.0`, newer than n8.0.4; `0010` the explicit sample size (5.5 item 3); `0011` the Dolby Vision VideoToolbox work (section 5); `0012` the hevcdec log levels (6.6) | nothing |
| libass `0.17.5` | `0001` upstream commit `057a5334`; `0002` upstream pull request #951 at `f96a521`; `0010` Vivid's own (13.4); `0011` Vivid's own, two memory fixes (13.4); `0012` Vivid's own, named instances of variable fonts (13.4) | nothing |
| dav1d `1.5.3` | empty | nothing |
| libdovi `3.3.2` | `0001`, the patch of 5.13, built from source (12.6) | nothing |
| uavs3d `1.2` | `0001` Vivid's own (13.5) | nothing |
| FreeType `2.15.0` | `0001` to `0015` upstream fixes to its variable font code and HVF driver; `0020` Vivid's own, the end of PingFang's weight axis ([build guide](../cores/lucid-engine-build.md#chinese-subtitles)) | nothing |
| FriBidi, HarfBuzz, libunibreak, libplacebo, uchardet | empty | nothing |

The split of the new work into patch files, and their order within the "to add" column, are the implementer's choice, as long as each applies with zero fuzz in series order.

### 8.3 Inputs and what is built

This section describes releases up to `0.3.0`, apart from FreeType's version, which is the current one.
Since `0.4.0` the pipeline builds 18 frameworks: the eleven of Vivid's own libraries and seven of the other libraries below, without Little CMS, MoltenVK, shaderc and libbluray (14.3).

- Sources come from the release archives pinned in `engine/pins.ini` (URL, version, embedded commit and SHA-256), and `lucid.py fetch` refuses a file whose hash differs.
  Every source tree is extracted fresh for each build; only the hash-checked downloads are cached between runs.
- Built from source for each of the four slices, with Xcode 26.6:
  - dav1d, libass, FFmpeg (seven libraries), libmpv and libdovi, at minimum OS 14.0 (libdovi's Rust standard library objects as 12.6 says), as eleven static frameworks (`Libdav1d`, `Libass`, `Libmpv`, `Libavcodec`, `Libavdevice`, `Libavfilter`, `Libavformat`, `Libavutil`, `Libswresample`, `Libswscale`, `Libdovi`);
  - the other eleven libraries in the table below, which today come from the previous third-party build of these libraries, at today's versions, options and per-library deployment targets (13.5), as ten more static frameworks (`Libfreetype`, `Libfribidi`, `Libharfbuzz`, `Libunibreak`, `lcms2`, `Libuavs3d`, `Libbluray`, `Libuchardet`, `Libshaderc_combined`, `Libplacebo`) and MoltenVK's bare static library, `libMoltenVK.a`, as today.
- No library comes as a prebuilt binary any more, apart from the Rust standard library inside libdovi, from the Rust project's pinned `rust-std` archives.

| Library | Version | Licence | Notes |
| --- | --- | --- | --- |
| FreeType, FriBidi, HarfBuzz, libunibreak | 2.15.0, 1.0.12, 8.1.1, 6.1 | FTL, LGPL-2.1-or-later, MIT, Zlib | libass dependencies; unpatched apart from FreeType (`0001` to `0015`, `0020`) |
| libplacebo | 7.351.0 | LGPL-2.1-or-later | mpv dependency, with its five submodules; requires libdovi; unpatched |
| Little CMS (lcms2) | 2.17 | MIT | unpatched |
| libdovi | 3.3.2 | MIT | used by libplacebo and by the profile 7 conversion (5.6); Vivid's patch (5.13, 12.6) |
| MoltenVK | 1.4.1 | Apache-2.0 (its parts include cereal, BSD-3-Clause, and Vulkan-Headers, Apache-2.0 or MIT) | linked because Vulkan stays enabled; unpatched |
| shaderc | 2025.5 | Apache-2.0 (glslang BSD-3-Clause and others; SPIRV-Headers MIT) | with glslang, SPIRV-Tools and SPIRV-Headers; unpatched |
| uavs3d | 1.2 | BSD-3-Clause | Vivid's patch `0001` (13.5) |
| libbluray | 1.4.0, with libudfread 1.2.0 | LGPL-2.1-or-later | Vivid's patch `0001` (13.5) |
| uchardet | 0.0.8 | LGPL-2.1-or-later (MPL-1.1, GPL-2.0-or-later or LGPL-2.1-or-later) | unpatched |

Nothing links OpenSSL any more: FFmpeg uses Secure Transport.

### 8.4 Configuration changes that land with the patches

All of these have landed (13.3); they stay listed as the record of what came with each patch.

- **With the VO patch:** add `-Dvo-avfoundation=enabled` to `engine/config/mpv-meson.txt`, and `vo-avfoundation` to `engine/config/expected-mpv-features.txt`.
  The VO uses Core Image (4.14.7), which `engine/config/app-link.txt` does not list, so add `CoreImage` there too, plus any other framework the symbol closure check (8.5) then reports; otherwise the closure and test-link checks fail.
- **With the Dolby Vision patch:** pass libdovi's include path and `-ldovi` to FFmpeg through its compiler and linker flags again (libdovi is already staged for libplacebo), and record those flags in the provenance report.
- **With the libdovi patch (5.13):** replace `[prebuilt:libdovi]` in `engine/pins.ini` with a source entry for the `libdovi-3.3.2` release archive of `quietvoid/dovi_tool` (URL, embedded commit `4fd2b2235c9f93582dd4a00e65ee34a07800afd7` and SHA-256), and add `engine/patches/libdovi/series` with the patch.
  Pin the Rust toolchain version and every crate dependency: use the lock file in the archive's `dolby_vision` folder, fetch each crate by checksum, and resolve nothing at build time.
  Build libdovi's C API as a static library for the four slices; if the pinned toolchain ships no standard library for the tvOS targets, build that from source with the same toolchain (the stable toolchain chosen ships one, 12.6).
  Keep the public header and the pkg-config name unchanged, and stage the result where the prebuilt was, so that libplacebo's pkg-config requirement and FFmpeg's flags find it.
  Record the source and patch hashes and the toolchain in the provenance report.
  Then bring the checks into line: the framework-set check expects `Libdovi` as an eleventh framework, libdovi leaves the prebuilt set that is staged and passed to the test link, and the fetch allowlist (`FETCH_ALLOWED` in `lucid.py`, enforced by `lucid.py check-allowlist`) gains the libdovi source project and the hosts the pinned Rust toolchain and crates come from, each still fetched only through `lucid.py` with its SHA-256.
- Nothing else in the configuration changes: the FFmpeg configure line, its expected components and switches, and the libass and dav1d options stay as they are.
  The libass series (13.4) and the configuration of the eleven libraries built from source (13.5) came later.

### 8.5 Checks the pipeline already makes

`lucid.py check` already verifies, for every slice:

- **Inputs and trees:** archive hashes and embedded commits match `pins.ini`; the applied patches match the series; each source tree was not changed by the build and equals a fresh extraction of the pristine archive with the series applied again.
- **Form:** exactly the frameworks built, 18 since release `0.4.0` (14.3; up to `0.3.0`, 21 and MoltenVK as a bare static library); arm64 only; the slice's platform and minimum OS (14.0 for Vivid's own libraries, each of the other libraries' own as today, 13.5); the Info.plist values and module maps; FFmpeg's header counts.
- **The other libraries of 8.3**, seven since release `0.4.0` (13.5): each against what today's build of it ships: form, minimum OS, Info.plist, module map and headers; defined global symbols by visibility; weak definitions and imports, with the recorded toolchain differences; pkg-config files; the configuration read back; and the per-library facts that decide output.
- **FFmpeg:** the configuration in `config.h` and the string `avformat_configuration()` returns both equal the configured arguments; they contain `--enable-securetransport` and none of `--enable-gpl`, `--enable-version3`, `--enable-openssl`, `--enable-nonfree` or `delogo`; every library's licence string is `LGPL version 2.1 or later`; the expected `CONFIG_*` switches are on or off, and `HAVE_SECITEMIMPORT` is 0; the enabled components and the filter registry symbols match exactly.
- **Symbols:** no OpenSSL symbols; no reference to `_SecIdentityCreate`; no `delogo` filter; `Libavformat` defines `_avformat_configuration`; `Libavcodec` references `_kCVPixelBufferMetalCompatibilityKey` and neither OpenGL compatibility key.
- **mpv:** the recorded meson options; `-Dgpl=false` and no `-Dgpl=true` in the binary; the feature list matches `expected-mpv-features.txt` exactly (so `coreaudio` is absent and `macos-11-3-features` and `macos-12-features` are present, 2.11); the binary contains the text of `0001`; client API version 2.5 with the four expected headers.
- **libass and dav1d:** versions 0.17.5 and API 7.0.0, both with their arm64 assembly.
- **Linkability** (since `ad498b4`, green on all four slices): a symbol closure in which every undefined symbol in every built archive is defined by another archive in the link set, by the compiler runtime, or by a public `.tbd` stub in the slice's SDK.
  Only `___dso_handle` and the Objective-C selector stubs (`_objc_msgSend$<selector>`), which the linker synthesises, are exempt, and compiler-runtime symbols count as defined.
  Every SDK symbol must come from a framework or library in `engine/config/app-link.txt`, following re-exports, or from libSystem or libobjc.
  Then a dead-stripped test link, without forced whole-archive loading, of a small C program that calls `mpv_create`, `mpv_initialize`, `mpv_terminate_destroy` and `avformat_configuration`, against the built frameworks and `app-link.txt`, at Vivid's own deployment targets (iOS 18.0, tvOS 26.0).
  A forced whole-archive link would not be a usable check: FFmpeg compiles its Vulkan helpers into three libraries, so such a link fails on duplicate symbols, as today's binaries do too.
  This is the check that would have caught the earlier `0002` link failure (2.11).
- **Notification name:** Libmpv contains the format `notification name: %s` (2.9).

Each check that looks at a binary first finds it (the framework-set check fails on a missing framework), and the uploads fail when files are missing.

### 8.6 Checks to add

All six are now in place: items 1 to 4 as per-slice checks, and items 5 and 6 as test steps and jobs of the pipeline (the video output tests once per run, in the `ios-arm64-simulator` job; the libdovi corpus in its own host job), all passing (13.3).

1. **All 28 frozen log formats** (25 up to release `0.3.0`; 3.4.16 adds two and the time-control line of 3.4.15 one).
   Every exact format string in the 2.9 table appears verbatim in every slice's Libmpv, searched together with its trailing newline (each format ends in one in the source, as mpv's log calls expect).
   For the standalone `falling back to PCM`, also require a NUL byte straight before it: four other frozen formats end with the same text, so without that anchor the check would still pass if the separate line were dropped or merged into the rejection line.
   Validate the check once against a slice that contains the AO, and once against a binary that lacks the standalone line, which it must reject.
2. **The remaining binary markers** of 2.10 in every slice's Libmpv: `manage-audio-session` followed by a NUL byte, `compressed-anchor-start` followed by a NUL byte, `compressed-lead`, and, since mpv patch `0017`, `compressed-hold` followed by a NUL byte.
   Also `max-lookahead` followed by a NUL byte in both tvOS slices and absent from both iOS slices (2.2).
3. **AO behaviour compiled in:** every slice's Libmpv references `_AVSampleBufferAudioRendererOutputConfigurationDidChangeNotification` and contains the selector names `setDelaysRateChangeUntilHasSufficientMediaData:` and `setSupportsMultichannelContent:error:`.
4. **libdovi re-enabled with the Dolby Vision patch:** every slice's `Libavcodec` has undefined references to `_dovi_parse_unspec62_nalu`, `_dovi_convert_rpu_with_mode` and `_dovi_write_unspec62_nalu`, and to `_kVTDecompressionPropertyKey_PropagatePerFrameHDRDisplayMetadata` and `_kVTDecompressionPropertyKey_GeneratePerFrameHDRDisplayMetadata` (pristine FFmpeg references none of them).
5. **Tests from the patched trees:** the audio and video tests of section 10 compile against the mpv tree the pipeline has just patched; the decoder tests of 9.4 (the libdovi guard vectors, the 24-byte configuration record tests and the profile 7 conversion test) compile against the patched FFmpeg tree; the libdovi tests (item 6) use the patched libdovi build.
   Each runs as a pipeline step on the build host and fails when no vector ran.
6. **libdovi never aborts** (5.13): the malformed-RPU corpus of 9.4 goes through every covered entry point of the patched libdovi, built from the same patched tree for the build host, in the order each caller uses them.
   The step fails on any abort or crash, on any vector that does not give its expected result, and when no vector ran.
   The unpatched build of the same pinned source runs the parity vectors alongside, and runs each abort-class entry in a separate process to show that it does abort there.

### 8.7 Install, package and the old workflows

> [!NOTE]
> **Status:** the app pins release `0.5.3` of `blurbery/lucid-engine`, with 18 static media frameworks and the separate dynamic `VDC` framework (14.3).
> The install script and the old audio-driver and experiment workflows have been removed, and `scripts/ci/check-engine-package-pin.py` checks the pin.
> The original packaging requirements below predate the smaller build in 14.3.

- The packaging job produces a `<Name>.xcframework.zip` for each of the 18 media frameworks and `VDC`, with `SHA256SUMS` (also the SwiftPM checksums) and provenance reports for the four slices and `VDC`.
  Artefacts are kept for 3 days.
- The Swift package that serves these builds is `blurbery/lucid-engine` (13.5).
  It must serve every framework the pipeline builds, `Libass` and `Libdav1d` included.
  If the install script is kept rather than retired, it must be updated for the pipeline's slice names and artefacts, install the same set, and its `verify` must check each installed binary against `SHA256SUMS` and the provenance reports.
- `scripts/release/use-patched-libmpv.sh` today expects the old artefact (`mpv-<platform>-audio-driver`, slices `ios-arm64` and `tvos-arm64_arm64e`) and searches the 30 newest successful runs of the old workflow.
  On `main` and `experiment/vivid-player-bridge` it replaces Libmpv alone; on `fix/lgpl-media-engine`, Libmpv and the seven FFmpeg frameworks (eight in all).
  It never replaces Libass or Libdav1d, so an install that followed its pattern would leave the app linking the third-party threaded libass and its dav1d, with no visible error.
- Wherever the app did not yet link the package (builds made before it moved to release `0.1.0`), simulator builds, the player-regression tests and the experiment tests run the old engine, which rejects `ao-avfoundation-manage-audio-session` on every load (a console line only) and manages the audio session itself.
  Simulator checks prove nothing about the rewrite there.
- The old audio-driver workflow and its harness are retired when the new AO lands, and `mpv-experiment.yml`'s checks move to the new package (its SwiftPM pin check then compares against the new package instead of the third-party one).

### 8.8 Switch-over notes

What changes for Vivid's other code when the app first links the pipeline's builds.
The app first linked them through release `0.1.0` and now links release `0.5.3`; the install script was removed rather than updated.

- **Install script.**
  `scripts/release/use-patched-libmpv.sh` must install every framework the pipeline builds (8.7), not Libmpv alone, and must use the pipeline's slice identifiers, `ios-arm64` (unchanged), `tvos-arm64` (instead of `tvos-arm64_arm64e`), `ios-arm64-simulator` and `tvos-arm64-simulator`, and the new package's artefact path instead of the previous third-party package's folder under `SourcePackages/artifacts/`.
  Its marker checks (2.10) pass only once the AO patch is in the series, because `first start recovery after` and `trace edge %s` come from the new AO.
- **Options.**
  Vivid's `ao-avfoundation-*` options, `audio-spdif` passthrough and the `avfoundation-*` video options work only once the AO and VO patches are in the series; before that, mpv rejects the options (a console line each) and the stock AO refuses spdif formats.
  Before the VO patch, `vo=avfoundation` is accepted but skipped as an unknown driver, because mpv does not check its video output list for unknown names; mpv then autoprobes its other outputs and plays with no picture.
  Before the AO patch, upstream's AO sets the session category and mode, activates the shared session, and deactivates it itself on teardown and after a failed `init`.
- **GPU context.**
  No iOS or tvOS build sets `gpu-context` today (1.7).
  The new engine rejects `gpu-context=moltenvk`; the bridge must not start setting it, and the engine must not accept it as a no-op.
  This has no effect with `vo=avfoundation`.
- **TLS.**
  `LucidTLS` works unchanged: the configuration string has `--enable-securetransport` and `avformat_configuration` is exported.

### 8.9 Licence notes to update

Done when the app moved to release `0.1.0`.
Update `THIRD_PARTY_NOTICES.md`, `iosApp/Resources/OpenSourceLicenses/README.txt` and `docs/cores/player-engine.md` once the app links the pipeline's builds: the engine patches are Vivid-owned LGPL-2.1-or-later (plus the upstream cherry-pick), libdovi is built from source with Vivid's patch under its MIT licence (unless blurbery decides otherwise, 11.2), libass carries two upstream changes and Vivid's ISC patch (13.4), dav1d is built unpatched, the eleven libraries of 8.3 are built from upstream source with their parts and licences, two of them with Vivid's own patches under their libraries' licences (13.5), and OpenSSL is gone.

## 9. Constants, parity hazards, tests and device checklist

### 9.1 Constants

**Audio output**

| What | Value |
| --- | --- |
| PCM read size per feed | `samplerate / 10` frames (100 ms) |
| PCM `ao->device_buffer` | 2 s of frames |
| PCM enqueued end at AO creation | 0 (−1 ns after an unbounded `start`, a bounded `reset` or a fresh sink) |
| Compressed read size | `samplerate / 10` carrier frames (100 ms), limited by the carry-over buffer's free room |
| Compressed `ao->device_buffer` | `compressed-buffer` seconds of carrier frames, truncated (default 2, range 0.5 to 2, Vivid AirPlay 1.25) |
| Compressed feed timer | first fire 50 ms after arming, period 50 ms, leeway 25 ms |
| Maximum reads per fill pass | 64 |
| Steady lead | `compressed-lead`, default 8 s, range 1 to 30 |
| Start-up lead (feed position at 0) | 2 × the steady lead (16 s by default) |
| Priming before rate 1 | fed duration of at least 1 s, or end of file |
| Prefetch reserve (both sinks) | 1 s |
| Backpressure (filling and anchoring) | the window's free space must be at least the whole carry-over buffer's size |
| Ordinary grace | `compressed-start-grace`, default 2 s, range 1 to 30, Vivid AirPlay 1 |
| Initial grace | the smaller of `compressed-first-start-grace` (default 2, range 0 to 30, Vivid AirPlay 0.25) and the ordinary grace |
| Anchor pacing | at least 100 ms between anchor reads |
| Start anchoring cap | fed duration below the start-up lead plus 4 s |
| Resume anchoring cap | less than 2 s after the unpause |
| Stall time after engagement (3.4.16) | the larger of 2 s and the ordinary grace, timed from the first comparison that shows a clock standing after one that showed a change or after an event; a rate-1 request after one stall time parked, and after another the fallback, when everything it needs is there. 2 s is the default grace and the resume anchoring cap: the longest the sink already treats as an ordinary wait |
| Delivered audio for a stall | the delivered duration (whole bursts in the contiguous prefix the loader responded with) at least 1 s past the last valid pacing clock reading: the amount that primes rate 1 at start-up |
| Delivery stretches past a gap | at most 8 remembered for an item; with no room the furthest is forgotten, which can only delay the stall watch |
| Coalescing of clock readings | 100 ms between evaluation starts. A closer reading that shows no change leaves the earlier reading in place unless there is a gap. Even a coalesced reading ends the still run if it differs by at least 1 ms |
| Comparison limit | 250 ms from the start of the previous comparison sample to the last getter's answer. A longer interval ends both runs. A new still run starts at that answer |
| Clock change for the stall watch | a difference from the earlier reading of at least 1 ms and at least a tenth of the host time between the two, forwards or backwards; it restarts the park. The 1 ms floor keeps a difference of microseconds between two readings taken close together from counting |
| Still clock | every reading less than 1 ms from the reading it is judged against, with no gap, for the stall time, on every clock that can be read: the evidence the fallback needs |
| Moving clock | 500 ms (ten feed intervals) of consecutive comparisons of one clock, each forward by at least half the host time between (half real time separates a playing clock from one that is not), with no gap: the only thing that ends the event wait |
| Longest gap between evaluations of one park | 1 s; feed steps come every 50 ms, so a longer gap means the sink was not running |
| Event window | 15 s, or the stall time plus 1 s when that is longer, so that its one rate-1 request can come due inside it; no fallback after any event (a route change, a hold, a time jump, mpv's `start`, unpause or `reset`, the start of a waiting status, engagement) until a clock has been seen moving. A window excludes holds through release, system and mpv pauses and gaps over 1 s between updates. Its remaining time and spent request survive a seek, including a pause before the replacement engages. The 15 s, the 500 ms, the tenth and the 100 ms and 250 ms are judgements, not measurements |
| Burst index | room for the start-up lead plus 5 s of bursts, and 64 more |
| Passthrough block (3.2.3) | one for each mpv instance and format, at most 8 in the process; armed when the output closes with its reload taken, then 5 s |
| History kept below the low-water mark | 2 MiB (2097152 bytes) |
| Stream window size | 2 MiB + 1 MiB + 2 × lead × 786432 bytes (15728640 at 8 s) |
| Carry-over buffer size | 100 ms of carrier bytes + 4 burst sizes |
| Lost-sync threshold | more than 3 burst sizes left after trimming (unreachable today) |
| IEC 61937 preamble | 0x72 0xF8 0x1F 0x4E; 8-byte header; data type = byte 4 & 0x7F; Pd = bytes 6 and 7, little-endian |
| Data types | AC-3 0x01, E-AC-3 0x15 |
| Burst sizes | AC-3 6144 bytes, E-AC-3 24576 bytes |
| Payload length | AC-3 Pd ÷ 8 rounded down, E-AC-3 Pd; at least 8, at most burst size − 8, both inclusive |
| Frames per burst at the codec rate | 1536 |
| AC-3 syncword after the byte swap | 0x0B 0x77 |
| E-AC-3 carrier rate | 4 × the codec rate (48000 assumed when unknown) |
| Synthetic content length | `INT32_MAX` (2147483647) |
| Loader errors | below the window: POSIX `ESPIPE`; past the write head: POSIX `ENOTSUP`; teardown: `NSURLErrorCancelled` |
| Compressed volume | mpv's value ÷ 100 onto the player's `volume` |
| tvOS PCM bound | none while `max-lookahead` is 0 (its default; range 0 to 10); otherwise the larger of `max-lookahead` (Vivid AirPlay 4) and `audio-buffer` (default 0.2) |
| tvOS PCM timer | fires at once when feeding turns on, then every 50 ms, leeway 5 ms; up to 4 reads per tick |
| PCM transport line cadence | every 2 s; every 250 ms inside the detail window; measured from mpv's clock origin after `init` and after a fresh sink |
| Heartbeat | the never-reset feed-step counter is a multiple of 100, or of 5 inside the detail window |
| Detail window | 8 s after each trace edge |
| Frames to nanoseconds | CoreMedia default rounding at a nanosecond timescale |
| Session calls | category Playback, mode MoviePlayback, multichannel YES from iOS and tvOS 15, activate with options 0, deactivate with `AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation` |
| Availability floors | delayed rate change off from iOS and tvOS 14.5; output-configuration notification and multichannel declaration from iOS and tvOS 15; `hasSufficientMediaDataForReliablePlaybackStart` from tvOS 14.5 |
| AO queue | serial, quality of service user-interactive |

**Video output**

| What | Value |
| --- | --- |
| Driver, option prefix and hardware-device driver name | `avfoundation` |
| `wid` "no layer" value | −1 (creation fails) |
| Queue lead | 128 ms default, range 0 to 1000; `vo_set_queue_params` requested future frames 1 |
| Default presentation mode | `host` on tvOS builds, `media` otherwise |
| Subtitle brightness | 100 percent default, range 0 to 100 |
| CMTime timescale for every sample and timebase time | 1,000,000,000 (nanoseconds) |
| Media seconds to nanoseconds | `pts` × 10⁹ plus 0.5 (minus 0.5 when negative) as one fused multiply-add, truncated towards zero; finite values outside the int64 range saturate (12.2) |
| Timebase reading | `CMTimeConvertScale` to nanoseconds with `kCMTimeRoundingMethod_Default`; not numeric reads as 0 |
| Servo projection | (target − now) × applied rate in double precision, truncated towards zero |
| Frame duration | display-synced `ideal_frame_duration` × 10⁹ truncated, when `ideal_frame_duration` is positive (a truncated 0 is unusable, 12.2); otherwise `vo_frame.duration` rounded to nearest, ties to even |
| Re-anchor threshold | phase error above 50 ms |
| Servo horizon *H*, integral time *Ti*, limit *L* | 2 s, 8 s, ±0.015 (on *P*, the integral and their sum) |
| Smallest rate change written | above 0.0001 × nominal (100 ppm) |
| Minimum time between rate writes | 200 ms (also measured from an anchor) |
| Largest integrated servo step | 500 ms |
| Estimator averaging window | 500 ms of frame duration |
| Accepted playback rate range | 0.05 to 8.0 |
| Nominal-rate change threshold | above 1% of nominal |
| Fast-path threshold and sample count | above 4%, 2 samples |
| Frame-duration step that restarts estimation | above max(250 µs, previous duration div 100) |
| Readiness give-up | 4 ms before the target, inclusive (a frame is dropped once now is at or past it); poll every 1 ms |
| Recovery throttle | 500 ms |
| Not-ready run reset gap and enqueue staleness | 500 ms each |
| Not-ready run that tries recovery | 3 or more, on every drop |
| Pacing summary window | 5 s |
| Maintenance interval | every 60 flips |
| Dirty-tracking idle age; tracked surfaces | 2 s; 4 |
| Pool minimum buffer count; maximum buffer age | 3; 1.0 s |
| Pool buffer attributes | Metal compatible, IOSurface-backed |
| Subtitle performance summary | at least 32 renders, or at least 1 render and 300 frames, and at teardown |
| Slow-render log | above 8 ms, at most once per second |
| Upload shifts | left 6 bits (10-bit), left 4 bits (12-bit) |
| libass blend divisor and bias | 65025, 32512 |
| BGRA blend divisor and bias | 255, 127 |
| *Kr*/*Kb* | BT.709 (default) 0.2126/0.0722; BT.2020 0.2627/0.0593; BT.601 0.299/0.114 |
| YUV blend *Yoff*/*Yrange*/*Ccentre*/*Crange* | 8-bit video 16/219/128/224; 8-bit full 0/255/128/255; 10-bit video 64/876/512/896; 10-bit full 0/1023/512/1023 |
| YUV composite arithmetic | double precision, with the fused multiply-adds and evaluation order of 4.14.7 |
| Host layer pixel size | max(1, truncated fused multiply-add of size × scale + 0.5) (2.5) |
| Blend rectangle slack | 1 pixel on each side |
| Dolby Vision attachment key | `DolbyVisionRPUData` |
| Formats | uploads `420v` and `x420`; subtitles `32BGRA`; Core Image composite output `64RGBAHalf` (`x420` and `xf20` sources only, 12.3) or `32BGRA` |

**Dolby Vision and FFmpeg**

| What | Value |
| --- | --- |
| Dolby Vision session codec type | `'dvh1'` (`kCMVideoCodecType_DolbyVisionHEVC`) |
| Configuration record | 24 bytes; bytes 5 to 23 zero; compression and reserved bits 0; presence flags 0 or 1; compatibility id 4 bits |
| Atom key | `dvvC` when the effective profile is above 7, else `dvcC` |
| Converted profile 7 record | profile 8, EL flag 0, compatibility id 1, other fields from the source |
| Profiles with a native session | 5, 7 (converted), 8, each needing the RPU and BL flags |
| HLG base | profile 8 with compatibility id 4 |
| RPU selection | NAL type 62 (`HEVC_NAL_UNSPEC62`) alone, more than 2 bytes escaped with header; libdovi's output begins `0x7C 0x01` |
| Enhancement-layer NAL type | 63 (`HEVC_NAL_UNSPEC63`) |
| libdovi guard (7.3) | at least 25 bytes, starting 0x7C 0x01 0x19 0x08 0x09, and 5 or fewer bytes left after removing the header, emulation-prevention bytes and trailing zeros |
| Sample NAL framing | 4-byte big-endian length prefix (pristine) |
| libdovi version and mode | 3.3.2, mode 2 ("To81") |
| libdovi build | 3.3.2 from source with Vivid's patch: errors instead of aborts in the ten entry points FFmpeg and libplacebo use (5.13) |
| Per-frame HDR metadata OS floors | propagate: iOS and tvOS 14; generate: iOS and tvOS 17 |
| `CVBufferCopyAttachments` floor | iOS and tvOS 15; no longer needed by section 5, whose frame output is pristine (5.7, 12.4) |
| Session retry trigger | any non-zero create status, `dvh1`, HDR-compatible base |
| hevcdec message levels (6.6) | `AV_LOG_VERBOSE` for both |
| Hardware decode error tolerance (6.1) | 2 keyframes, or 240 consecutive errors; not reset by flushes |
| Vivid `hwdec-software-fallback` | `yes`, which is 1 |

### 9.2 Parity hazards

**Audio**

- A1. mpv's clock must come from the item's timebase, with `currentTime` only as the fallback, and pacing must use the later of the two readings (3.4.8).
- A2. mpv's end time must be built from consumed carrier frames minus dropped duration, never from the fed duration (3.4.8); otherwise video shows small skips and holds.
- A3.
  Any data returned for an offset beyond the write head corrupts audio later in the title (3.4.4).
- A4.
  A default lead below 8 s brings back the periodic dropouts in tvOS E-AC-3 passthrough.
  The start-up target factor also sets the anchoring cap.
- A5.
  Rate 1 is requested without waiting for item readiness, and `automaticallyWaitsToMinimizeStalling` stays NO (3.4.3, 3.4.10).
- A6.
  `allowsExternalPlayback` must stay NO.
- A7.
  Each reset ends its item; the next start always makes a new one from byte 0 and time 0.
- A8.
  The passthrough block is per mpv instance and per format, armed only when the output closes with the fallback's reload taken, and cleared at the start of every PCM `init` of the same instance (3.2.3).
  Up to release `0.3.0` it was per format and process-wide.
- A9.
  Every level in 2.9 is frozen; the rejection's two lines stay separate; no unconsumed line may contain a fault substring.
- A10.
  With `manage-audio-session` off, no activation or deactivation at all, but still the multichannel declaration and the preferred channel count (3.2.4).
- A11.
  In passthrough, `init` must not change the rate, format or channels.
- A12.
  The E-AC-3 carrier change (6.4) and the AO's divide-by-4 must agree.
- A13.
  The prefetch guard (3.4.9) must be applied in both sinks, before mpv is asked for data.
  In the compressed sink that covers every ordinary read: the feed's and the anchor reads.
  The stall watch makes no read of its own (3.4.16), so there is no exception.
- A14.
  In compressed `start`, the end-of-file state is cleared before anything reads from mpv (3.4.12).
- A15.
  On bounded tvOS, nothing reaches the renderer while a fresh sink is pending, and notifications from a replaced renderer are ignored (3.3.3).
- A16.
  Rounding as in 3.4.8: per-burst durations rounded once and accumulated; the written duration converted from the frame total each time.
- A17.
  Both `HAVE_MACOS_*` feature groups must be on in the shipped slices (2.11, 8.5).
- A18.
  The heartbeat counter counts every feed step that runs, not only timer ticks, and not the steps that do nothing (3.4.15).
- A19.
  Initial-start mode survives resets before the first engagement and ends only at engagement.
- A20.
  Timer leeways are 25 ms (compressed) and 5 ms (tvOS PCM).
- A21.
  `max-lookahead` must not exist on iOS, and 0 means unbounded on tvOS whatever `audio-buffer` says.
- A22.
  The rate-1 time is set once per item and never moved by an unpause (3.4.3).
- A23.
  Lost sync and window overflow stay where 3.4.5 puts them, unreachable; garbage is discarded silently.
- A24.
  Burst tests run in the order type, length, completeness, and the AC-3 length rounds down (3.4.5).
- A25.
  Nothing beyond 3.4.3's list is configured on the player, asset, item or content-information request, and the item keeps AVFoundation's default automatically loaded keys (`duration`) (12.1).
- A26.
  Crossing 1x replaces the AO only on an AC-3 or E-AC-3 track.
  Except for the audio-only refresh in 6.10, on a decoded track the same AO carries on, with no `reset`, no fresh sink and no `start-fresh`: through mpv's decoder rebuild in releases up to `0.3.0`, and since mpv patch `0019` with no rebuild when the write meets the conditions of 6.9 (it still rebuilds, on the same AO, for a timeline, a threaded decoder or a queued write) (1.7, 3.1, 6.9).
- A27.
  A rejection ends the feed step before resume detection; only a fallback raised by a read in the same step leaves resume detection running (3.4.7).
- A28.
  The anchor pacing time starts at mpv's clock origin, the time 0, never at a minimum-value sentinel (3.4.3).

**Video**

- V1.
  The accepted format set (4.1) decides mpv's conversion chain and `video-out-params`.
- V2.
  `caps` 0 and the unimplemented hooks (2.6) keep `display-fps`, `vo-delayed-frame-count`, `frame-drop-count` and the filter chain as they are.
- V3.
  Hardware frames keep their decoder's tags; the VO never tags them from mpv's parameters (4.2).
- V4.
  Dolby Vision: the exact `DolbyVisionRPUData` key; repair only a missing transfer, after the pixel-aspect step, from the image's own parameters; primaries and matrix untouched (4.4).
- V5.
  Host mode uses mpv's target host time on a timebase seeded from `mp_time_ns()` at rate 1 and never anchors; media mode follows 4.8.2 exactly, including an anchor while paused storing a nominal rate of 0, read as 1.0 until the estimator adopts a rate.
- V6.
  In `flip_page`: subtitles rendered before the video sample is built; the timebase updated after the readiness wait; the subtitle sample enqueued just before the video sample with the same time; nothing enqueued on a drop.
- V7.
  Resets keep the picture and clear subtitles; teardown removes the picture (4.13, 4.16.5).
- V8.
  Recovery flushes both layers without removal, on main; a 500 ms throttle unless forced; forced after becoming active; lifted by a reset.
- V9.
  Only deadline drops count, one each; subtitle drops do not.
- V10.
  The synchronous and asynchronous main-thread hops are exactly those of 4.16.6.
- V11.
  Resize observation: `bounds` and `contentsScale` only, equal values filtered, ignored while compositing; a real resize with the separate layer flushes the subtitle layer, resyncs it and requests a redraw.
- V12.
  The subtitle layer goes on top of the parent's sublayers, one `zPosition` above the host, copies the host's `frame`, uses resize gravity, is clear and non-opaque, and shares the timebase.
- V13.
  Picture in Picture composites keep the coded size, blend each displayed image exactly once, and carry the decoder buffer's attachments (7.3).
- V14.
  Software uploads always use the video-range format codes.
- V15.
  No redraw on a composite-mode switch: turning compositing on while paused shows no subtitle until the next frame or redraw; turning it off while paused leaves the last composited sample, with its burned-in cue, on screen until then.
  Switching compositing off writes no buffer: the kept rows go back into a composited decoder buffer only immediately before that same buffer is presented again, and are released unwritten when a different buffer is presented or at teardown.
  A same-buffer redraw with compositing on builds the composite away from the buffer and writes only the rows that change (4.14.9, 13.1).
- V16.
  In host mode on tvOS, up to 128 ms of handed-over frames still show after a pause.
- V17.
  The presentation mode is fixed per VO at creation; a VO created again after `vid=auto` reads the option then.
- V18.
  The scale fallback is `UIScreen.main.scale`, not `nativeScale`.
- V19.
  A frame-space composite that changes the frame's size is discarded.
- V20.
  Pools: IOSurface-backed, Metal-compatible, minimum 3, maximum age 1 s, excess flushed every 60 flips.
- V21.
  The VO keeps its own reference to the host layer.
- V22.
  The picture is never re-rendered for zoom, pan or scale options, and the host layer's geometry, transform and dynamic-range properties are never touched.
- V23.
  All subtitle objects are drawn, in mpv's order, into one canvas; one object alone gives today's output exactly (7.3).
- V24.
  Subtitle buffers and samples carry no attachments; CoreGraphics drawing sets no interpolation and leaves the context's defaults (4.14.5).
- V25.
  "Clearing the subtitle cache" never flushes a layer, and `VOCTRL_VO_OPTS_CHANGED` and `VOCTRL_SET_PANSCAN` never flush (4.14.4).
- V26.
  The canvas recompute after a sync re-reads the host geometry inside `flip_page` (4.14.3).
- V27.
  A rate estimate is used only by the frame that produced it (4.8.3).
- V28.
  Recovery is tried on every drop while the run is 3 or more.
  The run goes back to 0 only through a recovery that runs, a ready renderer, a drop more than 500 ms after the previous one, or `VOCTRL_RESET` (4.10).
- V29.
  The YUV composite uses the fused multiply-adds and evaluation order of 4.14.7, and the host pixel size the fused rounding of 2.5, written out explicitly rather than left to the compiler.
- V30.
  Subtitle objects come from `osd_render`, kept until drawing is done; `osd_draw` is never used (4.14.4).

**Dolby Vision, FFmpeg and build**

- D1.
  The Enable-hardware key, never Require, for Dolby Vision sessions.
- D2.
  The compression field is always written as 0.
- D3.
  Every profile 8 compatibility id except 4 is tagged PQ and BT.2020, including 2 and 0, in the session's colour extensions (5.2).
  Keep this.
  Frame tags follow 5.7 (12.4).
- D4.
  `dvcC` or `dvvC` follows the effective profile (converted 7 uses `dvvC`).
- D5.
  The plain HEVC retry is only for an HDR-compatible base; profile 5 goes to software.
- D6.
  Per-frame Dolby Vision steps follow the live session (5.5), except the profile 7 NAL filter, which follows the stream.
- D7.
  The conversion is libdovi 3.3.2's mode 2; upgrading libdovi changes behaviour and needs device testing.
  Vivid's patch must leave every input that does not abort today unchanged, apart from the error texts 5.13 allows to change and the header case of 12.5, which neither caller reaches.
- D8.
  Frame side data stays the unconverted profile 7 RPU.
- D9.
  Every type-62 NAL in the packet is forwarded; a failed RPU drops only itself.
- D10.
  The explicit sample size applies to every codec.
- D11.
  Replaced (12.4): every VideoToolbox frame, `dvh1` included, gets FFmpeg's own attachment setter at frame output, at every decoder thread count; test at 4 threads as well as 1.
- D12.
  Replaced (12.4): nothing Dolby Vision specific happens at frame output, so no colour tag or colour space is filled in there.
- D13.
  Decisions use the stream-level record, never per-packet side data.
- D14.
  A record smaller than the public struct is absent.
- D15.
  No `dolby-vision-compatibility-id` anywhere; `dolby-vision-profile` stays the container value.
- D16.
  The FFmpeg log levels and the warning count per failed RPU (5.9, 6.6).
- D17.
  The keyframe counter counts at packet acceptance, before that packet's error, only during a run; neither counter is reset by a flush; probing still fails over at once.
- D18.
  Metal-compatible VideoToolbox buffers and no OpenGL keys (5.10).
- D19. libass carries upstream commit `057a5334`, upstream pull request #951 and Vivid's patch `0010`, so static events report no change and repeat no font search, as today (13.4).
  It still renders on one thread, where today's library renders on every CPU, so heavy animated typesetting may drop frames; device check 46 decides (9.5, 13.4).
- D20.
  Patches apply with zero fuzz on top of the existing series (8.2).
- D21. libdovi flags and checks return with the Dolby Vision patch (8.4, 8.6).
- D22.
  Session property failures stay non-fatal and OS-gated.
- D23.
  FFmpeg's libdovi guard skips exactly the zero-filled or truncated profile 7 class of 5.6, and nothing else; every other RPU goes to libdovi.
- D24.
  Vivid's libdovi patch: no abort in the ten covered entry points for any input, single-line error texts without fault substrings, counts from the RPU checked before memory is reserved for them, and never a null display-management result after a header that says the data is present, because libplacebo does not check it (5.13).

### 9.3 Audio test vectors

These state, as behaviour, everything Vivid's old native harness checked, plus cases the audits found missing.
Every vector is required, including those for behaviour that came from Vivid's old audio-driver patch (3.6).
They assume a controllable host clock, compressed clock and feed position, a fake mpv queue depth and stubbed player calls (section 10).
Unless a case says otherwise: playing, an item exists, no fallback requested, steady lead 8 s (start-up lead 16 s), ordinary grace 2 s, initial grace 2 s, initial-start mode off, item ready, compressed clock 0. A tick (t, f) sets the host time to t seconds and the fed duration to f seconds and runs one supervision evaluation; (t, f, c) also sets the compressed clock to c. Each case lists every tick from a new item.

#### 9.3.1 Supervision

**Priming**

| Case | Ticks and set-up | Expected |
| --- | --- | --- |
| P1 | (0, 0.4), (6, 0.9) | rate never requested; no seek; no fallback |
| P2 | (0, 0.4), (6, 0.9), (7, 1) | rate requested once; deadline 9 |
| P3 | end of file reached; (3, 0.3) | rate requested once; deadline 5 |
| P4 | paused; (30, 5) | nothing |
| P5 | no item; (30, 5) | nothing |
| P6 | fallback already requested; (30, 5) | nothing |
| P7 | ordinary grace 3; (0, 1), (1, 16) | rate requested once; deadline 3 after both ticks |

**Engagement**

| Case | Ticks and set-up | Expected |
| --- | --- | --- |
| E1 | (0, 1), (1.5, 3, 1 ns) | no seek; deadline cleared; engaged line with 1.500 s, seeked 0 |
| E2 | ordinary grace 3; (0, 1), (2, 16), (2.5, 16, 0.1) | no seek; deadline cleared |
| E3 | (5, 1), (7, 2), (8, 3, 0.2), (20, 3, 0) | one seek at 7; deadline cleared at 8 with engaged line 3.000 s, seeked 1; nothing at 20 |
| E4 | (0, 1); pause at 0.5; unpause at 1.0; (2.5, 2, 0.1) | deadline 3.0 after the unpause; engaged line with 2.500 s |

**Recovery seek**

| Case | Ticks and set-up | Expected |
| --- | --- | --- |
| R1 | (0, 1), (1, 2), (2, 4) | deadline still 2 after (1, 2); one seek at 2 |
| R2 | ordinary grace 3; (0, 1), (3, 16) | one seek at 3 |
| R3 | (0, 1), (2, 1); reset and new item; (5, 1), (7, 1) | one seek on each item |
| R4 | any case above that seeks | per seek: exactly one seek to time zero with no completion handler, and rate 1 requested again (two requests for that item); no player or item call other than these and the status and clock reads |

**Slow source after the seek**

| Case | Ticks | Expected |
| --- | --- | --- |
| W1 | (0, 1), (2, 2), (3, 5), (4.5, 7), (6, 9), (7.9, 9), (8, 9) | seek at 2 (deadline 4); deadlines 5, 6.5 and 8 after the next three ticks; nothing at 7.9; fallback at 8 |
| W2 | (0, 1), (2, 1), (2.05, 1), (4, 1), (4.05, 1) | seek at 2 (deadline 4); deadline 4.05 after (2.05, 1); no fallback at 4; fallback at 4.05 |
| W3 | (0, 1), (2, 16), (4, 16) | seek at 2; fallback at 4 |

**Fallback**

| Case | Ticks | Expected |
| --- | --- | --- |
| F1 | (0, 1), (2, 1), (3, 1), (5, 1), (9, 1) | seek at 2; deadline 5 after (3, 1); fallback at 5; still exactly one fallback request at 9; the passthrough block is set for the format and the player's rate set to 0 |

**Initial-start mode** (ordinary grace 1, initial grace 0.25, initial-start mode on, unless stated)

| Case | Ticks and set-up | Expected |
| --- | --- | --- |
| I1 | (0, 1), (0.2, 2), (0.25, 2) | deadline 0.25; no seek at 0.2; at 0.25 the line `first start recovery after 0.250 s`, then the warning, then one seek |
| I2 | item not ready; (0, 1), (0.6, 2); item becomes ready; (0.65, 2) | no seek at 0.6; one seek at 0.65 |
| I3 | item never ready; (0, 1), (1, 2) | one seek at 1 |
| I4 | initial-start mode off; (0, 1) | deadline 1 |
| I5 | initial grace option 3; (0, 1) | deadline 1 |
| I6 | (0, 1), (0.1, 2, 0.1); reset and new item; (5, 1) | no seek; mode ends at 0.1; the new item's deadline is 6 |
| I7 | (0, 1); pause at 0.1; unpause at 0.2; (0.3, 2), (1.2, 2) | deadline 1.2 after the unpause; no seek at 0.3; at 1.2 the first-start line (1.200 s) and one seek |
| I8 | (0, 1); reset and new item; (10, 1) | deadline 10.25 |

#### 9.3.2 Start anchoring eligibility

All rows: rate 1 requested, no fallback, window space sufficient, start-up lead 16 s, unless the row says otherwise.

| Since last anchor | Fed duration | Clock | End of file | Option | Eligible |
| --- | --- | --- | --- | --- | --- |
| 0.25 s | 10 | 0 | no | on | yes |
| 0.1 s | 19.5 | 0 | no | on | yes |
| 0.1 s − 1 ns | 12 | 0 | no | on | no |
| 1 s | 20 | 0 | no | on | no |
| 1 s | 20 s − 1 ns | 0 | no | on | yes |
| 1 s | 12 | 1 ns | no | on | no |
| 1 s | 12 | 0 | yes | on | no |
| 1 s | 12 | 0 | no | off | no |
| 1 s | 3, rate 1 not requested | 0 | no | on | no |
| 1 s | 12, fallback requested | 0 | no | on | no |
| 1 s | 12, window space below the carry-over size | 0 | no | on | no |
| none since rate 1 was requested (pacing time at mpv's clock origin), host time 30 s | 12 | 0 | no | on | yes |

The feed-step vector requests rate 1 at 29 s with 19.5 s fed and start anchoring on.
Steps at 29.9 s and 30 s give two anchors in all, with one read in the second step and pacing time 30 s.

#### 9.3.3 Resume detection and anchoring

All rows: a resume is pending and the option is on, unless the row says otherwise.
An "anchor read" outcome assumes mpv's queue holds at least one 100 ms request, so the prefetch guard (3.4.9) lets the read through.

| Since unpause | Since last anchor | Clock now, clock at unpause | End of file | Outcome |
| --- | --- | --- | --- | --- |
| 0.7 s | 0.3 s | 30, 30 | no | anchor read |
| 0.7 s | 0.3 s | 29.5, 30 | no | anchor read |
| 0.7 s | 0.3 s | 0, 0 | no | anchor read |
| 0.7 s | 0.3 s | 30 + 1 ns, 30 | no | resumed line; resume ends; no read |
| 2 s − 1 ns | 0.3 s | 30, 30 | no | anchor read |
| 2 s | 0.3 s | 30, 30 | no | no read |
| 0.7 s | 0.1 s − 1 ns | 30, 30 | no | no read |
| 0.7 s | 0.3 s | 30, 30 | yes | no read |
| 0.7 s | 0.3 s | 30, 30 | no; option off | no read |
| 0.7 s | 0.3 s | 31, 30 | no; option off | resumed line; resume ends |
| no pending resume | | | | nothing |
| 0.7 s | 0.3 s | 31, 30 | no; a read earlier in the step requested a fallback | resumed line; resume ends; no read, no serving, no supervision |
| 0.7 s | 0.3 s | 31, 30 | no; the item status is failed | the rejection line and the `falling back to PCM` line, one fallback; no resumed line, and the resume stays pending; no read, no serving, no supervision |
| 0 (the feed step at the end of the unpause) | none since the unpause (pacing time at mpv's clock origin), host time 30 s | 30, 30 | no | anchor read |

#### 9.3.4 Prefetch guard, compressed sink (planned read 4800 frames)

| Queued frames | Fed duration | Feed position | Read skipped |
| --- | --- | --- | --- |
| 0 | 3 s | 0 | yes |
| 4799 | 3 s | 0 | yes |
| 4800 | 3 s | 0 | no |
| 0 | 3 s | 2 s | yes |
| 0 | 3 s | 2 s + 1 ns | no |
| 0 | 3 s | 3 s | no |
| 0 | 0 | 0 | no |
| 100 | 12 s | 0 | yes |

#### 9.3.5 Prefetch guard, bounded tvOS PCM (request 4800 frames)

| Queued frames | Ahead | Read skipped |
| --- | --- | --- |
| 0 | 0 | no |
| 0 | 3 s | yes |
| 4799 | 1 s | yes |
| 4800 | 1 s | no |
| 0 | 1 s − 1 ns | no |
| 0 | −0.5 s | no |

#### 9.3.6 Bounded tvOS PCM

**Feed condition (bound 4 s; mpv's queue holds at least one 100 ms request, so the prefetch guard lets reads through):**

| Ahead | Renderer ready | Feeding | A read is attempted |
| --- | --- | --- | --- |
| −0.5 s | yes | on | yes |
| 2 s | yes | on | yes |
| 4 s − 1 ns | yes | on | yes |
| 4 s | yes | on | no |
| 0 | no | on | no |
| 0 | yes | off | no |
| −0.5 s | no | off | no |

In the PCM feed, the bound and the prefetch guard are both checked before any `ao_read_data` call; in the compressed sink, the prefetch guard is checked before `ao_read_data`.

**Mode selection at `init`:**

| `max-lookahead` | `audio-buffer` | Result |
| --- | --- | --- |
| 0 (default) | 0.2 | unbounded: readiness callbacks, no timer, no prefetch guard, no fresh sink, no `pcm:` line, no `start`, `pause` or `resume` trace edges |
| 0 | 5 | unbounded, as above |
| 4 | 0.2 | bounded, bound 4 s |
| 0.1 | 0.2 | bounded, bound 0.2 s |
| 4, timer creation fails | 0.2 | one warning, then unbounded |

The five mode cases above run on the host.
On iOS the sink is unbounded and setting the absent option fails with "option not found".
The slice check looks for the absence of `max-lookahead` in Libmpv.

**Fresh sink:**

- With the old renderer at volume 0.6 and muted, a replacement leaves the new renderer at volume 0.6 and muted, the enqueued end −1, the transport-line time back at mpv's clock origin (so the next tick with feeding on logs), the pending mark clear, and delayed rate change off on the new synchroniser.
  A later replacement after volume 1.0 and unmuted carries 1.0 and unmuted.
- `WasFlushedAutomatically`, and on tvOS 15 and later `OutputConfigurationDidChange`, from the new renderer reach the restart handling; the same notifications from the old renderer do not.
- Renderer creation fails: exactly one reload request; the old renderer stays installed; the replacement stays pending.
  The same when only the synchroniser cannot be created.
- With a replacement pending: `set_pause(true)` and `set_pause(false)` change nothing and log nothing; a restart notification from the current renderer logs its `notification name: ` line (and the flush-time line when the user info has a flush time) and nothing else.
- With mpv's clock more than 2 s past its origin, the first tick with feeding on after `init` logs the `pcm:` line at once, with `fed 0.000`.
- On iOS and tvOS, bounded or not, a restart notification's `notification name: ` line carries the notification's full name (for example `AVSampleBufferAudioRendererWasFlushedAutomaticallyNotification`).

**Bounded ticks:**

- The transport line appears at 100 s and 100.25 s in the detail window, skipping 100.249 s, then at 110 s and 112 s, skipping 111 s.
- A failed renderer logs the transport line and a warning, stops feeding and requests one reload without a read.
- End of file stops feeding and streaming but keeps the renderer and enqueued end for the next ordinary start.
- With a 4 s bound, a tick reads four times from empty and once with 3.95 s ahead, leaving no live buffers.

**Waiting clock (mpv `0053`, 3.3.3):**

- A start with nothing queued, at the beginning and after a reset, leaves the synchroniser at rate 0 through a read that returns no audio; the first buffer sets rate 1.
- A pause and an unpause while the clock waits leave it at rate 0 until the first buffer; after that an unpause sets rate 1 at once.
- An end of file without audio sets rate 1, and a clock that is already running is left alone.

**Restart notifications (mpv `0051`, 3.3.1), bounded and unbounded:**

- While paused, a notification resets the output and asks for no data, and the unpause starts it again.
- Before the first `start`, after a `reset` and at the end of the stream, a notification restarts nothing; a later `start` or unpause makes the output follow notifications again.

#### 9.3.7 Audio session ownership

- `manage-audio-session` off: repeated `init` and `uninit` calls on several AO instances, including `init` calls that fail, make no category, mode or activation call.
- `manage-audio-session` off, a 6-channel PCM `init` with a maximum of 8 output channels: no category or mode, no activation, multichannel content declared, preferred output channel count 6. With a maximum of 2: preferred count 2.
- Stereo PCM requests two channels without declaring multichannel content.
- E-AC-3 declares multichannel content and logs the route once without requesting a preferred channel count.
- An spdif `init` with `accept-compressed` off makes no session call at all.
- `manage-audio-session` on: activation calls `setActive:YES` with options 0; deactivation calls `setActive:NO` with `AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation`; both the `init` error path and `uninit` deactivate; the option defaults to on.
- A PCM open clears both passthrough blocks for its owner even if opening the sink fails.

#### 9.3.8 End of file and restart

- With the end-of-file state set and rate 1 already requested, `start` logs `resuming compressed feed after audio EOF`, clears the state before its feed step, keeps the item and the stream offsets, requests rate 1 again, and the feed step reads from mpv.
- A first read that reports end of file stops filling and streaming, still serves the loader once and primes one rate-1 request.

#### 9.3.9 Unwrapping

| Input (one read) | Expected |
| --- | --- |
| Valid AC-3 bursts separated by zero padding | every payload reaches the window byte-swapped; the fed duration grows by one burst period per burst |
| E-AC-3 stream with a preamble of data type 0x01 | one `skipping unexpected IEC 61937 data type 0x1` warning; scanning resumes one byte after the preamble start |
| E-AC-3 stream with a type 0x02 preamble claiming 2000 bytes and a valid burst immediately after its eight bytes | one warning and the valid 100-byte payload reaches the window |
| AC-3 preamble with byte 4 = 0x81 | accepted as data type 0x01 |
| AC-3 Pd 100 (bits) | 12-byte payload (rounded down) |
| AC-3 Pd 76 | 9-byte payload: one `discarding burst with odd payload length` warning, one burst period dropped |
| AC-3 Pd 63 | 7 bytes: one `skipping burst with invalid payload length 7` warning, scan resumes one byte on |
| AC-3 Pd 64, 49088 | 8 and 6136 bytes: accepted |
| AC-3 Pd 49096 | 6137 bytes: invalid-length warning |
| E-AC-3 Pd 24568, 24569 | accepted; invalid-length warning |
| E-AC-3 Pd 9 | odd-length warning; one burst period dropped; scanning resumes 18 bytes after the preamble start |
| A preamble with the wrong data type and an out-of-range length | only the data-type warning |
| A valid preamble whose payload is not yet complete | no warning; kept from the preamble on for the next read |
| A burst split across two reads | appended once, complete, after the second read |
| A payload whose swapped start is not 0x0B 0x77 | one `discarding burst without syncframe` warning; one burst period dropped |
| 19200 bytes (one 100 ms AC-3 read at 48 kHz) of bytes with no preamble | no warning, no fallback, the last 7 bytes kept |
| AC-3 payload of 100 bytes with the window limited to 50 bytes | fallback with just the error `elementary stream window overflow; falling back to PCM` |

#### 9.3.10 Stall supervision after engagement

Unless a case says otherwise: the preamble of 9.3, then rate 1 requested at 0 s and engagement at 0.5 s with the timebase at 0.3 s, valid, and the item time not readable; then the clock plays with the host clock, one evaluation every 50 ms, until it reads 1 s at 1.2 s, so that the watch has seen it moving and the event wait every `start` begins with is over; then evaluations at 1.25 s and 1.3 s with the clock unchanged, the second of which is the first comparison to show it standing and the one the park is timed from; after that, one supervision evaluation every 50 ms, with the clock either moving with the host clock or parked, the fed duration 8 s ahead of it and all of it delivered; mpv's queue full and not at an end of file; time control paused; no hold, no system pause, no event wait.
A case marked "not seen moving" begins instead with engagement at 0.5 s with the clock at 1 s, standing from then on: the park is timed from the evaluation at 0.6 s, and the event wait is still on.
A case whose set-up begins "feed steps" runs whole feed steps (3.4.7), every 50 ms, with mpv's queue full and a loader request to the end of the stream that takes everything written, unless the case says otherwise.
"Nothing" means no rate request, no seek, no rate 0, no reload, no fallback and no log line.
"Request at 2 s, fallback at 4 s" are measured from the evaluation the park is timed from, and mean neither comes one evaluation (50 ms) earlier.
A park that follows movement is timed from the first comparison that shows the clock standing, which is one to three evaluations after the last one that saw it move.
For a route change just after an evaluation, the first sample comes 50 ms later and the first standing comparison 100 ms after that.
Engagement itself supplies the first sample.
An unpause, a restart of an already playing item, release of a hold or the end of a window can time the park directly (3.4.16).
The cases are in the order of `engine/tests/ao_avfoundation_vectors.c`, and each row's case is the vector whose title begins with that name; the six rows named "Feed steps" are the vectors whose titles begin `feed steps:`.

| Case | Set-up | Expected |
| --- | --- | --- |
| S1 | parked | nothing for 1.95 s; at 2 s one rate-1 request and the warning with `1.000s`, `delivered 9.000s`, `fed 9.000s`, `time control 0, waiting reason 0`; another 300 ms parked and then 30 s moving with no further action |
| S2 | parked 2 s, moving 5 s, parked 2 s, moving 5 s | a request at the end of each park, two in all; no fallback |
| S3 | parked for good | request at 2 s, fallback at 4 s: the warning, then the error, one reload, the E-AC-3 block recorded for this mpv instance and the AC-3 block not, rate 0 once, the feed timer idled; nothing more in the next 60 s |
| S4 | parked 1 s, then paused for 60 s | nothing |
| S5 | parked 1.9 s, paused 20 s, unpaused; parked 12 s; 1 s of play; parked | the unpause's own rate-1 request, with the event wait on; one request 2 s after the unpause, and no fallback and no error line in 10 s more; the play ends the wait; then request at 2 s and fallback at 4 s |
| S5b | parked 1.9 s, paused 0.2 s, unpaused, still parked; and parked 1.9 s, then `start` with no reset, still parked | the unpause's or the `start`'s own rate-1 request and no stall line; then one request 2 s after it |
| S6 | end of file, parked 62 s with 8 s delivered; and end of file with nothing delivered past the clock | request at 2 s, one in all, no fallback; and nothing |
| S6b | mpv's queue one frame short of a read; parked 62 s; then a whole read queued | request at 2 s, one in all, no fallback while short; the fallback at the first evaluation with a whole read queued |
| S6c | mpv's queue holds 500 ms and ends with an end of file, which the sink has not read; parked for good, with a read from mpv set to meet the end of file. And: the queue stops ending with the end of file 1 s after the request (a following file's audio, gapless) | request at 2 s, one in all; in 60 s more no read from mpv, no end-of-file state, no stop of streaming, no reload, no fallback and no other line. And: the fallback 2 s after the request, with no read |
| S6e | as S6c up to the request, then each of: a route change, parked 60 s, 1 s of play; time control playing for 60 s, then paused for 60 s; the hold for 10 s, then cleared, parked 60 s; the clock gains 20 ms in one evaluation 1 s after the request, and stands for 60 s. And: 1 s of play after the request, then parked 62 s. And: the queue stops ending with the end of file (the next title's audio), 5 s of play, the queue ends with an end of file again, and the tail parks for 62 s | one request in all in each, no read and no fallback: after the route change, and the play ends the event wait; while the player reports playing and after it stops; after the hold, with the event wait on; after the 20 ms, which is a change, so the park is timed again and has no request of its own, while the stream's one request stands. And: the clock was seen moving, so the park after it gets its own request at 2 s, two in all, and no fallback. And: the play clears the first tail's request, and the second tail gets its own at 2 s, one, with no read and no fallback |
| S6f | as S6c up to the request; then the clock plays for 50, 150, 250, 350 or 450 ms and stands; 2.5 s later the queue stops ending with the end of file (a following file's audio), still parked. And: the same with 100 ms of play, and then the queue ending with an end of file again | the play times the park again and leaves the stream's request standing; no second request in the 2.5 s; at the first evaluation after the stream goes on, the park's own request, with a second warning and no fallback; the fallback 2 s after that request and not 50 ms earlier, in all five. And, when the stream then ends again a second after that request and the clock stirs for 100 ms: the first end's request no longer stands, so the park at the second end gets one request, and no fallback in 60 s more |
| S6d | end of file, one route change, parked 50 s, hold for 5 s, parked 50 s more; and the same 50 s with the end of file only queued | one request in all, across the event windows and the hold; no fallback |
| S7 | parked 60 s at the delivered duration, then 60 s with 1 s − 1 ns delivered past the clock | nothing |
| S8 | parked 60 s with 0.2 s delivered past the clock, then the delivered offset grows to give exactly 1 s | one request 2 s after the offset grows (row 3), 2.05 s after the last evaluation below 1 s |
| S9 | parked 3 s (request made), then `reset` and `start`; the new item's clock stays at 0 for 1.9 s, engages, then parks | the watch's state is cleared; the new item gets rate 1 once when primed, no seek and no fallback before it engages; its own request 2 s into its park |
| S9b | half an hour into the process, a route change, parked 2.15 s to the request and 1 s more, then a seek (`reset`, `start`). The new item engages and parks | the output keeps the window and its last update time across the seek. By 19 s after the route change there have been two watch requests and no fallback |
| S9c | route change, parked 3 s, seek, 200 ms of start-up, pause 60 s before engagement, resume and park | still one request at 5.4 s of active time, the second at 17 s |
| S10 | parked 3 s (request made), then `reset` and the AO is closed, as a speed change away from 1x does; a new AO plays 30 s and parks 1.95 s | the old AO never falls back and leaves no block; the new AO: nothing |
| S11 | parked; evaluations 1 s + 1 ns apart ten times, then at 600 s and 3600 s; then at 3601 s and 3602 s | nothing until 3602 s, which is 2 s of evaluations no more than 1 s apart; then one request |
| S12 | ordinary grace 5; parked | request at 5 s, fallback at 10 s |
| S13 | ordinary grace 1, initial grace 0.25; parked | request at 2 s, fallback at 4 s |
| S14 | the clock gains 1 ns per evaluation; and the clock loses 1 ns per evaluation | parked and still, in both: nothing before 2 s, the request at 2 s, no fallback before 4 s, the fallback at 4 s |
| S14b | the clock gains 13 ms per evaluation for 20 s (0.26 of real time), or 6 ms (0.12); gains 4 ms per evaluation (0.08) for 62 s; after a request, gains 49 ms in one evaluation and stands; after a request, gains 4 ms in one evaluation and stands | nothing: a change at every comparison; the request at 2 s and nothing after it, because the clock has not changed and is not still; the 49 ms is a change: the park is timed again from the first comparison that shows the clock standing, with a second request 2 s later and the fallback 2 s after that; the 4 ms is not a change, so there is no second request, but it ends the still run: the fallback 2 s after the comparison that showed it, not 50 ms earlier |
| S14c | parked 2 s (request made); an evaluation 2 microseconds after the last, with the clock 1 microsecond on; then standing | not a change, and the request stands; no fallback 50 ms before it is due, and the fallback 2 s after the request |
| S15 | Vivid's AirPlay options (ordinary grace 1, initial grace 0.25, both anchoring options, initial-start mode); the clock stays at 0 until 0.85 s after the recovery seek; 30 s of play; pause 60 s; unpause, and the clock moves again 1.95 s later | recovery seek at 0.25 s; engaged line with `1.100 s, seeked 1`; three rate-1 requests in all (row 2, the seek, the unpause) and one seek; no stall line, no fallback |
| T1 | parked 3.95 s past the timing of the park (request made at 2 s); at the 4 s evaluation the clock has gained 30 ms and time control is playing; then it moves. And the same with time control still paused | no fallback, no rate 0, no reload; nothing more through 30 s of play and a later 1.95 s park |
| T2 | parked 1.95 s; at the 2 s evaluation the clock has gained 30 ms and time control is playing; then it moves | nothing |
| T3 | time control playing, the clock gaining 1 ns per evaluation, for 62.5 s; then time control paused. And: the clock standing, time control playing for 60 s, paused for one evaluation, playing for 60 s, then paused | nothing while it reports playing; the request at the first evaluation that no longer does, and the fallback 2 s after it, not 50 ms earlier. Standing: nothing for 60 s; the request at the first evaluation that does not report playing; no fallback and no line in the 60 s it reports playing again; the fallback at the first evaluation after |
| T4 | parked 1.95 s; 30 ms gained at the 2 s evaluation; standing 400 ms; 30 ms more at 2.45 s; standing | each gain is a change and restarts the park: no request at either; the park is timed from the first comparison that shows the clock standing, 100 ms after the second gain; the request 2 s after that, not 50 ms earlier |
| T5 | the clock runs with the host clock, stands for 1.99 s and runs on; the stop beginning at each of 50 phases 1 ms apart, with evaluations every 50, 25 and 75 ms | nothing, in all 150 |
| A1 | the timebase standing at 1 s and the item time standing at 1.1 s, the item time readable at every second evaluation; and each of the two readable in turn, for 74 s | request at 2 s, in both; the fallback at 4 s, in both: the item time, unreadable at the request, keeps the record it had before it, was last read 50 ms before, and has not differed since the request |
| A2 | both clocks moving, 100 ms apart, each readable in turn, 60 s | nothing |
| A3 | one clock swinging between 1 s and 1.1 s, changing every 100 ms, and every 150 ms, for 100 s | nothing, in both: a change at every comparison |
| H1 | parked 1.9 s; hold set for 60 s; hold cleared, parked 12 s; 1 s of play; parked | nothing while held; one request 2 s after the first evaluation without the hold, and no fallback and no error line in 10 s more, with the event wait on; after the play, request at 2 s and fallback at 4 s |
| H2 | parked 3 s (request made); hold set for 60 s; cleared, parked 12 s | no fallback while held; then a new request 2 s after the first evaluation without it, and no fallback and no error line |
| H3 | moving 15 s with the hold set for the middle 5 s; then parked 1.95 s | nothing |
| H4 | a new item with the hold set from the start: primed at 0 s, the clock at 0 for 60 s; hold cleared; set again for 60 s after the seek; cleared | rate 1 at 0 s; no seek and no fallback while held, the deadline 2 s after each held evaluation; the deadline 2 s after the first evaluation without the hold, and the seek then; the fallback (row 9's error) 2 s after the first evaluation without the second hold |
| H5 | initial-start mode, ordinary grace 1, initial grace 0.25, hold set from the start for 10 s; cleared; set again after the seek; then the clock moves | deadline 0.25 s after each held evaluation before the seek, and the seek 0.25 s after the first evaluation without the hold, with the first-start line; 1 s after each held evaluation after the seek; the engaged line while held |
| H6 | hold set, one held evaluation at 1 s, no evaluation until 60 s, the hold cleared in between; the same again after the seek, with the next evaluation at 200 s; and after engagement, a hold seen at one evaluation and cleared before the next, 0.9 s later | no seek at 60 s, the deadline at 62 s and the seek then; no fallback at 200 s, the deadline at 202 s and the fallback then; no request at the evaluation after the hold, and one 2 s after it |
| H7 | initial-start mode, ordinary grace 1, initial grace 0.25, the item not ready, hold set from the start for 10 s, then cleared (the first evaluation without it at 10.05 s). And the same with the item ready | no seek at 11 s; the seek at 11.05 s, with `first start recovery after 11.050 s`. Ready: no seek at 10.25 s, the seek at 10.30 s |
| I1 | parked 1 s; an interruption begins; parked 120 s more; mpv pauses and unpauses; parked 12 s | nothing while latched, and the pause leaves the latch; the unpause clears it and makes its own request; then one request at 2 s, and no fallback and no error line |
| I2 | an interruption begins; 30 s of play, 30 s parked; a route change; `start`; parked 12 s. And: an interruption, then `reset` | nothing while latched, and the route change leaves the latch; `start` clears it and requests rate 1; then one request at 2 s and no fallback. `reset` clears it |
| I3 | parked 1 s; the route's device goes away; parked 5 s; mpv pauses and unpauses; parked 77 s; 5 s of play; parked | nothing while latched; after the unpause a request at 2 s and no other inside the window, which begins at the unpause because no window runs while the pause is latched; another request 2 s into the next window, and one in each window after that; no fallback; after the play, request at 2 s and fallback at 4 s |
| I4 | parked 1.95 s, and a system pause becomes pending between the 2 s evaluation's readings and its request; the same at the fallback's evaluation; a pause posted while the warning is being logged; one posted while the error is being logged; and pending from the start | the watch asks twice for each action, before its line and after it, and not while no action is due; no request, no line, and the pause not latched by the step (its block latches it when it runs); no fallback, no error line, not latched; the warning and no request, not latched, nothing in 60 s more while it is pending; the error line and no fallback, no reload, no rate 0, not latched; nothing; and a stale one counted after mpv's unpause, then dropped by its block: not latched, and the next park gets its request |
| I5 | parked 3.95 s (request made), and a route change becomes pending before the fallback's line; the same, posted while the error is being logged; and one posted while the warning is being logged | no fallback, no error line, and nothing in 10 s more; the error line and no fallback; the warning stands and no request is made in that step; once its block runs, the route change starts the park afresh, so the request comes 2 s after the first comparison that shows the clock standing after it, with a second warning, and is the event window's one, with no other request in the next 12 s. And a route change posted before an unpause, still pending at the fallback's step after the clock moved and parked again: no fallback in that step; its block drops it as older than the unpause, so no event wait starts, and the fallback follows at the next step |
| R1 | parked with time control waiting (reason: evaluating the buffering rate) for 137.05 s; then time control paused for 60 s; 5 s of play; parked | the wait is an event at the first evaluation that sees it, 50 ms into the park, and the park is timed from the first comparison after it that shows the clock standing, 100 ms on; request 2 s after that with `time control 1, waiting reason 2`; no second request inside the window, which began with the first waiting evaluation, and one 2 s into each later window; no fallback while waiting or after; after the play, request at 2 s and fallback at 4 s |
| R1b | time control waiting throughout: parked 1 s, 1 s of play, parked 60 s | the play does not end the event wait while the player reports waiting; requests and no fallback |
| R7 | not seen moving: engagement at 0.5 s with the clock at 1 s, then parked 62 s; and the same with a route change at 0.1 s and the clock 50 ms on at engagement. Then 1 s of play; parked | the event wait is still on after engagement, in both: request at 2 s, three to five requests in 62 s, no fallback and no error line; the play ends the wait; then request at 2 s and fallback at 4 s |
| R2 | 30 s of play; a route change; parked 12 s; 60 s of play; parked 1.95 s | one request, 2 s into the park; no fallback; nothing after the clock moves again |
| R3 | a route change, then parked 620 s; 5 s of play; parked | request 2.15 s after the route change, which is 2 s after the park is timed; no other before 15 s; request at 17 s; no fallback at 20 s, nor in 600 s more; after the play, request at 2 s and fallback at 4 s |
| R5 | 5 s of play; the clock gains 50 ms more and stops, and a route change arrives before the next evaluation; parked 120 s; then play. At each of 10 phases 50 ms apart | the event wait is still on after the evaluation that reads the last 50 ms; eight requests, one in each 15 s window, and no fallback; 450 ms of play leaves the wait on, and 100 ms more ends it |
| R6 | a route change, parked 2.15 s (request made), hold for 200 ms, parked 14.9 s more. And: a route change, then a little more delivered every 2.1 s for 12.6 s. And: ordinary grace 15, a route change, parked 73 s | no second request by 17.2 s after the route change, and one 50 ms later, 2 s into the next window: the window stood still for the 250 ms between the evaluations either side of the hold; no fallback. And: one request. And: request 15 s after the park is timed (15.15 s after the route change), none in the rest of the 16 s window, the next 15 s into the window that follows, four in all, no fallback |
| R8 | a route change, parked 2.15 s (request made), 5 s into the window mpv pauses the output for 15 s (once with an interruption latched first, once without), then unpauses; parked on | no second watch request in the 9 s after the unpause, because the window kept the 10 s it had left; the next window's request after it, and no fallback. And a pause of 0.9 s, shorter than the 1 s gap, once latched and once mpv's alone: the window still keeps its time, so the next window's request comes 0.9 s later. And a route change 600 s into an mpv pause, unpaused 1 s later: the window begins at the change, so the next window's request comes about 17 s after the unpause, not ten minutes later. And no evaluation for 60 s, then a player found waiting: the window opens at that evaluation and none of the 60 s is added to it, so the next window's request comes about 17 s later |
| R4 | a route change every 10 s for a minute while parked; and the same while moving | four watch requests in four 15 s windows (five rate-1 calls including start-up), no fallback. While moving, no watch request and the event wait clears |
| L1 | parked 60 s with 8 s fed past the clock but only 0.5 s of it delivered; then 2 s delivered | nothing; then request at 2 s and fallback at 4 s after the evaluation that saw the delivery, the warning with `delivered 3.000s, fed 9.000s` |
| L2 | parked 60 s while the delivered offset grows at every evaluation; then it stops growing | nothing while it grows; request 2 s after it stops |
| D1 | feed steps: a stream whose bursts change size every 2 s (2560, 1280, 768, 1792, 4096 and 512 bytes), with the loader taking a different amount at each step, often stopping inside a burst, sometimes nothing, for 60 s | at every step the delivered offset is what the loader took, and the delivered duration is one burst period for each whole burst below it, or the fed duration when it is at the write head; the burst index loses nothing |
| D2 | feed steps: 20 s of bursts of 2560 bytes delivered; then the loader request goes away and bursts of 1280 bytes are written for 40 s; the clock plays what was delivered and stops there | the delivered duration stays what it was when the request went, while the fed duration runs 8 s ahead; nothing: no request, no fallback, no stall line |
| D3 | feed steps: 20 s of bursts of 1280 bytes, then bursts of 2560; the loader takes nothing past the burst that ends at 32 s; the clock parks at about 30 s | the delivered duration is 32 s exactly with more than 36 s fed; no request in the first 2 s, and one within 150 ms more, the park being timed from the first comparison that shows the clock standing |
| D4 | feed steps: 1 s written and none delivered; then a response from offset 20000 to the write head; then bytes 0 to 10000; then 5000 to 12800; then 100 to 200; then 12800 to 20000 | delivered offset 0 and duration 0; the same after the response past the gap, which is remembered as one stretch; 10000 and three burst periods; 12800 and five; unchanged; the write head and the fed duration, with no stretch left |
| D5 | feed steps: 16 s written and none delivered; a response from byte 20000 to the write head, then bytes 0 to 20000; then the clock engages at 1 s and parks | all of it delivered: the write head and 16 s; no request at 1.95 s, one by 2.05 s with the warning; no fallback in 10 s more, because the clock has not been seen moving since engagement |
| D6 | feed steps: 3 s written and none delivered; responses for 30000 to 40000 and 50000 to 60000; then 40000 to 50000; then 55000 to 70000; then 0 to 30000. Then nine separate stretches of 10000 bytes, 20000 apart, from 100000; then 80000 to 90000; then every gap filled in order. Then a response that runs past a stretch, one that reaches two stretches, and a reset | two stretches; one, 30000 to 60000; one, to 70000; delivered 70000 and 27 burst periods, with no stretch left. Eight kept and the ninth, the furthest, not; the nearer one kept and the furthest of the eight (240000 to 250000) forgotten; the prefix stops at 240000 until those bytes are handed over again. The prefix ends where the response ends, not where the stretch did; both stretches join it; a new item starts with no stretch and nothing delivered |
| C1 | the timebase stands at 1 s while the item time gains 50 ms per evaluation for 60 s; then the item time stands and the timebase moves for 60 s; then both stand | nothing; nothing; request at 2 s, the warning with the later of the two readings |
| C2 | every combination of a valid or invalid timebase and item time, each at −1 s, 0, 1 ns, 3 s, the fed duration and 1 s past it | the pacing clock is valid exactly when one of them is, and then equals the feed position (3.4.8) |
| V1 | parked, with the timebase and the item time both unreadable for 62 s; then the timebase readable again, where it was | request at 2 s, the warning with the last valid reading, `1.000s`; no fallback while neither can be read; no fallback in the first 2 s it is readable again, and the fallback once it has been seen standing for 2 s |
| V2 | parked, with the timebase readable at every second evaluation only | request at 2 s; the fallback at 4 s: the clock, unreadable at the request, keeps the record it had before it, was last read 50 ms before, and has not differed since the request |
| V3 | moving for 60 s with the timebase unreadable at every third evaluation; then unreadable for good | nothing for 60 s; then no request in 1.85 s and one within 150 ms more, the warning with the last valid reading, `61.000s`: the park is timed from the last comparison, which was up to 100 ms before the last valid reading |
| J1 | feed steps: 20 s of play; the timebase set back 2.7 s, or 6 s; 30 s of play; each with time control paused and with it playing | nothing: no request, no stall line, no reload, in all four |
| J2 | feed steps: 20 s of play; then five times: one reading 6 s ahead, back to where it was, and 6 s of play; on the timebase, and on the item time alone, readable for that one reading | nothing, in both |
| J3 | feed steps: 20 s of play; then the timebase swings between two values 100 ms apart, each value read once, two, three or seven times running, for 120 s. And: 5 s on each value | nothing, in all four: no request, no stall line, no reload. And: one request, and the fallback between the 81st and the 83rd step |
| J4 | 5 s of play; the time-jumped notification, with the clock set back 6 s; 30 s of play. Then parked, with the notification before every evaluation for 4 s, then no more. And: parked 3 s (request made); the notification, with the clock 300 ms on and then standing | nothing, and the play after the jump ends the event wait; nothing while the notifications come, because each starts the park afresh; one request 2.15 s after the last, which is 2 s after the first comparison that shows the clock standing after it, and no fallback in 10 s more. And: no fallback; a second request 2.15 s after the jump, which is that window's one; no fallback and no error line in 10 s more |
| J5 | parked 3 s (request made); one reading 6 s ahead, falling on a comparison or between two; then back and standing | a change there and a change back: the park is timed again from the first comparison that shows the clock standing, with a second request 2 s later and the fallback 2 s after that, neither 50 ms earlier; no fallback from the first request |
| N1 | a route change; parked 100 ms; the timebase unreadable for 550 ms, then readable 150 ms on; then 40 times: unreadable for 550 ms, readable 300 ms on; then parked 60 s | each reading after a gap is a change and not movement: the moving run stays at 0, the event wait stays on, and nothing happens while the readings come; then requests, one in each window, and no fallback |
| N2 | a route change; parked 500 ms; hold set while the clock plays for 5 s; hold cleared; parked 60 s | the clocks' records are dropped while held; the first comparison after the hold does not end the event wait; requests, one in each window, and no fallback |
| N3 | 10 s of play with both clocks readable; both set back 6 s; 30 s of play with an extra evaluation 0.5 ms after every fifth. With both clocks read in 100 ms steps or not, and time control paused or playing | nothing, in all four |
| N4 | each on a park where the action is due: the hold set while the warning is logged; the hold set while the error is logged; the player reports playing, its clock 50 ms on, while the error is logged; the player only reports playing while the error is logged, then stops; the clock reads 1 ms on while the error is logged, and stands there; a time jump pending when the fallback is due; one posted while the error is logged; mpv queues the end of the stream while the error is logged | the warning stands and no request is made; the error stands and there is no fallback, no reload and no rate 0; the same; no fallback while it reports playing, and the error again with the fallback when it stops; a change, so the park starts again, with a second request and then the fallback with a second error line; no error line and no fallback, the jump not taken as an event, and the fallback at a later evaluation, once the jump is no longer pending; the error line and no fallback; no fallback in that step, and in 60 s more no read from mpv, no request and no fallback |
| N6 | parked 2 s (request made); one more evaluation; the timebase unreadable for 10 s; readable again, where it was | the request keeps each clock's earlier reading and starts its still time again, so the next evaluation compares with that reading and sees any movement the request caused; no fallback on that reading alone while the clock is out of sight; no fallback in the first 2 s it is readable again, and the fallback 50 ms later |
| N7 | a route change, then each of: 0.4 of real time for 10 s; real time for 350 ms and standing for 200 ms, 20 times; real time with an extra evaluation 0.5 ms after every one, for 600 ms. And after a route change: exactly half real time for 600 ms; real time for 300 ms and unreadable for 300 ms while it runs on, 20 times; a swing of 100 ms every 100 ms for 20 s | the event wait stays on, with no request; stays on; ends. And: ends; stays on, because a gap ends the run; stays on, with no request |
| N8 | the timebase stands and the item time gains 2 ms per evaluation for 10 s after the request, then stands; the timebase reads 3 ms on at every other evaluation and back at the one between, for 20 s after the request, then stands; the item time readable until 500 ms after the request, unreadable for 30 s, then readable again | one request and no fallback while the item time creeps, and the fallback 2.05 s after it stops: the item time keeps its record across the request, and its first comparison after the creep ends is 50 ms on; one request and no fallback while the timebase stirs between the comparisons, and the fallback 2 s after the last reading that differed; no fallback while the item time is out of sight, none in the first 2 s it is readable again, and the fallback 50 ms later |
| N9 | parked 1 s; an interruption and a lost route are posted, and mpv pauses and unpauses before their blocks arrive; then an interruption posted after the unpause. And the same across a `start`, and across a `reset` and `start`. And: a notification of each kind stamped 1 ns before mpv's unpause and delivered after it | the two stale notifications are dropped and the pause is not latched: one request 2 s after the unpause; the later one latches. And: the stale one is dropped and the fresh one latches, in both. And: all four are dropped: no latch, and the park stays timed from the unpause |
| P1 | 5 s of play; parked 1.6 s; an event with 50 ms of play (each of: a route change, the time-jumped notification, the hold for one evaluation, time control waiting for one evaluation); parked 600, 1250 or 1900 ms; 5 s of play. And: the same with a route change and the second park lasting | nothing, in all twelve: the first stop does not count towards the second. And: the park is timed 100 ms into the second stop, at the first comparison that shows the clock standing, and the request comes 2 s after that |
| N11 | parked for good, with the number of player getter calls noted whenever the hold, mpv's queued end of file and the pending notifications are sampled, and at each rate call. And, for each player getter that the last commit before the fallback calls, each of these happening during it: the hold set, the end of file queued, an interruption pending, a route change pending, a time jump pending. And the same for the last commit before the request | at the request and at the fallback, the three samples were taken after the commit's last player getter: no getter lies between them and the rate call. And: the error line and no fallback, no reload and no rate 0, for every getter and every change. And: the warning and no request, for every getter and every change but the end of file, with which the request is made and is the stream's one |
| N12 | parked; the player reports waiting from inside the watch's rate-1 call and paused again before the next evaluation; parked 10 s. And: the hold set from inside the rate call and cleared before the next evaluation; parked 10 s. And: the clock gains 50 ms straight after the request and stands | the evaluation straight after the request takes the wait in as an event: the event wait on and the park's request forgotten; no fallback and no error line in 10 s, and one more request, the window's. And: the same for the hold. And: a change against the reading from before the request, so a new park with no request of its own: its request 2 s after it is timed, with a second warning, and the fallback 2 s after that |
| N13 | parked, request made; in the last commit before the fallback, the player's first getter takes 300 ms; parked on. And: both clocks stop answering 200 ms before the fallback is due, and the last commit's first getter takes 100 ms | the error line and no fallback on that reading; the 300 ms left a gap between comparisons, so no fallback in the next second; the fallback once the clock has been seen still for the stall time again, with no second request. And: no fallback, because the clocks were last compared 300 ms before the getters answered; the fallback only after fresh evidence of a full stall time, within the next 3 s of readings |
| N14 | both clocks at 1 s until the fallback is due, then the item reads 1.05 s once and becomes unreadable | pacing and movement both see the recovery, the park restarts and there is no error or reload |
| N15 | last item comparison at 5.1 s, three unreadable evaluations, then a 100 ms getter at 5.3 s before the item answers | the 300 ms gap restarts the still run at 5.4 s, with one fallback at 7.4 s and no second request |
| N16 | timebase jumps from 1 s to a billion seconds, then to the signed 64-bit nanosecond limits and back to −1 ns | each jump restarts the park without overflow or fallback |
| E1 | feed steps: 20 s of play, then parked for good; mpv holds less than one read (1000 frames) and its queue ends with an end of file | no request before 2 s, one at 2 s; in 60 s more no read from mpv (its 1000 frames and its end of file untouched), no end-of-file state, no stop of streaming, no request, no reload and no fallback: one warning and no error line |
| Feed steps | feed steps: park after 20 s of play | the delivered offset equals the write head; no read from 0.95 s through 1.95 s of the park; one request at 2 s; with the clock moving again, it gains 10 s in the next 10 s and reads resume; one request, no seek, no rate 0, no reload |
| Feed steps | feed steps: parked for good | no fallback 50 ms before 4 s; at 4 s one fallback, with the warning before the error, no standalone `falling back to PCM` line and the block recorded for this mpv instance; over the next 60 s no step counts a heartbeat, reads, serves or logs |
| Feed steps | feed steps: park 1 s, pause, 60 s of feed steps (as loader requests cause), unpause; the clock moves 0.65 s later | no rate call, seek, reload, stall line or read while paused; one rate-1 request at the unpause; `compressed clock resumed after 0.650 s`; no stall line |
| Feed steps | feed steps: mpv has nothing more for 120 s and a loader request waits at the write head; the clock plays to the fed duration and stops; then the source comes back | nothing: no request, no fallback, no stall line, before or after |
| Feed steps | feed steps: the loader request goes away; the clock plays what was delivered and stops 0.5 s short of it for 120 s, while the sink goes on filling | the delivered duration stays what it was and falls behind the fed duration; nothing |
| Feed steps | feed steps: Vivid's AirPlay options: clock at 0 until 0.85 s after the recovery seek; 30 s of play; pause 60 s; unpause; the clock moves 1.95 s later | engaged line with `1.100 s, seeked 1` and anchors above 0; resumed line with `1.950 s`; three rate-1 requests and one seek in all; no stall line, no fallback |

#### 9.3.11 Passthrough block ownership

A and B stand for two mpv instances.
"Falls back" means an output of that instance requests the fallback (3.4.13), which records its block and leaves its reload pending.
"The reload is taken" means mpv clears the pending reload, resets the output and closes it (`uninit`).

| Case | Set-up | Expected |
| --- | --- | --- |
| B1 | A falls back on E-AC-3 at 100 s; the reload is taken; A opens E-AC-3 at 101 s, and again | recorded and not armed after the fallback; armed by the close; the first open is refused with the fatal line and opens no sink; the block is gone; the second open succeeds |
| B2 | A falls back on E-AC-3 and the reload is taken; B opens E-AC-3, then PCM; an open without an owner opens PCM; A opens E-AC-3 | B's opens succeed; A's block still stands after them; A's open is refused |
| B3 | A falls back on E-AC-3 and on AC-3, B on AC-3, each reload taken; A's PCM open fails in the sink; then B's blocks are released, as when the instance is destroyed | A's two blocks are cleared and B's stands; then B's is gone |
| B4 | A falls back; the output is reset with the reload pending; then the reload is taken; A opens E-AC-3. And: A falls back and the output is closed with the reload pending. And: A falls back, the reload is taken, the output is reset | the block is dropped at the reset and the later close arms nothing, so the open succeeds; dropped at the close; kept and not armed through the reset, armed by the close |
| B5 | A falls back at 100 s and opens E-AC-3 before any close; the reload is taken at 160 s; then A falls back at 100 s, the reload is taken and A opens E-AC-3 at 105 s − 1 ns | the block that is not armed refuses nothing and stays recorded; armed at 160 s, it stands at 165 s − 1 ns, not at 165 s, and an open at 165 s succeeds; the last open is refused |
| B6 | A and B both fall back on E-AC-3, each reload taken; each opens E-AC-3 twice | each is refused once |
| B7 | A falls back on AC-3 and the reload is taken; A opens E-AC-3; A falls back on AC-3 again and the first output's close arrives late, its reload pending | the E-AC-3 open succeeds and leaves the AC-3 block; the late close leaves the newer block |
| B8 | nine instances fall back on E-AC-3 and each reload is taken | the first one's block has given way; the other eight stand |
| B9 | the oldest output falls back and its reload is not taken; seven more fall back and their reloads are taken; once those have expired, a ninth falls back | an expired record gives way, not the waiting one: once its reload is taken, its block stands; the ninth's block is recorded |

#### 9.3.12 Time-control line

Unless a case says otherwise: the preamble of 9.3 with the stall watch's fake player, started, so that the item's first reading (paused, no reason) has been logged; mpv gives nothing to read; the host clock stays at 0, so supervision does nothing.
A step is one feed step with the player reporting the given status and reason.
"Logs" means exactly one time-control line in that step, at warning level, with the given text; "nothing" means no time-control line.

| Case | Set-up | Expected |
| --- | --- | --- |
| T1 | reset, then `start` with a new item and a paused player; then 300 more steps | `start` logs `time control: paused reason=none pos=0.000`, after the status-change line, and the line matches the pattern of 2.9; the 300 steps include heartbeats and no further time-control line |
| T2 | fed 20 s; a step waiting with the clock at 1.5 s; playing at 12.3456 s; 40 playing steps, the clock moving 50 ms in each; paused; playing; paused with the clock at 25 s; playing with no readable clock; paused with the clock at −5 ns | `waiting reason=none pos=1.500`; `playing reason=none pos=12.346`; nothing for the 40; `paused reason=none pos=14.346`; `playing reason=none pos=14.346`; `paused reason=none pos=20.000`; `playing reason=none pos=0.000`; `paused reason=none pos=0.000` |
| T3 | a waiting player whose reason goes through to minimise stalls, evaluating the buffering rate, no item, interstitial, coordinated playback, any other and none, with five more steps on each | one line for each, with `reason=minimize_stalls`, `evaluating_buffering_rate`, `no_item_to_play`, `interstitial`, `coordinated_playback`, `other` and `none`; nothing for the repeats |
| T4 | a waiting player whose reason is a value one past the last named; then 99; then −1; then any other; then no item | `waiting reason=other` once; nothing for the next three; `waiting reason=no_item_to_play` |
| T5 | playing, the player's reason set to minimise stalls; paused, reason no item; playing, reason other; waiting, reason to minimise stalls. And: the preamble's player without a reason binding, waiting | `playing reason=none`, `paused reason=none`, `playing reason=none` with the reason never asked for; then `waiting reason=minimize_stalls` and the reason asked for. And: `waiting reason=none` |
| T6 | a status of 3, the player's reason set; then 7; then −1; then playing | `time control: unknown reason=none pos=0.000` once, which fails the pattern of 2.9 and holds no fault substring, the reason never asked for; nothing for 7 and −1; `playing reason=none` |
| T7 | fed 4000 s; playing, paused and waiting, each with the reason going from −1 to one past the last named, the clock moving on by 1.001234567 s at each step | 11 lines: playing, paused, and nine for the waiting player; every one at warning level, matching the pattern of 2.9 and followed by a `%.3f`, with no fault substring. The checks themselves reject `pos=nan`, a capital letter and the status-change line, and find the substring in the stall error |
| T8 | playing; mpv pauses, the player pauses and plays again, mpv unpauses. And: mpv pauses, a step during the pause with the player paused, mpv unpauses with the player waiting (evaluating the buffering rate), a playing step | `playing`; nothing for the pause or the unpause. And: `paused reason=none`; `waiting reason=evaluating_buffering_rate` from the unpause's step; `playing reason=none` |
| T9 | fed 20 s, clock 7 s, playing; reset; a step with no item; `start` with a new item, the player still playing; the end of the stream and `start` again with no reset; two more resets and starts with a player waiting to minimise stalls | `playing reason=none pos=7.000`; nothing at the reset or the step; `playing reason=none pos=0.000` for the new item; nothing for the `start` that keeps the item, which logs `resuming compressed feed after audio EOF`; `waiting reason=minimize_stalls pos=0.000` for each of the two items |
| T10 | a rejected item, in a step with the player waiting with no item; then a playing step and a paused step | `waiting reason=no_item_to_play`, before the rejection line, and a fallback; nothing after it, and the reason asked for once in all |
| T11 | the preamble of 9.3.10 with a waiting player whose reason is interstitial, coordinated playback or any other; parked | each: the wait starts at 50 ms and the first standing comparison comes at 150 ms. The request follows 2 s later with `time control 1, waiting reason 4`; supervision evaluations alone log no time-control line |
| T12 | a title: `start` (paused), a step waiting (evaluating the buffering rate), a playing step and a minute of playing steps; mpv pauses and unpauses, the player playing again by the unpause; a seek (reset, `start` with a paused player, a playing step, 200 more); the player pauses at the end of the stream; reset | 3 lines for the start; none for the pause and unpause; 2 for the seek; 1 at the end |

### 9.4 Video and decoder acceptance tests

The clean side designs its own scenarios, sizes and durations.
The tests must establish these properties.

**Servo and estimator (media mode).**

1. **No needless re-anchors.**
   With presentation-time noise, or a clock offset between mpv's schedule and the host clock that is constant or varies slowly, so that the rate correction needed stays inside the ±1.5% slew limit, and with no schedule jump above 50 ms, no anchor follows the first one, and the phase error between anchors stays well below the 50 ms re-anchor threshold.
   As a number: with presentation-time noise within ±0.8 ms and an offset of at most 0.04%, constant or varying with a period of 5 minutes or more, the error stays under 1 ms from 30 s after the first anchor.
   The error is taken against the schedule the test generated before adding noise: the timebase's time at the host time a frame was due, compared with that frame's media time.
   (Today's servo stays under 0.5 ms there.)
2. **One anchor per jump.**
   A schedule jump above 50 ms causes exactly one re-anchor, and leaves the nominal rate unchanged.
3. **Speed changes.**
   A change of playback speed by more than 1%, to a speed strictly between 0.05× and 8×, ends with the nominal rate within 0.005 of the new speed for a change of at most 4%, and within 0.01 for a larger one (today's estimator gives the new speed exactly when frame durations are exact).
   It takes one or two anchors, or up to three for a slow-down to less than half the old speed (4.10), and the last of them comes within 5 s of the change.
   Adoption comes when 4.10 says: for a change above 4%, on the third frame at the new frame duration, or the second when that duration is 500 ms or more; for a change of more than 1% and at most 4%, when a 500 ms averaging window of frame duration completes, which a frame of 500 ms or more does on its own (12.2).
   A change of less than 1% causes no anchor and leaves the nominal rate unchanged.
4. **Rate writes.**
   Between anchors the applied rate stays within ±1.5% of nominal, consecutive writes are at least 200 ms apart, no write changes the rate by 100 ppm of nominal or less, the integral stays within ±1.5%, and no step longer than 500 ms is integrated.
5. **Deterministic trace.**
   For fixed sequences of media times, target times, host times and timebase readings, the implementation's anchors, rate writes and integral values equal those of an independent, straightforward reference implementation of 4.8.2 and 4.8.3, including every rounding rule of 4.8 and 4.8.3 and the integral's evaluation order in 12.2.
6. **Estimator vectors** (nominal 1.0 unless stated; 40 ms = 40,000,000 ns):

| Case | Frames (media time, duration) | Expected |
| --- | --- | --- |
| EV1 | (0, 40 ms) | no estimate |
| EV2 | 14 frames, media time stepping 40 ms, duration 40 ms | the 14th frame yields 1.0; nominal unchanged |
| EV3 | (0, 40), (40, 40), (80, 40), then (120, 20), (160, 20), (200, 20), all ms | no estimate at (120, 20) (duration step); the 6th frame yields 2.0, adopted |
| EV4 | (0, 40), (40, 40), (40, 40), (80, 40) | no estimate; the repeated time changes nothing (the last step is measured from 40) |
| EV5 | (0, 40), (40, 40), (80, 40), (40, 40) | no estimate; windows emptied; previous sample (40, 40) |
| EV6 | (0, 40), (40, 40), (440, 40) | ratio 10: no estimate; windows emptied |
| EV7 | (0, 40); 12 steps of 41.2 ms; one of 44 ms; one more of 44 ms; durations 40 ms | the 14th frame yields about 1.035385 from the averaging window (adopted); the 15th yields 1.1 from the fast window, which kept its sample (adopted) |
| EV8 | (0, 40), (60, 40), (140, 40), (220, 40) | the ratio moves from 1.5 to 2.0, so the fast window restarts; the 4th frame yields 2.0 |
| EV9 | (0, 40), (40, 40.3), (80, 40) | duration change of 300 µs: no discontinuity; averaging holds 80.3 ms |
| EV10 | (0, 40), (40, 40), (80, 40.45) | duration change of 450 µs: discontinuity; windows emptied |
| EV11 | (0, 0), (40, −5 ns) | nothing changes; no previous sample stored |
| EV12 | any estimate whose frame is dropped, or produced while paused | not used, and gone by the next `draw_frame` |

7. **Readiness and recovery**, with a fake renderer: the drop boundary at 4 ms before the target (inclusive); one drop count per dropped frame; recovery throttled to once per 500 ms except when forced; the throttle lifted by a reset; recovery tried on every drop while the run is 3 or more and the staleness rule holds; and the run back at 0 only after one of four things: a recovery that runs, a ready renderer, a drop more than 500 ms after the previous one (which then counts 1), or `VOCTRL_RESET`.

**Frame-space subtitle geometry.**

- The canvas is the frame's own pixel grid; source and destination rectangles cover the whole frame; margins are 0.
- `display_par` follows upstream's `osd_res_from_image_params` convention, including for non-square pixels.
- A non-positive frame size gives an empty geometry.
- For every `sub-pos`, the enqueued sample has the same size with and without a cue.
- A mapped blend rectangle lies inside the frame and within one pixel of the box on every side; a box lying wholly beyond the frame yields no rectangle.

**Pixels.**

- **Uploads and tags:** the 4.3 copies and the colour-tag table, bit for bit, for each accepted software format.
- **Blend arithmetic:** for fixed 8-bit and 10-bit frames and fixed libass and BGRA subtitle lists, the direct libass and BGRA blends (4.14.5) and the YUV composite (4.14.7, with its evaluation order) match a scalar reference implementation bit for bit.
  The CoreGraphics path is compared against CoreGraphics itself drawing the same parts with the settings of 4.14.5.
- **Several objects:** a primary and a secondary subtitle object drawn together give one canvas holding both, the second painted over the first, with the union bounding box; a single object gives exactly the single-object result; an unchanged pair is not re-rendered; a change to either re-renders.
- **Brightness:** at 100 every pixel equals an output that was never given a value; at a lower value every colour byte follows the formula of 4.14.5 with alpha unchanged, for libass, BGRA and scaled CoreGraphics objects, in the canvas and in the snapshot; a new value with unchanged objects renders again from scratch, so 100, 60, 100 ends at the original pixels and the canvas on screen is never written; an unchanged value renders nothing.
  While paused on a cue a new value requests one redraw, with no flush; with no cue present it requests none.
- **Blend once:** composite the same decoded image twice with the same cue, then with a different cue, then with compositing off.
  The second sample equals the first, the third shows only the new cue, the fourth shows the original picture, for an 8-bit and a 10-bit biplanar source, and every sample's attachments equal the decoder buffer's after 4.5 and 4.4.

**Decoder.**

- **Profile 7 conversion:** for real profile 7 FEL and MEL samples, every RPU NAL FFmpeg appends is byte-identical to libdovi 3.3.2's mode 2 output.
- **libdovi guard:** a 25-byte RPU of 0x7C 0x01 0x19 0x08 0x09 followed by twenty 0x00 bytes, and one of 0x7C 0x01 0x19 0x08 0x09 0x80 0x80 followed by eighteen 0x00 bytes, are skipped without calling libdovi, with two warnings each, and the frame is still submitted; 0x7C 0x01 0x19 0x08 0x09 0x00 0x00 0x03 followed by seventeen 0x00 bytes is skipped the same way (the 0x03 is an emulation-prevention byte); 0x7C 0x01 0x19 0x08 0x09 0x01 0x02 0x80 followed by seventeen 0x00 bytes is not skipped by the guard (test the guard's decision on its own).
- **libdovi abort classes** (5.13): one RPU of each class listed in 5.13, made from a valid RPU by changing that one field and recomputing the CRC, so that parsing reaches the field and, for the writing class, succeeds.
  Unpatched libdovi 3.3.2 aborts on each (run it in a separate process; for the large-count class, see 12.5).
  With Vivid's patched libdovi, each RPU is skipped with exactly two warnings (the stage line, then the stripped line) and the frame is still submitted.
  In libplacebo's call sequence, every class except the writing class reports a parse error and the header query returns null.
  The writing class parses successfully in unpatched 3.3.2 and only aborts when written, so libplacebo's sequence handles it exactly as today (parse, header and display-management data unchanged, rule 3), and only the write in FFmpeg's conversion fails and is skipped.
- **Never abort:** a corpus of malformed RPUs (every class above; the guard vectors; every truncation of a valid profile 5, profile 7 FEL, profile 7 MEL and profile 8 RPU; and random bytes, from a fixed seed, after each start pattern libdovi recognises) goes through every covered entry point of the patched libdovi, both in the order FFmpeg's conversion calls them and in the order libplacebo calls them (parse; the header query; when that returns a header with `vdr_dm_metadata_present_flag` set, the display-management query, which must then return a structure, never null; the frees).
  Nothing aborts or crashes, and every input either succeeds or reports an error.
  Where a runnable build of libplacebo is at hand, also pass the corpus through its `pl_hdr_metadata_from_dovi_rpu`.
- **Unchanged elsewhere:** for real profile 5, 7 FEL, 7 MEL, 8.1 and 8.4 RPUs, and for every corpus RPU on which unpatched 3.3.2 does not abort, the patched and unpatched builds give the same results and output bytes, and the same error texts apart from those 5.13 allows to change.
  The header case of 12.5 is the one exception.
- **Configuration record:** for profile 5, 8.1, 8.4 and converted 7 records, and for a record with compression 3, the 24-byte atom matches 5.2 exactly.

**libass.**
The acceptance tests of 13.4, on the build host against the patched libass.

### 9.5 Device checklist

Run on the rebuilt engine after the pipeline's checks (8.5, 8.6).
Use a trial build (log level `v`) for trace-based checks and a Release build for fault recording, and compare the current engine and the rewrite side by side on the same hardware and titles.
For each check record the device, OS, build revision and source (codec, profile, range, frame rate, container, resolution, pixel aspect), the route, and whether the result came from a person or a log.
Simulator results count, because the app has linked the pipeline's simulator slices since release `0.1.0` (8.7).
12.7 adds checks 59 to 64, 13.7 adds checks 65 to 69, and 14.2 adds checks 70 to 90.

**AirPlay, Apple TV 4K to a HomePod or HomePod stereo pair** (Vivid's AirPlay options apply)

1. AC-3 and E-AC-3 from 0:00: sound starts and video holds its first frame until it does; never 2 s or more of video ahead.
   The trace shows `first start recovery after`, then `compressed clock engaged after` about 0.85 s after the seek, with anchors above 0.
2. Resume part-way through (Continue Watching; resumes start on the keyframe at or before the position): engaged roughly 0.8 to 1.3 s after play; picture-to-sound wait under about 0.5 s; no rebuffer straight after starting.
3. Pause and resume five times at different points: the picture holds until the clock moves (about 0.6 s); `compressed clock resumed after` each time; picture and sound end within about 0.03 s of their pre-pause offset; no freeze afterwards.
4. Seek forwards and backwards repeatedly, including while paused: engages in about 0.5 to 0.6 s with no recovery seek; in sync after every seek.
5. Before sound has started at 0:00: (a) pause and resume; (b) seek.
   Sound starts, video holds until it does, `first start recovery after` appears at most once per AO, and there is no fallback.
6. DTS 7.1 (decoded PCM, bounded tvOS PCM) to HomePods: in sync after seeks; `start-fresh` and `pcm fresh sink after reset` after each seek; volume changes heard within about the 4 s bound.
   Pause and resume five times; seek while paused, then unpause at once: audio resumes in sync, with one `start-fresh` per seek and no `resume` edge before it.
7. Speed 1.5× and back on an AC-3 or E-AC-3 track: switches to PCM and back in about a second, never a frozen picture with silent audio.
   The same with timed video and a decoded track (DTS or TrueHD) over the bounded AirPlay path: the AO is kept, so the trace shows no `reset` edge, no `pcm fresh sink after reset` and no `start-fresh`; audio returns in sync, with no lasting silence.
   With a release up to `0.3.0`, mpv's decoder chain rebuilds at each crossing and the trace shows at most one plain `start` edge per crossing.
   With mpv patch `0019`, a write that meets the conditions of 6.9 rebuilds nothing: the trace shows no `start` edge for the crossing and the verbose log has the `keeping the audio chain` line of 6.9 (check 90 has the picture's side).
   Timelines (EDLs or ordered chapters) and threaded audio decoders still rebuild, as with `0.3.0`.
   For fully seekable audio-only PCM, repeat with and without cover art and expect the separate speed refresh of 6.10.
   Pause at 0.5x, select 2x and press Play.
   Check that time never moves backwards and advances at 2x after restart.
8. Route switch mid-play (AirPlay to built-in or HDMI and back), once with a passthrough track and once with a decoded track: no lasting silence; for bounded PCM the trace shows `restart`, then `reset`, `pcm fresh sink after reset` and `start-fresh`.

**AirPlay from iPhone** (defaults apply: grace 2, no anchoring, no bounded PCM)

9. AC-3 and E-AC-3 from 0:00 and from a resume: sound starts; anchors 0; any recovery seek about 2 s after rate 1; no `start-fresh` or `pcm:` lines.
   Compare timings with today's build rather than with items 1 to 4.

**HDMI to an AV receiver (Apple TV 4K)**

10. AC-3 5.1 and E-AC-3 5.1 and 7.1: the receiver shows Dolby Digital or Dolby Digital Plus; no audible gap over at least 5 minutes, and no small gap roughly every 1.8 s. Over the same 5 minutes, with passthrough over HDMI and over AirPlay, `frame-drop-count` and `vo-delayed-frame-count` match today's build and the picture shows no periodic skip-and-hold.
11. E-AC-3 JOC (Atmos): the receiver shows Dolby Atmos; the statistics show the Atmos badge only when the system rendering mode reports Dolby Atmos.
12. A 44.1 kHz E-AC-3 sample, if available: lips stay in sync for at least an hour (no drift of about 9%).
13. Long session: a Dolby Digital Plus or Atmos title played continuously for at least 45 minutes, through the 30 to 40 minute region: no repeating access unit or loop of stale audio; the heartbeat's reader gap stays bounded; memory stays flat (the window is about 15 MiB).
    Seek, pause and resume at 35 minutes and later.
14. Decoded 7.1 PCM (TrueHD or DTS-HD) to a 7.1 receiver: the receiver shows 7.1 multichannel PCM.

**Slow and unreliable sources**

15. A server transcode or throttled link delivering at about 1×: passthrough starts late but does not fall back while data keeps arriving (after the recovery seek); `native compressed playback did not start` does not appear.
16. A source that stalls completely at start-up: recovery seek, then fallback after the grace; decoded PCM then plays; the next title, or the next AO reload, tries passthrough again.
17. A stream with corrupt bursts: warnings for the skipped bursts and playback continues.
    A stretch of bytes with no preamble causes no warning and no fallback, in both builds.
18. A network stall mid-play long enough to drain the reserve: mpv reports a real underrun and recovers; no buffering pauses while at least a second is queued.
19. **Release fault parity:** in a Release build, the forced fallback (16) and the corrupt-burst run (17) record exactly the same fault labels and counts as today's build; the reload's block refusal adds no fault.

**Audio session and lifecycle**

20. Next Up chains of several episodes, including immediate skips: never a silent next episode; other apps' audio is not interrupted unexpectedly.
21. An audio end of file followed by more audio (a track that ends before the video and resumes, or gapless playlist entries): `resuming compressed feed after audio EOF` and the sound continues.
22. iOS routes: speaker, wired and Bluetooth headphones, AirPlay and an HDMI adapter.
    PCM and compressed both play; multichannel PCM honours the route's maximum.
23. iOS touch-and-hold 2× on an AC-3 or E-AC-3 title, including a release before the first output swap has finished: the audio returns to passthrough at 1× in sync, with no lasting silence.

**Picture and colour**

24. HDR10 film on Apple TV 4K (Match Content on) and an HDR iPhone: correct brightness and colour; HDMI mode HDR10 at the film's rate.
25. HLG broadcast clip: HLG on an HLG-capable TV, otherwise SDR; EDR highlights on iPhone.
26. Dolby Vision profile 5 on Apple TV 4K and an HDR iPhone: Dolby Vision mode, no purple or green cast, label "DV Profile 5".
    Correct colour here shows `DolbyVisionRPUData` is present and the VO's PQ repair fires.
27. Dolby Vision profile 7 FEL and profile 7 MEL remuxes: Dolby Vision mode through the conversion, label "DV Profile 8.1", brightness plausible against the same title as HDR10, no per-frame log flood in a trial build, Dolby Vision kept through repeated seeks.
28. Dolby Vision profile 8.1 MKV and MP4: Dolby Vision mode, picture correct (not near-black), label "DV Profile 8".
29. Dolby Vision profile 8.4 HLG (an iPhone-recorded HEVC `.mov` through Emby or Jellyfin): Dolby Vision or HLG as tvOS decides, correct gamma.
30. Dolby Vision profile 8 in MPEG-TS with the old reserved bits set: hardware Dolby Vision decode.
31. Dolby Vision on a TV without Dolby Vision: tvOS chooses HDR10 and the picture is correct.
    On a device whose VideoToolbox refuses `dvh1`, if one is available: profile 8 plays on hardware as HDR10 or HLG with one retry warning and no appended RPUs; profile 5 goes to software (`hwdec-current` `no`).
32. A Dolby Vision file without a container record: plays as HDR10 with no Dolby Vision session.
33. SDR BT.709 and BT.601 sources (H.264 1080p, a DVD remux), HDR10 HEVC without Dolby Vision, and AV1: correct colour, no level shift, hardware decode unchanged.
34. Anamorphic DVD (720×576 or 720×480 with non-square pixels): correct display aspect with `fit`, `fill` and `stretch`.
35. Software decode (8-bit H.264, 10-bit HEVC or AV1) with a forced fallback on a device, and in the simulators once 8.7 allows: correct picture and colours (note full-range sources, V14).
36. Mid-stream VideoToolbox error recovery: a file that makes VideoToolbox reject a single frame keeps playing on hardware after at most two keyframes, with `hwdec-current` still `videotoolbox`, also when the error run spans a seek; sustained errors still reach software after 240.

**Timing and frame rate**

37. 23.976, 24, 25, 29.97, 50 and 59.94 fps on Apple TV with Match Content: smooth cadence, no periodic stutter over 10 minutes; pacing summaries show no recurring anchors on tvOS and very few after start-up on iOS.
38. Match Content frame-rate switching: the HDMI switch at start-up, picture after the TV relocks, audio and video in sync afterwards; no extra switch between episodes of the same format.
39. High speed: 1.25×, 1.5× and 2× on iPhone and Apple TV: smooth video and stable sync; in media mode one or two anchors per speed change, then rate updates only; back to 1×.
40. Pause and resume: on tvOS, note frames after the pause (up to 128 ms, V16); on iOS, an immediate hold; no jump on resume.
41. Many seeks while playing and while paused, on both platforms: the last frame stays until the new one appears; subtitles clear at the seek and come back.
    The paused redraw on iOS activation (Control Centre pulled down and released while paused) shows the same frame again with no flash.

**Subtitles**

42. Embedded ASS (styled, with positioned signs), PGS bitmaps, and SRT or VTT, on HDR10 and Dolby Vision content: visible, inside the picture, timed to the frame, no dimming of the video on Apple TV; cue changes on scene cuts land on the right frame (frame stepping in both builds).
    Scaled PGS bitmaps on the separate layer: compare edges side by side with today's build.
43. Separate-layer subtitle brightness on HDR10 and Dolby Vision output: the same as today's build.
44. A primary and a secondary embedded subtitle with cues at the same time: both visible together, the secondary drawn over the primary where they overlap, on the separate layer and in Picture in Picture; a cue change in either updates on the right frame.
    (Today only the secondary shows; this is deliberate difference 3.) Include a 4K title in Picture in Picture with one cue at the top and one at the bottom, and record the subtitle performance summary and dropped frames against a single cue.
45. Vivid's subtitle appearance presets with an SRT (box, outline, drop shadow, top, lower third) and an external ASS added during playback, on the separate layer and in Picture in Picture: side by side with today's build; a change of preset or subtitle delay shows on the next frame, also while paused.
46. Heavy styled ASS (anime karaoke or dense signs) on Apple TV 4K and an older supported iPhone: measure dropped frames (`frame-drop-count`, `vo-delayed-frame-count`) and the VO's subtitle performance summary against today's build.
    The new libass renders on one thread, where today's renders on every CPU.
    Static events now cost what they cost today (13.4), so the difference shows on animated karaoke and motion-tracked typesetting.
    This check decides whether one thread is acceptable (7.1, 11.2, 13.4).

**Geometry, Picture in Picture and external displays**

47. Rotation on iPhone and iPad, iPad split-view resizing, preview to full screen, the Next Up mini-player: the video snaps to size; subtitles are re-laid out after each resize, also while paused; no old-geometry subtitle left behind.
48. Gravity `fit`, `fill` and `stretch`: the video follows the layer; subtitles stay placed against mpv's aspect-fit rectangle in every mode.
49. Picture in Picture on iPhone and iPad, from the button and automatically by swiping home, with SRT and ASS subtitles at the default and lower-third positions: subtitles burned into the window; the window does not resize when cues come and go; play, pause and skip work and the timeline matches; back to full screen, subtitles return to the separate layer with no burned-in cue left behind.
50. Pause in Picture in Picture while a cue changes, and resize the Picture in Picture window while paused: no doubled, heavier or stale cue (7.3), and the cue never disappears for a moment during such a redraw (13.1).
51. Picture in Picture across Next Up: the window stays and switches to the new episode, with subtitles.
    With HDR10 and Dolby Vision content and subtitles, the picture stays correct (note subtitle brightness).
52. External displays on iOS (HDMI adapter and AirPlay mirroring): note whether video moves or mirrors; if it moves, subtitles render at the external screen's scale and the container moves with both layers.

**Background, cover art, lock and long sessions**

53. iOS with background playback and Picture in Picture off, and tvOS Home and return: video is off while away (`vid=no`, VO destroyed); on return the picture and subtitles come back (note any brief black frame).
    Lock and unlock while playing and while paused.
    App-switcher peeks and banners: the VO's forced recovery runs once (trial log) with no flash.
54. An audio-only title with embedded artwork: play, go to the background and return, and on iOS pull down Control Centre while playing and while paused.
    A VO is created for the artwork on return (4.16.1); the artwork shows and stays, audio is unaffected, and nothing differs from today's build.
55. Long sessions: 2 hours or more of 4K Dolby Vision on Apple TV, and 1 hour on iPhone in media mode: no drift, no growing stutter, steady memory (pools flushed, no IOSurface growth), no warning-level log stream in Release.
56. HTTPS through Lucid's own reader (Emby or Jellyfin) on a device build: certificates checked, TLS 1.2 servers work (6.7).
57. Statistics parity: `frame-drop-count`, `vo-delayed-frame-count`, `avsync` and `display-fps` (expected unavailable) match today's engine for the same file and actions.
58. Builds: all four slices build; setting Vivid's options gives no "option not found" error on iOS or tvOS.

## 10. Harness rewrites

### 10.1 Why the old checks cannot survive

- `scripts/tests/compressed-audio-recovery-tests.py` extracts parts of the old driver by their internal names, compiles them against stubs and runs vectors against them.
- The old audio-driver workflow runs that script on every compiled `audio/out/ao_avfoundation.m` in its build tree and asserts a source-text ordering inside the driver's start callback (the end-of-file state cleared before the feed step).

Both depend on the old driver's names and layout, so they fail against any clean implementation.
Clean implementers must not read either (1.4).
Everything they protected is restated as behaviour in 9.3, and section 9.4 adds the video and decoder tests.

### 10.2 What the new audio tests must cover

| Area | Vectors |
| --- | --- |
| Supervision: priming, rate 1, deadlines, engagement, the recovery seek and its calls, slow-source extensions, fallback, initial-start mode, pauses and resets before engagement | 9.3.1 |
| Start anchoring | 9.3.2 |
| Resume detection and resume anchoring, including a step in which a read requested a fallback, a rejected item, and the feed step at the end of an unpause | 9.3.3 |
| The prefetch guard in both sinks, checked before mpv is asked for data | 9.3.4, 9.3.5, 9.3.6 |
| Bounded tvOS PCM: feed condition, mode selection, fresh sink, a pending replacement, the transport line | 9.3.6 |
| Audio session ownership | 9.3.7 |
| End-of-file restart (this replaces the old source-ordering assertion with a behavioural test) | 9.3.8 |
| Unwrapping IEC 61937 | 9.3.9 |

### 10.3 Requirements on the new tests

- **They test the shipped code.**
  The audio and video tests compile the AO's and VO's decision logic from the mpv tree the pipeline has just patched, the decoder tests compile from the patched FFmpeg tree, and the libdovi tests use the patched libdovi build (8.6).
  None uses a copy kept beside the tests, so none can drift from its patch.
- **Platform guards do not hide anything.**
  The logic under test compiles outside platform guards, with guards only where it is called, or the tests run in a simulator target of the platform concerned, so that the tvOS-only and iOS-only logic is really built and run.
  They use the feature settings of the shipped slices (2.11).
- **They count.**
  Each test reports how many vectors it ran and fails if that number is zero.
- **Structure is free.**
  How the code is made testable (fakes for the clock, the player, the renderer and the session; pure functions; an Objective-C test target) is the implementer's choice.
  Nothing here asks for a particular split into functions, and the vector tables are not a description of any function's parameters.

### 10.4 Who does what

- The clean side writes the new tests with the new patches, and wires them into the pipeline (8.6).
- Removing the old script and the old audio-driver workflow needs someone who may read them: the dirty side or blurbery (11.2).
- The binary marker checks (2.10) move into the pipeline (8.6).
- Vivid's existing `PlayerSurfaceLayoutTests` (2.5) run in the iOS simulator, so they have exercised the new VO since the app linked the pipeline's simulator slices (8.7).
  They must pass unchanged.

## 11. Decisions, open items and documents to update

### 11.1 Decisions applied in this document

| Question | Decision |
| --- | --- |
| Should `ao-avfoundation-max-lookahead` exist on iOS? | No, as today (2.2). |
| Should the passthrough block be per instance? | Yes, since mpv patch `0017`: one for each mpv instance and format, bound to the fallback's reload (3.2.3). Up to release `0.3.0` it was process-wide, as the first answer here had it. |
| Should switching Picture in Picture compositing while paused trigger a redraw? | No, as today (4.14.9). |
| Should full-range software uploads be labelled full range? | No: the video-range codes stay (4.3). |
| Should the VO declare capabilities or implement more control requests? | No (2.6). |
| Should profile 8.2 keep PQ and BT.2020 tags? | Yes, in the session's colour extensions (D3). Frame tags follow 5.7 (12.4). |
| Both per-frame HDR metadata session properties? | Yes (5.4). |
| libdovi or a reimplementation? | libdovi 3.3.2 stays, built from source with Vivid's patch (5.6, 5.13). |
| Vulkan and MoltenVK? | Linked up to release `0.3.0` (7.1), dropped in `0.4.0` (14.3). |
| Upstream's `HAVE_MACOS_*` guards in the AO, or `@available` alone? | Either; the shipped result must be "enabled", and the pipeline checks it (2.11, 8.5). |
| How free is log wording? | Free where nothing consumes it, within 2.9's constraints. Consumed strings and every level are frozen. |
| Licence of the new patches? | LGPL-2.1-or-later for mpv and FFmpeg, the VO included; MIT for libdovi; ISC for Vivid's libass patch; each library's own licence for the libbluray and uavs3d patches (1.3). |
| Two subtitle objects at once? | Show both, in the separate layer and in Picture in Picture (deliberate difference 3). |
| libdovi aborting on a malformed RPU? | Fix it now (deliberate difference 4). FFmpeg keeps its exact guard for zero-filled or truncated profile 7 RPUs, and Vivid's pipeline builds libdovi 3.3.2 from source with a Vivid-owned patch that makes every entry point FFmpeg and libplacebo use return an error instead of aborting, for any input (5.13). Every RPU libdovi cannot parse, convert or write is skipped (5.6). |
| What is dropped or omitted? | 7.1 and 7.2, each with evidence. |
| What deliberately changes? | The four items of 7.3; 7.4 lists differences already in Vivid's series. |
| libass cost on static events, and repeated font fallback? | Restored to today's by carrying upstream libass commit `057a5334`, upstream pull request #951 and Vivid's own patch `0010` (13.4). |
| Single-threaded libass? | Accepted as a known risk and measured on devices (9.5 item 46); not emulated. |
| The eleven libraries from the previous third-party build? | Built from upstream source by Vivid's pipeline with today's options (13.5). |
| Framework bundle identifiers? | Prefix `com.blurbery.vivid.lucid.` (blurbery's decision, 13.5). |
| mpv 0003, 0025, 0027 and 0102; FFmpeg 0010 and 0015? | Kept (section 6); 0003 is covered by Vivid's `0002`, and mpv 0026 is Vivid's `0001` (upstream `1388a45`). |
| Where do the patches apply? | On top of Vivid's existing series in `engine/patches/`, with zero fuzz (8.2). |

### 11.2 Open items for the coordinator

1. **Retiring the old harness.**
   Closed: both have been removed.
   Removing `scripts/tests/compressed-audio-recovery-tests.py` and `.github/workflows/mpv-audio-driver.yml` needs the dirty side or blurbery (10.4).
2. **Linking the pipeline's builds.**
   Closed with release `0.1.0`: the app pins a release of `blurbery/lucid-engine`, now `0.5.3`, which serves every framework the pipeline builds (8.7, 13.5), and the install script has been retired (8.7, 8.8).
   Vivid's mpv `0002` already links (`546e11f`), and the pipeline checks linkability on every slice (`ad498b4`, 8.5).
3. **libass threading.**
   The libass series restores today's cost on static events (13.4), but rendering stays on one thread.
   Device check 46 decides whether that is acceptable, or whether Vivid wants its own threading work later.
   Device checks 65 and 66 settle the font-fallback and static-subtitle costs on devices.
4. **Bundle identifiers.**
   Closed: the pipeline's frameworks use the prefix `com.blurbery.vivid.lucid.` (blurbery's decision, 13.5).
5. **macOS.**
   Nothing here supports macOS.
   If Vivid ever builds a macOS slice, the VO's meson feature and the omitted macOS paths need revisiting.
6. **Licence of the libdovi patch.**
   Closed: MIT, matching libdovi (1.3), as the package's NOTICE and the app's notices state.

### 11.3 Documents to update

- `docs/playback/player-bridge-spec.md`: the earlier corrections (the reason given for the `video-zoom` row in 7.2, the main-thread list and the cover-art case in 7.2, and three corrections to 6.19) landed in commit `8e87834`.
  One more has been written out for the bridge editor: in 6.19 and 17.7, `ao-avfoundation-compressed-first-start-grace` says every speed change across 1x creates a new audio output instance, which holds only on AC-3 and E-AC-3 tracks (1.7).
  It is now applied there, with the explanation in the bridge spec's 17.11, and the bridge spec's 2.1 now lists this document.
- `THIRD_PARTY_NOTICES.md`, `iosApp/Resources/OpenSourceLicenses/README.txt` and `docs/cores/player-engine.md`, when the app links the pipeline's builds (8.9).
  Done for release `0.1.0`.
- `docs/cores/lucid-engine-build.md`: its patch table and "Still to do" list, as each new patch lands.

## 12. Amendments after implementation

Recorded after the first implementations of the audio output, the video output and the decoder work, from their behaviour reviews against today's engine and the coordinator's decisions, as behaviour only.
Where this section differs from an earlier one, this section wins.
Each implementer numbered its own questions, so the answers are given under the topic they concern.

### 12.1 Audio output

**Player item and asset (3.4.3, A25).**

- Each compressed player item is created from its asset with AVFoundation's plain item initialiser, so AVFoundation's default automatically loaded asset keys apply; Apple documents the plain initialiser as loading `duration`.
  The earlier statement in 3.4.3 that the item has no automatically loaded keys was wrong.
  Loading that key can change which loader requests AVFoundation makes while it prerolls, and when the item reports ready, which supervision (3.4.10) depends on.
- Every item of a format uses the same asset URL: one fixed custom-scheme URL per format, whose path ends in the format's extension, used again for each new item.
  Only the scheme and host are the implementer's choice.

**Recovery seek (3.4.10).**
The seek is the item's `seekToTime:completionHandler:` with a nil handler, on the AO queue, followed at once by the second rate-1 request on the player.
The log lines come first, and the seek-attempted mark and the new deadline are set before the two calls.

**After a fallback (3.4.12, 3.4.13; audio questions 1 and 2).**
A requested fallback stops the feed steps, not the transport calls.
Until mpv's reload tears the AO down:

- `set_pause(false)` on an item whose rate 1 was requested asks for rate 1 again, moves the deadline to now plus the ordinary grace when it is not cleared, records a pending resume and resets the anchor pacing time and count, exactly as without a fallback;
- `start` on an item whose rate 1 was requested asks for rate 1 again;
- `start` with no item (after a `reset`) still creates a new asset and item, attaches the loader and makes the item current, but never requests its rate; the item's loader requests are queued, never served, and finished as cancelled when the output is torn down;
- each of these logs its trace edge and arms the feed timer, and the feed step that follows does nothing.

**When clocks are read (3.4.7 to 3.4.12; audio question 6).**
Every reading is taken fresh where it is used, not shared across a feed step:

- the feed position at the top of each fill iteration, and again inside each read for the prefetch guard;
- the compressed clock inside each read (together with mpv's clock, for the end time of 3.4.8), at the start-anchor test, once for resume detection and the resume-anchor test together, at supervision's engagement test, and once each for the status line and the heartbeat;
- mpv's clock inside each read; once after filling, shared by start anchoring, resume detection and resume anchoring for their tests and for the anchor pacing time they record; and once at the start of supervision, for every row;
- on `set_pause(false)`, the compressed clock once for the `resume` trace edge and again, after the rate-1 request, for the recorded resume value, and mpv's clock separately for the deadline and for the recorded resume time.

**Flush times (2.9, 3.3.3; audio question 7).**
A restart notification's flush time is printed exactly as `CMTimeGetSeconds` returns it: `inf` or `-inf` for an infinite time, `nan` for an invalid or indefinite one.
Vivid's adapter accepts only digits or `nan` in that line and the line holds no fault substring, so a line with `inf` is dropped, as today; the `notification name: ` line before it is still recorded.

**Accepted difference: item creation fails (audio question 3).**
If the asset or the item cannot be created at `start`, the AO logs a fatal line (wording free within the rules of 2.9, so it records no fault) and falls back to PCM as 3.4.13 says.
Today's engine has no such check: the player is left with no current item, the `start` edge is logged, the timer is armed and every feed step does nothing until a later `reset` and `start`, so audio stalls.
A valid custom-scheme URL and asset do not fail to create, so the case is unreachable in practice (12.8).

**A hazard both engines share (device check 60).**
The feed step at the end of `start` runs on the AO queue before AVFoundation's first loader request can arrive there.
If that first step writes more than the 2 MiB of history kept below the write head (3.4.4), the first request, at offset 0, is already below the window and the item fails into a PCM fallback.
Draining mpv's queue alone (2 s, or 1.25 s with Vivid's AirPlay setting) would need about 8.4 Mb/s, above E-AC-3's 6.144 Mb/s maximum.
But mpv's core thread can refill the queue while the step reads, and with the step's cap of 64 reads (6.4 s) about 2.6 Mb/s is enough: a legal E-AC-3 rate, though above common streaming and disc rates.
Today's engine behaves the same, so parity keeps it; device check 60 looks for it.

### 12.2 Video output: timing

- **Anchor offset (4.8.2).**
  The `mp_time_ns()` reading in the anchor's source time is taken immediately after the timebase source clock is read, inside the anchoring step.
  A reading taken earlier in the frame makes each anchor land late by the time in between, which can reach tens of microseconds when verbose lines are formatted in that interval.
  A pause anchor runs at rate 0, so its source time has no effect.
- **Servo integral (4.8.2).**
  The integral gains (*P* × Δ) ÷ *Ti* with Δ and *Ti* both in nanoseconds: *P* times Δ first, then one division by 8,000,000,000.
  Converting Δ to seconds first, or dividing in another order, can change the last bit of a rate write.
  The reference servo of 9.4 item 5 uses the same order.
- **Out-of-range media times (4.8.2; video question 9).**
  `MP_NOPTS_VALUE` and non-finite values are invalid.
  A finite `pts` whose nanosecond value does not fit in an int64 (|`pts`| above about 9.22 × 10⁹ s) is valid and saturates to the largest or smallest int64.
  Every value inside the range converts as 4.8.2 says, negative times included (−0.0 gives 0).
- **Ideal frame duration below 1 ns (4.8.3).**
  The display-synced duration is used when `ideal_frame_duration` in seconds is positive.
  If it then truncates to 0 ns, *d* is 0 and the frame is an unusable duration: no estimate, the stored sample unchanged, and no fallback to `vo_frame.duration`.
- **Fast-window tolerance (4.8.3; video question 2).**
  The test that empties the fast window compares *r* with the window's own ratio, its media-step sum divided by its duration sum before the new step is added.
  The tolerance is 4% of that ratio, not of *r* or of the nominal rate.
- **Readiness wait (4.10).**
  The first readiness check and the give-up test run as 4.10 says.
  After that, each round of the wait checks, in this order: readiness (proceed); the give-up moment (drop); whether the renderer needs recovery (run the throttled recovery, and drop if it still needs one).
  Only then does it sleep 1 ms.
  After a recovery that leaves the renderer healthy, readiness is checked again at once, without a sleep.
  The wait recorded for the pacing summary lasts until the wait returns.
- **Adoption of a speed change (4.10, 9.4 item 3; video question 1).**
  Frame *k* below is the *k*-th frame whose `vo_frame.duration` reflects the new speed.
  - A change above 4% with a new frame duration under 500 ms is adopted on frame 3. Frame 1 is a discontinuity, or, when its duration step stays inside the 250 µs gate, a near-nominal step still measured against the old duration; frames 2 and 3 fill the fast window.
    The averaging window never produces a blended adoption here.
  - With a new frame duration of 500 ms or more, a change above 4% is adopted on frame 2: the discontinuity at frame 1 has emptied both windows, and frame 2's single step, too few for the fast window, fills the averaging window on its own, which gives the estimate.
  - A change of more than 1% and at most 4% with frames of 500 ms or more is also adopted on frame 2, since each such frame completes the averaging window by itself.
    The 520 to 580 ms and 710 ms figures in 4.10 apply to shorter frames.
  - If the adoption frame does not reach the timebase step (dropped, or paused), its estimate is discarded (4.8.3).
    With frames under 500 ms both windows were emptied, so adoption moves to frame 5, or frame 7 after two such losses.
    With frames of 500 ms or more the fast window still holds frame 2's step, so frame 3 adopts, or frame 4 after two losses.
- **Pacing summary (4.18).**
  A 5 s window's summary is emitted when at least one of these is non-zero: readiness waits, deadline drops, anchors, rate writes or the largest phase error.
  A window whose only event is a recovery emits nothing.
  The largest phase error is sampled only on frames that reach the phase-error test of 4.8.2 (a valid anchor, neither playback nor the timebase marked paused, and no nominal-rate change on that frame), so a frame that anchors because the nominal rate has just changed does not count, while a frame whose error is above the 50 ms limit after a valid anchor does (13.1).
  The first window opens at the start of the first `flip_page`.
  Extra fields, such as a recovery count or the longest wait, are allowed.
- **Subtitle sample due but not enqueued (4.9 step 5; video question 6).**
  A subtitle sample is due when subtitles are on the separate layer and the pending mark is set once that flip's subtitles have been rendered.
  Whenever a due sample is not enqueued, for any reason, change tracking is reset, so the next frame renders again, and the pending mark stays as it is.
  The reasons are: the subtitle sample could not be built (no canvas, no pool buffer, or a format description or sample failure); the video sample could not be built (a hardware frame without a buffer, an upload failure, or a format description or sample failure); the frame was dropped at the readiness deadline, by any of the three kinds of drop; or the subtitle layer was not ready, or is absent.
  Only the not-ready case logs its verbose line and counts a subtitle sample drop; a deadline drop counts only the video drop.
  The mark stays set unless a recovery in the same flip cleared it (next item).
- **Pending mark after a recovery (4.11; video question 7).**
  A recovery that runs, forced or allowed by the throttle, resets change tracking and clears the pending mark; one the throttle suppresses changes nothing.
  If the recovery runs during the readiness wait, after this flip's subtitle sample was built, and the frame then proceeds, that sample is still enqueued.
  If the frame is dropped instead, nothing is enqueued and the mark stays cleared.
  A pending clear is then lost: nothing is cached, so nothing renders again, and because the recovery flush keeps the displayed image, the subtitle layer can go on showing a subtitle that has ended until the next subtitle change.
  A subtitle that is still showing is unaffected: tracking was reset, so it renders again on the next frame.
  Keep this.
- **What a reset clears (4.13; video question 8).**
  `VOCTRL_RESET` clears the next frame's target host time (to 0), its media time (invalid) and its rate estimate (absent), and also the last media time, the anchor, the servo and the whole estimator, previous sample included, while leaving the nominal rate and the pause state as 4.13 says.
  No image is released, because none is held between flips. mpv runs `VOCTRL_RESET` at the top of the VO loop, never between `draw_frame` and `flip_page`, so before the next `draw_frame` the cleared values can show only in the media time of a recovery warning (which then falls back to the timebase, reading 0 after the media-mode reseed) and in the pause fallback for a non-numeric timebase, which never happens.

### 12.3 Video output: picture path and teardown

- **Core Image cannot wrap the frame (4.14.7).**
  When the Core Image fallback cannot wrap the video buffer as an image, it produces no composite and the frame goes out as decoded, without the subtitle, as today.
  It must never render the subtitle over an empty picture.
  On macOS, Core Image wraps none of `y416`, `v210`, `b64a`, `r408` and `v408`.
  FFmpeg asks VideoToolbox for `y416` for sources with alpha and more than 8 bits, such as ProRes 4444 with alpha, which Vivid decodes in hardware where the device can, so the case is reachable in Picture in Picture.
- **Core Image output format (4.14.7; video question 4).**
  Half float (`kCVPixelFormatType_64RGBAHalf`) is used only for `x420` and `xf20` sources (`kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange` and `kCVPixelFormatType_420YpCbCr10BiPlanarFullRange`).
  Every other source gets `kCVPixelFormatType_32BGRA`, including the 10-bit 4:2:2 and 4:4:4 biplanar codes (`x422`, `xf22`, `x444`, `xf44`) and the 16-bit biplanar ones.
- **Blending once, in place (7.3 item 1).**
  The Picture in Picture YUV composite of a hardware frame is blended into the decoder's own buffer, with no full-frame copy.
  Before blending, the VO keeps the original pixels of the frame rows that the blend rectangle spans, in both planes, and writes them back only immediately before that same buffer is presented again.
  (Superseded wording: this said "before the same buffer is blended again or enqueued again".
  4.14.9 and 13.1 give the rule: nothing is written when compositing switches off, and a same-buffer redraw builds its composite away from the buffer and writes only the rows that change.)
  So each displayed image carries the current cue exactly once, a sample enqueued with compositing off carries none, and the blend still runs once per image.
  This is the "keep the original pixels and restore them first" choice that 7.3 item 1 allows.
  All its guarantees hold, and its last bullet (a copy's buffer comes from a pool) no longer applies to these composites, because nothing is copied.
- **Bounding box (4.14.5).**
  For each drawn part, the left (`x`), top (`y`), right (`x` + `dw`) and bottom (`y` + `dh`) edges, with the defaulting rule, are each clamped to the canvas on their own, and the union is then taken over the clamped rectangles, including any that came out empty.
  A part lying wholly outside the canvas therefore still pulls the box out to the canvas edge beyond which it lies.
  On the separate layer this only changes the area cleared next time.
  In frame space it matters when every drawn part lies off the frame, on different sides: the box is then not empty, the YUV blend runs and changes nothing, and the decoder's frame goes out untouched, Dolby Vision included, where a box built by intersection would be empty and send the frame to Core Image.
- **CoreGraphics part sizes (4.14.5; video question 5).**
  The CoreGraphics path draws each part into the rectangle built from its raw `dw` and `dh`.
  A `dw` or `dh` of 0 gives an empty rectangle, so nothing is drawn, while the path choice and the bounding box still count that 0 as `w` or `h`, so the box covers an area left blank.
  A negative size is standardised by CoreGraphics, so the part is drawn at |`dw`| × |`dh`| in the box that ends at the part's (`x`, `y`) corner, above and to the left of its usual place: an 8 by 6 part at (10, 5) with `dw` −4 and `dh` −3 covers columns 6 to 9 and rows 2 to 4. This is unreachable in practice (libass parts always have `dw` equal to `w`), but keep it.
- **Path choice (4.14.5).**
  Only parts that are drawn (with a bitmap and a positive width and height) count when choosing between the direct and CoreGraphics paths; a skipped part never sends its object to CoreGraphics.
- **Core Image context and Metal device (4.14.7, 4.14.9; video question 10).**
  Both are created together, on demand, the first time the fallback is reached, and kept across resets, reconfigurations, resizes, failed composites and every other control.
  They are released only in an option refresh in which the Picture in Picture compositing flag changed and is now off (after the subtitle cache is cleared and before the subtitle layer is flushed and synced, as 4.14.9 step 3 orders it), and at teardown, after the pools, the cached format description and the subtitle layer are gone and before the host layer reference is dropped.
  If the context cannot be made, the Metal device is dropped with it, so both are created again at the next attempt.
- **Pool buffer attachments (4.3, 4.6, 4.14.7; video question 3).**
  Buffers taken from any of the VO's pools are neither seeded nor cleared.
  The VO then adds exactly what earlier sections say: uploads add primaries, transfer, matrix and a derived colour space; the pixel-aspect step adds or removes its attachment on every enqueued buffer; YUV copies, where one is made, and Core Image outputs get the metadata copy of 4.14.7 (an RGB output also loses the matrix and gains a derived colour space if it has none); subtitle buffers get nothing from the VO, which is what 4.6 means.
  On macOS, CoreVideo hands out pool buffers, fresh or recycled, carrying one propagating attachment of its own (a horizontal disparity adjustment of 0), as VideoToolbox's buffers do, and nothing set on a buffer survives its return to the pool. iOS and tvOS are unverified (device check 59).
- **Layers released on main at teardown (4.16.5, 4.16.6; coordinator decision).**
  The VO's last references to the host layer and the subtitle layer are released on main, which keeps either layer from being deallocated on another thread.
  The release is queued to main asynchronously after teardown's synchronous hops, and teardown does not wait for it, so the synchronous hops of 4.16.6 are unchanged.

### 12.4 Decoder

**Frame attachments (replaces 5.7; decoder questions 5, 6 and 9).**
Vivid's decoder runs with frame threading: mpv opens VideoToolbox with `hwdec-threads` at its default of 4, and Vivid keeps that.
Under frame threading, today's engine runs no Dolby Vision specific step at frame output, so every VideoToolbox frame, `dvh1` included, gets pristine FFmpeg's attachments.
5.7 now requires exactly that, at every thread count.
From the frame's own colour fields, that step:

- sets primaries, transfer and matrix from the VUI, or removes them where the VUI leaves them unspecified;
- sets the chroma location from the frame (left by default for 4:2:0 HEVC, top-left when signalled);
- sets the pixel aspect from the sample aspect ratio, or removes it when that is unknown;
- removes gamma;
- derives a colour space from the result on iOS, and removes any colour space on tvOS, where pristine FFmpeg compiles the derivation out.

`DolbyVisionRPUData` and VideoToolbox's other keys are left alone.
Consequences:

- Profile 5 (VUI colour unspecified, the normal case): FFmpeg removes the PQ transfer VideoToolbox attached, and the VO's repair (4.4) puts it back, so the repair is load-bearing.
- Profile 8 whose VUI disagrees with the session's colour extensions (8.2 with an SDR BT.709 base, compatibility 0, 8.x with no VUI colour description, or 8.4 whose VUI is not HLG): the frame tags follow the VUI, or are removed where it has none, and then only the VO's repair adds PQ.
  The colour extensions of 5.2 still describe the session; hazard D3 concerns them only.
- On Apple TV no VideoToolbox frame carries a colour space: HDR10, HLG and Dolby Vision alike.
- Nothing in Vivid reads a decoded buffer's attachments: Match Content, the display criteria and the format hint come from mpv properties.
  The attachments reach only the layer, through the buffer and the format description the VO builds from it (4.6).
- Questions about which session's flags apply during a restart, to frames in flight across a hwaccel re-initialisation, or to deriving a colour space for `dvh1` frames on tvOS no longer arise, because the output step does not depend on the session.
- Tests must cover 4 decoder threads as well as 1; a single-threaded test cannot show the difference.

**Accepted difference: no sample of RPUs alone (5.5 item 2; decoder question 4).**
When a frame ends with its bitstream still empty (none of its slices reached the hwaccel and the packet carried no parameter set or SEI, for example after a reference-list failure on a corrupt stream, or an allocation failure), no RPU is appended and nothing is submitted, so the frame fails through pristine FFmpeg's invalid-data path, with no session restart.
Today's engine appends the RPUs anyway; VideoToolbox (measured on macOS) then reports bad data with no image, which flags a restart, and later frames fail with missing references until the next keyframe. mpv sees one error for the frame either way; the new behaviour fails fewer frames afterwards (12.8).

**Other answers to the decoder implementer's questions.**

- A `dvh1` format description that cannot be created (question 3): session start fails with pristine FFmpeg's format-description error before any session is attempted, and there is no plain HEVC retry, which follows only a refused session.
  At hwaccel initialisation the hwaccel fails to open and decoding continues in software.
  On a restart that frame fails, and every later frame fails for want of a session, with no further restart attempt, until mpv's tolerance (6.1) falls back to software after two keyframes in the error run or 240 errors.
- The profile 7 NAL filter (question 7): today it filters only the slice path, by stream class, on `dvh1` and retried plain sessions alike.
  It never removes anything in practice, because hevcdec never routes type 62 or 63 NAL units to the hwaccel; RPUs reach VideoToolbox only through the end-of-frame forwarding, and the enhancement layer never does.
  Filtering the parameter-set path as well changes nothing.
- The HLG base (question 8): profile 8 with a compatibility id of exactly 4, read unmasked.
  An id of 20 is not HLG for the colour extensions, even though the atom writes it as 4. Profile 7 is never HLG; it is presented as compatibility 1.

**VideoToolbox facts for the device checks.**
Measured on macOS, the same with both engines; iOS and tvOS may differ (device checks 62 and 63):

- VideoToolbox fails a `dvh1` frame whose RPU was stripped (no image), and FFmpeg then restarts the session.
  So an RPU skipped under 5.6 makes its frame fail at VideoToolbox's level, today as well; FFmpeg still submits the frame.
- VideoToolbox refuses a `dvh1` session for profile 8 with compatibility id 0 or 6 (bad data), so those streams take the plain HEVC retry.
  It accepts compatibility id 2, but then fails every frame (malfunction) when the RPUs carry 8.1 payloads.

### 12.5 libdovi

- **All six abort classes confirmed.**
  Each class in 5.13 was confirmed on CI by running unpatched 3.3.2 on its corpus entries, each in its own process.
- **Large counts depend on the platform.**
  Which very large Exp-Golomb counts make unpatched 3.3.2 abort depends on the platform's allocation behaviour, so a count that aborts on one host may not abort on another.
  The corpus must still show the class aborting on the test host, but an individual count value need not abort there.
  The patched build refuses every such count as a parse error (rule 5) on every platform.
- **A field holding the largest unsigned 64-bit value.**
  An Exp-Golomb code with 64 leading zeros parses to the largest unsigned 64-bit value, in a field that parsing only stores, so such an RPU parses.
  Unpatched 3.3.2's writer cannot encode that value: it first emits about 512 MiB of zero bits and then fails.
  Vivid's patch refuses to write such a field up front, before reserving anything.
  The result is the same write failure, so in FFmpeg's conversion the RPU is skipped with the stage and stripped warnings as today, only without the memory; the error text may differ (rule 3). libplacebo never writes, so its sequence is unchanged.
- **The header rule and conversion mode 4.** The header rule of 5.13 item 2 (no header when the display-management query would fail although the header says that data is present) changes a result on input that does not abort in one case only: an RPU without display-management data that has been converted with mode 4. Neither caller does that: FFmpeg converts with mode 2, and libplacebo does not convert.
  So rule 3 holds for both callers, and the comparison tests of 9.4 leave that case out.

### 12.6 Build and tests

- libdovi is built from source as the eleventh framework, `Libdovi`, with a pinned stable Rust toolchain (1.98.0).
  That toolchain ships a standard library for every slice's target, tvOS included, so neither a nightly toolchain nor a standard-library build is needed (8.4).
  The header, the pkg-config name and the exported functions are unchanged.
- The symbol closure and the app-style test link of 8.5 run on every slice.
  They found the missing CoreFoundation string helper that 2.11 describes, since fixed.
- An end-to-end test of the hardware decode error tolerance (6.1) through mpv needs host builds of libplacebo and libass from source.
  The libass host test now builds libass, FreeType, FriBidi and HarfBuzz for the build host (13.4), but nothing builds libplacebo for it yet, so the test is still deferred; device check 36 covers the behaviour meanwhile.

### 12.7 Device checks added to 9.5

59. **Pool buffer attachments** (12.3): in a debug session on iPhone and Apple TV, print the attachments of an upload buffer, a Core Image composite output and a subtitle buffer, both fresh and recycled.
    Expect only what 12.3 lists, plus at most CoreVideo's own disparity attachment, and nothing left from a buffer's earlier use.
60. **First feed against the loader** (12.1): high-bitrate E-AC-3 (near 6 Mb/s, with Atmos if available) from 0:00 and after seeks, over HDMI and over AirPlay, side by side with today's build: no `loader requested offset` error and no fallback at start.
    Compare the loader request lines, the `item status` lines and the `compressed clock engaged after` times with today's build.
61. **Dolby Vision frame attachments** (12.4): in a debug session of today's app, read `hwdec-threads` (expect 4).
    Then, in both builds, on profile 5, 7 FEL, 7 MEL, 8.1 and 8.4 titles and an 8.x title with a missing or SDR VUI colour description, print a decoded buffer's attachments where the VO enqueues it.
    They must match, including the chroma location and, on Apple TV, the absence of a colour space.
62. **Profile 8 sessions by compatibility id** (12.4): profile 8 with compatibility id 0, 2 and 6 on Apple TV and iPhone.
    Record whether the `dvh1` session is accepted, refused (one retry warning, then plain HEVC) or accepted with failing frames, and compare with today's build.
63. **Frames without their RPU** (12.4, 5.6): if a profile 7 title with an RPU that libdovi rejects without aborting is available, record whether VideoToolbox fails that frame and the session restarts, and compare with today's build.
64. **Picture in Picture on frames Core Image cannot wrap** (12.3): ProRes 4444 with alpha, with subtitles, in Picture in Picture on iPhone and iPad.
    The picture stays while a cue shows (the cue itself is missing, as today), and nothing else differs from today's build.

### 12.8 Accepted differences found after implementation

These are accepted in addition to 7.3.
Everything else must still match today's engine.

| Area | Today | Now | Why accepted |
| --- | --- | --- | --- |
| Audio output: the asset or item cannot be created at `start` (12.1) | No check: no item, every feed step does nothing, and audio stalls until a later `reset` and `start` | A fatal line and a fallback to PCM | Unreachable in practice, and the new path plays audio |
| Decoder: the frame's bitstream is empty at frame end (12.4) | The RPUs are submitted alone; VideoToolbox reports bad data and the session restarts | Nothing is submitted; the frame fails without a restart | An error path only; mpv sees one error for the frame either way, and fewer frames fail afterwards |

## 13. Amendments after the fix rounds and the library work

Recorded after the video output's two further fix rounds and their behaviour re-checks against today's engine, the integration of the audio output, video output and decoder work into the pipeline (`10faa2a` on `experiment/lucid-engine-build`, CI run 38400124717), a parity check of those integrated binaries against today's engine, the libass work (`experiment/lucid-engine-libass` at `6884b24`) and the libraries built from upstream source (`experiment/lucid-engine-libs` at `ac945ce`).
As in section 12, everything here is behaviour and decisions.
Where this section differs from an earlier one, section 12 included, this section wins.

### 13.1 Video output

**Pacing summary (4.8.2, 4.18, 12.2).**

- The largest phase error is sampled only on frames that reach the slew decision of 4.8.2: a frame with a valid media time and a valid anchor, with neither playback nor the timebase marked paused, and whose nominal rate did not change on that frame.
  It is sampled before the 50 ms test, so a frame whose error is above the re-anchor limit after a valid anchor still counts.
- So these are never sampled: the first frame after creation, a reset (every seek), a resume or a recovery; every frame while paused, paused redraws included; and the frame that adopts a new nominal rate.
- A first implementation sampled every frame that kept its nominal rate.
  That put the media position (seconds to minutes) into the figure of every window with a start, seek, resume or recovery, and a paused redraw's error into others.
  Trial traces only, but the figure is meant to be the servo's real error, so the rule above is required.
- Recoveries alone never trigger the summary line.
  A window whose only event is a recovery, for example the forced presentation-resume recovery in host mode on tvOS, logs nothing; the same window with one deadline drop logs one line.
  The line may report a recovery count as an extra field (12.2).
- A timebase marked paused while playback is not cannot happen (pausing sets both marks, and every other step sets the timebase mark from playback's), but such a frame counts as paused.

**Switching Picture in Picture compositing off (4.14.9, V15).**
The rewrite composites hardware frames into the decoder's own buffer and keeps the original pixels of the rows it changes (12.3).

- An option refresh that turns compositing off does what 4.14.9 step 3 lists and nothing more.
  It writes no video buffer, so the displayed decoder buffer keeps its burned-in cue, as today, until the next frame or redraw.
- The kept rows are written back only immediately before that same buffer is presented again (the next redraw while paused, for example), so that sample shows the decoded picture with no cue.
- If a different buffer is presented first, or the VO is torn down, the kept rows are released and the composited buffer is not written.
- Off, then on again, then a redraw with the same cue blends the cue exactly once and writes no row.
- The kept rows of a buffer are freed whenever they are written back or let go.
  The VO holds a reference to the last composited decoder buffer until a frame with a different buffer is presented, or teardown; this adds no memory in practice, because the display layer holds that buffer while it is on screen or queued.
- A first implementation wrote the kept rows back at the switch, into the buffer on screen, where the system may pick up the write at once, part way or not at all.
  Today never writes there.
  The rule above is required.

**Same-buffer redraw with compositing on.**
When the buffer to present is the one the VO last composited into (a paused redraw, a cue change while paused, a resize while paused):

- The VO builds the new composite away from the buffer: in scratch memory covering the union of the old and new blend rectangles (its corner rounded down to even coordinates), starting from the kept original rows, blended once with the arithmetic of 4.14.7.
- It then writes into the buffer only the rows whose bytes change, each once.
  An unchanged cue writes no row.
- Every presentation therefore equals the current cue blended once over the decoded picture, and the displayed picture never passes through a state without its cue.
- The rewrite writes the luma and then the chroma rows that gain the new cue first, and then the luma and then the chroma rows that only lose the old one.
  For a moment a row can carry the new cue's luma with the old chroma: accepted (13.8).
- This replaces 12.3's wording "writes them back before the same buffer is blended again or enqueued again".

**Order against the readiness wait.**
The composite, including a redraw's rebuild, is still made before the readiness wait, as today.
A redraw that is then dropped leaves the decoder buffer with the new cue blended once, where today leaves the new cue over the old composite.

**Error paths (accepted, 13.8).**

- **Core Image fallback on a buffer that carries the previous composite.**
  When the YUV composite cannot be made (the decoder buffer or the subtitle canvas cannot be locked, the scratch or kept-row store cannot grow, there is no canvas, the drawn box is empty, or the blend rectangle maps to nothing), the rewrite first writes the kept rows back, so the buffer shows the decoded picture.
  It then takes the Core Image fallback from that clean picture; if Core Image cannot be used either, the sample is the decoder buffer with no cue.
  Today renders Core Image over the buffer as it stands (the old cue under the new one), or sends the old cue alone.
  On these error paths only, the displayed picture can be without its cue for a moment: on a Mac, the write-back plus the Core Image render took 10.5 to 11.3 ms at 4K, before the readiness wait and display latency.
- **A decoder buffer that cannot be locked for writing.**
  Today falls back to a pool copy with the YUV blend; the rewrite goes to Core Image (RGB output).
  A failed kept-row allocation does the same.
  Lock failures on IOSurface-backed buffers do not occur in practice.
- **Kept rows that cannot be written back** because the buffer cannot be locked: the rewrite logs an error (4.18, wording free) and leaves the cue in the buffer, where a later composite blends over it, as today's would.

**Other harmless differences (13.8).**

- The rewrite logs the missing-layer line (`wid` −1) at verbose while mpv is autoprobing video outputs and at error otherwise; today always logs it at error.
  Vivid always sets `vo=avfoundation` together with `wid`, so mpv never probes and the line never appears.
  Error level throughout would be exact parity.
- The rewrite closes a pacing window at the end of `flip_page`, after that flip's frame is presented, so the frame presented in a window's closing flip counts in that window; today it counts in the next one.
- Two microsecond-scale races in the readiness wait.
  A renderer that becomes ready just after the wait's first readiness check, microseconds before its first give-up test, can proceed at once today, and proceeds after one more 1 ms poll in the rewrite.
  When a recovery inside the first pass runs past the deadline and the layer is then not ready, the two may log different drop kinds ("already past" against "reached while waiting"), and a frame that proceeds after such a recovery without a sleep may be counted as a ready-wait in one and not the other.
  Drop counts are the same.
- Production code holds a per-row observer hook (a null check per written row) and a Core Image state accessor, for host tests only; the output sets no observer.

**What the re-checks measured** (host comparisons with today's code, on a Mac):

- Timing: the estimator (800,000 fuzzed frames), speed-change adoption frames, per-frame anchors, rate writes, sample times and phase-error sampling are identical to today's; readiness decisions, drop counts, drop kinds, recovery logs and times are identical.
- Pixels: 11,744 picture-path checks identical.
  The rewrite's blends and uploads are bit-identical to today's (exhaustive libass and BGRA blend sets, 20,000 fuzzed blends and 3,000 fuzzed uploads) and faster: 1.4 to 4.8 times for the blends and up to 11% for the uploads.
- A first composite of a new frame costs about 1.1 to 1.25 times today's in-place blend (0.63 to 0.69 ms against 0.55 to 0.57 ms for a 2000 by 250 cue at 4K).
  The cost of a same-buffer redraw and its memory are in 13.8.
- Similarity: the fix rounds' code is independent of today's.

### 13.2 Decoder: a Dolby Vision configuration that cannot be added

- **The line.**
  The rewrite's FFmpeg Dolby Vision patch logs one line at `AV_LOG_ERROR` (5.9) when it cannot add the Dolby Vision configuration to the decoder specification of a `dvh1` session.
  Its wording is free and currently reads "Could not add the Dolby Vision configuration to the decoder specification".
  The app receives it with the prefix `ffmpeg/video`, after the codec name (`hevc: `), at level `error`, in Release and trial builds alike.
  It contains no fault substring of 2.8, so the adapter records nothing, and nothing else in Vivid reacts to it.
- **When.**
  At most once per failed Dolby Vision session start: hwaccel initialisation, re-initialisation after a parameter change, or a pristine restart, at any decoder thread count.
  The only way to reach it in practice is a failed allocation of the 24-byte configuration record while a session starts, for HEVC with a usable profile 5, 7 or 8 record (5.1). iOS and tvOS normally end an app under memory pressure long before an allocation that small fails.
- **What follows.**
  Pristine FFmpeg's own decoder specification error (also `AV_LOG_ERROR`); the session start then fails before any format description or session is made.
  There is no plain HEVC retry, which follows only a refused session (5.3).
  - At hwaccel initialisation, pristine FFmpeg's hwaccel set-up error follows, the hwaccel fails to open and mpv continues in software (`hwdec-current` `no`), as 12.4 already says for a format description that cannot be created.
  - At a restart, that frame and every later one fail for want of a session, without another restart, until mpv's tolerance (6.1) falls back to software.
- **Today.**
  Today's engine leaves the configuration atom out silently in the same situation and attempts the `dvh1` session without it.
  What VideoToolbox then does was not measured.
  Inferred: a refused session takes today's plain HEVC retry for profiles 7 and 8 and goes to software for profile 5; an accepted one decodes without the configuration.
  Accepted difference (13.8): unreachable in practice, and an error path in both engines.
- The patch's own description now says it logs two error lines in this case.
- **Test** (host, behavioural, part of `vt_glue_tests` since release `0.1.0`): inject a failure of that allocation for profile 5, 7 and 8 records, at hwaccel initialisation and at a forced restart, at 1 and 4 decoder threads.
  Per failed start expect exactly the new line once and then the specification error once, both at `AV_LOG_ERROR`; no format description and no session creation; no plain HEVC attempt; at initialisation the hwaccel fails to open, at a restart later frames fail without another start; and no line on this path contains a fault substring.

### 13.3 Integrated parity

The integrated binaries at `10faa2a` (all four slices, eleven frameworks) were compared with today's engine: its LGPL reference builds of Libmpv and FFmpeg for the two device slices, and today's shipped package for libass, dav1d, libdovi and the simulator slices.
Host comparisons drove both sides' sources or binaries through the same scenarios.
No regression was found.

| Area | Verdict |
| --- | --- |
| Configuration and symbols | Matches today, apart from the expected and cosmetic differences below. All four slices pass the symbol closure and the dead-stripped test link. FFmpeg's configuration string, licence strings and component sets equal today's LGPL device engine's. On tvOS, every FFmpeg and Libmpv object outside the rewritten and dropped parts has today's code and constants, including the kept E-AC-3 carrier rate, output-chain wake and hevcdec log levels. |
| Audio output | Matches today. The same 30 scenarios on an iOS-like and a tvOS-like host build: after normalising the lines whose wording 2.9 leaves free, 25 (iOS) and 22 (tvOS) are identical, and the rest differ only as listed below. |
| Decoder and Dolby Vision | Matches today in Vivid's configuration (4 decoder threads): across 49 scenarios against real macOS VideoToolbox, every session creation, property, sample, decode call, callback, libdovi call, frame count and per-frame attachment is identical; only free-wording FFmpeg lines differ, with equal counts. At 1 thread Dolby Vision frames differ by design (12.4). The VO's pixel-aspect and Dolby Vision repair steps give identical buffers and format descriptions in all 21 combined scenarios. |
| Video output | Matches today, apart from deliberate difference 7.3 item 1 and the accepted error paths of 13.1: timing and pacing 0 differences, picture path 11,744 checks with 0 mismatches. |
| libass | Pixel-identical on the parity corpus (23,280 renders, and 8,410 in Vivid's configuration), but unpatched upstream reported static content as changed on every frame and repeated font fallback on every frame. Since resolved by the libass series (13.4). |

The CI run passed 265 checks per slice, which include the binary checks of 8.5 and items 1 to 4 of 8.6.
Its test steps and jobs passed alongside: the 140 audio vectors, the decoder suites (534, 199,060 and 3,921 checks), 1,920 video output cases (in the `ios-arm64-simulator` job) and the libdovi corpus (its own host job).

Differences it saw, all decided or harmless:

- **Expected (7.1, 7.4):**
  - no `moltenvk` meson option or feature, and `-Dgpl=false`; against the shipped package, FFmpeg without its GPL, version 3, OpenSSL and `delogo` parts;
  - libavfilter's audio frame pools as upstream (FFmpeg 0020 dropped);
  - no spdif refusal in `ao_audiounit`, no `sub-video-rect-aspect` and no MoltenVK context;
  - no `list_devs` on iOS and tvOS;
  - version strings and the source paths in FFmpeg's assertion texts.
- **Accepted (12.8):** the AO's fatal line and PCM fallback when the item cannot be created.
- **Harmless:**
  - On tvOS the option table registers `ao-avfoundation-max-lookahead` last instead of first.
    The order cannot be observed.
  - The block-refusal line's wording, which 2.9 leaves free: same level, same position, no fault substring.
  - Bounded tvOS PCM: the order of calls inside one AO-queue block, extra calls that stop the renderer requesting data (bounded mode never uses readiness callbacks), and no synchroniser created when a replacement renderer cannot be created.
    No log line, rate change, enqueue, read, reload or notification outcome differs.
  - Zero-length or already complete loader requests are finished before the window and write-head checks, the reverse of 3.4.4's order, so such a request below the window or beyond the write head succeeds silently, where today refuses it (an error line with a fault, or a verbose line).
    Believed unreachable, because AVFoundation is not known to send zero-length requests.
    Optional fix: test the window base and the write head first.
  - The bounded tvOS PCM code is compiled into the iOS slices too, and is unreachable there because `max-lookahead` does not exist on iOS.
    All the frozen formats (25 then, 27 since mpv patch `0017`, 28 since `0018`) are in every slice's Libmpv, where today's iOS Libmpv lacks the five bounded-PCM lines.
  - The compressed asset URL is one fixed URL per format, with a scheme and host of the rewrite's choosing (12.1).
  - libavcodec's AV1 and VP9 VideoToolbox hwaccel objects differ in constant data only, with the total size unchanged.
    Inferred, not proven: the recorded size of the shared VideoToolbox context, which the Dolby Vision patch extends.
  - The link set needs Core Image again (the VO) and Security (Secure Transport), and no OpenSSL.
  - Cosmetic: module maps now end with a newline; prefix paths in FFmpeg's `config.h`; `8.0.1` instead of `n8.0.1` in FFmpeg's version header; libass's public header differs from today's, which today's patches change; Libmpv holds an empty CoreAudio properties object; Libdav1d records SDK 26.5 instead of 17.5.
    A `-Wundef` compiler warning in mpv's `ao_coreaudio_chmap.c` is shared with today's build.
- **Not covered by host comparison** (the device checks remain the test): real AVFoundation behaviour (item readiness, loader request patterns, AirPlay clock parking, HDMI passthrough, route changes, the audio session), iOS and tvOS VideoToolbox, real display layers and Picture in Picture, long-session memory, device fonts and libass cost on devices, and anything in the background.
- **Evidence the comparison did not keep** (low risk): cost and memory figures for the same-buffer composite at that commit (13.1 and 13.8 give the re-checks' figures); the decoder configuration sweep and the malformed-RPU corpus spliced into streams, last run before the 12.4 rework; section comparisons for the iOS and simulator slices and for duplicate-named FFmpeg objects; the local link exit codes; the raw traces behind the decoder log-line counts (equal counts do not prove equal levels; a scan of the patched sources shows the levels of 5.9).
  The subtitle comparison has not been re-run against FreeType, FriBidi and HarfBuzz built from source (13.5).

### 13.4 libass

**Today's library.**
Today's libass is upstream 0.17.5 with three third-party patches (7.1).
What it does, observably:

- an event without time-dependent overrides reports no change from frame to frame while it stays on screen, including a sign with a vector clip and a SubRip line in Vivid's background-box style (`BorderStyle` 4);
- font fallback for such an event is searched once, not on every frame, including characters no font covers and characters whose suggested font file cannot be opened;
- symbol fonts (Webdings, Wingdings, Wingdings 2 and 3) given text beyond their symbol range fall back to another font, as upstream master has since commit `057a5334`;
- when an event's first render gives up on characters whose suggested font cannot be opened, and a later character of the same render adds a face that covers them, it keeps the missing glyphs for that event's life; a later event with the same text is laid out afresh and is correct;
- it renders on every CPU by default, and its output is byte-identical with threading on and off.

**Unpatched upstream** (0.17.4, 0.17.5 and master alike) draws the same pixels on the parity corpus, but:

- It reports a change on every frame for a static vector-clipped sign and a static boxed SubRip line, because it rebuilds their images into new buffers every frame.
  Through the VO that is a re-render, and on the separate layer a new subtitle sample, on every frame.
  Measured on a Mac with the new VO: a boxed line costs 0.11 ms per frame median (0.65 ms p99) at 1080p and 0.31 ms (2.29 ms) at 4K on the separate layer, and 0.64 ms and 2.48 ms extra in Picture in Picture; a vector-clipped sign costs less in every mode; today's cost is about 0.001 ms.
  An Apple TV 4K (A15) is estimated at two to four times those figures.
- It searches font fallback again on every frame for every character without a usable font: about 0.11 ms per uncovered code point and about 0.4 ms per CJK character answered with a font file the process cannot open.
  On a Mac, where the PingFang files cannot be opened, that is 2.2 ms per frame for a mixed CJK SubRip line under Vivid's default font, 6.6 ms with Vivid's font set to PingFang SC, and 18 to 44 ms for authored files whose styles name PingFang or Hiragino; with mixed CJK text, 116 of the 180 font families Vivid's picker offers there repeat the search.
  iOS and tvOS 18 and later have the same PingFang file.
  FreeType 2.15.0 with its HVF driver opens it from iOS and tvOS 18.4 (see `0012` below and the [build guide](../cores/lucid-engine-build.md#chinese-subtitles)); how it draws on a real iPhone and Apple TV is device check 65.
- The repeated messages are libass warnings (its level 2), which mpv logs at `info`: trial builds receive them, Release builds do not, and the adapter ignores them either way.
- It differs from today's symbol-font behaviour (0.17.5 lacks `057a5334`), and in the CJK case above it shows the real glyphs from the event's second frame.

No upstream release or merged commit changes the first two points; upstream treats false change reports as acceptable.

**The series built now** (decided under blurbery's permission; 8.2):

1. `0001`: upstream libass commit `057a5334` ("ass_font: improve symbol font base offset", merged with upstream pull request #946, in no release yet), unchanged, with its upstream attribution.
   A symbol-encoded font's base offset is worked out from its character map instead of always being 0xF000, so symbol fonts given text beyond their range behave as today's.
2. `0002`: upstream libass pull request #951 ("render: cache rendered events") at its head commit `f96a521`, unchanged, with its upstream attribution; it was open, not merged, when taken.
   Events that do not depend on time (no `\move`, `\fad`, `\fade`, `\t`, karaoke or scrolling effect) are rendered once, and their finished images reused while nothing they depend on changes.
   The key is the event's text, style and margins plus an exact snapshot of the renderer's settings and the track's state.
   Entries are evicted least recently used beyond a 32 MiB budget, and dropped when the renderer is reconfigured or freed.
   So static events report no change and repeat no font search.
3. `0010`: Vivid's own patch (ISC), on top of `0002`, changing only that cache:
   - **Unresolved glyphs are kept per event.**
     A glyph is unresolved when no face provides a printable character after the fallback search.
     Output with an unresolved glyph is never shared between events: another event with the same text renders its own text once, with the faces that exist then, and never inherits a missing glyph.
   - **A face addition re-renders affected events once.**
     When any font gains a fallback face, each event whose cached output has an unresolved glyph is rendered once more, on its next frame, or on the same frame if it is rendered after the face was added.
     Glyphs the new face covers then appear when unpatched upstream shows them: in the CJK case above, from the event's second frame, where today keeps them missing.
     This costs at most one extra render, and one extra change report, per added face, and nothing while no face is added.
     A glyph that still cannot be resolved is not searched for again on later frames.
     Output without unresolved glyphs stays shared and unchanged, since a new face is appended and glyphs that were found keep their face.
   - **Effect is part of the key**, so an event with a Banner or Scroll effect never reuses the static output of an earlier event with the same text and stands still.
   - **Cloned images copy their type** from the image they clone (`0002` leaves it unset; mpv never reads it).
   - **The cache is emptied on every state-generation change**, that is whenever the snapshot of settings and track state changes (the shaper, line spacing, margin use, or the track's styles or header, for example), as well as on reconfiguration and when the renderer is freed, because entries of an older snapshot can never match again.
     The 32 MiB budget still bounds it in between.

   Everything else behaves as `0002` does: unchanged static output reports no change, and every real change reports the same value as before.
4. `0011`: Vivid's own, two memory fixes that change no output.
   `ass_set_selective_style_override` gives the override style a fixed name instead of keeping the caller's pointer, which `0002` would read on every frame.
   The bracket type array is always allocated, so turning bracket matching on after text has been shaped does not write through NULL.
   Vivid does neither. Another user of the package can, the second through mpv too, by turning `sub-ass` off while a native ASS track shows.
5. `0012`: Vivid's own, for fonts whose weights are named instances of a variable font, as PingFang's are since iOS and tvOS 18.
   `ass_face_open` finds a font in a collection by its PostScript name, and upstream compares that name only with each face's default instance.
   The patch compares it with the face's named instances too, selects the one that matches, and puts that instance's weight in the face's OS/2 table, which libass matches fonts by and decides on faux bold with.
   A font that is alone in its file, that has no named instances or that is opened by index is opened as before.
6. Rendering stays on one thread; no threading change is carried.

**Required outcomes.**
Any implementation meeting these is acceptable; they are what the series was built and is tested against:

1. An unchanged static event keeps identical images (geometry, colours and bitmap bytes) from frame to frame and reports no change, while nothing it depends on changes (renderer settings, frame and storage size, track header, styles, fonts).
   This includes vector clips, inverse vector clips, rectangle clips and border-style-4 boxes.
2. Every real change is still reported, with today's value (0, 1 or 2) per render: moves, fades, transforms, karaoke, scrolling, animated clips and box colours, fading boxes, events appearing and leaving, and collision shifts.
   No render ever reports no change when its images differ from the previous render's.
3. For static events, font selection runs once per appearance: the characters that resolve, the faces chosen and the glyphs drawn equal today's on the first frame, apart from Chinese in PingFang, which today's engine cannot open (`0012`), and an unresolvable search is not repeated while the event is unchanged on screen.
4. A reused render never outlives a change in the faces available to it (the face-addition rule above), and two events with identical text never share a missing glyph.
5. Memory stays bounded and is released on reset and on settings changes.
6. Animated events behave as unpatched upstream (and today) do, including repeating an unresolvable font search on every frame.
7. A static event with unresolved glyphs searches for them once per appearance, plus once per added fallback face, whatever the cache pressure (below).

**Acceptance tests.**
The libass host test job (`lucid.py test-libass`) builds libass for the build host five ways (upstream; `0001` only; `0001` and `0002`; the whole series; the whole series under AddressSanitizer), against FreeType, FriBidi and HarfBuzz at today's versions built for the host, and renders each scenario through every build:

- **Steady:** an opaque-box and a background-box SubRip line, signs with a vector clip, an inverse vector clip and a rectangle clip, an outlined line with a shadow, a drawing, a plain line, and all of them together, 240 frames each at 1920x1080 and 3840x2160.
  The patched build reports no change after the first render and repeats its images (the second render's, when a face was added at the first).
  Upstream must report a change on every frame for the background box and the vector clips.
- **Dynamic:** moves, fades, transforms, karaoke, animated clips and box colours, collision shifts, events appearing and leaving, and Banner and Scroll effects: upstream's change value on every frame.
- **Mixed** static and animated events: a change whenever the frame looks different.
- **Pixels:** styles, override tags, clips and drawings, 3D transforms, vertical Japanese, Arabic and Hebrew, emoji, wrapping styles, recurring lines, the same text with different effects, a code point no font has, layers and collisions, at 1080p and 2160p: upstream's drawing on every frame.
- **Symbol fonts** with Latin, Cyrillic, Greek, CJK and Arabic text: what `0001` alone draws.
- **Fallback:** a script whose suggested font file cannot be opened, a face added later in the same render and by a later or an earlier event, recurring lines with and without a face added between them, and a font file that appears while a line is shown: upstream's drawing on every frame (except while a newly appeared file is not yet added as a face); one search per unresolved glyph; one extra change report per added face and none after; a recurring line renders its own text.
- **Memory:** 400 distinct boxed lines at 2160p, resets and settings changes: the cache peaks between 24 and 40 MiB, its extra memory over upstream stays bounded and does not grow, and it is empty after every reset and settings change.
- **Every scenario:** every build finishes; the AddressSanitizer build gives exactly the patched build's results; a frame that looks different reports a change; a frame that reports no change repeats the previous images; every image has a valid type where no background box is drawn.
  Wherever no fallback search failed (and apart from the different-effects scenario and Chinese in PingFang, whose weight `0012` corrects), the patched build gives exactly the results of `0001` plus `0002`, so `0010` changes nothing else.
- **Result** on the libass branch (CI run 38433199206): 72 scenarios through all five builds, 8,862 frames per build, 9,532 checks, all passed.

The comparison with today's library itself needs today's binary, so it is the dirty side's review.
It checks: every composite of the parity corpus and of the three-size, two-parse-mode run identical to today's (the `type` field ignored), except renders after an event's first render had missing glyphs, which must equal upstream 0.17.5's; every change report equal to today's, apart from one extra right after a fallback face is added; 240 steady frames per static case at 1080p and 4K; no false negatives; for every font family, today's output with Latin text on every frame, and with mixed CJK text today's first frame and upstream's last; symbol fonts equal to today's; per-frame cost of static lines with unresolved characters within 0.01 ms of today's; and through the new VO, no repack, render or subtitle enqueue after the first frame for a static boxed line or vector-clipped sign, at 1080p and 4K, on the separate layer and in Picture in Picture.

**Review against today's library.**
The series at `6884b24`, built for a Mac host, was compared with today's library rebuilt from source, which reproduces today's shipped binary render for render:

| Item | Verdict | Numbers |
| --- | --- | --- |
| 1. Pixels | Matches today, with the allowed exception only | The Vivid-configuration corpus (8,410 renders) and the three-size, two-parse-mode run (23,280 renders) are byte-identical to today's, change reports and image types included. In the CJK corpus (9,730 renders) 147 renders differ from today's, every one equal to upstream 0.17.5's (the missing-glyph exception). |
| 2. Change reports | Matches today, with the allowed extras only | 0 differences in the first two corpora. CJK corpus: 3 extra changes, each on the render right after a fallback face was added and each a real content change. Acceptance file: identical to today's at 1080p and 4K (720 renders each, all ten segments). The branch's own 72 scenarios: 10 extra changes, each right after a face was added and each a real change. |
| 3. Steadiness, false negatives and fonts | Matches today, with one condition that could regress (below) | 12 steadiness runs of 240 frames: every frame equal to the first, or to the second when a face was added, with no change and no font message after frame 2. No false negative in about 67,000 renders. All 180 font families: with Latin text equal to today's on every frame; with mixed CJK text equal to today's on the first frame and to upstream with the symbol-font change on the last, with no font message after frame 2. A recurring CJK line shows its real glyphs (area 79,070 at 4 s, as today and upstream). |
| 4. Cost | Matches today; could regress under the same condition | Static fallback cases: median 0.000 ms per frame after the first frame, against today's 0.000 to 0.003 ms; the one-off re-render on frame 2 after a face is added costs up to 9.7 ms on a Mac, which upstream pays on every frame. Animated CJK with fades: 43.42 and 43.68 ms against today's 43.90 and 43.94 ms (1080p and 4K). Through the new VO: no repack, VO render or subtitle enqueue after the first frame for a boxed line, a vector-clipped sign and an outlined line, at 1080p and 4K, on the separate layer and in Picture in Picture. |
| 5. The implementer's choices | Effect in the key: matches today. Cloned image types: match today. Emptying the cache on every state-generation change: harmless and better than `0002` alone (it only releases memory; mpv's unchanged per-frame settings do not move the generation, so steady playback never empties it). Re-rendering after any face addition: harmless, the allowed extra. A font file appearing on disk while a line shows: harmless, every frame equals today's or upstream's output. Memory: harmless (below). Eviction of the shared record that marks output with unresolved glyphs: could regress (below). | |
| 6. Similarity of `0010` with today's patches | Independent | 0 of 78 lines of 20 or more characters shared; 7 of 124 winnowing fingerprints (5.6%), of which only 1 is not upstream code (a forward declaration dictated by upstream's signature); no token run of 20 or more tokens, where the independently written upstream pull request #951 has 13, up to 60 tokens, against the same reference; no shared comment apart from libass's ISC licence text. No rewording is needed. |

**Required: unresolved glyphs are searched once, whatever the cache pressure.**
The review found one behaviour the series must change.
When more than about 32 MiB of static images is on screen at once (four full-frame translucent drawings at 4K, for example), the cache budget evicts, at the start of every frame, the shared record that marks output with unresolved glyphs, although the event's own images are still in use.
A static event with unresolved glyphs is then rendered and searched again on every frame: 1, 3 and 39 font messages and 0.11, 0.36 and 4.3 ms per frame on a Mac for an unassigned code point, an emoji line and CJK under a font that cannot be opened, where today logs nothing after the first frame and costs 0.003 to 0.004 ms.
Change reports and pixels stay correct.
The case is rare, but it repeats on every frame while it lasts.
The rule the series must meet:

- A static event with unresolved glyphs searches for them once per appearance, plus once per added fallback face, whatever the cache pressure.
  Its reuse must not depend on bookkeeping that the cache budget can evict while the event's own images are in use.

Test (host, behavioural): render at 3840x2160 with storage 3840x2160, 120 frames at 24 fps, four static full-frame drawings (on a 1920x1080 script) with alpha `&HE0&` and no border or shadow, plus one static plain line containing U+0378.
Expect no fallback message after frame 2; a per-frame median within 0.01 ms of the same run without the U+0378 line; no change after frame 2, and at most one change on frame 2, only when a fallback face was added on frame 1. Repeat with an emoji line instead, and with a CJK line whose style names a family whose font file cannot be opened.

**Accepted differences from the review** (13.8):

- **Missing glyphs replaced from frame 2**, as upstream does (above): 147 renders and 3 extra changes in the CJK corpus, and 112 of 180 families with mixed CJK text.
  It costs one extra change report and one repeated search on frame 2.
- **Face additions by other events.**
  After another event adds a fallback face, each event holding unresolved glyphs is rendered once more.
  For a boxed or clipped event this can report one change with nothing visible changing, and it repeats the failed search once per added face.
  Bounded.
- **Symbol fonts with several events.**
  The first frame equals today's single-threaded result, which is one of the outcomes today gives; today's own first frame varies from run to run with its render threads.
- **Memory.**
  About 11 to 14 MB more than today with boxed lines, because the cache keeps past events' box images, and about 1 MB or less with plain lines; bounded and flat, not growing.
  The cache's own accounting peaked at 34.4 to 36.6 MB in film-length runs.
  No leaks, and no AddressSanitizer report in 82 scenario runs.
- **The type of background-box images** is left indeterminate by upstream libass, and the series copies it as it is. mpv never reads it.
- **Log volume.**
  1,191 lines against today's 1,171 in the Vivid-configuration corpus: the emoji file's search on frame 2.
- **Also harmless:** two renderers drawing the same track could share, or keep resetting, the per-event bookkeeping, which mpv never does; and a glyph that draws nothing but that the font lacks (a variation selector or a joiner, for example) counts as unresolved, so its event's output is not shared and is re-rendered after face additions, with no visible effect.

**Threading (open, 11.2).**
Measured on a Mac with synthetic heavy karaoke and typesetting: single-threaded libass costs at most 4.3 ms per frame at 4K (fully animated karaoke), against 1.5 ms for today's library on six threads.
With the series, static-heavy typesetting costs what today's library costs on one thread.
At 4K the VO's own canvas work costs more than libass in both engines.
Estimated for an Apple TV 4K (A15), animated 4K karaoke: about 8.3 ms for libass against 2.9 to 5.1 ms today, with 14 to 27 ms of VO canvas work in both.
Device check 46 decides.

### 13.5 Libraries built from upstream source

This section describes releases up to `0.3.0`.
Release `0.4.0` drops Little CMS, MoltenVK, shaderc and libbluray with its patch (14.3), release `0.5.1` moves FreeType to 2.14.3, and release `0.5.3` moves it to 2.15.0 with its HVF driver (`0012` in 13.4).

- **What changed.**
  The eleven libraries that came from the previous third-party build (FreeType 2.12.1, FriBidi 1.0.12, HarfBuzz 8.1.1, libunibreak 6.1, libplacebo 7.351.0, Little CMS 2.17, MoltenVK 1.4.1, shaderc 2025.5, uavs3d 1.2, libbluray 1.4.0 with libudfread 1.2.0, and uchardet 0.0.8) are now built by Vivid's pipeline from their upstream sources for all four slices, at today's versions and with today's options, features, flags, assertions, optimisation and per-library deployment targets (`experiment/lucid-engine-libs`, CI runs 38425539055 and 38434702061).
  None of them comes as a prebuilt binary any more.
- **Reached in Vivid's playback:** FreeType, FriBidi, HarfBuzz and libunibreak (libass, so every text subtitle); libplacebo (its CPU colour utilities, and the Dolby Vision metadata path through libdovi, 5.13); uchardet (text subtitles that are neither UTF-8 nor marked by a byte-order mark); uavs3d (AVS3 video, decoded in software).
  Little CMS, MoltenVK, shaderc and libbluray are linked but not reached, although MoltenVK's and glslang's static initialisers run at launch.
- **Kept as today, because they decide output:**
  - the exact versions;
  - FreeType without PNG, brotli, bzip2, HarfBuzz integration and mmap, and with the system zlib, so colour bitmap emoji do not render in subtitles and WOFF2 fonts do not load, as today;
  - HarfBuzz with every optional backend off and its built-in Unicode data;
  - assertions on in HarfBuzz, libplacebo, Little CMS and libunibreak, and off in the CMake builds and MoltenVK; libunibreak unoptimised;
  - libplacebo with libdovi and Dolby Vision support;
  - uavs3d with 10-bit decoding and its arm64 assembly;
  - the pkg-config names and versions consumers resolve, including `vulkan` 1.4.334 and the combined shaderc library;
  - the frameworks' names, module maps, header layout and Info.plist values, apart from the identifier prefix.
- **Vivid's own patches**, each under its library's licence:
  - **libbluray `0001`** (LGPL-2.1-or-later), needed to build for iOS and tvOS, with today's two effects there.
    There is no DiskArbitration lookup: the mount point of a block device is not looked up and none is found, and only CoreFoundation is linked.
    The Java home lookup never starts a helper process and behaves as if process creation had failed, so it finds no Java home. macOS builds are unchanged.
  - **uavs3d `0001`** (BSD-3-Clause): uavs3d's version header is fixed for tag 1.2 without Git history, so its build number, version (`1.2.1`), release type and pkg-config version are today's. The commit id in the start-up line uavs3d prints to standard output is uavs3d's own commit for the tag, instead of today's third-party build identifier.
  - The other nine are built unpatched.
    Today's build fix for libplacebo's code generator (an upstream commit with no effect on the generated code) and today's edits to SPIRV-Tools command-line tools that are not built are not needed.
- **MoltenVK.**
  Built with its SDK-gated feature paths compiled out, as today.
  Today's build never detects Apple GPU family 9; the new build detects it as upstream does.
  Accepted: Vivid never creates a Vulkan instance, so this is unreachable.
- **Checks** (683 per slice): each library against what today's build of it ships (form, minimum OS, Info.plist, module map and headers; defined global symbols by visibility, which equal today's exactly; weak definitions and imports, with the recorded toolchain differences; pkg-config files; the configuration read back; the per-library facts above).
  Vivid's own libraries built against these are byte-for-byte identical to those built against today's library binaries.
- **Accepted differences:**
  - **Toolchain:** Xcode 26.6 and its SDKs instead of Xcode 15.4 and SDK 17.5.
    Exported symbol sets equal today's. Weak-definition counts differ for HarfBuzz, shaderc and libplacebo, and a few imports differ, all libSystem or libc++ functions the app links anyway (for example libbluray calls `free` where today it read libxml2's free pointer). libplacebo's and Little CMS's floating-point results can differ in the last bit between compilers.
  - **Version strings:** libplacebo reports `v7.351.0` instead of `v7.351.0 (v7.351.0-dirty)`, which shows in mpv's version and log output; MoltenVK's revision string and SPIRV-Tools' description in shaderc differ (Vulkan and shaderc only, not reached); uavs3d's commit id differs (above).
  - **HarfBuzz optional headers:** the cairo and GObject headers and their feature macros are absent; nothing uses them.
  - **Assertion paths:** source paths in assertion messages differ, seen only if an assertion fails.
  - Smaller build details with no effect on the libraries: libunibreak is configured from its release tarball with the host name that tarball knows, and shaderc's command-line compiler is not built (it is not part of the combined library).
- **Bundle identifiers.**
  The 18 static media frameworks in `0.4.0` use the prefix `com.blurbery.vivid.lucid.`, as did the 21 in earlier releases (11.2 item 4).
  They are static frameworks, so the identifiers do not reach the app.
- **Package.**
  `blurbery/lucid-engine`, a Swift package of binary targets that serves the pipeline's frameworks.
  Vivid's app pins its release `0.5.3`.

### 13.6 Names

This document no longer names the previous third-party package, its build repositories or the third-party app from which Vivid's old player bridge was derived.
"Today's engine", "today's shipped engine" and "the previous third-party package" mean the engine Vivid's app linked before release `0.1.0`, and "the previous third-party build of these libraries" means the eleven library binaries that package linked.
The read rules of 1.4 keep their meaning: nothing from that package, the build repositories behind it and its libraries, forks of them, or that app may be read.

### 13.7 Device checks added to 9.5

65. **Font fallback on devices** (13.4).
    On Apple TV 4K (A15, and an A12 model if available) and an iPhone, in a trial build (libass's font messages arrive at mpv's `info` level, which only trial builds receive), side by side with today's build, play: a SubRip file with mixed Japanese, simplified and traditional Chinese and Korean lines under Vivid's default appearance; the same file with Vivid's subtitle font set to PingFang SC, and to Hiragino Sans; and an ASS file whose styles name PingFang SC and Hiragino Sans.
    After an event's first frame, look for libass saying a font cannot be opened (upstream's `Error opening font`) or that no fallback was found (upstream's `fontselect: failed to find any fallback`).
    With the series neither may repeat while an event stays on screen.
    Record which families open on tvOS, the VO's subtitle performance summary and dropped frames.
    Glyphs must match today's on the first frame, apart from Chinese characters, which today are boxes where only PingFang has them and must now be drawn, in the weight of the text around them, on iOS and tvOS 18.4 and later; another glyph today leaves missing may appear from the second frame.
66. **Static subtitles at 4K** (13.4).
    A SubRip line in Vivid's background-box preset and a static vector-clipped ASS sign, at 4K, on the separate layer and in Picture in Picture, on Apple TV 4K and an iPhone: `frame-drop-count`, `vo-delayed-frame-count` and the VO's subtitle performance summary (renders, skipped renders, subtitle enqueues, render time) against today's build.
    Renders and subtitle samples happen only when a cue changes, not on every frame.
67. **Emoji in subtitles** (13.4, 13.5).
    SubRip and ASS lines with emoji, static and animated, side by side with today's build: the same drawing as today's (colour bitmap emoji do not render, because FreeType is built without PNG), and no font search repeated on every frame for a static line.
68. **Uncovered code points** (13.4).
    A static SubRip line with code points no font covers (unassigned or private-use), on screen for at least a minute, in a trial build: the same drawing as today's (missing-glyph boxes), one fallback search per event, and no growth in render time from frame to frame.
69. **Libraries reached in playback** (13.5).
    A text subtitle file in a legacy encoding without a byte-order mark (Windows-1252 or Shift_JIS, for example): the same detected encoding and text as today's. An AVS3 sample, if one is available: plays in software, as today.
    (Checks 26 to 29 cover libplacebo's Dolby Vision metadata path.)

### 13.8 Accepted differences found after the fix rounds and the library work

These are accepted in addition to 7.3 and 12.8.
Everything else must still match today's engine.
Figures are from a Mac (Apple M5 Pro) at 4K unless stated, not from devices.

| Area | Today | Now | Why accepted |
| --- | --- | --- | --- |
| Video output: cost of a same-buffer redraw with compositing on (13.1) | One blend over the buffer as it stands: about 0.55 to 0.57 ms for a 2000 by 250 cue, 9.1 to 9.5 ms for a full-frame cue | The composite is rebuilt away from the buffer and the changed rows written: 1.2 to 1.5 times today's for a cue changed in place or unchanged (0.69 to 0.82 ms), 2.1 (8-bit) and 3.3 (10-bit) times for a cue moved between bottom and top (1.21 and 1.87 ms), 1.2 to 1.6 times for a full-frame or full-width top-and-bottom cue (up to 13.0 ms) | Only same-buffer presentations take this path, in practice paused redraws. The worst case adds about 1.3 ms for a typical cue and 3.8 ms for a full-frame cue, and the result is correct where today blends the cue twice |
| Video output: transient memory of a same-buffer redraw (13.1) | None (an in-place blend) | Scratch of twice the union of the old and new blend rectangles, freed before the call returns: about 1.5 MiB (8-bit) or 2.9 MiB (10-bit) for a 2000 by 250 cue, 11.2 or 22.3 MiB when it moves between bottom and top, 23.8 or 47.5 MiB for a full-frame cue. Kept rows (also held at a first composite): 0.8 or 1.5 MiB for a typical cue, 11.9 or 23.8 MiB for a full-frame cue, until written back or let go | Only with compositing on and a changed cue on the same buffer. The worst case is about two decoded 4K 10-bit frames for a moment, while the decoder and display already hold several. Whether tvOS's allocator keeps the freed scratch cached was not checked |
| Video output: the YUV composite fails on a buffer that carries the previous composite (13.1) | Core Image over the old composite (old cue under the new), or the old cue alone | Kept rows written back first, then Core Image from the clean picture, or the picture with no cue; the displayed picture can be without its cue for a moment | Error paths only, and the sample is correct |
| Video output: row write order during a redraw (13.1) | The displayed buffer changes progressively for the length of the blend (0.55 to 9.5 ms), ending with the cue blended twice | Rows written plane by plane, each changed row once (0.02 to 1.13 ms); for a moment a row can carry the new cue's luma with the old chroma | Neither is atomic; the new window is shorter and its end state correct |
| Video output: a decoder buffer that cannot be locked for writing (13.1) | A pool copy with the YUV blend | Core Image (RGB output) | Does not occur on IOSurface-backed buffers |
| Video output: missing `wid` while mpv autoprobes (13.1) | Error | Verbose while probing, error otherwise | Vivid never makes mpv probe |
| Video output: other items of the two re-checks (13.1) | As 13.1 describes | Pacing window evaluated after the flip's frame; two microsecond-scale readiness races; a new error line when kept rows cannot be written back; a reference to the last composited decoder buffer held until a different buffer is presented; test-only hooks | No observable effect in Vivid |
| Audio output: zero-length or already complete loader requests below the window or beyond the write head (13.3) | Refused, with an error line and a fault below the window, or a verbose line beyond the write head | Finished successfully, with no log line | Believed unreachable; an optional fix would test the window base and the write head first |
| Decoder: the Dolby Vision configuration cannot be added to the decoder specification (13.2) | Silent; the `dvh1` session is attempted without the configuration (outcome inferred, not measured) | Two error lines; the session start fails, with software decoding after an initialisation failure; no plain HEVC retry | Reachable only through a failed 24-byte allocation; an error path in both engines |
| libass: memory (13.4) | Only what is on screen | About 11 to 14 MB more with boxed lines, about 1 MB or less with plain lines | Bounded by the 32 MiB budget and flat |
| libass: other review items (13.4) | As 13.4 describes | One re-render, possibly with no visible change, and one repeated search per face added by another event; symbol fonts with several events give today's single-threaded first frame; background-box image types copied as upstream leaves them; 20 more log lines in the Vivid-configuration corpus | Bounded, or no effect in Vivid |
| libass: CJK fallback within an event's first render (13.4) | The missing glyphs stay for the event's life | The real glyphs from the event's second frame, with one extra change report per added face | Upstream's behaviour and correct; everything else matches today's |
| Libraries: toolchain, version strings, HarfBuzz optional headers, assertion paths, MoltenVK and Apple GPU family 9 (13.5) | Xcode 15.4 builds from the previous third-party build of these libraries | Xcode 26.6 builds from upstream source | Exported symbol sets equal today's; the rest is unreached or cosmetic |
| Framework bundle identifiers (13.5) | The previous package's prefix | `com.blurbery.vivid.lucid.` | blurbery's decision; the identifiers do not reach the app |

## 14. Lucid Engine 0.4.0

This release adds mpv patches `0017` to `0019` (14.2 and 14.3) and [removes components the `avfoundation` video output never needs](../cores/lucid-engine-build.md#what-the-engine-no-longer-builds).
The work included deinterlacing in the adapter and a check that HDR10+ metadata already reaches VideoToolbox (5.14).
Where this section differs from an earlier one, this section wins.

### 14.1 Deinterlacing

Vivid's adapter sets mpv's `deinterlace` option to `auto` when it creates the player, and in mpv's `on_preloaded` hook, before any decoder exists, sets it again for each file from the file's `track-list`: `no` when a video track (not cover art) is HEVC, `auto` otherwise, and `auto` when the track list can't be read, so no file inherits the previous file's mode.
The hook now runs for every file; the audio choice it already made (6.15) still happens only for a core that asks for it.

- With `auto`, mpv deinterlaces only pictures the decoder flags as interlaced, with FFmpeg's `bwdif` in `send_field` mode, so interlaced video plays at its field rate (50 or 59.94 frames a second for 25 or 29.97 frame sources).
  Progressive pictures never enter the filter, so progressive playback, every Dolby Vision path included, is unchanged.
- HEVC keeps `no`: HEVC codes interlaced video as separate field pictures, which FFmpeg outputs one by one, half height, each flagged interlaced (picture timing SEI `pic_struct` 1, 2 or 9 to 12); `bwdif` would treat each field as a woven frame and halve its vertical detail again.
  Interlaced HEVC therefore plays exactly as before, as separate fields.
- The flag is the decoder's, not the content's.
  Progressive pictures carried in interlaced coding are flagged interlaced and are deinterlaced too: 25p and 30p films on 1080i channels (H.264 MBAFF or PAFF without a progressive `pic_struct`), many PAL film DVDs (MPEG-2 `progressive_frame` 0), MPEG-4 Part 2 with the interlaced bit and VC-1 interlaced frames.
  They play at 50 or 59.94 frames a second, slightly softer in motion than a weave, as with other players' automatic deinterlacing.
- Software frames (MPEG-2, VC-1 and every other software decode) go straight to the filter, through a conversion to 4:2:0 planar where needed.
  VideoToolbox frames are copied to system memory first (mpv's own hardware download), converted from NV12 or P010 to 4:2:0 planar (`bwdif` accepts no semi-planar format; NV12 has an unscaled fast path, P010 does not), deinterlaced into two frames (NEON for 8-bit only) and uploaded again by the VO, which accepts 4:2:0 planar 8-bit and 10-bit (4.17).
  This applies to interlaced sources only; its cost on Apple TV and iPhone has not been measured.
- The deinterlacer comes and goes with the flag.
  When pictures turn progressive, mpv removes the filter without draining it, so the frame it holds is lost: one frame at each switch from interlaced to progressive pictures (hybrid NTSC DVDs, MBAFF soft telecine, film sections against interlaced adverts).
  That is upstream mpv behaviour; draining it needs an mpv patch, which this release does not carry.
- Match Content follows `deinterlace-active`, but once it has been true in a file it stays true for that file, through seeks, until the next file starts.
  A stream that switches between interlaced and progressive pictures therefore asks for the field rate once, and identical requests write nothing, so the display mode does not change at every switch.
  A stream that starts progressive and turns interlaced still changes mode once.
- No engine change is needed: `bwdif`, `scale` and the hardware download were already in the engine, and mpv's `deinterlace=auto` is upstream behaviour.
  If mpv cannot build the filter, `deinterlace-active` still reads true and Match Content asks for the doubled rate without doubled frames; the engine's component check keeps `bwdif` and `scale` in every build.

### 14.2 Device checks added to 9.5

Lucid Engine `0.4.0` ships mpv patches `0017` (3.4.16, 3.2.3, checks 76 to 88), `0018` (3.4.15, check 89) and `0019` (6.9, check 90).
The three patches were tried on an iPhone and an Apple TV with a local package from the CI run for the round that merged in #486.
Device checks 76 to 89 have not been run as a formal checklist.
Run checks 76 to 88 with an app build that pauses mpv for an interruption or a lost personal output and waits for the viewer's Play.
That pause comes from the app's playback hold, separately from the engine patches.
Run them first without setting `compressed-hold` and again when the app sets the option too.
Vivid's adapter drops the `compressed clock stalled` warning, and keeps the time-control line only for the latest-playback report's first audio steps.
It matches `falling back to PCM` in the stall error and records `pcm_fallback` even if the final check cancels the action after logging.
Record the fault label separately and confirm a reload from mpv's output reinitialisation and the new audio format.
Capture raw `MPV_EVENT_LOG_MESSAGE` events before the adapter filters them in an instrumented build.
Request verbose logging (`v`) for the item-status and heartbeat lines, output reinitialisation and decoder decisions.
Warning level captures both stall lines and the time-control line of `0018`, but leaves out the verbose evidence.
For check 83, keep the capture running through background playback and inspect it on return.

70. **HDR10+** (5.14): an HDR10+ HEVC title on an HDR10+ television through Apple TV 4K, and on an iPhone or iPad with an HDR display.
    In a debug session, print the attachments of a decoded buffer where the VO enqueues it: expect `HDR10PlusData` whose first bytes are `B5 00 3C 00 01 04`, changing from scene to scene.
    On the television, check that it reports HDR10+ (most televisions show it in their picture information).
    If either fails, HDR10+ needs engine work after all.
71. **Dolby Vision unchanged**: profile 5, 7 FEL, 7 MEL, 8.1 and 8.4 titles on Apple TV and iPhone.
    `deinterlace-active` stays false, and playback, Match Content and the decoded buffer attachments match today's build (61).
72. **1080i broadcast** (14.1): a 1080i50 and a 1080i59.94 H.264 recording or Live TV channel, and an interlaced MPEG-2 recording, on the slowest supported Apple TV and on an iPhone.
    No combing on motion, `deinterlace-active` true, Match Content asks for 50 or 59.94 Hz, and no dropped frames over five minutes in the playback report.
    Also an interlaced HEVC recording if one is available: `deinterlace-active` false and playback as today's build.
73. **DVD** (14.1): an interlaced DVD (MPEG-2 in VOB or ISO), a soft-telecined NTSC film DVD and a hybrid NTSC DVD.
    The first is deinterlaced; the second plays as before with `deinterlace-active` false; the third changes display mode at most once and shows only single-frame hitches where the pictures switch.
    A PAL film DVD flagged interlaced is deinterlaced at 50 frames a second (14.1); note whether that looks worse than today's build.
74. **Progressive content unchanged** (14.1): 23.976, 25 and 59.94 progressive titles, SDR, HDR10 and Dolby Vision: `deinterlace-active` stays false and Match Content asks for the same mode as today's build.
75. **Audio passthrough unchanged**: AC-3 and E-AC-3 (with Atmos) passthrough over HDMI from Apple TV, after seeks and with Volume Boost and Night Mode off, as with today's build (the S/PDIF muxer is the one muxer the engine keeps).

76. **Passthrough stall on iPhone** (3.4.16): E-AC-3 5.1 passthrough on the built-in speaker, and on wired and Bluetooth headphones, for a whole film.
    No `compressed clock stalled` line in ordinary playback.
    If one appears, record what came before it (the `item status ... time control` lines, the route, interruptions) and check that sound and picture return within about 3 s and that there is no fallback.
    A stall warning can appear without its rate-1 request, and the stall error without its fallback, when anything the watch goes on changes at that moment: a notification, the hold, the player's status or a clock (2.9).
    Record any warning that no `time control` change follows, and any error that no reload follows, with what the device was doing.
77. **Audio session interruption** (3.4.16): during passthrough on iPhone, take a phone call, let an alarm or timer sound, and use Siri; on Apple TV, the same with whatever interrupts audio there.
    The interruption-began notification latches the system pause, and the latch stays until mpv's own `start`, unpause or `reset`.
    While it is latched expect no `compressed clock stalled` line, no rate-1 request from the watch and no fallback, however long that lasts: silence then is the latch working, not a failure of the watch.
    After mpv's unpause the watch is in the event wait: if the player is still parked, expect one `compressed clock stalled` line 2 s after the unpause and one in each later event window, and no fallback until the clock has moved for 500 ms.
    The app pauses mpv for the interruption, so playback stays paused when it ends: check that sound and picture come back together, within the usual start time, when the viewer presses Play, and compare with a decoded PCM track and with today's build.
    With the app also setting the hold, record the same and compare it with the run without the hold.
78. **Route loss** (3.4.16): unplug wired headphones and switch off Bluetooth headphones during passthrough on iPhone.
    A lost route latches the system pause as an interruption does (check 77): expect no `compressed clock stalled` line and no fallback while the system keeps the player paused.
    After the viewer presses Play, expect sound on the built-in speaker within the usual start time.
    Record the `time control` values before and after.
79. **Route change with a slow reconnect** (3.4.16): during passthrough, move AirPlay to another receiver from Control Centre, connect Bluetooth headphones, and switch back.
    Record how long the clock stays parked in each case, which `time control` values the item-status lines show, and whether a route change notification came (a park that ends in PCM after 4 s had none, and no other event either).
    Expect no fallback, and one `compressed clock stalled` line in each 15 s event window for as long as the park lasts: the first 2 s after the clock is first seen standing, and then 2 s into each later window.
    The first window begins at the route change or when the player starts to report waiting, and each later one when the window before it ends.
    The wait ends once the clock has moved for 500 ms; a park after that is an ordinary one.
    Record whether any of those rate-1 requests is what restarts the sound.
    Those are the expectations for a run in which nothing holds or latches the watch.
    They differ in two other runs, which must be recorded separately:
    - **Held.** With the app setting `ao-avfoundation-compressed-hold` for the route change, expect no `compressed clock stalled` line and no rate-1 request from the watch for as long as the hold is set, and the event window does not run meanwhile.
      The first line can come 2 s after the hold is cleared, if the player is still parked then.
    - **Latched.** If the route change came with a lost route or an interruption (checks 77 and 78), expect no line and no request until mpv's own `start`, unpause or `reset`.
80. **HDMI changes on Apple TV** (3.4.16): switch the television's or receiver's input away and back, power the receiver off and on, and let Match Content change the display mode, each during passthrough.
    The same expectations and records as check 79, with its held and latched runs kept apart in the same way.
81. **A parked clock on a route that is not changing** (3.4.16): if any check above shows `time control 2 -> 0` with no interruption, no route change and no pause, as the report behind 3.4.16 did, record whether the rate-1 request at 2 s restarts sound, and whether a fallback at 4 s then plays PCM in sync.
    The fallback comes only when nothing has happened since the clock was last seen moving, every clock that can be read stands still to within 1 ms for 2 s after the request, and the player does not report playing.
    If the heartbeat shows `tc 2` over a position that does not change (then there is no request either), a position that creeps, or no fallback after an ignored request, record the heartbeat lines, because that park stays silent (3.4.16).
    Also record any park that follows an event (a route change, a hold, an unpause, a time jump) and never recovers: the watch will not take it to PCM (3.4.16), and how often that happens decides whether it should.
82. **AirPlay unchanged** (3.4.16): checks 1 to 5 and 8 again on Apple TV 4K to HomePods, plus a resume after a pause of ten minutes or more.
    Same timings as before, no `compressed clock stalled` line and no fallback.
83. **Background and Picture in Picture** (3.4.16): passthrough playing in Picture in Picture and with the app in the background for a minute, then back to the foreground; and the app suspended and resumed.
    Three cases must be told apart, from whether an interruption-began notification came and whether there was an event:
    - **Latched.** The system paused the player with an interruption (check 77).
      Expect no `compressed clock stalled` line and no recovery by the watch for as long as the latch is set, that is until mpv's own `start`, unpause or `reset`.
      Do not mark that silence as a failure of the watch; record it, and whether the app's resume brings sound back.
    - **Not latched.** The player is parked with no interruption notification, at least 1 s of audio delivered past its clock, nothing more being delivered, and a status other than playing.
      Expect one `compressed clock stalled` line 2 s after the clock is first seen standing, and sound within about 3 s if the request is honoured.
      If the request is ignored, the clock stays still and no event (a route change, a hold, a time jump, mpv's `start`, unpause or `reset`) came since it was last seen moving, the fallback to PCM 2 s later is allowed: the suspension only times the park again.
    - **After an event.** With an event since the clock was last seen moving, expect requests only, one in each window, and no fallback.
      Time during which the app was suspended is not counted: evaluations more than 1 s apart time the park again.
84. **The end of a title and the passthrough block** (3.4.16, 3.2.3): play the last minute of an E-AC-3 title in passthrough, three times, once of them into a next episode.
    No `compressed clock stalled` line and no fallback, and sound to the last frame, with this build as with today's.
    The end of the title, and with it Next Up, comes on time.
    If a tail does park: one `compressed clock stalled` line and one rate-1 request from the watch in each end-of-stream park, never a fallback, and no read from mpv by the watch.
    The heartbeat's fed duration then stays about one lead ahead of the parked position, as with today's build.
    mpv ends the title by its own timing, with `keep-open` as Vivid sets it, exactly as today's build leaves it.
    Record how long that takes with this build and with today's: from the park to `eof-reached` and Next Up, whether and when mpv's own pause at the end comes, and how long closing the output takes afterwards.
    Record how much of the tail was not heard.
    It is the same after a route change, a hold or a time jump in the title's last seconds: one watch request at most in that park, and no fallback. After an unpause, mpv requests rate 1 itself (3.4.12), and a tail that parks again gets one more watch request; still no fallback.
    After any fallback seen in checks 76 to 83, the same title continues as PCM, and the next title starts in passthrough; so does a title started by replacing the one that fell back.
85. **Interruption notifications on iOS and tvOS 27** (3.4.16): repeat check 77 on a device running iOS 27 and one running tvOS 27.
    The older `AVAudioSessionInterruptionNotification`, which the sink observes, must still arrive.
    Verify its delivery directly: the sink logs nothing when it latches, so use a test build that logs entry to the interruption observer's block (`MPAVFSystemEvents`), or a breakpoint there, or read `system_pause` in the debugger after the interruption begins.
    The absence of a `compressed clock stalled` line is not that evidence: a held run logs no such line whether or not the notification came, and so does a run with less than 1 s of audio delivered past the clock.
    Assert it separately, as the playback expectation of check 77: no `compressed clock stalled` line and no fallback while the latch is set.
    If the notification does not arrive, the sink needs the newer one before it can be used there.
86. **A clock that jumps** (3.4.16): the sink logs nothing for `AVPlayerItemTimeJumpedNotification`, so look in the logs of checks 76 to 85 for a heartbeat or item-status line whose position is behind the one before it, or well ahead of where real time puts it, while playback goes on.
    Expect no `compressed clock stalled` line and no fallback to follow from a jump when sound goes on: a clock that jumps and plays on has changed, and is not parked.
    Record any that does, with the lines around it, and whether the jump came with a route change or a seek.
87. **Time-jumped notifications and the watch's own request** (3.4.16): find out whether `AVPlayerItemTimeJumpedNotification` is posted when the watch's rate-1 request reaches a parked player, and when the player parks by itself.
    Observe the notification directly in a debug build using the default notification centre and check which item sent it.
    The sink logs no notification, so the stall lines alone cannot identify the event.
    With a request that is ignored on a park that followed no event, the error `compressed clock stayed stalled; falling back to PCM` is due 2 s after the warning.
    A second warning after a fresh park, followed by warnings about 15 s apart without an error, suggests an event after the request.
    A time jump is the likely one; a player that began to report waiting when the request reached it is another, and the item-status lines show that as `time control` 1.
    That park is then request-only and never falls back, which is safe and leaves playback as today's build leaves it, but it decides how often the fallback can come at all: record it for each route.
    On a macOS host build of an earlier revision of this patch with the real `AVPlayer` (19 December 2026), a player set to rate 0 by test instrumentation, with the watch's request dropped, fell back to PCM 4.2 s after it parked, so no time jump was taken as an event there.
    That run says nothing about iOS, tvOS or a park the player makes by itself.
88. **A route change followed by ordinary playback** (3.4.16): change the route during passthrough in ways that let sound carry on, or come back within 2 s: connect and disconnect Bluetooth headphones, move AirPlay between receivers that answer quickly, and change the HDMI audio device's input and back.
    Expect no `compressed clock stalled` line and no fallback: an event by itself brings no request, which needs a clock that stands for 2 s, and the event wait ends once the clock has played for 500 ms after the change.
    Record any warning that follows a route change after which sound went on, with the heartbeat and item-status lines around it.
89. **The time-control line** (3.4.15): play an AC-3 and an E-AC-3 passthrough title on iPhone, iPad and Apple TV: start, pause for ten seconds, resume, seek twice, and play to the end.
    Vivid's adapter keeps only the first few for the latest-playback report.
    Capture raw `MPV_EVENT_LOG_MESSAGE` events before filtering in the foreground.
    Warning level suffices for this line alone.
    Repeat the check with a Release build and compare the report with the raw lines.
    Record every `time control:` line with the action it followed.
    Expect a handful of lines for each title (the host measurement of 3.4.15 logged six), no line while nothing changes, every line matching the pattern of 2.9, and no fault recorded for any of them.
    Record what the line says at each park of checks 76 to 83: the state, and the reason while the player waits.
    Record any stretch that logs more than a few lines a second, with what the player was doing.
90. **Live audio changes on a decoded track** (6.9): a stereo AAC title and a DTS or TrueHD title, on the built-in speaker, HDMI and Bluetooth, and on Apple TV over AirPlay, with no enhancement on.
    Start with a track decoded on the player thread that meets the other conditions of 6.9.
    Capture raw verbose mpv messages before filtering.
    Turn Night Mode on, wait 15 s and turn it off.
    Repeat for Volume Boost and Enhanced Dialogue.
    The picture never stands and lips stay with the sound: the statistics overlay's A/V sync stays under 100 ms, the log has no `Audio/Video desynchronisation detected!` and the video output no `Re-anchoring` line with an error of a second or more, and with verbose logs each `audio-spdif` write shows `audio-spdif leaves the audio decoder as it is; keeping the audio chain`.
    Then change speed from 1x to 1.5x, wait 15 s and return to 1x: record the hold and the A/V sync, which 6.9 expects from the `speed` write alone (about a third of the output's queue on the way up) unless the adapter seeks in place first.
    The same four changes on an AC-3 and an E-AC-3 title must behave as with release `0.3.0`: one short seek each, passthrough at 1x with no enhancement and PCM otherwise.
    Repeat on a threaded audio decoder and, if available, a Matroska title with ordered chapters.
    In both cases expect upstream's decoder rebuild, no `keeping the audio chain` line and a possible hold while the queued sound plays.
    Set `ad-queue-enable` before opening the track to test a threaded wrapper.
    Changing the option after opening leaves the current wrapper as it was.

### 14.3 Earlier sections this supersedes

Lucid Engine `0.4.0` drops Vulkan, shaderc, Little CMS, MoltenVK and libbluray.
FFmpeg has no encoders and keeps only the `spdif` muxer ([What the engine no longer builds](../cores/lucid-engine-build.md#what-the-engine-no-longer-builds)).
Where sections 1 to 13 describe the configuration in the present tense (Vulkan and MoltenVK staying linked, a framework count that includes MoltenVK's library and Libshaderc_combined, lcms2 and Libbluray), they describe releases up to `0.3.0`.
In releases up to `0.3.0`, supervision (3.4.10) does nothing once an item's deadline is cleared, the passthrough block is two process-wide flags, and `ao-avfoundation-compressed-hold` does not exist; mpv patch `0017` adds the stall watch, the audio session and time-jumped observers and the option (3.4.16), and scopes the block (3.2.3).
Up to mpv patch `0016` the sink logs the player's `timeControlStatus` at verbose level only and never its reason for waiting.
The mpv patch `0017` adds both, as numbers, to its stall warning only (3.4.16); mpv patch `0018` adds the warning-level time-control line (3.4.15).
In releases up to `0.3.0`, every `audio-spdif` write that changes the value rebuilds the audio chain, as upstream does; mpv patch `0019` keeps the chain only for a write that meets every condition of 6.9 (run at once, on a track decoded to PCM on the player thread outside a timeline and without a passthrough fallback, with a new list that selects no passthrough decoder for its codec), and rebuilds for every other.
