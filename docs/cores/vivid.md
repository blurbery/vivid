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

### Recordings from a live TV server

A finished recording on the viewer's [Dispatcharr server](../server-connections.md#recording-on-a-dispatcharr-server) plays in the ordinary player, as it's a file with an end.
It takes the road a download takes: `RecordingPlayback.Token` stands where a download's ID does, everything needed is known before it starts, and no playback session is opened anywhere.
`makeStreamRequest` asks `RecordingPlayback` first, so the recording's server gets its own key and no media server sign-in, and a session that names any other address gets nothing.
Progress goes to `LiveRecordingPlaces` on the device, and `isPlayingRecording` keeps it from the media server, Prism, detail page reloads and Now Playing's artwork lookup.

### Live TV's own player

A playlist's real channels don't use the player above.
They have their own in `iosApp/iosApp/Live/Player/`, on the same engine, so work on live TV can't reach films, episodes or Vivid's own channels.
`LiveBroadcastPlayer` owns a `VividPlaybackController` and never a `PlayerViewModel`, `LiveBroadcastPlayback` decides what plays and where, and `LiveBroadcastHost` goes round the Live page to show it.
`LiveBroadcastPlayback.showsGuide` puts the same picture in a smaller place at full screen, with the guide under it on [Apple TV](../apple-tv-browsing.md#live) and [iPhone and iPad](../app-design.md#the-guide-in-the-player-on-iphone-ipad-and-iphone-duo), and a channel chosen there goes to the same player.
Several channels at once, one large and up to three small or all the same size, are in [Multiview](../live-multiview.md); each has a `LiveBroadcastPlayer` of its own, and the rules below hold for every one of them unless that guide says otherwise.
The host is always there, because Vivid's own channels play inside it and playlists come and go with sync while they do.
Without a playlist it draws nothing and changes nothing on the page.

What the two share is the engine and what drives it, and views and helpers that take plain values.
The engine knows a broadcast by `LoadOptions.isLiveBroadcast`, which only `VividLoadSpec(broadcast:)` sets, and `LiveBroadcastEngine` holds the options it adds.
A test reads the engine's options back after a normal load and compares them with the values from before live TV.

Only one of Live's two players has the picture and sound.
Starting a playlist's channel stops Vivid's own, starting Vivid's own stops the playlist's, and so does a video starting anywhere.
Why a channel failed goes from the preview when another plays there or the page is left.

- **One connection.** Where an account allows one stream, or doesn't say, the next is asked for once the old one has finished closing and its server has had a quarter of a second to notice.
  It waits four seconds at most, so an old stream that takes longer can still be open when the next is asked for, and a server that turns that away is asked again.
  Where it allows more there's no wait.
  Of several quick presses only the last opens anything.
- **Two kinds of address.** A service offers a channel as one endless stream (`.ts`), as HLS (`.m3u8`), or both, and Lucid plays both itself.
  The endless stream goes first, because it opens sooner and the service stops counting it as it closes, where it goes on counting an HLS viewer for about ten seconds.
  On a real service on 1 January 2027, channels opened in about 7 seconds as HLS and 3 as one stream.
  HLS holds far more in hand, so a channel that keeps running dry moves to it.
  When a service turns away an HLS channel that's opening because the account is busy, the playlist's next channels start as endless streams, until the other kind proves better or Vivid closes.
  A channel that's missing or a fault on the server doesn't count.
- **HLS.** Lucid reads a playlist's address twice, which a strict service counts as two streams, so `LiveBroadcastAddress` follows the service's redirect first and hands Lucid the address it leads to.
  It reads the length of the pieces there too, and aims to start 12 seconds behind the newest one, and three pieces at the fewest, so that much is in hand from the first moments.
  A playlist that lists less than that gives less.
  FFmpeg skips a piece that is late or fails, which leaves a hole in the channel, so it's told to ask again for about eight seconds.
  The next piece is asked for while one downloads, over connections that stay open.
- **Running dry.** An endless stream arrives only as fast as it plays, so all it has in hand is what the server sends at once.
  After a stop Lucid gathers 2 seconds before it carries on, then 4, then 7.
  The third stop in two minutes moves the channel to its other address, once.
  If that plays for a minute without stopping, the playlist's other channels start with it until Vivid closes.
- **Drops.** An end or a stall is a lost stream, never the end of a title.
  It's opened again after 0.5, 1, 2, 4, 8 and 15 seconds, and 20 seconds that really played earn every try back, so a channel that keeps stalling runs out.
  Each try uses the playlist's login as it is then, so a password changed on another device is taken up.
  No new try is planned once 90 seconds have gone by, though one that's already waiting can run past that.
  A server that's busy is asked again for the same address, and one that refuses it outright for the other.
  While a channel opens, a fault on the server also moves to the other address, and so does a 401 or 403 once Vivid has asked under both of the player names it uses.
  An address with nothing there (404 or 410) isn't asked again until the viewer picks the channel afresh or chooses Retry.
  Then the preview empties with the reason, or full screen shows Retry and Back.
- **At live.** A channel plays as it's broadcast until the viewer pauses it or goes back on it.
  Coming back to Vivid after falling behind opens the stream again, and so does Play after a pause the viewer didn't make, such as a call's, even one that came while it opened, or the sleep timer's.
- **Paused.** The viewer's own pause holds the channel in memory, and Play carries on where it was.
  As the pause begins the room goes from 96 MiB to what a film may use on that device, measured then, and Apple TV's limit of a minute is lifted.
  A pause of under two seconds counts as none.
  Once the room has run out, or nothing more has come for 30 seconds, Apple TV may go to sleep.
  On a channel with no past, Play then shows what was held and joins live.
  On one with a past, the stream is let go after two minutes at the soonest, with its last picture left up, and Play asks for that moment of the past.
  A memory warning, or leaving the app without a Picture in Picture window, ends what's held: the engine throws its pictures away when Vivid leaves the screen.
  So does Control Centre on iPhone and iPad where a server says that parts of a channel can be asked for, as the engine asks it again on the way back.
- **The channel's past.** `LiveBroadcastFeed.reach` says how far back a service has a channel, and `archive` gives the addresses for a stretch of it.
  Nothing below runs for a channel with no past that nobody pauses.
  - **A place is a time on the clock** (`LivePlaceClock`): the minute asked for and what has played since.
    A stream's own length says nothing, so a skip, a drop, the end of a stretch and coming back to Vivid all ask again from that time.
  - **What's asked for** is from a whole minute to the programme's end and five minutes more, twelve hours at most.
    The seconds before the one wanted are skipped if they arrive within eight seconds.
  - **Never part of it.** `seekable=0` has FFmpeg take the stream for a pipe, as some services answer a byte range with the wrong bytes.
    The pieces of an HLS one need `http_seekable=0` as well, as FFmpeg opens them by a rule of its own.
  - **A jump** seeks in the engine only where `seekable-ranges` says it holds the place.
    A seek it doesn't hold never finishes and fails playback after 15 seconds, so after three the moment is asked for instead.
    Skips add up and go half a second after the last press.
    Jumps made while it's paused stay paused, however close together.
  - **Two minutes from now** is as close as a service is asked for.
    A skip on to anything nearer joins the channel at live, and a skip back to it goes two minutes back, unless it's held.
  - **When it fails** is `LiveArchiveTries`, apart from the rules for a live channel.
    400, 404, 410 or no answer tries the service's other forms of address.
    After those, a skip to the last ten minutes, or carrying on into them, joins the channel at live.
    Anything else says the programme isn't available any more, or for one that's still on, that it can be watched from the start once it has finished.
    458, 423 and 429 wait and ask again.
    401 and 403 mean the account, except within half an hour of the far end of what's kept.
    A drop opens it again from the place reached.
    Twenty seconds the viewer hadn't seen yet earn every try back, so a service that only ever sends a programme's first seconds isn't asked for them for ever.
- **For the controls.** `LiveBroadcastPlayer.standing` has the moment on the screen, now, what's held and how far back it goes, about once a second, and is nil on a channel with no past that's at live.
- **Whose channel.** The same number on another account is another channel.
  A channel remembers its account, so Retry and coming back to Live never open one from an account the playlist has moved to since.
- **Pausing.** Play/Pause works while a channel opens or reconnects.
  A pause by the viewer or the sleep timer holds while a channel is still opening and through every try, until somebody asks for it again.
  With Background Playback off, Vivid pauses a channel as it leaves the screen, and only that pause ends by itself on coming back: one made in the Picture in Picture window, by the sleep timer or by a call stays, even a call that came and went while the channel opened.
  A channel that doesn't play on while Vivid is away closes its stream, so the service stops counting it: on Apple TV always, and on iPhone and iPad with Background Playback off or while it's paused.
  Vivid asks the system for up to the closing time to finish that, and coming back joins the channel at live, or where it had got to.
  A channel still opening at full screen waits until the viewer is back, and one in a Picture in Picture window is paused when that window closes.
- **Names.** A refresh can give a channel another name, as playlists do with their event channels.
  The player and Now Playing take it within five seconds, on the same stream.
- **Match Content on Apple TV.** The engine's own matching stays off, and `LiveBroadcastDisplayPlan` decides.
  The TV is never asked for the preview, once when the picture has filled the screen, and back to 60 Hz before it shrinks to the page.
  Opening the guide or multiview from full screen leaves the TV as it is.
  The rate is the one measured from the decoded pictures, doubled for interlaced channels; the rate a stream claims only chooses between two close ones, such as 59.94 and 60.
  A rate no TV has a mode for changes nothing, and an HDR channel without a rate is matched for its range.
  Each change can black the screen out, so another format has to last five minutes before the TV is asked again, and an advert break doesn't count.
  Where the TV couldn't be asked, as with matching off in its settings, it's tried again every five seconds.
- **What it says it is.** `LiveBroadcastPills` shows the picture, frame rate, sound and any HDR range in small glass pills, from what's being decoded rather than the channel's name.
  The sound goes by the speakers the engine names, such as 5.1, and is a number of channels where they have no name.
  They're at the bottom left at full screen and come and go with the controls.
- **While it opens.** `LiveBroadcastPlayback.state` is `opening` and nothing covers the preview's slot until there's a picture, so the page can show the channel's logo there.
- **Memory.** At live Lucid holds at most 96 MiB ahead of the picture and nothing behind it, so a memory warning has nothing to cut.
  A channel with a past also holds up to 64 MiB behind it, as its service hasn't got the last minutes yet.
  A past programme has the room a film has.
- **The address is a password.** A stream's address holds the account's login.
  Vivid's own log lines, errors, statistics and Now Playing never carry it, and it isn't asked for with `URLSession`, whose system log lines do.

Now Playing and the Picture in Picture window show a past programme's time reached and length, and take skips.
At live they're as they were.

The controls leave out speed, quality, chapters, songs and Auto-play Next, and show the channel over what's on now.
On iPhone and iPad a channel with a past also has a line, a skip either side of Play and its Past Programmes, and any channel that's behind live says how far and offers Back to Live.
`LiveBehindText` decides what's said, and `LiveBroadcastTimeline` is a line of its own, as the film player's is built on `PlayerViewModel`.
It asks for a moment with `jump(to:)` only when the finger lifts, and keeps the programme it began on, which can end meanwhile.
A drag the system interrupts asks for nothing.
A channel with no past that nobody pauses has none of these, and nothing in its controls keeps time.
[The app's design](../app-design.md#playlists-on-iphone-ipad-and-iphone-duo) describes them.
An AirPlay receiver isn't offered the video, as reading it itself would be a second connection; sound and screen mirroring go through the system and are left alone.
No server is told what was watched, and no history, resume point or watched mark is kept.
Three things are: Aspect is the player's own setting, so changing it here changes it for films too; which kind of address has played better is remembered for each playlist until Vivid closes; and Vivid's playback diagnostics describe the latest channel's format as they do any video's, without its address.

These rules are covered by automated tests on the engine with a loopback server, and 1080p, 1080i, 720p50 and HEVC were played from a stand-in Xtream server on the iPhone and Apple TV simulators.
blurbery has also played channels from a real service on an iPhone Duo and an Apple TV.
Picture in Picture from the preview, and a stream that drops, haven't been checked on a physical device.
Neither have long pauses, the last picture of a paused channel, or a real service's past.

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
