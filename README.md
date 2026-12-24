<p align="center">
  <img src="docs/branding/vivid-mark-silver.png" width="180" height="180" alt="Vivid silver logo">
</p>

<h1 align="center">Vivid™</h1>
<p align="center"><strong>Your media. Vivid.</strong></p>
<p align="center">An open-source media app for iPhone, iPad and Apple TV.</p>
<p align="center">
  <img src="https://img.shields.io/badge/Apple-iOS%20%C2%B7%20tvOS-3B82F6?style=flat-square&amp;logo=apple&amp;logoColor=white" alt="Apple: iOS and tvOS">
  <img src="https://img.shields.io/badge/Swift-SwiftUI-F05138?style=flat-square&amp;logo=swift&amp;logoColor=white" alt="Built with Swift and SwiftUI">
  <a href="https://github.com/blurbery/vivid/releases/latest"><img src="https://img.shields.io/github/v/release/blurbery/vivid?style=flat-square&amp;label=release&amp;color=3B82F6&amp;display_name=release" alt="Latest GitHub release"></a>
  <a href="https://apps.apple.com/app/id6809770754"><img src="https://img.shields.io/badge/App%20Store-free-3B82F6?style=flat-square&amp;logo=appstore&amp;logoColor=white" alt="Free on the App Store"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/licence-GPLv3-3B82F6?style=flat-square" alt="Licence: GPLv3 with Apple distribution permission"></a>
  <a href="https://discord.gg/3jcxk3vJ4X"><img src="https://img.shields.io/badge/discord-join-8B5CF6?style=flat-square&amp;logo=discord&amp;logoColor=white" alt="Join the Vivid Discord"></a>
  <a href="https://github.com/sponsors/blurbery"><img src="https://img.shields.io/badge/sponsor-%E2%9D%A4-EA4AAA?style=flat-square&amp;logo=githubsponsors&amp;logoColor=white" alt="Sponsor blurbery on GitHub"></a>
</p>
<p align="center">
  <a href="https://apps.apple.com/app/id6809770754">App Store</a> ·
  <a href="CONTRIBUTING.md#local-setup">Build</a> ·
  <a href="docs/README.md">Documentation</a> ·
  <a href="https://github.com/blurbery/vivid/releases">Releases</a> ·
  <a href="docs/branding/README.md">Branding</a> ·
  <a href="https://discord.gg/3jcxk3vJ4X">Discord</a> ·
  <a href="https://github.com/sponsors/blurbery">Sponsor</a> ·
  <a href="#support">Support Vivid</a> ·
  <a href="CONTRIBUTING.md">Contributing</a>
</p>

---

I’m building Vivid as an open-source media app for iPhone, iPad and Apple TV.
Connect your own media server and browse and watch your library across your Apple devices.

