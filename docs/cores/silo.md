<p align="center"><img src="../branding/vivid-mark-silver.png" width="96" height="96" alt="Vivid silver logo"></p>
<p align="center"><strong>Vivid</strong></p>
<h1 align="center">Silo server core</h1>
<p align="center"><a href="../README.md">Documentation</a> · <a href="vivid.md">Vivid core</a> · <a href="../server-connections.md">Server connections</a></p>

---

The Silo server core connects Vivid to a Silo server.
It supplies server data and playback sources to the [Vivid core](vivid.md); it does not own a separate player or duplicate Vivid’s controls.

Silo is one of the implemented server connections, alongside Emby and Jellyfin.
“Core” describes its responsibility in the app; the existing source still contains Silo-specific models and calls in shared code, so this documentation does not claim the separation is already complete.

## Next Up with Continue Watching

On Silo, **Remove Show from Continue Watching** takes the whole series off Continue Watching and Next Up without clearing its watch history.
Watching an episode again brings the show back into consideration for both rows.
Removing a movie affects only that movie.
On iPhone and iPad, a brief **Undo** puts the card back with `DELETE /api/v2/home/dismissals/{surface}/{item}`, which brings the whole show back.
After Mark as Watched, Undo compares the title in `GET /api/v2/progress` with how the mark left it, then marks it unwatched and sends its old place to `POST /api/v2/sync/progress`.
The old place comes from the same route: the 200 titles that changed last, and the 200 part-watched ones, read as the card's menu opens.

