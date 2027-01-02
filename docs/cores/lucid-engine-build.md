<p align="center"><img src="../branding/vivid-mark-silver.png" width="96" height="96" alt="Vivid logo"></p>
<p align="center"><strong>Vivid</strong></p>
<h1 align="center">Lucid Engine build</h1>
<p align="center"><a href="../README.md">Documentation</a> · <a href="player-engine.md">Lucid Engine</a> · <a href="lucid-engine-architecture.md">Architecture</a> · <a href="lucid-engine-build-facts.md">Build facts</a> · <a href="lucid-engine-libs-build-facts.md">Library build facts</a> · <a href="../playback/lucid-engine-patch-spec.md">Patch specification</a></p>

---

Vivid's own build pipeline for Lucid Engine's media libraries. It builds every library the engine links, from libmpv and FFmpeg down to FreeType and uchardet, from their upstream sources with Vivid's patch series, and checks every result against the recorded configuration of the previous engine's binaries.
In this guide "today's engine", "today's binaries" and the "Today" column mean that previous engine, which Vivid linked before release `0.1.0`.
Nothing comes from a third-party build repository: the scripts, pins and patches all live in [`engine/`](../../engine). The only prebuilt code in the engine is the Rust standard library inside libdovi, from the Rust project's pinned `rust-std` archives (see [libdovi](#libdovi)).