> [!NOTE]
> Vivid is free on the [App Store](https://apps.apple.com/app/id6809770754) for iPhone, iPad and Apple TV.
> It's still in active development and the source is public.
> TestFlight beta builds are now only available to [GitHub Sponsors](https://github.com/sponsors/blurbery).

## Server support

Vivid connects to your existing media server for your library, artwork and playback.

<table width="100%">
  <thead>
    <tr><th align="left">Server</th><th align="left" width="10000">About</th><th align="left">Status</th></tr>
  </thead>
  <tbody>
    <tr><td><strong>Silo</strong></td><td>A self-hosted server for films, series and other media.</td><td><a href="docs/cores/silo.md">Available</a></td></tr>
    <tr><td><strong>Emby</strong></td><td>A personal media server for organising and streaming your collection.</td><td><a href="docs/cores/emby.md">Available</a></td></tr>
    <tr><td><strong>Jellyfin</strong></td><td>A free, open-source media server for your own library.</td><td><a href="docs/cores/jellyfin.md">Available</a></td></tr>
  </tbody>
</table>

Vivid's encrypted private iCloud vault can sync saved server accounts, login sessions, optional Vivid PINs, profile order, shared preferences and saved Home rows across iPhone, iPad and Apple TV.
It also syncs Emby and Jellyfin watchlists and the Seerr, MDBList and OpenSubtitles credentials Vivid manages for each account and profile.
Deleting a saved account records that deletion so an older device cannot add it back.
Downloads, artwork caches, playback and subtitle preferences stay on the device; watched and resume state remains owned by the connected media server.
[Silo can sync MDBList, Simkl and Trakt](docs/plugins.md#when-your-silo-server-syncs-them) across all the apps and devices that use the same viewing profile.
When Vivid handles the connection itself, Simkl and Trakt sign-ins stay on each device.

## Apple TV

I’ve built the TV experience around a configurable Home spotlight, local Home metadata caching, a Library tab for your libraries and saved lists, and saved server accounts with optional profile PINs.
Search uses seven posters across the available width, and a short press of the Siri button anywhere in the app searches by voice.
TV cards share consistent title and year captions.
Detail pages include TMDb trailers and ratings, server-only More Like This, compact playback selections and a Start Over menu when you long-press Resume.
The [Apple TV guide](docs/apple-tv-browsing.md) covers the current behaviour and validation status.

## iPhone and iPad

The mobile app uses a configurable glass tab bar, a looping Home spotlight and local Home metadata caching.
The Library tab holds a row of your libraries, which you can rearrange, above Watchlist, Favourites, Collections and, on Emby and Jellyfin, Playlists, and Calendar shows upcoming episodes of your shows and what's coming soon.
Search and Settings are full-screen pages with slide-up/down transitions, portrait on iPhone and rotatable on iPad and the iPhone Duo's inner screen.
Movie, series and actor details open full-screen on iPhone and iPad, staying above Search during playback. iPhone details use interactive zoom transitions, with X to close and Back from actor pages.
Movie and series pages show aligned video/file and audio information.
The player offers five quality choices with a one-time lower-bitrate reload for the capped modes.
On iPhone Duo, Vivid uses both screens, the side status bar and the half-folded position; see [iPhone Duo](docs/app-design.md#iphone-duo).
The [app design guide](docs/app-design.md#iphone-and-ipad-layout) covers the layout and device-testing limits.

## Playback

Playback on Apple TV, iPhone and iPad is powered by **Lucid Engine**.
Vivid keeps its own controls, episode countdown, subtitles and optional intro, recap and credits skips.
Detail pages quietly play a title's theme song from your server, which you can turn off or turn down in Settings.
See the [playback guide](docs/playback/README.md) for audio preferences and current device coverage.

## Languages

Vivid is available in six languages on iPhone, iPad and Apple TV.

<table width="100%">
  <thead>
    <tr><th align="left">Language</th><th align="left" width="10000">Shown in Settings as</th><th align="left">Status</th></tr>
  </thead>
  <tbody>
    <tr><td><strong>English</strong></td><td>English</td><td><a href="docs/localisation.md">Available</a></td></tr>
    <tr><td><strong>French</strong></td><td>Français</td><td><a href="docs/localisation.md">Available</a></td></tr>
    <tr><td><strong>German</strong></td><td>Deutsch</td><td><a href="docs/localisation.md">Available</a></td></tr>
    <tr><td><strong>Spanish</strong></td><td>Español</td><td><a href="docs/localisation.md">Available</a></td></tr>
    <tr><td><strong>Japanese</strong></td><td>日本語</td><td><a href="docs/localisation.md">Available</a></td></tr>
    <tr><td><strong>Simplified Chinese</strong></td><td>简体中文</td><td><a href="docs/localisation.md">Available</a></td></tr>
  </tbody>
</table>

Vivid follows your device's language, or you can pick one for Vivid in Settings > General > Language.
Top Shelf, TMDb collection names and the Calendar's Trending list follow your choice too, while titles and descriptions from your server stay in its metadata language.
The translations were made with AI help and haven't been reviewed by native speakers yet, so corrections are very welcome.
You can read them as they look in the app and suggest fixes at [translate.vividapp.co](https://translate.vividapp.co).
The [localisation guide](docs/localisation.md) covers how Vivid picks its language and how to add one.

## Plugins

TMDb is built in and brings trailers, ratings, Studios & Networks and collection rows, with nothing to set up.
You can sync your watchlist both ways with MDBList, Simkl's Plan to Watch or Trakt.
Vivid's own sync sends movies and episodes you finish or mark as watched once your server confirms them.
It doesn't import watched history or resume points.
When Silo handles sync, your server settings decide what it shares.
OpenSubtitles finds and downloads subtitles from a movie or episode page, or while you watch.
The [plugins guide](docs/plugins.md) shows how to set each one up and what you get.

> [!IMPORTANT]
> **Yes, Vivid is built with AI.**
> AI coding tools, mainly Claude Code, write most of the code.
> I decide what goes into the app, design every screen and test it on Apple TV, iPhone and iPad.
> I read over some of the code but not every line, so the checks matter.
> Pull requests run automated tests and usually get a CodeRabbit review, and each one says which AI tool was used.

## Updates

App changes released from `main` get a semantic version.
Documentation-only and housekeeping updates do not create releases.
Release titles are just the version number, with dot points underneath saying what changed.
The full rules are in the [release docs](docs/release/versioning.md).

## Support

Join the [Vivid Discord](https://discord.gg/3jcxk3vJ4X) to get help, share feedback and follow the project.
Feel free to invite anyone who might enjoy Vivid.

If you'd like to support Vivid's development, you can sponsor me on [GitHub Sponsors](https://github.com/sponsors/blurbery).
Sponsors also get access to TestFlight beta builds.
Testing the app, reporting issues and spreading the word helps a lot too.

## Sponsors

A huge thank you to the people who sponsor Vivid on [GitHub Sponsors](https://github.com/sponsors/blurbery).
Your support keeps development going.
Gold sponsors ($25 or more a month) get the biggest spot, Silver sponsors (any other active sponsorship, including one-time) the next row, and past sponsors a smaller row underneath.
Click the image to open it, then click a sponsor to visit their profile.

<p align="center">
  <a href="https://cdn.jsdelivr.net/gh/blurbery/vivid@sponsors/sponsors.svg"><img src="https://raw.githubusercontent.com/blurbery/vivid/sponsors/sponsors.svg" width="800" alt="Vivid's sponsors"></a>
</p>

<p align="center">
  <a href="https://github.com/sponsors/blurbery"><img src="https://img.shields.io/badge/become%20a%20sponsor-%E2%9D%A4-EA4AAA?style=flat-square&amp;logo=githubsponsors&amp;logoColor=white" alt="Become a sponsor on GitHub"></a>
</p>

## Code review

<p align="center">
  <a href="https://coderabbit.link/blurbery">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="docs/images/coderabbit-logo-white.svg">
      <img src="docs/images/coderabbit-logo-orange.svg" width="320" alt="CodeRabbit">
    </picture>
  </a>
</p>

A massive thank you to [CodeRabbit](https://coderabbit.link/blurbery) for supporting Vivid.
CodeRabbit reviews Vivid's pull requests line by line, catches bugs before they reach the app and checks them against Vivid's own rules.
The CodeRabbit team also kindly gave Vivid extra review credits, and I really appreciate the support.
It's been a genuinely useful second set of eyes, and it's free for open-source projects, so if you maintain one it's well worth a look.

## Licence

Vivid is licensed under GPL-3.0-only with the [Apple distribution permission](LICENSE-APPLE-EXCEPTION).
Distributed covered derivatives must provide corresponding source under GPLv3.
Portions derived from Silo Apple, copyright 2026 Silo Media L.L.C. and contributors, remain under AGPL-3.0-or-later with the Silo Apple App Store exception.
Third-party components retain their respective licences, as listed in the [third-party notices](THIRD_PARTY_NOTICES.md).

[Vivid attribution](ATTRIBUTION.md) contains additional terms under GPLv3 sections 7(b) and 7(c) for material blurbery has authority to license on those terms.
Distributors must preserve the Vivid/blurbery attribution in source notices, accurately represent its origin and identify modified versions.
Third-party rights remain unchanged.

[GPLv3](LICENSE) · [Apple distribution permission](LICENSE-APPLE-EXCEPTION) · [Attribution](ATTRIBUTION.md) · [Third-party libraries](THIRD_PARTY_NOTICES.md) · [Brand policy](TRADEMARK.md)

Vivid™ and the logo are my brand.
Forks and other projects need my written permission to use them; otherwise, use your own name and logo.
See the [brand policy](TRADEMARK.md).