Silo decides whether Next Up episodes join its Continue Watching section from the profile's `ui.next_up_mode` setting (`combined`, the default, or `separate`), when it builds Home.
Vivid reads that setting from the server for each server and profile, and never changes it.
Unlike Vivid's other `ui.*` settings for Silo, it isn't kept on the device or synced through iCloud.
When Silo already combines the rows, **Combine Next Up with Continue Watching** in Settings > Home shows as on and can't be changed, with a note that the server already does it.
When Silo keeps them separate, the switch is Vivid's own, saved with the Home layout for that server and profile: Vivid merges Silo's Continue Watching and Next Up rows itself, as it does for Emby and Jellyfin, and [See All](../server-connections.md#see-all-on-home) pages Silo's Continue Watching section, then its Next Up section, by their own IDs (Next Up alone when Silo sent no Continue Watching row).
Without a separate Next Up row, nothing is merged, so a switch left on after Silo started combining the rows changes nothing.

## Upcoming episodes in a season

On iPhone, iPad and Apple TV, a season's episode cards include the episodes still to air, in episode order, when the Silo server lists them.
They come from the same `unavailable-episodes` list as [missing episodes in Next Up](#missing-episodes-in-next-up), read when a page opens, its season changes, a new day starts or the viewer comes back to the app, and not at all for a series Silo calls ended.
Only episodes airing today or later, by the device's own calendar day, are shown; aired episodes that no library has stay hidden.
Silo leaves out episodes with no air date, so a season can still be longer than its cards.

[UpcomingEpisodes](../../iosApp/iosApp/Components/UpcomingEpisodes.swift) keeps them apart from the page's own episode lists and joins them only where the cards are drawn.
Play, Next Up, Shuffle, the queue, downloads, watched changes and episode counts never include them.
Every upcoming card shows the series' background, because Silo has stills for only some of these episodes; a season or episode page may ask for the series' details to get it.
When the series has no background, or its details can't be read, the cards show a film symbol instead.
An upcoming card can't be opened or played and has no menu; on Apple TV it still takes focus.
Once a library has the episode, it replaces the upcoming card the next time either list is read: when a card's episode has left Silo's list, Vivid reads the season's own episodes again before the card goes.
A season whose own episodes haven't loaded shows no upcoming cards.
Emby, Jellyfin, older or v1 Silo servers, a list that is turned off and a failed read show the season as before.

## Missing episodes in Next Up

Silo's ordinary episode lists leave out an episode that no library has a file for, so on their own they can't show that [Next Up](../playback/README.md) is about to pass over one.
Newer Silo servers (from 16 December 2026) keep those episodes in a separate list for each season, and [SiloMissingEpisodes](../../iosApp/iosApp/Networking/SiloMissingEpisodes.swift) reads it for the player and for [upcoming episodes](#upcoming-episodes-in-a-season).
Vivid first asks `GET /api/v2/capabilities/unavailable-episodes`, and reads the list only when the answer is `available` and doesn't refuse the profile.
An administrator can turn the list off, which makes that answer `disabled`.
The list is `GET /api/v2/catalog/items/{season}/unavailable-episodes`, and Vivid treats every episode in it as having no file.
Only an aired episode between the one playing and the next one counts, and the list never changes which episode is next.

Vivid asks after it has chosen the next episode, and only when that isn't simply the next number in the same season.
It reads one season at a time from the one playing, and stops at the first missing episode.
When the next episode is in the same season, it also reads the series' season list, for the season's ID.
Offline playback, shuffle, queued titles and specials never ask.

Next Up waits up to three seconds for all of this before it offers the next episode, so a late answer can't leave a countdown running past a gap.
An older or v1 server, a list that is turned off, an error or a slow reply means no gap, and Next Up goes straight on.
A server without the route is asked once for each sign-in and profile until the app restarts.
The two `unavailable-episodes` requests keep the account and profile from when Vivid checks for the list, aren't sent if either has changed since, and never refresh the session.

Silo's season list leaves out a season with no files at all, so Next Up doesn't notice when a whole season is missing.
This has not been verified against a live Silo server.

## Where a series' Play carries on

When a series page opens, Vivid reads the profile's last 50 watched episodes (`POST /api/v2/catalog/query`, sorted by `date_viewed`).
When there are 50 and fewer than two different ones are the series' own regular-season episodes, it asks again with a `show_title` rule.
A server that speaks only v1, or doesn't know that rule, keeps the first unwatched episode for a series outside those 50.
Whichever of the two takes over two seconds isn't asked again for ten minutes.
When the episode finished last ends its season, Vivid reads that season's `unavailable-episodes` list first, so a missing finale isn't passed over; without that list Play keeps the first unwatched episode.

## Advisory age

Silo can hold an advisory age for a movie or series: the age a service such as Common Sense Media suggests it for.
Its v2 item detail sends it as `advisory_age` (a whole number) with `advisory_source` (`commonsense` or `mdblist`), always together and beside `content_rating`.
Vivid shows it on the movie and series pages of iPhone, iPad and Apple TV after the content rating as a parent and child symbol and the age, such as "13+", and VoiceOver names the service; [App Design](../app-design.md#detail-pages-and-validation) describes each layout.
Posters, Home, the Spotlight, Search, filters and a profile's limits are unchanged, and Emby and Jellyfin have no advisory.

The advisory is a recommendation, not a certification.
It never replaces the content rating, it has no box around it, and VoiceOver names who suggested it.
Silo looks ages up a few at a time, so a title without one hasn't been looked up yet and its page says nothing either way.
An advisory from a source Vivid can't name, one outside the ages 1 to 21 or one without its source shows nothing.
Silo's frozen v1 detail leaves both members out, so a server Vivid talks v1 to shows none.

Vivid has no setting for it and sends nothing extra: a page shows the age whenever the detail it already loads has one.
Ages come from Silo's MDBList metadata plugin, which needs an API key, so a server without one has none to send.
Silo's own `catalog.show_advisory_age` profile setting, off by default, decides what Silo's apps show, and Vivid doesn't read it.
This has not been verified against a live Silo server.

## Server ownership

The Silo server core handles Silo discovery/setup, username/password login, [Device Sign-In](#device-sign-in), account and viewing-profile identity, authenticated requests, library metadata, playable versions and track metadata, playback-session negotiation, renewal and Silo-specific realtime events.
It translates playback progress and watched state into Silo requests; the server persists those records.
A realtime payload field read as a whole number is skipped when it isn't a finite number within the integer range, so a malformed payload can't crash the player.
A command whose `deadline_ms` isn't a whole number in range fails to decode and is ignored.

A Silo account with several viewing profiles can give each household member their own saved card, bound to that viewing profile.
Once Vivid has loaded a card's viewing profile, every Silo card, the primary profile's included, is labelled with that profile's name in Silo rather than the sign-in username.
Household → Search for Accounts adds the other profiles through Silo's device sign-in, approved by the signed-in session, so no password is needed.
See [Silo household profiles](../server-connections.md#silo-household-profiles).

### Device Sign-In

Accounts without a password, such as ones that sign in to Silo through OIDC with a passkey, sign in with Silo's device sign-in.
Vivid calls the choice Device Sign-In, and password sign-in stays beside it unless the server takes no passwords (below).
When the server's capability document (`GET /api/v2/auth/device/capability`) reports `available`, the first-run sign-in form offers it on iPhone, iPad and Apple TV (a round Device Sign-In button under Sign in on iPhone and iPad, a Use Device Sign-In row on Apple TV), and so does the sign-in page of a server being added on iPhone and iPad.
Add Profile, Sign In and Update Login on a Silo profile offer it too; there the button shows without asking the server first, and a server without device sign-in shows "Device Sign-In isn’t set up on this Silo server." when the code is requested.
Those editors still ask the server whether it takes passwords when they open, and again once typing in the address pauses, to decide whether to show the password fields.
None of them needs the password field filled in.

A server can turn local password sign-in off so that everyone signs in through an OIDC provider.
Silo's v2 provider list (`GET /api/v2/auth/providers`) then reports `password_login` as false, and Vivid hides the username and password fields wherever Device Sign-In is offered, so Device Sign-In is the only choice unless the server also offers [network sign-in](#network-sign-in).
On the first-run sign-in form and the sign-in page of a server being added, with no network sign-in on offer, the page says the server doesn't use passwords and Use Device Sign-In becomes the main button; its code screen offers Cancel instead of Use a password instead.
In Add Profile, Sign In and Update Login on iPhone, iPad and Apple TV, the username and password fields and their sign-in button are left out, and a typed address is checked once typing pauses.
While only the path or scheme of the address is edited the last answer stays, so the fields don't flash back; another host or port shows them until it answers.
On Apple TV, focus moves to Device Sign-In only when it was on a field that went away.
Vivid asks both questions together and hides the fields only when the capability document also reports `available`.
A server with an LDAP provider still reports `password_login` as true, because LDAP takes a username and password.
An older server that doesn't report `password_login`, a failed check, and a server without device sign-in all keep the password form.
Silo reports this for the whole server, so break-glass admins, who keep their password, also can't use it in Vivid.

Vivid starts a request with this device's name and platform and shows the eight-digit code Silo returns.
On Apple TV it also shows a QR code of the server's approval page (`verification_uri_complete`), and names the plain address (`verification_uri`) for typing the code in on another device.
The user scans it, signs in to Silo's web app with their provider and approves the Apple TV.
On iPhone and iPad, Vivid opens that approval page in the system browser sheet (`ASWebAuthenticationSession`, sharing Safari's sign-in and passkeys), so someone already signed in to Silo in Safari only has to approve.
Closing the sheet doesn't end the sign-in: the code and the address stay on screen for approving from another device, with a button to open the page again.
Vivid closes the sheet itself once the code is approved, cancelled or replaced.

Vivid polls as often as the server asks (`interval`, then each reply's `poll_after`), but never more than once a second, until the request's `expires_at`, and follows a later `expires_at` when a pending reply gives one, measured against the server's clock rather than the device's.
A wait longer than the time left ends at the expiry, so one last poll still happens.
If the time left is too large to count in whole seconds, Vivid rejects the reply and stops polling.
A temporary failure while waiting (no connection, a timeout, rate limiting or a server error) keeps waiting.
After a rate limit response, Vivid doubles waits below 30 seconds up to a maximum of 30 seconds.
It keeps longer intervals as supplied, even when the next poll falls at the code’s expiry.
Silo hands the tokens over once, on the poll that reports `approved`, so Vivid saves the session from that reply, exactly as it saves a password sign-in.
The first sign-in then enters the account's viewing profile, or asks which one when there are several.
Sign In and Update Login keep the card's profile and refuse an approval from a different Silo account, and a signed-out household member's card can sign in again this way.
A denied, expired, already used or cancelled code offers a new one.
Cancelling, leaving the page or asking for a new code withdraws the old one (`/auth/device/cancel`), and an approval that arrives after that is signed out again.
Once the code is approved, the code screen can't be cancelled or replaced while the session is saved.

When the server supports session binding, each request carries the SHA-256 of a 32-byte secret Vivid makes for it, and every poll sends the secret, so a copied device code can't collect the session.
The requests go to the user's own Silo server only.

> [!NOTE]
> Silo builds the approval link from its public URL setting.
> Without one it uses the address Vivid connected with, so a server added by a LAN address gives a link that only opens on that network.

An approved session that Vivid then can't save, for example because the approval came from a different Silo account, isn't kept: Vivid asks the server to sign it out.
If Sign In or Update Login saved it to the card but couldn't make it the active session, the card first gets its earlier session back, or loses the saved session if it had none.
If that fails too, the new session may stay saved on the card, and choosing a signed-in card that isn't the active one may then use it if the sign-out didn't go through.
When an account switch is holding requests back at that moment, Vivid asks again in the background once requests go out, up to five tries in all, then gives up.
Signing out is best effort: if the server can't be reached, the session stays valid on the server until it reaches the server's session lifetime (`auth.refresh_token_expiry`, 30 days by default).
If the connection drops on the one poll that collects the session, the next poll finds the code already used, and Vivid says the approval was lost and offers a new code.

Device Sign-In was checked on 8 December 2026 on the Apple TV 4K (4th generation) simulator (tvOS 27.2) and the iPhone 18 Pro simulator (iOS 27.2), against a local Silo server built from `Silo-Server/silo-server` `main` at `b121178`, with a password account.
On Apple TV, the first-run form showed the QR code and code, and approving in Silo's web page opened Home.
On iPhone, the first-run form opened the browser sheet, which closed itself once the code was approved, and Home opened.
In the iPhone profile editor's Update Login, cancelling the system's consent alert kept the sign-in waiting, declining in Silo showed "Sign-in wasn’t approved." with Get a New Code, and approving the new code updated the same card without adding another.
Opening the browser sheet didn't cancel the sign-in, and the approval page opened again after the sheet was closed by hand.
The server's records showed the session binding checked on those requests, the requests ending as consumed or denied, the sessions marked as device sign-ins, and those sessions refreshing through `/auth/refresh`.
Not yet checked: the QR code in the Apple TV profile editor, Add Server on iPhone, iPad, physical hardware, and an account that really signs in with OIDC or a passkey.
The server refuses to turn password login off without an OIDC or LDAP provider configured, so the test account kept its password.
The request, reply, waiting and code-screen logic is covered by unit tests.
Hiding the password form is covered by unit tests of the provider list reply and the offer, and hasn't been checked against a server with password sign-in turned off.

### Network sign-in

A Silo server with a network access plugin, such as Tailscale, already knows who owns a device that reaches it through that network, so its owner can sign in with one tap and no password, code or browser.
Silo's v2 provider list then has an entry with the mode `network`, the owner's name and a `network_sign_in_path`.
Silo lists it only to a request that came through the plugin's own address, so nothing changes on a LAN or public address, on a server without the plugin, or on Emby and Jellyfin.
Vivid makes no extra request to find out: it reads the list it already fetches for `password_login`.
It skips an entry it can't read, and only posts to a path shaped like `/api/v2/auth/network/<number>/sign-in` under the address being signed in to.
It follows redirects from there as a password sign-in does.

The first-run sign-in page on iPhone, iPad and Apple TV, and the sign-in page of a server being added on iPhone and iPad, then lead with Continue as the owner's name, via the network's name, or Continue with the network's name when Silo gives no owner.
The password form, and Device Sign-In when the server has it, stay one tap away: round Password and Device Sign-In buttons on iPhone and iPad, and Use a password instead and Use Device Sign-In on Apple TV.
On Apple TV the password form offers the way back to the network sign-in in place of Device Sign-In, because its row has room for one of them.
Someone who has already typed something when the list arrives keeps the password form, and so does someone on iPhone or iPad who has tapped into a field.
A server that takes no passwords shows no password choice.
Add Profile, Sign In and Update Login don't offer it.

Vivid sends the sign-in once, with an empty JSON object, and saves the session as it saves a Device Sign-In one.
A reply without both of its tokens is refused before anything saved is touched.
Vivid asks the server to sign out a session that arrives after the page was left, or that it can't save.
That is best effort, as it is for [Device Sign-In](#device-sign-in): if the server can't be reached, or the reply is lost because the connection dropped or an account switch cancelled it, the session stays valid until it reaches the server's session lifetime.
If a saved server moves to another of its addresses while the page is open, the button may no longer work there; Silo refuses it and the other ways to sign in stay.
A refusal stays on the page with the other ways to sign in still there.

> [!NOTE]
> Silo decides which account the owner gets.
> Someone whose existing account isn't linked to the network may get a new, empty account while the server's account creation is on, so link it in Silo's web app first.
> Silo also ends these sessions when the person is removed from the network.

The provider list, path, reply, refusal and form logic is covered by unit tests.
It hasn't been checked against a real Silo server with the Tailscale plugin.

Silo Protocol V3 is a Silo contract.
On Apple TV 4K, iPhone and iPad the playback capabilities declare every codec Lucid Engine plays (`declared` video evidence), and Lucid chooses hardware or software decoding when the file loads.
Vivid asks VideoToolbox once whether the device decodes AV1 in hardware (`VTIsHardwareDecodeSupported`).
Without it, as on chips older than the A17 Pro and M3, the capabilities add a `video_decode` entry with the AV1 software limits: Main profile, 8 or 10-bit, 1080p, 30 fps and 3 Mbps.
Silo reads such an entry as a limit on that codec's declared claim, so it transcodes AV1 outside those limits, such as 4K, 1080p60 or a bitrate over 3 Mbps, instead of sending the original, and leaves the other codecs unbounded.
A device with AV1 hardware sends no entries.
Silo checks the file's total bitrate when its video track has none, and a file with no stored AV1 profile doesn't match Main, so either can be transcoded even inside the limits; if the server or account can't transcode, AV1 outside them won't play.
VP9 isn't probed: its VideoToolbox decoder is a supplemental one that reports no hardware unless the app registers it, and Vivid doesn't, so VP9 keeps its declared claim as before.
Apple TV HD, the simulators and downloads send their platform-attested list, which carries the same AV1 limits; since the AV1 entry lists 8-bit as well as 10-bit, an 8-bit AV1 file inside them can now play or download as the original there instead of being transcoded.
These limits are covered by capability tests only; which devices report AV1 hardware hasn't been checked on hardware or against a live Silo server.
Vivid’s capped quality modes translate into its existing resolution and bandwidth-cap fields; local mode identifiers are not sent as server quality names.
A quality in a plan can come without a bitrate, when Silo doesn't know one; Vivid shows its name alone and sends no bandwidth cap for it.
A buffering fallback uses the existing replan operation at the current position with the selected tracks.
No production server deployment or configuration change is required for these client controls.
Other server cores map their own APIs into Vivid’s inputs.
Credentials, caches and session identities stay scoped to the selected server and account.

Progress on Silo names the file last played and that file's edition (`last_file_id` and `last_edition_key` on the watch and catalogue item responses), which decide the edition a title opens on.
`effective_version_edition_key` on the same responses only repeats `last_edition_key`, and Silo stores no edition for a series, so Vivid doesn't read it.
Silo saves a session's position when it stops, which is where it was asked to start if nothing was reported, so a session that never reported a position, was refused or may not report ends at zero, which Silo never saves.
A v2 server takes that zero as the stop's own final sample, in one request.
A v1 server's stop takes no sample, so the zero goes first and the session is only stopped once the server has it.
Known limit: if a v1 server gets neither the zero nor its one retry, Vivid leaves the session to expire, and the server can then save where it started or was last moved to.
Stopping it instead would save that for certain.
A session a replan moved to another edition's file is closed the same way, whatever else is wrong with the answer.
These zeros are for ordinary players, whose sessions Silo keeps the progress of.

Live's titles use `progress_persistence` instead.
Every start from a player that leaves no trace sends `client`: the first one, a recovery or renewal, a change of quality, track or edition, the direct path, and an AirPlay receiver's.
Silo then saves no position, history or scrobble from the session, whether it's stopped or only expires, and a replan keeps what its session started with.
Silo refuses such a start without a `start_position`, so Vivid always sends one, zero included.
Its reports carry the real position, which Silo only shows in its list of what's playing, and it's stopped without a zero.
Silo doesn't count a finished title either, so Vivid marks it watched through `/watched`, once for the title however many sessions it took, and again only if that request failed.
No fallback is needed: Silo gained the field in the same change as the neutral Protocol V3 contract, and Vivid refuses to play from a server without that contract.
An ordinary start leaves the field out, which is Silo's own policy.
This was read from Silo's source and tested with a stand-in server.
On 28 December 2026 a live Silo server kept its progress and history unchanged through the preview, full screen, the next title and Vivid being closed mid-title.

## Shared player boundary

Vivid owns the controls, focus, seeking, loading UI, resume/next-episode presentation and track-selection experience.
The Silo core provides the source, metadata and server operations those features need.
Player fixes belong to Vivid unless the defect is in Silo’s data or protocol translation.

Skip-marker selection belongs to Vivid.
Silo supplies the selected file's intro, credits and recap markers.
While the Intro & Credit Skipper is on, an episode's TheIntroDB markers take priority, preferring TMDb identity and falling back to IMDb; IntroDB fills any kind TheIntroDB lacks using series IMDb identity and episode numbering, and the selected-file markers fill only what neither has.
While it is off, only the selected-file markers are used.
The connection supplies those identifiers.
Item-level markers from other editions and realtime marker updates do not override the selected file.
See [marker timing](../playback/architecture.md#introdb-marker-timing).
No Silo server configuration is changed by that client behaviour.
Silo has no cinema intros: its API lists a title's trailers for the detail page but nothing to play before a movie, so Settings > Playback > Cinema Intros isn't offered on a Silo server.

The player's Audio menu lists the tracks Lucid finds in the opened media when the plan plays the original file (`original_http`).
Silo packages every other delivery (`server_remux_progressive`, `server_remux_hls` and `server_transcode_hls`) with only the plan's selected audio stream and without stream titles or languages, so the opened media holds a single unnamed track however many the file has.
On those plans the menu lists the selected file's audio tracks from the catalogue instead, with the title, language, codec and channels the catalogue gives them, and ticks the track the plan names in `selected_tracks.audio`.
The delivery decides this, not a track count, so a file with one audio track also shows its catalogue name.
Once the engine lists tracks, the catalogue stands in only when it lists audio for the file the plan plays (`effective_media_file_id`); otherwise the menu keeps the engine's list.
While the engine lists no audio tracks at all, the catalogue's tracks are listed on any plan, `original_http` included, until the engine's own list arrives.
Choosing an audio track on a Silo plan sends the track's catalogue ordinal to the server as a `track_change` replan rather than switching the engine's track, and the menu follows the plan that comes back.
During an AirPlay hand-off there is no replan: the receiver's stream is restarted with that track instead (see [AirPlay video](../playback/architecture.md#airplay-video)).
Emby and Jellyfin transcodes list the catalogue through the same code, but a choice there reloads the stream; a Silo plan's own rules are as above.
While the catalogue is listed, the Info panel's audio badge and Apple TV's Audio details describe the ticked catalogue track, which is the source track rather than the stream Silo converted it to; Stats shows what the engine plays.
This is covered by unit tests, was read against Silo's server source and was checked in the iPad simulator against a live Silo server; it has not been checked on a physical device or Apple TV hardware.

A `server_remux_progressive` stream is piped with no byte ranges, so its URL always starts at the plan's origin: where playback started, or the last seek or skip that re-anchored it.
The plan says so with `can_seek_anywhere` false, and Lucid can't seek forward from that origin.
So when such a stream ends early or drops its connection, Vivid doesn't reopen the same URL, which would rewind playback by everything played since the origin.
It asks Silo to re-anchor the same route at the playback position instead (`seek_reanchor`), within the same limits as a reopen, and restores a second subtitle once a new plan commits, as a reopen does.
A re-anchor that can't start, such as during an AirPlay hand-off, falls back to the reopen.
If Silo refuses the re-anchor or answers with another route, Vivid sends the failure replan a failed reopen sends, so the route ladder still applies.
When Silo refuses that one too the item ends on the original failure; a plan the engine turns down ends on its own error, as with any replan.
An expired token keeps the reopen, which checks that the token really changed and stops at Retry when it didn't, so on a remux that recovery can still resume at the origin.
A server that doesn't offer re-anchoring (`seek_reanchor_v1`) keeps the reopen too.
A plan whose timeline can seek to the position, such as the original file, keeps the same-route reopen, and so do Silo's HLS streams, whose segments the engine can reach one by one.
This is covered by unit tests; the re-anchor after a real dropped remux hasn't been checked against a live server or on Apple TV hardware.

The old stream plays on while Silo prepares an audio, quality or output change.
A seek made meanwhile is repeated on the replacement, which otherwise opens where the change was asked for; if Silo refuses the change but the old stream is still allowed, that stream simply carries on.
A second subtitle comes back on the replacement when it plays the same file and has that track, and is otherwise cleared from the menu.

Silo ends a session that stays paused past the administrator's timeout (15 minutes unless it's changed in Silo's playback settings), and an administrator can end one too.
From then on the session's progress, replan and control-ticket requests answer `410`, and its media requests are refused.
Silo's contract is that the player leaves instead of starting a new session, so Vivid stops at the Retry screen with the reason as soon as a progress report (every ten seconds) or a replan hears it.
Retry starts a fresh session where playback stopped.
After the paused timeout the screen is headed Paused and the button is Resume, which does the same.
Diagnostics record that exit as `playback session ended by server`, not as a playback failure.
The `410` answers themselves aren't recorded as app errors either; their recent-events line carries the reason code as its `error_code`, and any other `410` is still recorded.
A replan still out for the ended session is retired, and a remote seek, play or play/pause that names it is refused, so neither can start playback again.
The same check covers a session that was replaced: a remote command for any session other than the one playing (the AirPlay receiver's during a hand-off, when the phone's attempt is retired) can't start, move, pause or close playback, while on the Retry screen, with nothing playing, an administrator's stop or terminate still closes the player.
Vivid lists `paused_timeout_v1` in every start and replan of its own player, so a paused timeout answers `playback_session_paused_timeout` and the Retry screen says the pause ran too long; an administrator's end, or a paused timeout on a server that doesn't know the feature, answers `playback_session_ended` and shows the server's own message.
The AirPlay receiver's attempt keeps its own short feature list without it, so a paused timeout there shows the server's message.
A finished item left on its end or Next Up screen only stops reporting progress: it doesn't turn into a Retry screen and records nothing in diagnostics.
The control socket stops asking for tickets once Silo gives that answer.
A session that is only missing (`404 playback_session_not_found`, such as after a server restart) is still renewed at the playback position.
This is covered by unit tests and was read against Silo's server source; it hasn't been checked against a live server or on Apple TV hardware.

Vivid asks Silo for a new plan when the audio output the plan was made for really changes, such as to another TV or AirPods.
An Apple TV going to sleep briefly has no output at all, which isn't a new one, and tvOS suspends Vivid before Silo can answer.
So on Apple TV Vivid compares the output, and asks for a plan if it's a different one, only once it is active, an output exists, the device has a network and no load or replan is busy.
Until then the check stays pending and the current stream plays on, with no time limit on the wait for a network.
A replan on Apple TV that got no answer because Vivid wasn't on screen for some of it is sent once more, unchanged and with the same request ID, so if Silo had already handled it Silo sends the same answer again.
Vivid sends it once it is active and the device has a network, or after 30 seconds of being active without one.
If that request fails too, it is handled like any failed replan: a session that is only missing is renewed as above, and otherwise playback ends on the Retry screen.
After a long sleep the answer, or the next progress report's, is usually that the session has ended, and Vivid leaves with the reason as above.
iPhone and iPad play in the background, so there a changed output is planned for straight away, unless an AirPlay hand-off owns it.
This is covered by unit tests; a real sleep and wake hasn't been checked on Apple TV hardware.

On an `original_http` plan Vivid reads chapters and embedded subtitle tracks from the opened media.
Silo's HLS streams and remuxes carry no subtitle streams, so there the file's embedded text tracks come from the plan's sidecar items instead, as described below.
The optional OpenSubtitles plugin adds user-selected temporary SRT downloads through Vivid’s shared player.
Silo's external subtitle files (text files the playback plan lists with `source: external` and a sidecar URL) appear as player rows and in the detail-page subtitle menus.
Vivid fetches one only when it's chosen, with the account's bearer sent only to the API origin, and renders it locally; the choice is never sent to Silo, so it can't change the server's plan, and replacement loads of the same file re-apply it on the device.
A detail choice applies only while the catalogue and the plan list the same external files, checked by count, language, format and name.
Subtitles Silo stores for a file (downloaded from a provider, uploaded, or made by its AI, which the plan lists with `source: downloaded` after the file's own tracks) work the same way when they're text (SRT, WebVTT, ASS or SSA): player rows fetched only when chosen, never sent to Silo, and re-applied after replacement loads.
Silo pins each one's URL to its stored row with `downloaded_subtitle_id`, so Vivid finds a stored subtitle by that ID rather than by its index, which moves when an earlier one is removed.
The catalogue doesn't list them, so detail pages read them from `GET /api/v1/subtitles/{file}` (v2 `listStoredSubtitles`) and add them to the subtitle menu and the Auto preview after the file's own tracks, with the plan's label (release name and provider); a detail choice of one is applied only when the plan lists that stored ID.
When Silo finishes making a subtitle during playback, its `subtitle_ready` event adds the row straight away.
Stored bitmap files have no sidecar and aren't offered.
On a Silo server with subtitle translation turned on (`GET /api/v2/subtitles/ai/status` answers `enabled`), the player's subtitle menus offer Translate Subtitles: the viewer sets the language, then picks one of the plan's text tracks.
The file's own text streams can be translated, and so can SubRip and WebVTT files beside the media or stored by Silo; ASS files and bitmap tracks aren't listed, because Silo turns them down only after the job has started.
The language starts as the Subtitles language setting, or Vivid's language when that names none, and the menu keeps the last one chosen while the player is open.
Vivid sends one `POST /api/v2/subtitles/ai/translate` with the file, the track's combined index, both languages, the playback session's ID and the playhead, so Silo translates from where the viewer is watching and sends the lines over that session's realtime channel (`subtitle_translation_started`, `subtitle_translation_cues`, `subtitle_translation_completed` and `subtitle_translation_failed`).
The lines fill a live track that Vivid's subtitle overlay draws like a subtitle file's, with the viewer's styling, position and delay; playback isn't paused, and the track's row reads "Translating… 42%" until Silo finishes.
Progress stays between 0% and 99% until the stored subtitle arrives, even if Silo reports more lines done than the total.
Silo then stores the subtitle and names it in the completed event, and that stored subtitle takes the live track's place as an ordinary row, which reloads and later sessions list too.
While the live track is showing, Vivid fetches the stored file first and switches once it has loaded, so the lines don't blank in between; a viewer who has picked another subtitle or Off keeps that choice, and the live track just goes.
If the stored subtitle doesn't get a row in this session, or its file can't be fetched, a live track with lines stays as it is, and an empty one is removed after 20 seconds, with a notice that the subtitle will be listed next time when it has no row.
Silo sends lines only to the session that asked, so Vivid also asks for the job's state every five seconds (`GET /api/v2/subtitles/ai/jobs/{id}`), which gives its progress and how it ended.
When Silo joins the request onto a job another session already started (`live_delivery_attached` is false), this session gets no lines: the row shows the job's progress, and the subtitle appears when the stored one arrives.
The same goes for a dropped channel, and after a replacement load the live track keeps the lines it has until the stored subtitle arrives.
A job read that fails (offline, a timeout, a restarting server) is asked again without ending anything.
Only Silo no longer having the job ends it: a live track with lines stays as it is and stops showing progress, and an empty one is removed with the failure notice and the earlier subtitle put back.
The job works forward from where it started and then wraps round to the beginning, so a seek to a part Silo hasn't reached shows no lines until it gets there.
A request Silo turns down (the account's translation limit, translation turned off or not set up) or a job that fails removes the live track and says why in a notice.
If the live track was still showing, the subtitle that showed before it comes back, found by its stored ID or stream index when a reload has moved its row; another subtitle, or Off, picked since then is left alone.
Picking another subtitle, or Off, leaves the job running on the server, and its subtitle is still stored and offered when it's done.
In a Prism session each device translates for itself: nothing is paused and nothing is sent to the group.
Translate Subtitles isn't offered for a download or during an AirPlay hand-off, and Picture in Picture shows the stored subtitle but not the live track.
A translation Silo has finished is one of its stored subtitles, so a download made afterwards saves it with the others.
Emby and Jellyfin have no translation in Vivid, and Apple's on-device Translation framework isn't used.
This was checked with unit tests only: it hasn't been run against a live Silo server with translation turned on, in a simulator or on a device.
While the stored file plays (`original_http`), embedded tracks come from the media, not from Silo's extracted sidecars.
Silo makes its HLS streams and remuxes without subtitle streams, and Vivid doesn't ask for HLS subtitle renditions, so on those plans the player lists the file's own text tracks from the plan instead: the `source: embedded` items Silo serves as a WebVTT or ASS sidecar.
They take the place of the engine's embedded rows, with the plan's label, language, codec and default, forced and SDH flags, and are fetched only when chosen, by hand or by Auto, like the other Silo files.
The choice is never sent to Silo, so it needs no replan, and it's carried across reloads by the track's stream index in the file (`embedded_stream_index` in the sidecar URL), so it survives a move between a server stream and the stored file.
A track fetched this way can't be the second subtitle, and authored ASS fonts aren't fetched.
Silo reads the track out of the media file on request and can answer `503` with `Retry-After` while it's busy, which Vivid waits out once; a file that still can't be fetched turns subtitles off with a notice and can be chosen again.
Embedded bitmap tracks (PGS, VobSub and DVB) aren't listed on those plans: Silo serves PGS only as a `.sup` file, which Vivid can't draw from a file, and the others only by burning them into a transcode, which Vivid doesn't ask for.
A bitmap track picked while the stored file plays is therefore dropped when playback moves to one of those plans.
This path was checked in the iPad simulator against a live Silo server on an HLS transcode; a resumed remux, a failed or busy fetch, the AirPlay hand-off, physical devices and Apple TV hardware haven't been checked.
Server appearance settings and skip markers do not supply the player’s subtitle or chapter inventory.
Phone-assisted Apple TV setup is removed.
The Silo address page [lists Silo servers on the home network](../server-connections.md#server-type-detection), which is separate.
Every platform opens the username/password form, which offers [Device Sign-In](#device-sign-in) when the server has it, or Device Sign-In alone when the server takes no passwords.
A server reached through a network that knows the device's owner leads with [network sign-in](#network-sign-in) instead.
Manual account login and the TV remote-playback receiver remain distinct active paths.

On iPhone and iPad, AirPlay to a video receiver is offered only on native v2 Silo servers, and starts a separate v2 playback attempt for the receiver (see [AirPlay video](../playback/architecture.md#airplay-video)).
Its capabilities leave out `header_authenticated_media_v1` and `authorized_media_origins_v1` and offer only what the receiver plays: HLS with H.264 (up to 1080p) or HEVC (up to 2160p) video and AAC, AC-3 or E-AC-3 audio, or an original MP4, MOV or M4V file.
Dolby Vision and HDR10+ are transcoded to H.264 at up to 1080p, while HDR10 and HLG HEVC can be copied.
Silo then returns relative stream URLs carrying its signed stream reference (`st`), which Vivid resolves against the API base and hands to the receiver.
An original file carries it in the query, and HLS in the path (`/playback/transcode/{session}/st/{st}/master.m3u8`), so the playlist's relative segment addresses keep it.
Servers from before that change put it in the query for HLS too, and Vivid accepts both.
The reference isn't the account token: it only works for that playback session while the sign-in is active, for at most 24 hours, and stops working when the session stops.
Vivid never logs or stores these URLs, and keeps the receiver's plan with `st` removed from both places.
Receiver subtitles are burned in only; external and stored subtitle files and OpenSubtitles downloads don't reach the receiver.
Silo replans aren't used during a hand-off, and a replan after an AirPlay route change waits until Vivid knows whether the receiver takes video.
blurbery checked the receiver attempt against a native v2 Silo server with an Apple TV 4K.

## Downloads Silo refuses

Silo answers `409` for a download it can't serve at that moment, which may be revoked, still being prepared, or finished with its prepared file since cleaned up (`prepared_file_expired`).
Vivid doesn't rely on the reason, as a background transfer's reply carries only its status and older servers give none.
It reads the download's row instead, waits while the row is `preparing`, and shows a failure when it is `revoked`, `failed` or gone.
For any other state it sends `POST /api/v2/downloads/{id}/prepare`, which makes a cleaned-up file again under the same download and changes nothing when the file is still there, then fetches the file again.
A server without that request answers `404` or `405`, and Vivid only fetches the file again.
Each refusal uses one of the download's four retries, so a server that keeps refusing ends in a failed download with Retry.
A download counts as on the device only while it has its file, and a revoked one that has its file stays playable.
Downloads an earlier version marked revoked without a file reopen as failed and never start by themselves, so an update can't begin a batch of transfers on mobile data.
The download sync shows one as preparing while the server prepares it and as failed again once its file is ready, and Retry starts it.
A download revoked while its transfer is running is left to that transfer: it keeps the file if the transfer finishes, and shows a failure if Silo refuses it.

## Watching offline on Silo

A download watched offline sends its position with the time it was watched (`POST /api/v2/sync/progress`), and Silo keeps whichever viewing is newer.
A finish that arrives after a newer viewing on another device still marks the title watched, and the newer position stays.
Vivid counts reaching the credits as finishing, which Silo can't tell from a position, so an offline finish also owes a watched mark.
Silo v2 takes a watched mark on a title that is already watched and has a position as a rewatch being finished: it records another play and clears the position.

Silo dates a mark when it arrives, so a stop from before then counts as older and is ignored.
A title finished and then started again offline would lose its new place that way.
Vivid therefore sends a v2 server that finish as progress at the title's end, dated a second before the new stop, and then the stop, so the title counts as watched and the newest place stays, whichever device it's from.
As with any finish sent as progress, Silo adds no play to its history for it and tells no tracker connected in Silo; the trackers Vivid syncs itself still hear about it once.
If Silo still doesn't have the title as watched, as with a watched threshold of 100%, it gets a mark after all.

So before sending an owed mark to a v2 server, Vivid reads the profile's completed titles (`GET /api/v2/progress?status=completed`).
One read covers every title that owes a mark, 200 rows to a page, newest change first, and it stops once all of them are found or the rows are older than the offline viewings.
Nothing is read when no mark is owed.

| What Silo has | What Vivid does |
|---|---|
| Watched, with no position | Sends no mark. |
| Watched, with a position newer than the offline viewing | Sends no mark, so the other device's place stays. |
| Watched, with the offline viewing's own position | Sends the mark: a rewatch that reached only the credits. |
| Not watched | Sends the mark, as before, or the dated finish above when the title was started again. |
| No answer | Keeps the mark for the next sync and sends nothing that could clear a position. |

A watch Silo already has still goes on to the trackers Vivid syncs itself.
A v1 server gets every mark as before, because it doesn't count rewatches, and so do Emby and Jellyfin.
Known limits: when a finish reaches only the credits of a title Silo doesn't have as watched, its mark still clears a newer position from another device, and a viewing that starts elsewhere between the read and the mark can lose its place.

Silo can answer `200` for a batch and still fail single titles, each with its own status.
A title it couldn't save this time (a 5xx, 408 or 429) stays queued as it was, one entry for the title, and goes with the next sync.
A title it refuses (another 4xx, such as a `404` for one that's gone), or a failure with no status, leaves the queue after the usual retries unless it was finished.
`SiloOfflineProgressTests` cover these rules with a stand-in server that follows Silo's; no live server has been tested.

## Direct connections

A Silo server can let a signed-in device reach it directly over UDP instead of through its HTTPS address, which Silo calls direct connections.
Vivid follows the server: when the server offers them to the signed-in account, Vivid plays over the direct path without anyone choosing it, on iPhone, iPad and Apple TV.
There is one switch, Settings → Playback → Direct Connections, on by default.
It is shown only while the active server is Silo and the build carries the engine, because without the engine it would do nothing.
Turning it off stops the engine, withdraws this device's enrolment and leaves every request exactly as it was before the feature existed.
The switch is kept on the device and never synced through iCloud.

> [!IMPORTANT]
> The engine is in builds of Vivid from the change that moved the app to Lucid Engine release `0.2.0`.
> The app embeds `VDC.framework` from the `SiloDirect` product of Lucid Engine `0.5.3`, built with shunpike `v0.2.1`.
> Release `0.2.0` was the first to include that product.
> It is turned on in three places: the package pin in both project specs and `Package.resolved` is at a release with the product, the `Vivid` and `VividTV` targets depend on the `SiloDirect` product of the `LucidEngine` package with `link: false` and `embed: false`, and both targets set `SILO_DIRECT_ENGINE: YES` in their settings.
> The `Embed Silo direct engine (not linked)` build phase, `scripts/xcode/embed-silo-direct-engine.sh`, then copies `VDC.framework` into the app's `Frameworks` folder without its headers and signs it with the app's identity; without that setting it embeds nothing, so a framework an engine build left in derived data never reaches the app; no Swift code names the framework at build time, because Vivid looks for it in its bundle at run time.
> `THIRD_PARTY_NOTICES.md` and the in-app licences list the engine's components.
>
> A build without the framework, such as any build from before that change, has no engine: Vivid then sends no direct-connection request at all and plays exactly as before.
> It also records nothing about direct connections, in the recent-events trail or in any report.

### When Vivid uses it

Nothing below happens unless every earlier line holds, and the reason it stopped at is recorded for diagnostics.

1. The active server is Silo and the build carries the engine.
   A build without the engine stops here and keeps no record of it: no line in the recent-events trail, no value in the exit marker and no `direct_connection` section in any report.
2. The switch is on (`row_off` otherwise) and an account and viewing profile are signed in.
3. The address in use is `https` (`http_address`), is not on the viewer's own network (`local_route`) and is not a private overlay such as a tailnet: a `*.ts.net` name or an address in 100.64.0.0/10 or `fd7a:115c:a1e0::/48` (`overlay_address`).
   An address on the viewer's own network is what Silo's contract calls an active local route, and Vivid treats an overlay the same way.
4. The server's capability document (`GET /api/v2/capabilities/direct-connections`) says `state` `available`, `allowed` `true`, the `api` host `available`, and a `protocol_revision` Vivid knows, compared for exact equality (`server_disabled`, `not_configured`, `unknown_state`, `not_allowed`, `host_unavailable`, `unknown_revision`).
   A server without the route answers `404`, `405` or `501` (`server_unsupported`), a `403` is `not_allowed`, and a Silo server that only has the older v1 API is never asked (`v1_server`).
   A refusal is trusted for five minutes (thirty for a server without the route) and asked for again after the app returns from the background.
   The state becomes `starting` only once the document qualifies, so a server that keeps saying no writes one line to diagnostics, however often it is asked again.

While the engine runs, Vivid reads the capability document again when the app returns from the background and once a minute, as Silo's contract asks.
The read is conditional (`If-None-Match` with the last `ETag`), so an unchanged document costs one small request, and a minute bounds how long a server that has turned direct connections off keeps being used.
A document that no longer qualifies, a `403` or a `404` stops the engine at once without counting as a failure, and a title playing over it carries on over the regular path through the player's own recovery.
Changed engine values (the node key, the pin, the STUN servers, the receive window) restart the engine when nothing is playing.
Silo's capability invalidation event travels on its account events socket, which Vivid does not open, so the minute's read stands in for it.

Only then is the engine loaded, the device enrolled (`POST /api/v2/direct-connections/enrollment` with `connection_path` `automatic`) and the engine started.
Vivid never offers Silo's `direct_only` mode.

### The engine and the gateway

The engine is a Go library and the app does not link it.
It is embedded and loaded with `dlopen` the first time an eligible server is about to be used, at most once per process, and never unloaded.
It is loaded only after Vivid's crash capture has installed its signal handlers, so the engine's own handlers forward to Vivid's.
`scripts/ci/check-silo-direct.sh` fails a built app whose binary links the framework, that lacks the framework its spec asks for, carries its headers or the package's own `SiloDirect` framework, or has it in an extension, and CI runs it on every app it builds (see [Versioning](../release/versioning.md)).

A running engine exposes the server's direct listener as a loopback HTTP gateway at `http://127.0.0.1:<port>/<secret>`.
A plan on the direct path has its relative stream URL resolved against that gateway instead of the server address, with the same headers, so the stream, an HLS playlist and its segments, subtitle files and font bundles all go through it.
Because the plan's URL is relative, the saved address's path prefix is gone before the request reaches the gateway, as Silo's contract requires.
For original files, Vivid’s [managed reader](player-engine.md) requests ranges through this gateway unless the reader is disabled.
A gateway 421 stops new requests and prevents a seek from skipping the failure.
Lucid receives a read error when it reaches the failed range.
The secret path segment and the bound loopback address keep other apps out; the account's bearer and profile headers travel in clear over loopback only.
API calls, artwork, scrub previews, theme music and the realtime socket stay on the server address.

The node private key is made on the device, one per Silo server and account, and stored in the Keychain as a this-device-only item that iCloud Keychain, a backup restored to another device and Vivid's private iCloud vault never carry.
Signing out removes it.
If the Keychain refuses the item the key lasts for that run of the app.
Silo advises a QUIC stream receive window of up to 128 MiB; Vivid grants between 4 and 16 MiB, because the engine would hold that much beside Lucid's own buffer.
When the server gives no advice Vivid grants 16 MiB rather than the engine's own default.
The engine never maps ports on the router, and Vivid tells it about network changes itself, once the system's updates have settled for a second and only when the interfaces really changed.
It does send UDP probes to every address the server lists for itself, its LAN addresses included.

The engine starts in the background when a detail page opens or playback starts, so a first Play usually finds it ready.
It stops when the app goes to the background with nothing playing, after ten minutes with no player open, on sign-out, when the account, profile, server or address in use changes, and when the switch is turned off.
While something plays in the background or in picture in picture it keeps running.
Enrolment is renewed at half of what is left of its lease, at most five minutes after the last answer and never after the lease ends (a lease that has already ended is renewed at once, and a failed renewal backs off on its own), each new ticket goes to the engine, and a renewal is pinned to the account and profile it started for, so it can never be sent as another.
A renewal answered with a lease that is already over by this device's clock (a clock ahead of the server's) is still taken, recorded as `lease_already_over`, and renewed again two minutes later instead of at once.
Turning the switch off withdraws the enrolment (`DELETE /api/v2/direct-connections/enrollment`) when this run enrolled the device for the account in use, and also when a node key for that account exists from an earlier run, since that enrolment may still be live.
A device that never enrolled sends nothing.
Sign-out sends no withdrawal of its own and never waits for one: its logout ends the login session, and Silo then withdraws every enrolment that session made or last renewed.
If the logout doesn't reach the server, the enrolment lapses with its lease within ten minutes.

Only a return from the background does anything to a running engine.
The scene also becomes active after Control Centre, Notification Centre, the app switcher and system alerts, and none of those touches the engine or asks the server anything, so a title playing over the direct path is not disturbed.
After a real background Vivid reads the engine's status and new events first and replaces a gateway that closed at once.
A refused ticket among those events is answered there with a new enrolment, exactly as when the status poll reads one.
It then renews a lease that lapsed while the app was away, before the ticket is used again.
A suspended process runs its overdue timers as it resumes, before the scene becomes active, so the renewal loop is usually asking already: the return joins that request rather than cancelling it or sending a second.
A renewal request is cancelled only when the engine stops, and a cancelled one never stops the engine as if the lease had run out.
It tells the engine to rebind its sockets (`vdc_network_changed`) only when the path is no longer direct or the process was suspended; a rebind drops the path's evidence, so a path that kept carrying a title in the background is left alone.
The capability read comes last.

A suspension shows in the status poll's own wait between two reads: a five-second wait that took more than fifteen means the process wasn't running.
Only the wait is timed, never the read, so a capability read or an enrolment that hangs while a title plays in the background is not taken for a suspension.
Either the overdue poll runs first and notes it for the return, or the return finds the poll's wait overdue itself.
Comparing clocks can't stand in for this: the system's uptime clock stops while the device sleeps, not while one process is suspended on a device that stays awake.
The poll that follows a suspension doesn't believe a status that still says direct, because the engine hasn't yet had time to notice a path that died, so the gateway isn't handed to new starts until the return has rebound the sockets or a later read still finds the path direct.
A path that a later read still finds direct survived, and a return after that rebinds nothing.
After the return's own status read the gateway is handed out only when that read says the path is direct, the lease holds and no rebind is due.
After a lapsed lease has been renewed, the next status read decides.
Every rebind, on a return or after a network change, withholds the gateway until a status read made after it confirms the path.

A return leaves an engine that is still waiting for its first path alone, because a rebind then would throw away the probes the start is waiting on.
A start whose wait for the path ran out while the process was suspended stops the engine and waits five seconds without counting against the path (`start_interrupted`).
The scene's changes and an intent to play each start their own task, and those can run in any order.
Whether the app is in the background is therefore recorded at once, in the order the scene reports it, so the first intent after a return starts the engine even when it runs before the return's own task, and a late background task can't undo a return.
Nothing starts while the app is in the background with nothing playing.
Signing out removes every node key of the account, however it was recorded, and a key whose saved profile or server has been deleted without signing out is removed at the next launch or switch.

### Playback never waits

A start asks for the direct path (`media_transport: "direct"`) only when the engine is ready, with a confirmed direct path, for exactly the account, profile and address the start is for.
Otherwise the start goes out with no `media_transport` at all, byte for byte as before, and that title stays on the regular path: a title never moves onto the direct path mid-playback.
A plan is played through the gateway only when the start asked and Silo's plan says `direct`.
Only the player's own session bridge may ask.
An AirPlay receiver's attempt, the embedded-subtitle probe for OpenSubtitles, downloads, and Emby and Jellyfin never do.
Bringing the engine up has a 20 second budget: the capability read and the enrolment each give up when it runs out, however slowly the server answers, and the engine's own start and its wait for a path get what is left.
A path that only comes up after the budget is kept, since nothing was waiting for it.

What a failure on a direct plan does depends on what failed.

- A failure of the transport leaves the direct path for the rest of that title: a `421`, a refused or reset loopback connection, a stream that ends early, a stall, or a source the player reports as refused or unavailable.
- A failure of the media or the device (a decoder, a subtitle, the audio route, the sign-in) repeats `direct`.
  Silo then treats it as the recipe failure it is and moves down the ladder, exactly as on the regular path, and the engine is neither stopped nor counted against.
  Sending it without `media_transport` instead would be read as a path recovery and get the same failing plan back once more.
- A failure the player can't classify goes by the engine's own status.
  No direct path, or new transport failures at the gateway (a `421`, a response cut off, which is how the engine's `path_lost` and `upstream_*` errors show), leaves the path.
  With a healthy path it is taken as a media failure once, and a second in a row with no first frame between leaves the path for that title.
  That second failure doesn't stop the engine or count against the path while the engine still reports the path healthy.
  A path that is direct but not yet confirmed again after a change (`ready` false) is asked to confirm for up to two seconds and is never read as down.

Leaving the path works like this:

- The replan goes to the same session with no `media_transport`, which Silo reads as regular and treats as a path failure rather than a recipe failure, so the plan that was playing stays eligible.
- Vivid leaves the failed plan key out of the excluded keys and spends none of its eight attempts, the same shape as the proxy-origin retry.
- When the path itself failed the engine stops and direct connections pause: a minute after the first failure, ten minutes after the second and an hour after each later one.
  Nothing lasts until the next launch, because an Apple TV can run for weeks.
  The recorded state is `cooling_down` only while the pause lasts: when it ends the state becomes `off` with the same reason, and the count is kept.
- The count fades when no failure follows a pause for thirty minutes, and clears once a direct plan has played for three minutes.
- A connection error or an early end on a direct plan skips the same-route reopen, which would only wait on the same path again.
- Eight seconds of buffering in settled playback on a direct plan triggers the same replan, before any quality step-down.
- A direct plan that is slow to open is never given up on time alone, because a server may hold the first request while a transcode starts.
  From fifteen seconds on, and every five after, Vivid asks the engine, and only an engine with no direct path has its gateway closed, which fails the open at once and lets the load's own recovery replan.
  A path the engine calls direct is healthy for this even while it waits to be confirmed again, so a network change during a slow start doesn't end it.
  A path found down is checked once more four seconds later, and the gateway is closed only when it is still down.
  The engine itself fails a request on a dead path within about 3.5 seconds and allows thirty for response headers.

Only the path and the engine add to the count.
A capability read that answers `401` (these requests never renew the session, so the next intent asks again after an ordinary request has), no network, a `503` or `429` without `Retry-After`, a first enrolment answered `401`, a lease that lapsed while the server couldn't be reached and a start that couldn't reach the coordination service all wait and try again without counting: fifteen seconds after a `401`, the server's own `Retry-After` when it names one (kept between one second and a minute), and otherwise from thirty seconds doubling to five minutes.
A coordination service that keeps failing (`coordination_failed`) costs an enrolment and an engine start each time it is tried, not one small read, so its wait keeps doubling past five minutes, to an hour.
An engine that becomes ready clears this back-off.
The same holds for an engine that started but never confirmed a path because its coordination failed afterwards.
The engine's last error is then always the wait that ran out (`ready_timeout`), so Vivid doesn't decide from it.
It reads the status's `cause`, the failure behind the missing path that later errors don't replace, and the `cause_code` of the session's events.
For an engine that reports no cause it reads the counts and events instead.
A refused ticket (cause `ticket_rejected`, `coordination.ticket_rejections` above 0 or a `ticket_rejected` event) is `ticket_rejected`.
A coordination or signalling failure named as the cause, or a signalling stream that never opened (`coordination.signal.opens` of 0, as behind a reverse proxy that doesn't upgrade WebSockets), is `coordination_failed`.
Only a start whose coordination worked and whose path still didn't come (`not_ready`) counts against the path.

Silo reads each replan's own field, so a replan that should stay on the direct path has to say so again.
An intent replan (a track, quality or output change) repeats `direct` while the same gateway still has a confirmed direct path, and otherwise goes out without it and comes back on the regular path.
A seek re-anchor repeats `direct` while the same gateway is still up, and is sent as a failure recovery at the same position when it has gone.

Enrolment answers follow Silo's contract: `409 direct_node_key_conflict` makes one new key and enrols again, `409 capability_disabled` and `403` mean the server no longer offers it, and `503` or `429` wait for `Retry-After`.
`409 direct_device_limit` keeps Vivid on the regular path (there is nowhere to show the limit) and asks again after ten minutes, because a lease lasts ten minutes and a lapsed one frees its slot.
It is recorded as `device_limit`, counts nothing against the path, and like every refusal holds only for the account, profile and address it was given to.
The device limit and the wait after tickets that keep being refused have lengths of their own.
They add nothing to the back-off of later, unrelated trouble, and a return from the background doesn't end them early as it ends an ordinary refusal.
A `404` from enrolment, which means the profile was deleted while the request ran, waits and asks again.

### Reading the engine

Vivid reads the engine's status (schema 1), events and errors by their stable codes and names, never from message text.
A library that won't open (`engine_open_failed`, with the loader's own words scrubbed), lacks a function (`engine_symbol_missing`) or reports a major version or status schema Vivid doesn't know (`engine_api_mismatch`) is never used, and each has its own reason.
A build with no library at all is `no_engine`, a state held in memory only and never recorded.
A failed start is read from `vdc_last_start_error` with the failed session's own events from the process's ring.

- A refused ticket (error code 24, a `ticket_rejected` event, or a start answered `401` or `403`) is answered with a new enrolment.
  The status poll and a return from the background can read the same events at the same moment, so each event is recorded once and acted on once, by its sequence number.
  Those enrolments are counted for the account, profile and address in a window of time: three within ten minutes, whether the ticket was refused at a start or while the engine ran, and whatever the path did in between.
  After the third, the engine stops and direct connections wait ten minutes (`ticket_rejected_repeatedly`), then twenty, doubling to an hour for as long as it keeps happening, without counting against the path.
  Two devices that share a device ID (a phone restored from another's backup) each take the path from the other with every enrolment, and a ticket refused at every start would otherwise cost two enrolments and an engine start for every detail page opened; the count stops both.
  During the wait nothing is asked and nothing more is written.
- Before an engine is stopped for any reason, its status and unread events are read into diagnostics once more, because stopping discards them and they say why: a path that never came, a stream cut off, a refused ticket.
  Every address in the engine's own words is replaced as a whole before they're kept (see [diagnostics reports](../app-design.md#diagnostics-reports)).
  That includes a start that ends before the regular five-second reads have begun.
- A gateway that stopped listening (`gateway_closed`, which the system can do to a suspended app's sockets) is never handed out again: the engine is stopped and started afresh after five seconds.
  The first restart costs nothing, and a second within ten minutes counts as a failure of the path.
- A running engine that reports no direct path is not handed to new starts, and is restarted the same way when the path stays gone for thirty seconds.
  The engine withdraws its `ready` whenever the path drops, so when the path is direct again Vivid asks it to confirm (`vdc_ready`) before the gateway is handed out again.

### What is and isn't verified

The request, eligibility, enrolment, renewal, fallback, URL and redaction rules are covered by unit tests on the iOS and tvOS simulators, with a fake server and a fake engine.
Vivid's reading of the engine's JSON is tested against the engine's own recorded output, kept under `iosApp/Tests/Fixtures/SiloDirect/`.
A test build of the engine has been driven through Vivid's own loader in both simulators against the engine's stand-in server.
An iOS simulator build of Vivid against a local copy of the Lucid Engine `0.2.0` package, made before that release was published, had `VDC.framework` embedded and ad hoc signed with its privacy manifest, and `scripts/ci/check-silo-direct.sh --app` found 27 binaries, none linking it.
Release `0.3.0` carries the same `VDC.xcframework.zip` byte for byte; before it was published, iOS and tvOS simulator builds against a local copy of it embedded `VDC.framework` the same way, and the check found 28 binaries in each app (the 27 and the test bundle), none linking it.
On 9 December 2026 Vivid with Lucid Engine `0.2.0` streamed over the direct path from a real Silo server (build 248, direct connections on, its UDP port forwarded) on the iPhone 18 Pro and Apple TV 4K simulators (iOS and tvOS 27.2).
The engine loaded, enrolment was accepted, Silo's plans came back `direct` and played (a server remux on iPhone, the original file on Apple TV), a seek on iPhone stayed on the direct path, and Silo's Network Access page listed each simulator under Connected devices.
Turning the switch off withdrew the enrolment, the next title played over the regular path, and Silo then listed no device.
An Emby account on the same simulator made no direct-connection request and recorded nothing.
Not yet verified: any physical device, other NAT types and other Silo servers, memory use beside Lucid's buffer on an Apple TV HD or an older iPhone, and whether the engine's probes of the server's own LAN addresses bring up the Local Network prompt.

## Prism

Prism, Vivid's SharePlay Watch Together, finds the group's title on a Silo server with the catalogue search, item details and season episode routes the app already uses.
Silo's search results carry no TMDb, IMDb or TVDb IDs, so Prism reads the details of up to eight results to compare them; a TMDb match from the saved library index needs no search.
Each of a title's files is a version Prism can pick by running time.
The title, year and running time Silo holds for the item go into the shared canonical metadata; Silo's addresses, account, profile and its item and file IDs never cross SharePlay; see [Prism](../playback/README.md#prism) and [server connections](../server-connections.md#prism).

## Current implementation

Vivid's own sign-in, profile and error text follows Vivid's language; titles and other metadata come from Silo in the profile's metadata language (`catalog.metadata_language`).
See [Localisation](../localisation.md).

- [AuthService](../../iosApp/iosApp/Screens/Auth/AuthService.swift): Silo authentication and viewing-profile flows.
- [SiloDeviceSignIn](../../iosApp/iosApp/Screens/Auth/SiloDeviceSignIn.swift), [CodeSignIn](../../iosApp/iosApp/Screens/Auth/CodeSignIn.swift) and [DeviceApprovalBrowser](../../iosApp/iosApp/Screens/Auth/DeviceApprovalBrowser.swift): Device Sign-In, its code screen state and the browser sheet on iPhone and iPad.
- [SiloNetworkSignIn](../../iosApp/iosApp/Screens/Auth/SiloNetworkSignIn.swift): one-tap sign-in over a private network such as Tailscale.
- [SiloProfileChoiceView](../../iosApp/iosApp/tvOS/Profiles/SiloProfileChoiceView.swift) and [SiloHouseholdSearch](../../iosApp/iosApp/tvOS/Profiles/SiloHouseholdSearch.swift): choosing a household member's viewing profile and Search for Accounts.
- [ServerRegistry](../../iosApp/iosApp/Networking/ServerRegistry.swift): registered server identity and selection.
- [HTTPClient](../../iosApp/iosApp/Networking/HTTPClient.swift) and [VividAPI](../../iosApp/iosApp/Networking/VividAPI.swift): current authenticated requests and typed API operations.
- [PlaybackSessionBridge](../../iosApp/iosApp/Screens/Player/PlaybackSessionBridge.swift): Silo playback sessions and reporting, grouped by area in the `PlaybackSessionBridge+<Area>.swift` extensions beside it (for example [`+ProtocolV3Start`](../../iosApp/iosApp/Screens/Player/PlaybackSessionBridge+ProtocolV3Start.swift), [`+Progress`](../../iosApp/iosApp/Screens/Player/PlaybackSessionBridge+Progress.swift), [`+Stop`](../../iosApp/iosApp/Screens/Player/PlaybackSessionBridge+Stop.swift) and [`+DirectPath`](../../iosApp/iosApp/Screens/Player/PlaybackSessionBridge+DirectPath.swift)), with the Protocol V3 capability check in [PlaybackV3CapabilityGate](../../iosApp/iosApp/Screens/Player/PlaybackV3CapabilityGate.swift).
- [SiloDirectConnection](../../iosApp/iosApp/Networking/SiloDirect/SiloDirectConnection.swift): the direct connection's capability read, enrolment, renewal and engine lifetime, continued by area in [+Starting](../../iosApp/iosApp/Networking/SiloDirect/SiloDirectConnection+Starting.swift), [+Enrollment](../../iosApp/iosApp/Networking/SiloDirect/SiloDirectConnection+Enrollment.swift), [+Running](../../iosApp/iosApp/Networking/SiloDirect/SiloDirectConnection+Running.swift) and [+Stopping](../../iosApp/iosApp/Networking/SiloDirect/SiloDirectConnection+Stopping.swift), with what it reaches outside itself in [SiloDirectEnvironment](../../iosApp/iosApp/Networking/SiloDirect/SiloDirectEnvironment.swift), its rules in [SiloDirectModels](../../iosApp/iosApp/Networking/SiloDirect/SiloDirectModels.swift), the switch in [SiloDirectFeature](../../iosApp/iosApp/Networking/SiloDirect/SiloDirectFeature.swift), the node key in [SiloDirectNodeKeyStore](../../iosApp/iosApp/Networking/SiloDirect/SiloDirectNodeKeyStore.swift), the engine's C API in [SiloDirectVDC](../../iosApp/iosApp/Networking/SiloDirect/SiloDirectVDC.swift) behind the protocols in [SiloDirectEngine](../../iosApp/iosApp/Networking/SiloDirect/SiloDirectEngine.swift), and what diagnostics keeps in [SiloDirectDiagnostics](../../iosApp/iosApp/Networking/SiloDirect/SiloDirectDiagnostics.swift).
- [Server connections](../server-connections.md): account storage, wire contracts, reporting and provider status.

Silo's Home rows send an episode's still as its backdrop.
On Home, Continue Watching and Next Up episode cards show the series background instead, so [HomeSeriesBackdrops](../../iosApp/iosApp/Components/HomeSeriesBackdrops.swift) asks Silo for each series' details once (one `/catalog/items/{series}` request per series in those rows, four at a time, started while Home is prepared) and keeps the background in Caches for the server and profile until an hour before its signed link expires, or a week for an unsigned one.
While a row is showing, a series' background is renewed 90 minutes before its link expires, a lookup that fails is tried again after ten minutes, and a series with no background is asked for again after an hour.
The Home spotlight uses the same background, and looks up the series of its own episode slides when it appears, so an episode from another row is looked up then.
Until a series is looked up its card and spotlight slide show the episode still, unless [Hide on Home Too](../playback/README.md) covers it.
On iPhone and iPad the slide switches when the lookup lands; on Apple TV a spotlight card keeps the artwork it was built with, so the series background shows the next time that card is built.
Movies already carry their own background.
A Silo server that sends `series_backdrop_url` with these items would be used directly, resolved against the server like the other artwork fields.
`HomeSeriesBackdropsTests` cover the lookups, the saved links' expiry and that each server and profile keeps its own, with a stand-in server and a temporary folder.

On iPhone and iPad, a series' `show_status` supplies the label above its title: Continuing Series for `returning`, Complete Series for `ended`, and Cancelled Series for `cancelled`.
For `in_production` and `upcoming` it reads Coming Soon until the series has aired, then New Season Coming.
A series with an empty or unknown status shows no label.

Silo's own media requests need a v2 Silo server with requests turned on; see [Silo's own requests](../server-connections.md#silos-own-requests-on-apple-tv-iphone-and-ipad).

From a title's page on iPhone or iPad, Silo also lets it start on an Apple TV that has Vivid open; see [Where to Watch](../server-connections.md#widgets-siri-and-spotlight-on-iphone-and-ipad).

Theme music on detail pages needs a v2 Silo server; on a v1 server pages stay silent.
[SiloThemeMusic](../../iosApp/iosApp/Networking/SiloThemeMusic.swift) reads `themes` from the page's own v2 item detail, where Silo has already applied inheritance (season, then series), and picks the first song.
It plays only when the theme capabilities say `available` and don't refuse the profile, an answer kept for five minutes per account and profile.
The audio grant is asked for only when the song is about to play, listing the formats AVFoundation opens (Ogg and Opus are left out, so Silo converts those to AAC).
A converted stream has no length, which `AVPlayer` won't stream, so it's downloaded to a temporary file first, stopping as soon as it passes 32 MB, and the grant and download share one 20 second limit; an original plays straight from its short-lived URL, which is never logged or stored.
These optional requests never refresh the session, so a refusal, even a 401, only leaves the page silent.
Silo ignores symlinked theme files and symlinked `theme-music` folders, so themes must be regular files.

Scrub previews in the player also need a v2 Silo server, with seek previews turned on for the library.
For a file with video played through a Protocol V3 plan, unless its version says `trickplay_available` is `false`, [SiloScrubPreviews](../../iosApp/iosApp/Screens/Player/ScrubPreviewSheets.swift) reads `GET /api/v2/watch/{id}/trickplay` for it once the first frame is up, so it never competes with startup; a 404 means no previews.
The sheet URLs carry their own authorisation and may be on the server's storage origin, so they are fetched with no account, profile or device headers.
The request never refreshes the session, and the URLs are asked for again when they are about to expire.
This has not been verified against a live Silo server.

The source names above are retained implementation identifiers.
Defining the core in documentation does not rename or refactor these files.

The iPhone/iPad saved-account flow now uses the same Silo session-restoration path as TV.
Saved Silo accounts and sessions can move through Vivid’s private iCloud vault, along with profile order, shared preferences, Live's channels and the Seerr, MDBList and OpenSubtitles credentials Vivid manages.
Media-server passwords, playback/subtitle preferences, downloaded media and metadata caches stay out of it; [series choices and the spoiler options](../server-connections.md#playback-choices-that-sync) sync in a record of their own.
Silo v2 can [manage MDBList, Simkl and Trakt connections](../server-connections.md#trackers-a-silo-server-syncs-itself) for each viewing profile.
Those connections stay on Silo and apply across apps.
When [Vivid syncs a tracker itself](../server-connections.md#trackers-vivid-syncs-itself), it checks individual watchlist entries because the catalogue can omit fully watched series and titles the profile can't see.
Home metadata is cached locally per server/profile.
Vivid resolves Silo v2’s signed, root-relative artwork URLs against the connected server in fresh responses and locally saved Home metadata.
Apple TV refreshes Silo Home while it remains visible so signed artwork URLs can renew.
Renewing a recognised signature keeps the same artwork entry on disk for that server, account and profile.
Vivid can reuse a fresh copy or one the server confirms, and downloads the image again if a stale copy has no validator.
[Server connections](../server-connections.md) covers shared downloads, checks and retries when a signature expires or the server forbids reuse.
Images that exhausted their retries are attempted again when the app returns to the foreground.
Server artwork is displayed without Silo-configured poster-overlay pills.
Vivid's interface settings (the `ui.*` and `nav.*` keys, such as the top menu, card size and captions, and library page state) stay in Vivid, the same as on Emby and Jellyfin: they're kept on the device and travel between your Vivid devices only through Vivid's private iCloud vault.
Silo shares those keys between every client of a device family, so reading them would let a menu or card size saved in Silo's own apps change Vivid's tabs and cards.
Vivid never reads or writes them on the server.
The one exception is `ui.next_up_mode`, which Silo reads itself when it builds Home: Vivid reads it from the server, never writes it, and doesn't keep it on the device or sync it through iCloud (see [Next Up with Continue Watching](#next-up-with-continue-watching)).
Home shows Silo's rows, but Vivid saves the order rows are first shown in, so reordering Home on the Silo server doesn't move them; new rows join the end.

[See All](../server-connections.md#see-all-on-home) uses the Silo catalogue with `source=section`, `scope=home` and the section ID, so the server applies the profile's row settings, including the library for Recently Added.
The Home endpoint's `item_limit` can only shorten a row.
Silo v2 pages query results directly, so a random row can change and a row that hides watched titles on Home can include them here.
For rows built by a section fetcher, including Continue Watching and Next Up, current Silo v2 servers list up to 200 titles and some return fewer.
Older servers may not return titles for these rows.
Rows of collection cards have no title list to open.

Metadata language stays a Silo profile setting, because Silo translates overviews on the server.
Vivid doesn't offer Silo's on-view description translation or ask the server whether it's enabled, so a description shows in the language the server returns.
Emby and Jellyfin have their own adapters.
These client features do not alter Silo’s production configuration.
Apple TV Top Shelf retains its Silo Home request path, with shared saved-account privacy rules: it shows personalised rows for the current native user’s active saved profile and viewing profile, however many of either exist, when the saved profile is signed in, neither has a PIN, Vivid still remembers the viewing profile, the profile launch behaviour doesn't ask on every launch, its time-away lock hasn't expired and no profile choice is pending (the full rule is in [server connections](../server-connections.md)).
Anything else shows static Vivid artwork.
When Silo answers 401, the extension asks it for a fresh access token once, shares it with every request in that run and keeps it in memory only, leaving the app’s stored session untouched.
Top Shelf resolves v2’s root-relative artwork URLs against the server too, because tvOS loads shelf images itself.
Its carousel reads each Home row item's overview, background and series background, and takes a series' background from the same series lookup as its poster.
See [server connections](../server-connections.md) for the eight-account limit and native-user isolation.

## Direct connection engine

A Silo server can serve media to a signed-in device straight over UDP, and asks a native client to run an engine for it.
The Lucid Engine pipeline builds that engine as `VDC`, a separate framework that an app embeds without linking and loads on demand.
Release `0.2.0` of the Lucid Engine package is the first that contains it, and both apps embed it from the pinned release, now `0.5.3` ([Direct connections](#direct-connections)).
The [Silo direct engine guide](silo-direct-engine.md) documents its C API, status, events and error codes for the app side.

[Documentation](../README.md)
