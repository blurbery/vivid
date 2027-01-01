<p align="center">
  <img src="branding/vivid-mark-silver.png" width="96" height="96" alt="Vivid silver logo">
</p>
<p align="center"><strong>Vivid</strong></p>
<h1 align="center">Documentation</h1>
<p align="center">Build, design and maintain Vivid.</p>
<p align="center"><a href="../README.md">Home</a> · <a href="README.md">Documentation</a> · <a href="../CONTRIBUTING.md">Contributing</a> · <a href="https://github.com/blurbery/vivid/releases">Releases</a></p>

---

Guides for building Vivid, connecting media servers and maintaining the app on Apple devices.
The [mobile layout guide](app-design.md#iphone-and-ipad-layout) covers the current iPhone/iPad navigation, spotlight, saved lists, settings and validation limits.

<table width="100%">
  <thead>
    <tr><th align="left">Guide</th><th align="left" width="10000">What it covers</th></tr>
  </thead>
  <tbody>
    <tr><td><a href="../CONTRIBUTING.md">Build and contribute</a></td><td>Xcode setup, local signing and validation</td></tr>
    <tr><td><a href="server-connections.md">Server connections</a></td><td>Saved accounts, private iCloud sync and restore troubleshooting, deletion rules, profile PINs, plugins, how Silo and Vivid sync trackers and server integration status</td></tr>
    <tr><td><a href="plugins.md">Plugins</a></td><td>What TMDb, MDBList, Simkl, Trakt and OpenSubtitles add, how to connect them and when a Silo profile already has a connection</td></tr>
    <tr><td><a href="app-design.md">App design</a></td><td>Shared appearance, downloads, components, accessibility and diagnostics reports</td></tr>
    <tr><td><a href="localisation.md">Localisation</a></td><td>The seven languages, the device default and the Language setting, metadata languages, the String Catalogs, their sync script and the translation check, writing translatable code and adding a language</td></tr>
    <tr><td><a href="apple-tv-browsing.md">Apple TV browsing</a></td><td>Discovery spotlight, native catalogue menus, detail pages, trailers, similarity, Settings and startup</td></tr>
    <tr><td><a href="live-multiview.md">Multiview</a></td><td>Up to four playlist channels at once on Live: what each account and device allows, how pictures change places without reloading and what gives way when there's too much on</td></tr>
    <tr><td><a href="live-events.md">Live events</a></td><td>How Vivid finds the match, fight or race in a playlist channel's name, when it's on and how to teach it another way of writing one</td></tr>
    <tr><td><a href="apple-tv-focus.md">Apple TV focus</a></td><td>Focus ownership and navigation rules</td></tr>
    <tr><td><a href="playback/README.md">Playback</a></td><td>Lucid Engine on Apple TV, iPhone and iPad, compatible audio, embedded and OpenSubtitles tracks, chapters, controls, downloads, resume updates and verification</td></tr>
    <tr><td><a href="playback/architecture.md">Playback architecture</a></td><td>How the player, Lucid Engine and each server core share playback: ownership, sessions, media state and the Apple TV, iPhone and iPad pipelines</td></tr>
    <tr><td><a href="branding/README.md">Branding</a></td><td>Vivid&#x27;s silver logo, documentation headers and Apple app icons</td></tr>
    <tr><td><a href="translation-site.md">Translation site</a></td><td>translate.vividapp.co, where people read Vivid's translations and suggest fixes, with setup, limits and tests</td></tr>
    <tr><td><a href="tmdb-relay.md">TMDb relay</a></td><td>The Cloudflare Worker that answers Vivid's TMDb lookups with Vivid's own TMDb key, with setup, limits and tests</td></tr>
    <tr><td><a href="diagnostics-relay.md">Diagnostics relay</a></td><td>The Cloudflare Worker that receives reports sent from Settings → Diagnostics and emails them to the diagnostics inbox, with setup and tests</td></tr>
    <tr><td><a href="release/versioning.md">Releases</a></td><td>GitHub version rules, CI workflows and required checks, independent Apple build numbers, current distribution policy and historical build records</td></tr>
    <tr><td><a href="release/distribution.md">Device distribution</a></td><td>TestFlight distribution, signing checks and device coverage</td></tr>
    <tr><td><a href="../README.md#licence">Source licence and attribution</a></td><td>GPLv3, Apple distribution permission, Vivid attribution and third-party boundaries</td></tr>
    <tr><td><a href="../THIRD_PARTY_NOTICES.md">Third-party libraries</a></td><td>FFmpeg, subtitle/font libraries, licences and exact source</td></tr>
    <tr><td><a href="../TRADEMARK.md">Brand policy</a></td><td>Use of the Vivid name and logo</td></tr>
    <tr><td><a href="../SECURITY.md">Security policy</a></td><td>How to report a vulnerability privately, and what is in scope</td></tr>
  </tbody>
</table>

Use [App Design](app-design.md) for shared appearance and startup, [Server Connections](server-connections.md#home-refresh) for account and Home refresh behaviour, and [Apple TV Focus](apple-tv-focus.md#apple-tv-home-sections-and-background-work) for Home loading and focus boundaries.
Other guides summarise or link to these details.
Dated validation records apply to their stated revisions; current implementation descriptions do not extend that device coverage.

## Cores

Vivid is the shared player core.
Each server has a separate server core that supplies its connection, data and playback sources.
Lucid Engine provides iOS and tvOS playback; the server cores are responsibility boundaries within the app, not separate provider packages.

| Core | Documentation |
| --- | --- |
| [Vivid core](cores/vivid.md) | Shared player, controls and intro/recap/credits skipping |
| [Player engine core](cores/player-engine.md) | Lucid playback on iOS and tvOS, native dependencies, settings and verification |
| [Lucid Engine architecture](cores/lucid-engine-architecture.md) | How the player bridge and Lucid Engine fit together: layers, data flows, threading, tests, building and shipping, and safe changes |
| [Lucid Engine build](cores/lucid-engine-build.md) | Vivid's build pipeline, host tests and [package releases through 0.5.3](cores/lucid-engine-build.md#publishing-the-package), with the [build facts](cores/lucid-engine-build-facts.md) and [library build facts](cores/lucid-engine-libs-build-facts.md) the pipeline checks against |
| [Player bridge specification](playback/player-bridge-spec.md) | The behaviour Vivid's Swift bridge between the adapter and libmpv must have, and its tests and device checks |
| [Lucid Engine patch specification](playback/lucid-engine-patch-spec.md) | Vivid's engine patches (audio output, video output, decoder, Dolby Vision, libass and the other libraries), their tests and device checks |
| [Silo server core](cores/silo.md) | Current Silo connection and its boundary with the player |
| [Silo direct engine](cores/silo-direct-engine.md) | VDC, the engine for a Silo server's direct connections, which the pipeline builds and both apps embed from Lucid Engine (since release 0.2.0): how it is loaded, its C API, status and event JSON, and error codes |
| [Emby server core](cores/emby.md) | Emby implementation, provider boundaries and verification gaps |
| [Jellyfin server core](cores/jellyfin.md) | Native connection and current verification limits |

> [!NOTE]
> Silo, Emby and Jellyfin have separate native server cores on iPhone, iPad and Apple TV.
> Their guides distinguish implemented features, passed automated checks and remaining device-verification gaps.
> Use the source and resolved package revisions to check what a build implements.

> [!IMPORTANT]
> Keep documentation accurate as behaviour changes.
> Documentation edits do not require separate approval; visual design and publishing remain owner-controlled.
> See the [documentation policy](../CONTRIBUTING.md#documentation).
