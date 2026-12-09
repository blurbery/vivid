# Lucid Engine

Lucid Engine is the media engine of [Vivid](https://github.com/blurbery/vivid), an Apple media client by blurbery. This repository serves it as a Swift package: libmpv, FFmpeg and every library they use, as static xcframeworks for iOS and tvOS, all built from upstream source by Vivid's own pipeline.

## Using it

```swift
.package(url: "https://github.com/blurbery/lucid-engine", revision: "<commit of a release tag>")
```

Add the `LucidEngine` product to the app target and import the frameworks by name, for example `import Libmpv`. The product also links the system frameworks and libraries the engine needs (Vivid's [`engine/config/app-link.txt`](https://github.com/blurbery/vivid/blob/29b96e75d5f6661d74a73018fa128014284d86ea/engine/config/app-link.txt)). The package's second product, `SiloDirect`, is not part of it and is used differently: see [Silo direct engine](#silo-direct-engine-silodirect).

- Slices: `ios-arm64`, `ios-arm64-simulator`, `tvos-arm64` and `tvos-arm64-simulator`. There are no x86_64 simulator, arm64e or macOS slices, so the package supports only these four.
- Platforms: iOS 14 and tvOS 14. Each library keeps its own deployment target, as before: 14.0 for libmpv, FFmpeg, libass, dav1d and libdovi, and 13.0 to 15.0 for the others (uavs3d 15.0; MoltenVK 14.5 on tvOS). Vivid's apps target iOS 18 and tvOS 26.
- The `Libavutil` module does not import, because its module map includes FFmpeg's hardware headers for other platforms (AMF, DRM, MediaCodec and OpenHarmony). Its functions still link.

## Release 0.2.0

Built by Vivid's pipeline from [`blurbery/vivid` at `29b96e7`](https://github.com/blurbery/vivid/tree/29b96e75d5f6661d74a73018fa128014284d86ea/engine) (`29b96e75d5f6661d74a73018fa128014284d86ea`), in GitHub Actions run [48240217850](https://github.com/blurbery/vivid/actions/runs/48240217850). Every library is built from its upstream source with Vivid's patch series; no prebuilt third-party binary is used. The release assets are the 23 xcframework zips (21 static frameworks, MoltenVK's static library and the dynamic `VDC`), `SHA256SUMS` (each zip's SHA-256, which is also its SwiftPM checksum), the provenance report of each slice and the Silo direct engine's.

| Frameworks | Library | Version | Upstream source | Licence as built | Patches |
| --- | --- | --- | --- | --- | --- |
| `Libmpv` | mpv | v0.41.0 (`41f6a645`) | [mpv-player/mpv](https://github.com/mpv-player/mpv) | LGPL-2.1-or-later | [16](https://github.com/blurbery/vivid/tree/29b96e75d5f6661d74a73018fa128014284d86ea/engine/patches/mpv/series) |
| `Libavcodec`, `Libavdevice`, `Libavfilter`, `Libavformat`, `Libavutil`, `Libswresample`, `Libswscale` | FFmpeg | n8.0.1 (`894da5ca`) | [FFmpeg/FFmpeg](https://github.com/FFmpeg/FFmpeg) | LGPL-2.1-or-later | [5](https://github.com/blurbery/vivid/tree/29b96e75d5f6661d74a73018fa128014284d86ea/engine/patches/ffmpeg/series) |
| `Libass` | libass | 0.17.5 (`4a05d812`) | [libass/libass](https://github.com/libass/libass) | ISC | [3](https://github.com/blurbery/vivid/tree/29b96e75d5f6661d74a73018fa128014284d86ea/engine/patches/libass/series) |
| `Libdav1d` | dav1d | 1.5.3 (`b546257f`) | [videolan/dav1d](https://github.com/videolan/dav1d) | BSD-2-Clause | none |
| `Libdovi` | libdovi (`dolby_vision` crate) | 3.3.2 (`4fd2b223`) | [quietvoid/dovi_tool](https://github.com/quietvoid/dovi_tool) | MIT | [1](https://github.com/blurbery/vivid/tree/29b96e75d5f6661d74a73018fa128014284d86ea/engine/patches/libdovi/series) |
| `Libfreetype` | FreeType | 2.12.1 (`e8ebfe98`) | [freetype/freetype](https://github.com/freetype/freetype) | FTL | none |
| `Libfribidi` | GNU FriBidi | 1.0.12 (`6428d846`) | [fribidi/fribidi](https://github.com/fribidi/fribidi) | LGPL-2.1-or-later | none |
| `Libharfbuzz` | HarfBuzz | 8.1.1 (`1d665c2b`) | [harfbuzz/harfbuzz](https://github.com/harfbuzz/harfbuzz) | MIT | none |
| `Libunibreak` | libunibreak | 6.1 (`304585d8`) | [adah1972/libunibreak](https://github.com/adah1972/libunibreak) | Zlib | none |
| `lcms2` | Little CMS | 2.17 (`51763476`) | [mm2/Little-CMS](https://github.com/mm2/Little-CMS) | MIT | none |
| `Libshaderc_combined` | shaderc | 2025.5 (`c4b0af6c`) | [google/shaderc](https://github.com/google/shaderc) | Apache-2.0 | none |
| `MoltenVK` | MoltenVK | 1.4.1 (`db445ff2`) | [KhronosGroup/MoltenVK](https://github.com/KhronosGroup/MoltenVK) | Apache-2.0 | none |
| `Libplacebo` | libplacebo | 7.351.0 (`3188549f`) | [haasn/libplacebo](https://github.com/haasn/libplacebo) | LGPL-2.1-or-later | none |
| `Libuavs3d` | uavs3d | 1.2 (`0e20d2c2`) | [uavs3/uavs3d](https://github.com/uavs3/uavs3d) | BSD-3-Clause | [1](https://github.com/blurbery/vivid/tree/29b96e75d5f6661d74a73018fa128014284d86ea/engine/patches/uavs3d/series) |
| `Libbluray` | libbluray | 1.4.0 (`9f07fbb2`) | [videolan/libbluray](https://code.videolan.org/videolan/libbluray) | LGPL-2.1-or-later | [1](https://github.com/blurbery/vivid/tree/29b96e75d5f6661d74a73018fa128014284d86ea/engine/patches/libbluray/series) |
| `Libuchardet` | uchardet | 0.0.8 (`ae6302a0`) | [uchardet/uchardet](https://gitlab.freedesktop.org/uchardet/uchardet) | LGPL-2.1-or-later (one of three) | none |

The patch series are in [`engine/patches`](https://github.com/blurbery/vivid/tree/29b96e75d5f6661d74a73018fa128014284d86ea/engine/patches). Vivid's own patches are licensed like the library they patch: LGPL-2.1-or-later for mpv, FFmpeg and libbluray, ISC for libass, MIT for libdovi and BSD-3-Clause for uavs3d. mpv `0001` and libass `0001` and `0002` are upstream changes, unchanged, with their upstream attribution. FFmpeg uses Apple's Secure Transport for TLS; there is no OpenSSL.

## Silo direct engine (`SiloDirect`)

The `SiloDirect` product is separate from `LucidEngine`. It carries `VDC.xcframework`, a dynamic framework with the engine a [Silo](https://github.com/Silo-Server) server's direct connections use: the [shunpike](https://github.com/darthShadow/shunpike) module behind a small C API ([`vdc.h`](https://github.com/blurbery/vivid/blob/29b96e75d5f6661d74a73018fa128014284d86ea/engine/silodirect/vdc.h)), written in Go and built from [`engine/silodirect`](https://github.com/blurbery/vivid/tree/29b96e75d5f6661d74a73018fa128014284d86ea/engine/silodirect) with go1.27.4. It is VDC 1.0.0.

Do not link it. A Go library starts the Go runtime and installs signal handlers the moment it is loaded, so linking it would do that at every app launch, whether or not the feature is used. Instead:

1. Add the `SiloDirect` product to the app target without linking or embedding it (in XcodeGen, `link: false` and `embed: false`). Xcode then builds `VDC.framework` into the products folder and leaves the app's binary alone.
2. Copy `VDC.framework` into the app's `Frameworks` folder in a build script, without its `Headers` and `Modules`, and sign it with the app's identity.
3. Load it with `dlopen` when the feature is first used, resolve the `vdc_*` functions with `dlsym`, and never unload it.

The framework has the four slices above, a minimum OS of 14.0, an `Info.plist` and a privacy manifest (`PrivacyInfo.xcprivacy`) that declares the two required-reason API categories its Go runtime uses: file timestamps (`C617.1`) and system boot time (`35F9.1`). It exports only the `vdc_*` functions and links only system libraries. It asks no router for a port mapping, but it probes every endpoint the server's netmap lists, LAN addresses included, so an app embedding it should declare `NSLocalNetworkUsageDescription`: iOS and tvOS may ask for local-network access or drop the probes. This has not been checked on a device.

| Go module linked into VDC | Version | Licence |
| --- | --- | --- |
| `github.com/darthShadow/shunpike` | v0.2.0 | BSD-3-Clause |
| `github.com/quic-go/quic-go` | `github.com/darthShadow/quic-go` v0.66.0-shunpike.1 | MIT |
| `tailscale.com` | `github.com/darthShadow/tailscale` v1.106.1-shunpike.1 | BSD-3-Clause |
| `filippo.io/edwards25519` | v1.2.0 | BSD-3-Clause |
| `github.com/coder/websocket` | v1.8.15 | ISC |
| `github.com/fxamacker/cbor/v2` | v2.9.3 | MIT |
| `github.com/gaissmai/bart` | v0.29.0 | MIT |
| `github.com/go-json-experiment/json` | v0.0.0-20260820222146-c27c302e5fc3 | BSD-3-Clause |
| `github.com/golang/groupcache` | v0.0.0-20241129210726-2c02b8208cf8 | Apache-2.0 |
| `github.com/hdevalence/ed25519consensus` | v0.2.0 | BSD-3-Clause |
| `github.com/huin/goupnp` | v1.3.0 | BSD-2-Clause |
| `github.com/quic-go/qpack` | v0.6.0 | MIT |
| `github.com/tailscale/wireguard-go` | v0.0.0-20261121000637-a8c4fbf26d6c | MIT |
| `github.com/x448/float16` | v0.8.4 | MIT |
| `go4.org/mem` | v0.0.0-20240501181205-ae6ca9944745 | Apache-2.0 |
| `go4.org/netipx` | v0.0.0-20260823151212-3075585bcbeb | BSD-3-Clause |
| `golang.org/x/crypto` | v0.59.0 | BSD-3-Clause |
| `golang.org/x/exp` | v0.0.0-20260908205506-85c1c2202aba | BSD-3-Clause |
| `golang.org/x/net` | v0.62.0 | BSD-3-Clause |
| `golang.org/x/sync` | v0.25.0 | BSD-3-Clause |
| `golang.org/x/sys` | v0.50.0 | BSD-3-Clause |
| `golang.org/x/text` | v0.44.0 | BSD-3-Clause |
| `golang.org/x/time` | v0.16.0 | BSD-3-Clause |
| `gvisor.dev/gvisor` | v0.0.0-20261117040555-0303b2605d5e | Apache-2.0 |
| Go standard library and runtime | 1.27.4 | BSD-3-Clause |

The wrapper itself is Vivid's own code, under Vivid's licence (GPL-3.0-only with Vivid's Apple distribution permission); it holds no copy of any module's source and uses each as a pinned dependency. The module versions are pinned by [`go.mod`](https://github.com/blurbery/vivid/blob/29b96e75d5f6661d74a73018fa128014284d86ea/engine/silodirect/go.mod) and [`go.sum`](https://github.com/blurbery/vivid/blob/29b96e75d5f6661d74a73018fa128014284d86ea/engine/silodirect/go.sum); shunpike and the quic-go and Tailscale forks are the ones the Silo server pins.

## Rebuilding

The build runs in Vivid's [Lucid Engine build workflow](https://github.com/blurbery/vivid/blob/29b96e75d5f6661d74a73018fa128014284d86ea/.github/workflows/lucid-engine.yml) with [`engine/lucid.py`](https://github.com/blurbery/vivid/blob/29b96e75d5f6661d74a73018fa128014284d86ea/engine/lucid.py), and this package is written by [`engine/publish_package.py`](https://github.com/blurbery/vivid/blob/29b96e75d5f6661d74a73018fa128014284d86ea/engine/publish_package.py) from that run's artefacts. Every download is pinned by URL and SHA-256 in `engine/pins.ini`. The [build guide](https://github.com/blurbery/vivid/blob/29b96e75d5f6661d74a73018fa128014284d86ea/docs/cores/lucid-engine-build.md) at the same commit describes the steps, the checks and the outputs. The builds are reproducible: unchanged inputs give byte-identical zips across CI runs, so a rebuild at `29b96e7` with the same Xcode should match `SHA256SUMS`.

## Licences

Each library keeps its own licence. [`NOTICE`](NOTICE) lists every library with its version, upstream commit and licence, including the code the libraries contain from other projects and every Go module linked into `VDC`. The licence texts are in [`LICENSES`](LICENSES), taken from the upstream source at the listed commits. This repository's own files (`Package.swift`, `Sources`, this README and `NOTICE`) are licensed under LGPL-2.1-or-later; see [`LICENSE`](LICENSE).

Maintainer: blurbery.
