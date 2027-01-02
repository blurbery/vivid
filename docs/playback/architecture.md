<p align="center">
  <img src="../branding/vivid-mark-silver.png" width="96" height="96" alt="Vivid silver logo">
</p>
<p align="center"><strong>Vivid</strong></p>
<h1 align="center">Playback Architecture</h1>
<p align="center">Engine ownership, server sessions and media state.</p>
<p align="center"><a href="../../README.md">Home</a> · <a href="../README.md">Documentation</a> · <a href="../../CONTRIBUTING.md">Contributing</a> · <a href="https://github.com/blurbery/vivid/releases">Releases</a></p>

---

How the [Vivid player core](../cores/vivid.md), Lucid Engine and each server core share playback responsibilities.
The [Silo server core](../cores/silo.md), [Emby server core](../cores/emby.md) and [Jellyfin server core](../cores/jellyfin.md) are implemented as separate provider integrations.

## Ownership

<table width="100%">
  <thead>
    <tr><th align="left">Owner</th><th align="left" width="10000">Responsibilities</th></tr>
  </thead>
  <tbody>
    <tr><td>Vivid</td><td>Controls, queues, resume/Next Up, selection preferences, downloads, server sessions, progress, local player stats and presentation</td></tr>
    <tr><td>Lucid Engine (iOS and tvOS)</td><td>Source reads, probing, demux/decode, media routing, buffers, track extraction, seek execution and media presentation</td></tr>
    <tr><td>Server adapter</td><td>Provider authentication, playback-plan negotiation, source headers, renewal, realtime commands and progress reporting</td></tr>
  </tbody>
</table>

Library playback uses Vivid’s existing playback controller.
Lucid Engine opens sources through its media core, with compressed AC-3/E-AC-3 output through Apple’s resource loader and decoded PCM through sample-buffer audio.
No loopback HLS producer or second reservoir sits in front of it. iPhone/iPad use the same Lucid Engine adapter.

The existing adapter implements Silo's Protocol V3.
That is a provider contract, not Vivid's universal server API.
A new provider should map its own session and source information into the player inputs without pretending to speak Protocol V3.

## Apple TV pipeline

Lucid Engine’s `VividMPVPlayer` adapter maps playback state, resume, tracks, subtitles and the existing SwiftUI surface onto the media core.
The Apple bridge respects Match Content.
`PlaybackTrialTrace` records source-free timing events and numeric audio and buffer diagnostics.
See the [Lucid Engine guide](../cores/player-engine.md) for the output architecture and device checks.

