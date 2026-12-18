<p align="center">
  <img src="docs/branding/vivid-mark-silver.png" width="96" height="96" alt="Vivid silver logo">
</p>
<p align="center"><strong>Vivid</strong></p>
<h1 align="center">Third-Party Libraries</h1>
<p align="center">Playback, artwork and media dependencies.</p>
<p align="center"><a href="README.md">Home</a> · <a href="docs/README.md">Documentation</a> · <a href="CONTRIBUTING.md">Contributing</a> · <a href="https://github.com/blurbery/vivid/releases">Releases</a></p>

---

Vivid uses GPL-3.0-only with the [Apple distribution permission](LICENSE-APPLE-EXCEPTION). The [Vivid attribution terms](ATTRIBUTION.md) apply only to the covered material identified there. Portions derived from Silo Apple remain under AGPL-3.0-or-later with the Silo Apple App Store exception (see the Silo Apple row below). Third-party libraries retain their own licences.

| Component | Version / revision | Licence |
| --- | --- | --- |
| Lucid media engine package (`blurbery/lucid-engine`, products `LucidEngine` and `SiloDirect`, release `0.3.0`) | `79a6bd597d0f7b25b1ce0c910070430bed59ff20` | mpv and FFmpeg LGPL-2.1-or-later as built; every library's licence in the package's [NOTICE](https://github.com/blurbery/lucid-engine/blob/79a6bd597d0f7b25b1ce0c910070430bed59ff20/NOTICE); the Silo direct engine's Go components below |
| Silo Apple (portions of the app's source, `Silo-Server/silo-apple`), copyright 2026 Silo Media L.L.C. and contributors | `463c140b6a94b910752ddedf7353b28ad98db07a` | AGPL-3.0-or-later with the Silo Apple App Store exception ([text](iosApp/Resources/OpenSourceLicenses/Silo-Apple-AGPL-3.0-or-later.txt)) |
| CollectionHStack (tvOS Home rows) | `15baaaa759a0e252addae08431c79a49a25e4afc` | MIT |
| DifferenceKit (CollectionHStack dependency) | 1.3.0, `073b9671ce2b9b5b96398611427a1f929927e428` | Apache-2.0 |
| ThumbHash decoder (adapted) | `a652ce6ed691242f459f468f0a8756cda3b90a82` | MIT |
| tvOS media catalog sample code (adapted, Apple) | 2024 sample | Apple sample code licence (MIT-style) |
| Jellyfin logo and icon (artwork, the `JellyfinLogo` and `MDBListJellyfin` assets) | jellyfin-ux `69a2b7b1237732a134dd501ff55b9404cf2d1601` | CC BY-SA 4.0 |
| Seerr icon (artwork, the `SeerrSettingsIcon` asset, simplified to one white shape) | seerr `c0759ce0ec135cde5e68e3726dc193d7c2992c4c` | MIT |

This file is the full inventory of third-party components in both apps. The [bundled acknowledgements](iosApp/Resources/OpenSourceLicenses/README.txt) and the upstream licence text of every component, each with a header giving its version and source, are shown in Settings → About → Open Source Licences and at [vividapp.co/licences](https://vividapp.co/licences); keep both matched to this list. [`licences.json`](iosApp/Resources/OpenSourceLicenses/licences.json) is the list both use. A licence body that Vivid or several components use word for word (Apache 2.0, GPL 3.0 and LGPL 2.1) is stored once, and each component that uses it keeps its own notice with a marker line where the text was; `scripts/tests/licence-texts-tests.py` proves every original file still rebuilds byte for byte, and PR checks run it on every pull request.

## Timestamp services

Vivid acknowledges [IntroDB](https://introdb.app) and [TheIntroDB](https://theintrodb.org) for community episode timestamps. TheIntroDB's markers take priority, IntroDB fills any intro, recap or credits marker it lacks, and the server's own markers for the selected file fill the rest. With Intro & Credit Skipper off, only the server's markers are used. Both are public, unauthenticated HTTP lookups. These are external services, not bundled SDKs or databases. Both appear in the separate About → Acknowledgements section on iOS and tvOS; Open Source Licences retains the existing library texts.

TMDB is also credited for metadata and artwork in Acknowledgements. Its logo and attribution appear in Acknowledgements on both platforms, without a duplicate block on About. This product uses the TMDB API but is not endorsed or certified by TMDB.

The separate Acknowledgements page contains service credits, with library licence texts confined to Open Source Licences. Bundled acknowledgement artwork comes from the projects’ official sources:

- IntroDB: `https://introdb.app/favicon.svg`
- TheIntroDB: `https://theintrodb.org/logo-small.svg`
- TMDB: the existing `TMDbAttributionLogo` asset, and the Primary Short logo from `https://www.themoviedb.org/about/logos-attribution` as the `TMDbRatingMark` asset shown beside TMDB ratings on detail pages.

The logos identify their respective projects and are not presented as Vivid-owned artwork.

## Air times

The Calendar uses [TVmaze](https://www.tvmaze.com)'s public API for episode air times, through Vivid's relay. TVmaze's data is licensed under [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/), which asks for credit with a link back. TVmaze is credited in Acknowledgements on both platforms, with a symbol rather than its logo, and under the Calendar's Upcoming list. Vivid shows the air times and doesn't redistribute TVmaze's data. It is an external service, not a bundled SDK or database.

## Profile pictures

When a Silo profile uses one of Silo's DiceBear preset pictures, Vivid loads it as a PNG from the [DiceBear](https://www.dicebear.com) HTTP API (`api.dicebear.com`), the same service Silo links to.
Silo offers five DiceBear styles.
Fun Emoji is a remix of Davis Uche's [Fun Emoji Set](https://www.figma.com/community/file/968125295144990435), licensed under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/), which asks for credit.
Bottts Neutral is based on Pablo Stanley's [Bottts](https://bottts.com/), free for personal and commercial use.
Initials, Identicon and Pixel Art Neutral are by DiceBear under [CC0 1.0](https://creativecommons.org/publicdomain/zero/1.0/).
DiceBear is credited in Acknowledgements on both platforms.
It is an external service, not a bundled SDK, and Vivid doesn't redistribute the pictures.

## Server and service names

Silo, Emby, Jellyfin, Seerr, MDBList, Simkl, Trakt, OpenSubtitles, TMDB, TVmaze and DiceBear are trademarks of their respective owners. Vivid shows the Silo, Emby and Jellyfin names and logos to identify the servers it connects to (including on the MDBList plugin page, which shows that MDBList works with Emby and Jellyfin), the Seerr name and icon in Settings to identify the media request service it connects to, and the MDBList, Simkl, Trakt, OpenSubtitles, TMDB, TVmaze and DiceBear names (and the TMDB logo, as its attribution requires) to identify the services it connects to. Studios & Networks shows studio and network logos supplied by TMDb at runtime; none are bundled with the app. All of these names and logos belong to their owners. Vivid is an independent app and isn't made, endorsed or supported by Silo Media L.L.C., Emby or the Jellyfin project, or by the owners of the other services named here. The Silo wordmark appears only on the server picker to identify the Silo choice, a referential “works with Silo” use that [Silo’s trademark policy](https://github.com/Silo-Server/siloserver.org/blob/main/TRADEMARK.md#uses-that-are-always-fine--no-permission-needed) allows without permission; its brand-asset notice is in `iosApp/iosApp/Assets.xcassets/NOTICE`. The Emby logo, a trademark of Emby LLC, appears as `EmbyLogo` on the server picker and `MDBListEmby` on the MDBList plugin page, only to identify the Emby server Vivid connects to. That is a referential (nominative) use: the logo isn't licensed under Vivid's GPL-3.0-only licence, isn't used as Vivid's branding, and its notice is in the same `NOTICE` file. Settings > About > Acknowledgements on iPhone, iPad and Apple TV carries the same non-endorsement line for Silo, Emby and Jellyfin.
Trakt's own notice, "Vivid uses Trakt but is not endorsed or certified by Trakt", appears in English on Trakt's card in Settings > About > Acknowledgements on iPhone, iPad and Apple TV in builds with Vivid's Trakt registration, and at the top of the [Trakt section of the plugins guide](docs/plugins.md#trakt), which Vivid's Trakt Production access request links to.

The Jellyfin logo and icon are artwork by the [Jellyfin project](https://jellyfin.org), from its [jellyfin-ux repository](https://github.com/jellyfin/jellyfin-ux/tree/69a2b7b1237732a134dd501ff55b9404cf2d1601/logos), licensed under [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/). `JellyfinLogo`, shown on the server picker, is the project's horizontal colour logo for dark backgrounds (`jellyfin-horizontal--color-on-dark.svg`), unmodified. `MDBListJellyfin`, shown on the MDBList plugin page, is the project's colour icon resized to a 256 by 256 pixel PNG, with the design unchanged; Vivid's resized copy is offered under the same licence. This attribution and the full licence text are also in Settings > About > Open Source Licences.

## Lucid Engine dependencies (iOS and tvOS)

`iosApp/project-ios.yml` and `iosApp/project.yml` pin [`blurbery/lucid-engine`](https://github.com/blurbery/lucid-engine) at
`79a6bd597d0f7b25b1ce0c910070430bed59ff20` (release [`0.3.0`](https://github.com/blurbery/lucid-engine/releases/tag/v0.3.0), tag `v0.3.0`) and link its
`LucidEngine` product. Its [`NOTICE`](https://github.com/blurbery/lucid-engine/blob/79a6bd597d0f7b25b1ce0c910070430bed59ff20/NOTICE)
and `LICENSES` folder list every library it contains, with version, upstream
commit and licence text, its README describes the release, and its
`Package.swift` records the URL and SHA-256 checksum of every binary. The
package supplies static libraries, which are linked into the app executable.

Vivid's own engine pipeline built every library in this release from its
pinned upstream source, applying Vivid's patch series where a library has
one. The one part not compiled from source is the Rust 1.98.0 standard
library linked into libdovi, which comes from the Rust project's prebuilt
`rust-std` archive for each target, pinned by URL and SHA-256 in
`engine/pins.ini`. The corresponding source is this repository's
[`engine/`](engine) at
[`54c023bebff4c84a279d4afdc7af0bcd87099734`](https://github.com/blurbery/vivid/tree/54c023bebff4c84a279d4afdc7af0bcd87099734/engine),
the commit the release was built from: the pipeline (`engine/lucid.py`), the
upstream sources pinned by URL, commit and SHA-256 (`engine/pins.ini`), the
build configuration and every patch (`engine/patches`). The
[Lucid Engine build guide](docs/cores/lucid-engine-build.md) explains how to
run it. mpv is built with `-Dgpl=false` and `-Dcplugins=disabled` (no C plugin
loader) and FFmpeg without `--enable-gpl` or
`--enable-version3`, so both are LGPL-2.1-or-later as built. FFmpeg uses
Apple's Secure Transport for HTTPS, so there is no OpenSSL.

Each patch is licensed like the library it patches:

| Library | Patches | Licence of the patches |
| --- | --- | --- |
| mpv | Vivid's `0002`, `0010` to `0016`, `0020` to `0025` and `0040`; `0001` is an unchanged upstream mpv commit | LGPL-2.1-or-later |
| FFmpeg | Vivid's `0001`, `0002` and `0010` to `0012` | LGPL-2.1-or-later |
| libass | `0001`, upstream libass commit `057a5334`, and `0002`, upstream libass pull request #951, both unchanged; Vivid's `0010` | ISC |
| libdovi | Vivid's `0001` | MIT |
| libbluray | Vivid's `0001` | LGPL-2.1-or-later |
| uavs3d | Vivid's `0001` | BSD-3-Clause |

| Library | Version | Licence |
| --- | --- | --- |
| mpv (libmpv) | 0.41.0 | LGPL-2.1-or-later as built (`-Dgpl=false`) |
| FFmpeg (libavcodec, libavdevice, libavfilter, libavformat, libavutil, libswresample, libswscale) | 8.0.1 | LGPL-2.1-or-later as built |
| libass | 0.17.5 | ISC |
| dav1d | 1.5.3 | BSD-2-Clause |
| libdovi (`dolby_vision` crate, its 12 Rust crate dependencies and the Rust 1.98.0 standard library, with the 10 crates.io crates built into the standard library) | 3.3.2 | MIT; crates MIT, Apache-2.0 or zlib (MIT used); Rust standard library MIT or Apache-2.0; its crates MIT, Apache-2.0, zlib, 0BSD or Unlicense (MIT used) |
| FreeType | 2.12.1 | FreeType Licence |
| FriBidi | 1.0.12 | LGPL-2.1-or-later |
| HarfBuzz | 8.1.1 | MIT |
| libunibreak | 6.1 | zlib |
| libplacebo, including fast_float, the glad OpenGL loader and Vulkan-Headers | 7.351.0 | LGPL-2.1-or-later; fast_float MIT; glad CC0-1.0 and Apache-2.0; Vulkan-Headers MIT |
| Little CMS | 2.17 | MIT |
| MoltenVK, including SPIRV-Cross, SPIRV-Tools, SPIRV-Headers, Vulkan-Headers and cereal | 1.4.1 | Apache-2.0; SPIRV-Headers and Vulkan-Headers MIT; cereal BSD-3-Clause |
| shaderc, including glslang and SPIRV-Tools | 2025.5 | Apache-2.0; glslang BSD-3-Clause, BSD-2-Clause, MIT and Apache-2.0 |
| uavs3d | 1.2 | BSD-3-Clause |
| libbluray, including libudfread 1.2.0 | 1.4.0 | LGPL-2.1-or-later |
| uchardet | 0.0.8 | MPL-1.1, GPL-2.0-or-later or LGPL-2.1-or-later (used under LGPL-2.1-or-later) |

uchardet lets recipients choose any one of its three licences, and Vivid uses it under LGPL-2.1-or-later. Its in-app notice is named after that licence and reproduces upstream's `COPYING` unchanged, which holds all three texts: MPL 1.1, GPL 2.0 and LGPL 2.1.

System libraries from Apple's SDKs are not redistributed.

Settings → About → Open Source Licences lists every library above, and each
library opens on its own page with its notice and full licence text. FFmpeg
and FreeType also ask for these credits: this software is based in part on
the work of the Independent JPEG Group, and portions of this software are
copyright © 2022 The FreeType Project (www.freetype.org). All rights reserved.

Vivid's player bridge (`VividPlayerCoreBase`, `VividPlayerCore` and the components beside them in `iosApp/iosApp/Playback/MPV/`) and the `VividMPVPlayer` adapter are Vivid's own code. Vivid’s additional Apple distribution permission does not extend to third-party code.

The retired package’s FFmpegBuild, standalone subtitle and Dolby Vision frameworks are no longer part of the source tree or either app target. Keep the notices matched to the pinned package rather than to the retired package’s inventory.

Source changes and successful device builds do not establish Apple distribution approval.

## Silo direct engine (iOS and tvOS)

Both apps embed `VDC` 1.0.0, the engine for a Silo server's direct connections: a separate dynamic framework, the `SiloDirect` product of the same Lucid Engine release `0.3.0`.
It is not part of the `LucidEngine` product and is never linked: each app copies `VDC.framework` into its `Frameworks` folder and loads it only when a Silo server offers direct connections.
Unlike FFmpeg, it carries its own TLS (Go's `crypto/tls`) for Silo's coordination service and inside QUIC, rather than Apple's; it uses no OpenSSL either.
Its components are listed below, in [`licences.json`](iosApp/Resources/OpenSourceLicenses/licences.json) and on the licences page, from the package's `NOTICE` and `LICENSES/SiloDirect` folder for this release; the in-app notice holds every module's licence files.

`VDC` is Vivid's own Go wrapper ([`engine/silodirect`](engine/silodirect), under Vivid's licence) around these components, at the versions its `go.mod` and `go.sum` pin.
The wrapper holds no copy of their source: each is a pinned module dependency, linked into the framework unchanged.
The [Silo direct engine guide](docs/cores/silo-direct-engine.md) and the [build guide](docs/cores/lucid-engine-build.md#silo-direct-engine-vdc) describe it.

| Component | Version | Licence |
| --- | --- | --- |
| shunpike (`github.com/darthShadow/shunpike`) | v0.2.0 | BSD-3-Clause |
| quic-go, the fork `github.com/darthShadow/quic-go` | v0.66.0-shunpike.1 | MIT |
| Tailscale, the fork `github.com/darthShadow/tailscale` | v1.106.1-shunpike.1 | BSD-3-Clause |
| Go standard library and runtime | 1.27.4 | BSD-3-Clause |
| `golang.org/x/crypto`, `x/exp`, `x/net`, `x/sync`, `x/sys`, `x/text`, `x/time` | v0.59.0, 2026-09-08 snapshot, v0.62.0, v0.25.0, v0.50.0, v0.44.0, v0.16.0 | BSD-3-Clause |
| `filippo.io/edwards25519`, `github.com/hdevalence/ed25519consensus`, `github.com/go-json-experiment/json`, `go4.org/netipx` | v1.2.0, v0.2.0, 2026-08-20 snapshot, 2026-08-23 snapshot | BSD-3-Clause |
| `github.com/huin/goupnp` | v1.3.0 | BSD-2-Clause |
| `github.com/coder/websocket` | v1.8.15 | ISC |
| `github.com/quic-go/qpack`, `github.com/tailscale/wireguard-go`, `github.com/fxamacker/cbor/v2`, `github.com/x448/float16`, `github.com/gaissmai/bart` | v0.6.0, 2026-11-21 snapshot, v2.9.3, v0.8.4, v0.29.0 | MIT |
| `github.com/golang/groupcache`, `go4.org/mem` | 2024-11-29 snapshot, 2024-05-01 snapshot | Apache-2.0 |
| `gvisor.dev/gvisor` | 2026-11-17 snapshot | Apache-2.0, with MIT and BSD-3-Clause for some files |

The two forks are exactly the ones the Silo server pins, and so was shunpike `v0.2.0` when release `0.3.0` was built.
The source in `engine/silodirect` now pins shunpike `v0.2.1`, the Silo server's current version; it ships from the next Lucid Engine release, and this table and the in-app notice move to it when the app's pin does.
The list is the set of modules the build links, which the pipeline reads from `go list -deps` and records in its provenance report; the publish tool refuses a build whose linked modules differ from the ones whose licences it lists.
shunpike's own `NOTICE`, which the in-app notice reproduces unchanged, also lists nine modules of shunpike's Linux build (godbus, rtnetlink, netlink, socket, go-ps, intmap, hyperloglog, go-metro and hashtriemap) that are not compiled into `VDC`.
