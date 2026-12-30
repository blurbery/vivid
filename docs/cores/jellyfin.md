<p align="center"><img src="../branding/vivid-mark-silver.png" width="96" height="96" alt="Vivid silver logo"></p>
<p align="center"><strong>Vivid</strong></p>
<h1 align="center">Jellyfin server core</h1>
<p align="center"><a href="../README.md">Documentation</a> · <a href="vivid.md">Vivid core</a> · <a href="../server-connections.md">Server connections</a></p>

---

Jellyfin has its own server core.
Its provider card opens Vivid's existing server and username/password forms on iPhone, iPad and Apple TV, with [Quick Connect](#quick-connect) as a second way to sign in.
The connection supplies metadata and playable sources to Vivid's shared player; it does not use Silo Protocol V3 or the Emby adapter.
Setup probes `/System/Info/Public` at the address as typed, which Emby answers too, without its `/emby` base.
A reply whose `ProductName` names Emby is turned down whatever its version, and so is one whose product name names neither Jellyfin nor Emby (or is missing) with an Emby major version (1 to 9); the address form then offers to continue as Emby (see [server type detection](../server-connections.md#server-type-detection)).
A reply naming Jellyfin in `ProductName`, or with no name for either and version 10 or later, is accepted as before.
This is covered by `ServerTypeDetectionTests` and hasn't been checked against a live server.

## Ownership and authentication

`JellyfinProvider.swift` owns Jellyfin discovery, sign-in and authenticated transport, with its catalogue mapping in `JellyfinProvider+Items.swift` and `JellyfinProvider+Routes.swift`.
`JellyfinDTO.swift` decodes Jellyfin's item replies into typed values, and `JellyfinProvider+Typed.swift` answers item detail, catalogue pages and episode lists from them directly, without a JSON round trip (see [server connections](../server-connections.md#existing-connection-code)).
Choose for me matches the built-in Studios & Networks brands against server tags and library IDs already in memory for the current profile.
This includes network names stored as studio tags.
The picker never starts a TMDb lookup or a library index refresh.
For series, the picker checks playback and audio options on the next episode.
Choose for me reads `OriginalLanguage` when Jellyfin supplies it.
Otherwise it offers Audio Language against the selected file's tracks.
A metadata preference or a dub cannot establish a film's original language.
Season lists, and a season's detail when it may count every version, stay with the JSON route, which recounts them.
A detail with trailers and extras (`extras=1`) stays with the JSON route too.
`JellyfinTypedAdapterTests` checks that the typed answers give the same models, and send the same requests, as the JSON routes.
`JellyfinPlayback.swift` owns playback negotiation and reporting.
`JellyfinProvider+ThemeSongs.swift` finds and opens theme songs, using the reply and container rules in `EmbyProvider+ThemeSongs.swift`.
`JellyfinProvider+Extras.swift` reads a movie's or series' local trailers and special features, with its own rules rather than Emby's.
`JellyfinProvider+Playlists.swift` answers Library's Playlists.
`JellyfinDownloads.swift` and `JellyfinLocalPreferences.swift` keep download records and client preferences separate from other providers.
Shared Vivid code selects the provider and presents its results.
Silo and Emby wire implementations remain unchanged.

Server identities use a `jellyfin:` prefix.
Native user IDs and access tokens remain scoped to that server account in Keychain.
The current user's details come from `/Users/{userId}`, and its `Policy.IsAdministrator` becomes the Admin or User shown on the profile in Settings.
Requests capture their account identity and reject results after a session switch.
Authentication uses Jellyfin's MediaBrowser authorisation header.
Credentials are not placed in generated image, subtitle or media URLs, and API redirects are rejected.
Credential query parameters such as `ApiKey` and `api_key` are removed from server-provided transcode URLs, because Vivid sends credentials in request headers.
AirPlay video receivers are the exception: a receiver can't send request headers, so the stream address Vivid gives one carries the account's access token as `ApiKey` (see [Playback and limits](#playback-and-limits)).
Custom server base paths are preserved without adding `/emby` or `/jellyfin`.
A plus sign in a query Vivid builds, such as the MA15+ rating or a search for Romeo + Juliet, goes out as `%2B` ([why](../server-connections.md#existing-connection-code)); that hasn't been checked against a live Jellyfin server.
That includes the server's transcode address (`TranscodingUrl`).
Jellyfin's server builds it as `/videos/...` without the base path (`StreamInfo.ToUrl` is given no base URL), and its web client joins it to the server address, so Vivid does the same: a server behind `/jellyfin` transcodes at `/jellyfin/videos/...`.
An address that already starts with the base path is used as sent, so the base path is never doubled (`ServerTranscodingURLTests`).
This follows Jellyfin's source; it hasn't been played against a live server behind a base path.
The signed-in account's requests report whether they got a reply to Vivid's [connection state](../server-connections.md#connection-state-and-retries), which probes `/System/Info/Public`, and a GET that loses its connection or fails its name lookup is sent once more; neither has been checked against a live Jellyfin server going down.
For a server with [extra addresses](../server-connections.md#extra-server-addresses), an account request to the address in use that gets no reply has Vivid ask that address again and move to another that answers as the same server; the check reads `/System/Info/Public` without following redirects.
Jellyfin answers 401 when the user can't see the library or collection a listing asks for (`ItemsController.GetItems`, read in its 10.11.6 source).
Vivid shows "No access" for that and keeps the sign-in: a 401 ends the session only once Jellyfin has [confirmed it](../server-connections.md#refused-requests-on-emby-and-jellyfin).
One that can't be confirmed reads as a server that can't be reached, but never lets a downloaded copy play in its place.

### Quick Connect

Accounts without a password, such as OIDC-only users, sign in with [Jellyfin Quick Connect](https://jellyfin.org/docs/general/server/quick-connect/).
When the server reports Quick Connect turned on, the first-run sign-in form offers it on iPhone, iPad and Apple TV: a round Quick Connect button under Sign in on iPhone and iPad, and a Use Quick Connect row on Apple TV.
Add Profile, Sign In and Update Login on a Jellyfin profile offer it too; there the server is checked when the code is requested.
Vivid shows the six-digit code Jellyfin returns, and the user approves it from a signed-in Jellyfin app under Settings > Quick Connect.
Vivid asks every five seconds whether the code has been approved, then exchanges it for an ordinary session, saved like a password sign-in.
The username comes from the server, and Update Login still refuses a code approved by a different Jellyfin user.
A temporary failure while waiting (no connection, a timeout, rate limiting or a server error) keeps waiting, and exchanging the approved code is tried up to three times.
A code Jellyfin no longer knows, or ten minutes without approval, offers a new code.
Once the code is approved, the code screen can't be cancelled or replaced with a new code while the session is saved.
On the first-run sign-in form, a server with Quick Connect turned off, or without the route (older than Jellyfin 10.8), doesn't show the choice.
The profile editors offer it on every Jellyfin profile and show "Quick Connect isn’t turned on for this Jellyfin server" when the code is requested.
An address that isn't Jellyfin 10.8 or later (no route, or an answer other than `true` or `false`) shows "This server doesn’t offer Quick Connect.
Check that the address is your Jellyfin server." instead.
Changing the address clears an earlier code or message.
Jellyfin 10.8 starts a request with `GET`; newer servers use `POST`, and Vivid falls back to `GET` on a 404 or 405.
The approval request goes to the user's own Jellyfin server only, under the same device ID as password sign-in.

Quick Connect was checked on the iPad simulator against the public Jellyfin 12.2 demo server: first-run sign-in and Sign In on a signed-out profile both opened Home, and Update Login offered the choice.
Those codes were approved through Jellyfin's `QuickConnect/Authorize` API rather than its apps.
Apple TV builds, but its Quick Connect screens and focus haven't been run.
The Jellyfin 10.8 `GET` fallback and the expired and turned-off paths are covered by request tests only.

## API mapping

Rows and messages Vivid writes itself, such as Continue Watching, Next Up, Latest and error text, follow Vivid's language; titles and other metadata come from Jellyfin in the server's metadata language.
See [Localisation](../localisation.md).

The core follows the [official Jellyfin API specification](https://api.jellyfin.org/openapi/jellyfin-openapi-stable.json).

| Vivid operation | Jellyfin endpoint |
|---|---|
| Server discovery | `GET /System/Info/Public` |
| Login / logout | `POST /Users/AuthenticateByName`, `POST /Sessions/Logout` |
| Quick Connect | `GET /QuickConnect/Enabled`, `POST /QuickConnect/Initiate`, `GET /QuickConnect/Connect`, `POST /Users/AuthenticateWithQuickConnect` |
| Libraries | `GET /UserViews` |
| Browse, search and favourites lists | `GET /Items` with native filters |
| Library's Playlists | `GET /Items` with `IncludeItemTypes=Playlist`, `Recursive=true` and `UserId`; `GET /Playlists/{id}/Items` |
| Search's People row | `GET /Persons` with `SearchTerm`, `UserId` and `Limit=20` (see [People](../server-connections.md#people)) |
| Item details | `GET /Items/{id}` |
| Home rows | `GET /UserItems/Resume`, `/Shows/NextUp`, `/Items/Latest` |
| Seasons / episodes | `GET /Shows/{id}/Seasons`, `/Shows/{id}/Episodes` |
| What the user watched, for Live's picker | `GET /Items` with `Filters=IsPlayed`, `SortBy=DatePlayed`, `SortOrder=Descending` and `Limit=100` |
| A whole series for a [Live channel](../server-connections.md#live-channels) | `GET /Shows/{id}/Episodes` without a season, with `IsMissing=false` and `Fields=Overview,MediaSources` |
| Filters / similar titles | `GET /Items/Filters`, `/Items/{id}/Similar` |
| Artwork | `GET /Items/{id}/Images/{type}` |
| Playback negotiation | `POST /Items/{id}/PlaybackInfo` |
| Skip markers | `GET /MediaSegments/{mediaSourceId}` |
| Theme music | `GET /Items/{id}/ThemeSongs`, `GET /Audio/{id}/stream.{container}` |
| Local trailers and extras | `GET /Items/{id}/LocalTrailers`, `GET /Items/{id}/SpecialFeatures` |
| Original stream and original-file downloads | `GET /Videos/{id}/stream` |
| Smaller downloads | `GET /Videos/{id}/stream.mp4` |
| Subtitle files beside the media | `GET /Videos/{id}/{sourceId}/Subtitles/{index}/Stream.{format}` |
| Session reporting | `POST /Sessions/Playing`, `/Sessions/Playing/Ping`, `/Sessions/Playing/Progress`, `/Sessions/Playing/Stopped` |
| Watched / favourite changes | `POST` or `DELETE /UserPlayedItems/{id}`, `/UserFavoriteItems/{id}` |
| Offline progress | `POST /Sessions/Playing/Stopped` |
| Downloaded items' watched state | `GET /Items?UserId={userId}&Ids={ids}` |

Jellyfin 12 moved several user-scoped routes.
An HTTP 404 on a mapped route retries its corresponding older Jellyfin route under `/Users/{userId}` once.
This also includes missing-item 404 responses; the client does not distinguish a missing route from a missing resource.
When the older route then succeeds, the server is remembered for the rest of the launch and later mapped requests use the older route directly.
A missing item fails on both routes and is not remembered.
If a remembered older route returns 404, the current route is retried and the preference is cleared.
Authentication failures do not trigger fallback, and no fallback selects another provider.
Older Jellyfin server versions still need live verification.

Jellyfin sends no edition for a media source, so Vivid reads one from its file path and name, as it does for Emby (see [Emby versions](emby.md)): a `{edition-Extended}` tag, the version suffix Jellyfin groups files by (`Movie (2001) - Director's Cut.mkv`), the words after the year, or a bracketed tag.
Files without one share the Standard edition.
This is covered by tests and hasn't been checked against a live Jellyfin server.

The library list carries each library's own image: when the server's view for a library reports a `Primary` image tag, Vivid passes that image along with the library.
The Library tab's library cards show it on iPhone, iPad and Apple TV, and a library without one shows its symbol on a plain tile on iPhone and iPad, and a collage of its own posters on Apple TV, which keeps the symbol tile while the posters load or when none of the titles it samples has one.
This has not been verified against a live Jellyfin server.

## Playback and limits

For [availability alerts](../server-connections.md#availability-alerts) on iPhone and iPad, the Jellyfin adapter passes playback restrictions and item availability from the signed-in user’s watch details to the alert check.
Vivid requires a matching file and skips offline, missing, virtual and placeholder items or an explicit playback denial.
The simulator tests cover these rules with sample data.
Live Jellyfin delivery and playback from an alert remain unverified.

Jellyfin maps source IDs, media streams, chapters and tick-based progress into Vivid's models.
PlaybackInfo supplies direct-play or transcoded sources.
Vivid's [managed reader](player-engine.md#buffering-and-quality) fetches HTTPS direct-play files in parallel when the length is known and the first range has a strong ETag, and follows media redirects to other HTTPS origins without Jellyfin credentials.
Lucid reads transcodes, plain HTTP and sources marked as live or still recording.
If the reader cannot restore a dropped connection, Vivid reopens the stream at the same point, usually with the same session.
A server now reached at another address gets a new session instead, and a reopen that doesn't play ends at Retry.
See [Dropped connections](../playback/architecture.md#dropped-connections).
Its device profile comes from the shared [decode capabilities](../../iosApp/iosApp/Shared/AppleDecodeCapabilities.swift), built separately from Emby's request and named `Vivid`.
On Apple TV 4K, iPhone and iPad it offers direct play of H.264, HEVC, AV1, MPEG-2 and VP9 with no device resolution limit.
It also offers MP2 audio, and MPEG-4 Part 2 video (XviD and DivX as `mpeg4`, DivX 3 as `msmpeg4v3`) up to 1080p, 30 fps, 8-bit and 20 Mbps, which Lucid decodes in software where the device has no hardware decoder for it.
VC-1 isn't offered: its decoder runs on one thread, and a Blu-ray remux hasn't been shown to play in real time on the oldest supported devices, so Jellyfin converts it.
The MPEG-4 and MP2 formats are covered by request tests and haven't been tried with real files on a live Jellyfin server.
Every Jellyfin item loads with video on, even when the server's details leave out the video codec, so a missing codec never costs the picture, Picture in Picture or Jellyfin's own seek-bar previews.
Vivid asks VideoToolbox once whether the device decodes AV1 in hardware (`VTIsHardwareDecodeSupported`).
Without it, as on chips older than the A17 Pro and M3, the profile adds the AV1 software limits Apple TV HD uses: Main profile, up to 10-bit, 1080p, 30 fps and 3 Mbps.
AV1 outside those limits, such as 4K, 1080p60 or a bitrate over 3 Mbps, is left for Jellyfin to transcode instead of being decoded on the CPU, to HEVC or H.264 depending on the server and what Vivid asks for, and HDR AV1 may arrive as SDR; if the account can't transcode, it won't play.
Apart from MPEG-4 Part 2, the profile keeps no device resolution limit for the other codecs, and a device with AV1 hardware still direct plays AV1 at any size.
VP9 isn't probed: its VideoToolbox decoder is a supplemental one that reports no hardware unless the app registers it, and Vivid doesn't, so VP9 keeps direct playing as before.
These limits are covered by request tests only; which devices report AV1 hardware hasn't been checked on hardware or against a live Jellyfin server.
On Apple TV HD and the simulators the request has an overall 1920×1080 ceiling and only offers the codecs VideoToolbox decodes in hardware (H.264 on Apple TV HD's A8, which has no hardware HEVC decoder) plus three software decoders, each kept within the limits Vivid's test files cover: AV1 (Main profile, up to 10-bit) and VP9 (Profile 0, 8-bit) up to 1080p at 30 fps and 3 Mbps, and MPEG-2 (Main profile, 8-bit) up to 720×480 at 31 fps and 7 Mbps.
H.264 is limited to 8-bit at up to 60 fps.
Anything outside those limits, including 4K, HEVC, 10-bit H.264 and PAL DVD video, is left for Jellyfin to transcode to H.264 HLS at 1080p or lower.
A selected quality's resolution combines with the 1080p ceiling, and the lower one applies.
If the account has `EnableVideoPlaybackTranscoding` turned off, or Jellyfin returns no transcoding URL, that title won't play on Apple TV HD.
These limits are covered by request tests only; they haven't been checked on Apple TV HD hardware or against a live Jellyfin server.
When Jellyfin transcodes for Lucid Engine, Vivid asks for HLS with fragmented MP4 segments (`Container` `mp4`, which Jellyfin turns into `SegmentContainer=mp4` and `-hls_segment_type fmp4` from 10.7, in [`StreamInfo.cs`](https://github.com/jellyfin/jellyfin/blob/v10.11.11/MediaBrowser.Model/Dlna/StreamInfo.cs) and [`DynamicHlsController.cs`](https://github.com/jellyfin/jellyfin/blob/v10.11.11/Jellyfin.Api/Controllers/DynamicHlsController.cs)).
That needs a confirmed Jellyfin server, which Vivid reads from the version `/System/Info/Public` reports (read without risking the sign-in, and kept for ten minutes): Jellyfin's versions start at 10, so a lower version (an Emby server saved as a Jellyfin account) or none at all keeps the earlier request, MPEG-TS HLS with H.264 and stereo AAC, and never the variant playlist below.
A second, MPEG-TS profile with H.264 follows it for live TV tuners set to the most compatible transcoding profile (10.10 and later), which only use MPEG-TS; both carry the same audio, so the fragmented MP4 profile wins every tie in [`StreamBuilder`](https://github.com/jellyfin/jellyfin/blob/v10.11.11/MediaBrowser.Model/Dlna/StreamBuilder.cs)'s ranking.
The video may be HEVC or H.264.
Jellyfin copies a source whose codec is anywhere in that list and encodes to the first one, but moves HEVC behind H.264 unless the admin turns on HEVC encoding (`AllowHevcEncoding`, off by default), so most servers still encode H.264 and copy an HEVC source when only the audio or container has to change.
HEVC is offered only where VideoToolbox decodes it in hardware, so Apple TV HD and the simulators still get H.264.
Jellyfin's encodes target SDR, and the request sends no `VideoRangeType` condition (which would also change direct play), so a copy carries HDR as it is.
An HDR source is therefore offered HEVC only when the display reports HDR10 or HLG; on any other display it's encoded to SDR H.264 as before.
A Dolby Vision source is never offered HEVC: Jellyfin tags a copy as Dolby Vision, so its configuration record is kept, only for a client that declares the `DOVI` range type ([`DynamicHlsController.cs`](https://github.com/jellyfin/jellyfin/blob/v10.11.11/Jellyfin.Api/Controllers/DynamicHlsController.cs)), and a profile 5 copy without it decodes with the wrong colours, so it's encoded to SDR H.264 as before.
When Jellyfin (10.9 and later) copies HDR video, its master playlist also lists SDR versions of the stream at the same bitrate, an H.264 encode and, with HEVC encoding on, an HEVC one ([`DynamicHlsHelper.cs`](https://github.com/jellyfin/jellyfin/blob/v10.11.11/Jellyfin.Api/Helpers/DynamicHlsHelper.cs)).
FFmpeg opens every version a master playlist lists, and each would start its own encode and stop the others, so for an HEVC HDR source with HEVC offered, when the transcode URL still allows a video copy (no `AllowVideoStreamCopy=false` and no `SubtitleMethod=Encode`), Vivid opens the variant playlist the master points to (`main.m3u8`, with the same query) instead of `master.m3u8`.
The audio may be AAC, AC-3 or E-AC-3, with `MaxAudioChannels` set to the channels the audio route takes when playback is requested (2 to 8): Jellyfin copies an AAC, AC-3 or E-AC-3 track that fits and encodes anything else to AAC, so a surround route keeps surround and a stereo route still gets stereo.
An encoded track keeps up to 7.1 with FFmpeg's own AAC encoder, but Jellyfin caps `libfdk_aac`, which it prefers when its FFmpeg has it, at 5.1 (`GetNumAudioChannelsParam` in [`EncodingHelper.cs`](https://github.com/jellyfin/jellyfin/blob/v10.11.11/MediaBrowser.Controller/MediaEncoding/EncodingHelper.cs)).
Lucid Engine plays the result itself, so this doesn't depend on Apple's HLS player; direct play decisions are unchanged (`ServerDeviceProfileTests`).
These transcodes are covered by request tests only and haven't been checked against a live Jellyfin server.
Vivid retains its shared controls, engine, subtitle inventory and next-episode behaviour.
The item the player opens asks for `Trickplay` in `Fields`, and when Jellyfin (10.9 and later, with trickplay images generated) returns sheets for the playing media source, scrub previews are cropped from `/Videos/{id}/Trickplay/{width}/{sheet}.jpg`, where `{id}` is the playing media source's own ID (an alternate version is an item of its own), fetched with the account's request header and without following redirects.
The narrowest set at least 480 pixels wide is used, otherwise the widest.
Trickplay sheets have not been verified against a live Jellyfin server.
The player also offers text subtitle files Jellyfin keeps beside the media, and its text streams while transcoding, fetched with the account's request headers and without following redirects.
MP4 text subtitles (`mov_text`) have no file format of their own, so Vivid asks for them as SRT, for a transcode and for a smaller download.
A transcode carries one audio track, so the Audio menu lists the file's tracks, and choosing another reloads playback at the same point with that track.
Each row is named by Jellyfin's `DisplayTitle`, and also carries the stream's own `Title`, which only tells Vivid's automatic pick whether a track holds just signs and songs; a smaller download saves both.
On a transcode the file's PGS, VobSub and DVB tracks are listed too, and Jellyfin draws the chosen one into the video: choosing one, or Auto choosing one, reloads playback at the same point with Jellyfin burning it in, and choosing anything else reloads without it.
A forced track Auto shows only because no subtitle language is chosen is never burned in.
Vivid plays that burn-in only when the transcode URL confirms it (`SubtitleMethod=Encode` for that stream).
If Jellyfin answers without confirming it, or the burned-in stream itself won't open, playback carries on without subtitles, a notice says so and that track isn't offered again until another title plays.
If the burn-in request fails (a dropped connection, a timeout or an HTTP error), or the stream fails for a network, sign-in or rate-limit reason, only that attempt is affected.
Subtitle style and delay don't change a burned-in track, and direct play is unchanged.
The burn-in is covered by request tests only and hasn't been checked against a live Jellyfin server.
While Jellyfin transcodes, Stats gives a short reason read from `TranscodeReasons` in its transcode URL and the limits Vivid asked for; see [Why the server converts](../playback/README.md#why-the-server-converts).
This is covered by request tests and hasn't been checked against a live Jellyfin server.
The detail-page subtitle menus list the same files beside the embedded tracks, and a choice made there is applied when playback starts, on a transcode too.
A new item (or a Start Over) that never reaches its first frame is retired with Jellyfin's `Failed` stop flag so it does not reset resume progress or mark a title watched.
Recovery reloads, retries, seeks that reload the stream and quality or track changes of an item that has already started keep reporting its position.
From the first frame Vivid reports start, progress and stop normally with the real position, or the saved one until a resume that started early is back at it, and Jellyfin's resume settings decide what is kept, as for Jellyfin's own apps: by default a play that stays under 5% resets the resume point to the start, over 90% marks the title played, and a title shorter than five minutes is marked played instead of keeping a resume point.
Vivid's separate completion policy still marks a title played at 90%, at a credits marker or on a natural end.
Jellyfin keeps a position reported during credits that start before 90% as a resume point, so when a finished title is closed Vivid sends the played action again if it has one, which clears it.
Overlapping playback starts use an attempt identity so an older Jellyfin response cannot replace a newer session.
Progress reporting and retirement are serialised during Jellyfin replacement.
Validation failure before retirement preserves the previous session; cancellation after retirement leaves no stopped session referenced by the bridge.
PlaybackInfo uses `AutoOpenLiveStream=false`, so cancelled or superseded negotiations are discarded locally without sending a stop that could clear current server playback.
While Next Up shows, the next episode's metadata and PlaybackInfo answer are fetched ahead of its start and dropped the same way when they no longer apply; see [Preparing the next episode](../playback/architecture.md#preparing-the-next-episode).
The player's Stream badge on Apple TV reads each video stream's `VideoRangeType`, `DvProfile`, `DvBlSignalCompatibilityId` and `Hdr10PlusPresentFlag` to show the Dolby Vision profile (for example DV P8.1), HDR10+, HDR10 or HLG; `DOVIInvalid` streams aren't labelled as Dolby Vision.
Detail pages, version pickers and Continue Watching in the Apple TV Home focus info show the same label.
Audio starts with Settings > Playback > Audio Language (or a language picked earlier in the viewing or saved on the device for the series), mapped from its catalogue ordinal to the stream index sent as PlaybackInfo's `AudioStreamIndex`; the server's `DefaultAudioStreamIndex` isn't used for streaming.
`/Sessions/Playing` and `/Sessions/Playing/Progress` send the stream indexes of the playing audio and of the viewer's subtitle selection: the audio track switched to, a server subtitle file's stream index, an embedded subtitle's index when the file plays directly, or -1 for none or an OpenSubtitles file.
A skip-back replay's track isn't reported: while one is showing, the report is what it would be for the selection the replay goes back to (-1 for Off).
On a transcode, the audio is the one track the session asked for, and an embedded subtitle keeps the index the session started with; a server subtitle file, Off and an OpenSubtitles file are still reported as they are.
Jellyfin can remember these selections for the user's other clients, depending on its playback settings; that hasn't been checked against a live server.

On iPhone and iPad, AirPlay to a video receiver starts a separate PlaybackInfo negotiation for the receiver (see [AirPlay video](../playback/architecture.md#airplay-video)).
Its profile offers only what the receiver plays: HLS with H.264 (up to 1080p) or HEVC (up to 2160p) video and AAC, AC-3 or E-AC-3 audio, or a direct MP4, M4V or MOV file with those video codecs and AAC, AC-3, E-AC-3 or ALAC audio, so Jellyfin will often transcode or remux.
Dolby Vision and HDR10+ are transcoded to H.264 at up to 1080p, while HDR10 and HLG HEVC can be copied.
Text subtitles are requested as WebVTT renditions in the HLS stream (`Hls`), selected on the receiver, and bitmap subtitles are burned in (`Encode`); sidecar files, OpenSubtitles downloads and Vivid's subtitle styling don't reach the receiver.
The receiver can't send request headers, so its URL carries the account's access token as `ApiKey`.
Vivid uses `ApiKey` rather than `api_key`, which newer Jellyfin servers may accept only with legacy authorisation turned on; which server versions accept each hasn't been checked against a live server.
The receiver, and Jellyfin's access logs, can see that URL; Vivid never logs or stores it.
blurbery checked the receiver session against a Jellyfin server with an Apple TV 4K; other Jellyfin versions haven't been tried.

When playback loads, Vivid requests `GET /MediaSegments/{mediaSourceId}` (Jellyfin 10.10 and later) for each media source, in parallel and capped at two seconds.
An older server, an error or a slow reply leaves that source without server markers and never fails playback.
A refusal of this optional request, even a 401, never signs anyone out; only the main requests can, once Jellyfin has [confirmed it](../server-connections.md#refused-requests-on-emby-and-jellyfin).
`Intro`, `Outro` (credits) and `Recap` segments become the file's skip markers: the earliest valid segment of each kind is used, converted from ticks to seconds.
Plugins that write media segments, such as Intro Skipper, are picked up this way.
While the Intro & Credit Skipper is on, these fill only the kinds TheIntroDB and IntroDB lack; while it is off, they are used alone.
See [marker timing](../playback/architecture.md#introdb-marker-timing).
`ProviderIds` are read one ID at a time, so a null or non-text value for one provider doesn't drop the series' IMDb and TMDb IDs the lookups use.
The media-segment path hasn't been checked against a live Jellyfin server.

When a movie, series, season or episode detail page opens, Vivid asks `GET /Items/{id}/ThemeSongs` for its theme song.
`inheritFromParent` is turned on only for seasons and episodes, so a movie or series without a theme doesn't pick one up from the folders above it.
`OwnerId` (a GUID on Jellyfin) says which title the song belongs to; a missing or empty value means the title itself.
The first song is downloaded from `/Audio/{id}/stream.{container}?static=true`.
Of a container list such as `mov,mp4,m4a`, the first one Apple's player opens is used.
A container it can't open, such as Ogg or Opus, is asked for as an mp3 conversion (`/Audio/{id}/stream.mp3?audioCodec=mp3`), which needs the account to be allowed to transcode audio.
When Jellyfin doesn't name the container, the file comes from `/Audio/{id}/stream?static=true` and its `Content-Type` or first bytes decide its format; one Apple's player doesn't open is asked for again as mp3.
`/universal` isn't used because it answers with a redirect, which the connection refuses.
The song is downloaded with the account's authorisation header, never a token in the URL, and played from a temporary file, of which the three newest are kept.
The lookup gives up after four seconds, and opening the song, including the mp3 fallback, has 20 seconds in all; a download stops as soon as it passes 32 MB, and any failure, even a 401, just means no music: it never signs anyone out.
The theme music path hasn't been checked against a live Jellyfin server.

Only the Apple TV detail page requests local trailers and extras (`extras=1` on Vivid's own item route).
Other reads, including iPhone and iPad detail pages and Vivid's MDBList, Simkl and Trakt syncs, skip extras.
The detail then asks for `LocalTrailerCount` and `SpecialFeatureCount` with its other fields and reads `GET /Items/{id}/LocalTrailers` and `GET /Items/{id}/SpecialFeatures` side by side, as the account's user.
A server already seen to need the older routes is asked at `/Users/{userId}/Items/{id}/LocalTrailers` and `/Users/{userId}/Items/{id}/SpecialFeatures`.
A count of zero skips its list; a count Jellyfin doesn't send doesn't.
Each entry becomes an extra on the detail with its own item ID, name, runtime and its own Primary, Thumb or Backdrop image.
`ExtraType` gives the kind (Trailer, Featurette, Clip, Behind the Scenes or Deleted Scene; any other type reads Extra, and theme songs and theme videos are left out); without one, a local trailer is a Trailer and a special feature an Extra.
Trailers come first, and an item in both lists is kept once.
Apple TV shows them in the Trailers row after any YouTube trailers and plays them in Vivid's player from the start, through the same watch and `PlaybackInfo` path as any other item.
Each list has two seconds, and one that is refused (even with a 401), fails or is late is left out: the detail still loads and nobody is signed out.
Seasons, episodes and collections aren't asked.
The local trailers and extras path is covered by request tests only and hasn't been checked against a live Jellyfin server.

Library browsing requests card metadata without cast, media sources, streams or chapters; detail and playback requests retain the full fields.
Collections keep the full fields, and season and episode lists leave out only what their rows never show.
Library browsing sends `CollapseBoxSetItems=false`, so a server set to group movies or shows into collections still lists every title in its library and collections stay on their own pages.
TV Shows libraries sort by Date Last Episode Added with `SortBy=DateLastContentAdded,SortName`.
Jellyfin has no sort by the newest episode's air date, so Date Last Episode Released isn't offered on Jellyfin.
A collection lists its titles without a sort of Vivid's own, so Jellyfin uses the collection's display order (release date unless it was changed on the server).
Both are covered by provider tests and follow Jellyfin's server source; neither has been checked against a live server with grouping turned on.
Library's Playlists lists the user's playlists A to Z with their primary image and `ChildCount`, and keeps a playlist whose `MediaType` is Video or missing, so audio, photo, book and mixed (Unknown) playlists are left out.
Opening one asks `GET /Playlists/{id}/Items` with `UserId`, `StartIndex`, `Limit` and the browse fields, with no sort, so its titles keep the playlist's order, 60 at a time.
An episode there shows its series' poster, title and an "S1 E2 · Title" line, and opens the episode.
Playlists are covered by request tests only and haven't been checked against a live Jellyfin server.
Cast and crew route IDs, and those of people found by Search, map to native person IDs in one bounded dictionary per server and user, capped at 4,000 people.
Older per-person defaults keys move into it on first use.
Vivid keeps each library’s ID and collection type for five minutes, separately for each server, Jellyfin user and login.
Watched state, favourites and pagination remain in browse responses.
Favourites lists movies, series, seasons and episodes, because the heart is offered on all four; the types stay named so favourite people and collections don't appear there.
A favourite episode shows its series' poster and title with the "S1 E2 · Title" line, as in a playlist.
A bounded check of two 60-title movie pages reduced response size by about 91% and measured 3.4–4.4 seconds instead of about 7 seconds; these are individual server/network observations, not an on-device performance guarantee.

Jellyfin libraries omit Resolution from Sort and open a saved resolution sort in title order, A to Z.
In Progress uses Jellyfin’s `Filters=IsResumable` directly for movies, including when mobile Browse sends only the Movies library ID.
From [Jellyfin 12.0](https://github.com/jellyfin/jellyfin/blob/v12.0/Jellyfin.Server.Implementations/Item/BaseItemRepository.TranslateQuery.cs), the same filter finds series with an episode in progress or a mix of watched and unwatched episodes.
Vivid uses it directly for TV Shows and mixed libraries on those servers, sharing playback’s ten-minute cache of the version from `/System/Info/Public`.

On [older servers](https://github.com/jellyfin/jellyfin/blob/v10.11.6/Jellyfin.Server.Implementations/Item/BaseItemRepository.cs) or when the version is unknown, Vivid first pages through resumable episodes in the library with `/Items`, `Recursive=true` and `Filters=IsResumable`.
This lookup only finds series with an episode stopped partway through.
Vivid collects each `SeriesId` once and includes resumable movie IDs for mixed results.
Jellyfin applies the other filters, sort and page limits to those titles with `Ids`, so two episodes of a series take one place in the grid.
An empty watchlist skips the lookup, and an empty intersection with the watchlist returns an empty page.

With any watch status, a query for a library of one kind asks for that kind alone, even when mobile Browse sends only the library ID.
Before Jellyfin 12, `IsPlayed` works out a series from its episodes only when `Series` is the one type asked for, and then counts a series as watched once any episode is played, so a part-watched series shows under Watched there on every device.

A [saved Home row](../server-connections.md#saved-library-rows) can also set a minimum **TMDb Rating**, sent as `MinCommunityRating`, which compares Jellyfin's community rating.
It has not been checked against a live Jellyfin server.

Vivid keeps the result in memory for later pages of the same query, separately for each sign-in, user and profile, for up to eight listings.
Loading the first page again refreshes the result.
Each lookup reads at most ten pages of 200 items and keeps at most 48 distinct title IDs of up to 64 bytes each.
If the lookup exceeds those limits or the resulting URL would exceed 2,048 bytes, Vivid uses Jellyfin’s native resumable filter for the listing.
On older servers that fallback checks the series’ own position and can miss a series when only its episodes have resume points.
If the watchlist alone makes the fallback URL too long, Vivid reports the combination as unsupported.
An empty page before the reported total or a mismatched start index fails the lookup so the grid never pages through a partial result.

Guest stars follow the regular cast with their character names.
When a crew member’s `Role` is missing, empty or all spaces, Vivid uses their `Type` for the credit.
An explicit null still leaves the job unset.
On iPhone and iPad, the series' `Status` supplies the Continuing Series or Complete Series label.
A fractional critic score is left out without losing the detail page or a decimal community score.
The version summary and player badges match the hero’s 1440P and 8K labels.
A 2560×1080 ultrawide file remains 1080p.

For a [Jellyfin series](https://github.com/jellyfin/jellyfin/blob/master/MediaBrowser.Controller/Entities/TV/Series.cs), `ChildCount` counts seasons and can include Specials.
Vivid uses `RecursiveItemCount` for the server's episode total and leaves missing counts blank.
For each season, Vivid limits the unplayed count to the episode total before subtracting it to find how many episodes the viewer has watched.
Jellyfin 12.2 can count every version of an episode in a season's `RecursiveItemCount` and `UnplayedItemCount`, and copies `RecursiveItemCount` into `ChildCount` when both are requested, so a season of 8 episodes with two versions each reports 16. The seasons request is paired with a light one asking for `ChildCount` alone, which Jellyfin returns with versions grouped.
Only when a season's grouped count is lower does the core list the series' episodes once and recount episodes, watched and unplayed from the grouped rows of each season whose episodes have more than one version.
A season detail page runs the same check for its own season before listing its episodes.
Seasons without versions keep the server's counts, and a failed check or listing leaves them unchanged.
Jellyfin counts a started episode as unplayed, so Vivid leaves watched and unplayed counts unknown until an episode is watched, including when grouping versions.
This keeps a series on Vivid’s watchlist if Trakt removes it while the viewer has started an episode but finished none.
A confirmed empty season keeps its zero counts so the spoiler filter skips it.
When several seasons are partly watched, the series page prefers a regular season over Specials unless a resume point or an episode in progress takes priority.
When a series page opens, Vivid also reads the series' 50 last played episodes with their played dates, and the last one watched can decide the season.
Vivid treats an episode that Jellyfin marks as missing, virtual or offline as having no file, even when Jellyfin lists a placeholder media source for it, so Play and Next Up skip it.
Next Up names it when it passes over it; see [Playback](../playback/README.md).
Episode detail mapping retains watched flags and tick-based resume positions.
Continue Watching carries the tapped episode ID through the iOS and tvOS season loader.
When Jellyfin groups multiple versions under a different representative ID, the core fetches the requested episode alongside the season list and substitutes its exact ID, progress and media sources into that episode row.
Vivid matches the exact episode ID first, then the season and episode numbers together, so a special with the same episode number keeps its place.
Earlier unwatched episodes do not override an explicit resume selection; Next Up keeps the server’s ordering, apart from new seasons of shows the user had finished, which go to the front.
On iPhone, initial episode-rail positioning does not replace Jellyfin’s requested resume episode; a user scroll can change the selected episode.

Artwork links ask Jellyfin for at most 780 pixels wide (1920 for backgrounds) at quality 90.
On iPhone and iPad, a poster, background or thumb drawn smaller than that asks for the width it is drawn at on that screen instead, rounded up to 300, 500, 780, 1280 or 1920 pixels and never more than the link's own width, so detail heroes and full-width backgrounds keep their full size (`ServerArtworkSizing`).
Logos and people's photos keep their widths.
A filled box can need more width than it has: until an image has been seen, a background is assumed to be 16:9 and a primary image a 2:3 poster, and a primary image that turns out wider, such as an episode still in a poster card, asks again at a width that covers the card while the first image stays up.
Home's saved rows and Home's and Browse's first cards are warmed at the width those cards ask for, or not downloaded at all when a wider copy of the artwork is already saved on disk, which the warm or the card uses instead; a card warmed wider is drawn from that copy instead of asking for its own width, and one warmed narrower stands in while its own width loads.
The Home widget, the profile poster wall and the background tint sample keep full widths.
A box that crosses a width step, after a rotation or a fold, loads the new width from the server unless a wider copy is already saved, and keeps the old image up meanwhile.
When a card's own width isn't saved on disk but a wider copy of the same artwork is, the card loads that copy, so artwork saved by an earlier build still shows offline; the disk is checked once per artwork and width each session, before the card loads.
Apple TV keeps the links exactly as the Jellyfin core builds them.

Jellyfin series discovery cards use portrait posters on iOS and tvOS, including newly added episodes or seasons.
Series posters request the main series artwork rather than episode or season artwork.
The season list is the exception: each season there carries its own poster when Jellyfin has one, and the series poster otherwise, so the Apple TV series page and an episode's page on iPhone and iPad show the season's artwork, as they do on Emby.
Continue Watching and Next Up retain the same card sizing and layout as Emby and Silo.
On Home their episode cards show the episode's backdrop, kept in `seriesBackdropUrl`, which Jellyfin's Resume and NextUp items fill with the series background (`ParentBackdropItemId`) when the episode has no backdrop of its own, as is usual.
The Home spotlight shows the same background for those episodes; the same rows elsewhere, such as the player's On Deck, keep the episode preview image.
Episode stills remain separate for the episode lists inside detail pages.

Home refreshes Jellyfin as it does every provider, following the [Home refresh policy](../server-connections.md#home-refresh): on entry, after playback and watched changes, on pull to refresh, and five minutes after the last successful refresh while Home is visible.
The fallback timer stops while Home is hidden, the app is inactive, or playback is presented.
Independent Home requests run concurrently, with latest-library rows fetched in pairs in server order.
Home, See All, library browsing and search request card metadata and user data without cast, chapters, taglines, media sources, streams, child counts or the primary image aspect ratio.
Season and detail requests keep their counts, and playback keeps the full file details.
A series' season list leaves out cast, chapters and file details, and a season's episode list leaves out cast and chapters, because their rows never show them.
Apple TV reads favourites from episode lists when available and rechecks the shown episodes on return.
A title's page asks Jellyfin for its item once: the favourite flag and the version, audio and subtitle choices come from the same reply.
A film or episode already cached on Apple TV takes two requests, because its page also asks for the playback details beside the item.
From Jellyfin 12, each version of a film or episode is an item of its own, with its own place and favourite flag, and every list but Continue Watching holds only the primary version.
A title with several versions and no place of its own therefore asks `GET /UserItems/{id}/UserData` for each other version, and resumes the one played last, in that version.
Its page also asks `GET /Items?Ids=` for all its versions, which answers with the listed one, for the favourite flag, and a favourite or Watchlist change to another version is made to the listed one.
These lookups have two seconds, are skipped on older servers, and leave the item as it was when they fail.
A season's episode list doesn't make them, so an episode part-watched in another version shows no progress bar there until its page opens.
They follow Jellyfin's source and are covered by request tests only.
On iPhone and iPad, **Undo** after Mark as Watched puts the watched state, place, play count and last played date back with one `POST /UserItems/{id}/UserData` (Jellyfin 10.9 and later), or from Jellyfin 12 one for each version.
Whether Jellyfin clears the date of a title that had never been played hasn't been checked.
A version whose play count or last played date has moved on since the mark was watched somewhere else, so it keeps what it has.
Vivid reads the versions as the card's menu opens, and offers no Undo when it can't tell what one had before the mark.
This hasn't been checked against a live Jellyfin server yet.
A film or episode marked watched while its page loads has its playback details asked for again.
A Continue Watching, Next Up or latest-library row the server answers with an error fails Home only when Home has shown that row before, in the saved Home it opens with or since the app started; Home then keeps what it shows and tries again, as before.
A row Home has never shown is left empty instead, so one library the server can't list doesn't keep the rest of Home from loading.
Home also still fails when every row fails, the library list or user settings can't be read, or a failure isn't about one row: no connection, a timeout, rate limiting (HTTP 408 or 429), a cancelled load, or a changed or ended sign-in.
Updates still depend on the Jellyfin server completing its library scan and returning current data.

[See All](../server-connections.md#see-all-on-home) opens a Latest row's parent library in date added order, newest first.
It pages separate Continue Watching and Next Up rows through `/UserItems/Resume` and `/Shows/NextUp` with `StartIndex` and `Limit`.
Both keep Home's video filter and fields, and Next Up keeps `EnableResumable=false`.
See All asks for the total, which tells it whether more titles follow.
Home's own Continue Watching and Next Up rows, the search for returning shows, the Calendar and Top Shelf never read it, so they send `EnableTotalRecordCount=false`.
Jellyfin 10.11 finds each started series' next episode in turn and stops at the limit, but looks up every one when the total is wanted (`TVSeriesManager.GetResult`, read in its 10.11.6 source); the titles it returns are the same.
Home's time to load hasn't been measured with and without it.
The combined Continue Watching row pages Continue Watching to its end, then Next Up from its start, skipping titles already shown.
A new season of a show the user had finished goes to the front of Next Up for up to 30 days, five shows at most, when its first episode was added after the show was last watched and hasn't been started.
[NextUpReturns](../../iosApp/iosApp/Networking/NextUpReturns.swift) searches the first 200 Next Up episodes in the background after Home loads, hourly at most, or ten minutes after a search that failed and at once when the libraries left out of Home change.
It keeps only item IDs, dates and the IDs of those libraries on the device, by profile.
Each Home load then asks about those episodes, and which libraries are left out, beside its own requests and never waits for the answer, so a slow server shows its own order.
Shows join the front at Home's first load or after Vivid has been in the background, so an open row doesn't gain one.
Coming back from the background they're checked again first, so one played or left out of Home meanwhile doesn't show.
Marking one of the show's seasons, or the whole show, unwatched in Vivid takes it off the front until a later search finds it again.
A season isn't brought forward again once its first episode has been started.
Libraries the user leaves out of Home stay out.
`ReturningShowsTests` covers this with stand-in servers only.

Home supports a Jellyfin-specific option to combine Continue Watching and Next Up.
The shared 12-row Home limit applies after combining rows.
Spotlight presents the combined Continue Watching choice too, interleaving resume and Next Up items within its ten-slide limit.
iPhone, iPad and Apple TV support eight saved server-account cards.
Person IDs map to Vivid navigation IDs within the Jellyfin account, including crew.
More Like This uses Jellyfin’s similar-items endpoint on iOS and tvOS.

Downloads respect the account's download permission.
For a movie or single episode on Auto at Original quality, Vivid requests the media source shown in Download Options, even when Jellyfin lists another source first.
The download keeps the edition Jellyfin names for that source, which [Downloaded copies when the server is away](../playback/architecture.md#downloaded-copies-when-the-server-is-away) uses.
An episode's download also keeps the last episode number its file holds (`IndexNumberEnd`, or its own number when Jellyfin sends none), so [offline Next Up](../playback/architecture.md#offline-next-up) doesn't take the second half of a double episode for one that isn't downloaded.
That has not been verified with a double episode on a live Jellyfin server.
As its transfer starts, a download asks for its file's media segments and saves the intro, credits and recap with it.
The request is optional and limited to two seconds, so a server that has none or doesn't answer delays the start by two seconds at most and never fails the download.
A download made by an earlier version has none until it's downloaded again.
An account that may also transcode playback (`EnableVideoPlaybackTranscoding`) can download movies, episodes, seasons and whole series at 20, 10, 5, 2 or 1 Mbps: Vivid saves the server's playback transcode of `/Videos/{Id}/stream.mp4` (H.264 with its video bitrate capped to the chosen preset, stereo AAC on top, in MP4, up to 4K at 20 Mbps, 1080p at 10 and 5 Mbps, 720p at 2 Mbps and 480p at 1 Mbps, with embedded text subtitles saved as separate files) through the background session, so it keeps downloading with the app closed.
The smaller file holds one audio track, in the series' remembered language or Settings > Playback > Audio Language, as [the playback architecture](../playback/architecture.md) describes.
Download Options names that language from the title's details, which keep the server's own default audio track and leave a track without a number when the server gave it none.
Progress uses a size estimate when the runtime gives a valid byte count, then the actual size when the file finishes.
In a season or series download each episode's record names the series as its content ID, as Silo's do, with the episode kept as its episode ID; a single episode download keeps the episode as its content ID.
An interrupted transfer resumes only if Apple's downloader has usable resume data, which a server can't normally offer for a transcode it's still producing, so it usually starts again.
A 1 Mbps season was checked end to end against a live Jellyfin server from the iOS simulator.
Download Season and Download All Episodes register each present episode with a media file in one request, skipping missing or virtual episodes and episodes already downloaded.
Jellyfin's season episode lists carry every grouped version of an episode, so the series download sheet and Choose Episodes list them (for example 4K HDR and 1080p) the same way as on Silo, and choosing one registers each episode with its matching source.
An episode without that version uses the server's usual file.
A smaller quality is a playback transcode of the chosen source; a 4K version only offers 4K transcodes.
A 1080p version and a 2 Mbps transcode of single episodes were checked against a live Jellyfin server from the iOS simulator.
Downloads take their watched state from Jellyfin as well as from offline playback: when Vivid comes to the foreground and when the Downloads tab opens, it reads the played state and resume position of every downloaded item from `/Items?UserId=…&Ids=…`, so an episode watched by streaming, in Vivid or another app, shows as watched and is offered by Free up space.
Progress from offline playback goes to Jellyfin at the next download sync, or once the connection returns, as a playback stop report (`/Sessions/Playing/Stopped` with only `ItemId` and `PositionTicks`), which Jellyfin's source shows it accepts without a prior start (not yet checked against a live server), so its resume settings decide what is kept, as for a streamed play, rather than a direct `UserData` write that would bypass them.
The report carries no `PlaySessionId`, so it can't end a transcode, and no `MediaSourceId`, so it updates the downloaded item itself.
Jellyfin records the sync time as the last played date when it keeps a position or marks the title played, logs the stop in its activity log and notifies plugins such as webhooks, and a report for an item it no longer has changes nothing and is accepted, so partial progress for it leaves the queue.
Offline completion still follows with the separate watched write, which keeps its queue entry until that write succeeds; retries repeat only the watched write, not a stop Jellyfin has acknowledged once Vivid has saved that acknowledgement.
A stop carries no time of its own, so before sending any Vivid reads the queued titles' state and compares Jellyfin's last played date with when each was watched offline.
When Jellyfin's is more than a minute later and its place is further on, or the title is watched there, the old stop isn't sent.
An offline finish still sends its watched mark if Jellyfin doesn't have the title watched; the mark clears the position, so a newer place Jellyfin had is sent again after it.
Without a date the stop goes as before, and so does one whose state the server refuses or answers unreadably.
If the server can't be reached or has failed, the queue waits for the next sync.
Up to 10.11 Jellyfin's date is when the last play started, so a play already running elsewhere when the offline viewing ended doesn't count as newer.
A stop whose answer never arrived, or whose acknowledgement wasn't saved before the app closed, stays queued and can be sent again.
A stop Jellyfin refuses outright for another reason (a 4xx other than 401, 408 or 429, or a 401 while the sign-in still works) is reported back as an error, so it doesn't hold up the rest of the queue and leaves it after the usual retries, unless the item was watched to the end.
Offline progress still waiting to be sent keeps its local state, and marking an item unwatched on the server clears it on the device.
The stop report's request shape is covered by a provider test; it hasn't been checked against a live Jellyfin server.
Series monitoring runs on the device, as described in [the playback architecture](../playback/architecture.md#series-monitoring-on-emby-and-jellyfin), because Jellyfin keeps no download records for Vivid to subscribe to.
On Jellyfin, Settings > Downloads > New Series Downloads sets the defaults for Episodes to Keep, Delete Watched Episodes and Storage Limit.
These defaults apply to series you start downloading from then on.
Only a monitoring rule with Delete Watched Episodes turned on can automatically delete watched episodes.
This is covered by provider and merge tests in the iOS simulator and hasn't been checked against a live Jellyfin server.
Emby Sync jobs, server-side series subscriptions and server administration are not implemented.
Watchlists are account-scoped: Vivid keeps its own per server and user, and syncs it between the person's iPhone, iPad and Apple TV through the private iCloud vault (see [Emby and Jellyfin watchlists](../server-connections.md#emby-and-jellyfin-watchlists)).
Watchlists too long for one address are read in batches (see [Long watchlists](../server-connections.md#long-watchlists)).
The Watchlist page lists the last title added first, from the dates Vivid keeps (`WatchlistOrderRequest`); trackers, Live and the Calendar still read it in the server's order.
Search reads the account's own policy (`MaxParentalRating` and `BlockUnratedItems`) before it looks in other saved profiles, and shows none for an account with a limit.
Jellyfin has no request for hiding a title from Continue Watching, so removing items is not offered and Continue Watching follows the server.
Vivid syncs watchlist changes and sends newly confirmed watches directly to MDBList, Simkl or Trakt when connected.
It uses the full list without the extra checks for hidden entries on Silo.
Eligible shared preferences sync through Vivid’s private iCloud vault.
[Series choices and the spoiler options](../server-connections.md#playback-choices-that-sync) sync in a record of their own; other playback and subtitle preferences and sync checkpoints remain device-local.
Deleting the saved profile removes the preferences kept on the device for that server and user.
Collection browsing is supported; collection editing and Jellyfin realtime events are not implemented.
Jellyfin users are server accounts, not Silo household viewing profiles.

## Cinema intros

With Settings > Playback > Cinema Intros on, opening the player on a streamed title asks for the item and for `GET /Items/{id}/Intros` together (`GET /Users/{userId}/Items/{id}/Intros` on a server seen to need the routes from before 10.9), through the connection's optional GET, which adds the account's `UserId`.
The list request is dropped as soon as the item turns out not to be a movie about to start from its beginning.
Jellyfin answers with whatever its intro providers supply, so a server without one, such as a cinema mode plugin, returns an empty list and the movie plays straight away.
Each intro is an item with its own ID and plays through the normal watch route, as local trailers do, but with no start or progress report: only the ping, and then the `/Sessions/Playing/Stopped` marked `Failed` that ends a load which never reached its first frame, which carries no position and saves no watch state.
The behaviour in the player is described in [Cinema intros](../playback/README.md#cinema-intros).
The requests are covered by tests on stubbed replies only; they haven't been checked against a live Jellyfin server with an intro provider.

## Prism

Prism, Vivid's SharePlay Watch Together, finds the group's title on a Jellyfin server through the adapter's existing routes: the catalogue search (`SearchTerm` with `IncludeItemTypes`), item details with their `ProviderIds` and `MediaSources`, and a season's episodes.
It adds no Jellyfin request of its own; IDs are compared on the item details, and each media source is a version Prism can pick by running time.
Nothing about the Jellyfin server, account or items crosses SharePlay; see [Prism](../playback/README.md#prism) and [server connections](../server-connections.md#prism).

## Apple TV Top Shelf

Top Shelf loads Continue Watching and Next Up directly from this provider’s native endpoints, independently of the in-app combined-row setting.
It preserves the exact episode ID and resume position, asks for each item's overview for the carousel's summary, and keeps the existing detail and direct-play actions.
In the carousel an episode shows its own background when it has one, then its series' background, then its own still, while a film only ever shows its own; the poster rows show the main series poster for an episode.
Each picture is requested at 1x and 2x sizes.
Credentials come from the selected native Apple TV user’s saved account; the account, native user and credential epoch are checked again before returning the response.
Silo retains its existing Top Shelf request path.
Personalised content is shown for the active saved profile, however many are saved, when it is signed in with no PIN, Vivid still remembers its profile, the profile launch behaviour doesn't ask on every launch, its time-away lock hasn't expired and no profile choice is pending; otherwise Top Shelf shows static Vivid artwork.
Account changes request a system refresh.
See [server connections](../server-connections.md) for the full rule.

Focused native Top Shelf request/mapping checks and the tvOS extension build passed.
A read-only Jellyfin check returned both rows and a credential-free series poster URL returned HTTP 200.
Jellyfin Top Shelf presentation and interactions on the Apple TV Home Screen still need device verification.
This implementation is included in the published source; TestFlight availability is tracked in App Store Connect and its beta source mappings.

## Verification

Jellyfin 12.1.0 live checks passed for authentication, library views, full catalogue fields, resume and next-up rows, latest items, filters, movie details, similar titles, seasons, episodes and PlaybackInfo negotiation.
A direct-play stream returned an authenticated HTTP 206 response for a bounded 4 KiB read.
These checks did not submit watched-progress changes.

- Fifteen focused Jellyfin XCTest cases and six extracted Home/Spotlight tests passed using the production provider sources and wire models in a temporary macOS harness.
  Host services were stubbed.
- Fifty-four deterministic lifecycle checks execute the complete production start, stop and progress methods with instrumented server/settings boundaries.
  They cover overlapping starts, cancellation, pending-start invalidation, progress ordering, validation failure and completion after a failed stop.
  Removing either production start/stop invalidation caused a runtime test failure.
  The harness includes both start overloads, resolution and the production request/route types; it bypasses the preparation cache and diagnostic timing.
  These checks do not exercise prepared-cache reuse, the media engine or real network timing.
- The [full iOS simulator test suite and tvOS simulator build](https://github.com/blurbery/vivid/actions/runs/35497384531) passed for application revision `04910755d2f6c0f22ff2b8976ba6b7eb58b074fe`, including the final review fixes.
  Focused playback end/recovery, early-display, auth-refresh and native-profile checks also passed.
- The signed iPhone Debug build was installed in place on iPhone 16 Pro Max, with app/extension versions, signing, provisioning and the patched media-library marker verified.
  After testing the integration and follow-up UI/browsing fixes, blurbery accepted it for review.
  The later concurrency review fixes passed automated checks but have not been installed on that phone.
- iOS/iPadOS and tvOS 0.14.3 (33) were distributed through TestFlight.
  Subsequent device feedback identified a multi-version Continue Watching mismatch on both platforms.
  The follow-up exact-episode fix passed 24 provider tests and 17 extracted request-routing assertions; a read-only live check resolved the affected episode’s exact ID, progress and audio/subtitle metadata.
  A missing resume version (HTTP 404 after the legacy fallback) leaves the valid season rows available without inventing resume state; authentication, cancellation, transport and server failures still propagate.
  These checks do not establish on-device UI performance, and do not establish a complete device matrix for the follow-up fix.
  Use App Store Connect’s per-build source mappings to identify the distributed revision.
- Season counts for episodes with several versions were checked read-only against a Jellyfin 12.2 server from the iOS simulator.
  Seasons with versions reported `RecursiveItemCount` above their episode lists (12 for 6 episodes, and 7 for 4 episodes that each report two versions, so the excess is not always a simple doubling), while `ChildCount` requested on its own matched the lists.
  Before the `ChildCount` check was added, the fixed seasons route and a season detail returned the episode-list counts for every season with versions, and a series without versions kept matching counts.
  The check itself is covered by focused provider tests and a simulator build, not a further live run.
  Watched counts for seasons with versions are covered by provider tests only, as no watched state was changed on the server.
- Automated tests pin the deterministic parts of the live-check backlog, on the iOS simulator.
  `JellyfinAirPlayQueryTests` covers the AirPlay receiver URL: it carries the token once as `ApiKey`, never `api_key`, and keeps the server's base path and other query items.
  `ServerSkipMarkerEdgeCaseTests` and `VerificationBacklogJellyfinTests` cover media-segment parsing and each version keeping its own segments; `ServerScrubPreviewEdgeCaseTests` covers choosing and reading trickplay sets; `ServerThemeSongFormatTests` covers theme song containers, routes and replies; `OfflineStopReportSyncTests` covers the offline stop reports; and `VerificationBacklogJellyfinTests` also covers the Quick Connect code screen's states and reading a PlaybackInfo burn-in offer.
  They don't show which Jellyfin versions accept `ApiKey`, that a live server sends these replies, or how the Apple TV Quick Connect screens take focus.
- Full on-device settings coverage, saved-account switching, native Apple TV user switching, the Apple TV Quick Connect screens, live tvOS playback, media-segment skip markers, trickplay previews, bitmap subtitle burn-in, theme music, offline stop reports, local trailers and extras, and older Jellyfin server versions still need verification.


For an iOS Debug test launch, `VIVID_SHOW_SERVER_SETUP=1` opens the provider chooser before account restoration.
This launch-only switch does not sign out saved accounts or reset Keychain/iCloud data.
Ordinary launches retain their existing behaviour.
