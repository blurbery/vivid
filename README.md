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

<p align="center">
  <a href="https://vividapp.co"><img src="docs/images/vivid-devices.webp" width="860" alt="Vivid's Spotlight on Apple TV, iPad and iPhone"></a>
</p>

Vivid turns the movies and series on your own Silo, Emby or Jellyfin server into an app that feels at home on your Apple devices.
It's free, open source and built natively in SwiftUI, with its own player.

**[Get Vivid free on the App Store](https://apps.apple.com/app/id6809770754)** for iPhone, iPad and Apple TV.
If you like it, a star on GitHub helps other people find it.

> [!NOTE]
> You need your own Silo, Emby or Jellyfin server, and a device on iOS 18, iPadOS 18 or tvOS 26, or later.
> Vivid doesn't sell or supply anything to watch.

## What you get

<table width="100%">
  <thead>
    <tr><th align="left">Feature</th><th align="left" width="10000">What it does</th></tr>
  </thead>
  <tbody>
    <tr><td nowrap><strong>A Home that's yours</strong></td><td>A full-screen Spotlight, Continue Watching and Next Up, with rows you choose and put in order</td></tr>
    <tr><td nowrap><strong>Its own player</strong></td><td><a href="docs/playback/README.md">Lucid Engine</a> plays 4K, HDR10 and Dolby Vision, styled and image subtitles, chapters and multichannel audio, with Dolby Atmos from Dolby Digital Plus on equipment that supports it</td></tr>
    <tr><td nowrap><strong>Skip the intro</strong></td><td>Optional skips for intros, recaps and credits, then a countdown to the next episode</td></tr>
    <tr><td nowrap><strong>Downloads</strong></td><td>Save movies and episodes to your iPhone or iPad to watch offline, when your server allows it</td></tr>
    <tr><td nowrap><strong>Watch together</strong></td><td><a href="docs/playback/README.md#prism">Prism</a> keeps you in step with friends over SharePlay, even when they use a different server</td></tr>
    <tr><td nowrap><strong>Trailers and tracking</strong></td><td>Trailers and TMDb ratings are built in, and you can connect <a href="docs/plugins.md">MDBList, Simkl, Trakt and OpenSubtitles</a></td></tr>
    <tr><td nowrap><strong>Calendar and requests</strong></td><td>See when the next episode of your shows is out, and request what's missing through Seerr or Silo</td></tr>
    <tr><td nowrap><strong>Made for each device</strong></td><td>Voice search and Top Shelf on Apple TV, widgets and Picture in Picture on iPhone and iPad, and a layout for <a href="docs/app-design.md#iphone-duo">iPhone Duo</a></td></tr>
    <tr><td nowrap><strong>Set up once</strong></td><td>Your accounts, profiles and Home sync through your <a href="docs/server-connections.md#private-icloud-account-sync">private iCloud</a>, with optional PINs</td></tr>
  </tbody>
</table>

### In the beta now

[Join the TestFlight beta](https://testflight.apple.com/join/Ycb8t685) to try these now.
It's free and open to everyone.
For Apple TV, open the link on an iPhone or iPad first, then install Vivid from TestFlight on the Apple TV with the same Apple Account.
They're finished in the source and TestFlight builds, and will reach the App Store with a later version:

- **Live**, an experimental tab that turns your collections, series, studios and people into channels that are always on, and can add the live TV channels from your own Xtream playlist.
- **Centre Stage**, a new look for the Spotlight and detail pages on Apple TV.
- **Episode lists**, with trailers, cast and details in tabs.
- **Share links** that open a movie or series on whichever server the other person uses.
- **One-tap sign-in** to Silo over Tailscale, when your server offers it.
- **Dutch**, Vivid's seventh language.

## Server support

Vivid connects to the server you already use for your library, artwork and playback.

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

A few features depend on the server; see [what works with each one](docs/server-connections.md#current-support).

## Get started

1. Install Vivid from the [App Store](https://apps.apple.com/app/id6809770754).
2. Choose Silo, Emby or Jellyfin and enter your server's address.
3. Sign in with your password, or use Emby Connect, Jellyfin's Quick Connect or Silo's Device Sign-In.

Stuck? The [support page](https://vividapp.co/support) has quick answers, and the [Vivid Discord](https://discord.gg/3jcxk3vJ4X) is the best place to ask.
The [documentation](docs/README.md) covers every feature in detail.

## Languages

Vivid follows your device's language, or you can pick one in Settings > General > Language.
See the [supported languages](docs/localisation.md#supported-languages).

**[Help translate Vivid](https://translate.vividapp.co)**: sign in with GitHub, look through Vivid's screens in your language and fix anything that sounds wrong.
The translations were made with AI help and haven't been reviewed by native speakers yet, so corrections are very welcome.
You can request a new language there too.

## Get involved

You don't need to write code to help:

- **Found a bug or have an idea?** [Open an issue](https://github.com/blurbery/vivid/issues/new/choose).
- **Want to build it or send a fix?** The [contributing guide](CONTRIBUTING.md) takes you from a clone to a running app.
- **Want to see what's changed?** Every version is listed under [Releases](https://github.com/blurbery/vivid/releases).

> [!IMPORTANT]
> **Yes, Vivid is built with AI.**
> AI coding tools, mainly Claude Code, write most of the code.
> I decide what goes into the app, design every screen and test it on Apple TV, iPhone and iPad.
> I read over some of the code but not every line, so the checks matter.
> Pull requests run automated tests and usually get a CodeRabbit review, and each one says which AI tool was used.

## Support

Join the [Vivid Discord](https://discord.gg/3jcxk3vJ4X) to get help, share feedback and follow the project.
Feel free to invite anyone who might enjoy Vivid.

If you'd like to support Vivid's development, you can sponsor me on [GitHub Sponsors](https://github.com/sponsors/blurbery).
Sponsoring never unlocks features or beta access: the [TestFlight beta](https://testflight.apple.com/join/Ycb8t685) is free and open to everyone.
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
