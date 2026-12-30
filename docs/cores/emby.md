<p align="center"><img src="../branding/vivid-mark-silver.png" width="96" height="96" alt="Vivid logo"></p>
<p align="center"><strong>Vivid</strong></p>
<h1 align="center">Emby server core</h1>
<p align="center"><a href="../README.md">Documentation</a> · <a href="vivid.md">Vivid core</a> · <a href="../server-connections.md">Server connections</a></p>

---

Emby is available on iPhone, iPad and Apple TV.
It connects to Emby and translates its library, media sources and user state into Vivid's screens and local player.
Its current feature and verification limits are listed below.

> [!IMPORTANT]
> Emby playback and account switching have been device-tested on iPhone and Apple TV.
> The adapter still has the limits listed below.
> Physical iPad coverage and a complete format/transcoding matrix remain outstanding.

## Provider boundary

Emby uses its own server identity, native user ID, authentication headers, endpoints and playback reporting.
Credential query parameters such as `ApiKey` and `api_key` are removed from server-provided transcode URLs, because Vivid sends credentials in request headers.
Vivid joins a transcode's root-relative address (`TranscodingUrl`, such as `/videos/...`) to the server address and `/emby`, keeping any reverse-proxy base path, as Emby's own clients do; an address that already starts with that base is used as sent (`ServerTranscodingURLTests`).
That Emby sends the address without `/emby` comes from how its clients join it, not from a live check.
A plus sign in a query Vivid builds, such as the MA15+ rating or a search for Romeo + Juliet, goes out as `%2B` ([why](../server-connections.md#existing-connection-code)); that hasn't been checked against a live Emby server.
AirPlay video receivers are the exception: a receiver can't send request headers, so the stream address Vivid gives one carries the account's access token as `api_key` (see [Playback and settings](#playback-and-settings)).
Silo keeps its existing connection and Protocol V3 path.
Shared networking and player code dispatch to Emby only for an Emby account; defaults for Silo remain unchanged.
The signed-in account's requests, apart from optional ones that answer nothing on any failure (such as people search and a title's extras), report whether they got a reply to Vivid's [connection state](../server-connections.md#connection-state-and-retries), which probes `/System/Info/Public` under the `/emby` base, and a GET that loses its connection or fails its name lookup is sent once more; neither has been checked against a live Emby server going down.
Address fallback, TMDb lookup, direct-play HDR options and download checks remain scoped to Emby.
For a server with [extra addresses](../server-connections.md#extra-server-addresses), an account request to the address in use that gets no reply has Vivid ask that address again and move to another that answers as the same server; the check reads `/System/Info/Public` under the `/emby` base without following redirects.

More Like This on iPhone, iPad and Apple TV uses Emby’s native similar-items endpoint with browse fields only and retains results in the existing account-scoped cache. iPhone and iPad pass the detail page's own item, so the movie isn't fetched again.
Artwork links ask Emby for at most 780 pixels wide (1920 for backgrounds) at quality 90.
On iPhone and iPad, a poster, background or thumb drawn smaller than that asks for the width it is drawn at on that screen instead, rounded up to 300, 500, 780, 1280 or 1920 pixels and never more than the link's own width, so detail heroes and full-width backgrounds keep their full size (`ServerArtworkSizing`).
Logos and people's photos keep their widths.
A filled box can need more width than it has: until an image has been seen, a background is assumed to be 16:9 and a primary image a 2:3 poster, and a primary image that turns out wider, such as an episode still in a poster card, asks again at a width that covers the card while the first image stays up.
Home's saved rows and Home's and Browse's first cards are warmed at the width those cards ask for, or not downloaded at all when a wider copy of the artwork is already saved on disk, which the warm or the card uses instead; a card warmed wider is drawn from that copy instead of asking for its own width, and one warmed narrower stands in while its own width loads.
The Home widget, the profile poster wall and the background tint sample keep full widths.
A box that crosses a width step, after a rotation or a fold, loads the new width from the server unless a wider copy is already saved, and keeps the old image up meanwhile.
When a card's own width isn't saved on disk but a wider copy of the same artwork is, the card loads that copy, so artwork saved by an earlier build still shows offline; the disk is checked once per artwork and width each session, before the card loads.
Apple TV keeps the links exactly as the Emby core builds them.
Emby item artwork shares in-flight image bytes across display, crop and palette sizes of the same link, with one retry for a timeout or lost connection; prefetching does not retry HTTP failures.
On iOS and tvOS, the shared artwork view adds up to three recovery attempts after 2, 5 and 15 seconds for temporary transport failures and HTTP 408/500/502/503/504 responses.
Each round retains the existing single transport retry, for at most eight transport attempts or four HTTP attempts per uninterrupted view task.
This applies to Silo, Emby and Jellyfin.
Missing artwork, authentication errors, rate limits, decoding failures and cancellation are not retried by this recovery policy.
Cancelling the view task stops its recovery, and successful cached images retain their existing behaviour.
A longer outage can still leave placeholders until the view loads again.
This artwork recovery policy doesn't change how recommendations are requested.

Server addresses and account credentials are supplied at setup, not embedded in the build.
Tokens remain in Keychain under Vivid's current storage identity and can be copied between the user’s devices through Vivid’s private iCloud account vault.
The entered password is not retained.
Account changes invalidate obsolete requests, and Emby credentials are not sent to TMDb or IntroDB.

## Setup and browsing

Rows and messages Vivid writes itself, such as Continue Watching, Next Up, Latest and error text, follow Vivid's language; titles and other metadata come from Emby in the server's metadata language.
See [Localisation](../localisation.md).

On iPhone, iPad and Apple TV, the Emby provider card opens the existing native server and login form.
Setup probes `/System/Info/Public`; login uses `/Users/AuthenticateByName`.
Jellyfin can answer that probe under the `/emby` base too, so a reply whose `ProductName` names Jellyfin is turned down and the address form offers to continue as Jellyfin; see [server type detection](../server-connections.md#server-type-detection).
A reply without a product name is accepted as before, so a real Emby server is never turned away.
This is covered by `ServerTypeDetectionTests` and hasn't been checked against a live server.
An explicitly entered HTTPS address keeps HTTPS during Emby discovery.
Saved sessions retain the native Emby user ID.
A 401 ends the session only once Emby has [confirmed it](../server-connections.md#refused-requests-on-emby-and-jellyfin).
One that can't be confirmed reads as a server that can't be reached, but never lets a downloaded copy play in its place.
Outside the hours an account's access schedule allows, Emby [documents](https://dev.emby.media/doc/restapi/Parental-Control.html) a 401 with `X-Application-Error-Code: ParentalControl`: Vivid keeps the sign-in and shows "This account can’t be used right now. Your server limits when it can be used." where the error would appear.
That the same token works again once the schedule allows it hasn't been checked against a live Emby server.
The current user's details come from `/Users/{userId}`, and its `Policy.IsAdministrator` becomes the Admin or User shown on the profile in Settings.

The library list carries each library's own image: when the server's view for a library reports a `Primary` image tag, Vivid passes that image along with the library.
The Library tab's library cards show it on iPhone, iPad and Apple TV, and a library without one shows its symbol on a plain tile on iPhone and iPad, and a collage of its own posters on Apple TV, which keeps the symbol tile while the posters load or when none of the titles it samples has one.
This has not been verified against a live Emby server.

### Emby Connect

Emby users linked to an [Emby Connect](https://emby.media/connect.html) account can sign in without their server password.
The sign-in form offers it on iPhone, iPad and Apple TV (a round Emby Connect button under Sign in on iPhone and iPad, a Use Emby Connect row on Apple TV), and Add Profile, Sign In and Update Login on an Emby profile offer it too.
Vivid asks Emby's own service for a PIN (`POST https://connect.emby.media/service/pin`, with Vivid's generated Emby device ID and an `X-Application: Vivid/<version>` header) and shows it.
The user enters it at emby.media/pin with their Emby Connect email and password, which Vivid never sees.
Vivid checks the PIN every five seconds (`GET /service/pin`), exchanges it for an Emby Connect token (`POST /service/pin/authenticate`) and lists that account's linked servers (`GET /service/servers`).
It picks the server whose `SystemId` matches this server's `/System/Info/Public` ID, then calls this server's `/Connect/Exchange` with that server's access key, which returns the linked local user's access token; the username comes from `/Users/{id}`.
Only the address the user set up is contacted; the addresses Emby Connect reports are ignored.
The Emby Connect token and server list are used once and not stored, and the saved session is an ordinary Emby session, as after a password sign-in.
Update Login still refuses an Emby Connect account linked to a different local user.
An account not linked to this server shows "This Emby Connect account isn't linked to a user on this server".
A PIN the service no longer knows (404 or 410), or ten minutes without approval, offers a new PIN.
A temporary failure while waiting (no connection, a timeout, rate limiting or a server error) keeps waiting, the steps after approval are tried up to three times, and once the PIN is approved the code screen can't be cancelled or replaced with a new PIN while the session is saved.
Local-only users with no Emby Connect link still sign in with their password.
Emby itself has no Quick Connect.

PIN creation and the waiting screen were checked on the iPad simulator against Emby's live service, with a local stand-in for the Emby server.
The server list, `/Connect/Exchange` and the local user read are covered by a request test.
PIN creation, the approval poll, PIN expiry and the Connect sign-in call use a session the tests can't replace, so they have no automated test.
A full sign-in with a real Emby Connect account hasn't been run yet.
Apple TV builds, but its Emby Connect screens haven't been run.

<table width="100%">
  <thead><tr><th align="left">Area</th><th align="left" width="10000">Current implementation</th></tr></thead>
  <tbody>
    <tr><td>Home</td><td>Before Emby 4.10.0.4, read the user's legacy Home settings and load supported video sections in their configured order. Vivid reads <code>/usersettings/{userId}</code> (Emby 4.9.0.23 and later) and falls back to DisplayPreferences when that route returns 404. Emby 4.10.0.4 and later use HomeSections with the appropriate display mode.</td></tr>
    <tr><td>Home rows</td><td>Continue Watching, Next Up, library-specific latest media, Collections and Recently Released Movies have legacy mappings. No fabricated Spotlight or generic Recently Added row is added. Emby's My Media section (<code>userviews</code>) lists libraries rather than items, so it is left out of Home and Home Sections instead of occupying an empty row. Those old rows are also excluded from the Emby cache; cached hero slides cannot recreate removed feed rows. A hidden row that feeds Spotlight is rebuilt from those slides for Spotlight only. While none of the chosen Spotlight rows is in the list Emby sends this device, hidden rows load only if fewer than three visible rows have titles to fill in with. Both Home API paths skip item requests for locally hidden rows unless Spotlight or the visible combined Continue Watching row needs them. Skipped row names and IDs remain available in Settings so the rows can be enabled again.</td></tr>
    <tr><td>Mobile hero</td><td>Emby uses the shared mobile spotlight, including its artwork treatment and metadata line. Cached Home metadata supplies classification, year, genre and rating when available, including parent-series metadata for episode slides.</td></tr>
    <tr><td>Collections</td><td>The mobile Collections page shows Emby BoxSet poster cards under a single Collections header, as on Apple TV. Collection lists request only the primary image, without counts, overviews or user data, and Library shows the last list straight away on a return visit while it refreshes. Emby works out each collection's count title by title for the user: on Emby 4.10.2.0 with 162 collections, measured once from the Apple TV simulator, each library's list took 3 to 16 seconds with counts and about 0.2 seconds without, and one list of every collection took 22 seconds with counts. The Home Collections row's list still asks for counts (<code>counts=true</code>), in the background, and keeps them, because Automatic picks the largest collections; Library's Collections list fills counts in from it, so on a first visit a count can take many seconds to appear after its poster (that request took 18 to 22 seconds here), and counts stay hidden if it fails, for example when Emby sends nothing for 30 seconds (Vivid's request timeout for Emby). After a failure Vivid waits 5 minutes before asking again, unless you pull to refresh on Home or open the Collections settings. iPhone and iPad hide the count badge until it arrives rather than showing Smart. Opening one requests its direct members with recursion and automatic collection grouping disabled. On Emby 4.8.0.16 and later the members are sorted by <code>DisplayOrder</code>, so they follow the display order set on the collection (release date unless it was changed to name), as in Emby's own web app. Older servers get no sort, which is also what Emby's web app sends them. If the version check fails, that page fails and can be retried, rather than loading in a different order and repeating or skipping titles. This is covered by provider tests and hasn't been checked with a signed-in request against a live server. A fresh first page replaces stale cached membership.</td></tr>
    <tr><td>Live's series</td><td>A <a href="../server-connections.md#live-channels">Live channel</a> reads a whole series with one request to <code>/Shows/{id}/Episodes</code> without a season, asking for <code>PremiereDate</code>, <code>Overview</code>, <code>MediaSources</code> and <code>UserData</code> with <code>IsMissing=false</code>. The files are asked for because an episode without any reads as missing; their tracks aren't. This is covered by request tests only and hasn't been checked against a live Emby server. Its picker reads the last 100 films and episodes the user watched from <code>/Users/{userId}/Items</code> with <code>Filters=IsPlayed</code> and <code>SortBy=DatePlayed</code>.</td></tr>
    <tr><td>Playlists</td><td>Library's Playlists asks <code>/Users/{userId}/Items</code> with <code>IncludeItemTypes=Playlist</code>, <code>Recursive=true</code>, <code>Fields=ChildCount</code>, <code>SortBy=SortName</code> and only the primary image, and keeps a playlist whose <code>MediaType</code> is Video or missing, so audio, photo, book and mixed (Unknown) playlists are left out.
Opening one asks <code>/Playlists/{id}/Items</code> with the user's ID, <code>StartIndex</code>, <code>Limit</code> and the browse fields, with no sort, so its titles keep the playlist's order, 60 at a time.
Each episode shows its series' poster (<code>/Items/{seriesId}/Images/Primary</code>, tagged with <code>SeriesPrimaryImageTag</code> when Emby sends it) rather than its own still, with the series title and an "S1 E2 · Title" line, and opens the episode.
This is covered by request tests only and hasn't been checked against a live Emby server.</td></tr>
    <tr><td>Seasons</td><td>Season queries are nonrecursive and accept only Season records. Known season numbers display as Season 1, Season 2 and so on; zero displays as Specials. Custom Emby names such as Reacher’s Gone Tomorrow no longer replace the numbered label. Missing/invalid season numbers retain the supplied name. This is an Emby-only client mapping; server metadata and Silo naming are unchanged. Each episode request is restricted to one season; iOS also warms other season lists for later navigation. Counts fall back to ChildCount when RecursiveItemCount is absent.</td></tr>
    <tr><td>Versions</td><td>MediaSources supply stable version IDs, tracks and technical metadata. Resolution labels consider width as well as cropped height: 3840×1606 is classified as 4K, and 1920×802 as 1080p. Original dimensions remain in the video-track data. Emby sends no edition, so Vivid reads one from each source's file path and name: a <code>{edition-Extended}</code> tag, the version suffix Emby groups files by (<code>Movie (2001) - Director's Cut.mkv</code>), the words after the year, or a bracketed tag. The title before the year is never read, so a film called "The Final Cut" isn't taken for an edition, and an episode's edition comes only from a tag. A tag keeps its own words unless it is exactly a known edition, so <code>{edition-Theatrical Remastered}</code> stays apart from <code>{edition-Theatrical}</code>, and quality words such as 4K or 2160p never make an edition. The source's name is read only when Emby sends no path, and then only when it is exactly an edition's name, such as "Extended". Files without one share the Standard edition. This is covered by tests and hasn't been checked against a live Emby server.</td></tr>
    <tr><td>Theme music</td><td>When a movie, series, season or episode detail page opens, Vivid asks <code>/Items/{id}/ThemeSongs</code> with the user's ID, <code>Fields=MediaSources</code> and <code>InheritFromParent</code> turned on only for seasons and episodes, so a movie or series without a theme doesn't pick one up from the folders above it. <code>OwnerId</code> (a number on Emby) says which title the song belongs to; a missing or zero value means the title itself. The first song is downloaded from <code>/Audio/{id}/stream.{container}?Static=true</code>, or as an mp3 conversion (<code>/Audio/{id}/stream.mp3?AudioCodec=mp3</code>) when the container isn't one Apple's player opens, which needs the account to be allowed to transcode audio. When Emby doesn't name the container, the file comes from <code>/Audio/{id}/stream?Static=true</code> and its <code>Content-Type</code> or first bytes decide its format; one Apple's player doesn't open is asked for again as mp3. <code>/universal</code> isn't used because it answers with a redirect, which the connection refuses. The song is downloaded with the account's request headers, never a token in the URL, and played from a temporary file, of which the three newest are kept. The lookup gives up after four seconds, and opening the song, including the mp3 fallback, has 20 seconds in all; a download stops as soon as it passes 32 MB, and any failure, even a 401, just means no music: it never signs anyone out. This is covered by request tests only and hasn't been checked against a live Emby server.</td></tr>
    <tr><td>Local trailers and extras</td><td>Only the Apple TV detail page requests local trailers and extras (<code>extras=1</code> on Vivid's own item route).
Other reads, including iPhone and iPad detail pages and Vivid's MDBList, Simkl and Trakt syncs, skip extras.
The detail then asks for <code>LocalTrailerCount</code> and <code>SpecialFeatureCount</code> with its other fields and reads <code>/Users/{userId}/Items/{id}/LocalTrailers</code> and <code>/Users/{userId}/Items/{id}/SpecialFeatures</code> side by side.
A count of zero skips its list; a count Emby doesn't send doesn't.
Each entry becomes an extra on the detail with its own item ID, name, runtime and its own Primary, Thumb or Backdrop image.
<code>ExtraType</code> gives the kind (Trailer, Featurette, Clip, Behind the Scenes or Deleted Scene; any other type reads Extra, and theme songs and theme videos are left out); without one, a local trailer is a Trailer and a special feature an Extra.
Trailers come first, and an item in both lists is kept once.
Apple TV shows them in the Trailers row after any YouTube trailers and plays them in Vivid's player from the start, through the same watch and <code>PlaybackInfo</code> path as any other item.
Each list has two seconds, and one that is refused (even with a 401), fails or is late is left out: the detail still loads and nobody is signed out.
Seasons, episodes and collections aren't asked.
This is covered by request tests only and hasn't been checked against a live Emby server.</td></tr>
    <tr><td>People search</td><td>Search's <a href="../server-connections.md#people">People row</a> asks <code>/Persons</code> with <code>SearchTerm</code>, the user's ID, <code>Limit=20</code> and only the primary image, so only people in the libraries the user can see are listed.
Each person's numeric Emby ID is the ID the person page reads, and the photo uses the same 300-pixel-wide primary image as the Cast &amp; Crew rail.
A failure leaves the row out without an error and doesn't touch the title results.
This is covered by request tests only and hasn't been checked against a live Emby server.</td></tr>
  </tbody>
</table>

[Saved library rows](../server-connections.md#saved-library-rows) use the catalogue fields and the selected library’s ParentId.
Choose for me matches the built-in Studios & Networks brands against server tags and library IDs already in memory for the current profile.
This includes network names stored as studio tags.
The picker never starts a TMDb lookup or a library index refresh.
For series, the picker checks playback and audio options on the next episode.
Choose for me reads `OriginalLanguage` when Emby supplies it.
Otherwise it offers Audio Language against the selected file's tracks.
A metadata preference or a dub cannot establish a film's original language.
On Emby versions before 4.9.0.17, Vivid rejects Date Last Episode Released before saving a Home row and reports the unsupported sort on existing rows.
Ordinary browsing keeps its fallback to the most recently added episode.
Emby libraries omit Resolution from Sort and open a saved resolution sort in title order, A to Z.

Vivid reads cast and crew from Emby's `People`, including person IDs and photos.
Guest stars follow the regular cast with their character names, and directors and writers appear in the existing crew groups.
When a crew member’s `Role` is missing, empty or all spaces, Vivid uses their `Type` for the credit.
On iPhone and iPad, a series' `Status` supplies the Continuing Series or Complete Series label.
The season count uses [Emby's `SeasonCount`](https://dev.emby.media/reference/pluginapi/MediaBrowser.Model.Dto.BaseItemDto.html) when available, then `ChildCount`, which can include Specials.
The episode total comes from `RecursiveItemCount` and stays blank if Emby omits it.
For a season, Vivid limits `UserData.UnplayedItemCount` to the episode total before subtracting it to find how many episodes the viewer has watched.
Emby counts a started episode as unplayed and gives no in-progress count, so a season's counts are only reported once an episode in it is watched; until then they stay unknown, which keeps a started series on the Trakt-synced watchlist.
When several seasons are partly watched, the series page prefers a regular season over Specials unless a resume point or an episode in progress takes priority.
When a series page opens, Vivid also reads the series' 50 last played episodes with their played dates, and the last one watched can decide the season.
A fractional critic score is left out without losing the detail page or a decimal community score.
The version summary and player badges match the hero’s 1440P and 8K labels.
A 2560×1080 ultrawide file remains 1080p.
Vivid treats an episode that Emby marks as missing, virtual or offline as having no file, even when Emby lists a placeholder media source for it, so Play and Next Up skip it.
Next Up names it when it passes over it; see [Playback](../playback/README.md).

Home, See All, library browsing and search request card metadata and user data without cast, chapters, taglines, media sources, streams, child counts or the primary image aspect ratio.
Emby leaves ratings, the content rating and the release or air date out of a list unless `Fields` names them ([since 4.2](https://emby.media/community/index.php?/topic/74601-42-new-optional-fields/)), and the last played date too (since 4.8.1, as `UserDataLastPlayedDate`).
Card lists ask for `OfficialRating`, `CommunityRating`, `CriticRating` and `PremiereDate`, season and episode lists ask for `PremiereDate`, and only Home, a series' Play, the Calendar's watch history and the downloads' progress ask for the last played date.
Emby's post names list requests in general, and the season and episode lists haven't been checked on their own against a live server.
Season and detail requests keep their counts, and playback keeps the full file details.
A series' season list leaves out cast, chapters and file details, and a season's episode list leaves out cast and chapters, because their rows never show them.
Apple TV reads favourites from episode lists when available and rechecks the shown episodes on return.
A title's page asks Emby for its item once: the favourite flag and the version, audio and subtitle choices come from the same reply.
A film or episode already cached on Apple TV takes two requests, because its page also asks for the playback details beside the item.
A film or episode marked watched while its page loads has its playback details asked for again.
Home rows load up to three at a time and are still shown in the server's order.
A row the server answers with an error fails Home only when Home has shown that row before, in the saved Home it opens with or since the app started; Home then keeps what it shows and tries again, as before.
A row Home has never shown is left empty instead, so one section the server can't list doesn't keep the rest of Home from loading.
Home also still fails when every row it asked for fails, or when a failure isn't about one row: no connection, a timeout, rate limiting (HTTP 408 or 429), a cancelled load, or a changed or ended sign-in.
Each row's result is matched to its own row by index.
Optimised builds before iOS/iPadOS 0.14.3 (51) and tvOS 0.14.3 (49) filed every result under the first row, so Continue Watching could show another row's items while the other rows stayed empty; the iOS suite now also runs optimised in CI after each merge to main to catch this kind of fault.
Native library-ID mappings are reused for five minutes and the server version for ten, partitioned by server, Emby user and login epoch.
The collection list timings in the Collections row are the only measurements recorded for these Emby changes, and they are single simulator runs.

[See All](../server-connections.md#see-all-on-home) opens a library's Latest row in date added order, newest first, when the row identifies its parent library.
For separate Continue Watching and Next Up rows, Vivid sends `StartIndex` and `Limit` with the same fields and options as Home.
Before Emby 4.10.0.4, it reads the user's Home settings to choose `IncludeNextUp` for Resume and keeps `LegacyNextUp` on for Next Up.
On newer servers it pages the original Home section by ID, and that covers every server-defined row.
On older servers it also pages the Collections and Recently Released Movies rows with the same queries as Home.
The combined Continue Watching row pages Continue Watching to its end, then Next Up from its start, skipping titles already shown.
On newer servers the Next Up half is the user's own Next Up section, found by type in `/Users/{id}/HomeSections`, or `/Shows/NextUp` when Home supplied the row itself.
A new season of a show the user had finished goes to the front of Next Up for up to 30 days, five shows at most, when its first episode was added after the show was last watched and hasn't been started.
Before Emby 4.10.0.4, when Emby merges Next Up into Resume, it follows the titles already started, and keeps the server's place when they fill the first page.
[NextUpReturns](../../iosApp/iosApp/Networking/NextUpReturns.swift) searches the first 200 Next Up episodes in the background after Home loads, hourly at most, or ten minutes after a search that failed and at once when the libraries left out of Home change.
It keeps only item IDs, dates and the IDs of those libraries on the device, by profile.
Each Home load then asks about those episodes, and which libraries are left out, beside its own requests and never waits for the answer, so a slow server shows its own order.
Shows join the front at Home's first load or after Vivid has been in the background, so an open row doesn't gain one.
Coming back from the background they're checked again first, so one played or left out of Home meanwhile doesn't show.
Marking one of the show's seasons, or the whole show, unwatched in Vivid takes it off the front until a later search finds it again.
A season isn't brought forward again once its first episode has been started, or once the show has been removed from Continue Watching in Vivid; a season added after that can be.
Libraries the user leaves out of Home stay out.
`ReturningShowsTests` covers this with stand-in servers only.

Continue Watching and Next Up name the episode beneath the series title, after its unpadded season and episode number, as in `S1 E3 · Episode title`.
An episode missing either number keeps whichever it has, as in `S1 · Episode title` or `E3 · Episode title`.
Partly watched cards use the same white progress bar along the artwork's bottom edge as episode cards on series details.
A part-watched card in Continue Watching offers **Remove from Continue Watching** in its menu, on Home and on the row's See All page.
Vivid sends `POST /Users/{id}/Items/{itemId}/HideFromResume` with `Hide=true`, which Emby's published API schema doesn't list but other clients use; it's expected to keep the resume point.
Hiding an episode is expected to hide its whole show until it's played again, so episodes read **Remove Show from Continue Watching** and Vivid takes the show's other cards off Continue Watching and Next Up too.
A card that isn't part watched, such as a Next Up episode in the combined row, doesn't offer it, because Emby has no request for that.
On iPhone and iPad, a brief **Undo** puts the card back, by sending the same request with `Hide=false`.
After Mark as Watched, Undo reads the title again and compares its play count and last played date with how the mark left it, then sends `DELETE /Users/{id}/PlayedItems/{itemId}` and the old place through `/Sessions/Playing/Stopped`.
This hasn't been checked against a live Emby server yet.
On Home, episode cards in these two rows show the episode's backdrop, which Emby fills with the series background (`ParentBackdropItemId`) when the episode has no backdrop of its own, as is usual, so no extra request is made.
The Home spotlight shows the same background.

TV Shows libraries sort by Date Last Episode Released with `SortBy=LastContentPremiereDate,SortName` and by Date Last Episode Added with `DateLastContentAdded,SortName`, the values Emby's own web app sends for series.
Emby's web app only offers the first from Emby 4.9.0.17, so on older servers Vivid sends `DateLastContentAdded,SortName` for it instead, using the cached server version; if the version check fails, that page fails and can be retried.
Both mappings and the version fallback are covered by provider tests.

The Home endpoint listed in the 4.9 API schema is not sufficient evidence that the newer Home workflow is usable.
Emby's own client gates it at 4.10.0.4.
Legacy library-navigation tiles, audio and live-TV sections are not mapped into this video feed.

Emby media lists explicitly request `ProductionYear` for Home, Search, library pages, Watchlist and Favourites.
Poster cards display the returned year when **Title & Year** is selected, and series cards in poster grids show a span built from `Status` and `EndDate` instead ("2021 - Present", "2005 - 2017"); **Title Only** and **Artwork Only** retain their existing behaviour.
The year arrives in the existing list response, without additional per-poster metadata requests.
Favourites lists movies, series, seasons and episodes, because the heart is offered on all four; the types stay named so favourite people and collections don't appear there.
A favourite episode shows its series' poster and title with the "S1 E2 · Title" line, as in a playlist.
Items without a server-provided year have no year caption.

## Playback and settings

For [availability alerts](../server-connections.md#availability-alerts) on iPhone and iPad, the Emby adapter passes playback restrictions and item availability from the signed-in user’s watch details to the alert check.
Vivid requires a matching file and skips offline, missing, virtual and placeholder items or an explicit playback denial.
The simulator tests cover these rules with sample data.
Live Emby delivery and playback from an alert remain unverified.

`EmbyPlayback` negotiates through `/Items/{id}/PlaybackInfo`, converts audio ordinals to Emby stream indices, and supplies direct-file or HLS inputs to Lucid Engine.
Vivid's [managed reader](player-engine.md#buffering-and-quality) fetches HTTPS direct-play files in parallel when the length is known and the first range has a strong ETag, and follows media redirects to other HTTPS origins without Emby credentials.
Lucid reads transcodes, plain HTTP and sources marked as live or still recording.
If the reader cannot restore a dropped connection, Vivid reopens the stream at the same point, usually with the same session.
A server now reached at another address gets a new session instead, and a reopen that doesn't play ends at Retry.
See [Dropped connections](../playback/architecture.md#dropped-connections).
Scrub previews on iPhone, iPad and Apple TV come from Emby's own seek preview thumbnails where the server has made them for the video.
Emby keeps a video's stills in one BIF file per width and serves it to a signed-in user from `GET /Videos/{id}/index.bif?Width=`; Vivid asks for width 320, Emby's default.
`EmbyPlayback` builds the BIF address when it prepares playback, but no BIF request is sent until the load's first frame is up.
Then [EmbyScrubPreviews](../../iosApp/iosApp/Screens/Player/EmbyScrubPreviews.swift) reads the file's header and index with one `Range` request for its first 64 KiB (a second only when the index is longer, past about 8,000 stills), and stills are fetched by `Range` as a scrub needs them; see [Tracks, subtitles and previews](../playback/architecture.md#tracks-subtitles-and-previews).
Every request carries the account's request headers and never follows a redirect.
A 404 means the item has no previews and isn't asked again for that load.
A server or proxy that ignores `Range` sends the whole file, which Vivid keeps and slices when it's 16 MB or less and otherwise gives up on.
The route names an item, not a media source, so when an item has several versions only the item's own file (media source `mediasource_{item id}`) gets Emby's stills.
Without Emby's stills, iPhone and iPad read scrub previews from the stream where AVFoundation can, and Vivid otherwise makes stills from the file's own keyframes on direct play (see [Tracks, subtitles and previews](../playback/architecture.md#tracks-subtitles-and-previews)).
The route, its required `Width` parameter, its item-only addressing and its sign-in requirement were checked against the API description an Emby 4.10 server publishes.
The test server had no generated preview files, so the BIF layout Vivid reads (taken from the published format description), the available widths, `Range` support on this route and the `mediasource_{item id}` naming have not been verified against a live server; they are covered by tests on files made in the tests only.
Its device profile comes from the shared [decode capabilities](../../iosApp/iosApp/Shared/AppleDecodeCapabilities.swift) and is named `Vivid` in the request, the same as Jellyfin's. On Apple TV 4K, iPhone and iPad it offers direct play of H.264, HEVC, AV1, MPEG-2 and VP9 with no device resolution limit, and Lucid Engine chooses hardware or software decoding when the file loads.
It also offers MP2 audio, and MPEG-4 Part 2 video (XviD and DivX as `mpeg4`, DivX 3 as `msmpeg4v3`) up to 1080p, 30 fps, 8-bit and 20 Mbps, which Lucid decodes in software where the device has no hardware decoder for it.
VC-1 isn't offered: its decoder runs on one thread, and a Blu-ray remux hasn't been shown to play in real time on the oldest supported devices, so Emby converts it.
The MPEG-4 and MP2 formats are covered by request tests and haven't been tried with real files on a live Emby server.
Every Emby item loads with video on, even when the server's details leave out the video codec, so a missing codec never costs the picture, Picture in Picture or Emby's own seek-bar previews.
Vivid asks VideoToolbox once whether the device decodes AV1 in hardware (`VTIsHardwareDecodeSupported`).
Without it, as on chips older than the A17 Pro and M3, the profile adds the AV1 software limits Apple TV HD uses: Main profile, up to 10-bit, 1080p, 30 fps and 3 Mbps.
AV1 outside those limits, such as 4K, 1080p60 or a bitrate over 3 Mbps, is left for Emby to transcode instead of being decoded on the CPU, to HEVC or H.264 depending on the server and what Vivid asks for, and HDR AV1 may arrive as SDR; if the account can't transcode, it won't play.
Apart from MPEG-4 Part 2, the profile keeps no device resolution limit for the other codecs, and a device with AV1 hardware still direct plays AV1 at any size.
VP9 isn't probed: its VideoToolbox decoder is a supplemental one that reports no hardware unless the app registers it, and Vivid doesn't, so VP9 keeps direct playing as before.
These limits are covered by request tests only; which devices report AV1 hardware hasn't been checked on hardware or against a live Emby server.
On Apple TV HD and the simulators the request has an overall 1920×1080 ceiling and only offers the codecs VideoToolbox decodes in hardware (H.264 on Apple TV HD's A8, which has no hardware HEVC decoder) plus three software decoders, each kept within the limits Vivid's test files cover: AV1 (Main profile, up to 10-bit) and VP9 (Profile 0, 8-bit) up to 1080p at 30 fps and 3 Mbps, and MPEG-2 (Main profile, 8-bit) up to 720×480 at 31 fps and 7 Mbps.
H.264 is limited to 8-bit at up to 60 fps.
Anything outside those limits, including 4K, HEVC, 10-bit H.264 and PAL DVD video, is left for Emby to transcode to H.264 HLS at 1080p or lower.
If the account can't transcode, or Emby returns no transcoding URL, that title won't play on Apple TV HD.
These limits are covered by request tests only; they haven't been checked on Apple TV HD hardware or against a live Emby server.
When Emby transcodes for Lucid Engine, Vivid asks for HLS with fragmented MP4 segments (`Container` `m4s,ts`, which Emby's own web client sends to Emby 4.7.0.16 and later, as client logs on the [Emby forum](https://emby.media/community/topic/123811-recordings-not-completing/page/2/) show), or MPEG-TS on an Emby server older than 4.7.0.16, with the same codecs and channels as below (the version comes from `/System/Info/Public`, a lookup that never signs anyone out, even on a 401 from a proxy).
`Container` `mp4`, which Jellyfin uses, isn't sent, because Emby's handling of it isn't documented.
Emby reports a 4.x version there, so a version of 10 or more (a Jellyfin server saved as an Emby account) or none at all keeps the earlier request: MPEG-TS HLS with H.264 and stereo AAC.
The video may be H.264 or HEVC, with H.264 first, so Emby still encodes H.264 (its HEVC encoding, added in 4.9, is marked experimental) and copies an HEVC source when only the audio or container has to change.
HEVC is offered only where VideoToolbox decodes it in hardware, so Apple TV HD and the simulators still get H.264.
A copy carries HDR, so an HDR source (by `VideoRange` or `ExtendedVideoType`) is offered HEVC only when the display reports HDR10 or HLG; on any other display it's encoded to SDR H.264 as before.
A Dolby Vision source is never offered HEVC, because it isn't documented whether Emby keeps the Dolby Vision configuration record in a copy, and a profile 5 copy without it decodes with the wrong colours; it's encoded to SDR H.264 as before.
The audio may be AAC, AC-3 or E-AC-3, with `MaxAudioChannels` set to the channels the audio route takes when playback is requested (2 to 8), so a surround route keeps a 5.1 or 7.1 track and a stereo route still gets stereo.
Lucid Engine plays the result itself, so this doesn't depend on Apple's HLS player; direct play decisions are unchanged (`ServerDeviceProfileTests`).
These transcodes are covered by request tests only and haven't been checked against a live Emby server.
While Emby transcodes, Stats gives a short reason read from `TranscodeReasons` in its transcode URL and the limits Vivid asked for; see [Why the server converts](../playback/README.md#why-the-server-converts).
This is covered by request tests and hasn't been checked against a live Emby server.
Until a new item (or a Start Over) reaches its first frame, or audio-only playback starts, it only keeps the session alive with `/Sessions/Playing/Ping`, so a failed or abandoned load never starts a watch-progress session and sends no stop.
From then on it sends the position in start, progress and stop reports through `/Sessions/Playing`, `/Sessions/Playing/Progress` and `/Sessions/Playing/Stopped`: the real one, or the saved one until a resume that started early is back at it.
Positions convert between seconds and Emby ticks.
When [playback moves to another device](../playback/README.md#continue-on-another-device), the original player closes an already started session with `Failed` set to true and omits `PositionTicks` to avoid overwriting the receiver's progress.
It releases a transcode even if the stop report fails.
A request test covers direct play and transcoding, but the resulting resume point hasn't been verified on a live Emby server.
Vivid adds no viewing threshold of its own to progress: Emby's own per-library resume settings decide which positions it keeps as resume points (Emby's server is closed source, so Vivid hasn't checked their exact behaviour).
Vivid's separate completion policy still marks a title played at 90%, at a credits marker or on a natural end.
Emby can keep a position reported during credits that start before 90% as a resume point, so when a finished title is closed Vivid sends the played action again if it has one, which clears it.
Transcoded-session cleanup uses Emby's active-encoding endpoint.
The player's Stream badge on Apple TV reads each video stream's `ExtendedVideoType` and `ExtendedVideoSubtype` (for example `DoviProfile81`) to show the Dolby Vision profile (DV P8.1), HDR10+, HDR10 or HLG, and falls back to `VideoRange` on servers that don't send them.
Detail pages, version pickers and Continue Watching in the Apple TV Home focus info show the same label.

While Next Up shows, the next episode's metadata and PlaybackInfo answer are fetched ahead of its start; nothing opens its stream or reports it until the episode starts, and an answer that no longer applies is dropped.
See [Preparing the next episode](../playback/architecture.md#preparing-the-next-episode).

On iPhone and iPad, AirPlay to a video receiver starts a separate PlaybackInfo negotiation for the receiver (see [AirPlay video](../playback/architecture.md#airplay-video)).
Its profile offers only what the receiver plays: MPEG-TS HLS with H.264 video (up to 1080p) and AAC, AC-3 or E-AC-3 audio, or a direct MP4, M4V or MOV file with H.264 or HEVC video and AAC, AC-3, E-AC-3 or ALAC audio, so Emby will often transcode.
HEVC only reaches the receiver as a direct MP4, M4V or MOV file, so HEVC in another container, Dolby Vision and HDR10+ are transcoded to H.264 at up to 1080p.
The receiver's profile keeps MPEG-TS, because Apple's player on the receiver hasn't been checked with Emby's fragmented MP4 HLS (Lucid Engine's own transcodes use it, as described above).
Text subtitles are requested as WebVTT renditions in the HLS stream, selected on the receiver, and bitmap subtitles are burned in; sidecar files, OpenSubtitles downloads and Vivid's subtitle styling don't reach the receiver.
The receiver can't send request headers, so its URL carries the account's access token as `api_key`.
The receiver, and Emby's access logs, can see that URL; Vivid never logs or stores it.
blurbery checked the receiver session against an Emby server with an Apple TV 4K; other Emby versions haven't been tried.

Vivid’s Emby preferences are scoped per server and native user.
Eligible shared preferences can sync through the private iCloud vault, and series choices and the spoiler options through [a record of their own](../server-connections.md#playback-choices-that-sync); other playback and subtitle settings stay device-local.
Deleting the saved profile removes the preferences kept on the device for that server and user.
These are Vivid preferences, not a claim that Emby synchronises them between its own clients.
The shared player exposes embedded subtitles, text subtitle files Emby keeps beside the media (SRT, VTT, ASS and SSA) and device-local caption preferences.
Those files are fetched with the account's request headers, and redirects are refused so credentials never follow them elsewhere.
When Emby transcodes, its text subtitle streams are offered the same way.
MP4 text subtitles (`mov_text`) have no file format of their own, so Vivid asks for them as SRT, for a transcode and for a smaller download.
Emby's open-source 3.0 server converts them that way; current versions haven't been checked.
A transcode carries one audio track, so the Audio menu lists the file's tracks, and choosing another reloads playback at the same point with that track.
Each row is named by Emby's `DisplayTitle`, and also carries the stream's own `Title`, which only tells Vivid's automatic pick whether a track holds just signs and songs; a smaller download saves both.
PGS, VobSub and DVB tracks can't travel beside a transcode, so on a transcode they're listed after the others and Emby draws the chosen one into the video: choosing one, or Auto choosing one, reloads playback at the same point with Emby burning it in, and choosing anything else reloads without it.
A forced track Auto shows only because no subtitle language is chosen is never burned in.
Vivid only plays that burn-in once Emby's transcode URL confirms it (`SubtitleMethod=Encode` for that stream).
If Emby answers without confirming it, or the burned-in stream itself won't open, playback carries on without subtitles, a notice says so and that track isn't offered again until another title plays.
If the burn-in request fails (a dropped connection, a timeout or an HTTP error), or the stream fails for a network, sign-in or rate-limit reason, only that attempt is affected.
Subtitle style and delay don't change a burned-in track.
Direct play is unchanged, as Lucid Engine draws these tracks itself.
The burn-in request and its fallback are covered by request tests; the URL fields were read from a live Emby 4.10 server's logs, but playback with a burned-in track hasn't been checked on a device.
The detail-page subtitle menus list the same files beside the embedded tracks, and a choice made there is applied when playback starts, on a transcode too.
Connecting OpenSubtitles in Plugins also enables manual subtitle search and temporary SRT downloads on iOS and tvOS.
Arbitrary file imports and subtitle translation are not offered.
The five shared [quality choices](../playback/README.md#quality-controls) feed native PlaybackInfo negotiation: Vivid’s kbps ceiling converts to Emby’s bps, and each mode keeps its resolution ceiling.
An eligible one-time buffering fallback reloads the selected source at the current position through the same bridge.
Auto and Original are not enrolled.
Detail Media Information likewise converts Emby’s bps before display.
On Apple TV HD the selected resolution and the device's 1080p limit combine, and the lower one applies.
This does not establish live throttled-playback coverage.

TMDb works through Vivid's [TMDb relay](../tmdb-relay.md), with no personal key.
Emby provider IDs supply metadata identity; when a TMDb ID is absent, the Emby path can resolve an IMDb ID through TMDb.
`ProviderIds` are read one ID at a time, so a null or non-text value for one provider doesn't drop the series' IMDb and TMDb IDs.
IntroDB uses the series IMDb ID; TheIntroDB prefers TMDb and falls back to IMDb.
Both use season/episode numbers through the shared Intro & Credit Skipper toggle and separate automatic-skip switches.
Emby's own skip markers come from the item's chapter markers: `MarkerType` `IntroStart` to the next `IntroEnd` is the intro, and `CreditsStart` to the end of the file is the credits.
Without a later `IntroEnd`, Vivid ends the intro at the next chapter, but only when that chapter starts within three minutes.
That next chapter can itself be a marker, such as `CreditsStart`.
Emby keeps chapters on the item, from its main file, so when an item has several versions, only a version whose runtime is within two seconds of the item's (the same cut, such as a 4K and a 1080p copy) gets these markers; a longer or shorter cut, or a version whose runtime isn't known, gets neither the markers nor the chapter list rather than the main file's.
When an item has several versions and no runtime of its own, none of them gets them; a single version still does.
Emby has no recap marker.
While the Intro & Credit Skipper is on, these fill only the kinds TheIntroDB and IntroDB lack; while it is off, they are used alone.
See [marker timing](../playback/architecture.md#introdb-marker-timing).
The chapter-marker path hasn't been checked against a live Emby server.
Live Emby playback with these integrations still needs verification.

Original-file downloads use the existing download manager with native Emby authentication and the server's download policy.
Their detail-page progress ring, poster artwork and Downloads cards use the shared mobile presentation.
For a movie or single episode on Auto at Original quality, Vivid requests the media source shown in Download Options, even when Emby lists another source first.
The download keeps the edition Emby names for that source, which [Downloaded copies when the server is away](../playback/architecture.md#downloaded-copies-when-the-server-is-away) uses.
An episode's download also keeps the last episode number its file holds (`IndexNumberEnd`, or its own number when Emby sends none), so [offline Next Up](../playback/architecture.md#offline-next-up) doesn't take the second half of a double episode for one that isn't downloaded.
That has not been verified with a double episode on a live Emby server.
The download also saves the intro and credits markers of its file when it's registered, by the same rule as streaming, so another cut gets none.
A download registered by an earlier version has none until it's downloaded again.
On iPhone and iPad, an account allowed to download and to transcode playback (`EnableVideoPlaybackTranscoding`, on by default) can also download a smaller file: Vivid saves the server's playback transcode of `/Videos/{Id}/stream.mp4` (H.264 with its video bitrate capped to the chosen preset, stereo AAC at 128 or 192 kbps on top, in MP4, with a height cap) through the background session, so it keeps downloading with the app closed and needs no Emby Premiere.
The smaller file holds one audio track, in the series' remembered language or Settings > Playback > Audio Language, as [the playback architecture](../playback/architecture.md) describes; a conversion job uses the track Emby chooses.
Download Options names that language from the title's details, which keep the server's own default audio track and leave a track without a number when the server gave it none.
An account that may only use sync transcoding falls back to Emby's native conversion jobs, when the service advertises conversion options for this device.
Emby builds those options from the items being synced and answers `/Sync/Options` with HTTP 500 when no `ItemIds` are named, so registration names the item it will convert and the capability check names one movie or episode from the library.
Emby's [Downloads and Sync feature](https://emby.media/support/articles/Sync-Introduction.html) requires Emby Premiere.
Download Season and Download All Episodes register each present episode with a media file in one request, skipping missing or virtual episodes and episodes already downloaded, in Original or the chosen smaller quality (one conversion job per episode on the fallback).
Emby's season episode lists report only one media source per episode, even when the item has several versions, so the series download sheet and Choose Episodes read each episode's sources from the item itself (`/Users/{UserId}/Items/{Id}`): the first episode of every season and the rest of the selected season when the sheet opens.
That gives them the same original-file versions as Silo, such as 4K HDR and 1080p.
Choosing a version registers each episode on its own with its matching source, reading any episode not yet checked just before it registers.
A 1080p version of a whole season and a 2 Mbps transcode of a single episode were checked against a live Emby 4.9 server from the iOS simulator.
Episode downloads, whether picked on their own or part of a season, are recorded against the series they were requested from, so that series' download menu can list and cancel them even when Emby files the episode under another series item for the same show.
Single episodes registered by earlier versions of Vivid keep their original record and aren't migrated, so they can be missing from that menu.
Series monitoring runs on the device, as described in [the playback architecture](../playback/architecture.md#series-monitoring-on-emby-and-jellyfin), because Emby keeps no download records for Vivid to subscribe to.
Downloads take their watched state from Emby as well as from offline playback: when Vivid comes to the foreground and when the Downloads tab opens, it reads the played state and resume position of every downloaded item from `/Users/{UserId}/Items?Ids=…`, so an episode watched by streaming, in Vivid or another app, shows as watched and is offered by Free up space.
Progress from offline playback goes to Emby at the next download sync, or once the connection returns, as a playback stop report (`/Sessions/Playing/Stopped` with only `ItemId` and `PositionTicks`), so Emby's per-library resume settings are expected to decide what is kept, as for a streamed play, rather than a direct `UserData` write that would bypass them.
That rests on Emby's last open-source server: how current Emby handles a stop with no prior start is unverified.
The report carries no `PlaySessionId`, so it can't end a transcode, and no `MediaSourceId`, so it updates the downloaded item itself.
Emby's own apps have reported offline plays through its sync service (`/Sync/OfflineActions`), which in Emby's last open-source server ran the same resume calculation and kept the original play time; Vivid doesn't use it because it belongs to Emby's Downloads and Sync feature and couldn't be confirmed to work without Emby Premiere.
Offline completion still follows with the separate watched write; if that fails, retries repeat only the watched write, not a stop Emby has acknowledged once Vivid has saved that acknowledgement.
A stop carries no time of its own, so before sending any Vivid reads the queued titles' state and compares Emby's last played date with when each was watched offline.
When Emby's is more than a minute later and its place is further on, or the title is watched there, the old stop isn't sent.
An offline finish still sends its watched mark if Emby doesn't have the title watched; the mark clears the position, so a newer place Emby had is sent again after it.
Without a date the stop goes as before, and so does one whose state the server refuses or answers unreadably.
If the server can't be reached or has failed, the queue waits for the next sync.
A stop whose answer never arrived, or whose acknowledgement wasn't saved before the app closed, stays queued and can be sent again.
A stop Emby refuses outright (a 4xx other than 401, 408 or 429, or a 401 while the sign-in still works) is reported back as an error, so it doesn't hold up the rest of the queue and leaves it after the usual retries, unless the item was watched to the end.
Offline progress still waiting to be sent keeps its local state, and marking an item unwatched on the server clears it on the device.
On Emby, Settings > Downloads > New Series Downloads sets the defaults for Episodes to Keep, Delete Watched Episodes and Storage Limit.
These defaults apply to series you start downloading from then on.
Only a monitoring rule with Delete Watched Episodes turned on can automatically delete watched episodes.
Reading a downloaded episode's state was checked against a live Emby server from the iOS simulator; an episode played on the server reaching the device is covered by provider and merge tests only, as no watched state was changed on the server.
Sending offline progress as a stop report is covered by a provider test of its request shape and hasn't been checked against a live Emby server.

A smaller download is a playback transcode of the chosen source, and a 4K version only offers 4K transcodes.
On an account that can only use the conversion service, Emby chooses the source for a smaller download, so Choose Version is unavailable while a smaller quality is picked.

Smaller downloads offer 20, 10, 5, 2 and 1 Mbps caps.
Streamed transcodes follow Silo's bitrate ladder: up to 4K at 20 Mbps, 1080p at 10 and 5 Mbps, 720p at 2 Mbps and 480p at 1 Mbps, never above the source.
The conversion fallback sets only the bitrate, so Emby chooses its resolution.
Each choice is labelled with that resolution, for example "1080p · 10 Mbps".
A streamed transcode has no length until it finishes, so progress uses an estimate from the bitrate and runtime.
An interrupted transfer resumes only if Apple's downloader has usable resume data, which a server can't normally offer for a transcode it's still producing, so it usually starts again.
Embedded text subtitles aren't carried in the transcoded file, so they're saved beside it as subtitle files, and the same goes for a converted file, whether it's a single item or part of a season or series.
On the conversion fallback, Emby chooses the source version and prepares a complete file before Vivid starts its background transfer, and a job cancelled on the server counts as a failed download; Vivid keeps the converted file's metadata, retries transfer acknowledgements and retains pending cleanup while offline, without restoring deleted downloads.
These controls are mobile-only.
Native routes and original-file byte ranges were checked against Emby 4.9.5.0.
A 1 Mbps streamed episode download was checked end to end against a live Emby 4.9 server from the iOS simulator with the app in the background; the conversion fallback's job creation, progress, transfer and cleanup still require verification with an account that can only use sync transcoding.

The watchlist is Vivid's own, stored on the device per server and user, and syncs between the person's iPhone, iPad and Apple TV through the private iCloud vault (see [Emby and Jellyfin watchlists](../server-connections.md#emby-and-jellyfin-watchlists)).
Watchlists too long for one address are read in batches (see [Long watchlists](../server-connections.md#long-watchlists)).
The Watchlist page lists the last title added first, from the dates Vivid keeps (`WatchlistOrderRequest`); trackers, Live and the Calendar still read it in the server's order.
Search reads the account's own policy (`MaxParentalRating` and `BlockUnratedItems`) before it looks in other saved profiles, and shows none for an account with a limit.
Vivid syncs watchlist changes directly with MDBList, Simkl or Trakt when connected.
It uses the full list without the extra checks for hidden entries on Silo.
Vivid sends completed or explicitly marked watches after Emby confirms the write.
Vivid doesn't import watched history or override Emby resume positions.
Eligible shared preferences and plugin credentials use the private iCloud vault, while native favourites and playback progress use Emby.
See [plugin behaviour and import safeguards](../server-connections.md#plugins-on-iphone-ipad-and-apple-tv).
Collection editing, realtime events and other unmapped features must not be advertised as complete.

In Settings → Home, **Combine Next Up with Continue Watching** puts Emby resume items first, followed by Next Up episodes without duplicate content IDs.
Before Emby 4.10.0.4, when Next Up isn't one of the user's own Home sections but Resume is, Emby already includes Next Up in Resume; Vivid reads that from the user's Home settings and shows the switch as on and locked.
Server-defined Home sections give no such signal, so on newer servers the switch stays Vivid's own.
The combined row is titled Continue Watching and replaces the separate Next Up row while enabled.
This Vivid setting is saved per server/profile, participates in the existing private iCloud preference sync, defaults to off and is available for Emby on iPhone, iPad and Apple TV, except where it's locked on because the older Emby Home already merges the rows.
Jellyfin has a separate provider-scoped preference for the same combined-row behaviour.
The combined row retains the Continue Watching row’s identity and position when that row exists.
Hiding it on Home leaves out both requests, unless it's chosen for Spotlight, which loads both.
If the optional Next Up request fails, loaded Home rows remain available; cancellation and account changes still stop the request.
Turning it off restores Emby’s usual rows.
It does not change server watch history or resume positions.

On iPhone, iPad and Apple TV, Emby library filter options come from Emby’s `/Genres` and `/OfficialRatings` endpoints, scoped to the selected library.
These routes are confirmed in Emby 4.9.5.0’s own API schema; the obsolete `/Items/Filters` routes return 404 on that version.
A [saved Home row](../server-connections.md#saved-library-rows) can also set a minimum **TMDb Rating**, sent as `MinCommunityRating`, which compares Emby's community rating.
It has not been checked against a live Emby server.
Genre, content rating, decade and watch status use native Emby queries; mixed libraries also offer media type.
Different filter categories are combined with AND, with multiple values within a category matched with OR.
Genre is single-select on every provider: choosing another genre replaces the previous one.
Unsupported technical facets and the Match Any switch are not offered on this Emby path.
A–Z uses Emby’s native name-prefix query, with # using its pre-A sort range and All removing the prefix.
Saved unsupported Emby facets are cleared when restored.
Filter-option requests stop after 10,000 rows or 100 pages per endpoint, and iOS offers Retry in the filter menu after a loading failure.
Silo filtering retains its existing behaviour.
On 12 September 2026, the owner confirmed that both Movies and Series filter menus opened and genre filtering worked on Apple TV.
Both platform builds passed, and the owner subsequently confirmed that iOS and tvOS device tests passed.

## Compatible audio

Initial audio selection uses Emby’s existing track metadata.
Vivid prefers a compatible track in the selected language that isn't labelled as an audio description or a commentary, maps its ordinal to the source stream index, and then requests PlaybackInfo.
It preserves an explicit manual choice and falls back to the original choice when no same-language alternative exists.
No separate media probe is added.
The selected language is Settings > Playback > Audio Language, or the language of a track picked earlier in the viewing or saved on the device for the series; Emby's own default audio stream isn't used for streaming.
Progress reports (`/Sessions/Playing`, `/Sessions/Playing/Progress` and the stop) send the stream indexes of the playing audio and of the viewer's subtitle selection: the audio track switched to, a server subtitle file's stream index, an embedded subtitle's index when the file plays directly, or -1 for none or an OpenSubtitles file.
A skip-back replay's track isn't reported: while one is showing, the report is what it would be for the selection the replay goes back to (-1 for Off).
On a transcode, the audio is the one track the session asked for, and an embedded subtitle keeps the index the session started with; a server subtitle file, Off and an OpenSubtitles file are still reported as they are.
Whether Emby keeps these for its other clients hasn't been checked against a live server.

Compatible AC-3 selection and TrueHD 7.1 source playback have been verified with Emby in development builds.
See the [player engine core](player-engine.md#audio-support) for supported formats and output limits.
This does not guarantee every channel layout or packaged audio-switching route.
Emby Direct Play describes server delivery; local FFmpeg decoding to PCM can still be used.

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
The only live read-only check was against Jellyfin, not Emby: it returned both rows and a credential-free series poster URL returned HTTP 200.
Live Emby Top Shelf responses and presentation on the Apple TV Home Screen still need device verification.
This implementation is included in the published source; TestFlight availability is tracked in App Store Connect and its beta source mappings.

## Validation

The app changes published through `v0.13.0` (`2ee9005c`) include the device-tested Emby setup and account selection, episode labels, resume bars, compatible-audio selection and serialised manual audio changes.
Device checks covered the iPhone compatible-audio path, Next Up labels and shared episode-card changes.
Apple TV checks confirmed account switching after the initial add-account crash was addressed.
That confirmation does not prove the cause of the original crash or cover every account-transition failure.

Earlier automated checks covered Emby mapping, identity boundaries, local preferences, quality limits, Home-row filtering, collections, seasons and resolution labels.
Separate TMDb and IntroDB checks covered request isolation and metadata mapping.
Those checks passed on their recorded development revisions; they are not a new full-suite run against `v0.13.0`.

On 8 September 2026, read-only inspection confirmed that an Emby season had a custom title and season number 4. The adapter now labels it Season 4 on both platforms without altering the server.
Four source-derived mapping checks passed for numbered seasons, Specials, missing numbers and unchanged episode titles.
The existing season regression test includes this custom-title case.
Both device builds passed, were installed, and device checks confirmed the completed update on iPhone and Apple TV.
This does not expand the untested integration and format coverage below.

On 13 September 2026, intermittent missing artwork was reproduced on Apple TV and reported in other Emby clients.
Read-only server checks confirmed that three affected cached item references matched the Emby database, while their local image endpoints timed out both with and without cache tags.
Sampled source image files remained readable.
The internal server cause is unconfirmed; the tvOS request coalescing and bounded retry changes do not establish that this server issue is fixed.
No server configuration was changed.

Automated tests pin the deterministic parts of the live-check backlog, on the iOS simulator:
`ServerSkipMarkerEdgeCaseTests` covers chapter-marker case, ordering, unended intros, credits and same-cut versions; `ServerScrubPreviewEdgeCaseTests` covers reading BIF indexes and the BIF address; `ServerThemeSongFormatTests` covers theme song containers, routes and replies; `OfflineStopReportSyncTests` covers the offline stop reports and how refusals leave the queue; and `JellyfinAirPlayQueryTests` covers the AirPlay receiver URL keeping exactly one credential (`api_key` for Emby).
They don't show that a live Emby server sends these values or accepts these requests.
Physical iPad testing, all audio layouts, transcoding routes and live Emby IntroDB, chapter skip marker, scrub preview, trailer, local trailer and extras, theme music and offline stop report coverage remain outstanding.
Historical full-suite CI results and optional live-fixture skips are recorded in [App Design](../app-design.md#responsive-layout-validation); automated mapping tests do not replace those live checks.
Use these limits when planning further TestFlight checks.

## Cinema intros

With Settings > Playback > Cinema Intros on, opening the player on a streamed title asks for `GET /Users/{userId}/Items/{id}` and `GET /Users/{userId}/Items/{id}/Intros` together, through the connection's optional GET, so a refusal or an account switch leaves the title to play straight away.
The list request is dropped as soon as the item turns out not to be a movie about to start from its beginning.
The first answer says whether the item is a movie and whether it has a resume point (`UserData.PlaybackPositionTicks`); the second lists the intros Emby's Cinema Intros feature chose.
Each intro is an item with its own ID and plays through the normal watch route, as local trailers do, but with no `/Sessions/Playing` report: only the ping, and the active-encoding cleanup when it was transcoded.
An item whose `Type` or `ExtraType` is `Trailer` is labelled a trailer and anything else a pre-roll.
A start cancelled while `EmbyPlayback` negotiates it, such as an intro skipped while it loads, retires its own session instead of handing it to the bridge, so it can't replace the movie's session.
The behaviour in the player is described in [Cinema intros](../playback/README.md#cinema-intros).
The requests are covered by tests on stubbed replies only; they haven't been checked against a live Emby server with Cinema Intros configured.

## Prism

Prism, Vivid's SharePlay Watch Together, finds the group's title on an Emby server through the adapter's existing routes: the catalogue search (`SearchTerm` with `IncludeItemTypes`), item details with their `ProviderIds` and `MediaSources`, and a series' episodes from `/Shows/{id}/Episodes`.
It adds no Emby request of its own and doesn't use `AnyProviderIdEquals`; IDs are compared on the item details instead, and each of an item's media sources is a version Prism can pick by running time.
Emby's episode lists carry one source per episode, so the versions come from the episode's own details.
Nothing about the Emby server, account or items crosses SharePlay; see [Prism](../playback/README.md#prism) and [server connections](../server-connections.md#prism).

## Source ownership

- [EmbyProvider](../../iosApp/iosApp/Networking/EmbyProvider.swift): connection, sign-in, Emby Connect and the library directory.
  The API translation is in [EmbyProvider+Items](../../iosApp/iosApp/Networking/EmbyProvider+Items.swift) (items, versions and tracks), [EmbyProvider+Home](../../iosApp/iosApp/Networking/EmbyProvider+Home.swift) (Home) and [EmbyProvider+Routes](../../iosApp/iosApp/Networking/EmbyProvider+Routes.swift) (collections, seasons, metadata and the routes it answers).
- [EmbyDTO](../../iosApp/iosApp/Networking/EmbyDTO.swift) and [EmbyProvider+Typed](../../iosApp/iosApp/Networking/EmbyProvider+Typed.swift): Emby's item replies as typed values, and the typed answers for item detail, catalogue pages, seasons, episodes and episode files, which map them straight to Vivid's models without a JSON round trip (see [server connections](../server-connections.md#existing-connection-code)).
  They share the JSON route's query building and its marker, dynamic range and same-cut rules.
  A detail with trailers and extras (`extras=1`) and a collection's items stay on the JSON route.
- [EmbyProvider+ThemeSongs](../../iosApp/iosApp/Networking/EmbyProvider+ThemeSongs.swift): theme song lookup and download, and the reply and container rules Jellyfin shares; [ThemeSongFiles](../../iosApp/iosApp/Playback/ThemeMusic/ThemeSongFiles.swift) keeps the downloaded songs.
- [EmbyProvider+Extras](../../iosApp/iosApp/Networking/EmbyProvider+Extras.swift): a movie's or series' local trailers and special features.
- [EmbyProvider+Playlists](../../iosApp/iosApp/Networking/EmbyProvider+Playlists.swift): Library's Playlists and the playlist pages' series posters for episodes.
- [EmbyLocalPreferences](../../iosApp/iosApp/Networking/EmbyLocalPreferences.swift): account-scoped Vivid preferences.
- [EmbyPlayback](../../iosApp/iosApp/Screens/Player/EmbyPlayback.swift): source negotiation and session reporting.
- [EmbyDownloads](../../iosApp/iosApp/Downloads/EmbyDownloads.swift): original-file downloads, season and series batches, conversion jobs and offline manifests.
- [EmbyDownloadConversion](../../iosApp/iosApp/Downloads/EmbyDownloadConversion.swift): the conversion-job fallback's `/Sync/Options` check and job requests.
- [StreamedTranscodeDownload](../../iosApp/iosApp/Downloads/StreamedTranscodeDownload.swift): smaller downloads saved from the playback transcode, shared with Jellyfin.
- [EmbyAdapterTests](../../iosApp/Tests/EmbyAdapterTests.swift): focused regression cases.
- [EmbyTypedAdapterTests](../../iosApp/Tests/EmbyTypedAdapterTests.swift): checks that the typed answers give the same models, and send the same requests, as the JSON routes.