Lucid Engine sizes its packet cache for each device, so a skip back plays from memory; on Apple TV it also reads at most 60 seconds ahead (see [Buffering and quality](../cores/player-engine.md#buffering-and-quality)).
Credential updates use Vivid’s existing reload boundary.

## iPhone and iPad pipeline

The iOS target uses the same pinned media package and Lucid Engine adapter as tvOS.
It exposes the sample-buffer layer through the existing PiP coordinator, forwards PiP compositing state and honours the background-playback preference.
While Picture in Picture shows the software sample-buffer picture, the coordinator tells its window to read the play state and duration again whenever the engine's play state or duration changes, so its play and pause button matches the player.
It does this on the next main-actor turn, once the change has landed.
A native player's window follows the player itself and is unchanged.
The controller sends a Picture in Picture skip to the current player with the load epoch and the interval.
The player drops a stale skip and sends a current one through `commitSeek` on the source timeline, including while a [media services rebuild](../cores/player-engine.md#after-a-media-services-reset) waits for the full-screen player to return.
The iOS bridge retains its media-time presentation path; the tvOS host-clock presentation configuration remains platform-specific.

Credential changes use Vivid’s reload boundary on both platforms.

## Playback queue

Each selection has its own ID, even if the same title and edition appear twice.
The detail sheet hands a reservation to the matching player presentation.
During playback, Play Now and the Next Up countdown share the same reservation check and fresh load path.
The player removes the selection only after playback starts and any pending Silo transition commits.
A failure releases the reservation so Retry can use the same selection.
An account, server or profile change invalidates pending selections before the next viewer can use them.
The queue uses the server user and viewing profile, so saving the same account locally after sign-in leaves its queue intact.
Search checks the root router’s sign-in state and presents the player through its own router.
A SharePlay load releases any pending local selection, even when the group starts the same title.
A failed Silo route replacement releases the reservation on terminal failure, and Retry uses the queued title’s own resume point.

A [Live channel](../cores/vivid.md#lives-player) takes the place of the queue, Shuffle and the series order: `PlayerProgramme` tells the same player what follows, and the queue waits.

## Loads and lifecycle

A streamed start from a Home card begins where the server's fresh answer for the item says, even when the card shows an older or newer position.
That includes a finished title, or one put back to the start, whose answer carries a position of zero or none.
The card's position is only used when the answer carries no progress at all, and it stays that fallback when the load request is repeated before the title has played.
The first frame clears it.
Silo leaves progress out both when it has none and when it couldn't read it, so a title marked unwatched on another device can still start from the card's position until Home refreshes.
An explicit position (Resume on a detail page, a handoff, a recovery or a seek reload) and Start Over still win, and downloads use the position saved on the device.

A time-limited movie or episode from Choose for me carries its content ID, file ID and maximum duration to playback.
Prism keeps the limit when it reloads the same title and clears it when the group changes titles.
Prism leaves the current stream playing and declines version switches for a time-limited pick because the limit pins one file.
If a group pins another cut of that title, Prism leaves the group before replacing the local stream.
Picture in Picture restores the session only into the cover created for that restore, even when a new Play targets the same title.
After a long time away, or any with Always Ask Who's Watching on, the restored cover can open [over Who's watching](../server-connections.md#returning-to-an-open-video) instead of the page it came from.
A newer Play ends the superseded session and completes the pending restore request.
The player checks the file against fresh watch metadata before opening a stream.
If the file has disappeared, its duration is unknown or it runs too long, playback fails instead of substituting a different cut.
On Silo the limit also applies to the file the server selects for the initial plan, a replacement plan or an AirPlay receiver.
Vivid retires a rejected allocation before it can play.
If a quality or audio change returns a different file in a separate session, Vivid refuses the change and keeps playing only while the original session, plan and engine load are still active.
A paused stream can continue, but an engine failure during the request goes through terminal playback handling so the viewer can retry.
A failed recovery or a replacement that reuses the same session cannot rely on the old stream.
Normal detail-page starts keep their existing file fallback.

Final playback teardown releases shared audio only when that controller actually started an engine load.
Discarded, unused SwiftUI player models and repeated stops cannot deactivate another player’s audio session or reset its display criteria.
Replacement loads retain that ownership until the real final stop.
Theme music's use of the same session is described in [the player engine guide](../cores/player-engine.md).

- Keep one clear owner for the engine and its observations.
- Generation-fence loads, session staging, callbacks and recovery.
  A cancelled or replaced load must not publish into a newer item.
- Keep session/progress identity aligned with the committed source.
  Stop stale staged sessions on failure or supersession.
- Map server, source and presentation positions through the existing timeline mapper.
  Do not treat them as interchangeable seconds.
- Renew or replan through the current session bridge and load-spec path.
  Cancellation is not a playback failure; rate limiting must not trigger an immediate retry loop.
  A retryable audio session refusal (for example while a new output route settles after an HDMI, eARC, soundbar or headphone switch) is retried briefly on the same load; a permanent refusal (bad parameters, a missing entitlement or an incompatible category) fails at once.
  Either way the failure goes through that load's existing failure handling (the Next Up surface for autoplay loads, or the Retry screen for any other, recovery included) and, like rate limiting, never steps the V3 route down to a remux or transcode.
- Preserve pause intent, resume position, seek completion and exactly-once end/episode-handover work across recovery.

The following episode, the On Deck items and the series or movie's logo and background that Next Up loads are fetched once the current item shows its first picture, not while its stream is opening.
The logo and background come from one catalogue item request, kept for the next episode of the same series; if it fails, as it does offline, Next Up shows the name as text.
On Deck reuses cached Home rows when available and otherwise requests Home once.
It takes horizontal artwork from cached episode stills, the Home rows or cached details, without fetching individual titles.
A non-empty list still lets a film show Next Up before the end and supplies the last fallback background.
Neither Apple TV nor iPhone and iPad currently shows an On Deck shelf.

Unexpected or uncertain end-of-stream events must not open Next Up or mark the item completed.
A terminal event needs finite, positive source timing within eight seconds of the known duration.
Earlier endings and missing timing use the current item's existing recovery/error path.
Playback errors never become successful completion merely because they occur near the end.
Intentional credits skips to the duration still complete normally, except on credits that open Next Up (an episode with another one after it whose credits marker runs to the end of the file; [Playback](README.md) has the conditions): there Skip Credits opens Next Up and playback continues, and automatic skipping leaves them alone.
Recovery and buffering must not advance the automatic Next Up presentation.
Pausing, scrubbing, seeking, quality changes and terminal errors also suspend automatic advancement.
An EOF property is confirmed after 250 ms so a queued engine error can cancel it; replacement loads, seeks and withdrawn EOF signals invalidate that confirmation.
The retained source remains available for rewinding from terminal Next Up, and a local rewind re-arms its next end notification.
A rewind clears a Play left at the end even when a reset means reopening the engine.
A Play made with the seek, including Keep Watching, still applies to the target.
Fresh and provisional loads keep ownership of their failures.
Premature EOF during a load is retained until that owner settles, scoped to the same episode and discarded on a new seek or load.
A rejected recovery presents the existing Retry surface.
So does one that fails or passes its time limit: a session renewal, or the load that takes a title back from AirPlay.
By then the old engine has gone, so Retry is the way back, and it resumes where playback was.
Offline failures retain their existing Retry behaviour.
Retry on a title that has played resumes where it stopped.
Before its first picture, Retry repeats the original request: its own resume position, a start from the beginning, or no position at all, so the place saved on the server or with the download applies.
That request holds through Silo's plan and any recovery made before the first picture.
A seek made while the title was still opening replaces it, a start from the beginning included.
Retry never uses the player's clock then, because it can read zero or still belong to the previous title.

When a load or replan fails for a reason other than playback itself, such as a server that can't be reached, the Retry screen and the Next Up notice use the app's ordinary error wording (`ErrorState`), through `PlaybackFailureText.describe`.
A reason the server gives for refusing, such as a stream limit, shows in its own words unless it contains an address.
The system's own error text never shows, because it can include the server's address.
Diagnostics still read a short English reason.
In the unified log, a failed request carries its status, reason code or error domain and code, and a playback failure can keep its message when that names no address.
An Emby, Jellyfin or other stream opened straight from a URL that ends early is opened again first, as described under [Dropped connections](#dropped-connections).

Focused handler tests cover these boundaries with instrumented recovery calls.
They do not simulate real HTTP/HLS outages, server restarts or native output.
The EOF confirmation window is bounded; an error arriving after completion or a truncated source reporting a plausible near-end duration remains ambiguous.

### Dropped connections

Lucid's own HTTP reader serves plain-HTTP servers on the network, server HLS, transcodes and Emby or Jellyfin sources marked as live or still recording; Vivid's managed reader (direct play from Silo, Emby and Jellyfin over HTTPS, and Silo's direct path) and downloads don't use it.
For a file exactly as the server stores it when Lucid's reader serves it (from a plain-HTTP server, or with the managed reader turned off), it gives a connect or read 30 seconds to stall before it counts as failed (`network-timeout`), instead of mpv's default of a minute, so a connection that dies silently, as on a hand-over from Wi-Fi to cellular, is noticed sooner.
The 30-second timeout also applies to growing Emby and Jellyfin direct-play sources with `Static=true`.
Server HLS keeps the minute because a transcoder can take a long time to produce a segment after a start or seek, and FFmpeg's HLS demuxer skips a segment whose open times out rather than failing.
FFmpeg reconnects a response of known length that drops mid-read at the first byte not yet read, straight away and then after 1, 3 and 7 seconds (`reconnect=1,reconnect_delay_max=7`).
mpv's file reader already sets that for every file it opens, so direct play always had it; FFmpeg's HLS demuxer opens server HLS without mpv's file defaults, and `VividMPVNetwork` adds the same values through `stream-lavf-o`, which reaches the playlist and its kept-alive segment connections.
A piped stream is never reconnected that way, because it would restart from its first byte, and a source that can't be opened still fails at once.
Silo's direct path doesn't get the added reconnect option, so its server HLS reconnects as before and a lost path still goes straight to a replan.
On the direct path, an original file gets the 30-second timeout only when Lucid serves it.
Vivid's managed reader normally serves it and allows 45 seconds without progress while Lucid waits for bytes, not counting time the system has Vivid suspended.

When the reader gives up, mpv ends the stream early; it never reports a lost connection as a typed error.
An Emby, Jellyfin or other URL stream is then opened again with the same URL, headers and server session at the playback position, with the tracks that were playing (`PlayerViewModel+StreamReopen.swift`).
A direct-play file resumes with a ranged request, and a server transcode's HLS playlist is reached segment by segment, as a seek does; the server is asked for nothing.
While the device has no network path at all, the reopen waits up to 30 seconds for one, so a brief Wi-Fi drop or a hand-over to cellular can resume instead of failing; that wait comes after Lucid has played what it had cached and its own reconnects have given up.
If the server is now reached at another address, as when a server with a home and a remote address is left behind on Wi-Fi, the kept stream would name the old one, so a new session is started at the playback position instead.
The address is checked again when a reopen fails, because the route check can still be running when the device comes back online, and a new session at the new address then takes the place of Retry.
Otherwise the reopen is a single attempt: a server that is still refusing connections, or a path that drops packets silently until the reader's timeout, ends at Retry.
One reopen runs at a time, and another needs 30 seconds of steady playback since the last, so a long film recovers each separate drop while a stream that fails again straight away ends at Retry rather than looping.
A reopen that doesn't play within 12 seconds of opening ends at Retry with the original failure, unless the server has moved to another address, as above.
Lucid's own HTTP reader still reports an open failure without its HTTP status.
The managed reader preserves HTTP 404 from the session's media URL as `sourceRefused` when opening the file or reading a required range, including a reconnect.
For an active Emby or Jellyfin session, that failure during playback or a reopen lets Vivid renew the session at the current position.
A 404 from a redirect destination, sidecar or playlist segment cannot trigger that renewal.
Silo keeps its own route recovery.
Vivid only joins a range fetched ahead if its [final URL and strong ETag match the opening response](../cores/player-engine.md#buffering-and-quality).
A typed connection error, which no source reports today, takes the same reopen with its own allowance (`transientRecoveryBudget`), which also comes back after 30 seconds of steady playback rather than once per load.

A Silo plan that ends early reopens its route as before (a progressive remux is re-anchored instead, and the direct path replans), and server HLS now reopens too.
It used to go straight to a replan, which could step down to a lower route, because of an exclusion left from when AVPlayer played server HLS; Lucid now reads HLS itself and reaches the position again segment by segment.
A reopen that fails still takes the replan, up to 12 seconds later than before, when Silo's transcoder has really stopped.

Automated tests cover these decisions with a stand-in for the engine (`DirectStreamReopenTests`, `StreamRecoveryOptionsTests` and the playback-end tests), and `LucidReconnectTests` plays a file through Lucid from a loopback server that drops the connection three times, which Lucid resumes each time.
The reconnect for server HLS, the 30-second timeout for stored files, a real Wi-Fi drop, a cellular hand-over and a server restart haven't been checked on a device or against a live Emby or Jellyfin server.

### Playback handoff

Both platforms use the same foreground exchange.
Home checks for offers every eight seconds while visible.
A receiver claims the offer with a private CloudKit change tag and a random identifier.
The sender checks the load epoch and refreshes the source position before authorising a start.
The receiver requests fresh playback metadata with its own credentials and requires a unique file match, including the original Emby or Jellyfin source identifier.
Prism title matching and ordinary version fallback are unsuitable for an exact edition.

The receiver waits for advancing source time near the requested position on the established load, including Silo first-frame commit.
It holds progress reports until it accepts the transfer, including Silo credential renewals that call the progress endpoint.
Before publishing the commit, the sender blocks new progress reports and waits for both completion tasks and pending server writes.
A lost response triggers a read of the same request and receiver IDs.
While the result is unknown, the original load can keep playing but cannot report progress.
Vivid retries the read with increasing delays of up to ten seconds while that load remains open.
Only a confirmed cancellation permits the original load to resume reporting.
The sender proposes the transfer after the receiver reports advancing playback.
Only the receiver can accept that proposal by clearing its snapshot with the matching change tag.
The sender waits for that acceptance before retiring without a final position.
If acceptance never arrives, the sender tries to cancel the proposal after the ten-second collection window.
A cancellation and an acceptance cannot both win the same change tag.
If the record still shows the pending acknowledgement, the sender tries to cancel it with the same change tag.
A new offer carries up to 32 previous outcomes with random request and receiver IDs so a delayed reply can still be resolved.
The receiving device can offer playback back immediately.
An Emby session that already started sends a stop with the failed flag and no position, and releases its encoder if it was transcoding.
A failed receiver releases its own session without writing a competing position.
CloudKit and the media server do not share a transaction, so connectivity loss during final confirmation needs live testing.

## Apple TV presentation

The tvOS Next Up preview is 960 × 540 points, keeping its 16:9 ratio and the existing metadata and action positions.
A 10-point gap separates the preview from its metadata.
It resizes the same persistent player surface through the existing preview anchor; episode loading, first-frame gating and transport commands are unchanged.

The same Vivid surface remains mounted as playback moves between full screen and Next Up preview geometry.
Next Up owns only the preview bounds and action layout; it must never create a second player or restart the current item.
The preview slot is a transparent button under the surface, so a tap (or Select on Apple TV) goes back to the episode; the surface takes no touches or focus itself, and the slot reports its focus with its bounds so the surface can draw the focus ring.
Its top-right preview and bottom-left actions are constrained to the actual viewport.
The countdown and Play Now depend on an available next episode; absence of a next episode must show an explicit end/error state instead.

Vivid’s custom timeline drives Lucid on both platforms.
On Apple TV, a round subtitle shortcut immediately left of the sliders control opens a glass subtitle selection menu, with Off, embedded tracks and OpenSubtitles search.
Subtitle pickers on both platforms omit settings shortcuts; Settings → Subtitles owns language, behaviour and appearance preferences.
The sliders control opens the remaining tabs in a Home-style glass bar.
Closing either presentation restores focus to its shortcut.
The HUD panel is capped at 300 points high, with three-column information and stats layouts; long descriptions, chapters and track lists remain scrollable.
Loading dots are decorative and non-focusable, use a bounded animation cadence, and respect Reduce Motion.
Lucid Engine presents video through `VividMPVHostView`, wrapped by `VividMPVSurface` for SwiftUI.
The same persistent surface survives episode handoff while Vivid retains its own controls.
The Info tab's Stream badges show the selected file's resolution, its dynamic range (DV with the Dolby Vision profile, such as DV P5, DV P7 or DV P8.1, then HDR10+, HDR10, HLG, or HDR when the type isn't known, and nothing for SDR), its video codec and the codec of the audio track that's playing, which matches the Audio row and changes when you switch tracks.
Until the engine reports the playing track, the file's main audio codec is shown.
On a packaged Silo plan the Audio row is the file's catalogue track (see the [Silo server core](../cores/silo.md#shared-player-boundary)), so the badge shows the source track's codec, not the one Silo converted it to.
Profile 7 shows as DV P7 even though Vivid plays it as 8.1 on a Dolby Vision display and as its HDR10 base layer on other displays; the stats show the actual output.
The detail pages (one badge on Apple TV, the hero chip and Video range fact on iPhone and iPad) and the version pickers use the same dynamic-range label.
Catalogue summaries carry no video-track details, and a downloaded HDR file still shows HDR. iPhone and iPad have no Info panel badges.

## Mobile presentation

iPhone catalogue details open full-screen using the native interactive zoom transition from the tapped card.
Pulling down can shrink and move the page, cancel back to full-screen, or dismiss towards its original card.
The source identity belongs to that presentation and survives actor, episode and playback navigation; later deep links do not reuse it.
The existing detail content, artwork, scroll-driven glass and X control remain, with controls inside the top safe area.
The glass title background extends behind the status bar to the top screen edge; detail scroll views hide the native top scroll-edge effect so it does not add a separate blur strip.
Actor pages occupy the same full-screen navigation stack and show Back to return to the detail; pulling down scrolls without navigating back.
Search uses the same presentation.
On iPhone, three-column library, Search, Watchlist and Favourites grids fill the available cell width rather than capping posters at 120 points; poster proportions and existing margins stay unchanged. iPad retains its full-screen presentation and source-aware horizontal browsing.
Rotation after playback, interrupted dismissals and source-card restoration still require device verification because earlier iOS 26 pushed zoom transitions had geometry and disappearing-source regressions.

Settings only allows the outer pull-to-close gesture while its overview is visible; submenu navigation keeps its own back behaviour.
Routine iCloud saved-account imports preserve the current iOS screen tree, so metadata refreshes cannot discard Settings or playback.
Active-account changes, deletion and session invalidation still reset that tree.
On iOS, intro, recap and credits skip buttons stay hidden while playback is loading or buffering.
The mobile shell shares account restoration, IntroDB, TMDb and Seerr stores with tvOS.
Home’s metadata fetch writes the same per-server/profile disk cache used by Settings → Home → Home Cache.
Movie and series detail artwork stays attached to the card edge during scrolling; Home retains its separate parallax and fade-to-black treatment.

On iPhone and iPad, pulling down to refresh uniformly zooms the complete spotlight artwork background and keeps its top attached to the scroll viewport.
The stretch measures against the fixed parent viewport, including the top safe area.
The artwork follows the pull distance back to zero without scaling the title or controls.

Home and Calendar use the same pull-to-refresh gesture on iPhone and iPad.
At 90 points, a centred glass pill shows four white dots and supported devices give a selection tick.
Releasing at or beyond that threshold starts one refresh with a medium impact.
Pulling back below it before release hides the pill without refreshing.
VoiceOver’s Refresh action starts the same refresh directly.
While the page remains active, the pill stays visible until the request finishes and at least 1.5 seconds have passed since it started.
Home keeps the pill visible even if the refresh removes the last row and replaces the scroll view with an empty page.
Changing Calendar pages, Trending filters or profiles dismisses the previous refresh indicator.
Calendar refreshes the selected page and hides its full-page loading dots while the pill is visible.
Neither page attaches the native refresh control, whose active inset can clip Home’s poster at the status bar.
Background refreshes trigger no haptics.

Mobile controls remain Vivid-owned.
Quality, Audio, Subtitles, Song, Chapters and More use scrollable anchored popovers.
More holds Speed, Queue, Sleep Timer, Continue on another device, Watch with Prism and Stats, and the Subtitles popover holds Subtitle Delay while a subtitle is on; see [iPhone and iPad controls](README.md#iphone-and-ipad-controls).
An open popover pins the controls; their presentation host remains mounted during buffering and quality reloads so taps, scrolling and sheets retain a live owner.
Rotate, Lock, PiP and AirPlay each keep a round glass button; the iPhone Duo has no Rotate button.
On the iPhone Duo's cover screen the controls layer, the Skip Intro and Skip Credits buttons and the loading dots run under the side status strip; the top row always stays beside the strip, and the bottom rows do when the camera is at their end of it; see [iPhone Duo](../app-design.md#iphone-duo).
The transport buttons sit at the centre of the player.
Their tap targets are 80-point squares that meet edge to edge around the 44-point circles, so a tap that just misses a circle presses it rather than landing on the background.
Visible controls remain mounted during seeking and buffering; each transport tap restarts a five-second auto-hide timer, and tapping the surrounding picture dismisses them.
On iPhone and iPad the timer doesn't start while VoiceOver or Switch Control is running; see [iPhone and iPad controls](README.md#iphone-and-ipad-controls).
Open menus and sheets suspend auto-hide. iOS Skip Intro and Skip Credits use the same translucent Liquid Glass as other player buttons and retain a fixed gap above the measured bottom control stack when controls hide.
The mobile Next Up layout preserves the player surface.
On iPhone the Next Up preview keeps a fixed size of up to 220 points wide in landscape and 260 in portrait.
So does a small iPad Split View or Stage Manager window, when the Next Up area is under 500 points on its shorter side.
That area is what's left of the window after 20-point side margins, the space kept clear for the rotation buttons at the top and the vertical padding, so a landscape window needs to be roughly 600 points tall for the preview to grow.
On iPad (when that area is at least 500 points on its shorter side) and on both iPhone Duo screens it grows with the screen instead, to the largest 16:9 size that clears the action panel, beside or above it, up to 70% of the width in landscape and the full width in portrait.
Half folded on the iPhone Duo, Next Up doesn't shrink the video: it keeps filling the top half, as it does while playing, and a tap there goes back to the episode, with the panel below the crease.
Playback failures and retry actions use the shared dark glass design on mobile and Apple TV.
See [App Design](../app-design.md#iphone-and-ipad-layout) for navigation and verification.

## Account storage and sync

Local account metadata lives in Vivid defaults and session/PIN material lives in Vivid’s Keychain audience.
`VividCloudAccountSync` merges those records through encrypted CloudKit fields in the user’s private `iCloud.com.blurbery.vivid` container.
It fetches before writing, retries record-change conflicts and applies deletion tombstones before local snapshots.
A tombstoned server/user identity can return only after an explicit later authentication.
The encrypted private iCloud vault syncs saved accounts, sessions, optional Vivid PINs, profile order, shared browsing/navigation/metadata preferences and the Seerr, MDBList and OpenSubtitles credentials Vivid manages.
The audio, subtitles and speed remembered for each series and the spoiler options sync in [a record of their own](../server-connections.md#playback-choices-that-sync) through `ChoicesCloudSync`.
Other playback and subtitle preferences, download preferences, downloaded media and metadata/artwork caches remain device-local.
Watched and resume state belongs to the connected media server.
When [Vivid syncs MDBList, Simkl or Trakt itself](../server-connections.md#trackers-vivid-syncs-itself), it sends completed or explicitly marked watches after the server confirms them and syncs watchlist changes both ways.
It doesn't import watched history or resume points.
When [Silo manages the connection](../server-connections.md#trackers-a-silo-server-syncs-itself), it keeps the credentials and uses the viewing profile's sync settings.

Fresh-install detection uses an app-container marker.
A missing marker clears the local Vivid Keychain audience before cloud restoration only when the settings and the settings file on disk both show no earlier install; an upgrade seeds the marker without clearing the current session.
Settings that are on disk but don't load clear nothing and [stop launch with an alert](../server-connections.md).
Account sync is best effort when iCloud is unavailable and must not block a working local account.

## Tracks, subtitles and previews

Use the engine’s actual track identities.
A dense server ordinal is not necessarily an engine stream ID; stream zero remains valid.
Initial selection uses existing provider metadata to prefer a compatible same-language audio alternative while preserving explicit manual choices.
`VividInitialAudioPreference` is the one rule: the session bridge applies it before every start, the detail pages show its result through `DetailPlaybackFormatting.resolvedAudioOrdinal`, Continue Watching badges on Apple TV use it, and offline playback applies it to the downloaded file's own tracks.
None of them reads a server's `effective_audio_track_index` or remembered audio prefs, and nothing writes `/api/v1/audio-prefs`.
A pick in the player, or one made on the detail page, sets `viewingAudioLanguage`, which next episodes in the same viewing prefer when they carry that language.
For a download, the detail page passes the audio ordinal only for the original file.
The offline builder checks the saved quality, file ID and track list and reports the accepted pick separately from any automatic match.
The player clears a rejected pick before opening the file so it cannot override the engine's selection, set the next episode's language or return on Retry.
For original-file and offline sources, the platform engine resolves the ordinal against the audio inventory from its first demux open.
An explicit source stream ID takes precedence.
This path must not introduce a preliminary probe or second source open.
See [audio selection](README.md#audio-selection-and-startup) for the policy and its limits.

Chapters and embedded subtitle tracks come only from the engine’s media inventory, without server chapter fallbacks.
The one exception is a Silo stream that carries no subtitle streams, described with the Silo files below.
Physical iPhones and iPads running Lucid advertise its original-file pipeline, including client-managed dynamic range and audio selection, so compatible MKV sources need not be remuxed just to normalise their container.
Inventory notifications are delivered after the engine stores the updated lists, so menus read the latest chapters and tracks.
Selection and disabling happen locally without a Silo replan.
Both detail and player controls are labelled Subtitles on iOS and tvOS.
They share Lucid’s embedded-track projection, ordering and OpenSubtitles access.
Language, behaviour and appearance preferences live in Settings → Subtitles.
`PlayerViewModel.settingsSubtitlePrefs` turns them (or the device's caption settings) into the automatic pick's inputs for every server; the player resolves them against the tracks it plays and the detail pages, through `DetailPlaybackFormatting.automaticSubtitleLabel`, against the catalogue's tracks (and on Silo the subtitles it stores, below) with the audio `VividInitialAudioPreference` will start.
Neither reads a server's `effective_subtitle_*` values or remembered subtitle prefs, and the detail page never sends a remembered track or Off to the player as a choice.

The detail menu reuses a five-minute, account/content/file-scoped runtime inventory or opens a bounded metadata-only Lucid reader for the selected file.
The player records that inventory only while it plays the stored file (a download, Emby or Jellyfin direct play, or Silo's `original_http`): a server stream lists none of the file's subtitle streams, and keeping its empty list would hide them from the detail menu for five minutes.
For Silo, Emby and Jellyfin it also lists the selected file's external text subtitles from the catalogue, using the same sidecar IDs the player uses: the server stream index for Emby and Jellyfin, and for Silo the position among the file's external files.
Silo's plan numbers external files first in its combined index, so that position is the combined index; before applying a Silo detail choice, Vivid checks that the plan lists external files first, with the same count, and the same language, format and name at that position, and otherwise skips it.
A choice that passes selects the same file locally when playback starts.
If reading the file's embedded subtitles fails, the server rows still appear beside the retry action.
This reader has no audio or video output, submits no viewing progress and closes its temporary session after inspection or cancellation.
Catalogue subtitle rows are never used as a fallback for embedded tracks.
In the player, Emby and Jellyfin sessions also mount the server's text subtitle files (and text streams while transcoding) as external tracks in the sidecar ID space, keyed by the server stream index so a pick survives quality changes.
They render through Vivid's overlay, or natively for ASS and SSA (on iOS a chosen text file is also drawn natively while Picture in Picture runs, as below), and are fetched with the session's request headers without following redirects.
A transcode can't carry the file's bitmap tracks (PGS, VobSub and DVB, embedded or beside the media), so the player lists them after its own tracks as burn-in rows, in the same sidecar ID space keyed by server stream index and with no FFmpeg index, and keeps them out of the detail menu's runtime inventory.
Choosing one reloads at the current position like a quality change, carrying the stream index as the load's subtitle pick, so seek reloads, retries, renewals and quality changes carry it too.
For a pick that names one of the file's bitmap tracks, the bridge sends PlaybackInfo as usual and, only when that answer is a transcode, asks once more with `SubtitleStreamIndex` set.
It plays the second answer only when its `TranscodingUrl` names the same stream with `SubtitleMethod=Encode` (or, with no method in the URL, the subtitle's `DeliveryMethod` is `Encode`), and otherwise the first answer, without subtitles.
A direct play never asks: Lucid draws these tracks itself, and the server would otherwise transcode just for a subtitle it can't embed.
Silo plans and their subtitle intent are not involved.
`PlaybackConversionReason` turns a server's reason for converting into the Reason row in Stats, from a fixed list of codes.
Silo's comes from the plan's `decision_reason`, and Emby's and Jellyfin's from the `TranscodeReasons` in the first PlaybackInfo answer, together with the size and bitrate Vivid asked for.
A code outside the list, or one that covers several causes (`container_normalization`, `copy_routes_exhausted`, `DirectPlayError`), gives no reason by itself, though what Vivid asked for still can: a smaller picture is Selected quality.
The player reads the reason from what the current load was opened with, so a plan that's still loading, or was rolled back, never shows.
The burned-in row stays selected while the engine shows nothing; choosing any other track, Off or an OpenSubtitles file reloads without it, and cycling or toggling subtitles skips burn-in rows.
A burn-in the server answers without confirming, or a burned-in stream that fails to open for a reason that points at the transcode (which reloads once without it instead of ending playback), drops that row until another item plays and shows a notice.
A burn-in request that fails (a dropped connection, a timeout or an HTTP error) plays without it and shows a notice, but the row stays so it can be chosen again, and an open failure caused by the connection (any URL loading error), sign-in, a timeout, rate limiting or the audio session takes the usual failure path without counting against the track.
Lucid reports a stream that won't open without saying why, so a connection drop at that moment still counts against the burned-in track.
Text tracks come first, so Auto prefers a text track to a bitmap one of the same kind.
Auto leaves burn-in rows alone while the transcode only repackages the video: a source whose codec the transcode URL's `VideoCodec` list names (H.264 when it names none), whose `TranscodeReasons` are all audio or container reasons, with Vivid allowing a video copy.
They can still be chosen by hand.
A confirmed burn-in counts as the item's pick, even when Auto chose it before a quality change or renewal, so Auto doesn't run again on that load and can't switch it back off.
A burned-in track takes no subtitle style, so its style controls are hidden as for bitmap tracks Lucid draws, and the subtitle delay has no effect on it.
Silo plans list external files in the same sidecar ID space by combined index; Vivid offers them as rows, fetches one only when it's chosen (each fetch can start a server subtitle sync job), never sends that pick to Silo on replans or renewals, and re-applies it locally after replacement loads of the same file.
`StreamRequest` accepts Silo's `external_subtitle_key` (64 lowercase hex) on subtitle artefact routes only.
Embedded choices made before playback are applied locally only to the same content and file.

Silo makes its HLS streams (`server_transcode_hls` and `server_remux_hls`) and its progressive remux without subtitle streams, and Vivid doesn't negotiate Silo's HLS subtitle renditions, so on those plans the engine lists no embedded tracks.
The player then offers the file's own text tracks from the plan: each `source: embedded` item with `delivery: sidecar` whose URL ends in a text format (`.vtt`, or `.ass` for an ASS or SSA stream).
They are lazy rows in the sidecar ID space by combined index, like the other Silo files, but read like the engine's rows for the same streams (not external, with the plan's codec, label and default, forced and SDH flags) and sit ahead of the subtitle files, where the engine's embedded tracks would be.
Silo publishes these URLs on every plan whatever its subtitle mode, so a pick, Auto's included, fetches the file and never asks Silo for a new plan; Off is local too.
`StreamRequest` accepts the stream pin on those URLs, `embedded_stream_index` (a non-negative integer), on subtitle artefact routes only, and at most one of the three identities.
A pick is carried across reloads by the track's stream index, the number the engine gives the same track in the stored file: the item's `stream_index` when Silo publishes it, otherwise the URL's pin, otherwise the catalogue track at the item's place among the plan's embedded items.
A row whose stream can't be named any of these ways is remembered like Silo's other files, by its row, for replacement loads of the same file.
So a quality change, replan, renewal or reopen that moves between the stored file and a server stream keeps the subtitle, a detail-page choice of an embedded track is applied on a server stream, and an AirPlay hand-off asks Silo for the same track for the receiver, as it does for an embedded track picked while the stored file plays.
`original_http` plans never offer them, so a track is listed once.
They can't be a secondary subtitle, and an authored ASS track's font bundle isn't fetched.
Silo reads an embedded track out of the media file when its file is first asked for, so the fetch can be slow, refused while the server is busy, or cut off partway.
A `503` is asked once more after its `Retry-After` (ten seconds at most, two when it names none), for every server's subtitle files.
When one of Silo's fetched-on-demand files still can't be loaded, the player forgets it: subtitles go off, the "Couldn't show subtitles" notice shows if it was the subtitle on screen, the row is offered again and picking it fetches it again.
Nothing fetches it again by itself until the viewer picks it or Auto runs again after an audio switch, a Subtitles settings change or a replacement load such as a quality change, renewal or replan.
Emby and Jellyfin files, a download's files and OpenSubtitles files are added with the load and stay listed when one fails, as before.
The file's PGS, VobSub and DVB tracks stay unlisted on these plans: Silo serves PGS only as a `.sup` file, which Vivid can't draw from a file, and the others only by burning them into a transcode, which Vivid doesn't request on Silo.
So a bitmap track picked while the stored file plays is dropped when playback moves to a server stream (a lower quality, a replan to another route), and subtitles stay off there.
A subtitle file's cues are on the film's timeline, while a server stream that starts partway through (a resumed or re-anchored remux, whose plan has a non-zero `timeline_offset_seconds`) runs the engine's clock from its own origin.
The adapter therefore chooses a file's cues at the engine's time plus the track's timeline offset, for the primary and the secondary subtitle and with the subtitle delay applied to that clock, which is the film time the overlay then draws them at; with no offset nothing changes.
This applies to every subtitle file the overlay draws, Silo's files beside the media and stored subtitles included.
A detail-page download is held in memory for up to 30 minutes and consumed only by the matching account connection, content and file; starting another version cannot attach it.

Silo also stores subtitles of its own for a file: downloaded from a provider, uploaded, or made by its AI.
Its plan lists them with `source: downloaded` after the file's own tracks in the combined index, and Vivid offers the text ones (SRT, WebVTT, ASS and SSA) as it does Silo's external files: lazy rows in the sidecar ID space, fetched only when chosen, never sent to Silo, and re-applied after replacement loads.
Silo pins each one's URL to its stored row with `downloaded_subtitle_id`, which `StreamRequest` already accepts on subtitle artefact routes, so a pick is re-applied by that ID rather than by index, which moves when an earlier stored subtitle is removed.
They follow the engine's tracks and Silo's external files in the list the automatic pick reads, so between equally good matches the file's own track wins.
The catalogue doesn't list them, so detail pages read them from `GET /api/v1/subtitles/{file}` (v2 `listStoredSubtitles`), kept for two minutes per server, profile and file (`SiloStoredSubtitles`).
The subtitle menu and the Auto preview add them after the file's own tracks, keyed by the combined index they should have, and with the plan's label ("release (provider)", or the language) so the resolver reads the same forced and SDH words in the title as the player does.
A detail choice of one carries its stored ID, and playback selects it only when the plan lists that ID; the pre-start subtitle intent stays catalogue-only.
When Silo finishes making a subtitle during playback (`subtitle_ready`, sent for AI transcription and translation, with the track's plan entry), the player adds its row straight away; a subtitle that's already been chosen stays.
Stored bitmap files are `burn_in_only` and aren't offered.
Silo's v2 list gives languages as canonical tags and leaves out rows whose language it can't canonicalise, while the plan carries the stored value, so on a file where the two differ (such as `eng` against `en`) the preview's exact-language tie-break can name a different track from the player's.

The optional OpenSubtitles plugin downloads user-selected SRT files to temporary device storage and registers only those files as selectable external tracks.
The API key is never forwarded to subtitle download hosts.
A chosen file is checked off the main thread before it's used, and it's dropped if the viewer has picked another subtitle or Off, or the item has changed or closed, since it was chosen.
Downloads are capped at 5 MiB, guarded by playback generation and connection scope, and retained with their selection across successful replacement loads for the same item, including quality changes.
They are removed on final player disposal or when another item loads.
These temporary track IDs are not persisted as server subtitle preferences.
Separately, the chosen file is remembered per account/profile, item and file version on the device (40 items at most, Caches on tvOS), so a later session for the same file restores and selects it after any staged detail-page download and before a detail-page embedded or Off choice.
Choosing another track, Off or Auto forgets it, and disconnecting OpenSubtitles removes every remembered file for that account/profile.
The detail menus list a staged or remembered file, ticked, as "OpenSubtitles · file name", with Auto and Off unticked, and choosing it keeps it.
The detail pages load the plugin's connection and scope when they appear, so the row shows straight after launch.
Translated subtitles come from Silo only.
The Translate Subtitles menu asks Silo to translate one of the plan's text tracks for the playing session (`SiloSubtitleTranslation`, `PlayerViewModel+SiloTranslation`), and Silo sends the lines over the realtime channel as it makes them.
They go into a live track: an external track the engine adapter holds with no file behind it (`addLiveSubtitleTrack`), whose cues are replaced as lines arrive (`setLiveSubtitleCues`) and drawn by Vivid's overlay like a text file's, on the movie's timeline.
Lines are only ever added to the end, in arrival order, so the offsets of cues already on screen don't move.
The live track's row ID (`SiloSubtitleTranslation.liveTrackID`) sits outside the sidecar ID space, so it's never carried to a server as a subtitle index: a replacement load asks for no subtitle and puts the live track back itself.
When Silo stores the finished subtitle, the player removes the live track once the stored row's file has loaded and been selected, or at once if another subtitle, or Off, is showing, which is kept.
If the stored subtitle gets no row or its file can't be fetched, a live track with lines stays.
[Silo](../cores/silo.md) describes the requests, the fallbacks and what isn't covered.
Lucid Engine uses the media core’s renderer for embedded subtitles and Vivid’s overlay for external text subtitles.
Picture in Picture shows only the engine's pictures, so on iOS a chosen external text file is also handed to the engine as an unselected copy in a temporary file, selected only while Picture in Picture runs and removed when the load ends.
Primary and secondary selection, delay and styling remain scoped to the active playback session.
A primary pick of an embedded track or server subtitle file, or Off, made in the player also carries to the next episodes that play on from that viewing, matched by language and kind of track (forced, CC/SDH, title).
A forced pick carries as forced only, so an episode without a forced track in that language plays without subtitles rather than the full track.
An external file keeps its default, forced and hearing-impaired flags once the engine holds it, so the picker, the automatic pick and a carried pick read the same flags before and after it's fetched.
Choices saved by 1.36.0 or earlier recorded every such file as not hearing impaired, so for those a file with exactly the saved title isn't marked down for its flag.
A server's display title and the file's own title travel separately (`PlayerTrack.embeddedTitle`): the display title is shown, matched and read for forced and SDH words, and the file's own only tells signs and songs from dialogue.
So does such a choice made on the detail page before playing, since playback applies it the same way.
Neither changes the Subtitles settings.
For a fresh start without a manual choice, Vivid checks the saved profile and series for a remembered audio language and primary subtitle preference before using Settings.
The player resolves them against each episode's tracks, including offline playback.
The device stores each choice separately in standard defaults and removes both when the saved profile is deleted.
OpenSubtitles picks stay with their own title, as described above.
Preferences remain device/profile-local.

External text tracks advance through indexed start and end boundaries, rebuilding their active cues after a backward seek or delay change that moves the subtitle clock backwards.
Cue order, overlaps and inclusive-start/exclusive-end timing are preserved.
The overlay receives updates only when its active cues or selected track change; empty and unchanged selections are not repeatedly published.
The loader keeps SubRip and WebVTT bold, italic, underline, strike-through and `<font color>` tags as styled runs and `{\anN}` as the cue's alignment, dropping other tags, and the overlay stacks overlapping cues as libass does, with the latest furthest from the edge.
Native ASS and embedded rendering keep their authored styles.

Scrub previews come from the server's own seek-bar preview sheets where it has them: JPEG sheets holding a grid of small stills taken at a fixed interval, usually 10 seconds.
Silo lists them at `GET /api/v2/watch/{id}/trickplay`, asked for when a file with video plays through a Protocol V3 plan unless its version says `trickplay_available` is `false`, and Jellyfin 10.9 and later in the playing item's `Trickplay` member.
Emby keeps its stills in one container file instead, described after the sheets below, and downloads have none.
[ScrubPreviewSheets](../../iosApp/iosApp/Screens/Player/ScrubPreviewSheets.swift) maps a source-media time to a sheet and a cell, and [ScrubPreviewSheetStore](../../iosApp/iosApp/Screens/Player/ScrubPreviewSheetStore.swift) downloads and decodes sheets off the main thread.
A still is a crop of a decoded sheet, so once its sheet is in memory it is published in the same call that moved the target, with nothing read from the stream.
One sheet is decoded at a time, others waiting their turn in order, and the newest target decides which is asked for next; the JPEGs of the sheets either side download in the background, two requests at a time at most.
The store keeps two sheets decoded while scrubbing and one between scrubs, plus the JPEGs of up to twelve; nothing is asked of the server for previews until the load's first frame is up, even if a scrub starts first (the iPhone and iPad frame reader waits too), then the sheet list and the sheet around the playhead are fetched, and the sheets either side of the target while scrubbing.
A memory warning drops them all, and going to the background drops the decoded ones; a decode already running then, and after a memory warning a download too, doesn't put its result back.
A sheet's download stops as soon as it passes 16 MB.
A target inside the still already showing publishes nothing, and a still left from another sheet is cleared if the next sheet takes longer than a quarter of a second.
A sheet that fails is left alone for 30 seconds, signed Silo URLs are asked for again once they are about to expire, and a replan, quality change or reloading seek of the same file keeps the sheets it has.
Skip presses show the target time only and ask for no still.
Sheets are indexed by source time, so a target the loaded transport can't reach still has a still.

Emby's stills live in one BIF file per video: a 64-byte header, an index of timestamps and byte offsets, then one JPEG per still.
[EmbyScrubPreviews](../../iosApp/iosApp/Screens/Player/EmbyScrubPreviews.swift) builds only the file's address (`GET /Videos/{id}/index.bif?Width=320`) at prepare, and after the first frame reads the header and index with one `Range` request for the first 64 KiB, or a second when the index is longer.
The same model, store and provider then serve it as sheets of a single cell: still `i` is "sheet" `i`, found by a binary search of the stills' own start times (the last one starting at or before the target, the first for a target before them all), so nothing assumes an even interval.
The store fetches stills by `Range`, a run of up to eight (the wanted still, two before it and five after) in no more than 512 KiB per request.
That limit only stops neighbours being added: a wanted still bigger than 512 KiB on its own, up to the 2 MiB a still may be, is fetched by itself in one request.
One request runs at a time with the newest waiting run next; at most three wait, and an older one is dropped without counting as a failure, so a target that comes back to it asks for it again.
It holds up to 8 MiB of still JPEGs, keeps 24 stills decoded while scrubbing and four between scrubs, and decodes the stills either side of the target ahead once they are downloaded.
A reply that isn't the range asked for fails the run for 30 seconds, like a sheet.
A server that ignores `Range` and sends the whole file has it kept and sliced when it's 16 MB or less; a memory warning or going to the background drops it, and it's downloaded once more when next needed.
A 404 for the file means the item has no previews, and that load doesn't ask again.
These requests carry the Emby account's headers and never follow a redirect.
The BIF path is covered by tests on files made in the tests; see the [Emby core](../cores/emby.md#playback-and-settings) for what was checked against a server.

Apple TV shows the still above the playhead once a timeline selection or hold has moved the target, and in the hold-to-seek panel.
While it is up, the title, shortcut circles and skip prompts it would cover are hidden.
Apple TV has no AVFoundation frame reader, so without server sheets its stills come from the keyframe reader described below, and where that can't serve the load scrubbing shows the timeline and target time only.
Seek commit/cancel behaviour, play/pause intent and the persistent Next Up player surface are unchanged.

On iPhone and iPad the still fills the existing preview bubble.
Without server sheets, or for a sheet or sheet list that failed, they fall back to the bounded request owner and the platform engine frame extractor.
The provider reaches that extractor through the small [ScrubStillSource](../../iosApp/iosApp/Screens/Player/ScrubStillSource.swift) protocol.
That reader opens the stream a second time, so it also waits for the load's first frame: a scrub that starts earlier shows the target time only, and gets its still once the first frame is up.
Late images from an old source or gesture must not paint over a new selection.

A third source is stills Vivid makes itself from the playing file's own keyframes, used only when the server has no preview sheets for the load, so server sheets always take priority.
It is on by default.
There is no setting for it; the hidden default `vivid.debug.keyframeStills` set to false (for example the launch argument `-vivid.debug.keyframeStills NO`) turns it off, and then no reader, network monitor, timer or request is created.
The default is read once for each load, when its first frame is up, and every path into the keyframe code returns on that one answer.
[KeyframeStillService](../../iosApp/iosApp/Screens/Player/KeyframeStillService.swift) serves a load only when all of these hold: the server has no preview sheets for it, the platform's frame extractor is absent or has said it can't read the file, the load is a download, Emby or Jellyfin direct play or Silo's `original_http` delivery, it has video, the device isn't an Apple TV HD, and neither an AirPlay hand-off nor Picture in Picture has the picture.
HLS, transcodes and server remuxes never qualify.
The load spec records which it is from what the app itself asked for (`VividLoadSpec.playsStoredFile`): for Emby and Jellyfin the app must both have asked for direct play, not a transcode, and have built an address that asks for the stored file with `Static=true`.
Once the file is open, Dolby Vision with no HDR10, HLG or SDR base picture (profile 5) and a file with no keyframe index end the service for that load.
While the main player decodes in software, or hasn't yet said how it decodes, nothing is read; the simulators always decode in software, so there the service reads nothing in the app.
Nothing is created before the load's first frame; the service is made in the turn after it, and the reader and the network monitor only after five further seconds of steady playback.
On iPhone and iPad the service is made standing by while the frame extractor still has the load: it counts that steady playback and nothing else, so it is ready if the extractor turns out not to be able to read the file.
An index with more than 400,000 keyframes or more than four million entries in all, or with a time that isn't a number, runs backwards or lies more than 24 hours in, ends the service for that load, as does a duration over 24 hours.
The reader is [KeyframeStillReader](../../iosApp/iosApp/Playback/Stills/KeyframeStillReader.swift), which calls the FFmpeg already shipped in Lucid Engine through the app's own C shim (`iosApp/CShims/VividStillC/`), separately from the player's libmpv context: it reads the container's keyframe index, then for each still makes one small read and decodes one frame on its own thread.
It reads the load's original `http(s)` or file address with its own bounded range requests, never the player's `vividstream://` reader, and takes the load's current request headers before every read without asking the player to refresh them.
The service keeps one reader for the load, closes its decoder three seconds after a scrub ends, and holds stills as JPEGs in memory (up to 8 MB on Apple TV and 16 MB on iPhone and iPad) with the last six decoded.
A still is shown only if its keyframe is at or before the target and no more than 10 seconds before it, or while the target is moving fast, no further back than the target moves in a fifth of a second, up to two minutes; otherwise the time shows alone.
While the target is moving fast that wider window is looked at once more about half a second after the last move, so a still from well before the target comes down as soon as the target stops.
The viewer's target always goes first, one read at a time; a read already running finishes and is shown if it is still inside that window.
Scrub reads wait too while the player is unsettled: while it is buffering, loading, replanning, recovering, changing quality, in error or at the end of the file, no file is opened and nothing is read, and a target is answered only from stills already held, then read once playback has settled if it is still the target.
Seeking alone doesn't hold a scrub read up, because scrubbing itself reports it.
A read or an open that is already running is stopped at once, not left to finish, when the load changes, the picture is handed to AirPlay or Picture in Picture, the app stops being active, the player turns to software decoding, the device gets hot (thermal state `.serious` or worse) or enters Low Power Mode, or playback becomes unsettled in any of those ways; the gates are looked at four times a second while a read is out and on every scrub request, and a read stopped this way is not counted as a failure.
Between scrubs, read-ahead respects all the holds above, including [device heat and Low Power Mode](#device-heat-and-low-power-mode), and runs only while playback is settled (not seeking either), the app is active and the network path is neither expensive (mobile data) nor constrained, starting once the player reports at least 30 seconds buffered ahead and stopping when that falls below 20: first one keyframe for each 10 seconds within two minutes either side of the playhead, nearest first, then one every five minutes across the title and the points halfway between, at most one every two seconds.
Read-ahead stops at a byte budget for the title: 1% of the file up to 60 MB, or 2% for a local file or a server at a private or link-local address.
The budget counts the bytes the byte source actually fetched, which over HTTP is at least a 256 KiB block for each uncached read, not the smaller number handed to the demuxer, and the stills near the playhead may take at most half of it, so the points across the title are always reached.
Each read is checked against its expected cost before it starts, so a keyframe is never left half fetched; one read can go past a limit by what it fetched beyond that estimate.
Once the stills near the playhead have gone past their half, reads across the title still go ahead while the whole budget allows them; once the whole budget is spent, nothing more is read ahead.
Opening the file to read its header and keyframe index isn't checked against the budget, because the viewer's own scrubs need it, so a reader opened again after the app returns from the background can add to the spend even when the budget is used up.
Budgets are kept per file, keyed by its address without the query except `MediaSourceId`, so two versions of one title don't share a budget.
Bytes still arriving for a read ahead when the load ends or the app goes to the background are counted once its reader has stopped, and the next load of the same file shares the same count.
Times are put on the player's axis by taking off how far the first video packet sits after the start of the container.
The shim never probes the streams in full, which is what sets the container's own start time, so it takes the start from the earliest sound or picture time among the streams' start times and the packets read before the first picture.
The service ends with the load and on any new load.
When the app goes to the background its reader is shut down and its stills, timer and network monitor go, but the service keeps the steady playback it has counted and the budget it has spent, and opens a new reader when next needed after the app returns.
A memory warning drops its stills and closes the decoder.
It only reads player state the view model already publishes, and writes one line per still and a summary per load to the unified log (category `KeyframeStills`), with the player's dropped-frame count, buffer and A/V sync beside each, and no addresses, titles or tokens.

Playback statistics use the delivered telemetry sample, including unavailable values, rather than rereading a property during its publication.
Recovery and the Apple TV timeline receive every delivered buffer update.
Routine statistics formatting is limited to once per 0.9 seconds using a monotonic clock; one pending refresh publishes the latest sample when that interval expires, even if playback is paused and no further event arrives.
State, track and route changes, unavailable telemetry and new loads still refresh immediately and cancel any pending refresh.
This does not change playback timing, skip detection or progress reporting.

Engine properties that can change on every frame (`time-pos`, `avsync`, `demuxer-cache-state` and `demuxer-cache-duration`) are coalesced before they reach the main thread.
While one delivery is queued, newer values replace the pending ones, so a busy main thread receives the latest value once instead of replaying stale samples.
Any other property or event first carries the pending values with it, keeping mpv's order.
When the main thread is idle, every update is still delivered.
The A/V sync gap only feeds the statistics overlay, so it is published at most four times a second and always settles on the latest value.
The player view reads the playback position only inside the views that display it, and the skip buttons follow a stored marker window that changes only when playback crosses a range edge.

## Song identification

The player can say what song is playing, using Apple's ShazamKit and Shazam's catalogue.
On Apple TV it is the Song tab of the panel that Down opens, and on iPhone and iPad a round music-note button beside Subtitles opens it as a popover and starts identifying the song straight away.
Nothing is read or sent until the viewer asks, and there is no setting.
No microphone is used: Vivid reads the sound from the file itself, so it works on Apple TV, through headphones and with the sound turned down.

[SongIdentificationModel](../../iosApp/iosApp/Playback/SongID/SongIdentificationModel.swift) is owned by the player's view model and reset whenever the load ends.
It only offers identification when the load plays the stored file (a download, Emby or Jellyfin direct play, or Silo's `original_http`), the same rule as the keyframe stills; a server transcode or HLS stream isn't the file Vivid would read, so the panel says so instead.
An external audio track is refused the same way, and the tab or button is hidden for audio-only loads and files with no sound.
The playhead is mapped through the plan's timeline onto the loaded transport's clock, and the audio track playing is read by its FFmpeg stream index, so the clip is the sound the viewer is hearing.

[SongClipReader](../../iosApp/iosApp/Playback/SongID/SongClipReader.swift) calls the FFmpeg already shipped in Lucid Engine through the app's own C shim (`iosApp/CShims/VividAudioClipC/`), separately from the player's libmpv context, on its own utility-priority queue.
It reads through the keyframe stills' byte sources: ranged requests for a file on the server, and the file itself for a download.
Like the stills shim it only opens Matroska and MP4, never opens another file or address, and only decodes common film and music codecs in software on one thread: AAC, AC-3, E-AC-3, TrueHD, DTS, FLAC, Opus, Vorbis, MP3, MP2, ALAC and PCM.
Each clip comes back as 48 kHz mono: a full mix of every channel except the low-frequency one, plus a music mix that also leaves out the centre channel, when the sound has a centre channel with others beside it.
Films keep their dialogue in the centre channel, so the second mix gives Shazam the music without most of the talking over it.
The player's own audio output isn't touched, so passthrough to a receiver makes no difference.

[SongIdentifier](../../iosApp/iosApp/Playback/SongID/SongIdentifier.swift) reads in steps, so an easy match costs one short read.
The first step is six seconds from four seconds before the playhead; when that finds nothing, the clip is lengthened to the catalogue's longest query, at most 12 seconds, carrying on from where it ended instead of seeking again.
At each step the mix without the centre channel is asked first, then the full mix, and the first match wins.
Sound is interleaved with the picture in the file, so a clip reads about as much as the same length of playback: about 8 MB a step for a 10 Mbps file, and around 60 MB for an 80 Mbps 4K remux.
Opening the file may pass at most 16 MB to FFmpeg, and each step at most 128 MB, or identification stops with a message saying the file's sound can't be read.
These limits count the bytes given to FFmpeg, not what is downloaded: each request to the server fetches a whole block of up to 1 MB, so when FFmpeg jumps around the file (to its index, or to the point a step starts) a download can be a few MB more than the count.
A read that fails at a later step, for that or a lost connection, ends with that failure too rather than "No song found", since the longer clip was never asked about; only running out of file there leaves the first step's answer standing.
The player comes first: a streamed file isn't read while the player is buffering or has less than 10 seconds buffered ahead (less near the end, where the buffer can only hold what is left), and the same check runs before each later step, which is skipped if it fails.
A download is always read.
An attempt that hasn't finished after 45 seconds gives up and says so, and a later step that only finds a sliver at the end of the file isn't asked about again once an earlier one was asked about.
Later steps are also skipped after a seek or an audio track change; the playhead's expected movement allows for the playback speed and hold-to-fast-forward.
A gap in the track's timestamps or a new channel layout ends a clip there, rather than joining sound from different points or mixed with the wrong weights; the next read carries on after it, starting a fresh run after a gap, with at most four reads in all.
Only a ShazamKit signature leaves the device, never the sound, and the unified log (category `SongID`) records only the outcome, steps, bytes read, time taken and why an attempt failed, with no titles, addresses, tokens or error messages.
Each attempt logs one line at info level.
`code=` is the error's code when ShazamKit gives one in `SHErrorDomain`, or -1 for an error from any other domain, such as the `com.apple.ShazamCore` error Shazam returns when it refuses a request.
`error=` has the real detail: the domain and code of the error and of up to three errors under it, outermost first, each with the lowest HTTP status it carries (for example `com.apple.ShazamCore:102<AMSErrorDomain:306,status=401`), ending in `<...` when the chain goes deeper.
`clip=` is the reader's step and error number, with the server's reply when a read failed (for example `open:-13` or `read:-7 status=401`).
The reader's numbers are the `VIVID_AUDIO_CLIP_ERROR_` values in `iosApp/CShims/VividAudioClipC/VividAudioClipC.h`.
Info lines aren't kept on disk by default, so they only show while the log is being watched as identification runs.
On an iPhone, iPad or Apple TV, open Console on a Mac, select the device in the sidebar, choose Action > Include Info Messages, start streaming and search for `SongID`; an Apple TV must first be paired with Xcode on that Mac.
For a simulator or a Mac build, `log stream --level info --predicate 'subsystem == "com.blurbery.vivid" AND category == "SongID"'` shows the same line, with `xcrun simctl spawn booted` in front for a simulator.

Save to Shazam adds the song to the viewer's synced Shazam library with `SHLibrary`, available on iOS 17 and tvOS 17 and later.
Apple's library only takes songs with a Shazam ID, so the button only appears for those.
On iPhone and iPad, Apple Music opens the song's Apple Music page when Shazam gives one.
Matching against Shazam's catalogue needs the ShazamKit app service turned on for the app's identifier in the Apple Developer account; without it every match fails and the panel says Shazam couldn't be reached.
`SongIdentificationTests` check the shim, the two mixes, track choice, timing, limits and the steps against custom ShazamKit catalogues made from the generated files in `iosApp/Tests/Fixtures/SongClips`, so the tests never reach Shazam.

## IntroDB marker timing

The Intro & Credit Skipper toggle controls the public TheIntroDB and IntroDB lookups on iOS and tvOS.
The server's own valid markers for the selected file are published first, whether the toggle is on or off, so a prompt can appear while a lookup runs; item-level markers from another edition are not used.
Silo supplies the selected file's intro, credits and recap, Jellyfin its media segments (intro, credits and recap) and Emby its chapter markers (intro and credits); see the [Silo](../cores/silo.md), [Jellyfin](../cores/jellyfin.md#playback-and-limits) and [Emby](../cores/emby.md#playback-and-settings) cores.
While the toggle is on, every streamed episode with season and episode numbers and a series TMDb or IMDb ID gets a public TheIntroDB `/v4/media` lookup, whose markers take priority over the server's and are published immediately.
The lookup sends the playing file's length when it's known (`duration_ms`), so TheIntroDB answers with the times for that cut rather than the cut with the most submissions, and `details=true`, which adds the submission counts and the length of the cut answered.
If TheIntroDB lacks an intro, credits or recap, an independent IntroDB lookup fills only those kinds, preserving TheIntroDB's ranges.
The server's markers then fill only the kinds neither service supplied.
While the toggle is off, no public lookup is made and only the server's markers are used.
Errors leave the markers already published intact, and cancellation, settings and session/content/file guards apply after each request.
Neither lookup blocks playback.
A lookup can correct an intro or recap that is already showing.
When the new range overlaps the old one they are the same marker: a running countdown carries on and skips to the corrected end, a cancelled countdown stays cancelled, and one already skipped is skipped automatically again only if the correction adds more than five seconds.
A range that doesn't overlap replaces the old one and starts afresh, so a wrong server marker never holds on.
A skipped lookup (an episode with no series, season or episode number, or a series with no TMDB or IMDb ID) writes a `[CMP-MARKERS]` log line with the reason.
A failed series lookup, and a TheIntroDB or IntroDB request that fails in transport or decoding, each write a `[CMP-MARKERS]` log line with the error's type, never its text.
A service that answers with anything other than 200 (a 404, a rate limit or a server error) counts as having no markers and writes no log line.
Each provider has a bounded one-hour in-memory cache, kept per episode and file length, and uses an ephemeral session without media-server credentials or API keys.

The TheIntroDB adapter converts milliseconds and nullable boundaries to the current prompt model: a null intro start means zero, and a null credits end resolves when finite media duration arrives.
Invalid ranges are rejected.
For multiple segments of one kind, only one range is used, and ranges are never joined across scenes: the earliest structurally valid intro or recap, and the credits most people submitted, then the earliest.
When the file's length is known as the lookup starts, looked-up credits from either service count only if they fit in the file and start in its second half.
Unless TheIntroDB says they were timed on a cut within five minutes of the file's length, they must also end within five minutes of its end.
TheIntroDB's credits are also left out when the cut it answered with is more than five minutes longer or shorter than the file.
Without the length, the earliest valid credits are used, as for an intro.
Credits left out this way count as missing, so IntroDB and then the server's markers fill them.
Recaps have their own Auto-Skip switch and use the same countdown and skip control on iOS and tvOS, labelled Skip Recap within the recap range.
The Apple TV countdown badge reads Skip Recap during a recap and Intro during an intro.
Intro and recap markers remain separate on the timeline.
Preview and multiple prompts per kind are not included.
Both services and TMDB are credited under About → Acknowledgements on iOS and tvOS.
Open Source Licences remains separate.
TMDB’s logo and attribution are in Acknowledgements; the duplicate About-page block has been removed on iOS and tvOS.

Vivid fetches TheIntroDB timestamps first, independently of the media engine, preferring the series TMDB ID and falling back to IMDb when TMDB is unavailable.
IntroDB uses the series IMDb ID and season/episode number.
TheIntroDB resolves either ID using that provider's episode numbering, so Vivid sends no TVDB episode-order `mapping`.
A v4 response is used only when it carries a TVDB ID and echoes the requested season and episode. v4 no longer returns `tmdb_id`, so Vivid can't compare the response's series with the request and relies on TheIntroDB resolving the ID it was sent.
A missing IMDb ID skips only IntroDB, leaving TheIntroDB available for TMDB-only series.
Jellyfin and Emby `ProviderIds` are read one ID at a time, so a null or non-text value for one provider doesn't drop the series' IMDb and TMDB IDs.
Lookups run for every such episode while the toggle is on, not only when the server's markers are incomplete; movies, downloads played offline and episodes without that metadata get none.
A download still publishes the intro, credits and recap markers saved in its manifest, exactly as a streamed file publishes the server's markers before any lookup.
IntroDB results must match the requested series IMDb ID, season and episode; TheIntroDB results must match the requested season and episode.
The request remains fenced to the active playback session, content and file.
Prompts need valid markers and a playhead inside the marker range, whichever source supplied them, so they also work from the server's markers while the toggle is off.
Automatic intro, recap and credits skips and credits that open Next Up follow the same markers.

Raw marker results are retained when the lookup finishes before media duration is available.
Vivid reapplies them when a finite duration arrives, rather than permanently dropping a fast lookup.
A new lookup, replacement load or cleanup clears the saved markers.
This handles a duration-ordering race; missing both IMDb and TMDB metadata, absent provider markers and lookup failures remain separate reasons a prompt may not appear.

## Downloads and external playback

Fresh background downloads bind their destination and credential headers to one captured server account and profile.
Manifest, artwork and initial status requests carry that same identity and reject a changed account/profile before dispatch.
Account/profile changes discard pending pipeline results before starting a transfer, including on Silo; a refresh for the same account can still supply its updated access token.
Existing paused transfers retain their resume data.

Reduced-quality downloads are a separate server operation from playback quality.
Silo retains its prepared-download API, including smaller qualities for seasons and series where it advertises `bulk_quality`.
Silo lists presets other than `original` in `quality_presets` only when `download.transcode_enabled` is on and the user's policy has `download_transcode_allowed`, so a server with either off offers Original only.
On iPhone and iPad, Emby and Jellyfin accounts allowed to download and transcode playback save the server's playback transcode of `/Videos/{Id}/stream.mp4` (H.264 with its video bitrate capped to the preset, stereo AAC at 128 or 192 kbps on top, in MP4, with a height cap and a fresh play session per request; embedded text subtitles are saved as separate files because the transcode leaves them out) through the background session.
That file carries one audio track, chosen with `VividInitialAudioPreference` when the download is registered: the series preference, then Settings > Playback > Audio Language with its English fallback, both read for the profile that owns the download, and the server's default track when none of them match (or, for Original Language, the file's own default).
When the server's default is already in the chosen language, or no track matches, it's kept, unless it's labelled as an audio description or a commentary and its language has a normal track (or the series remembers a description or commentary), and the source codec doesn't count, because the server converts whichever track it is to AAC.
The registration stores the track's stream index, and the manifest, every retry and every restart use it, so changing the setting affects only later downloads.
The response has no length, so Vivid estimates the size from the bitrate and runtime and records the actual size when the transfer finishes.
If the runtime is missing or the estimate is too large to store, the size stays unknown until then.
An interrupted transfer restarts unless Apple's downloader has usable resume data.
That data is saved beside the download as `resume.bin`, so closing Vivid before the automatic retry, or using Retry once the retries run out, continues from the part already on the device.
It's saved whenever the network dropped or the system cut the transfer short, and for any other failure once bytes had arrived.
It isn't saved when the server's address couldn't be found or connected to, so the download then starts again at the address in use.
An Emby account that may only use sync transcoding falls back to native conversion: Vivid registers the installation as a sync target, negotiates its advertised options, creates one conversion job per movie or episode, polls until the complete file and its metadata are ready, then downloads `/Sync/JobItems/{Id}/File`.
Completed transfers retain acknowledgement retries, and offline deletions retain hidden cleanup records.
Reconciliation discards results after an account/profile generation change. tvOS does not offer downloads.

Each download's file is handed to the background session as soon as its manifest is saved; artwork and subtitle files follow and are backfilled on a later launch if the app closed first.
Only the preparation step runs a few at a time, and every eligible queued download is prepared at once when the app leaves the foreground (one that would go over a monitored series' storage cap stays queued), so a whole season keeps downloading with the app closed.
Vivid updates download progress on screen up to once a second and saves progress alone at most every 30 seconds.
A transfer that receives nothing for about ten seconds while Vivid is open, as when it waits for Wi-Fi, stops showing a speed and time left until it moves again.
It saves outstanding progress when entering the background and still saves state changes such as pauses and completions straight away.
The Live Activity receives the latest progress at most every five seconds, with changes to the phase, title, counts or waiting for Wi-Fi sent straight away.
The downloads Live Activity carries an estimated timeline from the current rate, so its bar, Dynamic Island ring and time-left countdown keep moving while iOS has Vivid suspended; finished transfers wake Vivid to correct it.
The Live Activity doesn't need notification permission.
Vivid asks for that once, the first time a download is asked for (a movie, an episode, a season, a series or a list of episodes) or series monitoring is turned on, and never at sign-in or on returning to the app.
Registration doesn't wait for the answer: each download notification (finished, failed, or new episodes queued by monitoring) checks the permission when it posts, so a download that finishes after the person allows notifications still gets one.
Background transfers are tagged with their server, profile and download, so one that finishes after a server or profile switch is saved into its own account's registry rather than discarded.
Download permission is checked on sign-in, on every server or profile switch, on foreground and before each download; until it's known, the Downloads tab shows Checking rather than Unavailable, or Couldn't Check Downloads with Try Again if the check fails before any answer.
A failed check keeps the last answer.
So does a `404` or `501` once the server has allowed downloads, as a proxy can answer that way while the server is stopped: saved downloads stay available, and Vivid sends no download work until a check succeeds.
Permission, download-list, offline progress, watched and series monitoring requests are pinned to the scope's own sign-in, so a request in flight during a switch can't apply another account's answer or reach another profile; progress waiting to be sent stays queued until its own profile is active again.
On Silo, a monitoring change the server accepts is saved to the profile that asked for it, even after a switch.
Silo's Stop Monitoring deletes the subscription on the server first and keeps the series monitored if that fails, so it can be tried again.
Emby and Jellyfin rules never reach a server; see [Series monitoring on Emby and Jellyfin](#series-monitoring-on-emby-and-jellyfin).
A completed download the server still lists as pending is reported again on the next reconcile.

Each profile's download list, series monitoring and unsent offline progress are in its `store.json`.
While that file is being read after a switch, nothing is saved for the profile, and work left over from the profile before it stops.
Only a missing file counts as an empty list.
When the file is there but can't be read, or is damaged so that it can't be decoded as a whole, Vivid never saves over it or deletes it: that profile's downloads stay unloaded, the Downloads page shows Couldn't Check Downloads with Try Again, and Vivid reads the file again each time it checks downloads, as on returning to the app.
A single download record that can't be decoded is different: it's left out, the rest of the list loads, and the next save drops that record from the file.
Changes meant for the file meanwhile, such as a finished transfer or a monitoring change, wait in memory until it can be read.
If Vivid closes first, a transfer that finished is downloaded again.
A change made to a profile that isn't open, such as a monitoring change or watch progress, also stays in memory until it's written, so a full device doesn't lose it while Vivid is running.
A file damaged that badly for good keeps that profile's downloads unavailable, as there is no recovery option yet.
A download still open when the profile changes saves its last position to the profile it was opened in.

The scan behind the Downloads page's storage total also checks that each finished download's video is still on the device.
It runs when a profile's downloads are loaded, after a download finishes or is deleted, and when a download can't be played because its video or manifest isn't found.
A download whose video is gone shows as Failed, so Retry fetches it again; its record, watch progress and other files stay, and nothing is fetched until the person asks.
Retry also fetches its saved subtitle files that are gone with it, but not the ones still there.
A backup holds neither the videos nor `store.json`, but a restored iPhone or iPad can still have the server's rows for its downloads.
A row the server lists as downloading or completed that this device has no video for also shows as Failed, so nothing starts again by itself.
A video only counts as gone when the system says there is no such file while the profile's `store.json`, in the same folder, can be read, and a second look on the main actor agrees.
Any other error, as before the device is first unlocked or in a folder that can't be opened, changes nothing.
On an Emby account that uses sync conversion the server may have cleaned up the converted file, and then Retry can fail too; Retry With Options on the title's page asks for a new one.
A missing manifest alone isn't covered: the download still shows as Downloaded, and playing it says to delete it and download it again.

Downloads retain the configured server's HTTP or HTTPS scheme; an HTTPS configuration cannot be downgraded by the initial destination.
Background transfers are managed by Apple's networking service, which follows redirects without calling the app's redirect delegate.
Initial-origin checks therefore do not enforce redirect isolation.
Preventing that requires a different transfer design or server support for URLs that do not carry reusable credentials.
Vivid currently retains background transfers with this limitation.

Lucid Engine has no local HLS listener.
Remote HLS is read by the media core’s FFmpeg transport.

Keep downloaded sources and their metadata independent of an online server's current response and out of the iCloud account vault.
The detail action observes registration and transfer state directly from `DownloadManager`, while Downloads reads the same records for progress, transfer rate, storage totals and locally stored poster artwork.
Series-scoped requests use the parent series artwork.
Accept authenticated artwork only as a relative path or a same-origin absolute URL; normalise it before constructing the server request.
Validate offline resume, seeking, tracks and teardown explicitly.

Vivid has no viewing threshold of its own for partial resume progress.
Once a movie or episode reaches its first frame (or, for an audio-only load, starts playing), Vivid reports the real position, seeks included, and each server applies its own resume rules, as its own apps do.
There are two exceptions, an early resume (below) and a title with more than one edition whose saved position belongs to another one: nothing is reported until this edition has been watched for 30 seconds and is past 5% of the longest length known, so only looking at it leaves the other edition's place alone.
A resume the viewer asks for usually starts a few seconds before the saved position (`ResumeStepBack`; the [playback guide](README.md) lists when it doesn't), and until playback is back there every report, the offline queue and a transfer carry the saved position (`placeToSave(at:)`), unless the viewer seeks.
A Silo server from before v2 saves where a session started if it hears nothing, so it gets that position as soon as the first picture is up.
Silo keeps no position under its minimum resume percentage (an admin setting, 5% by default) and still answers the request successfully, so a short re-watch of a finished title doesn't return to Continue Watching until it passes that point.
Jellyfin applies its server resume settings: by default a position under 5% keeps no resume point and resets an existing one to the start, over 90% marks the title played, and a title shorter than five minutes is marked played instead of keeping a resume point.
Emby applies its own per-library resume settings; its server is closed source, so Vivid hasn't checked exactly how they treat each position.
Until a new item (or a Start Over) reaches its first frame, the player's position is only the requested start, so nothing is saved: Silo receives position zero, which its server ignores, and Emby and Jellyfin keep the session alive with their playback Ping endpoint.
If that load fails or is closed, Jellyfin gets a stop with its `Failed` flag and no position, and Emby gets no stop at all (Vivid only clears any transcode).
That keeps a load that never played from resetting a saved resume point.
Recovery reloads, retries after an error, seeks that reload the stream and quality or track changes of an item that has already started keep reporting, because they reload at the real position, even after a Start Over.
Jellyfin’s replacement barrier orders progress before retiring an adopted session, while unused PlaybackInfo negotiations are discarded locally.

Offline playback records partial progress the same way, from the first frame and with the same exception, and each server applies its own resume rules when the next download sync, or the connection returning, sends the position.
Silo receives it through its progress sync.
Emby and Jellyfin receive a playback stop report (`/Sessions/Playing/Stopped` with only the item and position, no play session or media source) instead of a direct user-data write, so the server applies the resume settings it uses for the final stop of a streamed play.
Jellyfin's source shows it handles a stop with no prior start this way, though that hasn't been checked against a live Jellyfin server.
For Emby this rests on its last open-source server, as its current server is closed source, and hasn't been checked against a live server.
Because the stop is reported at sync time, Jellyfin treats it as a play that has just stopped on this device: it adds an activity log entry, notifies plugins such as webhooks and scrobblers, records the sync time as the last played date when it keeps a position or marks the title played, and leaves play counts unchanged.
Emby is expected to do the same.
A stop isn't safe to repeat, so the sync never resends one the server has acknowledged: when a completed item's watched write fails, only that write is retried, a batch that fails part-way keeps the acknowledgements it already has, and only one sync sends at a time.
A stop the server refuses outright (a 4xx other than 401, 408 or 429) counts as a rejection, so it no longer holds up the items behind it, and after the usual retries it leaves the queue.
Silo reports each title's failure inside a successful reply, and one it calls temporary stays queued without using up a retry.
The exception is an item watched to the end: completed entries are kept so their watched state isn't lost, and are tried again at each sync.
A sync asked for while another is sending runs once straight afterwards.
An acknowledgement only counts once the queue has been saved: a stop whose answer never arrived, because the response was lost or the app closed before the queue was saved, stays queued and can be sent again.
If the device is streaming from the same server at that moment, the server's now-playing entry for this device clears until the next progress report; other devices' sessions are untouched.
Completion is separate for every movie and episode: reaching 90% of the duration, reaching a valid credits marker, or a verified natural end marks the item watched however little of it was watched.
A credits marker only counts when it starts in the second half of the file.
Seeking does not add a from-start requirement.
A title on a Live channel also needs at least half of it to have played at full screen (`PlayerViewModel.hasWatchedHalfAtFullScreen`), and its position is never sent.
Completion latches for the current item without stopping playback or triggering Next Up.
Selected-file credits are preferred; the loaded credits Skip Credits uses apply when the file has none or its own can't count.
Missing or invalid markers fall back to the percentage rule.
After a successful watched write or confirmation, the ten-second progress reports for that title in the same session send only the position.
Failed watched writes retry on the next report.
The reports sent when the player closes or the app leaves the screen, and Stop, always send or check completion again, because a new position can bring back the resume point.
On Emby and Jellyfin that check sends the played action again when the title is unwatched or has a resume point, and otherwise leaves it alone because the action can raise play counts.
Silo, Emby and Jellyfin receive the actual playback position and a separate watched-state write, ordered after progress and final Stop; offline completion is also sent through the watched API at the next download sync (sign-in, a server or profile switch, foreground entry or a background refresh), or once the connection has been back for five seconds while Vivid stays open.
Sends after a reconnect are at least a minute apart, wait for an open download's player to close, and never overlap a read of the watch history.
When the server takes a position sent this way, or already has a newer one from another device, Vivid reads the server's places back into the downloaded copies and open title pages, so Play Downloaded doesn't start from an older one.
If that read fails, the next reconnect tries it again.
Viewing the server hasn't been asked to take yet also asks iOS for the 15-minute background refresh; what it has already turned down doesn't, and iOS decides when it runs.
Each download keeps its latest position and any watched change still waiting for the server.
When an offline viewing finishes, Vivid sends the position before marking the title watched.
If a rewatch starts before the first viewing syncs, Vivid sends the outstanding watched change first so it cannot clear the newer position.
Silo compares event times, so when it needs that watched change it still keeps the title watched without that position when both reach it in the same sync.
Vivid asks a v2 Silo server first whether it already has the watch, and sends no watched change it doesn't need; see [Watching offline on Silo](../cores/silo.md#watching-offline-on-silo).
If that change fails, both stay queued.
Once the server accepts that change, a partial rewatch sends only the position.
For older queued positions without a pending watched flag, Vivid checks the saved completion state.
On iPhone and iPad, a confirmed watched or unwatched change on a detail page clears the saved position of matching downloads for that profile, except those with offline progress waiting to sync.
In the other direction, Emby and Jellyfin downloads read each downloaded item's played state and resume position from the server at each download sync and when the Downloads tab opens, so watching online marks the download watched; items with offline progress still waiting to be sent keep their local state.
This applies to the active server/profile, not cross-server watch-state replication.
A premature stream end retains its observed position and does not count as a natural completion.

Resume buttons show a short progress indicator and rounded-up minutes remaining, retaining the existing iOS colour.
The series hero keeps its series-level season count, genres and facts when episode focus changes.

On iOS, episode playback selectors display catalogue file/track metadata without waiting for the slower watch response, and reuse cached metadata while refreshing and warm only the two adjacent episodes after the active episode is ready.
Other-season episode warming waits until the active selectors and adjacent playback metadata have resolved, and pauses during a new selector request.
Request identity and account/profile checks reject stale results; refreshes do not overwrite manual version or track choices.

Episode resume buttons on both platforms identify the playback target above the bar as S1 E46, without leading zeros.
Home's episode cards with that status row use the same unpadded numbers in their caption, before the episode's title, as in `S1 E46 · Episode title`; the other episode cards keep the zero-padded `S01E46 · Episode title`.
Episode cards and Continue Watching movies share one status row inside the artwork (`MediaRuntimeStatusOverlay`): a pill in the bottom-right corner with the minutes left, or the watched tick alone, and the resume bar along the artwork's bottom edge from one side to the other (see [App Design](../app-design.md)).
iOS episode cards follow the tvOS caption order: episode number, title, overview and air date, with the number left out when the episode's title is already its number.
Apple TV media cards and series episode cards use native `.card` focus; Spotlight retains its separate decorative outline.
Resume progress stays inside the artwork button and moves with the native effect, as described in [focus ownership](../apple-tv-focus.md#current-tab-and-settings-ownership).
The pill's inset from the bottom edge is at least 3 points more than the bar's height on every platform, so they cannot overlap, and each card clips the row with its artwork so the bar's ends follow the rounded corners.

Long-pressing a detail page's Play button offers Start Over when there's something to resume, using the existing restart action, and Shuffle on a series (see [Shuffle](README.md#shuffle)).
On iPhone and iPad, Resume starts without asking, a few seconds before the saved position, and Start Over is also first in More on the pages that have it (see [App Design](../app-design.md)).
Version selection is under the detail options menu, retaining Auto and individual files; on tvOS series pages this menu uses the three-dot More trigger.
Audio and subtitle controls stay in the action row.
Readout and selector layouts are described in [Apple TV detail pages](../apple-tv-browsing.md#detail-pages) and [mobile detail pages](../app-design.md#detail-pages-and-validation).
The series More menu offers watched actions in Episode, Season, Series order, targeting the episode used by Play/Resume.
On tvOS these follow Favourites in the same menu.
Season pages also expose that episode’s watched action.

Automatic session recovery preserves the latest play/pause intent instead of always starting the replacement stream.
Speed settings remain pending while paused and are applied on explicit Play, because a non-zero AVPlayer rate also starts playback.
A new title's speed is given to the engine before its load begins, so it opens at that speed.

Playback reports every ten seconds from the first frame and on exit; reports are ordered so an older request cannot overwrite the final position.
Final playback progress is reported before session stop/cleanup.
The exception is a Silo session the server has ended for good (its paused timeout or an administrator): Vivid stops reporting into it and, unless the item had already finished, leaves for the Retry screen, as described in [Silo](../cores/silo.md).
A title paused when Vivid goes to the background, or paused while it's there, is reported once.
Once the server has taken that position, coming back, going to the background again and closing the player don't send it again until the viewer plays or seeks, because another device may have carried on since.
Meanwhile the session is kept alive as it is before a first frame (a zero position Silo ignores, or the Emby and Jellyfin Ping), and closing the player ends it without a position; a download's position isn't queued again either.
A paused position the server never took is still sent, and so is a finished title's.
While Vivid stays on screen, a paused title keeps reporting its position.
A successful write posts the refresh signal immediately so Home and detail views can request current resume state while teardown finishes.
Successful watched/unwatched writes from detail pages use the same account/profile-scoped Home refresh signal.
Home queues refreshes that arrive during an older fetch and rejects stale results on both iOS and tvOS.

The [Home refresh policy](../server-connections.md#home-refresh) defines the provider and platform timers alongside entry and watched-state updates.
Preserve the fallback refresh when the final playback write fails, and do not send the same final progress twice.

PiP, AirPlay, HDR and audio-format behaviour depend on the exact engine route, device and source.
In particular, a receiver cannot be assumed to reproduce the sender's private authentication headers.
Do not widen an advertised capability based only on a package upgrade or a successful build.

### Downloaded copies when the server is away

[DownloadedCopies](../../iosApp/iosApp/Downloads/DownloadedCopies.swift) decides, for iPhone and iPad, whether a downloaded copy can play in place of a stream.
A title page's Play and its error panel, Home's Play, the Resume widget, Siri and `vivid://play` links all use it.
A copy counts only when it is finished, its video and manifest are still on the device, its movie or episode ID is exactly the one asked for, and it belongs to the server and profile in use.
A title page's own Play uses its copy only when it's of the edition picked there, and asks first while the server answers; otherwise it streams the picked edition.
A copy whose edition can't be told is used only while the server is away.
With the server away the page opens on an edition that has a copy, keeping the usual one when it does.
A copy starts from the beginning when the position it would resume from was made on another edition.
A title page that knows which edition the server's position belongs to tells the player, which otherwise goes by the positions kept on the device.
An offline viewing still waiting to sync resumes at its own place when its edition is picked, whether the page then plays the copy or streams.
The starts that move to a copy by themselves, from Home, the widget, Siri and links, never play another edition than the one that would stream: the version last streamed since Vivid opened, or that a failed start had already chosen, else the edition holding the saved position, else the one a part-watched title was last played on, when Vivid has read the title's details.
An edition closed before its own position is reported, while another held the position, doesn't count as streamed.
An offline viewing of the copy still waiting to sync comes before all of these, so the copy plays.
Known limit: Emby and Jellyfin don't name the edition last streamed, so after a relaunch it's known only when the title's details have been read and Vivid on this device last reported its position; otherwise the copy plays as for any other title.
A downloaded file the server no longer lists goes by the edition saved with the download.
Without one it plays only when the title has a single edition, as the server may have replaced the file.
Emby and Jellyfin downloads save their edition from this version on; Silo's download manifest names none.

Home and links read what `ConnectionMonitor` already knows and ask nothing first, so a start on a reachable server is unchanged.
When the server is marked unreachable, the copy opens straight away.
If that profile's downloads are still being read from the device, the start waits for them, and a newer start, a profile or server switch, a due Who's watching or another player ends it.
When Vivid still believes a server that has gone, or knows nothing yet because a widget has just opened it, the stream starts as usual.
If that start gets no reply and there is no copy, Retry shows at once.
With a copy, the player waits for the monitor's own check, or asks the server once more, unless it is already marked unreachable, and then moves to the copy instead of showing Retry (`LoadRequest.downloadStandIn`).
Any reply, a refusal included, ends the start as before, and so does a server or profile switch, a due Who's watching or a closed player meanwhile.
A 401 from Emby or Jellyfin that Vivid couldn't confirm still reads as a server that can't be reached, but counts as a refusal here (`URLError.unconfirmedRefusal`).
A server still marked unreachable just after it came back plays the copy; the regular checks correct that within 15 seconds.

A copy started this way resumes from the position saved with the download, which includes offline viewings not sent yet.
A Home card's position is used only when nothing is saved or the card's progress is newer.
A title page's own Play, and its Play Downloaded, start from the page's position, unless an offline viewing whose position the server hasn't taken yet got at least as far.
A viewing from before that copy was registered, or replaced by the server, doesn't count, and neither does one with only its watched mark left to send, or one that stopped in the last five seconds of this copy or past its end, as a longer cut's can.
The page's position has no date, so while a position is waiting to sync, the further of the two is used: a title started again offline and left before that point still resumes at the page's position.
Prism, device handoff, the playback queue, Choose for me and Stream from Server never move to a copy.
`DownloadedCopyStartTests` and `DownloadResumePositionTests` cover these rules with stand-in state; no live server or device has been tested.

### Offline Next Up

A download played offline finds its Next Up episode in [OfflineNextUp](../../iosApp/iosApp/Downloads/Engine/DownloadEngine+OfflineNextUp.swift), from the loaded scope's records and the files on the device, with no request.
It runs at the first picture, as streaming's lookup does, and again when Next Up opens and before Play Now, so a download deleted or lost meanwhile is never loaded.
The candidate carries its download, so Play Now and autoplay load it through the same offline path (`LoadRequest.offlineDownloadId`), with no quality override or carried bandwidth cap.
Before the outgoing download's context is cleared, `beginFreshLoad` saves its position, and its completion latch, to the offline queue, the same write closing the player makes.
`OfflineNextUp.missingEpisodeNumber` finds a gap from the numbers of the two episodes and the last number the playing file holds (`OfflineManifest.lastEpisodeNumber`), and the candidate carries it as streaming's does, so the same screen and rules apply.
Emby and Jellyfin manifests save that last number as `episodeNumberEnd`, from the server's `IndexNumberEnd`; older ones don't have it, and Silo's is judged from the runtime.
Automatic playback checks for a gap again after its last look at the downloads, so a next download deleted during the countdown doesn't let it play across one.
On Deck, the series logo and backdrop are server fetches and are skipped offline.
While a player has a download open, from the start of its load, it holds it in `DownloadManager`, so series monitoring never deletes it on Silo, Emby or Jellyfin; a watched download kept for that reason is judged again once the player moves on or closes.
On Silo that happens at once, and only while the download's server and profile are still the active ones; otherwise that profile's next download sync judges it.
The order, gaps, specials and edge cases are described in [Playback](README.md).

### Preparing the next episode

For a streamed episode in series order or Shuffle, the player asks its `PlaybackSessionBridge` to work that episode's start out ahead of time (`prepareStart`), so Play Now and the end of the countdown don't wait for it.
Queued selections skip preparation so Play Now and autoplay use the edition and tracks saved on each entry.
[PlaybackStartPreparation](../../iosApp/iosApp/Screens/Player/PlaybackStartPreparation.swift) holds the rules.
Only work that starts nothing on the server is prepared.
For Emby and Jellyfin that is the item's metadata and the PlaybackInfo answer, the same request the start itself sends: Vivid sends it with `AutoOpenLiveStream` false, builds the stream or transcode address from the answer without opening it, and reports no play session until the episode starts.
Vivid already negotiates PlaybackInfo beside a playing session in other places (the embedded-subtitle probe and the AirPlay receiver), but the effect of this one hasn't been checked on an Emby or Jellyfin dashboard.
For Silo it is the watch detail alone, because `/api/v1/playback/start` allocates a server session that counts as playing; that request still goes out only when the episode starts.
A download plays from the device and prepares nothing.

The request prepared is built by the same function the start uses, so it is the start `playNextEpisodeNow` then sends.
The next `startSession` takes what was prepared, used or not, so it never outlives the start it was made for, and closing the player drops it.
It is used only for the same episode, provider, profile and server address, with no change between network kinds or going offline and back since (`ConnectionMonitor.pathGeneration` detects those changes, but cannot distinguish a move between two Wi-Fi networks), while the sign-in it was loaded with is still the active one, and within five minutes.
The PlaybackInfo answer is reused only when the start would negotiate the same file, start position, audio track, subtitle and burned-in subtitle, quality and bitrate cap; any other choice keeps the prepared metadata and asks PlaybackInfo again.
A prepared start that fails any of the first checks (episode, server, network, sign-in or age) is dropped whole, and the start asks from cold exactly as it did before.
The prepared metadata includes the episode's resume point as it was when Next Up opened, so a position another device saves for that episode during those minutes isn't picked up by this start; the server still has it.
A preparation logs neither the item's identifier nor its file's.
A preparation still running when the episode starts is waited for rather than repeated, inside autoplay's 15-second limit for starting the session, and cancelling the start cancels it.

A prepared start, and a dropped one with its reason (`episode`, `server`, `network` or `expired`), are recorded as essential diagnostics events with no titles, addresses or identifiers.
On iPhone, iPad and Apple TV, `previous_writes_finished` measures time from the play request through the previous item’s progress and stop work.
The `PlaybackTrialTrace` of a load that started a server session carries a `session_resolved` event with the time the session took to resolve and how much of it was prepared (`none`, `metadata` or `decision`), which is how a prepared start is compared with a cold one in device logs; replans and downloads have none.
No load-to-first-frame benchmark has been recorded for it yet.

### Series monitoring on Emby and Jellyfin

Emby and Jellyfin keep no download records, so series monitoring for them runs on the device ([DeviceMonitoring](../../iosApp/iosApp/Downloads/Engine/DownloadEngine+DeviceMonitoring.swift)) instead of through Silo's subscription endpoints, which these accounts never call.
A rule keeps the next 1, 2, 3, 5 or 10 unwatched episodes downloaded (mode `next_unwatched`, Next 3 by default in Settings > Downloads), and can delete watched episodes and cap the series' storage like a Silo subscription.
The window is the first unwatched episodes with a file, in season and episode order, after the furthest episode watched on the server or offline; specials and missing episodes are left out, an episode in progress counts as unwatched, and a failed download is left for the person to retry and keeps its place, so a failure that repeats can't walk the window through the series.
An episode finished offline counts as watched only while its download is on the device or its progress waits to be sent, so one marked unwatched on the server after its download was deleted is downloaded again.
A download belongs to a rule by the series its manifest names or the series it was asked for, as Emby can file an episode under another series item for the same show; the storage limit counts it the same way.
Downloads it asks for use the rule's Quality (Original unless another is chosen) and choose no version, so Original and streamed copies use the episode's first file and an Emby conversion the one Emby picks, and go through the same registration as Download Season, so an episode already downloaded, on its way or being registered is never asked for twice.
A rule whose quality the server no longer offers to the account asks for nothing until it does, rather than downloading Original.
Edit Monitoring still lists that quality, so Original can be picked instead.
A pass reads the series' seasons, skips those watched to the end, and reads further seasons only until the window is full and no later season shows a watched episode, on the server or finished on the device.
Rules are saved in the scope's `store.json` with Silo's mirrored subscriptions, so they belong to one server account and profile, stay on the device and never reach the iCloud vault or a server; Stop Monitoring removes the rule and keeps what it downloaded.
A pass runs with the foreground download sync (and the background refresh) after offline progress is sent and the server's watched state is read, as soon as a rule is saved, and three seconds after a watched change: an offline completion, a streamed episode marked watched at its end, a title marked watched or unwatched, or a player letting go of a watched download.
While a player has a download open, that pass reads the watched state but doesn't send queued progress, so a completion isn't marked watched twice; the player closing sends it.
The last two kinds send queued offline progress and read the watched state first; every catalogue read is pinned to the scope's own sign-in.
It first deletes the watched episodes of rules that ask for it, which needs no network, except a download a player has open, and one whose offline progress hasn't reached the server yet, which goes at the first pass after it has; a download finishing deletes them in the same way.
Only progress saved since a download was registered counts, so an episode watched before, marked unwatched and downloaded again isn't deleted as it finishes.
With Download over Wi-Fi Only on, Vivid asks for downloads only when the device is online, the server isn't marked unreachable and iOS doesn’t count the network as expensive (cellular or a Personal Hotspot) or have Low Data Mode on for it.
With it off, Vivid can also use cellular on the same conditions.
The server counts as reachable until requests to it fail, so the first request after launch can go before Vivid knows.
Until the first network path arrives after launch, it asks for nothing, and the network is checked again before each season read and each episode registered.
A server or profile switch or the network going stops the pass, a rule stopped or edited meanwhile only skips that rule's remaining requests (an edit runs its own pass), and a change asked for while a pass runs gives one more pass after it, for the new scope when the switch happened meanwhile.
Changing or stopping a rule also wakes the queue, so an episode its old storage limit held back can start.
New episodes queued by a pass the download sync runs (on foreground, in the background refresh and when the Downloads tab refreshes) are announced like Silo monitoring's; the passes after a rule is saved or a watched change queue them quietly, so no notice sounds over a playing video.
Silo's subscriptions and its `subscriptions/sync` call are unchanged, and a Silo account never runs these passes.
Its own Delete Watched Episodes runs after a download finishes and with the download sync, and shares only the player holds.
The rules, the window, the season reads, the Wi-Fi gate, the deletions and the stopping conditions are covered by unit tests; it hasn't been checked against a live Emby or Jellyfin server.

### AirPlay video

On iPhone and iPad the player's existing AirPlay button shows for a server video once its load has settled on Lucid Engine's own route.
It's hidden for downloads and other local files, for Silo servers that don't use the native v2 API, and while Picture in Picture is active.
When a receiver is picked, Lucid keeps playing with its sound on AirPlay while Vivid runs a brief local probe.
An Apple TV and a HomePod both appear as plain AirPlay outputs, so Vivid treats a receiver as a video receiver only if the system moves the probe's video to it within about 4 seconds (up to 8 seconds if the probe is slow to start).
An audio-only receiver, such as HomePod or another AirPlay speaker, keeps playback in Lucid with its sound on the speaker.
A Silo route-change replan waits for the probe's verdict.

For a video receiver (an Apple TV or a TV with AirPlay), Vivid prepares a separate server session for the receiver, pauses and mutes Lucid, then retires the phone's server session and starts the receiver's.
A parked car with CarPlay video is handled the same way; that was checked in Xcode's CarPlay Simulator, not in a real car.
Apple's `AVPlayer` gives the receiver the stream address, and the receiver fetches and plays the stream itself.
Preparing and switching sessions has a 30 second limit, and the receiver then has 20 seconds to start the stream; a failure falls back to the phone.
Switching to the phone or losing the receiver before the stream starts ends the hand-off straight away.
If preparing the receiver's session fails with a temporary error, such as no network or a busy server, Vivid tries the same receiver again about 3 seconds and then 8 seconds later, with Lucid playing meanwhile; after that, or after a lasting failure, it waits until the route changes or the receiver is picked again.
A prepare that runs past the 30 second limit gives up on that receiver in the same way as a lasting failure.
The hand-off lives in the player controller, outside the [Lucid Engine bridge](player-bridge-spec.md#97-airplay-and-screen-mirroring), and doesn't use the engine's own `AVPlayer`.

During a hand-off the device shows the black video area with the normal controls and no subtitles.
The controls, volume and mute drive the receiver, and an audio, subtitle or quality change restarts the receiver's stream at the current position.
A change made while the receiver's session is still being switched waits for the switch and then applies, and a seek before the receiver starts sets where it starts.
On a restart the receiver moves to the new stream first, and only then is the old receiver session retired.
A restart whose stream fails or isn't prepared within 30 seconds leaves the receiver on what it was playing, puts the menu back to match and shows the usual notice that the change couldn't be made.
Once the new stream is ready the receiver has already switched to it, so a session switch that then hangs only stops holding later changes back.
If a restart's session switch is refused or fails, playback returns to Lucid through a fresh load.
Picture in Picture is unavailable and Silo replans aren't used, while Silo's realtime events keep arriving for the receiver's session.
Vivid's subtitle overlay is hidden only during a hand-off, not whenever the output is external.
A Jellyfin hand-off made before the phone's first progress report saves no resume position for the phone's session.
At the end of an item the receiver stays engaged and the next item is handed off again.
When the receiver is lost (after 1.5 seconds, or 3 seconds while the route still shows AirPlay), Lucid reloads at the receiver's position and keeps the viewer's last play or pause choice.
Picking the same receiver again in the picker retries after an earlier fallback.
Because the receiver's player prefers external playback, starting a title while the phone is mirroring to an Apple TV hands the video to the TV as a stream instead of mirroring the phone's picture.

The iOS audio session uses Apple's long-form video route sharing policy for all playback, so video can follow the system's AirPlay video route; under long-form audio, Apple keeps video on the playing device.
Apple TV keeps the long-form audio policy and has no hand-off.

The receiver's session asks for formats it can play: HLS with H.264 (up to 1080p) or HEVC (up to 2160p) video and AAC, AC-3 or E-AC-3 audio, or a direct MP4, M4V or MOV file with those video codecs and AAC, AC-3, E-AC-3 or ALAC audio.
The server will often transcode or remux: Dolby Vision and HDR10+ are transcoded to H.264 at up to 1080p, while HDR10 and HLG HEVC can be copied on Jellyfin and Silo.
Emby's receiver profile uses MPEG-TS HLS with H.264 only, so HEVC reaches an Emby receiver only as a direct MP4, M4V or MOV file.
Jellyfin and Emby text subtitles become WebVTT renditions in the HLS stream, selected on the receiver, and bitmap subtitles are burned in; Silo's receiver subtitles are burned in only.
Sidecar files, Silo's stored files, OpenSubtitles downloads and other subtitles only the phone has don't reach the receiver.
An embedded track picked as one of Silo's files is asked of Silo for the receiver by its stream index, as any embedded track is.
Progress and stop reports continue against the receiver's session, and returning to Lucid starts a normal session through the existing reload path.

A receiver can't send Vivid's request headers, so its stream address carries its own credential.
Jellyfin receiver URLs carry the account's access token as `ApiKey`, and Emby receiver URLs carry it as `api_key`.
The receiver, and the server's access logs, can see that address.
Silo receiver URLs carry Silo's signed, session-scoped stream reference (`st`), not the account token: it only works for that playback session while the sign-in is active, for at most 24 hours, and stops working when the session stops.
Vivid never logs, traces or stores a receiver URL, and keeps Silo's receiver plans with `st` removed.
Diagnostics record an `airplay_video_handoff` event for the probe, the receiver request, the stream start and the reason a hand-off ended, never the stream address.
A server the receiver can't reach, such as one only reachable over a VPN on the phone, can't play on the receiver, and playback falls back to the phone.

blurbery tested the hand-off on an iPhone 16 Pro Max (iOS 27.2) with an Apple TV 4K, an AirPlay speaker and Xcode 27.1's CarPlay Simulator, against Silo, Emby and Jellyfin servers, and it worked; a real car, older receivers and AirPlay TVs from other makers haven't been tried.

### Silo direct path

A Silo plan can arrive on the server's [direct path](../cores/silo.md#direct-connections) instead of its HTTPS address.
The player then opens the plan's stream through a loopback gateway, `http://127.0.0.1:<port>/<secret>`, and nothing else about the load changes: Lucid reads the same headers, the same plan and the same relative URLs for subtitle files and font bundles.
`makeStreamRequest` is the one place that builds a Silo media URL, and it resolves against the gateway only for a plan whose attempt asked for the direct path and was answered `direct`.
A gateway that has stopped gives no request, which the load treats as a failed open.

For an original file, a gateway 421 stops new speculative requests.
The reader hands Lucid the valid bytes before that range, then reports a read error at the gap without retrying the gateway.
The player can keep playing buffered media until the failure reaches it.

Three things differ while a plan is on the direct path:

- A connection error or an early end never reopens the same route: it goes straight to a replan, which leaves the direct path for the rest of the title without spending an attempt.
- A failure of the media or the device replans on the direct path and takes the ordinary ladder, and a failure the player can't classify goes by the engine's own status; see [Playback never waits](../cores/silo.md#playback-never-waits).
- Eight seconds of buffering in settled playback replans onto the regular path, and the quality step-down that a capped quality mode would make waits until the title is off the direct path.
- A load that is slow to open asks the engine from fifteen seconds on, and only an engine with no direct path has its gateway closed, so the open fails and the load's own recovery replans.

The load is marked so that keyframe stills don't take the loopback address for the viewer's own network and read ahead with the larger local budget.
During an AirPlay video hand-off the receiver fetches its own stream from the server address; its attempt never asks for the direct path.
None of this applies to Emby, Jellyfin, downloads or a Silo plan on the regular path, which open exactly as before.

### Device heat and Low Power Mode

[PlaybackHeat](../../iosApp/iosApp/Screens/Player/PlaybackHeat.swift) reads `ProcessInfo.thermalState` and `isLowPowerModeEnabled`, and only acts in two places.
At `.serious` or `.critical`, a picture larger than 1920 × 1080 that the engine reports it is decoding on the processor is swapped for a 1080p server transcode of the same file, through the same reload a quality change makes.
It is asked once per item, only for a stream with a lower quality to go to that has shown its picture and isn't already on the 1080p or 720p mode, with nothing else in flight (no load, seek, quality change, replan, session renewal, credential reload or buffering) and, when the item's length is known, at least two minutes left; a picture VideoToolbox decodes, a download, an AirPlay receiver's stream and audio-only playback are left alone.
Once asked for it is an ordinary quality change: if the server can't deliver the transcode, playback ends as a failed quality change does.
The check runs on the player's ten-second progress tick, and the request is recorded as an essential diagnostics event with the thermal state and the picture's size.
The transcode isn't the viewer's choice, so it doesn't enrol the item in the 1080p mode's buffering fallback and isn't carried to the next episode, which works its quality out from what was playing before; if the device is still hot and that picture is again a large one decoded in software, it is asked again there.
A quality the viewer picks afterwards is theirs and carries as usual; picking the 1080p mode while heat's transcode plays reloads nothing and arms that mode's buffering fallback.
Which codecs a device decodes in software at all is settled before the stream is chosen, in `AppleDecodeCapabilities`; this only reads what the engine is doing now.
Low Power Mode never changes the picture.
Both a hot device and Low Power Mode hold the [keyframe stills](#tracks-subtitles-and-previews) back, as software decoding does, and they return by themselves once it clears.
No device has been heated to check this; the rules are covered by `PlaybackHeatTests`.

## Diagnostics and dependencies

- `DEBUG` builds read two setup switches from the local launch environment: `VIVID_SHOW_SERVER_SETUP` opens server setup at launch on iPhone and iPad, and on Apple TV `VIVID_SETUP_SERVER_URL` fills an empty server setup address when it holds an `https` URL with a host.
  Neither embeds maintainer credentials or server addresses.
- Keep development logs local, redacted and bounded.
  On-device diagnostics reports are described in [App design](../app-design.md#diagnostics-reports); they include playback failures and recent essential events but are never uploaded automatically.
  Do not expose credentials, source URLs, paths or subtitle contents in logs or report fields.
- Classify typed failures using stable kinds, with an unknown fallback, rather than matching localised error text.
- Read the shared media dependency from [project.yml](../../iosApp/project.yml) and [project-ios.yml](../../iosApp/project-ios.yml), with exact revisions and provenance in the [third-party notices](../../THIRD_PARTY_NOTICES.md).
- Keep the existing package graph and media-framework notices intact during documentation or branding work.
- Follow [THIRD_PARTY_NOTICES.md](../../THIRD_PARTY_NOTICES.md) for dependency licensing, corresponding source and binary provenance.
  Inspect the actual archive and its source mapping before distributing a new binary.
- Validate temporary media caches, data protection, cleanup and backup exclusions when changing storage or engine versions.

## Verification

For relevant changes, record the source commit, engine/package revisions, build, device, OS, server/provider, media sample and observed result.
Cover:

- startup, pause/resume, seeking, stopping and consecutive episodes;
- source/session expiry, cancellation, reconnection and server/user switches;
- audio and subtitle selection, including embedded stream zero and local selection after seeking;
- offline playback and app lifecycle transitions;
- route-specific HDR, surround audio, PiP and AirPlay where supported;
- diagnostic redaction and signed-archive contents before distribution.

State passed, failed, pending and not-run checks separately.
Retain measured results under their original builds.
Neither old audits nor this guide establish current format support or certify a release.

Lucid applies general subtitle appearance and delay preferences to its native plain-text renderer and to downloaded subtitle overlays, with the renderer's options worked out from the overlay's drawing so both look the same.
Authored ASS and bitmap subtitle styles stay intact.
Both renderers draw standard-range content over the video, so each dims what it draws by the SDR, HDR or Dolby Vision Brightness that matches the engine's output format.
The overlay scales the colours in `VividSubtitleRenderStyle`.
The engine is sent undimmed colours and the percentage in `avfoundation-sub-brightness`, which darkens everything it draws once, ASS and image-based subtitles included, and is sent again when that format changes.
Automatic audio selection uses English when the requested language is unavailable, then the file default if English is also absent.
A reload of the same item (quality change, session renewal, Silo replan or Retry) asks for the audio that's playing: the engine's track when its list lines up with the file's, otherwise the track the load asked for, since a transcode's single track is its ordinal 0 and not the file's first.
On Emby and Jellyfin the reload also says which file those track numbers came from, because a quality change can open another version of the title.
When it does, the numbers are dropped: audio starts in the viewing's language or by the usual preferences, a subtitle picked in this viewing is matched by language, and Off or an OpenSubtitles file stays.
On a packaged Silo plan the Audio menu lists the file's catalogue tracks instead of the engine's single track, so the reload asks for the ticked row's catalogue ordinal: the plan's track, or the one just picked.
An Emby or Jellyfin transcode of a file with several audio tracks lists the catalogue the same way, with the track the load asked for ticked, and a pick reloads the transcode from the same position with that track.
A reload that carries the subtitle Auto chose keeps it Auto's choice, so switching audio afterwards still runs Auto again.
Emby and Jellyfin progress reports send the playing audio's stream index and the stream index of the viewer's subtitle selection (a server file's stream index, an embedded stream's index when the file plays directly, or -1 for none or an OpenSubtitles file).
The track a skip-back replay shows isn't the viewer's selection, so while one is showing the report sends what it would send for the selection the replay goes back to (-1 for Off), under the same rules, including the transcode rule below.
On a transcode the audio is the one the session asked for, and an embedded subtitle stays as it asked.
Missing automatic subtitle language matches leave subtitles off.
The automatic subtitle choice waits until the load is established, so the engine has picked its audio track and Emby and Jellyfin subtitle files are mounted; it then holds for the item.
Auto compares the subtitle language with the playing audio's stream tag, or, when the stream has no usable tag, with the catalogue language for that audio track.
When the engine's track can't be matched to the catalogue (nothing selected, or a transcode whose audio tracks don't line up with the file's), it uses the audio ordinal from the Silo plan or the load request instead, unless the viewer has switched audio since the load.
On a packaged Silo plan, or an Emby or Jellyfin transcode that lists the catalogue, the ticked row is a catalogue track, so Auto reads that track's catalogue language.
Only when no ordinal is left, or the ordinal doesn't name a catalogue track, does it use the file's only audio language.
Audio whose language still can't be told gets the full track, as foreign audio does.
An audio switch runs the automatic choice again with the new audio, in every mode, unless a subtitle was picked for the item.
A Silo replan (an audio switch, quality change or route change) reloads the engine with subtitles off, so a picked embedded track is re-armed by its stream index and an automatic one is chosen again once the new tracks are in.
After every load, the current subtitle style and delay, including an OpenSubtitles file's own offset, are applied to the new engine.
Playback settings show Automatic buffering and omit the unused lossless-audio toggle.
The tvOS detail subtitle control uses the same anchored native menu as More, with the selected Play episode/file as its inventory context.
Intro, recap and credits actions share fixed bottom-trailing clearance and Liquid Glass styling on each platform.
