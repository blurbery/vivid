<p align="center">
  <img src="../branding/vivid-mark-silver.png" width="96" height="96" alt="Vivid silver logo">
</p>
<p align="center"><strong>Vivid</strong></p>
<h1 align="center">App Distribution</h1>
<p align="center">Local device builds and Apple beta distribution.</p>
<p align="center"><a href="../../README.md">Home</a> · <a href="../README.md">Documentation</a> · <a href="../../CONTRIBUTING.md">Contributing</a> · <a href="https://github.com/blurbery/vivid/releases">Releases</a></p>

---

Vivid uses TestFlight for Apple beta distribution.
Its App Store Connect record includes iOS and tvOS, with registered identifiers and signing capabilities.
App Store Connect is the source of truth for uploaded builds, processing, review and tester availability.
Its beta description maps each available platform/version/build to its immutable source.
The [dated build records](versioning.md#recorded-apple-builds) preserve earlier validation and are not a current upload ledger.
GitHub publishes independent [source releases](versioning.md), which may include changes not yet uploaded to TestFlight.
TestFlight distribution is separate from public [App Store submission](#app-store-submission).

## What is ready

| Area | Current state |
| --- | --- |
| App targets | `Vivid` for iPhone/iPad and `VividTV` for Apple TV, generated separately from `iosApp/project-ios.yml` and `iosApp/project.yml`, sharing `project-common.yml` |
| Supported OS versions | iOS/iPadOS 18 or later; tvOS 26 or later. The committed project disables Designed for iPad distribution on Mac and Vision Pro; earlier local Mac layout tests used a development override. |
| Build tools | Recent signed archives use local Xcode 27.3; the regression workflow selects Xcode 26.3. Build iOS uploads with Xcode 27.3 or later: an older one leaves out `SiriVideoIntents.swift`, and Siri then can’t play titles by name. Check Apple’s current SDK requirements before each upload. |
| Branding | Vivid display names, gradient app icons, the TV App Store layer stack and Top Shelf artwork are included. |
| About | Version/build, source commit, contact, privacy information, service acknowledgements and separate bundled open-source licences are present. TMDb attribution appears in Acknowledgements, with a line saying Vivid is independent and isn't made, endorsed or supported by Silo, Emby or Jellyfin, whose names and logos belong to their owners. In builds with Vivid's Trakt registration, Acknowledgements also has a Trakt card with Trakt's notice. |
| iCloud | The encrypted private account vault includes profile order, shared preferences and Seerr, MDBList and OpenSubtitles credentials on iPhone, iPad and Apple TV. Simkl and Trakt sign-ins Vivid makes itself stay on each device, and a tracker connection a Silo server keeps for the profile stays on that server. Series choices and the spoiler options sync in a record of their own, `playback-choices-v1`, with the record type the accounts use; other playback and subtitle settings remain device-specific. The Production schema was deployed on 12 September 2026 and Apple TV restoration was confirmed. Check schema changes and live restoration separately from archive entitlements; see the dated build record. On a new iPhone or iPad, the first launch stops waiting for the vault after about five seconds and shows server setup, unless a session restore has already started, which is allowed to finish first; a restore that lands later never moves the person off setup. |
| Push notifications | Neither app sends or receives push notifications; download notices, New Episode Alerts and Request Alerts are local notifications. The iOS app has no `aps-environment` entitlement. The tvOS app keeps it (development in Debug, production in Release) because App Store Connect rejects a tvOS upload that uses CloudKit without it. Keep the Push Notifications capability on the App IDs. |
| Local device coverage | Historical development checks include iPhone 16 Pro Max on iOS 26.6.1 and Apple TV 4K (3rd generation) on tvOS 26.6. These records do not state the devices’ current OS or validate every later TestFlight build. |
| iPad coverage | Focused simulator layout checks exist. Physical iPad playback, rotation and multitasking still need checking. |
| Apple upload tooling | Signed archives can be uploaded from the maintainer’s local Xcode configuration. Signing credentials remain outside Git and there is no committed TestFlight uploader. |

Check [Apple’s submission requirements](https://developer.apple.com/app-store/submitting/) when making the archive; an SDK requirement is different from the app’s minimum supported OS.

## Verify Vivid’s existing Apple setup

1. Confirm Apple Developer Program membership and the existing Vivid app and extension registrations.
   Reuse the configured signing team, identifiers and existing iOS/tvOS App Store Connect record.
   The bundle ID must match the uploaded build.
   [Apple’s distribution preparation guide](https://help.apple.com/xcode/mac/current/en.lproj/dev91fe7130a.html) explains why this needs to be settled before the first upload.
2. Map all four targets: `Vivid`, `VividDownloadsActivity`, `VividTV` and `VividTVTopShelf`.
   Each extension needs its own identifier and provisioning profile.
   Configure the intended App Group, shared Keychain access and `iCloud.com.blurbery.vivid` CloudKit container; check the tvOS user-management entitlement as well.
   `VividDownloadsActivity` (`com.blurbery.vivid.DownloadsActivity`) joins `group.com.blurbery.vivid` for the iPhone and iPad widgets, so App Groups must be turned on for that identifier, with the group assigned, and its profile renewed before the first archive that carries the widgets.
   It has no Keychain or iCloud entitlement.
   `Vivid` (`com.blurbery.vivid`) opens links shared from its title pages, so Associated Domains must be turned on for that identifier, and its profile renewed, before the first archive that carries the entitlement.
   Publish the website's `/.well-known/apple-app-site-association` first: Apple caches it, so a build that reaches people earlier can open those links in Safari for a while.
   [Deploy the `VividAccountVault` record schema](https://developer.apple.com/documentation/cloudkit/deploying-an-icloud-container-s-schema) to CloudKit’s production environment before a TestFlight build relies on account restoration.
3. Keep the registered release identifiers aligned across the signing configuration, entitlements, Info.plists and `SharedStorage`.
   The committed app defaults use `com.blurbery.vivid`, with `group.com.blurbery.vivid` for shared defaults and `com.blurbery.vivid.shared` for Keychain access.
   Extensions use the matching app prefix.
   The release identifiers, iCloud container and current Production schema are registered with Apple.
   For future schema changes, inspect the Development-to-Production diff and obtain deployment authorisation; deployment does not copy saved records between environments.
   The ignored `Signing/Local.xcconfig` retains development overrides.
   It also holds Vivid's Trakt registration, `VIVID_TRAKT_CLIENT_ID` and, only for an older Trakt app that has one, `VIVID_TRAKT_CLIENT_SECRET` (see the [signing sample](../../iosApp/Signing/Local.xcconfig.sample)).
   Archive with the client ID set for Trakt to appear in Settings → Plugins, and check that `VividTraktClientID` isn't empty in each archived app's Info.plist; with it unset, the build ships with Trakt hidden.
   Use the client ID of the Trakt app's Production version: a Development app lets only its owner and up to 16 added members sign in.
   Keeping them out of Git doesn't hide them in the build: the archived Info.plist carries them in plain text, so don't reuse a Trakt app registration for anything else.
   Never commit them or pass them through CI.
   Trakt's Production access depends on its attribution notice, "Vivid uses Trakt but is not endorsed or certified by Trakt", staying visible at [`docs/plugins.md#trakt`](../plugins.md#trakt), the link given in the Production request, so keep that sentence and the section heading when editing the guide.
   The guide's notice only supports the request: Trakt's API Use Policy also needs the notice in the app and the App Store description (see Content rights under [App Store submission](#app-store-submission)).
   Install maintainer device updates in place, preserving accounts, Keychain and app data.
   Do not uninstall, reset, change identifiers or clean retained incremental caches as an update step.
   A clean install removes local preferences, metadata caches and download storage.
   On its first launch it clears the current user's surviving Vivid Keychain entries once it is sure the install is new (see [Server connections](../server-connections.md)); Apple TV's device-wide entries stay.
   It then can restore saved accounts and sessions from the user’s private iCloud vault.
   Watch history saved on the media server stays there.
4. Keep the approved Apple marketing version (`1.1`) for routine TestFlight updates until Apple approves `1.1` for the App Store (after that, the next upload needs a higher version that blurbery approves; see [Versioning & Releases](versioning.md)), and set each platform’s build number to its latest `1.1` upload in App Store Connect plus exactly 1, ignoring local test numbers.
   Paired uploads can use different build numbers when the platforms have different upload histories; every embedded extension must match its app.
   Don't reset the counter within a version or copy a GitHub release version into the Apple version automatically; a new marketing version can start again at build 1, as `1.1` did.
   Changing the Apple marketing version requires explicit approval from blurbery.
   Record the exact pushed source commit and check both finished archives before upload.
   See [Versioning & Releases](versioning.md).

Check that Production contains `VividAccountVault` with encrypted `payload`, separately from inspecting signed entitlements.
Test restoration using an existing configured installation and another device.
See [restore troubleshooting](../server-connections.md#restore-and-troubleshooting); do not uninstall the only populated copy to test sync.

Uploads can use Xcode Organizer or the equivalent signed `xcodebuild -exportArchive` flow.
New upload automation is optional and must use Vivid’s registered app identity.
Keep credentials and signing material out of this repository.

## Check the distribution archive

Archive Release builds for the authorised platforms from the exact source revision intended for testing.
The pinned Lucid Engine package already contains Vivid's audio and video outputs, so archive with the package as resolved; see [Lucid Engine builds](../cores/player-engine.md#builds).
The app pins release `0.5.3`, which Vivid's pipeline in `engine/` built from pinned upstream sources with Vivid's patches; the only prebuilt part is the Rust standard library inside libdovi, from the Rust project's pinned `rust-std` archives.
A new engine release is built by the [Lucid Engine build workflow](../../.github/workflows/lucid-engine.yml) and published by hand from one green run with `engine/publish_package.py` (see [Publishing the package](../cores/lucid-engine-build.md#publishing-the-package)); publishing it and moving the app's pin are separate authorised steps, and an archive that should ship it is made only after the new pin is on a pushed commit.
That release also carries `VDC`, the Silo direct engine, as the package's separate `SiloDirect` product, which both apps embed without linking.
App Store version `1.0.3`, released in December 2026, was the first one to carry it, and recent TestFlight builds do too.
`VDC.framework` is a Go library with its own privacy manifest (file timestamp `C617.1` and system boot time `35F9.1`), which must appear in the archive's privacy report, and it imports `_execve`, which every Go binary does and nothing in it calls.
Apple accepted `1.0.3` with both; the [build facts](../cores/lucid-engine-build-facts.md#appendix-c-silo-direct-engine-vdc) record what the framework imports and why.
Validate the archives in Xcode Organizer before upload.
Check the embedded extensions, signed frameworks, icons, minimum OS, entitlements and version/build values in the archive.
Development build success does not prove distribution signing or Apple validation will pass.

Generate and review the archive’s privacy report.
The app, Top Shelf and the downloads Live Activity and widgets extension have privacy manifests; the extension declares the App Group defaults it reads for the widgets.
Check every embedded executable, including Top Shelf, which compiles `iosApp/iosApp/Shared` and so can pick up required-reason APIs such as `systemUptime`.
Verify the final embedded dependencies and required-reason API declarations too.
Both apps carry the Silo direct-connection engine (see [Silo direct connections](../cores/silo.md#direct-connections)).
For each archive, also check that `VDC.framework` is in each app's `Frameworks` folder, signed with the app's identity and without headers, that `scripts/ci/check-silo-direct.sh --app <app>` finds no binary linking it, and that the privacy report includes the framework's own manifest.
Both apps already declare `NSLocalNetworkUsageDescription`; whether the engine's probes of a server's LAN addresses bring up the Local Network prompt hasn't been checked on a device.
Both apps also declare `_silo._tcp` in `NSBonjourServices`, for the list of Silo servers during setup.
Read every validation email an upload produces.
Review App Store Connect’s privacy answers for the server, account, profile and session data Vivid stores through CloudKit, and for diagnostics reports people choose to send from Settings > Diagnostics, through the [diagnostics relay](../diagnostics-relay.md) or by email (crash, performance and other diagnostic data, a short log of recent app events and any note the person writes).
Keep the data types and linked-to-identity answers in the privacy manifest, App Store Connect and the privacy policy the same, as listed in [App Privacy answers](#app-privacy-answers); Apple’s [App Privacy guidance](https://developer.apple.com/app-store/app-privacy-details/) distinguishes data collected by the app through Apple frameworks from data Apple collects itself.
Both app Info.plists currently declare `ITSAppUsesNonExemptEncryption = NO`, which blurbery kept after reassessing it for the Silo direct engine's own encryption (see [Export compliance](#app-store-submission)).
Confirm that answer against the finished build and complete any questions Apple presents; see [export compliance for beta builds](https://developer.apple.com/help/app-store-connect/test-a-beta-version/provide-export-compliance-information-for-beta-builds/).

Keep [third-party notices](../../THIRD_PARTY_NOTICES.md) matched to the exact packaged libraries.
Vivid uses GPL-3.0-only with the [Apple distribution permission](../../LICENSE-APPLE-EXCEPTION).
Lucid Engine’s third-party components retain their upstream licences; see the linked notices for exact sources and revisions.
This does not relicense FFmpeg or FriBidi.
At the pinned package revision, mpv, FFmpeg and the subtitle, font and rendering libraries are static libraries linked into the app executable; check the Release archive before describing relinking materials.
Before external distribution, verify the corresponding-source and replacement/relinking materials available to recipients.
Use immutable public source revisions matched to the delivered build; a moving `main` link alone does not identify the shipped source.
Each build records its commit (Settings > About and the first Open Source Licences section), so archive only from a pushed commit with no local changes: a build marked `(modified)` doesn't have public source.
A Release build from a modified tree, or from a commit no fetched `origin` branch contains, prints a build warning; treat it as an upload blocker.

## Licence and source delivery

Use Apple's standard EULA for the Apple-delivered binary.
App Store Connect was checked on 12 September 2026 and showed Apple’s Standard License Agreement in the app-wide information shared by all platforms.
No Apple metadata was changed during this licence update.
Vivid's GPLv3 [additional permission](../../LICENSE-APPLE-EXCEPTION) accommodates Apple's distribution restrictions without removing source rights.
Do not paste the GPL alone as a custom App Store EULA.
Apple's [standard EULA](https://www.apple.com/legal/internet-services/itunes/dev/stdeula/) and [custom EULA minimum terms](https://www.apple.com/legal/internet-services/itunes/dev/minterms/) remain separate from the source licence.

Before conveying any new GPL-covered binary, including through TestFlight:

- Publish and retain the exact source revision, dependency sources and patches, build instructions and required replacement/relinking materials.
  For Lucid Engine that is `engine/` at the commit the pinned release was built from, which the package's README and NOTICE and the app's Open Source Licences name; keep that commit reachable on GitHub.
  Provide a no-charge source download matching each delivered binary under an applicable GPLv3 section 6 method; retain it for that method's required duration.
  A moving `main` URL alone is insufficient.
- In the app, the commit under the version in Settings > About and the "Source for this build" page in Open Source Licences point to `https://vividapp.co/source?commit=<commit>`, not to the GitHub repository page: as links on iPhone and iPad, and as the address in the page's text on Apple TV.
  The website Worker (`website/worker.mjs`) fills in `website/public/source.html` only when `commit` is exactly 40 hexadecimal characters: it then offers that commit's GitHub `.tar.gz` and `.zip` archives as direct downloads, the GPL-3.0-only licence with the Apple permission (linked to [vividapp.co/licences](https://vividapp.co/licences)), and Lucid Engine's corresponding source.
  A missing or invalid `commit` shows the same page with a link to the GitHub releases page instead.
  The page names Lucid Engine 0.5.3's source as the `lucid-engine-0.5.3-source` tag (commit `0820d24fddd4f5f861d5c688bb137095e951c9c5`).
  The page retains the source for the published 0.4.0 package, which no shipped app used.
  It keeps the source tags for 0.5.2 (`554402301db2c1086da6646b457e85abbf95fe89`), 0.5.1 (`d1a708aa6a369bebd456a56cc04333aec17da7db`), 0.5.0 (`35097c8f5816220979f849d7f0ef1350c3a76504`), 0.4.1 (`0b3cec08f6cc7850bae4d8c631397810153a1d02`), 0.3.0 (`54c023bebff4c84a279d4afdc7af0bcd87099734`), 0.2.0 (`29b96e75d5f6661d74a73018fa128014284d86ea`) and 0.1.0 (`fcb6782121e72c6ed755336be913c036f4679ddb`) for earlier builds.
  Update it in the same pull request as any change to the engine pin.
  Deploy the website before uploading a build that links to the page, and check that a build's link opens with working downloads.
  Builds made before this change link to the GitHub repository instead.
  The `(modified)` label and its notice are unchanged: such a build links to the commit it started from.
- Before enabling a build, update the TestFlight beta description with its platform, marketing version and build number, mapped to the exact public immutable source archive and media dependency sources/build instructions.
  Preserve the app introduction, localisations and mappings for all still-available builds.
  Check link access and read back the saved description.
  Keep What to Test limited to change bullets.
  If the description limit prevents preserving source access, obtain authority before creating a new public source index.
- Check the app's bundled Open Source Licences includes GPLv3, the Apple permission, applicable [Vivid attribution terms](../../ATTRIBUTION.md), earlier Apache notices, the Silo Apple notice with its AGPL-3.0 text and App Store exception, and all packaged third-party licences.
  The portions derived from Silo Apple are AGPL-3.0-or-later, so the same published source revision also serves as their corresponding source.
  The bundled overview carries the full attribution terms; keep them aligned with `ATTRIBUTION.md`.
- Preserve LGPL rights independently.
  Vivid's Apple permission applies to its authorised code; it cannot waive conditions on FFmpeg, FriBidi or other third-party components.
  Keep their corresponding source and replacement/relinking materials available with the app sources.
- Verify the app's actual EULA setting and packaged notices before upload.
  The permission is a licensing provision, not an Apple approval or a guarantee of compliance with unrelated API, privacy or review rules.

## TestFlight information

The website serves the app and website privacy policy at [vividapp.co/privacy](https://vividapp.co/privacy).
Keep it aligned with the in-app iOS and tvOS privacy text, including encrypted preference/credential sync, MDBList, Simkl and Trakt completed-watch exports and watchlists, Vivid's per-device Simkl and Trakt sign-ins, tracker connections kept by Silo for the profile, OpenSubtitles, both timestamp services, DiceBear for Silo's preset profile pictures, on-device diagnostics reports, the service providers that handle data for Vivid and the steps for deleting the iCloud vault.
Website source is under `website/public`; publishing it is separate from a GitHub source push and an Apple upload.
Run the existing website build and Wrangler commands from `website/`, because the custom build resolves `build.mjs` from that working directory.
The homepage screenshots and clips in `website/public/media` are too large to build into the Worker, so Wrangler uploads them as Workers static assets and the Worker serves them through its `ASSETS` binding with the same security headers as every other page.
When you replace or add a homepage image or an App Store screenshot that uses someone else's artwork, update `website/media-credits.json`; the build publishes it under Images on this website and in the App Store at the end of the licences page.

Use `admin@vividapp.co` for feedback.
For an uploaded build containing the Jellyfin integration, a starting beta description is:

> I’m building Vivid for watching your own media on iPhone, iPad and Apple TV.
> Connect to Silo, Emby or Jellyfin, browse your library and continue watching across your server accounts.
> Playback includes subtitles and chapters from your media and optional intro, recap and credits skips.

For What to Test, use the [plain change-bullet format](versioning.md#testflight-note-format), with one blank line between bullets and no testing instructions or source links.
Describe only changes present in that build and verify the saved line breaks in App Store Connect.

For example, when the uploaded build contains these changes:

```text
• Fixed saved plugin connections being lost when a local key was temporarily unavailable.

• Fixed interrupted MDBList syncs losing confirmed export progress.
```

Ask for the affected device, OS, server type and reproduction steps when useful.
Do not request passwords or private server addresses in public feedback.

For each authorised upload, use the existing internal and external groups and verify availability separately, following the [test-group policy](versioning.md#testflight-test-groups).
Do not create groups or invite new testers without separate approval.
A tvOS-only update does not require an iOS upload.
Supply Apple’s review contact details privately in App Store Connect.
For external review, provide a working review server/account with authorised sample media and any required PIN; a media-client login screen alone does not let Apple exercise playback.
Do not put those credentials in Git or public release notes.
Apple documents the [test information](https://developer.apple.com/help/app-store-connect/test-a-beta-version/provide-test-information/) and [external testing review](https://developer.apple.com/help/app-store-connect/test-a-beta-version/invite-external-testers/) requirements.

The uploaded TestFlight build and current source are separate revisions.
A merge or GitHub source release does not update an uploaded binary or its review.
Assess beta capabilities against the selected build, not the latest documentation or local development installation.

Current source uses Lucid Engine on iOS and tvOS, as described in the [Lucid Engine guide](../cores/player-engine.md).
Lucid Engine uses compressed AC-3/E-AC-3 at normal speed and decoded PCM for other formats.
Verify HDMI output, AirPlay, HDR, Dolby Vision, audible output and track switching on the selected build and device route.
Recorded device tests do not establish every output configuration.

The preference-sync extension retains the existing encrypted `VividAccountVault.payload` field and adds optional values inside its encoded payload, without adding CloudKit schema fields.
Existing vaults remain readable.
Merge checks cover independent edits, deletion markers, deterministic conflict resolution and profile ordering.
Apple TV restoration was confirmed after the [Production schema deployment](versioning.md#production-icloud-restoration).
Fresh iPhone restoration, API-key removal, deletion propagation and device-specific playback/subtitle isolation still need separate verification against the selected build.
Apple describes encrypted record fields in [Encrypting User Data](https://developer.apple.com/documentation/cloudkit/encrypting-user-data).

Remaining validation includes physical iPad behaviour, the remaining iCloud scenarios above, older Apple TV hardware, additional HDR/audio routes and the provider-specific limits in the [Emby guide](../cores/emby.md).
External distribution requires the selected platform builds and any required Beta App Review to complete.

## App Store submission

Vivid 1.0 was submitted to the App Store on 7 November 2026 as iOS 1.0 (110) and tvOS 1.0 (102), both from `a99123027e21`.
Apple approved the iOS version the same day.
The tvOS version was still waiting for review on 10 November, when it was taken out of review and replaced by 1.0.1, as described under Version and price below.
The App Store listing is [apps.apple.com/app/id6809770754](https://apps.apple.com/app/id6809770754).
Version 1.0.3 is the current App Store version on iPhone and iPad, released on 21 December 2026 after 1.0.2 on 8 December, by the dates the App Store shows.
The Apple TV app is on the App Store too.
For each later version, TestFlight approval does not carry over to App Review, so check each item against the exact builds being submitted, on both platforms.
Apple's [App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/) and [upcoming requirements](https://developer.apple.com/news/upcoming-requirements/) are the source of truth; recheck them before each submission.

| Item | What to check |
| --- | --- |
| Version and price | The first App Store version is `1.0`. iOS 1.0 (110) is approved and released, so Apple takes no more iOS `1.0` uploads. On 10 November 2026 tvOS 1.0 (102) was taken out of review and that unreleased tvOS version renamed to `1.0.1`, so both platforms went to App Review as 1.0.1 (1), from the same commit as TestFlight 1.1 (3). App Store versions stay on `1.0.x` while TestFlight builds use `1.1` on both platforms, as they have since 8 November 2026, and 1.0.2 and 1.0.3 followed that rule (see [Versioning & Releases](versioning.md)), so an App Store approval doesn't close the TestFlight version. Submit each later version from a build archived from a clean pushed commit, with a version page that matches its `MARKETING_VERSION`. App Store builds set that at archive time, for example `MARKETING_VERSION=1.0.1 CURRENT_PROJECT_VERSION=1`, because the committed value is the TestFlight version. Vivid is free with no in-app purchases, so it needs no Paid Applications agreement. |
| Build tools | Uploads need the SDK and Xcode versions Apple currently requires (Xcode 26 or later with the iOS 26 and tvOS 26 SDKs at the time of writing). Vivid's own iOS uploads need Xcode 27.3 or later, or Siri can't play titles by name. |
| Privacy manifests | Review the archive's privacy report as described in [Check the distribution archive](#check-the-distribution-archive), and read any ITMS-91053 or ITMS-91061 email after upload. |
| App Privacy answers | Declare exactly what [App Privacy answers](#app-privacy-answers) lists, which matches the app's privacy manifest and the privacy policy. Data sent only to the person's own media server, their private iCloud database or a service they connect with their own key or sign-in does not reach Vivid. TMDb and Calendar lookups do pass through Vivid's [TMDb relay](../tmdb-relay.md), which receives TMDb, TVDB and IMDb IDs, the lists requested and the app's language, uses the address only for rate limiting and keeps nothing about who asked. |
| Privacy policy | Use [vividapp.co/privacy](https://vividapp.co/privacy) and paste the same text into the Apple TV Privacy Policy field. Update the website and in-app text together before submitting a build that changes how data is handled. For guideline 5.1.1(i), the policy names Cloudflare and Resend as the service providers that handle data for Vivid and says they must protect it at least as well as the policy describes. It also explains how to delete the private iCloud vault, because Vivid has no in-app control for that. |
| Support URL | Use [vividapp.co/support](https://vividapp.co/support), which has real contact details. |
| Age rating | Answer Apple's current age rating questions for what Vivid itself provides: TMDb artwork, ratings and trailer links. The person's own library comes from their server, not from Vivid. Comparable self-hosted media players are generally rated 4+; check a few current listings before answering. Answer No to unrestricted web access: trailers open in the YouTube app or the browser, and Vivid has no in-app browser. Vivid has no parental controls of its own, because content restrictions are set for each user on the person's server. It has no chat, advertising or user-generated content. |
| Content rights | Vivid shows TMDb metadata and artwork, YouTube trailer thumbnails, OpenSubtitles subtitles, IntroDB and TheIntroDB timestamps and DiceBear profile pictures for Silo presets (the Fun Emoji style is CC BY 4.0 and is credited in Acknowledgements). Trakt shows no content of its own: for people who connect it, titles on their Trakt watchlist that their server has join the Vivid watchlist with the server's metadata and artwork. Trakt's [API Use Policy](https://developer.trakt.tv/docs/api-use-policy) requires the notice "Vivid uses Trakt but is not endorsed or certified by Trakt" in the app's About, Settings or equivalent page and in the App Store description; the Trakt logo is optional. The notice is on Trakt's card in Acknowledgements in builds with Vivid's Trakt registration, and in the [Trakt section of the plugins guide](../plugins.md#trakt), the link given in the Production request, but not yet in the App Store description, so add it there with the next update to the listing. Keep the terms that allow each one, and check that bundled server and service logos stay within each owner's brand policy (for Silo and Emby, see the [trademark notes](../../THIRD_PARTY_NOTICES.md#server-and-service-names)). |
| Export compliance | Both app Info.plists set `ITSAppUsesNonExemptEncryption` to `NO`. Apart from the Silo direct engine, all communications encryption comes from Apple's operating system: URLSession, the Secure Transport that Lucid Engine's FFmpeg uses for HTTPS streams, CloudKit and Keychain. There is no OpenSSL, and Vivid's own code uses CryptoKit only for SHA-256 hashes. FFmpeg's bundled AES code only decrypts media content, in an app whose main purpose is media playback, which EAR Category 5 Part 2, Note 4 excludes. The Silo direct engine (`VDC.framework`, from Lucid Engine `0.5.3`, built with shunpike `v0.2.1`) carries its own standard encryption, compiled from Go rather than provided by the OS: TLS (Go's `crypto/tls`, 1.2 or 1.3 as the server negotiates) for Silo's coordination service, TLS 1.3 inside QUIC, QUIC and HTTP/3 (quic-go) for the media, Tailscale's NaCl box (Curve25519 with XSalsa20-Poly1305) for node discovery, and `golang.org/x/crypto`. It uses only published algorithms, only to authenticate and protect the traffic between the person's device and their own Silo server, from when a Silo detail page opens or playback starts (the engine connects to Silo's coordination service then, so a first Play finds the path ready) until the engine stops, and offers no encryption to the person; blurbery reassessed the answer for builds that carry it on 10 December 2026 and kept `NO`, treating that encryption as supporting the app's media playback under the same Note 4. This is blurbery's assessment, not legal advice. Recheck it whenever a dependency adds its own TLS or encryption. |
| Screenshots | Show the app in use on a demo library. The captures use commercial films and series with their TMDb posters, backdrops, title logos and episode stills, TMDb's metadata and their real TMDb scores, and badge only formats a typical release of each title has. Leave out studio and network logos (keep Studios & Networks off, or on its fictional sample wordmarks for the plugin guide), photos of real people (Cast & Crew keeps its placeholders), YouTube trailer thumbnails and private details. List every title shown in `website/media-credits.json`, which the website build publishes under Images on this website and in the App Store on the licences page, with the note that the artwork belongs to its owners. Vivid holds no licence for this artwork, and neither the credits nor other apps' listings grant one: it's blurbery's deliberate choice, with copyright and App Review risk under guideline 5.2. If a rights holder asks for a title to come down, replace it with another title's capture straight away. For context, on 9 November 2026 the App Store listings for Infuse (iPhone) and Neptune (Apple TV) both showed commercial posters and stills, but Apple could still object to Vivid's. The iPhone, iPad and Apple TV listings all show commercial titles now, checked on 29 December 2026. The Blender open-film screenshots the iPad listing used before have Creative Commons credits in the `app_store` part of `website/media-credits.json`, shown under iPad App Store screenshots on the licences page. Remove that part only once no screenshot in any listing uses them. If App Review objects to the current set, upload the Blender set again and keep those credits. A login screen on its own isn't enough. Provide iPhone, 13-inch iPad and Apple TV sets in the sizes App Store Connect asks for. |
| Licences and source | Check that Open Source Licences lists every library in the archive. The App Store has no beta description, so publish the matching source and build instructions for each App Store version and link them from the support or marketing page. The app's own source link goes to [vividapp.co/source](https://vividapp.co/source) for the build's commit; check it opens with working downloads for the submitted builds. See [Licence and source delivery](#licence-and-source-delivery). |
| Executable code | Guideline 2.5.2: the app doesn't download, install or run code that changes its features. Lucid Engine's mpv is built without Lua and JavaScript and, from release `0.2.0` (the app pins `0.5.3`), without its C plugin loader (`-Dcplugins=disabled`), so mpv has no plugin or script loader and no script options. libplacebo can still `dlopen` its own optional system libraries, none of which ship in the app. Release `0.1.0`, which earlier builds used, still had that loader, and the app kept it unused with `config=no` and `load-scripts=no`. The Silo direct engine, `VDC.framework`, ships signed inside the app and is loaded from the app's own bundle; it is not downloaded. The plugins in Settings are connections to web services and download no code. |
| After release | Move what the new version includes out of **In the beta now** in the [README](../../README.md#in-the-beta-now), and update the languages on the website's home page. |
| EU trader status | Declare trader status before EU distribution. A trader's address, phone number and email appear on the EU product page. |

### App Privacy answers

In App Store Connect's App Privacy section, say that Vivid collects data and declare these types.
They match `iosApp/iosApp/PrivacyInfo.xcprivacy`; the Top Shelf extension's manifest declares nothing, because it doesn't compile the diagnostics code.

| Data type (App Store Connect category) | What it is | Purpose | Linked to the person | Tracking |
| --- | --- | --- | --- | --- |
| Crash Data (Diagnostics) | Crash, freeze and unexpected-exit reports, including Apple's MetricKit diagnostics on iPhone and iPad | App Functionality | No | No |
| Performance Data (Diagnostics) | The latest playback record (dropped frames, buffering, waits, memory use) and slow-launch, CPU and disk-write reports | App Functionality | No | No |
| Other Diagnostic Data (Diagnostics) | App errors, playback and download failures, and the short log of recent app events | App Functionality | No | No |
| Product Interaction (Usage Data) | Screens opened and playback steps in that log, and on iPhone and iPad how the player controls were shown and hidden | App Functionality | No | No |
| Customer Support (User Content) | The optional "What happened?" note sent with a report | App Functionality | No | No |

Nothing is used for tracking or advertising, and nothing is sent until the person chooses to send it.
Don't declare contact info, identifiers, location, contacts, browsing or search history, purchases, financial or health data, photos, videos or audio.
Vivid sends server sign-in details, searches, library browsing and playback updates to the person's media server.
Saved accounts and preferences sync through the person's private iCloud database, which Vivid's developer can't read.
Vivid sends plugin data to the services the person connects.
MDBList, Simkl and Trakt can receive completed watches and watchlist changes directly from Vivid or through Silo.
For connections it manages, Silo receives the MDBList key or requests the Simkl or Trakt sign-in code and keeps the connection for the profile.
Silo's DiceBear preset profile pictures load from api.dicebear.com, which receives the picture's style, seed and display options.
Apple turns Apple TV voice searches into text under its own privacy policy.

> [!IMPORTANT]
> "Not linked" rests on the relay: a report sent with Send carries no account, user or device identifier, and the relay keeps no address.
> The reports the app sends have no email field, and the relay emails each one from its own address to the fixed `diagnostics@vividapp.co` without a reply-to, so neither the app nor the relay asks for, receives or stores the person's email address.
>
> Email Address (Contact Info) isn't declared.
> Every other way to reach Vivid goes through the person's own mail app, where they see their address and the whole message before they send it:
>
> - Contact (iPhone and iPad) opens Mail's compose sheet, or a `mailto:` link to `admin@vividapp.co` in their mail app, with no logs or account details attached.
> - Diagnostics > Other Options (iPhone and iPad) opens Mail with the report attached, or the share sheet, where the person picks the app and the recipient.
> - Contact and Show QR Code (Apple TV) show a QR code of a `mailto:` link, which opens a prefilled email on the person's phone.
>   Show QR Code's email holds a short summary of each problem report.
> - vividapp.co has no forms; its pages only link to `admin@vividapp.co`.
>
> These are infrequent, optional messages the person writes and sends themselves, so they fall under the optional disclosure in Apple's [App Privacy Details](https://developer.apple.com/app-store/app-privacy-details/) for user-initiated feedback, and the app collects nothing to send them.
> The privacy policy still says that email reaches an iCloud Mail inbox and is used only to reply or fix problems.
> If Vivid ever collects an address itself, for example a form that posts to the relay with a reply-to, declare `NSPrivacyCollectedDataTypeEmailAddress` (linked, not tracking, App Functionality), mark Customer Support as linked if those messages are tied to the address, and change the privacy manifest, App Store Connect, the privacy policy and the in-app privacy text together.

### Review server

App Review needs to sign in and play something; a login screen alone is not enough.
Guideline 2.1(a) needs Apple's prior approval for a built-in demo mode, so Vivid uses a demo server and account instead.

- Use a Silo, Emby or Jellyfin server reachable from the internet at a public hostname, not an IP address, local name or VPN address.
  Reviewers can't join a VPN.
- Serve it over HTTPS with a publicly trusted certificate, such as one from Let's Encrypt.
  Vivid allows plain HTTP, but the review account's password shouldn't cross the internet unencrypted, and the player checks certificates against the system trust store, so a self-signed or private certificate stops sign-in and playback.
- Vivid sets `NSAllowsArbitraryLoads` so people can use servers they reach at a plain-HTTP public address, and App Review may ask why.
  Explain it in the App Review notes: Vivid connects to media servers that people run themselves, at addresses they type in, and many of those servers don't support secure connections.
- Make it reachable over IPv6, because App Review tests on IPv6-only networks.
  Give the hostname an AAAA record if you can, and check sign-in and playback from an IPv6-only network before submitting.
- Use a review account that doesn't expire and has no PIN, or give the PIN in the review notes.
  For Silo, name the viewing profile to choose.
  Make sure the same account works on iPhone, iPad and Apple TV, and keep the server running until the review finishes.
- Load only media that is in the public domain or openly licensed, such as the Blender open films: at least one film and one series with several episodes, with subtitles and chapters.
- Turn on the server features a reviewer should see: allow downloads for the review account (downloads are on iPhone and iPad only).
  Leave Seerr unconfigured for the review account, and keep the server's own media requests turned off (on Silo, Vivid uses them automatically when they're on).
- Put the server address, username and password only in App Store Connect's sign-in fields and notes, never in Git, release notes or public text.

### Review notes

App Review rejects generic notes, so the notes must say which card to choose first and name each feature that depends on the person's server.
Start from this text, fill in the brackets, keep only the lines that apply to the review server, and add the server details in App Store Connect's sign-in fields:

> Vivid plays media from servers that people run themselves (Silo, Emby or Jellyfin).
> It doesn't sell or supply content, create accounts or offer in-app purchases.
> To sign in, choose the [Silo / Emby / Jellyfin] card, then enter the server address, username and password provided.
> [For Silo: then choose the [name] profile.] The sample titles are in the public domain or openly licensed.
>
> These features depend on the person's own server or accounts:
>
> - Downloads (iPhone and iPad): offline copies from the person's server, available only when the server allows downloads for that account.
>   They're allowed for the review account.
>   Vivid asks for notification permission the first time you download something, turn on Auto-download future episodes, or turn on New Episode Alerts or Request Alerts in Settings > General.
>   Every notification is made on the device.
> - Requests: a Silo server's own media requests, used automatically when the server has them turned on, or an optional connection to Seerr, a request manager the person runs alongside their server.
>   Neither is set up for the review account.
> - Plugins: optional connections to MDBList and OpenSubtitles using the person's own free API key, and to Simkl and Trakt, which the person signs in to with a short code they approve on that service's website (Trakt appears only in builds archived with its client settings).
>   A Silo server can keep the MDBList, Simkl or Trakt connection for a profile, so someone who has already connected it there can use it in Vivid without signing in again.
>   These plugins need the person's own accounts, so they aren't set up for the review account.
>   They don't download or run code.
>
> Trailers, ratings, the Calendar and Studios & Networks come from TMDb and TVmaze through Vivid's own server, with nothing to set up.
> Trailers open in the YouTube app, or the browser on iPhone and iPad; Vivid doesn't download them.
> On Apple TV, a server's own trailers and extras play in Vivid's player and don't open YouTube.
>
> Diagnostics reports stay on the device unless the person chooses Send in Settings > Diagnostics, where they can see exactly what is sent.

## GitHub workflows

The source-release workflow creates GitHub source releases only.
The other workflows, listed under [release validation](versioning.md#validation), run checks or unsigned device builds; an active workflow is not proof that Apple distribution has been configured or validated.
Use the existing standard runners for approved regression validation, without enabling paid capacity.

Vivid's Apple beta builds are distributed through TestFlight only.
The unsigned sideload IPA builds and their Fastlane lanes were removed, along with the Ruby tooling they needed.
