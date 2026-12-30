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

### Live's player

Live has one player for its preview and for full screen: one `PlayerView`, one `PlayerViewModel` and one engine surface.
`LivePlayerHost` puts it over the Live page, `LivePlayback` decides what it plays, and going between the two only moves the picture, with no load and no seek.
Apple TV lays the video out once at the size of the screen and scales it, because both places are 16:9.
Its preview never changes the TV's display mode: frame rate and range are matched once the picture has filled the screen.
Back on the remote while the picture grows turns it round: focus is between the page and the player then, so the host listens for it itself.
iPhone and iPad animate its frame, since their screens have other shapes.
Its frames are exact, and nothing in the picture may ignore the safe area: SwiftUI stretches a view that does as soon as it touches the safe area's edge, which a preview under the status bar does.
On iPhone the picture turns as it grows while the screen and the page stay upright, and the screen turns only once the picture covers it, without animation; going back it stands up first.
The page keeps its size and layout meanwhile, and the status bar changes only while the page is out of sight, because it moves the safe area on iPad.
At full screen it's the normal player with the normal controls, and VoiceOver reads only the player.
In the preview it has no controls, focus, gestures or keyboard shortcuts, and leaves the status bar, orientation, idle timer, theme music and Picture in Picture alone.

What follows a title comes from the channel through `PlayerProgramme` in place of the queue, Shuffle and the series order.
In the preview the next title follows by itself, whatever Auto-play says, and automatic skips wait for full screen.
Its artwork fades in over the last picture of the title before, which stays up until the fade is over.
At full screen the normal Next Up offers the channel's next title.
In both places the next title starts at once and from its beginning, so nothing waits and no opening is missed.
Files aren't as long as they're listed, so a channel left playing drifts from its timetable.
Its viewer is still with it, and the page offers Start Over rather than Back to Live; only pausing, rewinding, skipping ahead or starting over leaves the channel.
Running ahead is left alone.
A channel more than 15 minutes behind as a title ends moves to the title listed nearest to now, never the one that has just ended, and plays that from its beginning.
The pages describe what's really playing: `LivePlayback.airing` is that title at the times it's really on, and `asItAirs(_:on:)` puts it at the head of its channel's row, with the title after it starting when it can and the rest of the evening at its listed times.
A press on that channel opens full screen, and nothing starts a title again that has already ended there.
A title that can't play is reported to `LiveStore` and skipped, three times in a row at most; a server that can't be reached stops Live at once with its message.

Live plays only while its page is open.
Another tab, a page or a title's details over it, another player, and a change of server or profile all stop it.
Leaving the app ends a title that's playing in the preview, and coming back joins the channel where it has got to, or returns to the same place if the viewer had left the channel.
At full screen the normal player's rules apply, and a title that fell behind the timetable while Vivid was away is replaced by what's on now.
A call or lost headphones pause it as any other player, until the viewer presses Play.
Picture in Picture starts from full screen only, shows the page under it, and ends when Live stops.
Another video still in Picture in Picture ends when Live starts to play.

Live leaves no trace.
`PlayerViewModel.leavesNoTrace` is true for any player with a programme, so no recovery or reload can lose it.
Emby and Jellyfin only get pings and an end without a position, as for a cinema intro, and Silo is asked to keep nothing from the session (see [Silo](silo.md)).
Remembered cuts, detail pages, Home, device handoff, Prism and playback from a phone never hear of it, and an AirPlay receiver's session is started and reported the same way.
The one exception is a title that has really been watched: when at least half of it has played at full screen and it reaches its normal completion point, it's marked watched the normal way, trackers included.
Emby and Jellyfin still aren't told a position then, so going back in a finished title and leaving can't put it in Continue Watching.
Seconds played are counted, so skipping along the timeline or watching the same scene again doesn't add up to it.
Nor do seconds in Picture in Picture, beside Next Up or with Vivid in the background.
Each watched mark a server accepts, on Live or anywhere else in Vivid, is told through `watchedMarkDidChange` with the title, its server and its profile.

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
The encrypted private iCloud vault syncs saved accounts, sessions, optional Vivid PINs, profile order, shared browsing/navigation/metadata preferences, Emby and Jellyfin watchlists, Live's channels and the Seerr, MDBList and OpenSubtitles credentials Vivid manages.
[Series choices and the spoiler options](../server-connections.md#playback-choices-that-sync) sync in a record of their own.
Other playback and subtitle preferences, download preferences, downloaded media and metadata/artwork caches remain device-local.
Watched and resume state belongs to the connected media server.
When [Vivid syncs MDBList, Simkl or Trakt itself](../server-connections.md#trackers-vivid-syncs-itself), it sends completed or explicitly marked watches after the server confirms them and syncs watchlist changes both ways.
It doesn't import watched history or resume points.
When [Silo manages the connection](../server-connections.md#trackers-a-silo-server-syncs-itself), it keeps the credentials and uses the viewing profile's sync settings.
Search and Settings use full-screen slide-up pages with round close buttons.
Both retain portrait on iPhone and support portrait and landscape on iPad.
Movie, series and actor details open full-screen on iPhone and iPad, remaining above Search during playback, and movie/series Media Information uses separate aligned video/file and audio panels on mobile and TV.
See [mobile design and validation](../app-design.md#iphone-and-ipad-layout); shared code is not a claim of device or format parity.

[Documentation](../README.md)
