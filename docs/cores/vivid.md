<p align="center"><img src="../branding/vivid-mark-silver.png" width="96" height="96" alt="Vivid silver logo"></p>
<p align="center"><strong>Vivid</strong></p>
<h1 align="center">Vivid core</h1>
<p align="center"><a href="../README.md">Documentation</a> · <a href="../playback/README.md">Playback</a> · <a href="../server-connections.md">Server connections</a></p>

---

Vivid is the shared player core.
It owns the playback experience used by every server core: the interface, controls, playback state and common player features.
Silo, Emby and Jellyfin supply separate server connections and translate their data into the inputs Vivid needs.
Each provider owns its authentication and wire contracts.

These cores describe responsibility boundaries.
They are not a claim that the current source has already been split into separate Swift packages or that every provider offers the same features.

## Player ownership

Vivid owns playback controls and focus, play/pause and seeking, version/audio/subtitle selection, platform Info panels, loading presentation, resume, the episode countdown and playback reporting.
Its capped quality modes can perform one lower-bitrate reload after sustained buffering; Auto and Original are not enrolled.
Lucid Engine owns media execution on Apple TV, iPhone and iPad.
Lucid Engine presents video in Vivid’s persistent surface, with Vivid’s own controls and Next Up integration.

Shared player fixes belong here so each server core uses the same behaviour.
Server-specific authentication, requests, session negotiation and progress persistence belong behind the relevant server connection.
A new server core should translate its data into the shared player rather than copy Vivid’s controls or implement a separate player.

## Inputs from a server core

Each server core must provide the available media sources and their required authentication, stable item and track identities, episode ordering, resume information and the metadata needed by shared features.
It must translate Vivid’s progress and playback actions into that server’s API and report unsupported capabilities honestly.

The same controls should behave consistently when the server supplies the required capabilities.
Equivalent behaviour still needs testing with each server; shared UI alone does not establish compatibility.

## Intro and credits skipping belongs to Vivid

The **Intro & Credit Skipper** toggle in Playback settings controls the public TheIntroDB and IntroDB lookups on iOS and tvOS.
The server's own markers for the selected file are used whether it is on or off.
It defaults on and preserves an explicitly saved Off choice.
Separate automatic-skip preferences control automatic skipping; valid markers from any source also supply manual Skip Intro, Skip Recap and Skip Credits prompts.
Credits that open Next Up are the exception; see [Playback](../playback/README.md).
On iOS, prompts stay hidden during loading and buffering.

The server's valid markers for the selected file are shown straight away while a lookup runs.
While the toggle is on, every streamed episode with season and episode numbers and a series TMDb or IMDb ID is looked up: TheIntroDB's markers take priority, IntroDB can fill any intro, credits or recap TheIntroDB lacks, and the server's markers fill only what neither has.
While it is off, no public lookup is made and only the server's markers are used.
Silo supplies the selected file's intro, credits and recap, Jellyfin its media segments and Emby its chapter markers.
Item-level markers from another edition and realtime server marker updates do not override this selection.
IntroDB uses the series IMDb ID; TheIntroDB prefers TMDb and falls back to IMDb.
Both use the season and episode number.
Requests run without media-server credentials or API keys and do not delay playback.
Public lookups cover episodes; online movies can still use their selected-file markers.
Offline playback makes no public lookup: a download uses the intro, credits and recap markers saved in its manifest.

See [marker timing](../playback/architecture.md#introdb-marker-timing) for ordering, caching, duration validation and cancellation.
Earlier IntroDB playback was verified on Silo-backed Apple TV; that does not establish device coverage of the TheIntroDB-first v4 lookups, recaps or every Emby route.
Jellyfin media-segment and Emby chapter markers haven't been checked against a live server.
Request and range checks live in [check-introdb-client.sh](../../scripts/ci/check-introdb-client.sh).

## Implementation references

- [Player engine core](player-engine.md): Lucid execution, output boundaries and audio/video support.
- [Playback architecture](../playback/architecture.md): engine ownership, lifecycle and source/session boundaries.
- [Playback guide](../playback/README.md): controls, IntroDB behaviour and validation.
- [PlayerViewModel](../../iosApp/iosApp/Screens/Player/PlayerViewModel.swift): shared playback state, with marker application in [PlayerViewModel+SkipMarkers](../../iosApp/iosApp/Screens/Player/PlayerViewModel+SkipMarkers.swift).
- [PlayerSettings](../../iosApp/iosApp/Screens/Player/PlayerSettings.swift): settings and the current Vivid IntroDB client.
- [Silo server core](silo.md): the Silo server connection.
- [Emby server core](emby.md): native integration and verification limits.
- [Jellyfin server core](jellyfin.md): native integration and verification limits.

## Mobile implementation

The iPhone/iPad shell shares the private iCloud account vault, first-run preparation, Home metadata caching, TMDb trailers and ratings, Seerr and IntroDB with TV.
The encrypted private iCloud vault syncs saved accounts, sessions, optional Vivid PINs, profile order, shared browsing/navigation/metadata preferences and the Seerr, MDBList and OpenSubtitles credentials Vivid manages.
Playback, subtitle and download preferences, downloaded media and metadata/artwork caches remain device-local.
Watched and resume state belongs to the connected media server.
When [Vivid syncs MDBList, Simkl or Trakt itself](../server-connections.md#trackers-vivid-syncs-itself), it sends completed or explicitly marked watches after the server confirms them and syncs watchlist changes both ways.
It doesn't import watched history or resume points.
When [Silo manages the connection](../server-connections.md#trackers-a-silo-server-syncs-itself), it keeps the credentials and uses the viewing profile's sync settings.
Search and Settings use full-screen slide-up pages with round close buttons.
Both retain portrait on iPhone and support portrait and landscape on iPad.
Movie, series and actor details open full-screen on iPhone and iPad, remaining above Search during playback, and movie/series Media Information uses separate aligned video/file and audio panels on mobile and TV.
See [mobile design and validation](../app-design.md#iphone-and-ipad-layout); shared code is not a claim of device or format parity.

[Documentation](../README.md)