> [!IMPORTANT]
> Both platform specs pin release [`0.5.3`](https://github.com/blurbery/lucid-engine/releases/tag/v0.5.3) of the Swift package, built from upstream source, with Rust's prebuilt standard library inside libdovi as the one exception (see [Publishing the package](#publishing-the-package) and [Lucid Engine](player-engine.md#builds)).
> The [workflow](../../.github/workflows/lucid-engine.yml) runs the pipeline on pushes to `main`, `experiment/lucid-engine-build` and the engine implementers' `experiment/lucid-engine-*` branches that change `engine/` or the workflow, and builds on a pull request that changes them or that it can't compare with its base commit (see [Running it](#running-it)).
> Upstream mpv has no `avfoundation` video output.
> Vivid's own engine patches are all in the series: the audio output (mpv `0010` to `0019`), the audio clock (mpv `0050`), the decoded PCM output's restart (mpv `0051`) and clock (mpv `0053`), damaged passthrough packets (mpv `0052`), the video output (mpv `0020` to `0027`), the decoder work (FFmpeg `0010` to `0012`, mpv `0040`) and libass's event render cache, memory fixes and font weights (libass `0001`, `0002`, `0010`, `0011` and `0012`).
> They pass the host tests here, but the device checks of the patch specification (9.5, 12.7 and 13.7) have not been run yet.
> Release `0.4.0` adds mpv patches `0017` to `0019` for passthrough recovery, diagnostics and changes to `audio-spdif` (see [Publishing the package](#publishing-the-package)).
> Release `0.4.1` adds mpv `0050` to correct the audio clock after a speed change.
> Release `0.4.0` lacks that fix and can report the wrong position when playback resumes.
> Release `0.5.0` adds mpv `0026`, which can darken subtitles.
> FFmpeg n8.0.4 (with `0003` and `0004`), FreeType 2.14.3, mpv `0027`, `0051` and `0052` and libass `0011` first ship in release `0.5.1`.
> Release `0.5.2` adds mpv `0053`, which keeps decoded audio in sync over tvOS AirPlay.
> Release `0.5.3` adds FreeType 2.15.0 with its HVF driver and patches `0001` to `0015` and `0020`, and libass `0012`, which draw Chinese subtitles in PingFang.
> FFmpeg n8.0.4 refuses an HLS master playlist that has media playlist tags, such as `#EXT-X-TARGETDURATION`, before its variants (the fix for an endless loop), and an HEVC stream whose cropping is larger than its picture; n8.0.1 played both.

## What it builds

| Library | Version | Built from | Licence as built | Patch series |
| --- | --- | --- | --- | --- |
| mpv (libmpv) | v0.41.0 (`41f6a645`) | upstream archive | LGPL-2.1-or-later (`-Dgpl=false`) | [`engine/patches/mpv`](../../engine/patches/mpv/series) |
| FFmpeg | n8.0.4 (`254f19d9`) | upstream archive | LGPL-2.1-or-later | [`engine/patches/ffmpeg`](../../engine/patches/ffmpeg/series) |
| libass | 0.17.5 (`4a05d812`) | upstream archive | ISC | [`engine/patches/libass`](../../engine/patches/libass/series) |
| dav1d | 1.5.3 (`b546257f`) | upstream archive | BSD-2-Clause | none |
| libdovi (the `dolby_vision` crate's C API) | 3.3.2 (`4fd2b223`) | upstream archive, Rust 1.98.0 and cargo-c 0.10.25 | MIT | [`engine/patches/libdovi`](../../engine/patches/libdovi/series) |
| FreeType | 2.15.0 (`37515cf5`) | upstream archive (GitHub mirror, tag `VER-2-15-0`) | FTL | `0001` to `0015`, `0020` |
| FriBidi | 1.0.12 (`6428d846`) | upstream archive | LGPL-2.1-or-later | none |
| HarfBuzz | 8.1.1 (`1d665c2b`) | upstream archive | MIT | none |
| libunibreak | 6.1 (`304585d8`) | upstream release tarball | Zlib | none |
| uavs3d | 1.2 (`0e20d2c2`) | upstream archive | BSD-3-Clause | [`engine/patches/uavs3d`](../../engine/patches/uavs3d/series) |
| uchardet | 0.0.8 (`ae6302a0`) | upstream release tarball | LGPL-2.1-or-later | none |
| libplacebo, with its five submodules | 7.351.0 (`3188549f`) | upstream archives | LGPL-2.1-or-later | none |

Each build produces 18 static frameworks: `Libmpv`, `Libass`, `Libdav1d`, `Libdovi`, the seven FFmpeg frameworks (`Libavcodec`, `Libavdevice`, `Libavfilter`, `Libavformat`, `Libavutil`, `Libswresample` and `Libswscale`), `Libfreetype`, `Libfribidi`, `Libharfbuzz`, `Libunibreak`, `Libuavs3d`, `Libuchardet` and `Libplacebo`.

Little CMS (`lcms2`), shaderc (`Libshaderc_combined`), MoltenVK (`libMoltenVK.a`) and libbluray (`Libbluray`) are no longer built, and FFmpeg no longer builds its muxers (apart from `spdif`), encoders, Vulkan code or libplacebo filter; see [What the engine no longer builds](#what-the-engine-no-longer-builds).
Release `0.4.0` is the first to omit them.

OpenSSL (`Libssl`, `Libcrypto`) is gone: FFmpeg uses Apple's Secure Transport for TLS. LuaJIT was only ever linked on macOS and is not needed.

The pipeline also builds one dynamic framework that is not part of the media engine: `VDC`, the Silo direct-connection engine, from Vivid's Go wrapper in [`engine/silodirect`](../../engine/silodirect).
It has its own job, pins, checks and package product; see [Silo direct engine (VDC)](#silo-direct-engine-vdc).

## Running it

The [Lucid Engine build workflow](../../.github/workflows/lucid-engine.yml) runs on every push to `main`, `experiment/lucid-engine-build` or any branch matching `experiment/lucid-engine-*` that changes `engine/` or the workflow. It also starts on every pull request, where a `changes` job on a standard Ubuntu runner skips the macOS build, test and packaging jobs unless `engine/` or the workflow changed, or it can't compare the pull request with its base commit, so its `Lucid Engine result` check always reports. It also skips them when an earlier push passed with the same engine ([Reusing a build](#reusing-a-build)). Engine implementers work on their own `experiment/lucid-engine-*` branches, so their patches are built and checked the same way. Each ref has its own concurrency group, so a newer push cancels only that ref's running build. Its build, test and packaging jobs use only GitHub's public `macos-26` runners, with Xcode 26.6; the change check and result jobs use a standard Ubuntu runner. One job per slice:

1. checks that every fetch is pinned and on the allowlist;
2. restores or downloads the pinned inputs and verifies each SHA-256;
3. restores the slice's [dependency cache](#dependency-cache);
4. builds libdovi, then the seven dependencies (or reuses their cached builds), then dav1d, libass, FFmpeg and libmpv for the slice, and saves the dependency cache when it built any dependency, even if a later step fails;
5. builds and runs the audio output's test vectors on the runner, from the mpv tree it has just patched;
6. runs the provenance, licence, TLS, libdovi, dependency, decoder, audio output, video output, reproducibility and link checks below;
7. builds and runs the video output tests for the build host, from the patched mpv tree (in the `ios-arm64-simulator` job only, so once per run, and also when the checks failed);
8. builds and runs the decoder tests from the slice's patched FFmpeg and libdovi trees on the build host, including an end-to-end test of FFmpeg's VideoToolbox glue against a fake VideoToolbox;
9. uploads the slice's frameworks, provenance report and logs.

Alongside them, the libdovi C API test job builds libdovi for the runner itself, unpatched and patched, and runs the malformed RPU corpus through both (see [libdovi](#libdovi)), and the libass host test job builds libass for the runner from upstream, from each prefix of its series and from the whole series under AddressSanitizer, and runs a scenario corpus through every build (see [libass](#libass)). The Silo direct engine job tests VDC on the runner and builds it for all four slices (see [Silo direct engine (VDC)](#silo-direct-engine-vdc)). A packaging job, which waits for every slice, both test jobs and the Silo direct engine job, turns the slices into xcframeworks, and a last result job passes only when every job the run needed succeeded. Artefacts are kept for three days.

### Reusing a build

An engine pull request usually follows a push to an `experiment/lucid-engine-*` branch that built the same engine, so its `changes` job runs [`engine/find_green_run.py`](../../engine/find_green_run.py) before starting the Mac jobs.
It looks for a push from the last 14 days, to `main` or an `experiment/lucid-engine-*` branch of this repository, whose `engine/` folder and workflow file are identical to the pull request merged into its base, and whose eight build, test and packaging jobs all succeeded.
If there is one, the Mac jobs are skipped and the run's summary links to it.
With no match, or if GitHub can't answer within a minute, the engine is built as usual.
Pushes always build, on `main` too, because [`engine/publish_package.py`](../../engine/publish_package.py) publishes only from a push run.

The tool is [`engine/lucid.py`](../../engine/lucid.py), which needs Python 3.9 or later, the Xcode command-line tools and pkg-config. Build on CI rather than a personal Mac: a slice takes several minutes of full CPU. The steps are the same anywhere:

```sh
python3 engine/lucid.py check-allowlist
python3 engine/lucid.py fetch --downloads /path/to/downloads
python3 engine/lucid.py build --slice tvos-arm64 --work /path/to/work --downloads /path/to/downloads \
  [--cache /path/to/dependency-cache]
python3 engine/lucid.py test-audio --slice tvos-arm64 --work /path/to/work --downloads /path/to/downloads
python3 engine/lucid.py check --slice tvos-arm64 --work /path/to/work --downloads /path/to/downloads
python3 engine/lucid.py test --slice tvos-arm64 --work /path/to/work --downloads /path/to/downloads
python3 engine/lucid.py test-vo --slice tvos-arm64 --work /path/to/work --downloads /path/to/downloads
python3 engine/lucid.py package --input /path/to/work/out --out /path/to/release
python3 engine/lucid.py test-libdovi --work /path/to/libdovi-test --downloads /path/to/downloads
python3 engine/lucid.py test-libass --work /path/to/libass-test --downloads /path/to/downloads
python3 engine/lucid.py test-silodirect --work /path/to/silodirect-test --downloads /path/to/downloads
python3 engine/lucid.py build-silodirect --work /path/to/silodirect --downloads /path/to/downloads
python3 engine/lucid.py package --input /path/to/work/out --silodirect /path/to/silodirect/out/silodirect \
  --out /path/to/release
python3 engine/publish_package.py --run <run id> --version <version> --package /path/to/lucid-engine
```

`build-silodirect` may share the slices' work folder: `package --input` then skips the Silo direct engine's own `provenance.json`, which it checks only through `--silodirect`.

`fetch --skip go:toolchain,silodirect` leaves out what only the Silo direct engine needs, and `fetch --only go:toolchain,silodirect` fetches just that.
The slice jobs use the first and the Silo direct engine job the second.

The last command prepares a release of the Swift package from a green run's artefacts (see [Publishing the package](#publishing-the-package)). The work directory must be outside any Git repository and its path must not contain spaces. FFmpeg's version script would otherwise read the enclosing repository, and pkg-config and FFmpeg's configure split paths on spaces. `test-libdovi` has neither restriction and takes a few minutes of one core; `fetch --only rust:,tool:cargo-c,source:libdovi` fetches just what it needs. `test-libass` needs a work path without spaces (pkg-config) but may be inside a repository; it takes about two minutes on an Apple silicon Mac, most of it building HarfBuzz, and `fetch --only tool:meson,tool:ninja,tool:cmake,source:libass,source:freetype,source:fribidi,source:harfbuzz` fetches what it needs (CMake is unpacked with the other build tools but not used).

## Slices

| Slice (xcframework identifier) | SDK | Target |
| --- | --- | --- |
| `ios-arm64` | `iphoneos` | `arm64-apple-ios14.0` |
| `ios-arm64-simulator` | `iphonesimulator` | `arm64-apple-ios14.0-simulator` |
| `tvos-arm64` | `appletvos` | `arm64-apple-tvos14.0` |
| `tvos-arm64-simulator` | `appletvsimulator` | `arm64-apple-tvos14.0-simulator` |

Vivid links only arm64, so every slice the pipeline ships is arm64 only, with no arm64e or x86_64 code. This changes two of the identifiers from today's package, where they are `tvos-arm64_arm64e` and `ios-arm64_x86_64-simulator`, and the tvOS simulator one from `tvos-arm64_x86_64-simulator`. The old install script, `scripts/release/use-patched-libmpv.sh`, hard-coded the old device identifiers; it has been removed, and the [Swift package](#publishing-the-package) serves these slices instead.

## Pins

[`engine/pins.ini`](../../engine/pins.ini) lists every input the build downloads, with its exact URL, version or commit, and SHA-256:

- `[source:*]`: the 12 upstream source archives, one per library. `lucid.py fetch` also reads the commit id GitHub embeds in each archive and compares it with the pinned commit. Two are the projects' own release tarballs: libunibreak's (which adds upstream's generated `configure` to the tag's tree, so no autotools are needed), marked `release_tarball = yes` because it embeds no commit, and uchardet's, which embeds the tag's commit. `minimum_os` gives a library's deployment target where it differs from 14.0. libdovi's entry also pins the SHA-256 of the `Cargo.lock` in the archive's `dolby_vision` folder (`7400fd25…`); fetch checks it, then downloads every crate that lock file lists (83, development dependencies included, because Cargo resolves them all) from static.crates.io and checks each against the lock file's checksum, which is the SHA-256 of the `.crate` file.
- `[part:*]`: further upstream archives a source tree is assembled from, each extracted into the folder its source's `parts` names: libplacebo's five submodules (`3rdparty/`). Their embedded commits are checked too.
- `[tool:*]`: meson 1.4.2, ninja 1.12.1, CMake 4.4.3 (Kitware's macOS release, checked against Kitware's published SHA-256) and cargo-c 0.10.25 (the macOS release binary; it embeds cargo 0.99.0, Rust 1.98's). pkg-config comes from the runner image.
- `[rust:*]`: Rust 1.98.0 stable from static.rust-lang.org: `rustc`, `cargo` and the standard library for the runner (`aarch64-apple-darwin`) and for each slice (`aarch64-apple-ios`, `aarch64-apple-ios-sim`, `aarch64-apple-tvos`, `aarch64-apple-tvos-sim`). The hashes are the `xz_hash` values of that release's channel manifest. `lucid.py` unpacks the components itself, without rustup.
- `[toolchain]`: the Xcode version CI must use, the default minimum OS (14.0), Vivid's own deployment targets (iOS 18.0, tvOS 26.0) for the test link, and `source_date_epoch` (below).
- `[go:toolchain]`: Go 1.27.4, the Go project's own macOS arm64 release from go.dev, with the SHA-256 go.dev publishes for it.
  It is the version the wrapper's `go.mod` and the shunpike module ask for.
- `[silodirect]`: the Silo direct engine's Go modules.
  They are pinned by the committed [`go.mod`](../../engine/silodirect/go.mod) and [`go.sum`](../../engine/silodirect/go.sum); the section holds both files' SHA-256, so a module change shows as a pin change, with the wrapper's version and the shunpike version and two forks the Silo server pins.

Every download goes through `lucid.py`'s single download function, from these projects and hosts only, all upstream: FFmpeg, mpv-player, libass, videolan, mesonbuild, ninja-build, Kitware (CMake), quietvoid (libdovi's `dovi_tool`), lu-zero (cargo-c), freetype, fribidi, harfbuzz, adah1972 (libunibreak), haasn (libplacebo), fastfloat, Dav1dde (glad), pallets (jinja, MarkupSafe) and KhronosGroup (Vulkan-Headers) for libplacebo's submodules, and uavs3 on GitHub; `www.freedesktop.org/software/uchardet/releases/`; `static.rust-lang.org/dist/`; `static.crates.io/crates/`; `go.dev/dl/` (the Go toolchain); and `proxy.golang.org` (Go's module mirror, for the modules of `go.sum`). No third-party binary is downloaded. The libdovi build itself runs offline: Cargo uses the verified crates as a vendored directory source with `--frozen`, so it resolves and downloads nothing. The libass host test has no pins of its own: it builds FreeType, FriBidi and HarfBuzz for the runner from the same `[source:*]` archives and patch series as the slices (see [Host tests](#host-tests)).

`lucid.py check-allowlist` fails the run if any file in `engine/` or the workflow mentions a blocked project (third-party build repositories among them), if a URL points at a host that is not allowlisted, if a download is not one of the allowlisted upstream projects, if anything fetches outside `lucid.py`'s single download function, if a pin has no SHA-256, if a source names a part that has no pin (or a part is unused), if the sources differ from the build order or a source has no patch series, or if a workflow action is not pinned by commit SHA.
For the Silo direct engine it also fails if `go.mod` asks for another Go than `[go:toolchain]` or carries a `toolchain` line, if `go.mod` or `go.sum` differ from the SHA-256 in `[silodirect]`, if `go.mod` names another shunpike or another replacement than the pinned two (a local path among them), if the wrapper's version differs from the pin, or if a module of `go.sum` would not come from the allowlisted mirror.

## Patch series

Each library has `engine/patches/<library>/series`, listing its patches in order with each file's SHA-256. The build applies them to the pristine source with `patch -p1 -F0` (no fuzz) and refuses any patch whose hash differs. There are no in-place source edits: every change to a source tree is a patch in a series.

| Library | Patch | What it does |
| --- | --- | --- |
| FFmpeg | `0001-securetransport-without-private-identity-api.patch` | Compiles the client-certificate path, which needs the private `SecIdentityCreate`, out of Secure Transport on iOS and tvOS. Server certificates are still checked against the system trust store. |
| FFmpeg | `0002-videotoolbox-request-metal-compatible-pixel-buffers.patch` | Asks VideoToolbox for Metal-compatible pixel buffers instead of the OpenGL ES or OpenGL compatibility flags, matching today's binaries. LGPL-2.1-or-later. |
| FFmpeg | `0003-hevc-mvs-index-the-collocated-motion-field-with-its-own-sps.patch` | Upstream FFmpeg commit `02ea66e56e` from `release/8.0`, unchanged: fixes an out-of-array read in the HEVC decoder. |
| FFmpeg | `0004-hevc-ps-reject-a-layer-id-of-0-for-the-second-layer.patch` | Upstream FFmpeg commit `2e9e40729a` from `release/8.0`, unchanged: fixes a use after free from a crafted HEVC parameter set. |
| FFmpeg | `0010-videotoolbox-give-every-sample-an-explicit-size.patch` | Creates every sample handed to VideoToolbox with an explicit sample size, for every codec. VideoToolbox's Dolby Vision HEVC decoder fails samples without one. LGPL-2.1-or-later. |
| FFmpeg | `0011-videotoolbox-decode-dolby-vision-profiles-5-7-and-8-natively.patch` | Decodes HEVC with a usable Dolby Vision record of profile 5, 7 or 8 through VideoToolbox's Dolby Vision HEVC (`dvh1`) decoder. Profile 7 is presented as profile 8.1: rewritten record, RPUs converted by libdovi 3.3.2 (mode 2), no enhancement layer, and empty or truncated RPUs skipped before libdovi sees them. Profile 7 and 8 retry once as plain HEVC when VideoToolbox refuses the session. Adds the per-frame HDR metadata session properties. Decoded frames get FFmpeg's usual attachments from the stream's colour signalling, as before, at any thread count. The logic lives in its own file, `libavcodec/videotoolbox_dovi.c`. LGPL-2.1-or-later. |
| FFmpeg | `0012-hevcdec-log-repeated-dolby-vision-rpus-and-skipped-nal-units-at-verbose.patch` | Logs `Multiple Dolby Vision RPUs found in one AU. Skipping previous.` and `Skipping NAL unit %d` at verbose level instead of warning and info. LGPL-2.1-or-later. |
| mpv | `0001-ad_spdif-recreate-spdif-muxer-on-reset.patch` | Upstream mpv commit `1388a453`, unchanged, with its upstream attribution: recreates the S/PDIF muxer after a seek and waits for a TrueHD major sync. |
| mpv | `0002-ao_avfoundation-build-for-ios-and-tvos.patch` | Lets upstream's AVFoundation audio output (`-Davfoundation=enabled`) compile for iOS and tvOS by keeping the macOS-only CoreAudio device code out of those builds, and builds the CoreFoundation string helpers it calls (`osdep/utils-mac.c`), which upstream builds only with the macOS `cocoa` feature. The output's `notification name:` log line is unchanged. macOS builds with `cocoa` are unchanged. LGPL-2.1-or-later. |
| mpv | `0010-ad_spdif-derive-the-e-ac-3-carrier-rate-from-the-stream.patch` | Opens E-AC-3 passthrough at four times the stream's codec rate (4 x 48000 when unknown) instead of 192000 Hz for every stream, so 44.1 kHz E-AC-3 keeps its timing. AC-3 is unchanged. LGPL-2.1-or-later. |
| mpv | `0011-f_output_chain-wake-the-chain-after-a-hard-reset.patch` | Wakes the output chain at the end of `mp_output_chain_reset_harder`, so audio does not stall after an output reload or the passthrough fallback. LGPL-2.1-or-later. |
| mpv | `0012-ao_avfoundation-shared-centre-of-the-rebuilt-output.patch` | The AVFoundation audio output's shared centre, in plain C: the audio session rules with `manage-audio-session`, the process-wide passthrough block, the order of init's refusals, trace edges and the prefetch guard. LGPL-2.1-or-later. |
| mpv | `0013-ao_avfoundation-decoded-pcm-sink-with-a-bounded-tvos-mode.patch` | The decoded PCM sink's decisions: upstream's renderer behaviour on iOS and unbounded tvOS, and on tvOS with `max-lookahead` a bounded, timer-fed renderer queue with a fresh renderer after every reset. LGPL-2.1-or-later. |
| mpv | `0014-ao_avfoundation-start-up-supervision-and-clock-anchoring.patch` | Passthrough start-up: rate 1 once primed, engagement, one recovery seek with the first-start grace, slow-source extensions, fallback, and the start and resume anchoring that keeps video waiting for AirPlay audio. LGPL-2.1-or-later. |
| mpv | `0015-ao_avfoundation-ac-3-and-e-ac-3-passthrough.patch` | The passthrough sink's decisions: IEC 61937 unwrapping, the stream window and serving, filling, clocks, diagnostics, end-of-file resume and the fallback to PCM. LGPL-2.1-or-later. |
| mpv | `0016-ao_avfoundation-avfoundation-bindings-for-both-sinks.patch` | Replaces upstream's driver with the Objective-C bindings: driver and `ao-avfoundation-*` options (`max-lookahead` on tvOS only), the output's queue, `AVAudioSession`, the renderer and synchroniser, and `AVPlayer` with its resource loader. LGPL-2.1-or-later. |
| mpv | `0017-ao_avfoundation-stall-supervision-after-engagement.patch` | Keeps supervising the passthrough clock after engagement: a clock that has not changed for the stall time (2 s by default, `compressed-start-grace` when longer), with a second of audio delivered past it, gets rate 1 again, once, unless the player reports playing. The fallback to PCM follows only on positive evidence, from a player the sink has itself seen play since the last event: every clock that can be read still to within a millisecond for a stall time, all of it after a request made in the same park. Every event starts the park afresh, so a stop or a request from before an event never counts after it. After any event (a route change, the hold, a time jump, mpv's own start, unpause or reset, a waiting player, engagement) there are only requests, one in each event window (15 s, or the stall time plus 1 s when that is longer), until a clock has been seen moving for half a second. System pauses (audio session interruptions and a lost route, observed on iOS and tvOS) latch the watch off, and a slow source and the end of a stream are not stalls; at the end of a stream there is one request and nothing else, with no fallback and no read from mpv, which ends the title by its own timing. Observes `AVPlayerItemTimeJumpedNotification`, which is an event like the others. Adds the `ao-avfoundation-compressed-hold` option, read while the output runs, binds the passthrough block to the mpv instance and reload it belongs to, and adds `mp_async_queue_ends_with_eof()` to mpv's `filters/f_async_queue.c`, declared in `filters/f_async_queue.h`: the only two files outside the output that it touches. Changes the modules of `0012`, `0014`, `0015` and `0016`. LGPL-2.1-or-later. |
| mpv | `0018-ao_avfoundation-time-control-diagnostics-for-passthrough.patch` | Diagnostics only. The passthrough sink logs the warning `time control: <state> reason=<reason> pos=<clock>` on an item's first reading and whenever `AVPlayer`'s `timeControlStatus` or `reasonForWaitingToPlay` changes, read at the start of a feed step, so that release builds, which ask for warnings only, can see the player's own state (engine 3.4.15). The line holds no fault substring. The binding tells the two waiting reasons of iOS and tvOS 15 apart behind an availability check; the stall line of `0017` still prints them as 4. Changes the modules of `0014`, `0015` and `0016`, and no player call. LGPL-2.1-or-later. |
| mpv | `0019-command-keep-the-audio-chain-when-audio-spdif-leaves-the-decoder.patch` | Skips mpv's rebuild of the audio decoder and filter chain for an `audio-spdif` write that cannot change the playing decoder: the write runs at once (not a queued callback), the active track is decoded to PCM on the player thread, not as the fallback from a failed passthrough attempt, it does not come from a timeline (EDL, CUE sheet, ordered chapters), and the new list does not name its codec. The rebuild kept the audio output and its queue but zeroed mpv's A/V sync count, so the picture stood until the queued audio had played: 3.4 to 3.8 s with the AVFoundation output. Every write that does change the decoder, and every other decoder option, rebuilds as before. Changes `player/command.c` and the decoder wrapper. LGPL-2.1-or-later. |
| mpv | `0020-vo_avfoundation-presentation-timing-and-pacing.patch` | Video output, part 1: the playback rate estimator, the media-mode timebase servo, the CoreMedia timebase and frame pacing (readiness wait, deadline drops, recovery throttle). LGPL-2.1-or-later. |
| mpv | `0021-vo_avfoundation-pixel-kernels-geometry-and-pools.patch` | Video output, part 2: upload copies and the direct subtitle blends (vectorised with NEON on arm64, bit for bit equal to their scalar forms), the YUV subtitle composite in a fixed evaluation order, host layer pixel size and frame-space geometry, and the CoreVideo pools. LGPL-2.1-or-later. |
| mpv | `0022-vo_avfoundation-frame-path.patch` | Video output, part 3: software uploads and colour tags, pixel aspect, the Dolby Vision transfer repair, samples, and Picture in Picture composites that blend into the decoder's buffer and keep the changed rows, so each presented image carries its subtitle exactly once. A buffer that may be on screen is written only when it is presented again: a redraw's rows are prepared elsewhere and each changed row is written once, so the picture never passes through a state without its cue, and switching compositing off changes nothing on screen. LGPL-2.1-or-later. |
| mpv | `0023-vo_avfoundation-subtitles.patch` | Video output, part 4: every subtitle object drawn into one canvas (primary and secondary together), change tracking, dirty tracking and timed subtitle samples. LGPL-2.1-or-later. |
| mpv | `0024-vo_avfoundation-layers-and-observers.patch` | Video output, part 5: the host and subtitle layers, their renderers and timebase, the main-thread hops, the resize and app-state observers, and the layers' last release on the main thread. LGPL-2.1-or-later. |
| mpv | `0025-vo_avfoundation-add-the-video-output.patch` | Adds `vo=avfoundation` (meson feature `vo-avfoundation`, first in the video output list) with its `avfoundation-*` options and the VideoToolbox device it registers. LGPL-2.1-or-later. |
| mpv | `0026-vo_avfoundation-subtitle-brightness.patch` | Adds `avfoundation-sub-brightness` (0 to 100 percent, 100 by default), which darkens the finished subtitle canvas and the Picture in Picture snapshot once per render without touching alpha. At 100 nothing runs and the output is unchanged. A new value renders the current subtitles again and asks for a redraw, which shows it while paused in host presentation. LGPL-2.1-or-later. |
| mpv | `0027-vo_avfoundation-flush-subtitles-once-at-a-reset.patch` | Drops the second subtitle flush a reset queued on main, which could run late and remove the first cue after a seek. LGPL-2.1-or-later. |
| mpv | `0040-vd_lavc-tolerate-a-short-burst-of-hardware-decoding-errors.patch` | Once hardware decoding has output a frame, a run of decoding errors ends it only after two keyframes fail to recover it or after 240 errors, instead of at the first error with `hwdec-software-fallback=yes`. Probing still falls back at once. LGPL-2.1-or-later. |
| mpv | `0050-command-refresh-queued-pcm-on-audio-only-speed-changes.patch` | Refills queued PCM at the new speed on fully seekable audio-only playback and clears the saved PCM delay on device reset (engine 6.10). LGPL-2.1-or-later. |
| mpv | `0051-ao_avfoundation-restart-only-a-playing-output.patch` | A system notification restarts the decoded PCM output only while it plays; a paused output starts at the unpause. The observer holds the output's queue instead of the output, so a notification that arrives as the output closes touches nothing freed. LGPL-2.1-or-later. |
| mpv | `0052-ad_spdif-carry-on-after-a-packet-that-cannot-be-muxed.patch` | Drops a passthrough packet the muxer refuses and carries on, instead of staying silent until the next seek. LGPL-2.1-or-later. |
| mpv | `0053-ao_avfoundation-start-the-pcm-clock-with-the-first-buffer.patch` | Starts the bounded PCM output's clock once its first buffer is queued, so decoded audio isn't early over tvOS AirPlay. LGPL-2.1-or-later. |
| libass | `0001-ass_font-improve-symbol-font-base-offset.patch` | Upstream libass commit `057a5334` ("ass_font: improve symbol font base offset", merged with libass pull request #946), unchanged, with its upstream attribution: works out a symbol-encoded font's base offset from its character map, the way GDI does, instead of always using `0xF000`, and looks up only characters up to U+00FF and from U+F020 to U+F0FF in such a font, so Webdings, Wingdings and similar fonts given non-Latin text place their glyphs as today's engine does. ISC. |
| libass | `0002-render-cache-rendered-events.patch` | Upstream libass pull request #951 ("render: cache rendered events", by kasper93), at its head commit `f96a521a`, unchanged, with its upstream attribution. The pull request was open when it was taken. Caches the finished images of events that do not depend on the time (no `\move`, `\fad`, `\t`, karaoke or scrolling effect), keyed by text, style, margins and a snapshot of every setting and track state the output depends on, within a 32 MiB budget. An unchanged sign with a vector clip, or a line with a background box, is then reported unchanged instead of changed on every frame. ISC. |
| libass | `0010-render-keep-unresolved-glyphs-per-event.patch` | Vivid's own patch on top of `0002`; see [libass](#libass). Keeps output with glyphs that no font could provide to the event that rendered it, which looks its own entry up first, keeps every entry a frame uses until the next frame has been rendered, so an event on screen reuses its entry however full the cache is, even when it draws nothing visible, renders such events once more after any font gains a fallback face, adds the event's Effect to the cache key, releases the cache whenever the state snapshot changes, and gives image clones their image's type. ISC. |
| libass | `0011-render-own-the-override-name-and-allocate-bracket-types.patch` | Two memory fixes for cases Vivid doesn't reach but other users of the package can: the override style keeps no pointer to the caller's name, and turning bracket matching on after text has been shaped no longer writes through NULL. ISC. |
| libass | `0012-font-open-the-named-instance-a-provider-asks-for.patch` | Opens the named instance of a variable font that Core Text asks for, and gives it that instance's weight, so PingFang is drawn in Regular where Regular was asked for and not always in Medium (see [Chinese subtitles](#chinese-subtitles)). ISC. |
| FreeType | `0001-truetype-use-the-blend-axis-count-for-private-varc-axes.patch` to `0015-truetype-fix-the-metrics-of-varc-glyphs.patch` | Fifteen upstream fixes made after 2.15.0, unchanged but for the line numbers of `0012` to `0015`, with their upstream attribution. `0002` to `0011` are for the HVF driver: a memory leak, errors from damaged glyphs and tables, named instances and weights that were set but not drawn, a font that must be in memory, and the availability check for tvOS. The others stop crashes, runaway work and wrong metrics in the variable font code that a damaged or hostile font in a video could reach. FTL, like FreeType. |
| FreeType | `0020-truetype-use-the-first-of-two-mappings-for-the-end-of-an-axis.patch` | Vivid's own. PingFang's `avar` table maps the end of its weight axis twice, and FreeType used neither, so Semibold came out half as thick again as Apple draws it. Uses the first, as Core Text and HarfBuzz do. FTL, like FreeType. |
| libdovi | `0001-capi-return-an-error-instead-of-aborting-on-any-input.patch` | Makes every C API function return its normal error result instead of aborting the process, for any input (see [libdovi](#libdovi)). Valid input gives the same results. MIT, like libdovi. |
| uavs3d | `0001-version-describe-tag-1.2-without-git-history.patch` | uavs3d's `version.sh` derives the build number and commit id from Git, which an archive build has not got. The patch fixes them for tag 1.2, so `version.h` holds today's `VER_BUILD 1`, `VERSION_STR "1.2.1"` and `VERSION_TYPE "release"`, the pkg-config version stays 1.2.1, and `VERSION_SHA1`, which `uavs3d_create` prints, is uavs3d's own commit for the tag (`0e20d2c2…`) instead of today's third-party build identifier. BSD-3-Clause, like uavs3d. |

FriBidi, HarfBuzz, libunibreak, libplacebo and uchardet are built unpatched, like dav1d: their series files are empty. None needs a change to build with Xcode 26.6. Today's libplacebo carried upstream commit `a22f0dff` (a Python 3.14 fix for its Vulkan code generator, with no effect on the generated code); it is not needed here, because meson runs under Xcode's Python 3.9 and libplacebo is built without Vulkan.
Release `0.4.0` drops Little CMS, shaderc, MoltenVK and libbluray, along with libbluray's patch (see [What the engine no longer builds](#what-the-engine-no-longer-builds)).

The audio output patches add one module each, with the pure C decisions first and the Objective-C bindings last (`0016`), and each adds its own files to `meson.build`, so every stage of the series builds.
`0017` then changes those modules and mpv's `filters/f_async_queue.c` and `filters/f_async_queue.h`, without adding a file, to keep supervising the passthrough clock after engagement (engine 3.4.16, 6.8).
`0018` adds the time-control line to the passthrough modules (engine 3.4.15).
`0019` changes `player/command.c`, `filters/f_decoder_wrapper.c` and `filters/f_decoder_wrapper.h` (engine 6.9).
Its four [audio-spdif vectors](../../engine/tests/audio_spdif_vectors.c) run separately from `test-audio` because they need a host build of libmpv.
With `MPV` pointing to the patched mpv source, `LIB` to the directory containing its macOS dynamic library and `AAC` to a generated AAC file, run them from the repository root.

```sh
cc -std=c11 -Wall -Wextra -Werror -I "$MPV/include" engine/tests/audio_spdif_vectors.c "$LIB/libmpv.2.dylib" -Wl,-rpath,"$LIB" -o "$LIB/audio_spdif_vectors"
"$LIB/audio_spdif_vectors" "$AAC"
```

The [speed vectors](../../engine/tests/audio_speed_vectors.c) for `0050` use the same host library and a generated Matroska file.
Use a writable host build directory for `LIB` and an FFmpeg command-line build with PCM encoding.

```sh
ffmpeg -v error -f lavfi -i anullsrc=r=48000:cl=mono -t 30 -c:a pcm_s16le "$LIB/silence.mka"
cc -std=c11 -Wall -Wextra -Werror -I "$MPV/include" engine/tests/audio_speed_vectors.c "$LIB/libmpv.2.dylib" -Wl,-rpath,"$LIB" -o "$LIB/audio_speed_vectors"
"$LIB/audio_speed_vectors" "$LIB/silence.mka"
```

The video output patches add their modules first (`0020` to `0024`, which `meson.build` does not build yet) and the output itself last (`0025`), which adds them all to `meson.build`.
Later changes to the output follow it, the subtitle brightness (`0026`) and the single subtitle flush at a reset (`0027`).
Vivid's own patches for the AVFoundation video and audio outputs, Dolby Vision and the other kept behaviour are written from the [patch specification](../playback/lucid-engine-patch-spec.md), in these number ranges: audio output mpv 0010 to 0019 (all ten, including the E-AC-3 carrier rate, the output-chain wake and the `audio-spdif` write that leaves the decoder as it is), video output mpv 0020 to 0039 (0020 to 0027 so far), decoder work mpv 0040 to 0049 (0040 so far) and FFmpeg 0010 to 0029 (0010 to 0012 so far), and later audio fixes from mpv 0050 (0050 to 0053 so far).
libass takes upstream changes as `0001` to `0009` and Vivid's own from `0010`.
FFmpeg's two upstream fixes are `0003` and `0004`.

Each part was written on its own implementer branch, against the pristine source with the patches already on the pipeline branch, and the three were then merged into one series per library. Only one hunk needed regenerating: the `meson.build` hunk of `0025`, which follows the audio output's `meson.build` additions in the merged series and so moved from line 1525 to line 1532. Its content is unchanged, and the merged tree is identical to applying the original `0025` after the audio output patches. Every prefix of every series applies to the pristine source with `patch -p1 -F0` without offsets, fuzz or leftover files, and changes exactly the files its patches name.

To add a patch, write it against the pristine source (or the previous patch in the series), add its SHA-256 and file name to the `series` file after the last patch that touches the same files, and push.
That is usually the end of the series, and need not be (engine 8.2): a patch that only touches files no later patch in the series touches sits at its number's place, as `0017`, `0018` and `0019` do after `0016`: the build applies the patches in the order the `series` file lists them, and every prefix must still apply without offsets.
The build fails if the files a series changes differ from the files its patches name.

## libdovi

libdovi is the C API of the `dolby_vision` crate (Rust, MIT). Two callers in the engine hand it Dolby Vision RPUs taken straight from the media: libplacebo, which mpv calls for every frame that carries an RPU, and FFmpeg's profile 7 conversion in Vivid's Dolby Vision patch (FFmpeg `0011`). The [patch specification](../playback/lucid-engine-patch-spec.md) (5.13) sets the requirements.

### Built from source

- **Source and pins:** tag `libdovi-3.3.2` of `quietvoid/dovi_tool` (commit `4fd2b223`, archive SHA-256 `8ccb1922…`), its locked crates, Rust 1.98.0 and cargo-c 0.10.25, all pinned as above. Rust 1.98.0 ships a standard library for every slice's target, tvOS included, so no nightly and no `-Zbuild-std` is needed.
- **Build:** `cargo cinstall --release --frozen --library-type=staticlib --target <triple>` in the crate folder, with `IPHONEOS_DEPLOYMENT_TARGET` or `TVOS_DEPLOYMENT_TARGET` set to 14.0 and `--remap-path-prefix` keeping build paths out of panic locations. It is built first, so FFmpeg's and mpv's configure steps find its `dovi.pc` where libplacebo's pkg-config file requires it.
- **Form:** framework `Libdovi`, module `Libdovi`, with `Headers/rpu_parser.h`, as today. The header, the pkg-config name `dovi` and the 21 exported `dovi_*` functions are unchanged; `check` compares them, for every slice, with today's prebuilt as the last green run with the prebuilt recorded it in [`engine/config/expected-libdovi.txt`](../../engine/config/expected-libdovi.txt) (the header's SHA-256 and the exported C API).
- **Minimum OS:** the crate's own objects carry 14.0. Rust's prebuilt standard library keeps Rust's own minimums: `LC_VERSION_MIN_IPHONEOS` or `LC_VERSION_MIN_TVOS` 10.0 on the devices and 14.0 on the simulators, the same as today's prebuilt.
- **Embedded bitcode removed:** Rust's prebuilt standard library objects carry LLVM bitcode for cross-crate LTO, written by a newer LLVM (22) than Xcode 26.6's `nm` and linker read. The build removes the `__LLVM` sections with the toolchain's own `rust-objcopy`; the machine code is unchanged, and `check` requires no `__LLVM` segment.
- **Callers:** `check` records the `dovi_*` functions the libplacebo built here imports (parse, the header and display management queries, and their frees) and those the built FFmpeg imports (the ones its Dolby Vision patch calls), requires each to be exported, and requires libplacebo's to be the six today's libplacebo calls.

### Crash-proof patch

Upstream builds libdovi's C library with `-Cpanic=abort`, so any panic while parsing, converting or writing an RPU ends the app, and several malformed RPUs reach one. Vivid's patch `0001`:

1. builds the library with `-Cpanic=unwind` and runs the body of every exported function (all 21, not only the ten FFmpeg and libplacebo call) inside `catch_unwind`, so no panic reaches or aborts at the C boundary. A caught panic gives the function's normal error result: an `RpuOpaque` carrying an error from the parsers, a null pointer from the getters and writers (the writers also record the error), and −1 from the functions that return a status. A function that was changing the RPU when it panicked drops the RPU, so a half-converted RPU is never written out;
2. checks every count read from the RPU against what the rest of the input could hold before reserving memory for it (a pivot takes the base layer bit depth, a reshaping piece at least two bits, an extension block nine, an EMDF payload byte eight), and caps what is reserved up front at 64 elements. An allocation the system refuses aborts a Rust program whatever its panic setting, so catching panics alone would not be enough;
3. refuses to write a field that holds `u64::MAX`, which an Exp-Golomb code with 64 leading zeros gives a field parsing only stores. The crate's bit writer cannot encode that value and first writes 512 MiB of zero bits; the write failed anyway, and now fails before reserving anything;
4. returns no header when the header says display management data is present but that query could not build it, because libplacebo reads the display management result without checking for null;
5. treats a null buffer as a parse error, and no longer builds a `Vec` from a null pointer when freeing an `RpuOpaqueList` that carries an error.

Every check fires only on input that could not parse or write anyway, so input that did not abort before gives the same results, bytes and structures. Error texts change only where one of these checks fires first; every added text is a single line without any of the fault substrings Vivid's log consumers look for.

### C API test

`lucid.py test-libdovi` (the libdovi C API test job) builds libdovi for the runner from the same pinned source, toolchain and crates, twice: unpatched (with upstream's `-Cpanic=abort`) and with the series. It requires identical headers and exports, then links [`engine/tests/libdovi/harness.c`](../../engine/tests/libdovi/harness.c) against each build and runs the corpus [`libdovi_test.py`](../../engine/tests/libdovi/libdovi_test.py) generates, one process per case, so a case that aborts the unpatched build is recorded rather than ending the run. Each case goes through:

- FFmpeg's profile 7 conversion sequence (parse, error, mode 2, write, frees) and libplacebo's sequence (parse, header, the display management query whenever the header says the data is present, which must then not be null, and the frees);
- every parser, getter and writer, every conversion mode (0 to 4, 5 and 255), the active area and mapping edits, the RPU file parser and, once, every function with null pointers.

The corpus holds about 19,400 cases:

| Group | What | Patched build must |
| --- | --- | --- |
| Valid RPUs | every RPU in libdovi's test assets (profiles 5, 7 FEL and MEL, 8.1 and 8.4, CM v2.9 and v4.0, AV1) plus RPUs written field by field here, each given to the parser for its form | give byte-identical dumps to the unpatched build |
| Abort classes | one changed field with a recomputed CRC: a mapping method code of 2 or more; linear interpolation in a first-order piece; the CRC range class FFmpeg's guard skips; unknown CM v4.0 level 8, 9 and 10 lengths; very large Exp-Golomb counts; curves mixing polynomial and MMR pieces | return error results (the writer class parses as upstream, and only writing fails) |
| Guard vectors | the four vectors of the specification's 9.4, and boundary cases | return error results |
| Zero-filled, truncated, random | zero-filled buffers after every start pattern libdovi recognises; every truncation of profile 5, 7 FEL, 7 MEL and 8.1 RPUs; random bytes from a fixed seed after every start pattern | return error results |
| Bit flips | every single-bit flip of a profile 7 FEL and a MEL RPU | return error results |
| Structured fuzz | valid RPUs with random byte changes and a corrected CRC, so parsing reaches the mapping and display management data | not abort |

Results at `11994e3` (run 38368890048, `macos-26`): 19,381 cases; the patched build never aborted and used at most 2.5 MB per case; the unpatched build aborted on 6,157 cases and on every abort class, and peaked at 1.5 GB in one case. All 1,931 valid asset RPUs and the 9 written ones gave byte-identical dumps from both builds. Where the unpatched build did not abort, results matched apart from 1,716 cases whose error text changed because a count check fired first and 15 whose header query rule 4 turned into null (RPUs without display management data, converted with mode 4, which neither FFmpeg nor libplacebo does). Very large counts abort the unpatched build on the runner only where the allocation is refused: counts up to 2^40 and EMDF sizes up to 2^32 are allocated lazily there and did not abort, while 2^48 and above did, apart from one pivot count of 2^64−2, which wraps to no pivots at all.

The test fails on any abort, crash or hang (20 s per case) of the patched build, on more than 64 MiB of memory for one case, on any unexpected result, and on any difference from the unpatched build wherever that build does not abort, other than error texts the patch's own checks change and headers rule 4 above turns into null. It also requires the unpatched build to abort on every abort class, which shows the corpus reaches each abort site. The summary, with the abort counts per class and group, appears on the workflow run page, and the report is uploaded as `lucid-engine-libdovi-test`.

## Dependencies

The seven libraries FFmpeg, libass and libmpv depend on are built from upstream source with each project's own build system, at the versions, options, flags, assertions, optimisation and deployment targets of today's binaries (apart from FreeType, now 2.15.0 with its HVF driver and `mmap` on), as the [library build facts](lucid-engine-libs-build-facts.md) record them. Each is installed on its own (`<work>/<slice>/deps/<name>`), keeps only its headers, its static library and the pkg-config file consumers use, and its pkg-config file is then made visible to the libraries built after it.

| Library | Build | Options (`engine/config/`) | Deployment target | Assertions |
| --- | --- | --- | --- | --- |
| FreeType 2.15.0 | meson, `release` | `freetype-meson.txt`: brotli, bzip2, HarfBuzz and PNG off; HVF and mmap on; `zlib=system` | 13.0 | none in the code |
| FriBidi 1.0.12 | meson, `release` | `fribidi-meson.txt`: no binaries, deprecated API, docs or tests | 13.0 | none in the code |
| HarfBuzz 8.1.1 | meson, `release` | `harfbuzz-meson.txt`: today's four options, plus every optional backend (GLib, GObject, cairo, ICU, chafa, introspection, Graphite, CoreText) disabled explicitly instead of left to detection on the build host | 13.0 | on |
| libunibreak 6.1 | upstream's `configure` and make | `unibreak-configure.txt`: static only; `CFLAGS` are the cross flags alone, so it is unoptimised, as today | 13.0 | on |
| uavs3d 1.2 | CMake `Release`, Makefiles | `uavs3d-cmake.txt`: `COMPILE_10BIT=1`; arm64 NEON assembly; only the library target is built | 15.0 | off |
| uchardet 0.0.8 | CMake `Release`, Makefiles | `uchardet-cmake.txt`: no command-line tool | 13.0 | off |
| libplacebo 7.351.0 | meson, `release` | `libplacebo-meson.txt`: OpenGL, Dolby Vision and libdovi on; Vulkan, shaderc, Little CMS, d3d11, glslang, xxhash, unwind, demos and tests off | 14.0 | on |

- **Flags:** every library gets exactly the cross flags of the build facts (1.4): `-arch arm64 -isysroot <SDK> -target <triple> <version-min flag>`, plus `-DHAVE_FORK=0` on tvOS, as `CFLAGS`, `CPPFLAGS`, `CXXFLAGS` and `ASMFLAGS` (through the meson cross file for meson projects), and `-lc++` plus the same flags as `LDFLAGS`. The minimum OS is the library's own (column above), as today; clang raises a 13.0 arm64 simulator target to 14.0, as it did today.
- **Assertions:** the meson libraries keep meson's default `b_ndebug=false`, not the `b_ndebug=true` the libass and mpv cross files use, so HarfBuzz and libplacebo keep their assertions as today. The CMake libraries are `Release` builds, which define `NDEBUG`, as today.
- **CMake projects** get the common values of facts 1.4: `BUILD_SHARED_LIBS=0`, `CMAKE_BUILD_TYPE=Release`, `CMAKE_INSTALL_PREFIX=/lucid-engine`, `CMAKE_OSX_ARCHITECTURES=arm64`, `CMAKE_OSX_SYSROOT=<sdk>`, `CMAKE_POLICY_VERSION_MINIMUM=3.5`, `CMAKE_SYSTEM_NAME=iOS` or `tvOS`, `CMAKE_SYSTEM_PROCESSOR=arm64` and `CMAKE_VERBOSE_MAKEFILE=0`. They are also pointed at Xcode's Python (`Python_EXECUTABLE`, `Python3_EXECUTABLE`), the one meson runs under, for their code generators, so no other Python on the runner is picked up.
- **libunibreak** is configured from upstream's release tarball, whose `configure` script upstream generated from the tag's tree; today's build generated it on the build host from the tag archive. The library's sources and flags are the same. The tarball's `config.sub` (2018) does not know `arm64`, so `--host` is `aarch64-ios-darwin` or `aarch64-tvos-darwin`, its canonical name for today's `arm64-ios-darwin` and `arm64-tvos-darwin`.
- **HarfBuzz** gets one meson cross-file property from `harfbuzz-cross.txt`, `has_function_sincosf = false`: Xcode 26.6's clang has a `__builtin_sincosf`, which meson's check takes as the function being present, but the SDK declares no `sincosf`, so HarfBuzz would fail to compile. Xcode 15.4's check found none, so this keeps today's code (it calls `sinf` and `cosf`, which clang joins into `__sincosf_stret`).
- **uavs3d** writes `version.h` and `uavs3d.pc` into its source folder while configuring, so it is built from a copy; patch `0001` gives `version.h` today's version values.
- **libplacebo** uses the slice's own libdovi through pkg-config (today it was also given libdovi's include and library paths directly, which changes nothing). Built from archives without Git, it reports `v7.351.0` as its version.
  It still needs the `3rdparty/Vulkan-Headers` submodule (v1.4.310) with Vulkan disabled: its Vulkan stubs (`src/vulkan/stubs.c`) and its public `libplacebo/vulkan.h`, which it always installs, include `vulkan/vulkan.h`.
  Its Vulkan entry points stay defined as stubs that log `libplacebo compiled without Vulkan support!` and return nothing, so its exported API keeps the same names.

### What the engine no longer builds

The engine's only video output is mpv's `avfoundation` VO (`vo=avfoundation`, Vivid's patches `0020` to `0027`), which presents through AVFoundation and Core Image and uses no Vulkan.
Everything that existed only for Vulkan or for features Vivid never reaches is no longer built, so the app links less code and the pipeline builds faster.
The app's own direct FFmpeg users were checked first: `iosApp/CShims/VividStillC` (demuxing, decoding and `sws_scale`), `VividAudioClipC` (demuxing, decoding and `swresample`) and `VividAudioFilterC` (`avfilter_get_by_name` for `alimiter` and `acompressor`).
None of them encodes or muxes.

| Removed | Was used for | Why it can go |
| --- | --- | --- |
| MoltenVK 1.4.1, with SPIRV-Cross, SPIRV-Tools, SPIRV-Headers, Vulkan-Headers 1.4.334 and cereal | the Vulkan driver for mpv's `gpu` and `gpu-next` outputs and FFmpeg's Vulkan code | Vivid never creates a Vulkan instance; its static initialisers ran at every launch for nothing |
| shaderc 2025.5, with glslang, SPIRV-Tools and SPIRV-Headers | compiling GLSL to SPIR-V for Vulkan | only Vulkan needs SPIR-V |
| Little CMS 2.17 | ICC profiles in mpv's and libplacebo's GPU renderers | the `avfoundation` VO doesn't use them |
| libbluray 1.4.0, with libudfread, and its patch `0001` | mpv's `bluray://` protocol for local discs, folders and images | Vivid only plays what media servers stream |
| FFmpeg's muxers, apart from `spdif` | writing containers (`ffmpeg`, recording, `stream-record`) | nothing in the engine or the app writes a container; mpv's `ad_spdif` needs `spdif` to wrap AC-3 and E-AC-3 for passthrough |
| FFmpeg's encoders | encoding (mpv's encoding mode and screenshots) | mpv never encodes or takes a screenshot in Vivid |
| FFmpeg's Vulkan code: `--enable-vulkan`, the six Vulkan hwaccels and eleven `*_vulkan` filters | Vulkan decoding and filtering | no Vulkan; `--disable-vulkan` now keeps configure from detecting it |
| FFmpeg's `libplacebo` filter | GPU filtering through libplacebo | it needs libplacebo's Vulkan API (configure checks for `pl_vulkan_create`) |

mpv is built with `-Dvulkan=disabled`, `-Dlibbluray=disabled` and `-Dvideotoolbox-pl=disabled` (the VideoToolbox interop for libplacebo, which needs Vulkan), and with `-Dlcms2=disabled`, `-Dshaderc=disabled` and `-Dspirv-cross=disabled`, so nothing is left to detection.
Its OpenGL ES paths (`gl`, `plain-gl`, `ios-gl`) are unchanged.
libplacebo stays, built with `-Dvulkan=disabled`, `-Dshaderc=disabled` and `-Dlcms=disabled`: mpv requires it, and it parses Dolby Vision RPUs through libdovi.
FFmpeg keeps every decoder, demuxer, parser, bitstream filter and protocol, and the CPU filters (among them `bwdif`, `yadif`, `w3fdif`, `estdif`, `scale`, `hwdownload`, `alimiter` and `acompressor`).
`hwcontext_vulkan.h` is still installed, because FFmpeg installs it whatever is enabled, so the `Libavutil` module map still excludes it and its header count stays 109.

The symbol closure check shows that nothing in the link set needs IOSurface any more (the IOSurface keys the libraries use come from CoreVideo), so `app-link.txt` no longer lists it.
A local `ios-arm64-simulator` build on an Apple silicon Mac with Xcode 27.3 (not the pinned 26.6) shrank that slice's static archives from 70,254,840 bytes in release `0.3.0` to 40,595,048: shaderc's 16.5 MB, MoltenVK's 6.9 MB, Little CMS's 0.6 MB and libbluray's 0.7 MB are gone, and `Libavcodec` lost 2.7 MB, `Libavformat` 1.5 MB, `Libplacebo` 0.4 MB and `Libavfilter` 0.3 MB.
The `ios-arm64` slice went from 69,828,856 bytes of media libraries (without `VDC`) to 40,173,744 in the same local build.
These are archive sizes, not what the app grows by, because the app's link dead-strips unused code.
An unsigned Release build of the iOS app for devices, from the same source with only the engine package changed (release `0.3.0`'s frameworks against those local slices, each as a local package), measured: the `Vivid` executable 88,439,032 bytes against 73,473,984, the zipped `Payload` (an unsigned IPA) 36,411,165 bytes against 31,428,846, and the executable's static initialisers (`__init_offsets`) 39 against none.
Launches of simulator Release builds of the same two packages, recorded with `xctrace`'s App Launch template on the iPhone 18 Pro simulator (iOS 27.2), five of each, alternating: the `Vivid` image ran 39 static initialisers taking 3.47 to 4.23 ms (median 3.82 ms) with release `0.3.0` and none with the local slices, the process as a whole 450 against 411, and dyld's Launch Executable phase took a median of 1.33 s against 1.31 s, a difference inside the simulator's run-to-run spread.
Different Xcode versions built the two engines, so the figures are indicative until a CI build on Xcode 26.6 is measured the same way, and no device launch was measured.
The libraries this change does not touch differ from `0.3.0` by a few kilobytes at most, from the different Xcode.

### Link-time optimisation

The engine is not built with link-time optimisation (LTO), and should not be.
It ships static xcframeworks, so with LTO every archive would hold LLVM bitcode instead of machine code, and the app's linker would have to re-optimise all of it in every app build.
The pipeline's checks read the archives with `nm` and `otool` (exported and hidden symbols, imports, platforms and minimum OS, the symbol closure and the test link), and its reproducibility checks compare the machine code; bitcode archives would defeat both, as libdovi's Rust bitcode already showed (see [libdovi](#libdovi)).
The app's link already dead-strips unused code; what LTO would save on top of that was not measured.

### Dependency cache

The dependencies take a large part of a slice's build time, so CI keeps their builds. `lucid.py build --cache DIR` gives every dependency a key: the SHA-256 of its pins (its source, its parts, the toolchain and the build tools), its patch series, its option files, the code of the functions that build it, and the keys of the libraries it builds against (libplacebo's include libdovi's). A cached build is reused only when its key is equal; any other dependency is built and stored. `lucid.py cache-key --slice <slice>` prints the key of all of a slice's dependencies together.

The workflow restores the cache with `actions/cache` under that key, or failing that the slice's most recent entry (GitHub lets a run restore entries saved on its own ref or on `main`, so a pull request's first run builds every dependency unless `main` has them), and saves it whenever the run built a dependency: under the key once every dependency is in the cache, otherwise under a key of its own that the next run still finds. Each dependency's provenance records whether it was built or reused, its key, and the toolchain that built it. The checks run on reused builds exactly as on new ones.

Timings on the `macos-26` runners (run 38425539055), when the pipeline still built eleven dependencies, among them shaderc and MoltenVK: building all eleven took 10 to 18 minutes per slice (shaderc 3 to 5, MoltenVK 5 to 10, the simulators' longest because MoltenVK also builds their x86_64 code, HarfBuzz about 1), and a slice job 18 to 27 minutes. With every dependency reused, a slice job takes about 10 minutes, as before. A slice's cache entry is about 10 MB.

## libass

libass 0.17.5 is built for every slice with five patches, listed in [Patch series](#patch-series), against the FreeType, FriBidi, HarfBuzz and libunibreak built here (see [Dependencies](#dependencies)). Unpatched upstream draws subtitles with the same pixels as today's engine, but a parity check found it costs more on every frame:

- an unchanged sign with a vector clip, and an unchanged SubRip line drawn with a background box (`BorderStyle` 4), are rebuilt into new image buffers on every frame, and libass compares images by buffer, so it reports a change on every frame and the video output re-renders and re-enqueues the same subtitles;
- for a static event with a character that no font can provide (no font covers it, or the suggested font file cannot be opened), font fallback is searched again on every frame;
- symbol fonts (Webdings, Wingdings) given non-Latin text place their glyphs differently from today's engine.

A review of upstream libass found that upstream commit `057a5334` (patch `0001`) fixes the symbol fonts, and that upstream pull request #951 (patch `0002`), applied to 0.17.5, gives today's change reports, pixels and fonts on large corpora. Both are taken unchanged; neither needed editing to apply.

### Vivid's patch 0010

`0002` caches an event's images under its text, style and margins, so it can keep a render with missing glyphs: another event with the same text later reuses them, and an event keeps them even after a later character of the same render, or another event, has added a font face that covers them. Unpatched libass shows those glyphs from the next frame. Patch `0010` (ISC, like libass) closes these gaps and changes nothing else:

- **Unresolved glyphs stay with their event.** A glyph is unresolved when `ass_font_get_index()` finds none for a printable character, after its fallback search. Output with an unresolved glyph never goes into the shared entry for its key; that entry only records it, and the event keeps its own entry, under an owner id kept in its `ASS_RenderPriv` and the number of fallback faces added to any font when its render started. Another event with the same text renders its own text once, with the fonts as they are then, and never inherits missing glyphs.
- **The event finds its own entry first.** An event that has its own entry looks it up directly, with a cache lookup that never creates an entry (`ass_cache_find()`, added by `0010`), and goes through the shared entry only when its own is missing. The shared entry holds no images, and the cut at the start of each frame drops it whenever the images on screen exceed the budget (more than 32 MiB of static images at once, such as four full-frame drawings and a large line at 2160p), so the event must not depend on it.
- **A frame keeps the entries it used.** Every entry a frame uses gets a reference of its own until the next frame has been rendered, as the frame's images keep theirs. The cut at the start of a frame therefore cannot drop the entry of an event still on screen, even one that draws nothing visible (fully transparent, off screen or clipped to nothing) and so has no image to keep it. Such an event is searched for once per appearance, plus once per added fallback face, however full the cache is, and a static event that draws nothing is not rendered again either; with `0002` alone, or the first version of `0010`, it was rendered and searched again on every frame under that pressure. The references belong to the renderer, not to events: each is released once the next frame has been rendered, or when the renderer is freed, so freeing an event or a track leaves nothing behind.
- **New fallback faces are picked up once.** When any font gains a fallback face, each event holding such an entry is rendered once more: on its next frame, or on the same frame when it is rendered after the face was added. Glyphs the new face covers appear when unpatched libass shows them. That costs at most one extra render, and one extra change report, per added face, and nothing while no faces are being added; an event whose glyphs cannot be resolved is not searched for again on later frames. Output without unresolved glyphs is shared and kept as before, because a new face is appended and glyphs that were found keep their face.
- **Effects are part of the key.** Without the event's Effect field in the key, an event with a Banner or Scroll effect could reuse the static images of an earlier event with the same text and not move.
- **Memory is released on every state change.** `0002` bounds the cache at 32 MiB, evicting the least recently used entries, and empties it when the renderer is reconfigured (frame or storage size, margins, aspect ratio, font scale, hinting, line position, style overrides, and `ass_set_fonts`), and when the renderer is freed. `0010` also empties it whenever the snapshot of settings and track state changes, since entries of an older snapshot can never match again: after the shaper, line spacing or margin use changes, or the track's styles or header change.
- **Image clones keep their type.** `0002` hands out copies of cached images without setting their `type`; `0010` copies it.

### Chinese subtitles

Core Text's fallback for a Chinese character is PingFang, the only font on iOS and tvOS with every Simplified Chinese character.
Since iOS and tvOS 18 and macOS 15 that file is a collection of variable fonts whose outlines are in Apple's `hvgl` table, which FreeType could not read.
libass then drew a box for each character that no Japanese or Korean font has, and searched for it again and again.

- **FreeType's HVF driver** reads these fonts through Apple's `libhvf`.
  The library is new in iOS and tvOS 18.4 and is linked weakly, so Vivid still opens on iOS 18.0 to 18.3, where the characters stay boxes.
- **`mmap`** is on because the driver takes only fonts that are in memory.
  Reading the file instead would copy its 60 MB each time it is opened.
- **libass patch `0012`** opens the weight that was asked for.
  Core Text lists each named instance as a font, but only Medium is a face of its own in the file.
  It also leaves out such a font when a video brings it along, because libass opens those as a stream, which the driver refuses; the system's copy is used instead.

- **FreeType patch `0020`** draws Semibold as heavy as Apple does.
  [`pingfang.c`](../../engine/tests/libass/pingfang.c), which `lucid.py test-libass` runs, compares the bounds and widths of eight characters in every weight and region with Core Text's, to within 0.1 pixels at 200 pixels to the em.

### Host tests

`lucid.py test-libass` (the libass host test job) builds FreeType, FriBidi and HarfBuzz for the runner from the slices' own `[source:*]` archives and patch series, with only what libass needs (FreeType with the HVF driver and `mmap`, as in the slices; HarfBuzz with `-Dsincosf=__sincosf`, because its configure finds `sincosf` in macOS's libm, which declares it only under that name). It then builds libass for the runner from the pinned 0.17.5 archive five times, with the options in `libass-meson.txt` except `-Dlibunibreak=disabled` (libunibreak is not built for the runner; it only changes where lines wrap):

| Build | Patches |
| --- | --- |
| `upstream` | none |
| `symbol-font` | `0001` |
| `event-cache` | `0001`, `0002` |
| `patched` | the whole series |
| `patched-asan` | the whole series, with AddressSanitizer |

[`engine/tests/libass/harness.c`](../../engine/tests/libass/harness.c) is linked against each build. It renders frames through the public API, with fonts from the macOS system through Core Text or through a font provider of its own, and records for every frame the change value `ass_render_frame()` reports, a hash of the frame composited onto a black canvas with integer blending and cut to the tight bounding box of what is drawn (equal hashes mean frames that look the same), a hash of the image list's sizes, positions, colours and bitmap bytes, the font fallback messages (searches, failed searches and fonts that could not be opened), the time `ass_render_frame()` took, for the builds that have it the size of the event render cache, read through libass's private headers, and for the patched builds the fallback faces added and the glyph lookups that no face could satisfy, read from the counters `0010` adds (every render of an event with unresolved glyphs adds to the second, so it also counts those renders). A frame whose image list hashes like the previous frame's takes that frame's composite hash without blending it again. [`libass_test.py`](../../engine/tests/libass/libass_test.py) writes the scenarios, runs each in its own harness process through every build, and checks:

| Group | Scenarios | The patched build must |
| --- | --- | --- |
| Steady | an opaque box (`BorderStyle` 3) and a background box (`BorderStyle` 4) SubRip line, signs with a vector clip, an inverse vector clip and a rectangle clip, an outlined line with a shadow, a drawing, a plain line, and four of them together; 240 frames each at 1920x1080 and 3840x2160 | report no change after the first render and repeat its images (the second render's, when a fallback face was added at the first). Upstream must report a change on every frame for the background box and the vector clips |
| Dynamic | `\move`, `\fad` and `\fade`, `\t`, karaoke (`\k`, `\kf`, `\ko`, `\K`), animated rectangle and inverse clips, animated box colours (`BorderStyle` 3 and 4), collision shifts, events appearing and leaving, Banner and Scroll effects | report upstream's change value on every frame |
| Mixed | static boxes and clipped signs beside moving, fading and karaoke events, and colliding boxed lines | report a change whenever the frame looks different; its values may be lower than upstream's where upstream rebuilt an unchanged image |
| Pixels | styles, override tags, clips and drawings, 3D transforms, vertical Japanese (`@` font), Arabic and Hebrew, emoji, wrapping styles, recurring lines, the same text with different effects, a code point no font has (through Core Text), layers and collisions, at 1080p and 2160p | draw what upstream draws on every frame |
| Chinese | Simplified and Traditional lines, regular, semibold and bold, in a font without Chinese, in PingFang by name and in a symbol font, through Core Text | find every character in fonts that open, load every glyph, and choose PingFang Regular and Semibold where those are asked for, where `upstream` draws Medium; a script that brings PingFang along draws the system's |
| Symbol fonts | Webdings, Wingdings, Wingdings 2 and 3, and Symbol, with Latin, Cyrillic, Greek, Japanese kana and Arabic text | draw what the `symbol-font` build draws, so any difference from upstream comes from `0001` |
| Fallback | the harness's own fonts: Thai that cannot be resolved (its suggested font file cannot be opened) and Devanagari whose font also covers Thai; a static line and a boxed sign, a face added later in the same render, by a later and by an earlier event, recurring lines with and without a face added between them, and a font file that appears while a line is shown | draw what upstream draws on every frame, except while a newly appeared font file has not yet been added as a face; search for an unresolved glyph once; report one extra change per added face and none after; render a recurring line's own text |
| Memory | 400 distinct boxed lines at 2160p; resets and settings changes | keep the event render cache between 24 and 40 MiB at its peak (32 MiB budget, plus the entries the current frame holds) with its extra memory over upstream bounded and not growing; empty the cache after `ass_set_fonts` and after changing the frame size, storage size, shaper, line spacing, margin use or a style |
| Pressure | 120 frames at 2160p and 24 frames a second of four static full-frame drawings (alpha `E0`, no border or shadow), alone and with a large static line whose glyphs no font provides: an unassigned code point (U+0378), the same beside a Devanagari letter whose fallback face is added on the first frame, a CJK line whose style's family has a CJK font that cannot be opened (the harness's own fonts) and an emoji line (Core Text). The drawings alone take 33.3 MB, just under the 32 MiB budget, and the line (size 120) takes the images on screen over it, so every frame's cut drops each entry no image holds. Then lines that draw nothing visible, so no image on screen holds their entry: the unassigned code point fully transparent (`\alpha&HFF&`), off screen (`\pos(-3000,-3000)`) and clipped to nothing (`\clip(0,0,0,0)`), and the CJK line fully transparent. An off-screen or clipped line adds nothing to the cache, so three static boxed signs (Arial 90, `BorderStyle` 4) join the drawings and the visible output alone keeps the cache at about 36.6 MB, which is checked too | keep the cache over its budget on every frame; give no fallback messages, no render of the line and no change after frame 2, and search, render the line or report a change on frame 2 only when frame 1 added a fallback face. With the harness's own fonts, upstream must search on every frame. The median time per frame after frame 2 is recorded beside the drawings alone, not checked: shared runners are noisy, and with the harness's fast fonts the unassigned line rendered again on every frame cost only about 0.007 ms more than the drawings alone, so a bound of 0.01 ms would not have caught it, while the counts do |

In every scenario, every build must finish; the AddressSanitizer build must give exactly the patched build's results; a frame that looks different from the previous one must report a change; a frame that reports no change must repeat the previous frame's images; and, where no background box is drawn, every image must have a valid type. Wherever no fallback search failed and apart from the scenario with different effects and the Chinese ones that ask for Regular or Semibold, the patched build must report the same change values and images as the `event-cache` build, so `0010` changes nothing else. The `event-cache` build must show each gap `0010` closes: it keeps the missing glyph after a face is added, reuses the first line's missing glyph, and does not search again for a recurring line.

Results at `fcb6782` (run 38458337996, `macos-26`, about six minutes), the pipeline release `0.1.0` was built from: 82 scenarios through the five builds, 10,062 frames each (50,310 in all), and 10,862 scenario checks and 4 of 4 test checks, all passed. The first cache-pressure fix of `0010`, which only looked an event's own entry up first, passed its own 77 scenarios at `037ee4e` (run 38446693401: 9,462 frames each, 10,201 scenario checks and 4 test checks), but fails 12 checks of the five scenarios added since. On static output, upstream reported a change on all 239 frames after the first for the background box, both vector clips and the combined scenario, at both sizes, and on none for the other steady scenarios; the patched build reported none. The patched build searched for an unresolved glyph once where upstream searched on all 100 frames, and twice where upstream searched 21 to 40 times in the other fallback scenarios. The `event-cache` build drew something different from upstream (from the `symbol-font` build for symbol fonts) in 13 scenarios: the same text with different effects (33 frames), all five symbol font scenarios (19 frames each: CJK characters whose suggested font could not be opened, which a face added for a later character covers) and seven fallback scenarios; the patched build differed only where a font file appeared, within the allowed window. Patch `0001` changed all 20 frames of the Webdings and Wingdings scenarios and none of Symbol's. The event render cache peaked at 37.3 MB over the long run, the patched build used 11.7 to 13.2 MB more memory than upstream at each checkpoint without growing, and the cache was empty after every reset and settings change, while the `event-cache` build kept entries after the shaper, line spacing, margin use and style changes. Under cache pressure the cache held 34.3 to 34.9 MB with each of the four visible lines (33.3 MB with the drawings alone), every line reached glyphs no font provides (the emoji line included, through Core Text on the runner), and the patched build gave no fallback message, no render of the line and no change after frame 2; only the line whose fallback face was added on frame 1 searched once more on frame 2. Upstream searched on every frame (2, 2, 6 and 26 messages a frame for the unassigned, face-added, emoji and CJK lines). With the drawings and the three boxed signs (36.6 MB on their own), the cache held 36.6 to 38.2 MB with each line that draws nothing visible, and each was searched once, on frame 1 (2 messages for the unassigned code point, 26 for the CJK line), and not rendered again, where the `event-cache` build and upstream searched on every frame. The median time per frame after frame 2 was 0.009 to 0.010 ms for the patched build with the visible lines and about 0.012 ms with the invisible ones, against 0.092 to 0.130 ms for the `event-cache` build with the invisible lines and 0.080 to 2.27 ms for upstream (recorded, not checked).

The test fails on any failed check, crash or AddressSanitizer report. The summary appears on the workflow run page, and the report is uploaded as `lucid-engine-libass-test`. The host FreeType, FriBidi and HarfBuzz come from the `[source:*]` pins, so the results above are the integrated pipeline's own (see [Results](#results)); the first fix's 77 scenarios gave the same counts in the pipeline (run 38453269681 at `535bb95`) as on the libass branch.

## Silo direct engine (VDC)

`VDC` is the engine for a Silo server's direct connections: Vivid's Go wrapper ([`engine/silodirect`](../../engine/silodirect)) around the [shunpike](https://github.com/darthShadow/shunpike) module, behind the C API of [`vdc.h`](../../engine/silodirect/vdc.h).
The [Silo direct engine guide](silo-direct-engine.md) documents that API, its status and event JSON and its error codes for the app side.
This section covers how it is pinned, built, checked and tested.

> [!IMPORTANT]
> `VDC` ships as a separate package product, `SiloDirect`, which an app loads on demand with `dlopen` and never links.
> A Go library starts the Go runtime and installs signal handlers the moment it is loaded, so it must never be linked into the app or into `LucidEngine`.
> Release `0.2.0` of the package is the first that contains it, and both apps embed it from the pinned release, now `0.5.3`, without linking it.

### Source

| File | What it holds |
| --- | --- |
| [`vdc.h`](../../engine/silodirect/vdc.h), `vdc.go` | The C API and its thin cgo exports. |
| `api.go` | The API's behaviour in plain Go, the status JSON and the recovery of panics at every exported function. |
| `session.go` | A session: config checks, the shunpike engine and its coordination client, the path watch, the signaling dialer and the engine's log. |
| `coord.go` | Coordination diagnostics, put together from what the module's coordination client gives: its request callback, its warnings and the error it returns. |
| `gateway.go` | The loopback HTTP/1.1 gateway: the Host and token checks, the path rewriting, the 421 mapping and the limits that end a request on a dead path. |
| `diag.go`, `errors.go` | The event ring, the redactor and the error codes. |
| `tls_release.go`, `tls_test_ca.go`, `test_hooks.go` | System trust in a release; a test certificate authority and two test hooks (a panic, and closing the gateway underneath a session) only under the `vdctest` build tag. |
| `smoke/` | A local stand-in for a Silo server, for the end-to-end test: Vivid's own program on the module's public packages. |

Everything in the folder is Vivid's own code.
shunpike and the other modules are pinned dependencies, used unchanged, and no file of theirs is copied here; `test-silodirect` fails if the folder gains a package of its own beside `smoke`.

The module's coordination client reports only its failures: `Run` returns the error of a failed first registration or netmap, and afterwards it logs one warning for each failed background request.
`coord.go` builds the coordination counts and events from that, from the client's request callback, which runs once for every request, and from the request's context ([Silo direct engine guide](silo-direct-engine.md#coordination-counts)).
A test runs the module's real client against a service that answers 401, 429 and 503 and requires each to be classified, so a module update that changes the client's warnings, error texts or timeouts fails the test instead of losing diagnostics quietly.

### Pins and modules

- Go 1.27.4 is `[go:toolchain]`, the official macOS arm64 archive with its SHA-256.
  `lucid.py` unpacks it itself and uses no other Go.
  Go compiles its standard library and runtime from the source in that archive.
- The modules are pinned by the committed `go.mod` and `go.sum`.
  `go.mod` requires shunpike `v0.2.1` and replaces `github.com/quic-go/quic-go` with `github.com/darthShadow/quic-go v0.66.0-shunpike.1` and `tailscale.com` with `github.com/darthShadow/tailscale v1.106.1-shunpike.1`, exactly what the Silo server pins.
  Release `0.4.0` updates shunpike from the `v0.2.0` used in releases `0.2.0` and `0.3.0` to `v0.2.1`.
  `v0.2.1` keeps the protocol revision at `1` and adds hooks that VDC doesn't use: HTTP statuses from coordination and signalling, a network-change call and a way to change the QUIC policy of a running transport.
- `lucid.py fetch` downloads every module file `go.sum` lists (201 files: zips and `go.mod` files) from Go's module mirror, `proxy.golang.org`, through its single download function, and checks each against `go.sum`'s `h1:` hash.
  That hash is a SHA-256 over the SHA-256 of every file in the module, and `lucid.py` computes it itself.
- The build then runs offline: `GOPROXY` is the folder of verified files, `GOFLAGS` is `-mod=readonly -trimpath -buildvcs=false`, `GOSUMDB` is off, `GOTOOLCHAIN` is `local` and `GOENV` is off, so the go command resolves nothing, changes neither `go.mod` nor `go.sum`, and reads no setting of the machine.
  This is the same shape as libdovi's build from its verified crates.

The mirror was chosen over vendoring because it keeps third-party source out of this repository while every byte is still checked against a committed hash.
The checksum database is not consulted during a build, because nothing is resolved; `go.sum` was written by `go mod tidy` with Go's default checksum database on.

### Build

`lucid.py build-silodirect` builds all four slices in one run, each in a few seconds:

1. `go build -buildmode=c-archive -ldflags="-s -w -buildid="` with `GOOS=ios GOARCH=arm64 CGO_ENABLED=1` and the slice's C compiler flags (SDK, target and minimum OS), giving `libvdc.a`.
   Go has no tvOS port.
   The tvOS slices are the same Go code, and the Go linker copies the platform and minimum OS into its own object from the C objects the tvOS compiler made, so every member of the archive carries the slice's platform.
2. `clang -dynamiclib` with `-force_load` of the archive, an exported symbols list of `_vdc_*`, `-dead_strip`, and `-x -S` to strip local and debugging symbols while linking, so the simulator slices keep the linker's valid ad hoc signature.
   Go cannot build a shared library for iOS itself (`-buildmode=c-shared` is not supported there).
   The install name is `@rpath/VDC.framework/VDC`.
3. `VDC.framework`: the library, `Headers/vdc.h`, a module map, an `Info.plist` and `PrivacyInfo.xcprivacy`.

The minimum OS is the pipeline's 14.0.
Go's own iOS test wrapper targets 12.0, so 14.0 is within what Go supports.
Unlike the static frameworks, whose `Info.plist` keeps a placeholder, `VDC`'s gives the real minimum OS, because the framework is embedded and loaded.
Its identifier is `com.blurbery.vivid.lucid.VDC` and its version is the wrapper's.

### Privacy manifest

`PrivacyInfo.xcprivacy` declares no tracking, no tracking domains, no collected data, and the two required-reason API categories the library imports:

| Category | Imported symbols | Reason | Why |
| --- | --- | --- | --- |
| File timestamp | `stat`, `fstat`, `fstatat`, `lstat` | `C617.1` | The Go runtime and standard library read the metadata of files inside the app's own container, such as the working folder and the bundle's resources, and of no other. |
| System boot time | `mach_absolute_time` | `35F9.1` | The Go runtime's monotonic clock, for timers and elapsed time inside the process. The value never leaves the device. |

`build-silodirect` works the categories out from each slice's imports and fails unless they are exactly the declared ones, so a new toolchain or module that reaches another required-reason API (disk space, for example) cannot pass unnoticed.

### Checks

`build-silodirect` checks every slice and records the results in its provenance report:

- the library is an arm64 dynamic library for the slice's platform with minimum OS 14.0 and the expected install name, signed ad hoc on the simulator slices only;
- it links only CoreFoundation, Security, `libresolv` and `libSystem`;
- it exports exactly the twelve `vdc_*` functions `vdc.h` declares;
- every import is one recorded per slice in [`engine/config/expected-vdc-imports.txt`](../../engine/config/expected-vdc-imports.txt), or one of the calls the C compiler makes on its own (see [Imports](#imports));
- it imports nothing that could start a process (`fork`, `vfork`, `posix_spawn`, `system`, `popen` and the `exec` variants other than `execve`), inspect or control another process (`ptrace`, `task_for_pid`), look a symbol up by name (`dlopen`, `dlsym`) or make a system call by number (`syscall`), even if the recorded file named it;
- the required-reason categories are the declared ones;
- it holds no test code (no `vdc_test_*` export and none of the test certificate code's text) and no path of the build machine;
- the framework holds exactly its seven entries, its `Info.plist` and privacy manifest are as written, and `plutil` accepts both;
- a second build from an empty cache is byte-identical;
- the build left `engine/silodirect`, with `go.mod` and `go.sum`, unchanged, and links the pinned shunpike and forks.

`_execve` is among the imports.
Go's `syscall` package references it in its start-up tables, so every Go binary imports it; nothing in the engine calls it, and without `fork` or `posix_spawn` it could not start a second process anyway.
The [build facts](lucid-engine-build-facts.md#appendix-c-silo-direct-engine-vdc) record this.

### Imports

The recorded file is an allowlist of the system symbols each slice may import.
A slice that imports anything else fails the build, whatever the symbol is, so a new Go toolchain or module cannot reach a new system call, a private function or another required-reason API unnoticed.
Look at each new symbol before recording it.

The check does not require the lists to be equal, because the same source built with another Xcode can import a slightly different set:

- A slice may import fewer symbols than are recorded.
  The build reports them and passes.
- A slice may import the calls the C compiler makes on its own when it compiles the Go runtime's few C files: `memcpy`, `memmove`, `memset`, `memcmp`, `bzero`, the `memset_pattern` functions, their `_chk` forms, and the stack checks (`VDC_COMPILER_SYMBOLS` in `lucid.py`).
  Which of them appear depends on the version of clang and the SDK.
  None reaches outside the process and none is a required-reason API.
- `dyld_stub_binder`, which the linker adds to some slices, is not compared.

The required-reason categories are still worked out from what the slice really imports, not from the recorded file.

Every build writes what each slice imports to `out/silodirect/observed-vdc-imports.txt`, in the recorded file's own form, and prints it.
The workflow uploads it as `lucid-engine-silodirect-imports`, also when the build's checks failed.
To update the recorded file after a build with another Xcode, look at the symbols the build names as not recorded, then replace the file with that artefact.
The provenance summary says whether the two are the same and lists the differences per slice.

The recorded file was written from a build with Xcode 27.2.
The workflow builds with Xcode 26.6, and in run 48240217850 every slice built with that version imported exactly the symbols the file records.

### Tests

`lucid.py test-silodirect` runs on the build host:

1. `gofmt`, and `go vet` with and without the `vdctest` tag;
2. `go test -race ./...`: the wrapper's unit tests (the [guide](silo-direct-engine.md#tests) lists what they cover);
3. the end-to-end test.
   It builds the wrapper for the host through the same build function as the slices, with the `vdctest` tag, and checks that library's form.
   [`harness.c`](../../engine/tests/silodirect/harness.c) loads it with `dlopen` and calls the C API, as an app does, and [`e2e.py`](../../engine/tests/silodirect/e2e.py) drives it against `smoke`: an HTTPS coordination service, a STUN server and an API-host engine serving test media over the direct HTTP/3 listener, all on the loopback interface.

With `--fixtures <folder>` it also saves the exact JSON the engine returned in each state of the end-to-end test, with a `README.txt`, as fixtures for an app's own tests.
The folder must be empty or one an earlier export wrote: the export lists its files in `.vdc-fixtures` and replaces only those, and a text that would hold a secret is never written.

The end-to-end test starts a session and waits for the direct path, reads byte ranges, a whole 8 MiB file and a slowly streamed manifest through the gateway, and checks the rewritten request at the API host.
Before that it tries a start with a ticket the server refuses, and closes the gateway underneath a ready session.
It checks the 403 refusals, the server's own 421, a body that stalls on a live path, a network change, and a server that refuses the ticket and then accepts it again.
It recovers a Go panic at the C boundary.
Last, it kills the server process mid-stream, with no goodbye to its peers, and times how fast the stream is cut off and the next request is answered 421.
It then reads the status and events, stops, tries a start with no server, and scans everything the API returned for the ticket, the private key, the token and any URL path.

#### Time limits and the one retry

The packaging job waits on this job, so a test that fails only because the runner was busy would hold up every Lucid Engine package.
The tests keep their time limits, with room for a shared runner, and a failure of nothing but a time limit is run once more:

- The end-to-end test's limits are constants at the top of `e2e.py`.
  A stream must be cut off within 7.5 seconds of its peer dying (about 3.5 expected), a request without a path answered within 6.5 seconds (3 expected), a stalled body cut off between 7.8 and 12 seconds after it stalls (the stall limit is set to 8), and a start with no server must fail within 9 seconds of a 4 second start timeout.
  Each is below what a missing limit would give.
  A run that passes but is slower than expected on an idle machine says so in a note in the summary.
- Each check of a duration is a check of its own, marked as a timing check, apart from the check of what happened.
  When a run fails timing checks and nothing else, `test-silodirect` runs the end-to-end test once more and takes the second run's result.
  A failed check of any other kind is final.
- In the unit tests, only running past an upper time limit counts as a timing failure, and its message starts with `[timing]`.
  When every failed test printed nothing but such messages, `test-silodirect` runs those tests once more by name.
  A test that also failed anything else, a test that ended sooner than its timeout, a data race, a panic and a build failure are final.

A retry is never silent.
The summary has a `RETRIED` line with what failed the first time, the report has it under `retried` and `end_to_end_first_attempt`, the first run's logs are kept in `first-attempt/` and `unit-tests-retry.log`, and on GitHub the run carries a warning.
A test that needs its retry often has a limit that is too tight or a real fault, and should be looked at.

[`pipeline_tests.py`](../../engine/tests/silodirect/pipeline_tests.py) tests the pipeline's own code without Go or Xcode: the module hashes against a real `go.mod`, the pin rules, the privacy manifest against the recorded imports, the import allowlist and its forbidden symbols, the rules for what may be run a second time, the artefact checks of the publish tool, and the generated `Package.swift`.

## Reproducible builds

- `ZERO_AR_DATE=1` is set for every build, so `ar`, `ranlib` and `libtool` write zero timestamps; Rust and `rust-objcopy` write zero timestamps themselves. `check` requires every member of every archive to carry a zero timestamp.
- `SOURCE_DATE_EPOCH` is `1766344100` (2025-12-21 19:08:20 UTC, mpv v0.41.0's commit), which clang uses for `__DATE__` and `__TIME__`. mpv's build date is therefore fixed, and `check` requires it in `Libmpv`.
- Source trees are extracted fresh into the same runner paths, and build paths are stable on GitHub's runners, so unchanged inputs give unchanged binaries.
- `xcodebuild -create-xcframework` lists the slices in its `Info.plist` in a different order from run to run, so `package` rewrites that file with the slices sorted by identifier.
- The packaging job packages the same slices twice and fails unless the two sets of zips are identical.
- `build-silodirect` builds every VDC slice twice, the second time from an empty Go build cache and in another folder, and fails unless both libraries are byte-identical (see [Silo direct engine (VDC)](#silo-direct-engine-vdc)).

Results: runs 38367673194 and 38368890048 built every framework of all four slices byte for byte the same, and packaging the first run's slices again gave exactly the second run's `SHA256SUMS`, so unchanged libraries give identical zips across runs.

For the dependencies built from source:

- Runs 38412603172 and 38425539055 each built all eleven from source on all four slices, on different runners, and gave byte-identical `libMoltenVK.a` and dependency framework binaries on every slice.
- With the dependencies built here, run 38425539055's `Libmpv`, `Libass`, `Libdav1d`, `Libdovi` and seven FFmpeg frameworks are byte for byte the same, on all four slices, as those of run 38400124717, which built them against today's interim binaries. Swapping the eleven dependencies changed nothing in the libraries built against them. Both runs built libass unpatched, before its series was merged, which changes `Libass`. (This needs each dependency installed in its own `deps/<name>` folder, as the interim binaries were staged: libplacebo's `libav_internal.h` puts its header path into an assertion text in FFmpeg's `vf_libplacebo`.)

## Configuration

The configuration lives in [`engine/config/`](../../engine/config) as plain lists, so it can be compared line by line with the [build facts](lucid-engine-build-facts.md):

| File | Contents |
| --- | --- |
| `ffmpeg-configure.txt` | FFmpeg's `configure` arguments, in today's order, with each decided change marked |
| `mpv-meson.txt` | mpv's meson options, likewise |
| `libass-meson.txt`, `dav1d-meson.txt` | libass and dav1d meson options |
| `expected-mpv-features.txt` | the mpv feature list every slice must report |
| `expected-ffmpeg-components.txt` | every FFmpeg decoder, encoder, demuxer, muxer, parser, bitstream filter, hwaccel, protocol and filter every slice must enable, and no others |
| `expected-ffmpeg-config.txt` | external libraries FFmpeg must enable or disable |
| `app-link.txt` | the system frameworks and libraries the link checks use, as Vivid's app targets link them |
| `freetype-meson.txt`, `fribidi-meson.txt`, `harfbuzz-meson.txt`, `libplacebo-meson.txt` | the meson options of those dependencies |
| `unibreak-configure.txt` | libunibreak's `configure` options |
| `uavs3d-cmake.txt`, `uchardet-cmake.txt` | the CMake options of those dependencies (the common values are in `lucid.py`) |
| `expected-libs/<name>.txt` | what today's interim build of each dependency ships, recorded by automated comparison of its xcframework and archives: the framework name, the files under `Headers/`, the defined global symbols by visibility (default and hidden in full; weak definitions as a count and the SHA-256 of their sorted names), each slice's imports and each slice's minimum OS; and, where Xcode 26.6 differs, the recorded differences (`[imports-toolchain-added]`, `[imports-toolchain-removed]`, `[weak-default-toolchain]`, `[weak-hidden-toolchain]`). libplacebo's leaves out the symbols and imports its build no longer has without Vulkan, shaderc and Little CMS (the file's header lists them) |
| `harfbuzz-cross.txt` | an extra meson cross-file property for HarfBuzz: `has_function_sincosf = false` |
| `expected-libs/<name>.pc` | today's pkg-config file of each dependency; libplacebo's with Vulkan, shaderc and Little CMS off and only `dovi` in `Requires` |
| `expected-libdovi.txt` | libdovi's header SHA-256, exported C API and the functions libplacebo calls, as the last green run recorded them from today's prebuilt |

Compilers come from the selected Xcode (`/usr/bin/clang`). Every library gets the same flags: `-arch arm64 -isysroot <SDK> -target <triple> <version-min flag>`, plus `-DHAVE_FORK=0` on tvOS and `-lc++` when linking, with the library's own minimum OS (see [Dependencies](#dependencies)). Meson projects get them through a generated cross file, CMake and autotools projects and FFmpeg through `CFLAGS`, `CPPFLAGS`, `CXXFLAGS`, `ASMFLAGS` and `LDFLAGS`, as today. Libraries install under the prefix `/lucid-engine` and are staged with `DESTDIR`, so no build-machine path appears in the configuration strings.

### Differences from today's binaries

| Area | Today | This pipeline | Why |
| --- | --- | --- | --- |
| Slices | arm64 plus arm64e (tvOS device) and x86_64 (simulators); also Catalyst, macOS and visionOS | arm64 only, iOS and tvOS | Vivid links only arm64 on iPhone, iPad and Apple TV |
| mpv licence | `-Dgpl=true` | `-Dgpl=false` | Decided: LGPL-2.1-or-later libmpv |
| mpv options | `-Dmoltenvk=enabled -Dvo-avfoundation=enabled` | `-Dvo-avfoundation=enabled` only | `moltenvk` exists only with a third-party mpv patch, and upstream meson rejects it; `vo-avfoundation` comes from Vivid's own patch `0025` |
| mpv C plugins | `cplugins` on (mpv's default), linked with `-rdynamic` | `-Dcplugins=disabled`: no C plugin loader and no `-rdynamic` | Decided (blurbery, 5 November 2026): with Lua and JavaScript already off, mpv has no plugin or script loader (no C plugins, Lua or JavaScript), which keeps App Review guideline 2.5.2 simple. libplacebo can still `dlopen` its own optional system libraries (recorded in `engine/config/expected-libs/`), none of which ship in the app. mpv then also drops its five script options (`script`, `script-opt`, `scripts`, `script-opts` and `load-scripts`), so the app accepts a missing `load-scripts` (patch specification 1.7). Release `0.2.0` is the first built this way, and the app's pinned release `0.5.3` keeps that change; release `0.1.0` still had the loader, which the app kept unused with `config=no` and `load-scripts=no` |
| mpv features | include `cplugins`, `gpl`, `lcms2`, `libbluray`, `moltenvk`, `videotoolbox-pl`, `vo-avfoundation` and `vulkan` | without `cplugins`, `gpl`, `lcms2`, `libbluray`, `moltenvk`, `videotoolbox-pl` and `vulkan`; `libdl` stays | Follows from the rows above and below. mpv's meson reports `libdl` whenever it finds the `dl` dependency, which is part of Apple's libSystem, and has no option to turn it off; with `cplugins` off nothing in mpv's own code calls `dlopen` |
| FFmpeg licence | `--enable-gpl --enable-version3` (GPL version 3 or later) | neither (LGPL version 2.1 or later) | Decided |
| FFmpeg TLS | OpenSSL 3.3.5 | Secure Transport, with the patch above | Decided |
| FFmpeg components | as listed in the facts | without the `delogo` filter, the `whip` muxer and the `dtls`, `ffrtmpcrypt`, `rtmpe` and `rtmpte` protocols, and with the `alimiter` and `acompressor` filters added; since the slimming also without every encoder, every muxer but `spdif`, the six Vulkan hwaccels, the eleven `*_vulkan` filters and the `libplacebo` filter (519 decoders, 0 encoders, 358 demuxers, 1 muxer, 64 parsers, 48 bitstream filters, 9 hwaccels, 37 protocols, 48 filters, 53 filter registry symbols) | `delogo` is a GPL-only filter and the others need OpenSSL. The slimming is described in [What the engine no longer builds](#what-the-engine-no-longer-builds). The two additions are Volume Boost's peak limiter and Night Mode's compressor ([player engine](player-engine.md#filters-the-engine-has)). Both are LGPL-2.1-or-later (in FFmpeg n8.0.1, `libavfilter/af_alimiter.c` and `libavfilter/af_sidechaincompress.c` carry that header) and neither has a `configure` dependency or appears in configure's list of GPL-only filters. `af_sidechaincompress.o` defines `ff_af_acompressor` only under `CONFIG_ACOMPRESSOR_FILTER`, so no `sidechaincompress` symbol is expected. Release `0.2.0` was built before the additions and has neither filter; release `0.3.0` was the first with both. In run 49038915059, the one it was published from, `lucid.py check` passed on all four slices with them, and only the seven FFmpeg zips differ from `0.2.0`'s (see [Publishing the package](#publishing-the-package)). Release `0.4.0` removed the encoders, all muxers except `spdif` and the Vulkan filters. |
| FFmpeg external libraries | `--enable-vulkan`, `--enable-libshaderc`, `--enable-lcms2` and `--enable-libplacebo` | none of them, and `--disable-vulkan` | Vulkan, shaderc and Little CMS are no longer built, and FFmpeg's libplacebo support needs libplacebo's Vulkan API ([What the engine no longer builds](#what-the-engine-no-longer-builds)) |
| Vulkan, MoltenVK, shaderc and Little CMS | MoltenVK, shaderc and Little CMS linked; Vulkan enabled in FFmpeg, libplacebo and mpv | none of them built; Vulkan disabled everywhere | Vivid's only video output, `avfoundation`, uses no Vulkan |
| libbluray | linked, with `-Dlibbluray=enabled` in mpv | not built; `-Dlibbluray=disabled` | Vivid plays no Blu-ray discs, folders or images |
| FFmpeg and libdovi | `-I` and `-L ... -ldovi` for a Dolby Vision patch | the same, from the `dovi.pc` of the libdovi built here, through `CFLAGS` and `LDFLAGS` only | Vivid's Dolby Vision patch (`0011`) calls libdovi; FFmpeg's configure has no libdovi switch, so the configure line is unchanged |
| libass | three performance patches | upstream commit `057a5334`, upstream pull request #951 and Vivid's patches `0010`, `0011` and `0012` | Upstream changes and Vivid's own patches instead of third-party ones, for today's change reports, pixels and fonts (see [libass](#libass)) |
| dav1d | third-party prebuilt | built from source, same options | Part of this pipeline |
| libdovi | third-party prebuilt: a Rust nightly of December 2025 with `-Zbuild-std`, `-Cpanic=abort`, cargo-c unpinned, crates not locked | built from source: Rust 1.98.0 stable with its prebuilt standard library, cargo-c 0.10.25, locked and vendored crates, `-Cpanic=unwind` and Vivid's patch | Pinned and reproducible; a malformed RPU no longer ends the app (specification 5.13) |
| libdovi slices | arm64e (tvOS device) and x86_64 (simulators) as well | arm64 only | As for the other libraries |
| libdovi bitcode | as built | `__LLVM` sections removed | Xcode's tools cannot read the newer LLVM bitcode Rust's standard library carries |
| mpv build date | the time of the build | 2025-12-21 19:08:20 UTC (`SOURCE_DATE_EPOCH`) | Reproducible builds |
| Archive member timestamps | the time of the build (meson-built libraries) | zero (`ZERO_AR_DATE=1`) | Reproducible builds |
| VideoToolbox Metal key | unrecorded source edit | patch `0002` | Every source change must be a patch |
| pkg-config search path | dependencies, then the build machine's default path | dependencies and two files describing the SDK's own zlib and libxml2 | Keeps the build machine's libraries out of feature detection |
| FFmpeg version string | `n8.0.1` | `8.0.4` | A release archive has no Git tag; changing it would need a source edit |
| mpv version string | `v0.41.0-dirty` | `v0.41.0` | Built from the release archive |
| Minimum OS | 14.0 for these four libraries; libdovi 10.0 (devices) and 14.0 (arm64 simulators) | 14.0; libdovi's crate objects 14.0, its Rust standard library objects as today | Unchanged |
| The dependencies | eleven third-party prebuilt binaries | seven built from upstream source here, at the same versions, options, assertions, optimisation and deployment targets, apart from FreeType (2.14.3 since release `0.5.1`, and 2.15.0 with its HVF driver and `mmap` since `0.5.3`) and libplacebo's Vulkan, shaderc and Little CMS options | Part of this pipeline; checked against today's in `check` |
| Dependencies' compiler | Xcode 15.4, SDK 17.5 | Xcode 26.6 and its SDKs | The pipeline's toolchain. Only FreeType, for `libhvf`, references the compiler's run-time OS-version check (`___isPlatformVersionAtLeast`). Floating-point results (libplacebo's colour maths) can differ in the last bit between compiler versions |
| Dependencies' imports | as today's binaries | the same, except: HarfBuzz also calls `wcslen`, uavs3d `strlen`, and FreeType `libhvf`'s functions, the OS-version check and `mmap` and its file calls instead of stdio | Xcode 26.6's compiler and SDK for HarfBuzz and uavs3d, whose functions are libSystem or libc++ ones the app links anyway; FreeType's come from 2.15.0's HVF driver and `mmap`. `check` requires exactly these (`[imports-toolchain-*]`, and FreeType's own `[imports-*]`, in `engine/config/expected-libs/`) |
| Dependencies' weak definitions | Xcode 15.4's | Xcode 26.6's: the same for five libraries; HarfBuzz 967 weak hidden (today 961), libplacebo 34 weak hidden (today 32) | Which inline functions and template instances a compiler emits as weak copies, including libc++'s versioned names, differs between compilers; every other defined symbol is as today's. `check` requires the recorded Xcode 26.6 sets |
| HarfBuzz's `sincosf` check | not found (Xcode 15.4) | forced to not found (`has_function_sincosf = false` in `engine/config/harfbuzz-cross.txt`) | Xcode 26.6's clang has a `__builtin_sincosf`, which meson takes as `sincosf` being present, but the SDK declares none and HarfBuzz would not compile; this keeps today's result and code |
| libunibreak's `--host` | `arm64-ios-darwin`, `arm64-tvos-darwin` | `aarch64-ios-darwin`, `aarch64-tvos-darwin` | The release tarball's `config.sub` (2018) does not know `arm64`; `aarch64` is its canonical name for the same host, and libunibreak's `configure` uses the host only to look for tools |
| libplacebo version string | `v7.351.0 (v7.351.0-dirty)` | `v7.351.0` | Built from an archive, without today's Python 3.14 fix (not needed with Xcode's Python); it appears in mpv's version and log output |
| uavs3d version line | `1.2.1_release` and a third-party build identifier | `1.2.1_release` and uavs3d's own commit for tag 1.2 | Patch `0001`; today's identifier was a third-party build repository's commit |
| HarfBuzz optional headers | `hb-cairo.h`, `hb-gobject.h`, `hb-gobject-enums.h`, `hb-gobject-structs.h`, and `HB_HAS_CAIRO` and `HB_HAS_GOBJECT` in `hb-features.h` | none of them | Today cairo and GObject were found on the build host; `libharfbuzz` itself is unchanged and nothing uses them |
| libunibreak's `configure` | generated on the build host from the tag archive | upstream's, from the release tarball | The same sources and flags; no autotools needed |
| Source paths in assertion messages | today's build paths | this pipeline's (`../../src/<library>/...`) | Seen only if an assertion fails |
| Bundle identifiers | the third-party prefix | `com.blurbery.vivid.lucid.<Name>` | Decided (blurbery) |

Kept as today, for parity:

- Framework and module names, `[system]` module maps with the umbrella directory `"."` and `export *`, the same header exclusions, and the same `Headers/` layout, including FFmpeg's internal headers and `config.h`. The dependencies' frameworks and headers match today's interim xcframeworks file for file (apart from HarfBuzz's four optional headers above).
- Info.plist keys and values apart from the identifier prefix: version `87.88.520` and `MinimumOSVersion` `100.0`.
- The Libavutil module map also excludes `hwcontext_amf.h`, `hwcontext_drm.h`, `hwcontext_mediacodec.h` and `hwcontext_oh.h`, so the seven FFmpeg modules can be imported since release `0.5.1`.
  `lucid.py check` imports every module meant for it (`IMPORTABLE_MODULES`); Libfreetype, Libfribidi, Libharfbuzz and Libplacebo are for linking only.
  Vivid still reaches `avformat_configuration` by symbol name.

## Outputs

Each slice job uploads `lucid-engine-slice-<slice>` with:

- `frameworks/<Name>.framework`: static archive, `Headers/`, `Modules/module.modulemap` and `Info.plist`;
- `provenance.json` and `provenance.md`, including the dependency and decoder test results;
- `audio-tests.json`: the audio output test vectors' result and the hashes it was checked against;
- `vo-tests.txt`: the video output tests' output (`ios-arm64-simulator` only);
- `logs/`: the build output of each library, plus FFmpeg's `config.log`, meson's logs and the decoder tests' host libdovi and FFmpeg builds.

The libdovi C API test job uploads `lucid-engine-libdovi-test` with its report (`libdovi-test.json` and `.md`), the per-case results of both builds and their logs.

The libass host test job uploads `lucid-engine-libass-test` with its report (`libass-test.json` and `.md`), every build's per-frame results (`frames/<build>/<scenario>.txt`) and the build and harness logs.

The Silo direct engine job uploads `lucid-engine-silodirect` with `frameworks/<slice>/VDC.framework` for each slice, `provenance.json` and `provenance.md` (the toolchain, the linked Go modules, each slice's SHA-256 and every check) and `logs/`.
It also uploads `lucid-engine-silodirect-test` with its test report (`silodirect-test.json` and `.md`, including the end-to-end test's timings, final status and events) and the logs of the unit tests, the builds, the harness and the stand-in server.

The packaging job uploads `lucid-engine-xcframeworks` with:

- `<Name>.xcframework.zip` for each of the 18 frameworks, with `<Name>.xcframework/` as the zip's root. Before zipping, the job checks every slice's form: a framework with its module map naming the module and the Info.plist keys and identifier. The zips are written with fixed timestamps and ordering, so identical frameworks give identical zips, and the job checks this by packaging twice;
- `VDC.xcframework.zip`, the one dynamic framework, from the Silo direct engine job's four frameworks.
  The job first requires that job's report to have passed every check, to come from the slices' commit, and to record exactly the libraries it is given;
- `SHA256SUMS`: the SHA-256 of each zip, which is also its SwiftPM checksum;
- `provenance/`: each slice's report, and `silodirect.json` and `.md`.

## Publishing the package

The workflow publishes nothing. The Swift package [`blurbery/lucid-engine`](https://github.com/blurbery/lucid-engine) serves its builds as release assets, and [`engine/publish_package.py`](../../engine/publish_package.py) prepares each release from one green run, in a clean checkout of that repository:

```sh
python3 engine/publish_package.py --run <run id> --version <version> --package /path/to/lucid-engine \
  [--work /path/to/work] [--downloads /path/to/downloads]
```

It needs the GitHub CLI, signed in, Git with the run's commit fetched, the Xcode command-line tools (`swift`) and Python 3.9 or later. It replaces `LICENSES/` and the package's own files in the checkout, so before writing anything it refuses one with uncommitted or untracked files (ignored files such as `.build/` do not count), including those of an earlier preparation that was not committed. It reads `pins.ini` and `app-link.txt` as the run's commit has them, and it refuses to go on at the first problem:

1. **The run.** It must be a push run of the Lucid Engine build workflow on `experiment/lucid-engine-build` by default (`--branch` names another, for example `--branch main` for a push run on `main`), completed and successful, with all four slice jobs, the libdovi and libass test jobs, the Silo direct engine job and the packaging job successful.
2. **The artefact.** It downloads the run's `lucid-engine-xcframeworks` (kept for three days), which must hold exactly the 19 zips (the 18 of the media engine and `VDC`; releases `0.2.0` and `0.3.0` had 23, with Little CMS, shaderc, MoltenVK and libbluray), `SHA256SUMS`, the four slices' provenance reports and the Silo direct engine's. Each zip's SHA-256 must equal its `SHA256SUMS` line and `swift package compute-checksum`; each zip must have only `<Name>.xcframework/` at its root, pass its CRC checks and have an `Info.plist` naming the four arm64 slices; and each provenance report must come from the run's commit, with every check and decoder test passed.
   For `VDC` it also requires each slice in the zip to be the library the report records, built twice identically, a release build (no test certificate code), with the pipeline's `Info.plist` identifier, module map and privacy manifest, and nothing else in the zip.
3. **`Package.swift`.** The library product `LucidEngine`, whose wrapper target (`Sources/LucidEngine/LucidEngine.swift`, which has no code) links exactly the frameworks and libraries of `app-link.txt`, and one `binaryTarget(name:url:checksum:)` per zip at `https://github.com/blurbery/lucid-engine/releases/download/v<version>/<Name>.xcframework.zip`. The tool checks the manifest with `swift package dump-package` and refuses any other URL in it.
   A second product, `SiloDirect`, is a dynamic library of the target `SiloDirectShim` (`Sources/SiloDirectShim/SiloDirectShim.swift`, which has no code), whose one dependency is the binary target `VDC`.
   The `LucidEngine` product, its wrapper target and its binary targets, one per media engine zip, are written exactly as before `SiloDirect` existed: [`pipeline_tests.py`](../../engine/tests/silodirect/pipeline_tests.py) keeps the earlier manifest and compares, and the tool requires that `LucidEngine` neither lists nor depends on `VDC`.
4. **`README.md`, the [components page](https://github.com/blurbery/lucid-engine/blob/main/docs/components.md), `NOTICE` and `LICENSE`.** The README, the other guides in `docs/` and `Examples/` are written by hand in the package repository.
   In the README the tool replaces only the block between `<!-- BEGIN GENERATED: release -->` and `<!-- END GENERATED: release -->` (the install line and build commit), and it refuses a README without exactly one of each marker.
   It writes the components page whole: the release's source commit in `blurbery/vivid`, its run, and every library with its version, upstream commit, upstream source, licence and patch series.
   `NOTICE` lists every library with its version, upstream commit, source, licence, Vivid's patches and the code it contains from other projects, down to the twelve crates compiled into `Libdovi` and Rust's standard library, and, for `VDC`, the wrapper, every Go module linked into it and Go's standard library. The components page also says how an app uses the `SiloDirect` product without linking it. `LICENSE` puts the package's own files under LGPL-2.1-or-later (blurbery's choice), followed by that licence's text.
5. **`LICENSES/`.** Written afresh from the pinned upstream archives: 21 files from the source and part archives and Rust's standard library (35 before the slimming), and one from each of the twelve crates. Each archive is downloaded through `lucid.py`'s download function and checked against its SHA-256 and embedded commit, and each crate against libdovi's `Cargo.lock`.
   For `VDC`, `LICENSES/SiloDirect/` holds the licence files of each linked Go module, taken from its module zip (downloaded through the same function and checked against `go.sum`), Go's own `LICENSE` and `PATENTS` from the pinned toolchain, and Vivid's licence files for the wrapper.
   The tool's `GO_MODULES` table gives each module's licence and files, and the tool refuses a build whose linked modules, as its provenance report lists them from `go list -deps`, differ from the table, so a new module cannot ship before its licence has been read and listed.
6. **Release assets.** The 19 zips, `SHA256SUMS`, `provenance-<slice>.json` and `.md` and `provenance-silodirect.json` and `.md` are staged in `.build/release-v<version>/` of the package checkout (Git ignores `.build/`), with the release notes beside them. The tool refuses if any file it wrote or staged holds the machine's home folder, user name or host name, or a `/Users/` path other than a CI runner's, or if a file it wrote holds an e-mail address other than a GitHub noreply one.
7. **The commands.** It prints each asset's SHA-256 and the commands that commit the package, push it and create the release (`gh release create v<version> --target <package commit> ...`).

To try a package before any release, `--local-artefact <folder>` takes the output folder of `lucid.py package` instead of a run:

```sh
python3 engine/publish_package.py --local-artefact /path/to/release --version 0.0.0-local \
  --package /path/to/new/folder [--allow-mixed-commits]
```

It runs the same artefact checks, reads the pins, link list and patch series from the working tree, and writes the package into a new folder with every xcframework unpacked under `Artefacts/` and named by path in `Package.swift`.
A test app can then depend on that folder.
Such a package cannot be published, and the tool prints no command that would.
`--allow-mixed-commits` accepts provenance reports from different commits, to try a new `VDC` with an earlier build's libraries.
Those libraries must have today's framework set: the tool checks the zips against the frameworks the working tree builds, so media built before the slimming (release `0.3.0` and earlier, with MoltenVK, `Libshaderc_combined`, `lcms2` and `Libbluray`) is refused; to pair a new `VDC` with them, run the tool from a commit of that time.
It only relaxes that check: `lucid.py package` refuses to combine slices and a `VDC` from different commits, so that folder is put together by hand.
Start from an earlier `lucid.py package` output (its media engine zips, `SHA256SUMS` and `provenance` folder), add `VDC.xcframework.zip` and the Silo direct engine's provenance reports from the output of `lucid.py package --silodirect` run on its own, and add the new zip's line, as `shasum -a 256` prints it, to `SHA256SUMS`.

After publishing, download two assets back with `gh release download` and compare them with `SHA256SUMS`, and resolve the package once from a small consumer, which proves every URL and checksum. Pass `--disable-keychain` (and `--disable-netrc`) to `swift package` there: the release assets are public, and otherwise SwiftPM looks up GitHub credentials in the keychain and waits for its permission.

Release [`0.1.0`](https://github.com/blurbery/lucid-engine/releases/tag/v0.1.0) was published this way from run 38458337996 at `fcb6782`: package commit `53ebeac`, tag `v0.1.0`, 31 assets. `Libmpv` and `MoltenVK` downloaded back matched `SHA256SUMS` and `Package.swift`, and a consumer resolved version 0.1.0 at `53ebeac` and all 22 binary targets with their checksums.

Release [`0.2.0`](https://github.com/blurbery/lucid-engine/releases/tag/v0.2.0) was published this way on 9 December 2026 from run 48240217850 (a push to `main`, `macos-26`, Xcode 26.6) at `29b96e7`, the merge of pull request #365, with every job green: package commit `ea151e9`, tag `v0.2.0`, 42 assets.
The source tag `lucid-engine-0.2.0-source` in `blurbery/vivid` marks that commit.
The tool staged 34 of the assets: the 23 zips, `SHA256SUMS`, and the provenance reports of the four slices and of the Silo direct engine, each as `.json` and `.md`.
The other eight are corresponding-source assets: the FFmpeg, mpv, FriBidi, libplacebo, libbluray and uchardet source archives, copied byte for byte from release `0.1.0`, `source-lucid-engine-0.2.0-pipeline.tar.gz` and `SOURCE-SHA256SUMS`.
It is the first release with the `SiloDirect` product: `VDC` 1.0.0, built with Go 1.27.4, whose `VDC.xcframework.zip` has SHA-256 `5e31d87034cdfff26f91f556c1793c8f5c18801eda64c7270bc2a85530d81154`.
The media libraries are the versions of release `0.1.0`, and 21 of the 22 media zips are byte-identical to that release's.
`Libmpv` (SHA-256 `2073f2a14cbfc6f7c2a0c346f5e60d5660286319eb8c7a1391a5fab952ec781e`) differs only because mpv is now built with `-Dcplugins=disabled`: on all four slices exactly four archive members differ.
`options_options.c.o` no longer has the five option entries `script`, `script-opt`, `scripts`, `script-opts` and `load-scripts` (the `-append` forms of the list options go with them), and no other option entry or offset moved.
`player_scripting.c.o` no longer has the C plugin loader (`mp_scripting_cplugin` and its `dlopen` and `dlsym` use).
`player_command.c.o` and `player_main.c.o` hold identical machine code; only their embedded configuration and feature-list strings changed.
`VDC`, `Libmpv`, `MoltenVK` and the pipeline source archive downloaded back matched `SHA256SUMS` and `SOURCE-SHA256SUMS`, and a consumer that depends on both products resolved version 0.2.0 at `ea151e9` and all 23 binary targets with their checksums.
Before publishing, an iOS simulator build of the app against a local copy of the same package embedded `VDC.framework` unlinked, and the complete iOS simulator suite ran against it: 2,360 tests passed and 4 were skipped.
One more, in `KeyframeStillReaderTests` (a URL stub test that uses no engine code), timed out in that run and passed 10 times out of 10 when run on its own.

Release [`0.3.0`](https://github.com/blurbery/lucid-engine/releases/tag/v0.3.0) was published this way on 15 December 2026 (UTC) from attempt 2 of run 49038915059 (a push to `main`, `macos-26`, Xcode 26.6) at `54c023b`, the merge of pull request #408, with every job green ([Results](#results)): package commit `79a6bd5`, tag `v0.3.0`, 42 assets.
The source tag `lucid-engine-0.3.0-source` in `blurbery/vivid` marks that commit.
The tool staged the same 34 assets as for `0.2.0`, and the eight corresponding-source assets were made the same way: the six upstream source archives copied byte for byte from release `0.2.0` (each matches its SHA-256 in `pins.ini`), `source-lucid-engine-0.3.0-pipeline.tar.gz` (`git archive` of `engine/` and the five engine guides at the source tag, with the prefix `lucid-engine-0.3.0-pipeline/`) and `SOURCE-SHA256SUMS`.
Its one change is FFmpeg's `alimiter` and `acompressor` filters ([Differences from today's binaries](#differences-from-todays-binaries)), so only the seven FFmpeg zips differ from `0.2.0`'s; the other 16, `Libmpv` and `VDC` among them, are byte-identical.
On all four slices `Libavfilter` gains `af_alimiter.o` and `af_sidechaincompress.o`, whose only new exported symbols are `ff_af_alimiter` and `ff_af_acompressor`, and its `allfilters.o` references those two as well.
In all seven FFmpeg libraries `version.o` holds the same machine code with the longer configuration string FFmpeg embeds in each library, and `Libavcodec`, `Libavformat` and `Libavutil` carry that string in their `config.h` header too; no other archive member changed apart from the archives' symbol tables, and the other six libraries export exactly the symbols they did.
`LICENSES/` is unchanged.
In `Package.swift` the package commit changes the seven checksums, the release URL and the header comment's release and build commit.
In `README.md` and `NOTICE` it changes the release, build commit and run, and it also brings in the wording the publish tool gained after `0.2.0` was published: the Rust standard library named as the one prebuilt part, where the licence texts come from, the note on shunpike's own `NOTICE`, and `gvisor.dev/gvisor`'s licence as Apache-2.0 with MIT and BSD-3-Clause for some files.
`Libavfilter`, `Libmpv`, `MoltenVK`, `VDC` and the pipeline source archive downloaded back matched `SHA256SUMS` and `SOURCE-SHA256SUMS`, and the pipeline archive rebuilt byte for byte from the source tag.
Before publishing, iOS and tvOS simulator builds of the app against a local copy of the same package embedded `VDC.framework` unlinked (`scripts/ci/check-silo-direct.sh --app` found 28 binaries in each, the 27 of a `0.2.0` build and the test bundle, none linking it), and `LucidAudioEnhancementTests` and `AudioEngineOptionsTests` passed, 18 of 18 on the iPhone 18 Pro simulator and 18 of 18 on the Apple TV 4K simulator (iOS and tvOS 27.2), with `avfilter_get_by_name` finding both filters.
After publishing, both apps resolved release `0.3.0` from GitHub at `79a6bd5`, with all 23 binary targets and their checksums, and `scripts/ci/check-silo-direct.sh --app` passed on both again.
The complete iOS simulator suite passed on the iPhone 18 Pro simulator: 2,550 tests, 5 skipped.
With a test that turns Night Mode on and off as a live change (written to a paused load, which then plays) and exact live-change cases for an engine with both filters added afterwards, `LucidAudioEnhancementTests` and `AudioEngineOptionsTests` passed against the published release: 19 of 19 on both simulators with the Night Mode test, then 20 of 20 on both with the exact cases.
The Apple TV suite ran 991 tests on the Apple TV 4K simulator, with 3 skipped and one failure, `SiloDirectEligibilityTests.testEmbeddedFrameworkIsCarriedButNotLoaded`, which found the Silo direct engine already loaded in the test host.
It failed the same way with release `0.2.0` on the same simulator, which is signed in to a Silo server, and passed when its class ran on its own, so it does not come from the engine change.

Release [`0.4.0`](https://github.com/blurbery/lucid-engine/releases/tag/v0.4.0) was published on 20 December 2026 from run [50548313906](https://github.com/blurbery/vivid/actions/runs/50548313906), a push to `main` at `06e02d83`, the merge of round pull request #486.
The package commit is `f2844bc893279511716366720542764b4a9d2658`, tagged `v0.4.0`, with `37` release assets.
The source tag `lucid-engine-0.4.0-source` in `blurbery/vivid` marks `06e02d83`.
The tool staged 19 zips (18 media frameworks and `VDC`), `SHA256SUMS` and the five provenance reports in JSON and Markdown.
The seven corresponding-source assets include the FFmpeg, mpv, FriBidi, libplacebo and uchardet source archives copied byte for byte from release `0.3.0`.
The other two are `source-lucid-engine-0.4.0-pipeline.tar.gz` (`git archive` of `engine/` and the five engine guides at the source tag, with the prefix `lucid-engine-0.4.0-pipeline/`) and `SOURCE-SHA256SUMS`.
The [smaller build](#what-the-engine-no-longer-builds) drops Vulkan, shaderc, Little CMS, MoltenVK and libbluray, so it no longer needs libbluray's source archive.
FFmpeg has no encoders and its only muxer is `spdif`.
`VDC` now uses shunpike `v0.2.1`.

mpv patch `0017` watches the passthrough clock after engagement, retries rate 1 and requires positive evidence of a stall before falling back to PCM.
It limits retries after events, latches system pauses, adds `ao-avfoundation-compressed-hold` and scopes the passthrough block to the mpv instance, format and reload.
Patch `0018` logs the player's time-control state and reason for waiting.
Patch `0019` keeps the audio chain when an immediate `audio-spdif` write meets the conditions of [engine 6.9](../playback/lucid-engine-patch-spec.md#69-mpv-an-audio-spdif-write-that-leaves-the-decoder-as-it-is-playercommandc).
Threaded audio decoders still rebuild.
The three patches were tried on an iPhone and an Apple TV with a local package from the CI run for the round that merged in #486.
Device checks 76 to 89 have not been run as a formal checklist.

### Release 0.4.1

[Release 0.4.1](https://github.com/blurbery/lucid-engine/releases/tag/v0.4.1) was built on 20 December 2026 by [run 50564079958](https://github.com/blurbery/vivid/actions/runs/50564079958), attempt 1, from a push to `experiment/lucid-engine-0.4.1`.
The Vivid tag `lucid-engine-0.4.1-source` marks `0b3cec08f6cc7850bae4d8c631397810153a1d02`.
Its package commit is `6b5a1066e6cf88dd43a6f793235bd7da7e293e3a` (tag `v0.4.1`).
No shipped Vivid build pinned the published 0.4.0 package.

The build used Xcode 26.6 (17F113), Apple Clang 21.0.0 and the iOS and tvOS 26.5 SDKs.
VDC 1.0.0 was built with Go 1.27.4.
All 540 checks passed on each of the four slices and all 102 checks passed for VDC.
The 20th mpv patch, [0050](../playback/lucid-engine-patch-spec.md#610-mpv-speed-changes-with-queued-pcm-and-no-video-0050), is the only engine change from 0.4.0.
Only `Libmpv.xcframework.zip` changed (SwiftPM checksum `93b862d3edda38c585ea374bb28b83f6bfb804ea26c03cc828b826c813ccd2ea`).
The other 18 zips match 0.4.0 byte for byte.

The 37 assets include those 19 zips, `SHA256SUMS`, five provenance reports in JSON and Markdown, the five upstream archives listed above, `source-lucid-engine-0.4.1-pipeline.tar.gz` and `SOURCE-SHA256SUMS`.
The pipeline archive contains `engine/` and the five guides from the Vivid tag under `lucid-engine-0.4.1-pipeline/` (see [Licence and source delivery](../release/distribution.md#licence-and-source-delivery)).

With the published package on an iPhone 18 Pro simulator (iOS 27.2), 122 of 123 selected tests passed across playback holds, interruptions, engine options, audio enhancements, continuity and Silo direct eligibility.
The test for builds without VDC skipped because the app embeds it.
`testTheWindowsPlayAppliesASpeedSetWhilePaused` passed in the suite and in five separate runs.
These checks do not establish playback behaviour on physical devices.

### Release 0.5.0

[Release 0.5.0](https://github.com/blurbery/lucid-engine/releases/tag/v0.5.0) was built on 23 December 2026 by [run 51204652010](https://github.com/blurbery/vivid/actions/runs/51204652010), from a push to `experiment/lucid-engine-subtitle-brightness`.
The Vivid tag `lucid-engine-0.5.0-source` marks `35097c8f5816220979f849d7f0ef1350c3a76504`.
Its package commit is `b60b0671c77d016b941d6b2733c0a45968c01af3` (tag `v0.5.0`).

The 21st mpv patch, `0026` ([engine 4.14.5](../playback/lucid-engine-patch-spec.md#4145-rasterising)), is the only engine change from 0.4.1.
It adds `avfoundation-sub-brightness`, 100 by default, and at 100 the output is unchanged.
Only `Libmpv.xcframework.zip` changed (SwiftPM checksum `48766f35edfb35cb6918d083b450803f3e1c8db48900e1dc15c422d1c3ed7c70`).
The other 18 zips match 0.4.1 byte for byte.
The 37 assets are the same set as 0.4.1's, with `source-lucid-engine-0.5.0-pipeline.tar.gz` made the same way from the 0.5.0 source tag.
`Libmpv` and the pipeline archive downloaded back matched their published checksums.

Before publishing, both apps built against a local copy of the same package, and the selected tests passed on simulators with iOS and tvOS 27.2: 362 on an iPad Pro 13-inch (M5) and 274 on an Apple TV 4K (4th generation).
`testTheLinkedEngineTakesEveryStyleOption` checks that the linked engine accepts the brightness option.
These checks do not establish playback behaviour on physical devices.

### Release 0.5.1

[Release 0.5.1](https://github.com/blurbery/lucid-engine/releases/tag/v0.5.1) was built on 23 December 2026 by [run 51239242416](https://github.com/blurbery/vivid/actions/runs/51239242416), from a push to `experiment/lucid-engine-0.5.1`.
The Vivid tag `lucid-engine-0.5.1-source` marks `d1a708aa6a369bebd456a56cc04333aec17da7db`.
Both apps pinned package commit `cd833272d68dc9874c26e2ca6f23114b191e0d5e` (tag `v0.5.1`) until 0.5.2.

It moves FFmpeg from n8.0.1 to n8.0.4, with two later upstream HEVC memory fixes (`0003` and `0004`), and FreeType from 2.12.1 to 2.14.3.
It adds mpv `0027`, `0051` and `0052` and libass `0011`, changes `VDC` to notice a reclaimed gateway and keep coordination on HTTP/1.1, and lets apps import the seven FFmpeg modules.
Eleven zips changed: `Libass`, `Libfreetype`, `Libmpv` (SwiftPM checksum `46f127457bddc5cad13b6a7cf63bb3fed23abcdbd136818a63bf683f3875efdb`), `VDC` and the seven FFmpeg ones.
The other eight match 0.5.0 byte for byte.
The package gained a hand-written README, guides in `docs/` and an example player.
The 37 assets are the same set as 0.5.0's, with the n8.0.4 FFmpeg archive and `source-lucid-engine-0.5.1-pipeline.tar.gz` made from the 0.5.1 source tag.
The release was uploaded as a draft and every asset's digest compared with the local file before it was published.
A small package then resolved version 0.5.1 and all 19 binary targets from GitHub.

Rendering with the new FreeType matched the old one in 81 of the 82 libass scenarios; one line of Hebrew moved by up to a pixel.
Before publishing, both apps built against a local copy of the same package, and the selected tests passed on simulators with iOS and tvOS 27.2: 632 on an iPhone 18 Pro and 588 on an Apple TV 4K (4th generation), with two more skipped on each because they need a test build of `VDC`.
blurbery then used the same build on an iPhone Duo and an Apple TV 4K (3rd generation) and reported that it works.

### Release 0.5.2

[Release 0.5.2](https://github.com/blurbery/lucid-engine/releases/tag/v0.5.2) was built on 26 December 2026 by [run 51874389643](https://github.com/blurbery/vivid/actions/runs/51874389643), from a push to `experiment/lucid-engine-airplay-pcm-clock`.
The Vivid tag `lucid-engine-0.5.2-source` marks `554402301db2c1086da6646b457e85abbf95fe89`.
Both apps pinned package commit `1d67495bda98025dc345ef11c45f68b2ccc633aa` (tag `v0.5.2`) until 0.5.3.

Its one change is mpv `0053`, so only `Libmpv` differs (SwiftPM checksum `ea7ca9afe4ad898955bb1ce846155af1c9938efa2a5510315725e4a811b8cb21`).
The other 18 zips match 0.5.1 byte for byte.
The 37 assets are the same set as 0.5.1's, with `source-lucid-engine-0.5.2-pipeline.tar.gz` made from the 0.5.2 source tag.
The release was uploaded as a draft and every asset's digest compared with the local file before it was published.
A small package then resolved version 0.5.2 and all 19 binary targets from GitHub.

Before publishing, a test app with the run's `tvos-arm64` slice played AAC and DTS on an Apple TV 4K (3rd generation) with a HomePod stereo pair, timed with a microphone ([audio support](player-engine.md#audio-support)).

### Release 0.5.3

[Release 0.5.3](https://github.com/blurbery/lucid-engine/releases/tag/v0.5.3) was built on 29 December 2026 by [run 52511707670](https://github.com/blurbery/vivid/actions/runs/52511707670), from a push to `experiment/lucid-engine-chinese-subtitles`.
The Vivid tag `lucid-engine-0.5.3-source` marks `0820d24fddd4f5f861d5c688bb137095e951c9c5`.
Both apps pin package commit `0a47391a316be1d3ddfd4764cec1a24e97968ebd` (tag `v0.5.3`).

It moves FreeType from 2.14.3 to 2.15.0 with its HVF driver and sixteen patches, and adds libass `0012`, so [Chinese subtitles](#chinese-subtitles) are drawn in PingFang.
Only `Libfreetype` (SwiftPM checksum `00e0d1cf540bc758d0f945c042ccbaae1408a556d4291ec18ce54308b08916e4`) and `Libass` (`8369a15cdef1ca88be7818f6289da590d1ffaefaecd895893ff937bd3df0ee46`) differ.
The other 17 zips match 0.5.2 byte for byte.
The `LucidEngine` product also links `libhvf`, which is new in iOS and tvOS 18.4, so an app that runs on anything earlier needs `-weak-lhvf`.
The 37 assets are the same set as 0.5.2's, with `source-lucid-engine-0.5.3-pipeline.tar.gz` made from the 0.5.3 source tag.
The release was uploaded as a draft and every asset's digest compared with the local file before it was published.
A small package then resolved version 0.5.3 and all 19 binary targets from GitHub.

Before publishing, both apps were built against a local copy of the same package and played a video with embedded SubRip and ASS subtitles in Chinese, Japanese, Korean and English on the iPhone 18 Pro and Apple TV 4K (4th generation) simulators (iOS and tvOS 27.2).
No physical device had been checked.

## Provenance and checks

`lucid.py build-silodirect` writes its own report for `VDC`: the toolchain (Go, Xcode, clang), the SHA-256 of `go.mod`, `go.sum` and `vdc.h`, a digest of `engine/silodirect`, the Go modules the build links (from `go list -deps`, with each replacement), each slice's SDK, size, SHA-256 and whether its second build matched, and every check of [Checks](#checks).

`lucid.py build` records the toolchain (Xcode, SDK, clang, meson, ninja, CMake, pkg-config, make, rustc, cargo, cargo-c, `SOURCE_DATE_EPOCH` and `ZERO_AR_DATE`), libdovi's Rust target, `Cargo.lock` hash, vendored crates and Rust flags, the repository commit, the SHA-256 of `pins.ini`, every source archive and part with its hash and embedded commit, every applied patch with its hash, the pristine and patched tree digests, each dependency's configuration as its build reports it (meson's options, CMake's cache, libunibreak's make variables), its cache key, whether it was built or reused and the toolchain that built it, the FFmpeg configure arguments and the mpv meson options. `lucid.py check` then verifies the slice and adds its results:

- **Patched trees:** every library is built from source, in the build order; each source tree is unchanged by the build (for a dependency, as recorded straight after its build), and equals a fresh assembly of the pristine archives with the series applied again.
- **Inputs:** archive and part hashes and commits match `pins.ini`, and the applied patches match the series.
- **Dependencies**, each against what today's interim build ships ([`engine/config/expected-libs/`](../../engine/config/expected-libs)), on every slice:
  - The framework name, form and minimum OS; the Info.plist and module map; and the files under `Headers/`, apart from HarfBuzz's four optional headers.
  - The defined global symbols: default and hidden visibility exactly as today's, for every library. Every symbol `nm` prints must be of a known kind. Weak definitions (copies of inline functions and template instances, the compiler's choice) are compared by count and SHA-256 of their names: with today's where they match (FreeType, FriBidi, libunibreak, uavs3d and uchardet), and otherwise with the set Xcode 26.6 gives from the same sources and options, recorded in the library's `[weak-*-toolchain]` section (HarfBuzz and libplacebo; see the differences below).
  - The imports (symbols the archive needs from outside itself), exactly as today's apart from the few each library's `[imports-toolchain-*]` sections record (below), which also shows that nothing pulls in a library today's build did not (PNG, brotli, GLib, ICU, DiskArbitration, `vfork`, `execl` and so on), and whether assertions are compiled in (`___assert_rtn`).
  - The pkg-config file consumers use, field by field and variable by variable, and that it resolves with all its `Requires` through the slice's pkg-config path.
  - The configuration read back: every meson option as passed, with `buildtype=release`, `optimization=3`, `debug=false`, `b_ndebug=false`, `b_lto=false` and `default_library=static`; every CMake option as passed, with `-O3 -DNDEBUG` release flags; libunibreak's `CFLAGS` with no `-O`.
  - Per library: FreeType's `ftoption.h` (system zlib on; PNG, brotli, bzip2 and HarfBuzz off; the HVF driver on); FriBidi's version, interface version and Unicode version (14.0.0); HarfBuzz's version and no `HB_HAS_*` backend; libunibreak's version; libplacebo's `PL_HAVE_*` set (Dolby Vision, libdovi, OpenGL and the OpenGL loader, without Vulkan, shaderc or Little CMS), API version 351 and version string `v7.351.0`; uavs3d's `version.h`, the version line's strings in the binary, `COMPILE_10BIT=1` and its ten NEON assembly objects; uchardet's header.
- **FFmpeg:**
  - The configuration in `config.h` and the string `avformat_configuration()` returns (read from the `Libavformat` object that defines it) both equal the configured arguments.
  - The configuration contains `--enable-securetransport` and none of `--enable-gpl`, `--enable-version3`, `--enable-openssl` or `delogo`.
  - Every library's licence string is `LGPL version 2.1 or later`, and `CONFIG_GPL`, `CONFIG_VERSION3` and `CONFIG_OPENSSL` are 0.
  - The enabled components match `expected-ffmpeg-components.txt` exactly, and so do the filter registry symbols `Libavfilter` defines, which is the form the build facts record. (`scale2ref` appears only as a symbol: `vf_scale.o` defines it, but the configure line has never enabled it.)
- **Symbols:**
  - No framework has OpenSSL symbols, references `_SecIdentityCreate` or defines the `delogo` filter.
  - `Libavformat` defines `_avformat_configuration`.
  - `Libavcodec` references `kCVPixelBufferMetalCompatibilityKey` and neither OpenGL compatibility key.
- **Dolby Vision and decoding:**
  - FFmpeg was built with libdovi's include path and `-ldovi`, recorded in the provenance report.
  - `Libavcodec` references `dovi_parse_unspec62_nalu`, `dovi_convert_rpu_with_mode`, `dovi_write_unspec62_nalu` and both per-frame HDR metadata session properties (`kVTDecompressionPropertyKey_PropagatePerFrameHDRDisplayMetadata` and `kVTDecompressionPropertyKey_GeneratePerFrameHDRDisplayMetadata`). Pristine FFmpeg references none of them.
  - The patched `hevcdec.c` logs its repeated-RPU and skipped-NAL messages at verbose level.
  - No message added by the decoder patches (FFmpeg `0010` to `0029`, mpv `0040` to `0049`) contains a substring Vivid's adapter records as a fault.
  - `Libmpv` contains mpv patch `0040`'s hardware decoding recovery message.
- **mpv:**
  - The recorded meson options match, with `-Dgpl=false` and no `-Dgpl=true` in the binary.
  - The feature list matches `expected-mpv-features.txt`.
  - There is no C plugin loader: `HAVE_CPLUGINS` is 0, and `Libmpv` neither defines `mp_scripting_cplugin` nor contains the `mpv_open_cplugin` entry point name.
  - The binary contains the text of mpv patch `0001`.
  - The client API version is 2.5, with the four expected headers.
- **libass and dav1d:** the versions are 0.17.5 (`0x01705000`) and API 7.0.0, and both archives contain their arm64 assembly.
- **libdovi:**
  - `rpu_parser.h` is identical to today's prebuilt's (its recorded SHA-256), and the exported `dovi_*` functions are the same 21.
  - It is built with `-Cpanic=unwind` (`panic_unwind` linked, `panic_abort` not), with the pinned rustc, without embedded LLVM bitcode, and `dovi.pc` names `dovi` 3.3.2.
  - The `dovi_*` functions libplacebo and FFmpeg import are all exported, and are recorded in the provenance report; libplacebo's are the six today's libplacebo imports.
- **Reproducibility:** every archive member has a zero timestamp, and `Libmpv`'s build date is the one `SOURCE_DATE_EPOCH` gives.
- **Form:** every framework binary is arm64 only, built for the slice's platform with minimum OS 14.0 (libdovi: the crate's objects 14.0, every member for the slice's platform and no newer than 14.0; the dependencies: their own, above). Info.plist values and module maps match, and the FFmpeg header counts match today's (26, 3, 5, 6, 109, 3 and 3).
- **Linkability:**
  - Symbol closure: every undefined symbol in every archive built here is defined by another archive in the link set, by the compiler runtime, or by a public `.tbd` stub in the SDK. Only `___dso_handle` and the Objective-C selector stubs (`_objc_msgSend$<selector>`), which the linker synthesises, are exempt. Every SDK symbol must come from a framework or library in `app-link.txt`, following re-exports, or from libSystem or libobjc.
  - Test link: a small C program that calls `mpv_create`, `mpv_initialize`, `mpv_terminate_destroy`, `avformat_configuration`, `dovi_parse_unspec62_nalu` and `dovi_rpu_free` links, dead-stripped and without forced whole-archive loading, against the 18 frameworks and `app-link.txt`, at Vivid's own deployment targets (iOS 18.0, tvOS 26.0). The program must load `libhvf` weakly.
  - `Libmpv` keeps the AVFoundation output's `notification name:` log line, which Vivid's adapter reads.
- **Audio output:**
  - `Libmpv` contains all 28 frozen log formats of the audio output that the pipeline checks (25 up to release `0.3.0`, the two stall lines of mpv `0017` and the time-control line of mpv `0018`), each with its trailing newline, and the standalone `falling back to PCM` with a NUL straight before it.
    The check also runs on a copy of `Libmpv` without that NUL and must reject it.
    Not every one of the 28 is a line Vivid reads: the stall warning is not consumed today (engine 2.9).
  - The option names `manage-audio-session`, `compressed-anchor-start` and `compressed-hold` (each followed by a NUL) and `compressed-lead`, and Vivid's markers `first start recovery after` and `trace edge %s`.
    `max-lookahead` (followed by a NUL) is in both tvOS slices and absent from both iOS slices.
  - `Libmpv` references `_AVSampleBufferAudioRendererOutputConfigurationDidChangeNotification` and contains the selectors `setDelaysRateChangeUntilHasSufficientMediaData:` and `setSupportsMultichannelContent:error:`.
  - `lucid.py test-audio` builds [`engine/tests/ao_avfoundation_vectors.c`](../../engine/tests/ao_avfoundation_vectors.c) on the runner against the audio output's C files in the slice's patched mpv tree, with address and undefined-behaviour sanitisers, and runs the host vectors of the specification's section 9.3 through fakes of mpv, the session, the renderer and `AVPlayer`. It writes `audio-tests.json` with the SHA-256 of each source and of the test file, and `check` fails unless the vectors ran and all passed and those hashes match the slice's tree.
- **Video output:** `Libmpv` defines the `avfoundation` video output and registers it first in `vo.c`, ahead of `gpu-next`; `HAVE_VO_AVFOUNDATION` is 1; the option names `composite-osd`, `pip-composite-osd`, `queue-lead-ms`, `presentation` and `sub-brightness` are present and `osd-max-height` and `osd-video-res` are not; and the binary references the CoreMedia, CoreVideo, AVFoundation, Core Image, Metal and UIKit symbols and selectors the output needs, and carries the `DolbyVisionRPUData` key.
- **Video output tests** (`lucid.py test-vo`, once per run, in the `ios-arm64-simulator` job): the output's modules are compiled from the patched tree for the build host and run against the patch specification's acceptance properties and vectors (sections 4 and 9.4): estimator vectors, servo properties checked by simulation and against an independent reference model, readiness and recovery with a fake renderer, the CoreMedia timebase, frame-space geometry, uploads and colour tags, bit-exact blends and composites, the vectorised kernels against their scalar forms (with timings per 4K frame in the run summary), Picture in Picture composites that blend each image once, restore the decoder's rows only when that buffer is presented again and never leave a redrawn picture without its cue, several subtitle objects drawn together, and the subtitle brightness (its exact arithmetic, a change while paused and an unchanged picture at 100). The centre (`vo_avfoundation.m`) is built twice, the second time with the tvOS conditionals on, and driven through scripted frames against a fake layers module that logs every call in order. The layers module runs on the build host behind a small UIKit shim, against real display layers. The step fails if any case fails or none runs.

The summary of each slice also appears on the workflow run page.

### Decoder tests

`lucid.py test` runs the decoder tests on the build host, compiled from the slice's patched trees, so the code under test is the code that ships. It first builds two host libraries:

- libdovi, from the slice's own patched libdovi tree, with the same pinned Rust toolchain, cargo-c and vendored crates;
- `libavutil`, `libavcodec` and `libavformat` from the slice's patched FFmpeg tree, out of tree under `decoder-tests/ffmpeg-host`. Only the HEVC decoder and parser, the `hevc_videotoolbox` hwaccel, the raw HEVC demuxer and the file protocol are enabled, everything else (autodetection included) is off, and the build uses AddressSanitizer. Its configure line and extra libraries are recorded in the provenance report.

Every suite compiles against the patched FFmpeg source and the host build's generated headers, never a slice's build folder. The step runs three suites and adds their results to the provenance report:

| Suite | Linked against | Covers |
| --- | --- | --- |
| `vt_dovi_tests_scripted_libdovi` | a scripted stand-in for libdovi's C API | Classification, the 24-byte configuration records and atoms (profiles 5, 8.1, 8.2, 8.4, converted 7, compression 3, masking), colour extensions, the plain HEVC retry rules, the profile 7 NAL filter, RPU selection, the guard vectors, and every outcome of the conversion call sequence with its exact warnings |
| `vt_dovi_tests_libdovi` | Vivid's patched libdovi 3.3.2, built for the build host | The converted profile 7 FEL and MEL RPUs of libdovi's test assets are byte-identical to libdovi's own mode 2 output; native profile 5, 8.1 and 8.4 RPUs are forwarded unchanged; the guard vectors never reach libdovi; and every HEVC RPU of the libdovi corpus (`engine/tests/libdovi`), in the NAL unit form FFmpeg sees, goes through FFmpeg's conversion without aborting: appended exactly as libdovi converts it, or skipped with the stage and stripped warnings, every entry of the six abort classes skipped |
| `vt_glue_tests` | the host FFmpeg libraries, the host libdovi and a fake VideoToolbox, under AddressSanitizer | [`vt_glue_tests.m`](../../engine/tests/ffmpeg/vt_glue_tests.m) defines `VTDecompressionSessionCreate`, `VTDecompressionSessionDecodeFrame`, `VTDecompressionSessionWaitForAsynchronousFrames`, `VTSessionSetProperty` and `VTDecompressionSessionInvalidate`, so the linker binds `libavcodec`'s calls to them while VideoToolbox stays linked for its constants. It decodes [`main10-64x64.hevc`](../../engine/tests/ffmpeg/main10-64x64.hevc) (eight 10-bit 64×64 frames made with x265, command in the test) with RPUs from libdovi's test assets and, for profile 7, a type 63 NAL unit added to every access unit, and the record in the codec context's coded side data. For profiles 5, 7 and 8 (8.1 and 8.4), plain HEVC, a refused profile 8 or 7 session (one ordered plain HEVC retry), a refused profile 5 session (software decoding), a restart and refused session properties, at `thread_count` 1 and 4 with frame threading, it checks the codec type, Enable-hardware key, atoms and colour extensions passed to each session, the session properties (only for a final `dvh1` session), each sample's 4-byte length prefixes, slices before RPUs, no type 63 NAL unit, RPU bytes (libdovi's own conversion for profile 7), the sample size against the block length, that a guard-class RPU still submits its frame, and that every decoded frame's attachments equal what libavutil's unpatched `av_vt_pixbuf_set_attachments` makes of the same buffer. For the patch specification's 13.2 it also defines `CFDataCreate` and `CMVideoFormatDescriptionCreate`, forwarding both to the system's own, so it can fail the creation of the 24-byte Dolby Vision configuration record and see every format description. For profiles 5, 7 and 8.1, at hwaccel initialisation and at a restart forced by an image-less frame, at 1 and 4 threads, each failed start must log FFmpeg `0011`'s "Could not add the Dolby Vision configuration to the decoder specification" once and then pristine FFmpeg's specification error once, both at error level, after the start's own verbose path line; the run must log no other line than those listed for it (pristine FFmpeg's hwaccel set-up error after a failed initialisation; the image-less frame's warning, the restart line and pristine FFmpeg's per-frame errors around a failed restart; hevcdec's line for profile 7's enhancement layer) and none with a fault substring; after the failure there must be no format description, no session and no plain HEVC attempt; a failed initialisation must decode every frame in software, and after a failed restart every later frame must fail with no further start |

Each suite counts its checks, and the step fails on any failed check or when a suite ran none.

### Results

Run 38458337996 (`macos-26`, Xcode 26.6) at `fcb6782`, with the libass cache-pressure fixes, the decoder test of the patch specification's 13.2 and the publish tool, passed every job, and release `0.1.0` was published from it. Every slice reused all eleven dependencies from the cache; the slice jobs took 8 to 10 minutes. Apart from `Libass`, whose patch `0010` changed, its 22 zips are byte for byte those of run 38438440651 at `dee336d`, the first run with every library built here (slice jobs of 21 to 27 minutes then, without a dependency cache).

| Job | Result |
| --- | --- |
| Each of the four slices (`ios-arm64`, `ios-arm64-simulator`, `tvos-arm64`, `tvos-arm64-simulator`) | 683 of 683 checks; 140 audio output vectors, none failed; decoder tests: `vt_dovi_tests_scripted_libdovi` 534 checks, `vt_dovi_tests_libdovi` 199,060 and `vt_glue_tests` 5,937 (2,016 of them in the 12 runs of the 13.2 scenarios), none failed |
| Video output tests (`ios-arm64-simulator`) | 1,920 cases, all passed |
| libdovi C API test | 19,381 cases through the patched and unpatched builds; 14 of 14 checks |
| libass host tests | 82 scenarios through the five builds, 10,062 frames each; 10,862 scenario checks and 4 of 4 test checks |
| Packaging | 22 xcframework zips (the 21 frameworks and MoltenVK), identical when packaged twice |

Run 48240217850 (`macos-26`, Xcode 26.6) at `29b96e7`, the run release `0.2.0` was published from, also passed every job.
It packaged 23 zips, those 22 and `VDC.xcframework.zip`, identical when packaged twice; the Silo direct engine's results are below.

Run 49038915059 (`macos-26`, Xcode 26.6) at `54c023b`, the merge of pull request #408 that added FFmpeg's `alimiter` and `acompressor` filters, failed its first attempt only because the libass host test job could not upload its report (`Failed to CreateArtifact: Unable to make request: ENOTFOUND`) after its scenarios had passed, so packaging was skipped.
Its second attempt, a re-run of every job on 15 December 2026 (UTC), passed every job, and release `0.3.0` was published from it.
Each slice passed 685 of 685 checks and the same decoder test counts as above, and it packaged 23 zips, identical when packaged twice.

Run 51874389643 (`macos-26`, Xcode 26.6) at `55440230`, the run release `0.5.2` was published from, passed every job:

| Job | Result |
| --- | --- |
| Each of the four slices | 542 of 542 checks (fewer than above since the [smaller build](#what-the-engine-no-longer-builds)); 264 audio output vectors, none failed; decoder tests: 534, 199,060 and 8,463 checks (2,034 of them in the 13.2 scenarios), none failed |
| Video output tests (`ios-arm64-simulator`) | 1,958 cases, all passed |
| libdovi C API test | 19,381 cases; 14 of 14 checks |
| libass host tests | 82 scenarios through the five builds; 10,862 scenario checks and 5 of 5 test checks |
| Silo direct engine | `pipeline_tests.py` 40 tests; `test-silodirect` 64 of 64 checks, 51 of them end to end; `build-silodirect` 102 of 102 checks, every slice importing exactly the recorded symbols |
| Packaging | 19 xcframework zips, `VDC` among them, identical when packaged twice |

Run 52511707670 (`macos-26`, Xcode 26.6) at `0820d24f`, the run release `0.5.3` was published from, passed every job:

| Job | Result |
| --- | --- |
| Each of the four slices | 545 of 545 checks |
| libdovi C API test | 19,381 cases; 14 of 14 checks |
| libass host tests | 90 scenarios through the five builds; 11,057 scenario checks and 6 of 6 test checks; eight PingFang characters in six weights and four regions, 192 comparisons, with no bounds or width off by more than 0.1 pixels from Core Text's |
| Silo direct engine | `test-silodirect` 64 of 64 checks, 51 of them end to end; `build-silodirect` 102 of 102 checks |
| Packaging | 19 xcframework zips, `VDC` among them |

### Silo direct engine results

CI builds and tests `VDC` in the Silo direct engine job.
In run 48240217850 (`macos-26`, Xcode 26.6) at `29b96e7`, the run release `0.2.0` was published from, the job and the packaging job passed:

| Step | Result |
| --- | --- |
| `pipeline_tests.py` | 37 tests, all passed |
| `lucid.py test-silodirect` | 64 of 64 checks, 51 of them end-to-end checks |
| `lucid.py build-silodirect` | 102 of 102 checks; all four slices byte-identical when built twice; every slice imported exactly the recorded symbols; the device libraries are 12,285,200 bytes and the simulator ones 12,435,392 |
| Packaging | `VDC.xcframework.zip` (SHA-256 `5e31d87034cdfff26f91f556c1793c8f5c18801eda64c7270bc2a85530d81154`) beside the 22 others, identical when packaged twice |

In attempt 2 of run 49038915059 at `54c023b`, the run release `0.3.0` was published from, the job passed again with 102 of 102 build checks and exactly the recorded imports on every slice, and `VDC.xcframework.zip` came out byte-identical to `0.2.0`'s, with the same SHA-256.

These are the earlier local results on an Apple silicon Mac with Xcode 27.2, not the pinned 26.6, from the branch that adds `VDC` on top of `e7da888`, as of its review fixes:

| Step | Result |
| --- | --- |
| `lucid.py check-allowlist` | passed |
| `lucid.py fetch --only go:toolchain,silodirect` | the Go archive matched its SHA-256 and all 201 module files matched `go.sum` |
| `pipeline_tests.py` | 37 tests, all passed |
| `lucid.py test-silodirect` | 107 of 107 checks: `gofmt`, no copied package, `go vet` twice, one check for the 42 unit tests under the race detector, 8 checks of the host library's form, and 94 end-to-end checks; nothing was run a second time |
| `lucid.py build-silodirect` | 102 of 102 checks; all four slices byte-identical when built twice; each library about 12 MB |
| `lucid.py package --silodirect` | `VDC.xcframework.zip`, about 19 MB, identical when packaged twice |
| `publish_package.py --local-artefact` | a local package with `VDC` and release `0.1.0`'s 22 zips; `LucidEngine` and `SiloDirect` as described above |
| Test app on the iPhone and Apple TV simulators | built against that package with `SiloDirect` neither linked nor embedded; see below |

Six runs of the end-to-end test measured, on the loopback interface:

| Measured | Seconds |
| --- | --- |
| `vdc_ready`: two-sided direct evidence | 1.0 to 3.4 |
| 8 MiB through the gateway | 0.06 |
| A stalled body cut off, with the limit set to 5 s (8 s since, where one run measured 8.1) | 5.1 |
| A 421 without a path (`path_wait_ms` 3000) | 3.0 |
| The path back after an accepted ticket | 1.1 to 1.7 |
| Server killed mid-stream: the stream cut off (`path_lost`) | 3.1 to 3.5 |
| Server killed: the next request answered 421 | 3.0 |

A test app that depends on the `LucidEngine` product and, with `link: false` and `embed: false`, on `SiloDirect`, and copies `VDC.framework` in a build script, was built for both simulators and both devices.
Its binary linked neither `VDC` nor `SiloDirect` and held no `vdc_*` symbol; `VDC.framework` was in the app with its privacy manifest and a valid signature.
Run on iPhone and Apple TV 4K simulators (iOS and tvOS 27.2), it called libmpv through `LucidEngine`, found no `VDC` image in the process before `dlopen`, loaded it, found all twelve functions and no test hook, and got `"build":"release"` and `"protocol_revisions":["1"]` from `vdc_version`.
The device builds were not run on a device.

Before release `0.2.0` was published, Vivid itself was built for the iOS simulator against a local copy of the package.
`VDC.framework` was embedded and ad hoc signed, with its privacy manifest, and `scripts/ci/check-silo-direct.sh --app` found 27 binaries, none linking it.
The app bundle's file list otherwise matched a build against release `0.1.0`.

## Still to do

- A recorded result for `VDC` on a device and through other NATs.
  Signed builds with the framework are on the App Store and TestFlight, so Apple accepts its privacy manifest's reasons and the `_execve` import.
  Streaming from a real Silo server over the direct path has been checked only on the iPhone and Apple TV simulators ([Silo](silo.md#what-is-and-isnt-verified)).

- The device checks of the patch specification (9.5, with the checks that 12.7 and 13.7 add to it) for Vivid's own engine patches: the audio output (mpv `0010` to `0016`, `0051` to `0053`), the video output (mpv `0020` to `0027`) and the decoder work (FFmpeg `0010` to `0012`, mpv `0040`).
  The patches pass the host tests and ship in release `0.4.0`, apart from mpv `0026`, which ships in `0.5.0`, and mpv `0027`, `0051` and `0052`, FFmpeg `0003` and `0004` and libass `0011`, which ship in `0.5.1`, mpv `0053`, which ships in `0.5.2`, and libass `0012` and the FreeType series, which ship in `0.5.3`.
- mpv `0017` ships in `0.4.0` and passes 243 of that release's 255 host vectors, including all 140 from `0.3.0`.
  Its device checks are 76 to 88 (engine 14.2): a whole film on iPhone, interruptions, route loss, slow route changes, HDMI changes, a parked clock on a route that is not changing, AirPlay unchanged, background and Picture in Picture (telling a latched system pause, where the watch does nothing, from an unlatched park, where it asks for rate 1), the end of a title, the interruption notification on iOS and tvOS 27, a clock that jumps, whether a time-jumped notification follows the watch's own rate-1 request, and a route change followed by ordinary playback.
  The fallback after engagement needs positive evidence from a player the sink has seen play since the last event (every clock that can be read still for a stall time after the request, and a player that does not report playing), and a tail parked at the end of a stream gets one request and is never reloaded or read for mpv.
  The device checks need the app's separate playback hold for interruptions and lost personal outputs.
  The viewer's Play unpauses mpv and clears the sink's latch even without `ao-avfoundation-compressed-hold` (engine 3.4.16).
  Capture raw verbose mpv events before the adapter filters them and confirm PCM from the reopened output.
  The `pcm_fallback` fault alone can be recorded even when the last check cancels the reload.
- mpv `0018` ships in `0.4.0` and passes the other 12 host vectors, with the first 243 unchanged.
  Across 1,500 generated host scenarios the sink's player calls and log lines are the same as with `0017` alone, apart from the new line.
  Its line count comes from the build host only: six lines for a title with a pause, a seek and its end, through a host libmpv and the real `AVPlayer` on macOS (engine 3.4.15).
  Its device check is 89 (engine 14.2).
  The app reads the line for the latest-playback report only.
- mpv `0019` ships in `0.4.0`.
  On a macOS host build of libmpv, the picture's hold after an `audio-spdif` write on an AAC title fell from 3.8 s to the 0.05 to 0.2 s seen without a write.
  AC-3 and E-AC-3 titles behaved the same with and without the patch.
  Its device check is 90 (engine 14.2).
  A threaded decoder still rebuilds even on AAC.
  The four separate host vectors check the running wrapper with the queue option left alone and with it changed after opening.
  A `speed` write alone still holds the picture on a decoded track (1.3 s from 1x to 1.5x on the host) unless the adapter seeks in place first; the engine does not change that.
- An end-to-end host test of mpv patch `0040`: a host libmpv needs host builds of libplacebo and libass (with FreeType, FriBidi and HarfBuzz). The pipeline builds all of them from source for iOS and tvOS, and `test-libass` builds libass, FreeType, FriBidi and HarfBuzz for the runner, but a runner build of libplacebo and libmpv is not written yet.
- The libass series on a device: subtitle playback with signs, boxed lines and fallback fonts, checking that the video output stops re-rendering unchanged subtitles.
