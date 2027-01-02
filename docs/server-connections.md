<p align="center">
  <img src="branding/vivid-mark-silver.png" width="96" height="96" alt="Vivid silver logo">
</p>
<p align="center"><strong>Vivid</strong></p>
<h1 align="center">Server Connections</h1>
<p align="center">How Vivid connects to your media.</p>
<p align="center"><a href="../README.md">Home</a> · <a href="README.md">Documentation</a> · <a href="../CONTRIBUTING.md">Contributing</a> · <a href="https://github.com/blurbery/vivid/releases">Releases</a></p>

---

Vivid owns its interface, browsing behaviour and playback experience.
Each media server supplies authentication, library data, playback sources and user state through its own API.

## Current support

<table width="100%">
  <thead>
    <tr><th align="left">Provider</th><th align="left" width="10000">Status</th></tr>
  </thead>
  <tbody>
    <tr><td>Silo</td><td>Available on iPhone, iPad and Apple TV; see the <a href="cores/silo.md">Silo core</a></td></tr>
    <tr><td>Emby</td><td>Available on iPhone, iPad and Apple TV; see the <a href="cores/emby.md">Emby core</a> for its limits</td></tr>
    <tr><td>Jellyfin</td><td>Available on iPhone, iPad and Apple TV; see the <a href="cores/jellyfin.md#verification">Jellyfin core</a> for its limits</td></tr>
  </tbody>
</table>

Browsing, search, favourites, collections, playback, Live, Prism and plugins work with all three.
These are the main differences:

<table width="100%">
  <thead>
    <tr><th align="left">Feature</th><th align="left">Silo</th><th align="left">Emby</th><th align="left">Jellyfin</th></tr>
  </thead>
  <tbody>
    <tr><td>Signing in</td><td>Password, <a href="cores/silo.md#device-sign-in">Device Sign-In</a>, or <a href="cores/silo.md#network-sign-in">one tap over Tailscale</a> when the server offers it</td><td>Password or <a href="cores/emby.md#emby-connect">Emby Connect</a></td><td>Password or <a href="cores/jellyfin.md#quick-connect">Quick Connect</a></td></tr>
    <tr><td>Household profiles</td><td><a href="#silo-household-profiles">A card for each profile</a> on one account</td><td>A separate account for each person</td><td>A separate account for each person</td></tr>
    <tr><td>Watchlist</td><td>Kept on the server</td><td><a href="#emby-and-jellyfin-watchlists">Kept by Vivid</a> and synced through iCloud</td><td><a href="#emby-and-jellyfin-watchlists">Kept by Vivid</a> and synced through iCloud</td></tr>
    <tr><td><a href="#playlists">Video playlists</a></td><td>No</td><td>Yes</td><td>Yes</td></tr>
    <tr><td>Downloads on iPhone and iPad</td><td>Original or smaller, as the server and account allow</td><td>Original or smaller, as the account allows</td><td>Original or smaller, as the account allows</td></tr>
    <tr><td>Requests</td><td><a href="#silos-own-requests-on-apple-tv-iphone-and-ipad">Silo's own</a>, or <a href="#optional-seerr-requests-on-apple-tv-iphone-and-ipad">Seerr</a> when they're off</td><td><a href="#optional-seerr-requests-on-apple-tv-iphone-and-ipad">Seerr</a></td><td><a href="#optional-seerr-requests-on-apple-tv-iphone-and-ipad">Seerr</a></td></tr>
    <tr><td>MDBList, Simkl and Trakt</td><td>Synced by <a href="#trackers-a-silo-server-syncs-itself">the server</a> or <a href="#trackers-vivid-syncs-itself">Vivid</a></td><td>Synced by <a href="#trackers-vivid-syncs-itself">Vivid</a></td><td>Synced by <a href="#trackers-vivid-syncs-itself">Vivid</a></td></tr>
    <tr><td>Skip markers from the server</td><td>Intro, credits and recap</td><td>Intro and credits</td><td>Intro, credits and recap</td></tr>
    <tr><td>Remove from Continue Watching</td><td>Yes</td><td>Titles you've started</td><td>No</td></tr>
    <tr><td><a href="playback/README.md#cinema-intros">Cinema intros</a></td><td>No</td><td>Yes</td><td>Yes</td></tr>
    <tr><td>Starting a title on Apple TV from an iPhone or iPad (<a href="#widgets-siri-and-spotlight-on-iphone-and-ipad">Where to Watch</a>)</td><td>When the server supports it</td><td>No</td><td>No</td></tr>
    <tr><td><a href="cores/silo.md#direct-connections">Direct connections</a></td><td>When the server offers them</td><td>No</td><td>No</td></tr>
    <tr><td><a href="cores/silo.md#shared-player-boundary">Subtitle translation</a> in the player</td><td>When it's turned on for the server</td><td>No</td><td>No</td></tr>
  </tbody>
</table>

> [!NOTE]
> The core guides also list what hasn't been checked against a live server yet.
> Keep each provider’s requests and credentials separate.

Library pages offer Release Date in the Sort menu on iPhone, iPad and Apple TV.
It starts with Newest; selecting it again switches to Oldest.
Movies use their release date and series use their premiere date, rather than the date files were added.
Sorting happens on the server before pagination: Silo uses `release_date`, while Emby and Jellyfin use `PremiereDate`.
The existing Preserve sort & filters preference also retains this selection.
Genre is single-select on every provider: choosing another genre replaces the previous one, and choosing the only ticked genre clears it.
A filter saved earlier with several genres still loads, and collapses to the next genre chosen.
A filter saved with the removed Rating sort (or any sort Vivid no longer offers) loads sorted by Title A-Z.
On Silo, the Filter menu also offers Resolution, Audio Language and Subtitle Language when the library has values for them.
Those two and Original Language list languages by name in the app's language, sorted by that name, and chosen filters and saved Home rows show the same name.
Vivid still sends Silo the original code, because Silo matches it exactly.
When a library has two codes for one language, such as `en` and `eng`, both stay in the menu and the less usual one keeps its code after the name.
A value that isn't a known language code shows as it is.

TV Shows libraries also offer Date Last Episode Released and Date Last Episode Added, both starting with Newest.
They reorder the shows themselves, still as show posters, rather than listing episodes.
Date Last Episode Released sorts by the air date of each show's newest aired episode: Silo uses `last_air_date` (the newest aired episode with a file in a library) and Emby uses `LastContentPremiereDate,SortName`.
Jellyfin's API has no equivalent, so Jellyfin doesn't offer it, and a sort saved on another server falls back to Title there.
Date Last Episode Added sorts by when each show last gained an episode: Silo uses `latest_episode_added`, and Emby and Jellyfin use `DateLastContentAdded,SortName`, the same as their own web apps.
Neither option appears in movie or mixed libraries, or on studio and network pages.
On Silo, shows without a value go last in either order; on Emby and Jellyfin, where they land is up to the server.
In poster grids (libraries, Search, Watchlist, Favourites, collections and person, studio and network pages), a series poster shows its year span like Emby's own apps: "2021 - Present" while it's still airing (Silo `show_status` returning, Emby and Jellyfin `Status` Continuing), "2005 - 2017" once it ended in a later year (from Silo's last air date, or Emby and Jellyfin's `EndDate`), and the year alone otherwise.
A Silo series that is `in_production` or `upcoming` hasn't ended, so it reads "2019 - Present" once it has aired past its first year, and its year alone before then.
Emby is asked for `Status` and `EndDate` with the other browse fields; Jellyfin sends them anyway.

## Saved accounts on Apple TV, iPhone and iPad

A fresh iPhone/iPad installation attempts a private iCloud vault restore, falling through to local setup when no usable session is restored.
The startup splash stops waiting for it after about five seconds, so a slow or blocked iCloud doesn't hold the first screen.
A session restore that has already started by then is allowed to finish first, so launch can route with it.
A restore that finishes after setup has appeared keeps going in the background: it saves the restored profiles, but doesn't sign one in or leave the setup screen, so nothing typed there is lost.
Restore from iCloud then shows them in the saved-profile selector, signing in lets sync restore profiles again, and the next launch restores one before routing, as an on-time restore would.
An Apple TV that has never been set up makes the same check during its start-up screen, for up to five seconds.
When it finds saved profiles, Who's watching opens, even with only one, since nobody on this Apple TV has chosen it yet, and a Vivid PIN is asked for as usual.
It opens at each launch after that too, until someone has chosen a profile, and so it does after Restore from iCloud on an Apple TV that hasn't been set up.
Until then Top Shelf shows no rows for a profile.
When it finds none, there's no iCloud account or the check is too slow, the provider selector opens as before, and a late restore leaves it and its focus alone.
The next launch checks again if profiles arrived late and nobody has used one or set up a server since.
An Apple TV that has been set up, or where someone has removed a profile or server, never does this, so removing every profile stays that way.
The profiles come from the iCloud account of the current Apple TV user.
On iPhone, iPad and Apple TV, Restore from iCloud below the provider cards lets you check for saved accounts manually, retry or go back to server setup.
Its sheet uses the first-run design: on Apple TV a glass card with Try Again and Back, with focus starting on Back; on iPhone and iPad the mark, title and message on the sheet's glass, with Try Again and Back in a glass card.
The selector sits on the black backdrop under a soft glow at the top: "Connect to your server" over "Choose where your library lives.", then the provider cards with each server's own logo.
On iPhone and iPad the silver mark stands above the title, the three cards are full-width glass, and Restore from iCloud is a glass pill under them; on Apple TV the 96-point logo is at the top left, as on the pages after it, the cards are 16:9, and Restore from iCloud sits in the layout under them, which Down reaches from any card.
Setup and sign-in wear the look of the rest of Vivid, not a style of their own: the server's own logo heads the address and sign-in pages where a title's logo sits on a detail page, fields and the main button are glass (the main button is the glass of Play on a detail page), and small labels are chips like the genre chips.
On iPhone and iPad the address page shows Protocol as a row of chips with a small Port field beside them, or under them when larger text leaves no room, with no card around the form; the sign-in page shows the server's address as a chip, and its other actions are round glass buttons under Sign in, like Favourite and Watchlist: the server's code sign-in (Quick Connect, Emby Connect or Device Sign-In) and, on first-run sign-in, Other server, which goes back to choose a different server.
On iPhone and iPad this text follows Dynamic Type like the rest of the app, including the Port field, whose box grows with its text, and the server-type notice; the device code keeps its fixed size.
On Apple TV the same pieces sit in the existing cards: fields and buttons are glass until they have focus, when they fill with the bright focus colour as before; Protocol and port stays behind its expander, with the protocol choices as chips; and the sign-in page's actions keep their rows (Use Quick Connect, Use another server).
Silo opens native server/account setup.
Emby opens the same form with native Emby authentication on mobile and Apple TV.
Jellyfin opens the same form with its own native authentication.

Vivid connects to a server at an HTTPS or a plain HTTP address, whether it's a local address (an IP address, a `.local` name or a single-label host name) or a public hostname reached over the internet.
App Transport Security allows plain HTTP to any host (`NSAllowsArbitraryLoads` in the app's and the Top Shelf extension's Info.plists), so a plain-HTTP public server is treated the same way as a plain-HTTP local one once it's added.
To add one, choose HTTP or type the address with `http://`.
HTTPS is still the better choice for a server reached over the internet, because plain HTTP sends the password, the login token and everything else unencrypted.
Silo's API requests (including requests made through Silo's own request API), Silo's playback WebSocket, artwork and Silo's signed storage artwork stop at a redirect from HTTPS down to plain HTTP on a public hostname instead of following it, as App Transport Security did before.
Emby's and Jellyfin's API requests don't follow redirects at all, and nor does a Seerr connection set up in Vivid's settings, on iPhone, iPad or Apple TV.
A download from a plain-HTTP Silo server also saves artwork that Silo signed onto plain-HTTP storage; with an HTTPS server, those storage links still have to be HTTPS.
A download's media file transfers run in a background session, which follows redirects without asking Vivid (see [Playback architecture](playback/architecture.md)), so they have no such check; its artwork and subtitle files are fetched separately and do.

The address form tries up to three addresses, in order of preference, and up to three more for an address copied from the server's web app.
It asks the next one as soon as the latest one asked fails, or after two seconds without an answer from it.
The earliest address in the order that answers is used, however late it is: a later one that has already answered waits until every address before it has failed, so plain HTTP is used only when HTTPS doesn't work.
A port that silently drops the connection is still waited for until its own time limit, but the waits for several of them overlap instead of adding up.
When any of the addresses belongs to a saved server they're asked one at a time instead, each once the one before has failed, because checking a saved server's address can save the identity its main address reports.
Once an address has answered, no later one is asked.
Only the address chosen is saved as a server, and requests still running to the others are cancelled first.
In Auto with no scheme or port typed, that's HTTPS, plain HTTP, then plain HTTP on the provider's usual port (8090 for Silo, 8096 for Emby and Jellyfin), but the two plain HTTP addresses are only tried for a local address.
A public hostname in Auto gets HTTPS only, unless it was typed with `http://`.
A host that doesn't answer can keep it busy for about half a minute, or longer when the addresses are asked one at a time, so Cancel appears while it connects: under Connect on iPhone and iPad, and beside it on Apple TV, where focus returns to Connect once Cancel goes (or moves to Continue when the search ends with an offer to carry on as another server type; see [Server type detection](#server-type-detection)).
Cancel, Back and leaving the page all stop the search: the form is free again straight away, no further address is tried, and a stopped search shows no error afterwards, and only moves on to sign-in when the server had already answered (see below).
A request already on its way is cancelled where it can be; one that can't be, such as Silo's shared API version check, is left to finish and its answer is ignored.
The address and settings stay as typed.
An address copied from a browser, such as `http://192.168.1.10:8096/web/index.html#!/home`, is tried as it is and then without `/web` or `/web/index.html`, keeping a reverse proxy's path before that.
An address with any other path after `/web` is only tried as it is.
The address that answers is the one saved.
An address copied with `https://` is never shortened onto plain HTTP, unless HTTP is picked under Protocol.
Extra server addresses, and the Add Profile form in Settings (with Add Server on Apple TV), do the same.
In first-run setup, Connect saves the server that answers and makes it the one Vivid uses, which rebuilds the screens and closes the address page; sign-in follows anyway (or, for a Silo server that still needs administrator setup, that setup page), on every server type, iPhone, iPad and Apple TV.
A server that had already answered when Cancel was pressed may still be saved, and sign-in or Silo's setup page then follows as Connect would have.
When no address answers, the error shows the general "Could not reach" message.
When Auto only tried HTTPS because a public hostname was typed without a scheme, the message also says to choose HTTP or type the address with `http://` if the server uses plain HTTP.
In Auto, a local address typed without a scheme that doesn't answer over HTTPS, for any reason including a certificate Vivid doesn't trust, goes on to the plain HTTP addresses above (only plain HTTP on the typed port when a port was typed).
A local Silo address typed with `https://` and no port also goes on to plain HTTP on port 8090, while Emby and Jellyfin addresses typed with `https://` get no plain HTTP fallback.
A public hostname never falls back to plain HTTP on its own, so a failed HTTPS connection doesn't quietly send the password unencrypted over the internet.
A denied Local Network permission also gets the general message: Vivid only uses documented APIs here, and none of them reports that refusal for a particular server.

### Server type detection

When the address answers as a different type of server than the one picked, the form says so ("This is an Emby server.") and offers Continue with Emby, with Cancel beside it, instead of failing.
Continue carries on as that type at the address that answered: Connect in first-run setup, or opening the sign-in page in Add Server, exactly as if that type had been picked.
The form keeps the type that was picked, so a later Connect checks that type again.
Editing the address, port or protocol, or Cancel, drops the offer, and a search started before such an edit makes no offer.
VoiceOver reads the offer out when it appears.
On Apple TV, focus on Connect or the busy Cancel moves to Continue when the offer appears, and back to Connect when it goes; focus anywhere else, such as the address field, stays put.
Emby and Jellyfin both answer `/System/Info/Public` without credentials, and Emby answers it without its `/emby` prefix too, so before this an Emby server picked as Jellyfin, or a Jellyfin server picked as Emby, could be saved as the wrong type.
Jellyfin names itself in that reply's `ProductName`; Emby sends none, and its versions are below 10 (3.x and 4.x so far) where Jellyfin's started at 10.
Each provider's check now turns down a reply that clearly comes from the other one, and a reply that could be either (version 10 or later with no product name) is still accepted as before.
An address that answers as the other type doesn't stop the search: the remaining addresses are still tried as the type picked, and the offer is made only when none of them answers as it.
When no address answers as the type picked, each address whose host did reply (an HTTP error or an unusable reply, rather than no connection; a proxy's gateway error such as 502, 503 or 504 counts as no connection, since the server behind it is down) is asked what it is: Jellyfin's `/System/Info/Public` at the address as typed, the same under Emby's `/emby` prefix, and Silo's `/api/v2/system/identity` then `/api/v1/health`, Emby and Jellyfin first.
Only the typed address is asked: no redirect is followed, no credentials are sent and nothing is saved.
Each address's check stops at the first request that gets no connection, and ends after 10 seconds at most; an address with nothing behind it is never asked, so it fails as quickly as before.
Apple TV's Add Server and Add Profile form in Settings asks a new server's address the same questions, the picked type first, when the username and password are submitted, and before the password goes anywhere; a saved server's address isn't asked.
There, a reply at the picked type's own path that could be Emby or Jellyfin counts as the picked type.
The submit row keeps focus while it checks, and pressing it again meanwhile does nothing; Menu leaves the page and cancels the check, and nothing is sent afterwards.
The form stays up while the server is asked about the password, on iPhone and iPad too, so a refused sign-in keeps the address and username and says why beside them.
Leaving the page before the server answers drops the sign-in; one the server has accepted finishes even though its page goes.
Submitting again replaces an earlier offer, so it never stays beside a sign-in that went ahead as the picked type.
A type accepted from the offer holds only for that address: editing the address checks it again.
Continue as Emby or Jellyfin first confirms the address answers as that type at that type's own path, where its sign-in goes, and only then sends the password; if it doesn't, the form says it couldn't sign in and forgets the accepted type, so the next submit checks the address afresh.
Continue as Silo switches the form to Silo and waits, so Silo's own sign-in rules (Device Sign-In only, for one) apply before the password is sent.
Starting a code sign-in (Quick Connect, Emby Connect or Device Sign-In) stops a password sign-in that is still checking the type.
The sign-in uses the address and type the check allowed, and doesn't start if either changed meanwhile.
For the type that was picked (not one accepted from the offer), when nothing answers there, or no type claims the address, sign-in goes ahead as before, after up to 5 seconds more when the address doesn't answer at all (the first request's timeout).
A server saved as the wrong type before this keeps its saved entry; setting it up again offers the right type and saves it as a new server.
Emby and Jellyfin servers on the local network aren't found by themselves: their UDP discovery on port 7359 needs Apple's multicast networking entitlement.
Silo servers are, as Silo announces `_silo._tcp` over Bonjour, which needs no entitlement.
While the Silo address page is open, in setup and Add Server, the servers found show in place of the line under the title, or beside the title in Apple TV's Settings, so nothing else moves and focus stays put.
A server is listed only when it's at a private IPv4 address and answers Silo's identity check with the ID it announced, and choosing one is the same as typing its address.
Up to eight are listed, each stays until the page closes or Vivid goes to the background, and looking stops when either happens.
On iPhone and iPad opening that page can bring up the Local Network question.
Refusing it leaves the list out, and as for any app also stops Vivid reaching a server by its home network address until it's allowed in Settings > Privacy & Security > Local Network.

The first-run marker belongs to the installation.
Removing the app removes its sandbox, preferences, caches and downloads.
Keychain can outlive an uninstall, so the next clean Vivid installation clears Vivid’s local Keychain audience before it restores anything from iCloud.
It clears them only when it is sure the installation is new: the app's settings hold nothing of Vivid's, its settings file is missing or holds only the system's own entries, the App Group has no saved profiles or server, and a new marker reads back in the same launch.
The marker says the clean-up is pending until it succeeds.
If the Keychain refuses, launch stops with "Saved login unavailable" and asks the person to close Vivid and open it again.
The next launch after a refused or interrupted clean-up tries once more, unless a profile or server has been saved since, and then Vivid opens whatever the result and never tries again.
An old login can then stay, but a new one is never cleared.
On Apple TV this covers only the current user's Keychain: the device-wide Keychain, which other users share, is never cleared.
A reinstall there keeps the device's random identifier and any server list an older version shared, which isn't shown without a saved profile that uses it.
If the settings file holds Vivid's settings but they don't load, or the file can't be read, Vivid deletes nothing and writes no marker.
Launch then stops with "Couldn’t load your settings" and iCloud sync waits, so an empty list isn't saved over the real one.
Only a new launch can load those settings, so neither alert offers Retry: each asks the person to close Vivid and open it again, and OK shows it again.
An ordinary app update keeps the existing Keychain data.
This cleanup is limited to Vivid’s storage identity.

When Vivid finds a sign-in or PIN that an older version saved in another of its Keychain access groups, it moves the item to the shared group in one step.
A newer item already there is never replaced, one deleted meanwhile isn’t brought back, and an item whose access group the Keychain doesn’t report is used where it is.
Signing out or removing a PIN deletes the item from every Keychain access group Vivid can use, so an old copy can’t come back.

Account updates during launch keep the current login-restoration attempt running.
If active startup loading lasts more than two seconds, the logo shows Vivid’s loading dots underneath.
Temporary Keychain failures use bounded retries; if the saved login still cannot be read, the existing Retry alert remains available and the dots stop while waiting for input.

On iPhone, iPad and Apple TV, Settings → Servers → Manage Servers → Add Server opens a separate Add Server page within Settings, with Silo, Emby and Jellyfin choices.
Back returns to Manage Servers without resetting the current session.
Each provider’s connection form also returns to those choices with Back.
On iPhone and iPad, Connect only checks that the server answers, then opens its sign-in as the next page, and Back returns to the address.
A Silo server that still needs administrator setup shows that on the address page instead.
Vivid doesn't save the server or switch to it until that sign-in works: a wrong password shows on the sign-in page and the current profile stays in use, so leaving Vivid in the middle (for example to copy a password from another app) keeps the page and what was typed.
Once the server accepts the sign-in, it's saved as a new profile, as Add Profile does.
Apple TV retains its saved-account authentication form and uses the Siri Remote Back button for both steps, without additional on-screen Back buttons.
Restore from iCloud remains on first-run setup and is not shown in this Add Server flow.

Settings starts with the signed-in profile, then Profiles (the other saved accounts) and Add Profile, as described in [App Design](app-design.md#settings-and-startup).
Beside the iPhone Duo's side strip, which keeps the signed-in profile and Add Profile, Settings shows only the Profiles row, and only when more than one profile is saved.
iPhone, iPad and Apple TV support up to eight saved accounts.
Add Profile is hidden at the limit.
Here, a **profile card is a saved server account**, identified by server and user (and, for a Silo household member's card, by that viewing profile too).
Add Profile signs in another Silo, Emby or Jellyfin account.
A Silo household can also give each family member their own card: see [Silo household profiles](#silo-household-profiles).
Every card in Settings shows its name with the server underneath (the Silo server's name, or Emby or Jellyfin, unless that profile has been given its own server name with Rename Server).
On Who’s watching the server is in the caption under the centre profile, and the profiles to either side show their names alone.
In Settings the server follows the profile's role, Admin or User, for example “Admin · Emby”; a signed-out profile shows “Signed out” with its server instead.
Silo reports the account's role, and Emby and Jellyfin report whether the user is a server administrator.
A profile saves its role whenever its session is saved, so one Vivid hasn't signed in to since shows only its server until then.
Who’s watching puts the profiles on an arc on iPhone, iPad and Apple TV, with the chosen one in the centre inside a white ring and Add Profile as the last place (see [App Design](app-design.md)).
The ring marks the centre profile, not the signed-in account; on iPhone and iPad the Settings overview shows the signed-in profile as its own row, and Settings > Profiles ticks it.
Selecting an inactive saved account switches sessions, while selecting the active one opens its account settings.

On Apple TV, native tvOS users retain separate server lists, login credentials and saved-account selections.
Returning to a configured native user restores their selected local saved session before startup routing, without requiring iCloud.
A new native user gets the same [check of their own iCloud](#saved-accounts-on-apple-tv-iphone-and-ipad), and starts setup when it finds no saved profile.
Migration only adopts legacy shared server entries referenced by that user's saved accounts or active server; it does not import another native user's credentials.
Top Shelf reads the current native user's credentials too.
It shows Continue Watching and Next Up for the last active viewer: the active saved profile and, on Silo, its active viewing profile.
How many saved profiles or viewing profiles exist doesn't matter.
With several saved profiles, Vivid still asks who's watching when it opens, so the shelf can show the last viewer's rows to whoever is next; a PIN keeps a profile off it.
The rows appear only when all of these hold; otherwise Top Shelf shows static Vivid artwork:

- The active saved profile is signed in and has no PIN.
- Vivid remembers the viewing profile for this server and account, the profile launch behaviour doesn't ask on every launch, its time-away lock hasn't expired, and no profile choice is pending.
  Settings no longer offers that launch behaviour, and every cold launch that reaches startup routing sets it back to automatic.
  Always Ask Who's Watching is a separate switch and has no part in these checks, so Top Shelf, the widgets and Spotlight go on showing the last viewer's titles while it's on.
  The two launch checks only matter for a choice saved by an earlier version, which Top Shelf, the widgets and Spotlight still honour until Vivid is next opened.
- On Silo, the viewing profile has no PIN.
  Vivid saves the account's profile list, and which profiles have a PIN, each time it reads it (on launch, sign-in, profile selection, server switches and Settings alike), and Top Shelf stays static until it has.
  A profile that was chosen with a PIN never appears, even though Vivid itself can reopen it.

Top Shelf is a carousel, one title at a time across the whole screen: Continue Watching first and then Next Up, up to 10 titles, each of them once.
Each shows its background, the row it came from, its title, the server's summary when it has one and its length, with Play and More Info buttons that play the title or open its details in Vivid.
A Continue Watching title that has started and has a known length adds the time left to the row name ("Continue Watching · 23 min left"), because tvOS draws no progress bar on a carousel.
A film uses its own background.
An episode uses its series' background, or its own still when the series has none; on Emby and Jellyfin a background of the episode's own comes before both.
On Silo the series background comes from the series' own details, in the same lookup as its poster, and when that lookup fails the episode keeps the background its row sent.
On Emby and Jellyfin a film never takes a collection's or folder's background, and a background is only used when the server names one.
A title with no background is left out of the carousel, and when no title has one Top Shelf shows two rows of posters with progress bars instead, Continue Watching and Next Up.
Each list keeps the order the server sent: Continue Watching mixes started titles with the next episode of shows in progress, and those episodes have no watch time of their own to sort by.
In the poster rows episodes show their series' main poster, because an episode's image is a 16:9 still.
On Silo it comes from the series' own details, and when that lookup fails, the series has no poster or the episode names no series, the episode keeps its own image.
Emby and Jellyfin use the series image whenever the episode names a series, and the episode's own image otherwise.
Emby and Jellyfin are asked for each picture at two sizes, one for an Apple TV HD and one twice as large for an Apple TV 4K: 404 and 808 pixels wide for a poster, and 1920 and 3840 for a background.
Silo builds the size into the addresses it sends, so Top Shelf uses its one large picture at both.
Top Shelf checks the same rules again before it returns its rows, so a change made while it was loading shows the artwork instead.
When Silo answers 401, the extension asks the server for a fresh access token once, shares it with every request in that run and keeps it in memory only; it never writes credentials, so the app's stored session is untouched.
Account, viewing-profile and profile launch setting changes request a Top Shelf refresh, as does Vivid leaving the screen, so the rows include what was just watched; tvOS controls when the cached shelf is refreshed.

For diagnostics, each run saves its time and one status line in the App Group defaults.
The status never holds an address, a token or a server message:

| Status | Meaning |
| --- | --- |
| `ok: resume=<n> upnext=<n>` | The rows loaded, with this many entries in each (a tile is left out only if its Vivid link can't be made). |
| `blocked: <reason>` | A rule above refused the viewer: `no-server`, `saved-profile-missing`, `saved-profile-signed-out`, `saved-profile-locked`, `launch-asks`, `away-lock`, `choice-pending`, `profile-not-remembered`, `profile-changed`, `account-changed`, `viewing-profile-locked` or `viewing-profiles-unknown`. |
| `blocked: native-identity` | The stored Emby or Jellyfin user ID isn't the active profile, or there's no stored access token or server address. The extension doesn't ask the server who the token belongs to. |
| `blocked: changed-during-load` | The viewer changed, or stopped passing the rules, while the rows were loading. |
| `failed: <reason>` | The request failed: `signed-out`, `refresh-refused`, `http-<code>`, `timeout`, `offline` (the Apple TV has no connection), `unreachable` (the server can't be found or reached), `network`, `bad-address`, `bad-response` or `cancelled`. |

Vivid uses server-provided account pictures with initials as a fallback.
Silo's DiceBear preset pictures are linked as SVG; Vivid can't decode SVG, so `DiceBearAvatar` asks DiceBear for the same picture as a 256-pixel PNG.
Silo's older bundled presets (`avatar-1` to `avatar-8`) are SVG files on the server with no PNG, so they show initials.
The legacy DiceBear avatar picker and household-profile creation screen have been removed.
Vivid doesn't create Silo profiles; Add Profile adds a saved server account, or a card for an existing Silo household member.

<table width="100%">
  <thead><tr><th align="left">Action</th><th align="left" width="10000">Behaviour</th></tr></thead>
  <tbody>
    <tr><td>Cold launch with one account</td><td>Resume Home after startup unless the account is signed out, protected by an optional Vivid PIN, or came from iCloud to a new Apple TV and hasn't been chosen yet.</td></tr>
    <tr><td>Cold launch with multiple accounts</td><td>Show the saved-account selector. Selecting a signed-in card reuses its stored session.</td></tr>
    <tr><td>Return after fifteen minutes in the background</td><td>Show the selector through the Vivid animation when multiple accounts exist, or require entry for a PIN-protected account. Shorter returns keep the current account. On iPhone and iPad an open video can <a href="#returning-to-an-open-video">carry on first</a>.</td></tr>
    <tr><td>Any return with Always Ask Who's Watching on</td><td>The same selector, however short the time away, when multiple accounts exist. A single account goes by the row above. The switch is in Settings > Profiles on iPhone, iPad and Apple TV, shown once more than one profile is saved. It's off until turned on, stays on that device and covers every server's profiles. A short return to a page with a sign-in or an API key to fill in doesn't ask, whether for a server, a playlist, its recording, Seerr or a plugin, so a code can be approved or a password copied in another app. Leaving while a profile is still opening asks again once it has.</td></tr>
    <tr><td>Manual Sign Out</td><td>Keep the card, clear its saved session, and return through the animation to selection. That signed-out state syncs through iCloud, so the account requires credentials on its next sign-in on other devices too.</td></tr>
    <tr><td>Delete Profile</td><td>Open the card's account settings, choose Delete Profile, then confirm. Remove that Vivid account connection across iCloud devices, signing out locally if it is active. Vivid clears that profile's Studios &amp; Networks index, saved results and artwork links. Remove its saved server only when no other saved account uses it. The actual server, server user and media library are not deleted.</td></tr>
    <tr><td>Remove Server</td><td>Remove the saved server and every linked profile from Vivid across iCloud devices, including their saved Home metadata and associated artwork. Offline devices apply the deletion on their next successful sync. Accounts and media on the actual server are unchanged.</td></tr>
    <tr><td>Rename Server</td><td>In Settings > Servers, select the Server row to name the server for the profile you're using. The name shows under that profile's picture, instead of “Emby”, “Jellyfin” or the Silo server's name, and in the Server row while that profile is active. Other profiles on the same server keep their own label. Leaving the name blank or choosing Use Server Name goes back to the usual labels: “Emby”, “Jellyfin” or the Silo server's name under the profile, and the server's own name in the Server row. The name is part of the saved profile, so it syncs with it through iCloud and stays through sign-ins. An older Vivid build that changes the profile drops it. Nothing changes on the actual server.</td></tr>
    <tr><td>Addresses</td><td>In Settings > Servers, select Addresses to see every address of the server for the profile you're using, with the one in use ticked. Add Address adds another address the same server answers at; remove an extra address by swiping it on iPhone and iPad or selecting it on Apple TV. On Apple TV, Menu while an address is being checked stops the check and goes back. The main address can't be removed. The list is part of the saved server, so it syncs through iCloud to every device with a profile on that server. See <a href="#extra-server-addresses">Extra server addresses</a>.</td></tr>
    <tr><td>Update Login</td><td>Validate the current server username/password, a <a href="cores/jellyfin.md#quick-connect">Quick Connect</a> approval on Jellyfin, an <a href="cores/emby.md#emby-connect">Emby Connect</a> PIN on Emby, or a <a href="cores/silo.md#device-sign-in">Device Sign-In</a> approval on Silo (the only choice on a Silo server with password sign-in turned off), and update the saved session for the same server user identity. It does not change the username or password on the server.</td></tr>
    <tr><td>First sign-in</td><td>Enter the Silo account's only viewing profile directly. When the account has several, choose which one this card is for. An existing server PIN is still enforced.</td></tr>
  </tbody>
</table>

First sign-in uses the Vivid startup animation while Home is prepared, showing “Getting ready” (and “Loading your Home” after the first run).
Home then opens directly without a server-driven personalisation tour.
Studios & Networks loads at the same time, and Home waits for it, for up to two minutes, so its row is there when Home appears.
Saved results make it almost instant after the first time.
Adding or re-authenticating a saved account from the selector or Settings also keeps the startup presentation visible until the profile is entered and Home's saved snapshot is ready, with a recovery page if preparation fails.
That page names the server and the cause (offline, server unreachable, wrong PIN, too many attempts, expired sign-in, server error or unexpected response) and offers the matching action.
While the PIN pad is showing, a PIN the server refuses, or won't check after too many attempts, is answered on [the pad](#pin-entry) instead, which stays open for another try; the page covers those two causes only when no pad is up, such as a refusal after the profile was entered or a limit hit while reading the profile list.
Back to sign in on that page, or cancelling its PIN prompt, signs out of the account being prepared and marks it as needing sign-in (cancelling a Silo household member's PIN while choosing a profile returns to the list instead), so an unreachable server can't hold the app on it after a relaunch, reinstall or iCloud restore.
Normal cached startup does not repeat those setup messages.
When an account has no active viewing profile, Vivid enters the card's household member, or otherwise its primary profile (or its only profile), and asks for that profile's PIN when one is set.
Only a new sign-in to a Silo account with several viewing profiles asks which one to use.
The saved-account selector is the “Who’s watching?” title over an arc of profiles and a wall of library posters, without the silver V, on iPhone, iPad and Apple TV (see [App Design](app-design.md)).
The posters are small copies each device saves for itself when a profile's Home loads; they never go to iCloud.

Manage Servers and Add Profile share the registered server list.
Choosing another server in Manage Servers opens the profile last used there.
While that server is still signed in and exactly one saved profile matches the sign-in, that profile becomes the active one straight away, even while the server can't be reached, so searches, remembered tracks and a later removal of the server use the right profile.
When that saved profile has a Vivid PIN, Vivid asks for it on [the pad](#pin-entry) first and then switches to the profile; Cancel leaves the current server and profile as they were.
When Vivid can't tell which saved profile would open, for example because the Keychain can't be read, or that profile has to sign in again, and one on that server has a Vivid PIN, it shows Who's watching instead.
A server with no saved profile, no profile with a Vivid PIN or no saved session switches straight away and asks for whatever it still needs.
Add Profile starts on the type of the server its address is filled from, and its saved-server list shows only servers of the chosen type on mobile and Apple TV.
Switching type swaps a saved server of another type for the most recent saved server of the new type, or clears the address when there isn't one.
A typed address that matches a saved server is treated like a picked one; any other typed address is used as entered.
If that address isn't a Jellyfin server, Quick Connect says the server doesn't offer Quick Connect when the route is missing or its answer isn't `true` or `false`; other failures, such as a refused request, a server error or no connection, show their own message, and a password sign-in fails as before.
A saved profile's sign-in page always shows and signs in to that profile's own server.
On Apple TV, a profile whose server has dropped out of the list gets it back from the address in the profile's server ID when that profile is switched to or its sign-in page opens, and otherwise when Who’s watching appears or iCloud syncs while no sign-in or deletion is running.
Nothing is restored while the saved server list can't be read, and a server ID that doesn't hold an address can't be restored.
Selecting or adding a Silo connection through either flow keeps it available to the other.
Silo, Emby and Jellyfin can be added on mobile and Apple TV.
Jellyfin uses its own [native core](cores/jellyfin.md).
Setup and sign-in use the black canvas and the shared Vivid footer.
See [appearance and startup](app-design.md#settings-and-startup) for the shared presentation.
Apple TV opens the same username/password form for all three providers, except a Silo server with password sign-in turned off, which shows only Device Sign-In, and one that offers network sign-in (see below).
Phone-assisted setup stays removed, and the Bonjour list of Silo servers isn't part of it; a code approved somewhere else is a second way to sign in from that form.
A Jellyfin server with Quick Connect turned on also offers [Quick Connect](cores/jellyfin.md#quick-connect) there and in Add Profile, Sign In and Update Login, on mobile and Apple TV.
An Emby server offers [Emby Connect](cores/emby.md#emby-connect) in the same places.
A Silo server with device sign-in set up offers [Device Sign-In](cores/silo.md#device-sign-in) in the same places, for accounts that sign in with OIDC or a passkey and have no password: Apple TV shows a QR code and a code, and iPhone and iPad open the server's approval page in the system browser sheet.
When the server has turned password sign-in off, Vivid hides the password fields there and offers Device Sign-In, beside network sign-in when the server has it.
A Silo server reached through its Tailscale address, with Silo's Tailscale plugin set up for sign-in, leads with a one-tap [network sign-in](cores/silo.md#network-sign-in) on the first-run sign-in page, and on iPhone and iPad when adding a server; the password form and Device Sign-In stay one step away when the server offers them.

### Returning to an open video

On iPhone and iPad, including iPhone Duo, a return that would show Who's watching, after fifteen minutes or at once with Always Ask Who's Watching on, looks at the open video first:

| Open video | Active profile without a Vivid PIN | Active profile with a Vivid PIN |
| --- | --- | --- |
| Still playing (Background Playback, AirPlay or Picture in Picture) | Carries on | Carries on |
| Paused | Stays open | Who's watching shows straight away |
| Rebuffering, or a seek landing, in a video that was playing | Stays open | Carries on |
| Still opening, being replaced, ended, failed, or held for a call or lost headphones | Stays open | Who's watching shows straight away |

Who's watching is still due, and shows the moment the player closes, before any other page.
It also shows when that player is replaced by another one.
Without a PIN that is all it does: the player keeps its queue, Next Up and everything else until it closes.
With a PIN only the title that was playing carries on.
When it ends or fails, or a call, Siri, an alarm or lost headphones stop it, its progress is saved, the player closes and Who's watching shows.
Next Up doesn't open by itself before the end, so the episode isn't cut short, and a prompt that was already open closes with its countdown on the way back.
The same happens in place of anything else that would show or start another title: asking for Next Up, More > Queue, a queued title or a Prism group's next one.
Popovers and sheets left open over the player close on the way back.
A PIN that arrives from iCloud while Who's watching is due judges the open video again by the table above.
Pausing in the player isn't a reason to lock, because the person pausing is already watching.
While Who's watching is due, every return from the background checks again, however short, so a PIN profile whose video was left paused locks then.

A video playing only in the Picture in Picture window doesn't keep the rest of Vivid open: Who's watching shows at once and the window plays on.
Returning from the window to the full player opens it over Who's watching, and closing it shows Who's watching again.
With a PIN, the window's title plays to its end without Next Up, then the window closes and no other title starts.
A window left paused on a profile with a PIN closes when you come back, with its progress saved.
When a sync ends the session in use, because its profile was deleted or signed out on another device, the window closes too.

Opening another saved profile with its PIN also closes the window, and the switch waits up to two seconds for its last position to be sent.
A switch Vivid can already tell will fail, because the profile's session or server is missing, leaves the window playing.

A playlist's channel in Live doesn't count as an open video: it stops when Who's watching shows.

On Apple TV, Who's watching closes a video left open, with its progress saved, and it doesn't open again once a profile is chosen.

Vivid links, Siri, widgets, Spotlight and notifications opened meanwhile wait, and open only if the same profile is chosen.
A search asked for while a video is open waits for the player to close, and it too opens only for the profile that was watching.
A new Prism invitation waits too, and still waits after the player closes, until a profile is chosen.
With no video open nothing here applies, a relaunch always follows the cold launch rules, and Apple TV shows the selector whether or not a video is open.
An unreadable PIN counts as a PIN.

### Widgets, Siri and Spotlight on iPhone and iPad

The Continue Watching and Upcoming widgets, the Resume Watching and Play a Title App Shortcuts and Spotlight follow Top Shelf's rules above: they show the last active viewer's rows only when that viewer passes every rule Top Shelf checks.
So a profile with a PIN, a signed-out profile, an earlier version's choice to ask at every launch, an expired time-away lock or a pending profile choice keeps them on their placeholder.
Vivid saves each Silo account's viewing profiles, and which have a PIN, on iPhone and iPad too, so a Silo viewer appears only once that list is saved.

The widgets never contact the server and have no credentials.
Vivid saves what they show in the App Group container (`Library/Application Support/HomeWidgets`): the titles, episode numbers, progress and air dates of the first few Continue Watching, Next Up and Upcoming entries, their item IDs, and their artwork, fetched by Vivid and saved as small JPEGs with hashed file names.
The extension writes one file there itself, `selection.json`: for each Home Screen widget, the item ID of the card it was paged to and of the card that led its list at the time, saved only while a snapshot exists and deleted with it.
The snapshot names the server, saved profile, profile and sign-in it belongs to only as SHA-256 hashes, because an Emby or Jellyfin server ID carries the server's address, and holds no token, server address, image link or user name.
Vivid checks the rules in full, including the PINs kept in the Keychain, before it saves the snapshot.
It deletes the snapshot as soon as they stop holding or the viewer changes: on sign-out, a profile or server switch, a PIN, an earlier version's choice to ask at every launch, or a server's removal.
Rows Home fetched for one profile never reach the snapshot after a switch to another.
A Keychain that can't answer yet, as before the first unlock after a restart, leaves the snapshot as it is until it can.
The widget extension checks again everything the App Group defaults say each time WidgetKit asks it for a timeline.
With a time-away lock, the rows stay until the lock would ask who's watching, then the timeline switches to the placeholder; while Vivid is on screen, the timeline asks again within one lock period in case the reload Vivid requests as it leaves is refused.
Vivid asks WidgetKit to reload only when something the widgets read has changed, so the reload budget lasts.
While the device is locked, the cards' titles, details, progress, artwork and page dots (how many cards there are) are redacted, and they appear once it's unlocked.
Tapping the middle of a Home Screen widget's card, anywhere on a widget with one card, or a Lock Screen widget opens `vivid://play/<id>` for a movie or episode in Continue Watching and `vivid://item/<id>` for anything else, and the app queues the link behind the profile lock like any other.
While the server can't be reached, a Play link plays the downloaded copy, if the profile has one, once that lock allows it.
A link that arrives while the saved-profile picker is showing, or on a return that is about to show it, waits for the choice, and opens only if the same profile is chosen.
On iPhone and iPad a title opens in front of Search and any title already open there.
Links to a title's page, Downloads or a search never stop a video: they wait until it closes.
A Play link takes the place of the app's own player, but waits for a video playing over Search.
On Apple TV a title chosen in Top Shelf follows the same profile rule, and closes a player left open so the title isn't hidden behind it.
A Play link counts as an automatic start from the time it arrives.
It cannot end a [playback hold](cores/player-engine.md#interruptions-and-lost-headphones), and the title opens paused if a hold began while the link waited, even if the interruption has since ended.

Share on a movie or series page, on iPhone and iPad, sends `https://vividapp.co/title/movie/tmdb-<id>`, or the same with `series` or `imdb-tt<id>` (see `SharedTitleLink`).
A link carries only the title's public ID, never a server address, a server's item ID, a sign-in or a profile, so it opens on whichever Silo, Emby or Jellyfin server the person who gets it uses.
iOS hands the link to Vivid because the app's `applinks:vividapp.co` entitlement and the website's `/.well-known/apple-app-site-association` name each other; the website's page offers the same link as `vivid://title/…` where iOS doesn't.
Vivid finds the title on the active server with Prism's lookups: the saved library index first, then a search for the names TMDb gives, keeping only a match by TMDb, IMDb or TVDB ID, or by name and year when the server holds no ID that says otherwise.
An IMDb link asks TMDb for its TMDb ID first, because the index holds no others.
A lookup that takes over 20 seconds gives up, and its alert offers Try Again.
A title that isn't there opens its request page when the account can request titles, and otherwise an alert says it isn't in the library.
Opening a link never starts playback.
It waits for sign-in, the profile picker, a lock and an open video as other title links do, but opens for whichever profile is then chosen, because it was sent to a person and not to a profile.
Only the active server is searched.
Apple TV doesn't open these links.
The website's page for a link, `vividapp.co/title/…`, reads the title's name and artwork through the [TMDb relay](tmdb-relay.md), because Messages draws its card from that page; it names nothing for an adult title or when TMDb doesn't answer.

On Silo, the title's page then offers Where to Watch: this iPhone or iPad, and each Apple TV on the same account and profile that has Vivid open.
It uses Silo Control (`/api/v2/playback/remote/*`), on a server that advertises `playback_launch_v1`, which needs Redis; elsewhere, or with no Apple TV open, the page opens by itself.
While Vivid is in front on Apple TV it keeps one waiting request open to Silo, starting five seconds after Home, to say it's there, what it plays and where it's up to.
The iPhone or iPad asks for the list only when a shared link opens a title, and while the panel is up.
Play on… opens the same panel from any title page, and is left out when the server has no Silo Control, for a Silo profile with a PIN and when there's nothing to play.
The Apple TV starts at exactly the saved position.
Silo tells devices apart by their sign-in, and the iCloud vault gives a person's devices the same one, so the iPhone or iPad opens a sign-in of its own for the panel (`SiloRemoteController`), approved by the profile in use, and signs it out as the panel closes.
Its access token stays in that device's Keychain, outside the iCloud vault, until Silo has ended it, so one left by a crash or a lost connection is signed out on a later launch.
A Silo profile with a PIN isn't offered the panel: Silo ties the PIN's proof to the sign-in it was typed in.
Silo sends a command to every Apple TV that shares one sign-in, so an Apple TV answers only once it has seen that no other uses its own, which can take a few seconds just after Vivid opens there, and plays only a start it accepted itself.
Of two that do, the one whose name comes first is listed; the other checks again every two minutes, and signing in on it separately lists both.
Silo passes on the title, the exact file and the position, and the Apple TV starts it with the playback attempt Silo set aside (`SiloReservedStart`), so that start plays that file or none, from the episode, cut and place the page's own Play would.
An Apple TV that's playing something refuses, so a video is never interrupted.
It carries out Play, Pause, Seek and Stop from other Silo apps for the video it plays, and refuses to join several screens in step or to take over a playing video, which Vivid doesn't support.
An iPhone can't open Vivid on an Apple TV, so an Apple TV with Vivid closed isn't listed.
Emby and Jellyfin aren't offered it.

The Upcoming widget shows the Calendar's Upcoming list.
Until Upcoming has loaded once for the profile, it shows its placeholder rather than an empty list; a visit to Trending alone doesn't count.
While an Upcoming widget is on the Home Screen or Lock Screen, Vivid fills it from the Calendar saved on the device whenever the viewer may have changed, and refreshes the Calendar as visiting it would, at most every half hour, with the same lookups (see the privacy policy's Calendar section).

Resume Watching opens Vivid and plays the first Continue Watching entry in the same snapshot, or only opens Vivid when the rules hide it.
The Resume Watching control in Control Centre and on the Lock Screen runs that same action in the app, with the same checks.
Play a Title finds a movie or series in the active viewer's library index and hands `vivid://play/<id>` to the app, with `?series` for a series, whose episode is found once nothing is locked.
From iOS 27.3, Siri asks Vivid what a spoken request to play something names (`SiriVideoQuery`); Vivid looks for it in that same library, gives Siri at most five matches with their names, kinds and years, and plays the one chosen through the same link.
The system is given the newest 400 titles' names for Play a Title while Show Library in iPhone Search is on, and Vivid asks it to read them again when the viewer, the library or that setting changes.
The control itself reads nothing saved, so it shows only its name and symbol, whoever is watching.
Search Vivid hands the words to `vivid://search?q=`, as Apple TV's Siri search does.

Show Library in iPhone Search (Show Library in iPad Search on iPad), in the iPhone Search or iPad Search section of Settings > General, is on by default and is kept on the device only.
It's Spotlight, the device's built-in search on the Home Screen, outside Vivid, and the setting is named after the device so it isn't mistaken for Home's spotlight.
The setting is saved only once the switch is changed, so a device with nothing saved, including one updating from a build where it was off by default, has it on, and a device where it was turned off keeps it off.
When it's on, Vivid adds titles from the active viewer's [library index](#library-index) to a Spotlight index called `VividLibrary` on this device.
Each entry has a name, a content type and, where available, a description such as “Movie · 2024”.
Its identifier combines a hash of the server, saved account and viewing profile IDs with the item's ID so Vivid can open the right title.
Vivid skips titles without a name or item ID and includes no artwork, links or server addresses.

Nothing is added until a complete library read has been saved.
If the scan of that file stops before the last title, Vivid discards the partial results, asks Spotlight to remove everything and leaves the run incomplete.
A successful scan with no titles counts as an empty library.
The first run asks Spotlight to remove whatever is there and adds the whole library.
With a valid list from the previous run, Vivid updates only new, changed or removed titles.
If nothing has changed, it leaves both Spotlight and the list alone.

The list holds each title's item ID and a 64-bit fingerprint of its name, description and type.
It contains no title names, artwork, links or server addresses.
The list is one file in the app's Caches folder (`SpotlightLibrarySnapshot`), beside the token that names this device's copy of the index, so backups leave both out and a restored device, whose Spotlight starts empty, adds the library from scratch.
Settings can take time to reach the disk, so a crash can bring back an old completion marker.
Vivid clears the marker and the list's stamp in settings when a run or removal starts.
Before changing any individual title it must delete the list on disk.
If it can't, it stops the update, tries to record the loss as described below and asks Spotlight to remove everything.
After changing Spotlight, Vivid writes the new list once, then saves its stamp and finally the completion marker.
If it can't save the list, it can still mark the run complete.

Before updating individual titles, Vivid checks the whole list, including its format, checksum, item count and UTF-8 text.
It rejects files over 32 MiB, lists with more than 1,000,000 items, duplicate IDs, missing or trailing bytes and invalid text.
In a test of 150,000 titles the list took 3.9 MB with 32-character hex IDs, 2.0 MB with numeric IDs and 6.9 MB with IDs that can't be packed, such as UUIDs with dashes.

Vivid uses the list only for the same viewer and sign-in on this device, with no pending removal or recorded loss.
The list must match the saved stamp (`vivid.spotlight.library.snapshot.v1`) and the viewer, version and device token from the completion marker (`vivid.spotlight.library.marker.v1`).
A missing or invalid list, a different viewer or sign-in, a restored device or an unfinished removal means the next run replaces everything.
On the first check after launch, Vivid can skip a run for an unchanged library only if the start of the file matches the saved stamp and scope.
It reads up to 4,096 bytes for that check, so damage beyond the header can go unnoticed until a run needs the full list.
If the list couldn't be saved, Vivid adds the library again on the next launch.
The marker carries a version, now `v2`, which changed when the list was introduced.
A build from before the list writes a `v1` marker and never updates the list, so a `v1` marker never vouches for one: the first library read after updating to a build with the list, or after going back to an older build and forward again, replaces everything.

If a run stops partway through an update, Vivid asks Spotlight to remove everything so it doesn't keep a mix of two libraries.
If Spotlight doesn't confirm that removal, it stays pending and Vivid retries as described below.

Spotlight can ask for some or all items again.
In the callback, before scheduling work on the main actor, Vivid counts the request, tries to write an empty file beside the list (`SpotlightLibrarySnapshot.lost`) and tries to delete the list.
On the main actor, Vivid tries again to save the loss record, clears the saved stamp and completion marker and retries deleting the list.
Vivid acknowledges the request only if it can record the loss, even if the list is still there.
With no Caches folder there’s no list to distrust, so Vivid can acknowledge the request without a file.
Even if the write fails, Vivid clears the marker in memory so the next check won't rely on it.
The request itself starts no new run.
At the next check, a recorded loss calls for a full replacement, or a full removal if Search is off or the viewer no longer qualifies.
Vivid clears the record after saving the replacement's completion marker, or once Spotlight confirms a removal and the list is gone.

Recording a loss and saving a run's completion marker use the same lock.
If a request arrives during a run and Vivid counts it before the run takes that lock to finish, the run can't save its marker or clear the loss record, even if it already saved the stamp.
Vivid retries that run within the limits below, even if it stopped partway through a batch.
A request counted after completion waits for the next check.

If the Keychain is temporarily unavailable while Search is on, Vivid waits for a later check.
Vivid adds nothing for a viewer the rules refuse, and nothing while the profile launch setting asks again after time away, because Spotlight items can't be taken away while Vivid isn't running.
It asks Spotlight to remove everything it added when the switch is turned off or the rules stop holding, including on sign-out, a profile or server switch, a PIN, a launch setting change or a server's removal, and checks again each time Vivid comes to the front.
Turning the switch off saves the choice at once, but Vivid counts the items as gone only once Spotlight confirms the removal: until then a pending removal is saved on the device (`vivid.spotlight.library.removalPending.v1`), so the next check tries again even after Vivid quits.
A removal that fails is also retried while Vivid stays open, after 5 seconds, 30 seconds, 2 minutes and 10 minutes.
A retry that can't start anything, as when the Keychain can't answer yet, still counts as one of the four.
Any check that starts a removal or a run gets its own four retries, whether the switch, a viewer change, a library read or Vivid coming to the front started it; only the checks the retries start count toward the same four.
A removal doesn't count as done while a run it cancelled failed to remove what it had added.
Indexing runs in the background in batches of 500, for removed titles as for added ones, and checks the viewer before each one, so a change partway through stops it and asks Spotlight to remove everything, with the same retries if Spotlight doesn't confirm it.
By then the list's saved stamp is gone, and Vivid tries to delete the list before it asks Spotlight to remove the items.
Choosing a result opens `vivid://item/<id>`, and only for the viewer Vivid would open as now; an item left by another viewer does nothing.

### Extra server addresses

A saved server can have up to four addresses besides its main one, for a server reached differently from different devices or places.
For example, an iPhone might use a Tailscale address everywhere while an Apple TV that isn't on Tailscale uses the server's `.local` address at home.
Addresses are added in Settings > Servers > Addresses on iPhone, iPad and Apple TV, for every server type.

The main address stays the server's identity: the server ID, saved profiles, sign-in tokens, caches and per-server settings all stay keyed to it, so adding or removing an extra address changes none of them.
An address is added only once it answers as the same server.
Typed without a scheme, HTTPS is tried first and, for a local address, plain HTTP after it (with the provider's usual port), as when [adding a server](#saved-accounts-on-apple-tv-iphone-and-ipad).
The address is saved in the form that answered.
Vivid checks it's the same server by the identity the server reports: Silo's `server_id` from `/api/v2/system/identity`, or the `Id` Emby and Jellyfin report from `/System/Info/Public`.
That identity is learnt from the main address and saved with the server, and another device's copy never replaces it.
For Emby and Jellyfin, servers with one address included, Vivid also reads it once per sign-in each time it runs, after the first request the server accepts.
A saved identity that no longer matches, as after the server was set up again, is replaced only when the server reporting the new one accepts the account's own sign-in.
Once it's known, an address is used only while it reports that same identity: one that reports a different identity, or none, is refused when it's added and never used afterwards, since it could be another device at the same local address on a different network.
A Silo server too old to report an identity at any address is accepted once its main address answers its health check.
Until a server's identity is known, a main address that doesn't answer proves nothing, so no other address is used or added: adding one then asks you to try again while the main address is reachable.
Only addresses that answer can be added, so add a home network address while at home.

Signing in works from any of a server's addresses.
Typing an extra address in Add Server, Add Profile or a profile's sign-in page signs in to the saved server it belongs to, which keeps its main address and profiles, rather than adding a second server.
A password sign-in to a server with more than one address starts at the address that answers on this device (or the extra address typed), and when an address can't be reached it tries the server's others before showing an error.
The password goes to another address only once that address answers as the same server.
A failed connection, a timeout or a proxy reporting the server down (HTTP 502, 503, 504, 520 to 524 or 530) moves it on; a wrong password or any other answer from the server ends the sign-in there.
Checking a typed main address that can't be reached also tries the server's other addresses, so an Apple TV that can't reach the main address still finds the server at home.
Requests then carry on at the address the sign-in used.

Each device keeps its own choice of address, which isn't synced.
At launch, when a saved profile on another server is opened or signed in to, and when a signed-out profile's sign-in page opens, Vivid checks every address at once and uses the first that answers as the same server.
Launch and opening a profile wait at most three seconds for that; without an answer they go ahead with the address used last, and the check finishes in the background.
A later answer still moves requests to the address it found, unless something else has moved them first.
Opening or signing in to a profile on the server already in use keeps the address in use while it answers, as below.
After that Vivid keeps the address in use for as long as it answers.
When a request can't reach the server (for Emby and Jellyfin, a request to the address in use that gets no reply), when the device moves to another kind of network (for example from Wi-Fi to cellular) or when Vivid returns from the background, it asks the address in use again, and only checks the others when it doesn't answer.
At launch and on returning from the background it also checks the other saved servers with more than one address, so their profile pictures and searches across profiles use an address that answers.
Each address gets five seconds in all, however many requests checking it takes, and a Silo address that can't be reached at all isn't asked twice.
Checks of the server in use run one at a time, and one asked for while another runs follows straight after it.
Moving pauses requests briefly and cancels Silo requests still in flight, as switching servers does, but keeps every cache, because it's the same server.
Emby and Jellyfin requests use their own connections, which that doesn't reach, so one already waiting on the old address waits out its own timeout.
Home and the library list its saved filter rows need are the exceptions: on a server with more than one address, those reads are stopped when requests move and asked once more at the new address, for the same sign-in and profile only.
If requests move again before Home is answered, it tries again on its usual schedule.
A Silo playback session that carries on at the new address also keeps its progress count, so Silo goes on saving the position.
Removing the address in use moves requests to the main address at once, then to whichever address answers.
A server with only its main address has nothing to choose between, so its address is never checked this way.

Artwork saved while another address was in use (on Home and in Apple TV's caches) is fetched through the address in use instead, and so are downloads' saved subtitle links, as long as the address they were saved under is still one of the server's.
Artwork and subtitle links saved under an address that has since been removed are still moved until Vivid next starts; after that they aren't, and may not load.
Deleting a Silo profile on Apple TV removes all of its cached artwork, whichever address it came from.
Image caches are keyed by that address, so moving fetches artwork again rather than using the copy saved under the other address.
Top Shelf uses the address Vivid last used and doesn't check the others itself.
A download that was already transferring keeps its original address, and so does a retry that resumes it; only a download prepared again from the start uses the address in use.
Once its automatic retries run out because that address can't be reached, Retry prepares it again.

The list travels with the saved server inside each of its profiles' iCloud records, so it reaches every device with a profile on that server; a server with no saved profile doesn't sync.
When two devices' lists differ, the one changed most recently wins.
Signing in again, setting a server up again or receiving a copy without a list keeps the list a device already has.
An older Vivid build that syncs a profile on that server sends it without the list, which removes it from iCloud; the next device on a newer build that still has the list puts it back when it syncs, without changing the rest of that profile's iCloud copy.

### Connection state and retries

Vivid tracks whether the device has a network and whether the server in use answers, for Silo, Emby and Jellyfin alike.
Any HTTP reply, an error status included, shows the server is up.
A request that gets no reply counts against it, and the second in a row marks the server unreachable.
The first one asks the server once more straight away (Silo's `/api/v1/health`, or `/System/Info/Public` for Emby and Jellyfin, each given 15 seconds), so a single dropped request doesn't change the state, while a server that is really down fails that check and is marked at once.
A GET that was sent again and failed both times has already asked twice, so it marks the server unreachable without a further check, unless the server answered another request, or the device's network came back, between the two attempts.
While the server is unreachable, Home and library pages with cached content show it under the "Can't reach server" pill, and Vivid asks the server again after 3 seconds and then every 15 until it answers.
On iPhone and iPad, Play then uses the downloaded copy of that title: on a title page, which asks before streaming when there's no copy, on Home, and from the Resume widget, Siri and `vivid://play` links.
[Downloaded copies when the server is away](playback/architecture.md#downloaded-copies-when-the-server-is-away) describes which copy counts and what happens when Vivid hasn't noticed the outage yet.
Only requests from the signed-in account to the address in use count; a sign-in page checking an address, or a request to another saved server, never changes the state.

A GET that gets no reply because the connection dropped or the server's name didn't resolve is sent once more after 200 to 500 milliseconds, before any error shows.
This covers the first request after Vivid returns from the background, when the system may have closed the connection it was using.
A Silo request that timed out is sent again too, unless it is one of the long-wait requests (90 seconds); Emby and Jellyfin requests wait 30 seconds, so a timeout there isn't repeated.
A Silo server that drops every packet is therefore reported after two 15 second waits rather than one, and a page that tries again by itself, as Home does when it has nothing cached, shows its error later by the same amount.
Writes (POST, PUT, PATCH and DELETE) are never sent twice, and nothing is sent again while the device is offline or the server is already failing, when it would only delay the error.
Requests made before sign-in or to another saved server, token refresh, artwork, file transfers and playback streams keep their own rules.
Artwork on screen that failed during an outage is asked for again when the server answers or the device's network comes back.

A request that got no reply shows one of four messages in the error panel: the device is offline, the server can't be reached, a secure connection couldn't be made (TLS or its certificate), or the server took too long to respond.
Emby and Jellyfin failures show the same messages as Silo's.
On iPhone and iPad, a title page that can't load because the server is away or failing (a 5xx) also offers Play Downloaded under Try Again when the title, or the episode Continue Watching opened its series at, has a playable copy on the device.
A refusal never offers it, including Emby's outside an account's allowed hours and a [401 that couldn't be confirmed](#refused-requests-on-emby-and-jellyfin).
A 403 shows "No access" with Try Again, or Go Back where the page can't retry; "Session expired" and Sign In Again are kept for a 401.

### Refused requests on Emby and Jellyfin

A 401 from Emby or Jellyfin doesn't prove the sign-in has ended: Jellyfin sends one for a library or collection the user can't see, and another server at the same local address on a different network, or a sign-in proxy, sends one for any token.
So before ending a session Vivid asks the address for its public identity without credentials, then asks for the account's own user (`GET /Users/{id}`) once, then for the identity again ([NativeSignInCheck](../iosApp/iosApp/Networking/NativeSignInCheck.swift)).
The session ends only when the saved server answered both times, it refused the account's own request too, and that sign-in is still the active one.
If the account's request works, the first request counts as a 403 ("No access") and the sign-in stays.
If the address reports another server, doesn't answer or answers unclearly, or a proxy in front asks for its own user name and password, the sign-in stays, the page says the server can't be reached, and a server with extra addresses has them checked again.
In this check the account's request, which carries the token, goes only to an address that has just reported the saved server's identity.
When Vivid learns a new identity it goes only to an address that has just accepted the same sign-in.
A server whose identity was never saved counts as the same one only if it is the same type and reports the server name Vivid saved; otherwise the sign-in stays, because nothing tells it from another server.
Requests refused together share one check, which takes at most ten seconds, and an answer that keeps the sign-in is used for up to five seconds more, so a page of refused requests doesn't ask again for each.
A server set up again at the same address reports a new identity, so its old sign-in stays and the page says the server can't be reached until you sign in to it again.
Emby's parental controls refuse an account outside its allowed hours with a 401 marked `X-Application-Error-Code: ParentalControl`; the sign-in stays and the page says the account can't be used right now.
A 401 to a sign-in itself, such as a wrong password, isn't checked and reads as before.
On the first sign-in page and iPhone and iPad's Add Server it asks to check the address, username and password.
`NativeSignInCheckTests` covers these with simulated responses; no live server, proxy or access schedule has been tested.

### Silo direct connections

A Silo server that offers [direct connections](cores/silo.md#direct-connections) is played over them, and the address in use decides whether Vivid may ask.
Only an `https` address that is neither on the viewer's own network nor a private overlay (a `*.ts.net` name or an address in 100.64.0.0/10 or `fd7a:115c:a1e0::/48`) is eligible, and the check is made against the address in use, not the server's main address.
The check reads the address as written and looks nothing up: a private or link-local IP address, a `.local` or `localhost` name, or a name with a trailing dot or an IPv4 address written as IPv6 that is one of those, counts as the viewer's network, but a public name such as `media.example.com` that happens to resolve to a home address does not.
Such an address can still use the direct path.
So an Apple TV using the server's `.local` address at home never uses the direct path, while an iPhone on the server's public HTTPS address can.

The direct connection belongs to the account, viewing profile and address it was started for.
When any of them changes (a sign-out, another saved profile, another server or a move to another of the server's addresses) the engine stops and no playback is handed its gateway, even before the stop has finished.
A wait the server asked for, such as the ten minutes after its device limit, holds for the account, profile and address it was given to and not for another.
A title playing over the direct path when the address moves then fails once and carries on over the regular path at the new address.
Coordination and signalling go to the address in use, with its path prefix, and API calls never go over the direct path.

Nothing about a direct connection identifies a server or is saved with it: the server stays keyed to its main address and the identity it reports.
The node key Vivid makes for it is stored per server identity and account in this device's Keychain only, and nothing about direct connections syncs through iCloud.

### Silo household profiles

A Silo account can hold several viewing profiles, each with its own watchlist, history, PIN and parental limits.
When Add Profile or the first sign-in reaches a Silo account with more than one, Vivid asks “Who’s watching?” and lists that account's profiles with their Silo profile pictures.
The primary profile comes first and a lock marks profiles with a PIN.
Long lists use rows of three on iPhone and iPad, and one row on Apple TV.
The page uses the first-run design on the black backdrop: the silver mark (a 96-point logo on Apple TV) over the title, and on the iPhone Duo's inner screen it's centred on the whole screen.
Choosing a profile with a PIN asks for it; cancelling that PIN prompt returns to the list, and Cancel signs out of the new sign-in without saving anything.

- The primary profile, or an account's only profile, uses the original card, exactly as before.
  Existing cards keep their identity, sign-in and iCloud data unchanged.
- Each other family member gets their own card, bound to their Silo viewing profile.
  It always enters that profile, with its own session and PIN proof, and never falls back to the primary profile.
  If that viewing profile is removed from the server, the card shows “This profile isn’t available” instead.
  This also covers a card whose session still holds the removed profile, which Silo refuses with 404 `not_found`: Vivid checks the account's profile list, which it requests without the viewing profile, and leaves Home only when the profile has gone.
- Every Silo card is labelled with its viewing profile's name in Silo, the primary profile included, since that name is chosen in Silo and isn't the sign-in username.
  Renaming a profile in Silo updates its card once Vivid next loads that profile.
  A card whose profile hasn't loaded yet, or an unbound card holding a profile other than the primary, keeps its username.
  Emby and Jellyfin cards keep their usernames.
  Whenever a Silo card shows its profile name, its account settings show that name as Profile above the Username used to sign in.
- Sign In and Update Login on a card keep its profile and never ask which one to use.
  A signed-out household member's card can sign in again with [Device Sign-In](cores/silo.md#device-sign-in), approved by the same Silo account, without a password.
- In a signed-in Silo card's account settings, Household → Search for Accounts shows “Searching for accounts”, then lists that account's profiles that aren't on this device yet, each with Add: beside the name on iPhone and iPad, under the picture on Apple TV.
  Choosing one adds its card, and it leaves the list.
  While it's being added, small loading dots take Add's place on iPhone and iPad; on Apple TV its picture dims under compact loading dots that fit inside the picture.
  No password is needed: Vivid starts a device sign-in, approves it with the signed-in session and saves the new session, so every card keeps its own session and signing one out never signs out another.
  A profile with a PIN asks for it first.
  The current card stays signed in.
  This needs the Silo server's device sign-in, the same server feature as [Device Sign-In](cores/silo.md#device-sign-in), though here nobody scans or types a code.
- Parental limits are enforced by Silo for the profile each card sends.
  On a shared device, a Vivid PIN on the parent's card stops a child switching to it.
- Household members' cards count towards the eight saved accounts.
- They sync through iCloud in a separate record (`account-vault-profiles-v1`) that older Vivid builds don't read, so a device on an older build keeps showing only the original cards rather than merging a family member into one.
  Update Vivid on every device to see them everywhere.
  Saved-profile order keeps a separate entry for household members, so devices on older builds don't keep rewriting the shared order.

The profile choice is in <a href="../iosApp/iosApp/tvOS/Profiles/SiloProfileChoiceView.swift">SiloProfileChoiceView</a> and Search for Accounts in <a href="../iosApp/iosApp/tvOS/Profiles/SiloHouseholdSearch.swift">SiloHouseholdSearch</a>, both shared by iPhone, iPad and Apple TV.

An account can have an optional four-digit Vivid PIN.
Its salted digest is kept in Keychain, with a thirty-second delay after five incorrect attempts.
PIN-protected cards remain locked if their PIN record cannot be read.
This local account lock is separate from the server's viewing-profile PIN and must not bypass its verification proof.

Account metadata is stored locally and session tokens are kept in Keychain; the entered password is not retained.
A session from Quick Connect, Emby Connect or Device Sign-In is saved the same way.
Startup retries temporary Keychain availability failures twice.
A persistent read failure offers Retry without treating the account as signed out, and failed token reads are not cached.
Restoring an account uses the HTTP identity-transition gate, cancels outgoing requests and shared artwork work, and clears active response/profile and decoded artwork caches.
Both Apple TV and mobile rebuild the routed screen after the destination session is restored, including switches between accounts on the same server.
Access and refresh tokens are captured together with the matching viewing-profile proof.
A server can still revoke or expire a session, in which case fresh authentication may be necessary.
When Silo refuses a token refresh, Vivid sends the same refresh again after three seconds and again after six before treating the session as expired, so a server that briefly refuses a valid session (for example while its database restarts) does not sign the account out.
Other requests that hit a 401 during that wait share the same refresh, and a 429, 5xx or network failure on a retry keeps the session as before.
Emby and Jellyfin have no refresh, so Vivid [confirms a refusal](#refused-requests-on-emby-and-jellyfin) before it ends their session.
When a session does expire, with any provider, the saved-account selector opens straight away with that account marked as needing sign-in.
Vivid doesn't restore the refused session by itself after that, including on relaunch; only a newer sign-in for that account arriving from another device through iCloud brings it back without a password.
The expiry isn't pushed to other devices, although an account update that hasn't uploaded yet can still carry the signed-out state with it.

Artwork requests, decoded images, disk responses and Home snapshots are scoped by server, signed-in account and viewing profile.
Each account and profile scope has up to 256 MiB of disk space for artwork.
When Silo renews a signed link, Vivid can reuse one disk entry and one download across signatures.
It recognises Silo's `exp` and `sig` pair, a complete Amazon S3 signature with a valid signing time, or a `verify` time and token in the form Silo uses.
The same rules apply to HTTP and HTTPS artwork from any provider.
Vivid drops the recognised signing parameters and fragment before hashing the address with SHA-256.
The order and encoding of the remaining query items matter.
The cache key includes the scheme, host, port and hash, keeping signed entries separate from unsigned ones.
Other links use the full URL.
Home removes old decoded images on the main thread and checks and removes saved bytes in the background before prefetching artwork.
A newer refresh checks outstanding removals against its own links, and switching profiles cancels the old work.
Home's saved rows keep their full links.
When only the signature changes, Home drops the old decoded image from the cache but keeps the bytes on disk.
On iPhone and iPad, a new signature alone doesn't make Vivid read the details of Home's spotlight titles again.
It keeps the saved ones, which let those title pages open without waiting, and reads them again once the title changes, or once a signature has been renewed and one of their own links, cast and crew photos included, has under an hour left.
A launch uses the saved details even when their links have expired, so the title page still opens without the server, with whatever artwork is on disk.
A visible poster keeps showing its current picture while Vivid decodes the renewed link in the same profile with the same image treatment.
On Apple TV that applies only at the same size, and each view lets go of the old picture as the new one arrives.
Apple TV also lets go of it if the load fails after Vivid has moved to another of the server's addresses.

Vivid uses `max-age`, then `Expires`, or four hours if neither gives a lifetime.
It subtracts a non-negative `Age` in seconds, ignores a negative one and caps the remaining time at 30 days before checking again.
A stale copy is checked with its `ETag` or `Last-Modified`, or downloaded again if it has neither.
A `no-cache` response needs checking on every disk read.
Vivid discards a response with no time left and no way to check it.
If a `304 Not Modified` names a different version from the requested `ETag`, Vivid requests the image again without the condition.

A reusable `304` lets waiting signatures share the checked image.
With `no-store` or `Vary: *` on the image or its confirmation, Vivid keeps no copy for reuse and a different signature gets its own try.
That separate try applies too if the server rejected the other link with 403, 404 or 410.
Removing a poster stops its pending downloads and retries from putting it back, without invalidating other posters.
Clearing a scope cancels its transfers.
Switching accounts cancels all pending transfers.
For a signed link, Vivid rejects an empty `200` response or one with a non-image content type, except for `application/octet-stream`.
A missing content type is allowed.
It evicts the copy it checked in that case, or the specific copy that later fails to open or produce a thumbnail.

Each stored download has its own ID, receipt time and selected image and caching headers.
A confirmation applies only to the body it checked.
Vivid rewrites the disk entry when the confirmation gives it at least a day, shortens the stated lifetime, adds or drops a cache directive or changes a validator.
Otherwise it remembers the confirmation in memory.
A rewrite keeps the body ID and changes the revision, so even a late `304` forbidding reuse can remove that body without removing its replacement.
For overlapping downloads, an older answer cannot overwrite a newer download's result.

The system's `URLCache` can drop a write or removal while an earlier change is still pending.
If another change arrives while Vivid is tracking the first, reads see the latest change straight away.
Vivid checks the disk revision after one second and repeats the write or removal if it differs.
It can try again after another two seconds and then another four.
If Vivid quits before the changes reach disk, the earlier copy can remain until it goes stale and needs checking again.

Saved account avatars use their own account scope even while another account is active.
A saved profile keeps the picture link from when it was last open, and Silo's signed links expire.
Profile pictures are the one exception to the rule that a stale copy needs the server's answer.
When a picture's signed link has expired, Vivid shows the last copy it saved without asking the server, and asks as usual if it has no copy.
It also shows that copy when the link is still good but the server can't be reached or answers with an error other than 403, 404 or 410.
A 404 or 410 for a link that is still good means the picture has been removed, so Vivid deletes its copy, clears decoded images from memory and shows the emoji or initial; a 403 shows the same but keeps the copy.
The copy belongs to one picture address in one profile's scope, so a changed picture never shows the old one and no profile shows another's.
Opening the profile brings a new link and the current picture.
A signed-out profile doesn't use its last copy this way, and deleting a saved profile deletes it with the rest of its artwork.
The disk cache drops the entries written longest ago once a scope is full, so Vivid writes a profile picture in use again when its copy is over a day old, at most once each time the app runs.
The copy is still ordinary cached artwork: if the system clears Vivid's caches, or one run saves more than the scope holds, the emoji or initial shows until Vivid can download the picture again, which takes opening the profile for a new link if the saved one has expired.
Older Home snapshots without account ownership are not reused; this does not remove saved sessions.

Account transitions save already-verified outgoing account metadata without waiting for a server refresh.
Once the viewing profile is authorised, Home opens from its scoped disk cache and refreshes in the background; an empty cache shows loading dots.
Fresh Home and library requests do not hold the login animation open.
Launch prefetch covers the active session, not every saved account.
[Home refresh](#home-refresh) describes the subsequent provider-specific updates.

In Settings > Profiles, select a profile to switch to it, or the signed-in or a signed-out one to open its account settings.
iPhone and iPad rearrange there with Edit; Apple TV by holding a profile to pick it up, moving it up or down, then pressing centre to drop and save (Back cancels).
On iPhone and iPad Who’s watching, swipe sideways to turn the arc, tap a profile to the side to bring it to the centre, and tap the centre profile to select it.
Hold the centre profile to pick it up and drag left or right to move it along the order, the others moving past it.
Release to save the new order; releasing well above or below the arc cancels the move.
VoiceOver also offers Move earlier and Move later actions.
On Apple TV Who’s watching, hold the profile in the centre to pick it up, move left or right, then press centre to drop and save; Back cancels.
Rearranging keeps the arc at its normal height, without Done or delete buttons.
Delete Profile is inside the profile’s account settings and still requires confirmation.
The visible profile selector, and the Settings profile rows and Profiles page, refresh iCloud every ten seconds while active and no move is in progress.
Apple TV wobble honours Reduce Motion.
These controls manage saved Vivid connections, not accounts on the media server.

### PIN entry

A PIN that opens a profile is typed on the same four-digit pad (<a href="../iosApp/iosApp/Screens/Profiles/ProfilePINPad.swift">PINEntryView</a>) on iPhone, iPad and Apple TV: a Vivid PIN when switching to a saved profile from Who's Watching or Settings > Profiles, or by choosing its server in Manage Servers, and a Silo viewing profile's PIN when signing in, entering a profile or adding a household member.
Setting or changing a Vivid PIN in Settings still uses its own fields.
The pad checks the PIN once the fourth digit is in and takes no input, Cancel or Menu press until the answer arrives.
A refused PIN shakes the dots, clears them and says why under them, with the error haptic on iPhone and iPad and a VoiceOver announcement; the pad stays open for another try.
Reduce Motion drops the shake and keeps the rest.
That covers a wrong Vivid PIN, its thirty-second delay, a Silo PIN the server refuses and a server that answers a PIN with "too many attempts".
A PIN typed for one Silo profile is never tried on another: if the server now gives a different profile to enter, the pad asks for that one by name.
A sheet holding the pad can't be swiped away while a PIN, or Face ID, is being checked.
Any other failure while a Silo PIN is checked, such as an unreachable server or an expired sign-in, still leaves the pad for the recovery page or the message on the profile's page.

### Face ID and Touch ID

On iPhone and iPad, a saved profile with a Vivid PIN can turn on Unlock with Face ID (Touch ID or Optic ID on devices that have those) in its page in Settings > Profiles, under PIN Protection.
The switch appears for the signed-in profile once it has a PIN and the device has Face ID or Touch ID set up, and turning it on asks for the PIN on the pad first.
Vivid then keeps that PIN in its own Keychain item, in the same Keychain service and access group as Vivid's other items.
The item can only be read on that device after Face ID or Touch ID (`kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly` with `biometryCurrentSet`), is never synced to iCloud or restored to another device, and stops being readable when a face or fingerprint is added or removed.
The choice is per profile and per device.

The PIN pad of a profile with this on asks for Face ID or Touch ID as it opens, and has a key to ask again; the pad stays for typing the PIN.
Each unlock reads the PIN back and checks it against the profile's PIN record exactly as a typed PIN is checked, so the thirty-second delay still applies and no profile opens without a matching PIN.
Changing the PIN on that device keeps the choice with the new PIN.
Removing the PIN, deleting the profile, a PIN set or removed on another device, or a kept PIN that no longer matches turns it off there until it is turned on again.
It never covers a Silo viewing profile's PIN, which the server checks each time it is typed, and Apple TV has no Face ID or Touch ID.
The logic is in <a href="../iosApp/iosApp/Screens/Profiles/ProfileBiometricUnlock.swift">ProfileBiometricUnlock</a>.

## Home refresh

Choosing the same profile again within thirty seconds reuses the last successful Home fetch if the server, account and profile still match and the rows are still valid.
Home first presents its account-scoped cached content, then reconciles it with the active media server.
Vivid runs its foreground sync and library refresh on first activation and after a visit to the background.
Brief interruptions such as Control Centre still trigger the profile lock and connection checks when Vivid becomes active again.
Home refreshes on the events that change it rather than on a short timer, with the same rules for Silo, Emby and Jellyfin.

<table width="100%">
  <thead><tr><th align="left">Event</th><th align="left" width="10000">Refresh behaviour</th></tr></thead>
  <tbody>
    <tr><td>Coming to Home on iPhone and iPad</td><td>Every visible entry refreshes, unless rows were fetched in the last thirty seconds (see below): launch, coming to the foreground, switching back to the Home tab and closing a detail page or the player.</td></tr>
    <tr><td>Coming to Home on Apple TV</td><td>The first entry refreshes, and so does every entry until a Home fetch has succeeded, even with cached rows on screen. After that, a return after at least sixty seconds away refreshes. A quicker return keeps the rows, so they don't change under focus after a brief look at a detail page, unless the cached Home rows were dropped since, such as by a watchlist or favourite change. Coming back after a visit to the background always refreshes.</td></tr>
    <tr><td>Rows fetched moments ago</td><td>An entry within thirty seconds of a successful Home fetch uses those rows instead of asking again, unless something has since dropped the cached Home rows, such as a watchlist, favourite or metadata language change. Home's first showing after the launch prefetch takes up the prefetched rows this way, so Home is fetched once at launch, not twice.</td></tr>
    <tr><td>Playback and watched changes</td><td>Refresh straight away on iPhone and iPad, and again for Emby and Jellyfin once the player's Stop report has gone, since those servers apply their resume thresholds to it. On Apple TV they refresh straight away while Home is in front, and otherwise on its next entry; Apple TV reloads Home again once the player has finished its cleanup. A queued refresh and a showing error always refresh, however fresh the rows are.</td></tr>
    <tr><td>Pull to refresh (iPhone and iPad)</td><td>Refreshes the rows, libraries and collections.</td></tr>
    <tr><td>Fallback while Home stays in front</td><td>Five minutes after the last successful refresh, whatever started it, so playback on another device appears within about five minutes. Apple TV with Silo waits thirty minutes, as before: Silo signs its artwork links in each Home response, so every refresh republishes the rows and their artwork under focus, and half an hour keeps the links valid.</td></tr>
    <tr><td>After a failed refresh</td><td>Retries after ten seconds, then twenty and forty, then once a minute until one succeeds, including after a failed pull to refresh or playback refresh. Cached rows stay on screen meanwhile. A fetch cut off by a newer change doesn't count as a failure.</td></tr>
  </tbody>
</table>

The timers run only while Home is visible, the app is active and authenticated, and detail or playback navigation is not covering it.
Silo's realtime connection belongs to a playback session, and Emby and Jellyfin Home have no event subscription in Vivid, so changes made elsewhere arrive on the next entry or the fallback.
The fallback reloads the whole Home response, as every other Home refresh does.
The schedule is in [HomeRefreshSchedule](../iosApp/iosApp/Screens/Home/HomeRefreshSchedule.swift), with `HomeRefreshScheduleTests` on iPhone and Apple TV.

Successful final playback-progress writes and watched/unwatched changes from a title's page or a poster's menu also request a Home refresh.
Hidden Apple TV refresh requests wait until return.
Overlapping requests are coalesced and stale responses cannot replace newer state.
Continue Watching changes when the server response reflects the update; this is separate from the private iCloud account vault and does not guarantee immediate server-push invalidation.
The implementation is in [HomeView](../iosApp/iosApp/Screens/Home/HomeScreen.swift) and [HomeViewModel](../iosApp/iosApp/Screens/Home/HomeFeedModel.swift).

### See All on Home

On iPhone, iPad and Apple TV, **See All** opens a separate page when a supported Home row reaches its limit or the server reports more titles than the row shows.
On Emby and Jellyfin, Next Up's page starts with the same [returning shows](cores/emby.md) as Home.
A full row can still be the whole list.
The page starts with the cards on Home, then asks for 60 titles at a time and skips repeated titles.
If a request fails, the page keeps the cards it already shows.
Page requests leave Home and its saved rows alone.
On Apple TV, returning from a detail page keeps the loaded list unless a watched, favourite or watchlist change succeeded, or something played from a Continue Watching or Next Up page.
After a change, See All reloads the pages from the start so shifted titles are included and keeps focus on the selected card or a nearby title.
On iPhone, iPad and Apple TV, a Continue Watching or Next Up page also reloads every page it had loaded after playback, so a long list keeps the viewer's place.
On iPhone and iPad it does the same whenever Home is asked to refresh, such as after a Home layout edit or an iCloud change.
The list on screen is replaced only once all of those pages have arrived; if one fails, the list stays and Try Again asks for them all again.
If the server's first answer had no titles, these refreshes ask for the first page again and keep the cards from Home until it has some; a page a refresh emptied can fill again too.
On iPhone and iPad, pull to refresh still starts over from the first page.

[Saved library rows](#saved-library-rows) use the same library, filters and sort order as Home.
[Silo](cores/silo.md) resolves its own sections by ID.
[Emby](cores/emby.md) and [Jellyfin](cores/jellyfin.md) support Latest for a known library and Continue Watching and Next Up, separate or combined, and Silo's combined row pages its own Continue Watching and Next Up sections.
A combined row lists Continue Watching's titles, then Next Up's, in Home's order.
Emby also pages its other Home rows.

### Saved library rows

On iPhone, iPad and Apple TV, choose **Filter → Save to Home** in a library to review the filters, sort order and suggested name.
On iPhone and iPad, drag the glass sheet up for more room or tap the X to cancel.
On Apple TV, use the remote to change the settings in the glass panel and press Back to cancel.
The temporary A–Z jump is left out.
The row's **Filter** choices add rules that library pages don't offer: Runtime (up to 30, 60, 90 or 120 minutes), Date Added (the last 7, 14, 30 or 90 days) and TMDb Rating (5+ to 8+), one value of each at a time.
Silo offers all three, sent as `runtime` `lte`, `added_at` `in_last` and `rating_tmdb` `gte` rules.
Emby and Jellyfin offer TMDb Rating alone, sent as `MinCommunityRating`, because neither can filter by length or by when a title was added.
Silo servers from before 8 October 2026 refuse the runtime and score rules, so Vivid offers those two only when `GET /api/v2/catalog/search/capabilities` reports `extended_query_rules`.
A rule already chosen stays in the list so it can be cleared.
If a server refuses a row's rules, the row shows nothing and Home Sections says the server can't use its filters.
Use **Home Sections** to edit, reorder, hide or remove a saved row.
Removing it leaves the titles and watch history alone.
If a newer revision arrives while the editor is open, Vivid stops the save or removal even if the row looks the same.
Reopen the row to see the latest settings.
Each enabled row counts towards the Home limit, even when empty.
Until Home reloads the server list, Vivid counts previously seen rows and newly synced rows, excluding hidden ones.
When Home is full, hide a row before adding or showing another.
Spotlight, Studios & Networks and Collections stay separate.

The profile’s existing Home layout stores the row ID, name, library, filters and sort order and syncs through private iCloud preferences.
Rows with a Runtime, Date Added or TMDb Rating rule are stored and synced in a list of their own (`tvos.homeSectionsRules.v1`), beside the layout (`tvos.homeSections.v2`).
Versions of Vivid from before the rules write the whole layout back without filters they don't know, which would turn such a row into the whole library on every device.
They never read or change the separate list, so those rows don't appear there, and the rest of the layout keeps its format.
The list also holds each row's place and whether it is hidden.
When an older version reorders Home, a row with rules follows the row it was after.
If an older version turns on a row that takes Home past the limit, a row with rules is hidden before a row that was already showing.
A row that gains its first rule or loses its last moves between the two with a new ID, keeping its place and visibility.
Vivid leaves the list alone if it can't read it.
A layout or list missing from a device, such as after updating from Vivid 1.0.2, is installed from iCloud or the device's own sync record.
It never counts as deleted; only deleting the profile does that.
A rule added in a later version needs another list, for the same reason.
After profile cleanup, Vivid checks for local Home changes again before applying incoming preferences.
A deleted profile awaiting a cleanup retry cannot upload Home changes made during cleanup.
If credential cleanup or saving the preference deletion fails, Vivid keeps the signed-out profile available for retry and does not start a new layout lifetime.
If you delete a profile during an iCloud sync, Vivid checks the deletion again before restoring saved sessions so an older copy cannot bring the profile back.
When removing a server, Vivid removes each profile card as its deletion is saved.
If a later profile fails, the server stays in Settings so you can retry the remaining profiles.
If Delete Profile succeeds but Vivid cannot remove the unused server, you can remove that entry separately in Manage Servers.
Deleting a profile starts a new Home layout lifetime, identified by the deletion time.
The encrypted preference record links the layout to its server and profile so Vivid can reset both layout versions even after an older device removes the account.
The list of rows with rules follows its layout's lifetime, so it is reset too when an older version, which doesn't know about it, deletes the profile.
If household profiles were unavailable during server removal, the next sync checks their layouts against the server deletion time.
When a deletion arrives after a new sign-in, Vivid keeps rows created locally since that sign-in and drops edits to the old layout.
When you sign in again, older devices cannot merge rows or creation counters from before that deletion into the new layout.
Vivid merges saved rows by ID so that a layout change on one device preserves rows added or edited on another.
If two devices edit the same row before syncing, the revision with more edits wins, with a random revision ID breaking ties.
Removing a row takes precedence over edits to it.
To prevent stale copies from restoring rows, each layout keeps a creation counter for each installation that has added a row.
Rows from earlier test builds without counters still use removal IDs.

Home layouts and the lists of rows with rules share a 384 KiB upload budget across profiles, separate from the number of visible rows.
It covers encoded layout values, including hidden rows and removal history.
If an update would exceed the budget, the device keeps the change locally and retries on the next sync.
Within the same profile lifetime, other devices keep the last synced layout until the update fits.
Removing unneeded rows can free space, but hiding them cannot.
Profile deletions still sync, and Vivid never falls back to a layout from before a profile deletion.
Older layouts open with no saved rows.
The results stay in memory and never supply Spotlight.
After a successful Home load, Vivid checks the library list once and runs the enabled rows in sequence.
Each query asks the server to filter and sort the library, then takes up to 20 distinct titles from at most three pages.
Silo supports technical filters such as resolution.
Emby and Jellyfin use their own catalogue filters and cannot sort saved rows by resolution.
Home Sections reports empty results, unavailable libraries, unsupported choices and refresh failures.
A failed request keeps the previous results until the next Home refresh.
An unavailable library or unsupported choice clears the results and keeps the definition.

### Watchlist and Favourites

On iPhone and iPad, Watchlist and Favourites show the cached first page while refreshing and load more titles as you scroll.
A refresh reloads as many titles as you have already scrolled through, so you keep your place.
On Apple TV both lists refresh the same way when you come back from a title, when a tracker plugin's sync changes the Watchlist and when iCloud brings in a change to an Emby or Jellyfin watchlist.
Removing a title from the list with its poster's hold menu takes it off straight away on every device.
If a later page fails, Try Again keeps the titles already shown and retries that page.
Applying a filter still loads all matching titles.
A refresh that fails keeps the titles on screen, with or without a filter.
With a filter on, a refresh the server refuses because the list isn't there or isn't allowed clears them and shows the error; on Apple TV it does that without a filter too.
Emby refusing an account outside its allowed hours clears a filtered list too, and shows the message about when the account can be used.
Changing the filter, server or profile never keeps the earlier titles.

## Search matching

Search finds titles whatever their spacing and punctuation, and with a typo or two, on iPhone, iPad and Apple TV with Silo, Emby and Jellyfin alike: `spiderman` finds Spider-Man, `xmen` finds X-Men, `oceans eleven` finds Ocean's Eleven, `walle` finds WALL·E and `interstelar` finds Interstellar.

### Library index

Vivid first matches the query on the device, against every movie and series in the library index that [Studios & Networks](apple-tv-browsing.md#studios--networks) saves when it reads the library.
The search index in memory holds each title's name, year, type and ID.
Vivid reads the matches' details from the saved library and applies any [refreshed artwork links](apple-tv-browsing.md#studios--networks) for that index.
That read happens for every signed-in account and profile, whether or not the row is shown, and Emby and Jellyfin keep one per native user.
The index ignores case, accents, spacing and punctuation, so a title split anywhere still matches, and "&" matches "and".
A query of five to eight letters and digits can have one typo (a wrong, missing, extra or swapped letter) and a longer one two, measured from the start of a word in the title (`spidrman`).
A query of several words also finds titles holding each word in any order, where each word of five letters or more can have its own typo (`harry poter goblet`).
A word typed without the title's punctuation can run on past it from the start of a word, but not past a space, so `its sunny` finds It's Always Sunny in Philadelphia and `xmen past` finds X-Men: Days of Future Past.
When the words are matched in any order like this, one with a typo has to match within one word of the title.
A four-digit year at the start or end of a query also finds that year's titles matching the rest, so `dune 2021` finds the 2021 Dune and not the 1984 one.
The query is always matched as typed too, and titles that match it that way, even with a typo, come before those found by their year, as Blade Runner 2049 does for `blade runner 2049`.
The year has to be the one the server gives the title.
A single word of three to eight letters is also tried as initials, so `lotr` and `tlotr` find The Lord of the Rings and `got` finds Game of Thrones.
It has to spell the first letters of a whole title, or of a part set off by punctuation such as a colon (`rotk`), and with four letters or more it can stop partway (`gotg`).
Small words such as "the", "of", "de", "la" and "und" can be typed or left out.
Initials are letters only, so a number in the title is left out: `hsm` finds High School Musical 2, and `hsm2` doesn't.
It only checks the title Vivid shows, not original or alternative titles, adds at most the 100 best matches as typed, 100 more by year and 20 by initials, and reads a title's first 64 letters and digits for typos, so a word starting after that only matches without one.

Titles that read as the query show first: the same title, one starting with it, one with a word starting with it, or one with every word.
Titles found by their year show next, or with the weaker matches when the rest of the query has a typo.
The server's results for the query as typed follow, then titles that only contain the query or match it with a typo.
When there are titles found by their year, those weaker matches show before them instead, so a year never moves one down.
Titles found by their initials come after all of those and after the pieces' finds below.
A server card replaces the index's card for the same title where it stands, for current artwork and watched state, and titles are only ever added after those shown, so nothing moves under focus.
If Silo posters from the index have expired, Vivid searches up to three of those titles again after the server has answered and the search has finished, and uses the fresh cards.
If the first server search fails, Search keeps any saved matches, labels them as saved and offers Try Again.
If a later page fails, Try Again below the grid retries that page without clearing earlier results.
The index is as old as the last library read, normally under a day.
A newer title shows when the server matches the query as typed, but while the index matches other titles as typed the pieces below don't run, so until the next read `spiderman` can miss a newly added Spider-Man film.
A removed title can show until the next read.
The index loads when Search opens and is kept for the session; a search before it has loaded, or one it finds nothing for as typed, falls back to the pieces below.
A title found only by its year or initials doesn't stop the pieces, so a newer title that matches as typed still shows.

### Without the index

The server answers the query as typed, and those results come first in the server's order.
Vivid also asks the server for one or two pieces of the query: the first half of its longest word, plus that whole word when the query has more than one.
From those results it adds the titles whose letters and digits, ignoring case and accents, contain the query's, with titles that start with the query first.
Only the first page adds them.
The server gets a query with a year as typed, because Silo reads the year itself and the number can be part of a title.
Emby and Jellyfin only look for it in titles, so Vivid also keeps that year's titles from the pieces' results that match the rest of the query.
When the year is the query's longest word, as in `it 2017`, the rest of the query is one more piece.
Later pages are the server's own, and when one holds a title already shown, the server's card replaces it where it stands.
Until every page has loaded, the result count is the server's total or the number of titles shown, whichever is more.
Emby and Jellyfin send each piece as their own `SearchTerm`, the same as the query.

If no title holding the query has turned up by then, the title may split it before the pieces reach, as X-Men splits `xmen`.
Vivid then tries the longest word with a hyphen after each of its first letters, up to five and short of where the pieces start: `x-men` and `xm-en`, or `toy-story` among three for `toystory`.
Every server finds a title typed with its hyphen, a hyphen in the wrong place matches nothing, and these results are matched and added the same way.
A search that already found a match skips this step.

<table width="100%">
  <thead><tr><th align="left">Server</th><th align="left" width="10000">Why the query alone can miss, and what the pieces find</th></tr></thead>
  <tbody>
    <tr><td>Silo</td><td>Silo matches whole words, the last one by its start, and turns punctuation into spaces, so Spider-Man is "spider man". Its own fuzzy matching only steps in when very few titles match. <code>spide</code> matches the start of "spider".</td></tr>
    <tr><td>Emby</td><td>Emby 4.10 searches a word index that splits titles at punctuation, so <code>spiderman</code> and <code>walle</code> match no word of Spider-Man or WALL·E. <code>spide</code> and <code>wal</code> match the start of "spider" and "wall".</td></tr>
    <tr><td>Jellyfin</td><td>Jellyfin looks for the query inside the title with punctuation turned into spaces (older versions keep the punctuation), so <code>oceans eleven</code> isn't in "ocean s eleven". <code>oce</code> is.</td></tr>
  </tbody>
</table>

> [!NOTE]
> The pieces and the hyphen step don't allow for typos, and they only check the title Vivid shows.
> A single word needs five letters and digits before Vivid sends its start, and a query of several words needs a word of four before Vivid sends that word on its own, so `dune` and `x men` add no pieces.
> The hyphen step needs a word of four.
> A long word split between its sixth letter and its middle, or split twice, isn't found this way.
> The hyphen step only runs when nothing else matched, so a literal match, such as a title called Xmen, stops it finding X-Men too.
> Each piece returns at most 100 titles, so a piece matching much of a large library can miss some.
> A piece that fails adds nothing and leaves the server's own results.

The index's matching is in [LibrarySearchIndex](../iosApp/iosApp/Screens/Search/LibrarySearchIndex.swift), years in [SearchYear](../iosApp/iosApp/Screens/Search/SearchYear.swift), initials in [SearchInitials](../iosApp/iosApp/Screens/Search/SearchInitials.swift), the pieces in [SearchMatching](../iosApp/iosApp/Screens/Search/SearchMatching.swift), the result order in [SearchResultList](../iosApp/iosApp/Screens/Search/SearchResultList.swift) and the flow in [SearchViewModel](../iosApp/iosApp/Screens/Search/SearchPageModel.swift).
`LibrarySearchIndexTests` cover the index's matching and ranking.
`LibrarySearchJoinedWordsTests` cover words that run on past a title's punctuation.
`SearchYearAndInitialsTests` cover years and initials, titles with a number in their name, and where Search shows each.
`SearchPageModelTests` cover the flow with a stand-in catalogue: which answer is shown when queries overlap, the wait while typing, paging, the type filter and failures.
`SearchMatchingTests` cover the pieces, the hyphen splits and the matching, and an Emby and a Jellyfin adapter test each check that a piece goes out as that server's `SearchTerm` and that its results are matched.
On an Emby 4.10.2 library, read-only checks of its search index found no movie or series matching `spiderman` or `walle`, while `spide`, `oce`, `wal` and `ant` reached Spider-Man, Ocean's Eight, WALL·E and Ant-Man, each with under 100 movies and series.
The words of `x-men`, `toy-story`, `he-man` and `harry-potter` found 12 X-Men titles, 7 Toy Story titles, the He-Man series and the Harry Potter films, and `xm-en` found nothing.
Those checks searched the index for the words; a hyphenated search on Emby itself hasn't been tried.
The Silo and Jellyfin rows come from their source code.
In the app on simulators (an iPad Pro 13-inch with a Silo account, and an iPhone 18 Pro with Emby and Jellyfin accounts), the index found `spiderman`, `xmen`, `interstelar` and `harry poter goblet` on all three servers, including where the server itself returned nothing (Emby for all four), and a query the index couldn't match fell back to the pieces and the hyphen step.
Apple TV and physical devices haven't been tried yet.

### Collections, playlists and studios

Typing a name also finds collections, Emby and Jellyfin playlists, and studios and networks with a title in the library, in one row above People on iPhone, iPad and Apple TV.
They're matched on the device, in the lists Home and Library already keep for the active profile, so typing sends nothing extra.
Opening Search reads those lists once if they haven't loaded yet; if they arrive after a search, iPhone and iPad add the row then, and Apple TV shows it at the next letter so nothing moves under focus.
A name matches from the start of a word, with the words in any order and without accents or punctuation, and up to 20 show.
The row is left out when nothing matches, and on Silo it leaves out collections other profiles share.
The matching is in [SearchGroups](../iosApp/iosApp/Screens/Search/SearchGroups.swift) and covered by `SearchGroupsTests`.

### People

Typing a person's name also finds them, on iPhone, iPad and Apple TV with Silo, Emby and Jellyfin alike.
Once something is typed, a People row of the cast and crew whose names match sits above the titles, on the same portrait cards as a title's Cast & Crew rail, and is left out when nobody matches.
It shows for Top Results, Movies and Series alike and holds up to 20 people.
Choosing someone opens their person page, the same page a Cast & Crew card opens, and keeps the search in [Recent searches](#recent-searches) as opening a title does.
The people search runs beside the title search for the same query and never holds up the titles.
An answer for a query or type that has since changed is dropped, and clearing the field clears the row.
The row from the last search stays until the new query's people arrive, as the titles do.
A people search that fails or is refused shows no error: the row is left out and the titles are unaffected.

<table width="100%">
  <thead><tr><th align="left">Server</th><th align="left" width="10000">How people are found</th></tr></thead>
  <tbody>
    <tr><td>Silo</td><td><code>GET /api/v2/catalog/people</code> (<code>listPeople</code>) with <code>q</code>, <code>limit=20</code> and <code>media_scope=video</code>, so only people credited on movies or series the profile can see are listed, exact matches first. Each word typed must start a word of the name, so <code>hanks</code> and <code>tom h</code> find Tom Hanks, with no typos allowed. Its IDs are the ones the person page reads from <code>GET /api/v2/catalog/people/{id}</code>. It goes out like Silo's other optional v2 requests: a server that only speaks v1 isn't asked, a 404 from a server without the route reads as nobody, and a 401 never starts a token refresh.</td></tr>
    <tr><td>Emby</td><td><code>GET /Persons</code> with <code>SearchTerm</code>, <code>UserId</code>, <code>Limit=20</code> and only the primary image, so only people in the libraries the user can see are listed. The IDs are Emby's own numbers, which the person page reads as they are.</td></tr>
    <tr><td>Jellyfin</td><td><code>GET /Persons</code> with <code>SearchTerm</code>, <code>UserId</code>, <code>Limit=20</code> and only the primary image. Jellyfin's person IDs are GUIDs, so each is kept under its numeric route ID in the same bounded dictionary the Cast &amp; Crew rail uses, and the person page and filmography find it there.</td></tr>
  </tbody>
</table>

The library index, the query's pieces and the hyphen step only search titles, so people are matched by the server alone.
The search text goes only to the signed-in server, as the title search's does.

The request is in [VividAPI+PeopleSearch](../iosApp/iosApp/Networking/VividAPI+PeopleSearch.swift), the Emby and Jellyfin routes in [EmbyProvider+People](../iosApp/iosApp/Networking/EmbyProvider+People.swift) and [JellyfinProvider+People](../iosApp/iosApp/Networking/JellyfinProvider+People.swift), and the row in [SearchView](../iosApp/iosApp/Screens/Search/SearchPage.swift).
`PersonSearchTests` cover Silo's reply, the Emby and Jellyfin requests and their mapping, the Jellyfin ID round trip, and that a late or failed people answer never changes the titles or brings back an older query's people.
The row hasn't been checked against live servers or in the app yet.

### Other saved profiles

Below the current profile's results, Search shows a row for each other saved profile on the device that has matches, headed by its picture, name and server nickname (the label Who's watching shows under it), on iPhone, iPad and Apple TV with Silo, Emby and Jellyfin alike.
Each row holds up to 20 titles from that profile's own server, follows the All, Movies and Series choice, and is left out when that profile finds nothing, fails or takes longer than 20 seconds.
Each row shows as soon as its profile answers, after the rows already shown, so a slow server only holds back its own row and a shown row never moves.
Nothing changes for someone with one saved profile.
A profile with a Vivid PIN or a Silo profile PIN, or one that needs signing in again, is never searched.
A Silo kids profile only sees its own results, with no other profiles' rows, and neither does a Silo profile whose details haven't loaded yet; an Emby or Jellyfin account with a parental rating limit, or one that blocks unrated titles, is treated the same way, and so is one whose limit isn't known yet.
The limit comes from the account's own user record, which Vivid reads before each search; only a reported limit is kept, in memory for 30 seconds.

Each profile is searched with its own saved session, straight to its own server, without switching to it.
These searches never touch the current session: they don't go through its sign-in retry, a refreshed access token stays in memory only, and a refused one leaves the profile's row out rather than signing anything out.
They send only the query as typed, as one catalogue request for up to 20 titles, without the image-size keys, which follow the current server.
The on-device library index, the query's pieces and the hyphen step only run for the current profile, so a row only finds what that server matches itself: a typo such as `interstelar`, or `spiderman` on Emby, can find nothing there.
Artwork comes from that profile's server.

Choosing a title in another profile's row switches to that profile, then opens the title there, so playback, progress and watched state go to the server it's on.
Choosing a row's header switches to that profile and runs the same search there.
If the switch doesn't finish, nothing opens, since the same content ID can mean another title on another server.
Search All Profiles in Settings > Profiles, shown once more than one profile is saved, turns the rows off.
It's on until turned off and is kept on the device only.

The searches are in [OtherProfileSearch](../iosApp/iosApp/Screens/Search/OtherProfileSearch.swift), the rows in [OtherProfileSearchRows](../iosApp/iosApp/Screens/Search/OtherProfileSearchRows.swift), the switch in [OtherProfileSwitch](../iosApp/iosApp/Screens/Search/OtherProfileSwitch.swift) and the setting in [OtherProfileSearchSettings](../iosApp/iosApp/Screens/Search/OtherProfileSearchSettings.swift).
`OtherProfileSearchTests` cover which profiles are searched, the requests' credentials and headers, the in-memory refresh, and that the current session is left alone.

### Recent searches

Before anything is typed, Search shows the six most recent searches of the saved profile in use, newest first, on iPhone, iPad and Apple TV with Silo, Emby and Jellyfin alike.
On Apple TV the searches and a bin sit in a row between the keyboard's divider and the Top Results, Movies, Series and Live tabs, with about the same gap above and below.
On iPhone and iPad they sit at the top of the page, where the tabs appear once something is typed.
On iPhone, iPad and the iPhone Duo they wrap onto as many centred lines as they need, and a search too long for one line keeps its start and end with the middle shortened.
On Apple TV a row too wide for the screen scrolls sideways.
Choosing a search fills the field and runs it again with the current tab selected.
A search is kept when it's submitted from the keyboard, or when a title, a person, a request, a live channel or programme, or a title or heading in another profile's row is opened from its results, so the half-typed text in between is never kept.
One that leads to another profile is kept for the profile it was made in, before the switch starts.
Searching again for a kept search moves it to the top, and one that differs only in case or accents replaces the older spelling.
A seventh search pushes out the oldest.
The bin clears all recent searches.
To remove one, touch and hold it (press and hold on Apple TV), then choose Remove from Recent Searches.

Only the text is kept, up to 100 characters, in the app's standard defaults on this device (on Apple TV, for the native tvOS user).
The list isn't synced through iCloud or sent anywhere, though running a saved search again sends it like any other search, and each saved profile only sees its own.
Deleting a saved profile clears its searches on this device and on other devices when they receive the deletion.
When Search opens, it also clears any searches left behind for profiles that are no longer saved.

The list is in [RecentSearches](../iosApp/iosApp/Screens/Search/RecentSearches.swift) and is shown by [SearchView](../iosApp/iosApp/Screens/Search/SearchPage.swift).
`RecentSearchesTests` cover the order, the limit, repeats and that profiles keep their own searches.

## Temporary playback queue

Silo, Emby and Jellyfin use the same [local playback queue](playback/README.md#playback-queue).
It holds selections in memory for the current viewer and sends each start through the provider’s existing playback path.
Adding or rearranging titles makes no changes to server playlists.

## Playlists

On iPhone, iPad and Apple TV, Library has Playlists after Collections on Emby and Jellyfin, with the Collections cards and poster grids (see [App Design](app-design.md) and [Apple TV Browsing](apple-tv-browsing.md#tabs-and-catalogue-pages)).
Playlists lists the server's video playlists, and only Emby and Jellyfin have them.
The playlist items route adds each episode's series title and season and episode numbers as `episodeContext`, which other catalogue answers don't carry.
Library has no watch history list, and the adapters answer no history route.

<table width="100%">
  <thead><tr><th align="left">Server</th><th align="left" width="10000">Playlists</th></tr></thead>
  <tbody>
    <tr><td>Silo</td><td>Silo's only playlists are Audiobookshelf's audiobook ones, so Playlists isn't offered.</td></tr>
    <tr><td>Emby</td><td>Playlists lists the user's playlists whose media type is Video or missing, and a playlist's titles come from <code>/Playlists/{id}/Items</code> in its own order. See <a href="cores/emby.md">Emby</a>.</td></tr>
    <tr><td>Jellyfin</td><td>The same as Emby, through Jellyfin's own <code>/Items</code> and <code>/Playlists/{id}/Items</code>. See <a href="cores/jellyfin.md">Jellyfin</a>.</td></tr>
  </tbody>
</table>

An episode in a playlist shows its series' poster and title with an "S1 E2 · Title" line in the year's place, and opens the episode's page.
Playlists has A–Z and no Filter, and its cards are the Collections cards, A to Z, skipping a leading The, A or An.
A playlist opens on the collection page, 60 titles at a time.
On Apple TV, a later page that fails for any reason other than the server refusing the list, described below, leaves Try Again below the titles, and it isn't asked for again until that's pressed.
Refreshing a collection or playlist, which coming back from a title does too, reads as many titles as you had already scrolled through and keeps the old ones on screen until all of them arrive, then swaps both the titles and the paging in together.
If the refresh fails, the titles stay and later pages carry on from them; if the server answers a refresh or a later page by saying the collection isn't there or isn't allowed, the page clears and shows the error.
Emby refusing an account outside its allowed hours clears the page too, and shows the message about when the account can be used.
Each time Playlists opens it shows the last list it loaded, if any, while it loads the list again.
Everything comes from the signed-in server; nothing new is sent anywhere else or stored beyond the in-memory response cache.

The requests are in [VividAPI+Playlists](../iosApp/iosApp/Networking/VividAPI+Playlists.swift), [EmbyProvider+Playlists](../iosApp/iosApp/Networking/EmbyProvider+Playlists.swift) and [JellyfinProvider+Playlists](../iosApp/iosApp/Networking/JellyfinProvider+Playlists.swift), the iPhone and iPad page tabs in [RecommendationsView](../iosApp/iosApp/Screens/Recommendations/ForYouPage.swift), and the Apple TV sub-tabs in [TVLibraryRootPage](../iosApp/iosApp/tvOS/Screens/Libraries/TVLibraryRootPage.swift).
`LibraryPlaylistsTests` cover the Emby and Jellyfin requests and their mapping, how an episode reads on a poster, and which sub-tabs each server offers.
`KeepListAfterFailedRefreshTests` cover refreshing a collection page and a filtered list: a failure, a refusal, an empty answer, a page asked for at the same time and a change of account.
Playlists haven't been checked against live servers or in the app yet.

## Private iCloud account sync

<table width="100%">
  <thead><tr><th align="left">Where it's kept</th><th align="left" width="10000">What</th></tr></thead>
  <tbody>
    <tr><td>Synced through your private iCloud</td><td>Saved accounts, their server addresses and sign-ins, Vivid PINs, profile order, Home layout, tab bar and poster settings, Emby and Jellyfin watchlists, Live's channels, <a href="#playlists-that-sync">Live TV playlists</a> and favourites, the audio, subtitles and speed remembered for each series, Hide Episode Spoilers and its options, and the Seerr, MDBList and OpenSubtitles connections Vivid manages</td></tr>
    <tr><td>Kept on each device</td><td>Other playback settings, subtitle and download settings, downloads, playlists' channel lists, guides and logos, recent searches, Simkl and Trakt sign-ins, remembered OpenSubtitles choices, Face ID unlock, Direct Connections, and the Detail Pages and Episodes &amp; Extras layouts</td></tr>
    <tr><td>Kept on your media server</td><td>Watched state, resume points and favourites, and on Silo the watchlist too</td></tr>
  </tbody>
</table>

The rest of this section describes the rules in detail.

When iCloud is available, Vivid stores saved server accounts, login sessions and optional Vivid PIN records in an encrypted-values record (`account-vault-v1`) in the user’s private CloudKit database.
Silo household members' cards go in a second record, `account-vault-profiles-v1` (see [Silo household profiles](#silo-household-profiles)); deletion records and shared preferences stay in the first.
When the second record can't be read, sync carries on without it and adds no deletion for a household member saved on the device, because a later sign-in recorded there can't be seen.
If another device has deleted such a member, the whole sync waits until the second record can be read.
The same vault is used on iPhone, iPad and Apple TV.
Sync runs during startup, when the app becomes active, and after account authentication, sign-out, PIN, profile-order or deletion changes.
After server setup (first run, or Other server on the sign-in screen, which Apple TV calls Use another server) or choosing a server from the server list, sync doesn't restore the previously active saved profile over it until a saved profile on that server is active, so leaving Vivid mid-sign-in keeps the sign-in screen and what was typed.
A relaunch still restores the active saved profile.
If iCloud is unavailable or the initial restore fails, Vivid continues using local accounts or opens server setup when none are available.
A new Apple TV [checks iCloud for up to five seconds](#saved-accounts-on-apple-tv-iphone-and-ipad), then opens the server choices when it found no saved profile.
A centred Restore from iCloud button below them opens an optional restore screen; Back remains available during a check or after an error.
Restored accounts open the saved-profile selector.
An iPhone and existing iCloud data are not required to set up an Apple TV.
Vivid tries syncing again later, and still fetches the existing vault before uploading local changes.

Deleting a saved account on mobile or Apple TV writes a dated tombstone, whether the account is currently signed in or signed out.
Every device applies that tombstone before uploading its local accounts, which prevents a stale iPhone, iPad or Apple TV from adding the deleted account back.
The saved server remains when another saved account still references it.
Deletion reaches another device at its next successful iCloud sync; an offline device may retain the card until then.
When sync deletes or signs out the profile in use, or picks the active profile itself, Who's watching shows first by the same rule as a cold launch: when several profiles are saved, or the only one has a Vivid PIN or has to sign in.
A single profile without a PIN opens by itself, except on a [new Apple TV](#saved-accounts-on-apple-tv-iphone-and-ipad) where nobody has chosen it yet.
Deleting a saved profile, on this device or another, also removes what only this device kept for it.
Vivid clears its own MDBList, Simkl and Trakt sync records and the cached answer about which trackers Silo manages for that profile.
Deleting a saved profile leaves the [server's tracker connections](#trackers-a-silo-server-syncs-itself) in place.
Vivid also clears recent searches, the subtitle choices remembered from OpenSubtitles, the settings rows Vivid keeps on the device for its Emby or Jellyfin user, the cached top menu and cards with any change still waiting to be sent, Vivid's on-device interface settings for a Silo profile, what sync last observed for the profile's settings, and the player and download preferences saved for it on this device.
The last five are kept per server and profile, so they stay while another saved card uses the same server and profile.
The player and download preferences are found by the server's main address, so they are removed only while the server is still saved.
Downloaded media, Apple TV's shared skip-marker switch and the settings saved without a profile are not touched.
If an earlier version saved a shared Auto-Play Next Episode choice, Vivid keeps the default of On for the removed profile so it cannot import the old choice again.
Deleting a profile or disconnecting OpenSubtitles clears its remembered selections when the change arrives, even for an inactive profile.
Files can remain on the device if removal fails.
On iPhone and iPad, signing out, deleting the active profile or receiving either change from another device stops that profile's transfers.
Vivid pauses unfinished downloads so they won't restart when you sign back in, and clears episodes still waiting for a free slot on Silo.
If Vivid cannot read or save the download list, it keeps a flag for that server and profile on this device and retries the pause before loading the list.
A profile activated during cleanup gets a fresh download check when the switch finishes.
Files already downloaded stay, and switching profiles still lets running downloads finish.
Removing a server also records a server deletion, so profiles held only on another device are removed when they next sync.
Vivid resets the saved Home layouts for deleted profiles found only in the vault before dropping their account records.
Only entering credentials again after the deletion can deliberately restore that same server/user identity.
A sign-in made while a sync is already running is kept: that sync skips the newly added account, and the next sync retires the deletion.
Removing the app does not delete the private CloudKit vault or accounts from the user’s other devices; it removes data held by that installation.

Between two copies of a saved profile, the one changed most recently wins.
Saving the live session counts as a change only when the profile or its stored session differs, or after a new sign-in, so opening Vivid or Settings on another device doesn't make an unchanged copy look newer.
The Vivid PIN, including its removal, and the server name each carry the date they were last edited, so a device with a newer session but an older PIN or name can't undo a change made elsewhere.
A copy from an older Vivid build has neither date, so there the most recently changed copy still wins as a whole, PIN and server name included.
A PIN or name saved by an older build has no known edit, only the date its profile last changed.
An edit made after that date wins over it, and otherwise the most recently changed copy wins.
Sending only a newer PIN or name to iCloud leaves the rest of the profile no newer than it was, so a change waiting on another device, such as a sign-out, still counts as later.
Vivid keeps these dates in the app's defaults on each device and beside the profile in iCloud.

When a sync leaves the saved profiles, their order, modification dates and active profile unchanged, Vivid skips rewriting them and notifying Top Shelf or widgets.
The encrypted private iCloud vault syncs saved accounts, their servers' [extra addresses](#extra-server-addresses), sessions, optional Vivid PINs, profile order, shared browsing/navigation/metadata preferences, saved Home row names, libraries, filters and sort orders, Home layout and row revision IDs, creation counters, [Emby and Jellyfin watchlists](#emby-and-jellyfin-watchlists), [Live's channels](#live-channels) and the Seerr, MDBList and OpenSubtitles credentials Vivid manages.
Silo keeps its own tracker connections on the server, outside Vivid's vault.
Shared preferences and connections belong to the matching server account and viewing profile, not to every account using the same Apple iCloud login.
Download preferences are not synced.
The six Downloads settings (Wi-Fi only, episodes to keep, delete watched episodes, storage limit, keep watched downloads and the Downloads sort order) are saved in the device's defaults, per profile, by `DownloadSettings`.
The settings contract's three `downloads.*` keys are a separate, client-local set that servers don't store and no Vivid control writes, so they stay at their defaults and no row for them reaches the vault.
The shared-settings capture still asks for them with the other non-playback keys, and would save a stored row if a server ever returned one.
The shared preferences include the order of the Library tab's row of libraries, saved per server and profile and synced the same way as Home sections.
Another device picks a new order up on its next launch or when the app returns to the foreground, not live; the last change wins, and a library added later appears at the end.
Syncing that order between devices has not been tested.
The Calendar's Trending filter syncs per server and profile, while the lists stay on the device.
Before fetching iCloud records, Vivid notes each filter's local edit count.
It captures the preferences again after each fetch, keeping the original counts through save conflicts.
After applying account changes, Vivid reads each remaining filter again before merging.
A different value since the latest capture or a changed count since the first gives the local filter a fresh timestamp, even if the viewer changed it back.
Every other synced default is read again at the same point, so one changed or reset while the sync waited is dated then and isn't replaced by another device's value.
A change that ends on the value the sync first read can't be told from no change, except for the Trending filter, which counts its edits.
The Tab Bar switches (Downloads, Calendar and swapping Search with Profile) and the Live switch in Settings > Live are saved in the standard defaults only, so sync reads that copy first and brings the App Group copy back in step.
The top menu and card presentation are kept per kind of device: iPhone, iPad and Apple TV each have their own vault entry, named with the device family.
The entry older builds shared between every kind of device is read once, to seed a family that has no entry yet and no different menu of its own, and is never written again.
A difference from an older build's last observation doesn't count as a new edit, as that build may have read a device override.
A device's own override of the menu or cards stays on that device: it isn't uploaded as the family's value, and a value from the vault never replaces it.
A menu or card change is marked when it is saved, so it is dated as an edit even on a profile whose settings this device hasn't read before.
If a save finishes while sync is reading settings, Vivid skips the affected row and keeps the edit marked for the next read.
On Silo the menu and cards are read apart from the server's settings, so they still sync while the Silo server is unreachable or answers with an error.
A preference that arrives before its saved profile does (for example while the household record can't be read) stays in the vault and out of the device's own ledger until the profile is saved here, then it is applied.
It is never read as deleted in between.
A device that holds only some of the saved profiles keeps the others' places, even when moving a newly added profile.
A device with no saved profiles leaves the order for older builds and the order that includes household members untouched during capture.
When a profile is deleted, Vivid removes it from the winning order without changing the date of the last move.
Vivid records connections and disconnections for Seerr, MDBList and OpenSubtitles in the vault.
It also removes its own MDBList key from the vault when it finds that Silo has connected MDBList for the same profile.
A connection Keychain can't return is never taken as a disconnect, and connecting or disconnecting does nothing when the current value can't be read first.
Within one sync, a plugin credential that isn't in Vivid's shared Keychain group is looked for in the places older versions used only until one complete search finds nothing.
Every later read in that sync still checks the shared group, so a connection saved part way through is seen, and a search that fails is made again.
When iCloud holds a disconnect, that sync searches the older places again, so a copy that turned up there can't bring the connection back.
The next sync searches the older places again.
If Keychain accepts a Seerr login but refuses both the sync record and the attempt to undo the save, Vivid marks that login for deletion.
It keeps the rejected login out of both Seerr and iCloud, and can restore the previous connection from the sync record.
A saved profile is left out of a sync's upload while its session or PIN can't be read, its session can't be decoded, or it counts as signed in or PIN-protected with nothing stored, so iCloud keeps its copy and other devices keep their session and PIN.
The next sync tries again.
Vivid builds each upload from the same checked session and PIN reads, including PINs saved before the profile had a PIN flag.
A new sign-in still protects a profile from an older deletion until the main or household record holds that sign-in date or a later one.
When a profile is deleted, signed out or loses its PIN on another device and Keychain refuses to delete the session or PIN here, Vivid stops using the item and retries the deletion at the next launch or sync.
The same applies to a Simkl or Trakt sign-in that can't be deleted with its profile.
Vivid records the item's Keychain name in the app's defaults and, if it can read the value, a SHA-256 digest of that value.
If the value is unreadable, Vivid records a random deletion ID instead of a digest.
A replacement saved in Keychain carries that ID, so an interrupted save cannot make the next retry delete the replacement.
Saving a new sign-in or PIN under the same name cancels the pending deletion, even when Vivid couldn't read the old value.
A second Silo account has its own settings; an Emby account does not inherit a Silo account’s keys or settings.
Plugin reads and edits pause while the active server/profile does not match the selected saved account.
Unowned legacy global TMDb credentials and TV layout choices are not copied into a newly selected account.
[Series choices and the spoiler options](#playback-choices-that-sync) sync in a record of their own, and so do [Live TV playlists](#playlists-that-sync); other playback and subtitle preferences, downloaded media and metadata/artwork caches remain device-local.
Watched and resume state continues to sync through the selected media server’s own API.
[Home refresh](#home-refresh) reads that server state independently of private iCloud account sync.

### Playback choices that sync

The audio, subtitles and speed remembered for a series, and Hide Episode Spoilers with What to Hide, Hide Episode Titles Too and Hide on Home Too, follow a saved profile to its other devices through private iCloud.
Quality, downloads, audio hardware, delays, brightness and subtitle style stay on each device.
They're in an encrypted record of their own, `playback-choices-v1`, with the record type the saved accounts use.
`ChoicesCloudSync` never reads or writes the saved accounts' records, and nothing about signing in waits for it or fails with it.
It first runs once the saved accounts have synced, then after each of their syncs, unless it has read the record within 15 seconds and there's nothing new, and two seconds after a choice is changed.
A profile removed on another device goes from this one, with its older choices, when the saved accounts next sync, so a choice changed here just before that can still go up.
Earlier Vivid versions don't read the record, so they can't change or remove what's in it.
An entry a later version wrote is kept as it came, and a record this version can't read is never written over.
When iCloud is full, signed out or can't be reached, the choices stay as they are on the device and go up at the next chance.
When the iCloud account changes, nothing is read or saved until the saved accounts have synced with the new one.
Another iCloud account gets what this device has, and gives it only what belongs to profiles saved here.

Each choice carries the time it was last changed, so changes made on two devices both arrive and the later change to the same choice wins.
Forgetting a choice is recorded like any other change, so an older copy on another device can't bring it back, and Reset Playback Settings records one reset for every series' speed and counts as a change to every spoiler option.
Choosing Remember for this series, a speed or Reset to defaults counts as a change even when the choice was that already, because another device may have changed it since.
The player settings save every default as they load, so a saved value alone doesn't count as a choice: Vivid compares it with what sync last saw and dates only what has changed since.
While Vivid is open, a change to the spoiler options is dated as it's made, not when sync next looks.
The first time, hiding that is on, the options used with it and options that aren't the usual ones count, without a date.
If two devices disagree then, the one that hides more wins, and if one hides images and the other descriptions, both are hidden.
Changes made before this version is first opened have no date, so a dated change from another device wins over them.
A choice changed after going back to an earlier version is dated when this one opens again.
If every speed has gone by then they're kept, because versions from before speeds were remembered drop them all as they save anything.
If every choice of a profile has gone by then, Vivid takes them from iCloud again rather than forgetting them on the other devices.
A choice that arrives during a video doesn't change it: the title on screen keeps what was remembered for its series when it opened, even if it reloads, and the next episode follows the new choice.

Each profile sends up to 16 KB of series choices, the most recently changed first; older ones stay on the devices that have them.
The entry keeps the place of the newest one left out, which only moves forward, and no device sends anything older than that, so a removal that was left out isn't undone and two full devices don't keep replacing each other's.
A device that missed such a removal keeps its own copy of that choice.
A choice longer than 1 KB stays on its device.
Deleting a saved profile clears its choices from the record, and nothing older comes back if the profile signs in again; choices made since the deletion stay.
That works for a deletion made by an earlier version too, because it's read from the saved accounts, unless the profile was also signed in to again before a device on this version synced.
Once the saved accounts have synced, a deletion waits on the device until a save of this record has used it.
Before that it's only kept while Vivid is open, so if a sync saved one of the two account records and Vivid then closed, and the profile was already signed in to again, old choices can come back.
Vivid compares the iCloud account with the one this device last synced choices with, and if they differ, a deletion made here that the new account hasn't heard of is left out.
Vivid can't ask iCloud whose account it is while offline, so there are two cases it can't tell apart.
Until this device has synced choices once, a deletion counts for the first account it syncs with.
If the device was moved to another iCloud account and back, and Vivid never synced choices in between, a deletion made in the other account counts for this one, where it can clear older choices if the profile is signed in to again before the next sync.
On another device that still has the profile, its older series choices go when it next syncs and its spoiler options stay as they are.
Two saved profiles for the same viewer on one server share the spoiler options, which stay until both are deleted.
What's left of a deleted profile's choices is when it was deleted, under a one-way hash of its server and user.

`SyncedChoicesTests` cover the merging, the size limit and going back to an earlier version, and `ChoicesCloudSyncTests` cover two devices syncing through one record kept in memory, saving at the same time, iCloud failing, another iCloud account, a record from a later version and a deleted profile.
Syncing between two real devices hasn't been tested.

### Playlists that sync

[Live TV playlists](#live-tv-playlists) and Live's favourites follow a server and profile to the viewer's other devices through private iCloud.
They're in an encrypted record of their own, `live-playlists-v1`, with the record type the saved accounts use.
[LivePlaylistCloudSync](../iosApp/iosApp/Live/Playlists/LivePlaylistCloudSync.swift) never reads or writes the saved accounts' records, the playback choices' or Live's own channels, and none of them wait for it or fail with it.
Vivid before 1.50 doesn't read the record, and 1.50 reads everything in it but what's hidden, pinned, moved or renamed (see Earlier versions below).

| Syncs | Stays on each device |
|---|---|
| Each playlist's name, address, username and password | Channel lists |
| Its category sort, Auto Refresh and External EPG address | The EPG and any External EPG |
| Who it [records](#recording-on-a-dispatcharr-server) as, and the key | How far each recording was watched, and that a server no longer takes the key |
| Its hidden and pinned categories, its hidden channels, the viewer's own category order, their names for categories and channels, and the order of the playlists | Which category is open |
| Favourites of both kinds, with their order, chosen sort, when each was added, and the names of a playlist's channels | Logos, and when each playlist was refreshed |
| The viewer's groups, with their names, their order and the channels in them | Which playlists are closed in the sidebar |

- **When.** After each sync of the saved accounts, unless it has read the record within 15 seconds and there's nothing new, two seconds after a change, or as Vivid is left if that's sooner, and when Live is turned on.
  What's sent as Vivid is left depends on iCloud and on the time the system gives, and goes up the next time Vivid opens if it didn't get there.
  It's also read as Live opens, once a minute while Live is on screen and as a playlist's page opens in Settings.
  None of these reads it again within 15 seconds of the last time, though a change made here, another profile or a save that has to be tried again can.
  Someone with no playlist has it read at most every five minutes, or sooner when a saved profile was added or removed, and never with Live off unless this device has synced playlists before.
  Deleting a saved profile is the exception: the record is read then to clear that profile's playlists from it, and with Live off nothing comes back from it.
  There's no push, so another device takes a change when Vivid next reads the record there.
- **Merging.** Each part of a playlist and each favourite carries the time it was changed, and the later change wins.
  Playlists added on two devices are both kept.
  Two with the same address and username become one, with both sets of favourites.
- **Hidden categories and channels.** Hiding or showing every category is one choice, and each category or channel changed by itself has its own.
  After every category is hidden at once, ones the service adds later stay hidden too.
  The later choice wins, so what two devices hide apart is all kept, up to the limits below, and the later category order wins whole.
  A category hidden on another device while it's open here stays until the viewer leaves it.
  Each pinned category carries its place among them all, so what two devices pin apart is kept in the same way, and a pinned category is never hidden.
  Hidden channels stay in Favourites, and hiding goes by the service's IDs, so a channel that's renamed stays hidden.
  When a playlist is signed in to another account, only choices whose ID still has the same name are kept.
  Hide All is kept too, unless every category that had been shown or pinned is gone.
  What another device hides or pins on the old account before it hears of the new one isn't taken.
- **Names.** A name the viewer gives a category or channel goes by the service's ID, with the time it was given, and the later one wins for each by itself.
  The playlist's own names are kept as they are, because hiding, pinning, guides, events and favourites go by them.
  Going back to the playlist's name is remembered for a year, so another device doesn't bring the old one back.
  A name stays when the playlist renames the category or channel, and comes back with one that had gone.
  Signed in to another account, only names whose ID still has the same playlist name are kept; a channel that carries an event is told by its short name, without the event.
- **Groups.** A group's name, each channel in it and the order of the groups each carry the time they were changed, and the later change wins, so channels two devices add to one group are all kept.
  A deleted group stays deleted unless it was renamed on another device after that.
  A channel's place in a group goes by when it was added.
- **Earlier versions.** Vivid 1.50 and earlier would drop these choices from a playlist as they save it, so they're in an entry of their own in the same record, which those versions keep as it came.
  Those versions show every category and channel, and Playlist Order in place of the viewer's own order.
  Vivid 1.51 reads that entry and would drop the names from it, so the names are in a third entry, which 1.50 and 1.51 both keep as it came.
  Groups are in a fourth entry for the same reason, which earlier versions keep and don't show.
  How a playlist records is in a fifth, with the account it was connected on, so a key never follows a playlist that's signed in to another one.
  They show the playlist's own names, and Reset Sidebar on 1.51 leaves the viewer's names as they are.
  A playlist that Vivid 1.51 or earlier signs in to another account loses its names, as nothing there checks them against the new one.
- **Passwords.** One that arrives goes into the device's own Keychain.
  If the Keychain refuses it, it's tried again, and a password that can't be read just now is never taken for a removal.
- **Removals.** A removal wins over anything older and is remembered for a year, with nothing left but its ID and when it went.
  For a playlist that was added again, or joined with another copy of itself, the time stays in the record for longer.
  A playlist that's playing stays until the viewer leaves its channel.
  One that was signed in to another account elsewhere waits in the same way before it changes here.
- **Deleted profiles.** Deleting a saved profile clears its playlists from the record, once no other saved profile shares them.
  What's left is when that was, under one-way hashes that stand for the profile.
- **iCloud accounts.** Signing out of iCloud or switching to another account never takes a playlist off the device.
  Another account gets what this device has, logins included, and gives it that account's playlists.
- **Limits.** A record over 700 KB isn't sent, so changes stay on the device that made them.
  Groups, hidden and pinned categories, hidden channels, orders and the viewer's names are left out first, so they never hold up a login or a favourite.
  Up to 1,000 channels can be hidden one by one for each server and profile, over all its playlists.
  The same goes for 1,000 categories chosen one by one, and for how much room their IDs and order take up; Hide All takes none.
  Up to 100 categories can be pinned, over all its playlists, and then Pin Category isn't offered.
  Up to 30 groups with 1,000 channels between them can be made for each server and profile.
  When two devices make more than that between them, every device keeps the groups made first and the channels added first, and the rest wait in the record until there's room.
  Up to 500 categories and 500 channels can be renamed, each kind within 48 KB, over all its playlists.
  With no more room, choosing Rename Channel or Rename Category says so before anything is typed, and one that's already renamed can still be changed, to anything that fits.
  One more than there's room for isn't hidden, rather than showing something hidden before, and Vivid says there's no room.
  A playlist's own order holds up to 2,000 categories, and all the orders together 96 KB; any past that follow in the playlist's order, and a move that can't be kept isn't made.
  When two devices' other choices come to more than a limit together, the latest ones stay.
  What's hidden and renamed is only sent while the record has 200 KB to spare, because Vivid 1.50 and earlier can't leave it out to make room for a favourite or a login.
  A record this version can't read is never written over, and an entry a later version wrote is kept as it came.

A simulator never uses iCloud for this.
`LivePlaylistCloudSyncTests` cover two devices syncing through one record kept in memory, the merging in both orders, removals, a refusing Keychain, another iCloud account, a damaged record and a deleted profile.
`LiveSidebarChoicesTests` cover what's hidden and its order: how earlier versions keep it, merging, the limits, another account, and that each list and its row lookup agree.
`LiveNamesTests` cover the viewer's names: that the playlist's own are untouched, events under a renamed channel, another account, the limits and how earlier versions keep them.
On 1 January 2027 the code Vivid 1.50 and 1.51 shipped with was also run over a record with names in it, and both kept every one while saving changes of their own.
blurbery has used it between an iPhone Duo and an Apple TV, where it works.

### Choose for me

The Library picker uses the active profile's movie and series catalogue on Silo, Emby and Jellyfin.
It applies the existing provider filters for genre, watched status, Watchlist and Favourites.
Library limits it to one film or series library, offered when there are two or more, and Content Rating to one of the ratings the server reports for it.
What you've saved and watched in every library still shapes the suggestions.
Silo handles Original Language through its catalogue rules.
For Emby and Jellyfin, Vivid checks the original language returned on catalogue rows or details.
If the titles read so far have no original-language data, the menu offers Audio Language instead and checks the selected file's tracks.
This can include dubbed films and leaves playback preferences alone.
An active filter keeps its meaning as more pages load and skips titles with no matching language information.
A reported count lets it start at a random page weighted by the number of titles on that page.
Without a count it samples nearby pages and can continue through the rest of the catalogue.
With an exact count, the picker alternates between opposite halves of the catalogue in release date order.
It draws from several pages, checking up to four batches (five if the pool lacks variety) and eight candidate details per tap, with fewer candidates when a series needs episode lookups.
Once per picker session it samples up to 16 titles each from the active profile’s Watchlist, Favourites and watched titles.
Each sample takes one or two catalogue requests and uses the server’s watched flag, without assuming a viewing date.
These optional requests run alongside catalogue paging.
Library and Unwatched favour discoveries outside those lists, using shared genres, studios, networks and ratings to rank the available titles.
Choosing Watchlist or Favourites explicitly keeps the selection within that list.
A genre combination from one saved title carries more weight than a single genre from watched titles.
The picker recognises shared studios and networks using Vivid’s existing brand catalogue.
It groups similar titles so a numbered series gets one chance in each draw and spaces out recent groups when alternatives exist.
It remembers the last 12 title IDs and five title groups in memory across openings for the same signed-in profile.
If the lists are empty or unavailable, it can still use movie metadata and any user state on the catalogue rows.
Not interested stores hashes of title IDs and title groups on this device for the current account and profile.
It hides the movie or series and favours other groups until Reset hidden titles clears that feedback.
Neither action changes watched status or saved lists.
A Silo catalogue row marked `matched` can have a blank status on its detail page.
The picker checks that the movie has a selectable file before offering it.
For movies a time limit requires known catalogue minutes and a matching file duration in seconds.
For a series the picker checks the next regular episode and uses its selected file for the time limit and audio language.
It reads the seasons, when the episodes were watched, up to two episode pages to carry on after the last one watched and the selected episode detail, skipping completed episodes and specials.
Without clear dates it looks through up to two more episode pages instead, and leaves out a series with a gap before its next episode.
A resume position on a completed episode does not make it eligible again.
Only regular episodes count towards season completion, and a page of specials alone cannot establish completion.
Save for Later and Not interested act on the series.
Studio and Network use Vivid’s supported names, aliases and prefixes.
The picker reads Silo’s filter values and the tags on catalogue pages, including network names in Emby and Jellyfin studio tags.
It reuses brand matches already in memory for the current server and profile without contacting TMDb or rebuilding the library index.
Only titles returned by the active profile’s catalogue can become suggestions.
With a cold cache the menus can grow as further pages supply matching tags.
Try Again keeps the current page and previously tried titles after a network error.
If filter options fail to load, returning to the picker, Another or Try Again retries that request independently.
The suggestion stays usable while those options load.
A change of profile or PIN proof closes the picker.
Save for Later uses the same Watchlist write and configured sync as other Library actions.
The picker makes no requests on Home and uses no external recommendation service.

### Emby and Jellyfin watchlists

Emby and Jellyfin have no watchlist of their own, so Vivid keeps one per server and user on the device.
The same vault syncs it between the person's iPhone, iPad and Apple TV, with or without MDBList, Simkl or Trakt.
Silo keeps its watchlist on the server, so nothing here applies to it.

Each watchlist is one vault entry, named `watchlist|` plus the Base64 of the provider's storage prefix (provider, server ID and user ID).
Its value maps each item ID to the time it last changed, in milliseconds: positive when it was added, negative when it was removed.
Unlike other entries, which take the newer value whole, two copies merge item by item: the later change to an item wins, and a removal wins a tie.
An add on one device and a removal on another therefore both survive.
A missing item is never read as a removal; only a dated removal takes a title off another device.
A list from a version before this has no dates, so its items take the oldest possible time: they join the other devices' lists, and any dated removal beats them.

Every add and removal goes through [ProviderWatchlistStore](../iosApp/iosApp/Networking/ProviderWatchlistStore.swift), whoever makes it: the person, MDBList, Simkl or Trakt sync, or the vault.
A removal MDBList, Simkl or Trakt makes is dated like any other, so the vault carries it and an older copy on another device can't bring the title back while the removal is kept.
When MDBList, Simkl or Trakt still lists a title that was removed in Vivid and this device has no record of it for that service, the title is left alone on both sides and isn't added back.
That holds at every sync, not only the first, until the title is back on Vivid's watchlist or its removal is no longer kept.
A title Simkl couldn't match when it was looked up keeps a record only until the first sync after it leaves Vivid's watchlist.
If Simkl matches it in that one sync and still plans it, it follows Simkl's usual rules and is added back; from the next sync on it is left alone like any other removed title.
Before MDBList, Simkl or Trakt compares watchlists on Emby or Jellyfin, Vivid runs an iCloud sync, so a title removed on another device isn't read as still wanted and sent back, and a title another device already sent isn't sent twice.
A device that is offline from iCloud can still miss a removal until its next sync; MDBList, Simkl and Trakt then treat its copy as they would any device's.
When the vault changes a list, Vivid clears the cached watchlist and item states, and an open Watchlist reloads on iPhone, iPad and Apple TV.
A title taken off and added again on another device reloads it too, because its place changes.

The entry holds at most 400 titles (newest first) and 200 removals, and drops removals after a year.
A title left out stays on the device that has it.
At those limits an entry is under 48 KB in the vault, even with Jellyfin's 32-character IDs.
An entry is dated by its list's latest change, not by when it was captured.
Deleting a saved profile removes its watchlist from the device and writes an empty entry, which removes it from the person's other devices when they next sync, like the profile's other preferences.
A list that changed after the profile was removed is kept and sent instead, judged against when the profile was removed and not when this device heard of it; one nobody has changed since is removed, including a list from before changes were dated.
`ProviderWatchlistSyncTests` cover the merge, the limits, undated lists, profile removal and the MDBList and Simkl rules above, on iPhone and Apple TV.
This hasn't been checked between two physical devices on one Apple Account.

#### Long watchlists

Vivid reads a watchlist from Emby or Jellyfin by sending its item IDs in the address of an item query.
[LongIDListRequest](../iosApp/iosApp/Networking/LongIDListRequest.swift) sends a list that fits in one request line of 8,192 bytes as it is.
That is Kestrel's and nginx's default limit, and about 240 Jellyfin IDs or 1,000 Emby ones, depending on the filters and any base path.
A longer list, or one a proxy refuses with 414, is read in batches of about 4,096 bytes, at most three at a time, each with the same filters.
A search can't be read that way, because the server orders it by how well each title matches, so it reports as unsupported.
Vivid then removes repeats, sorts the titles and pages them on the device, so the pages and the total match what one request would give.
If any batch fails, or returns fewer titles than it counted, the whole read fails, because tracker sync takes a missing title as removed.

Titles with the same sort value stay in the order the server sent them.
Vivid compares sort names the way that best matches the order inside the batches: exactly, ignoring case, or by number and without accents.
Jellyfin compares them exactly; Emby doesn't document its rule.
The same check decides whether a title without a release date sorts by its year, as it does from Jellyfin 10.11.
Emby's items don't include the dates of a series' newest episode, so a batched Emby watchlist reports Date Last Episode Released and Date Last Episode Added as unsupported instead of showing a wrong order.
Jellyfin lists copies of one title as one when they share a request, so copies saved separately can both appear when they fall in different batches.

Later pages reuse the merged list for up to a minute, only for the same sign-in, address, filters, sort and watchlist.
The first page always reads the server again.
If titles have left the server since the Watchlist's order was read, Vivid reads it again and carries on after the titles already shown.
`LongWatchlistTests` compare both servers' batched pages with one full list, on iPhone and Apple TV, using a simulated server.
This hasn't been checked against a live server or proxy.

The implementation lives in <a href="../iosApp/iosApp/tvOS/Profiles/TVSavedAccountStore.swift">TVSavedAccountStore</a> and <a href="../iosApp/iosApp/tvOS/Profiles/TVSavedAccountViews.swift">TVSavedAccountViews</a>.
On mobile, the account cards are in `PhoneProfileCards.swift` and the editor is in `PhoneAccountEditor.swift`, using the same store.
`TVSavedAccountStoreTests` cover the store's saving and loading, PINs, the launch and return rules, Silo household members, two devices changing one profile and the iCloud import, deletion and restore rules, with storage and services of the test's own.
`CloudSyncKeychainReadTests` count the Keychain reads one sync makes for a profile, and check that new, unreadable and older items are still handled.
Servers remains a separate Settings category for registered connections.
Mobile Sign Out is in the account editor, not Servers.
Saved Emby sessions additionally preserve the native user ID; the Emby adapter implements its API translation.
Saved-account storage alone does not establish provider compatibility.

The Watchlist page asks for its own order, newest first, which only Vivid knows.
[WatchlistOrderRequest](../iosApp/iosApp/Networking/WatchlistOrderRequest.swift) puts a list that fits one page in order on the device; for a longer one it reads the IDs first, then each page's titles, and keeps that order for up to a minute.
Tracker sync reads the list without it, in the server's order.

### Live channels

Live turns a collection or playlist, a whole series, a studio or network, or a person into a channel that runs by the clock.
The tab is off by default; turn it on in Settings > Live.
Nothing below happens until its page is opened or Add to Live is used, except that while the tab is on, Vivid already saves the watched marks made anywhere in it.
Turning the tab off again stops all of it at once, reads under way included: Live asks the server for nothing, whatever is watched or synced meanwhile, and catches up when its page is next opened.

#### What syncs

Each server and profile has one list of channels, saved in the device's defaults as `vivid.liveChannels.v1.<server>.<profile>` and carried by the same vault.
For each channel it holds what it plays, its name and options, a seed for its shuffle, and where it stood when its titles or order last changed.
That includes the ID and times of the title that was on then, so it plays to its end on every device and after a restart.
It never holds a timetable or any title details.

Two copies merge channel by channel in [LiveChannelsDocument](../iosApp/iosApp/Live/LiveChannelsDocument.swift).
The later edit to a channel wins, a removal wins a tie, and the order of the whole list follows its later change.
A channel's place merges by its own date, so working it out again after new titles arrive never undoes a name given on another device.
Removals are remembered for a year.
Live shows ten channels at most; a merge can leave more, which are kept and move up as others are removed.
Deleting a saved profile removes its channels and its cached line-ups.
The list left behind holds only the time that happened, and it stays with any channels added after signing in again, so a device that was away can't bring the old ones back.
A channel removed on another device takes its cached line-up with it here.
A list missing from this device is installed from the vault, never read as cleared.

#### What's on

No timetable is saved anywhere.
[LiveTimeline](../iosApp/iosApp/Live/LiveTimeline.swift) works out what's on at any moment from the clock, the channel's seed and place, and its titles' lengths, so a channel keeps running whether or not Vivid is open.
Devices that see the same library and the same synced channel show the same titles at the same times.

- A channel plays in rounds.
  Each round has every film once and the next episode of each series, in an order made from the seed and the round's number, and nothing plays twice running while there's something else.
- A series goes through every episode of every season before it begins again.
  A channel made from one series plays all of its episodes each round, in order or in a new shuffle.
- When titles come or go, what's on plays to its end and the round carries on from the same point, with each series at its next episode.
  A new title comes round in its turn, so later titles can move by its length.
- A source with more than 24 series is split into sets of about 10 and never more than 12, which take turns of at least two days.
  Each set keeps its own time and carries on where its last turn ended, so every series airs and at most two sets are read at once.
  Where Unwatched Only leaves sets with nothing to play, no more than 24 series are read in one go, and the search goes on half a minute later.
  Turns hand over where the end of one title and the start of another are closest, or after six hours or so when titles are too long for that, so the first title of a turn can lose a few minutes of its slot, and a few titles from the end of a set's last turn can air again at the start of its next.
- A title that won't play is left out for a day on that device only, and another from the same round, close to its length, takes its place.

A title's length comes from the list it was read from.
Emby and Jellyfin give the file's own length to the second.
Silo gives whole minutes from the title's metadata, so a file can run longer or shorter than its slot.
A title that plays to its end isn't cut or padded for that; the next one follows it from the beginning.

#### What it reads

Requests are pinned to the server, sign-in and profile they began under, and Live has at most four in flight.

| What | Silo | Emby and Jellyfin |
|---|---|---|
| Titles of a collection, playlist or person | The catalogue, 200 a page, until the server says there are no more | The same |
| Titles of a studio or network | Home's studio index on the device | The same |
| Episodes of a series | One request a season. Later reads skip a season that's all watched or all unwatched with the same counts, for up to seven days | One request for the whole series |
| Logos the list leaves out | The title's own page, once a week, for titles the guide shows | Studios only |

A line-up is read again once a day, or every two hours with Unwatched Only on, sooner when Silo's signed artwork links are about to expire, and when another device has moved the channel for titles this one hasn't seen.
Home's studio index is read only once a day, so while Live is on Vivid keeps the watched marks made in it in Caches on the device, and a studio's channel goes by whichever is newer.
Marks three days old or more are cleared when the next one is saved.
A failed read keeps the saved line-up and tries again after five minutes.
While Live's page is up every channel is checked once a minute, on the device, for whether it's time to read it again.
Line-ups are kept compressed in the device's caches, apart for each server and profile, and are read again if the system clears them.
A collection's tile in the picker reads its first six titles once, as it comes into view, for its stacked posters.
On Apple TV the same read says what's in it above the tiles, with the first title's background behind the words; a series, a studio and the people offered first bring theirs with the list, so no tile asks for anything more.
The running time shows only when every title's length came with that read.
The picker's TV series open with the viewer's own: what they're watching, then what they've watched, their favourites and their watchlist.
Well-known series follow, and then the whole library A to Z, a page at a time, without repeating any.
Its people, before anything is typed, are the leads of up to 24 titles taken from the same lists in turn, with a few well-known titles after them.
People without a photo are left out, and so are unscripted well-known titles, but never one the viewer watches.
The order stays as it is while the picker is open and is worked out again after an hour, or a day for people.

| What the picker opens on | Silo | Emby and Jellyfin |
|---|---|---|
| Watching | Home's Continue Watching and Next Up rows, if they're loaded; no request | The same |
| Watched | `GET /api/v2/history`, the last 100; none on a server without v2's list | `Items` with `Filters=IsPlayed`, `SortBy=DatePlayed`, the last 100 films and episodes |
| Favourites | The catalogue with `source=favorites`, 60 | `Items` with `Filters=IsFavorite`, 60 |
| Watchlist | The catalogue with `source=watchlist`, 60 | The one Vivid keeps, and no request when it's empty |
| Well known | The server's trending and most watched rows on Home, then TMDb's trending and popular titles in Home's studio index | Home's studio index |
| Best rated films, for people only, when nothing above is well known | One request | One request |
| Casts | The title's own page, unless it's been opened already | The same |

A list that fails, or takes longer than four seconds, is left out.
No provider says how many people voted for a rating, or with a cast how many of the library's titles each person is in, so neither is used.

Unwatched Only leaves out what the server says is watched, and follows marks made in Vivid straight away once Live's page has been opened.
A mark counts only for the server and profile it was made under.

This has been checked with automated tests against stand-in servers only, not against a live Silo, Emby or Jellyfin server.

### Live TV playlists

A viewer can add Xtream playlists in Settings > Live, and their live channels join the Live tab beside Vivid's own.
It's optional, Vivid supplies no playlists or channels, and it works the same whichever kind of server the profile is on.
Playlists belong to one server and profile, and nothing about them goes to the media server.
Vivid connects from the device straight to the service, with no server of its own in between.
The page is described in [Apple TV Browsing](apple-tv-browsing.md#playlists-on-live), and playing a channel in [Live TV's own player](cores/vivid.md#live-tvs-own-player).

#### What it asks for

[XtreamClient](../iosApp/iosApp/Live/Playlists/XtreamClient.swift) holds every request there is, and refuses to send any other.

| What | Request |
|---|---|
| Whether the login works, when the account ends and how many streams it allows | `player_api.php` with no action |
| Categories | `player_api.php` with `get_live_categories` |
| Channels | `player_api.php` with `get_live_streams` |
| One channel's guide | `player_api.php` with `get_short_epg` |
| The whole EPG | `xmltv.php` |
| What has been on one channel, when its past is opened | `player_api.php` with `get_simple_data_table` |
| A channel to play | `/live/<username>/<password>/<channel>.ts` or `.m3u8` |
| A past programme to play | `/timeshift/<username>/<password>/<minutes>/<start>/<channel>.ts` or `.m3u8`, then `/streaming/timeshift.php` |

Films and series are never asked for, and neither is `get.php`, whose list holds them too.
A pasted `get.php` link is only read for its address, username and password, and is never opened.
That's how the M3U link a service gives out works on Add Playlist: Vivid fills in the three boxes from it and signs in to Xtream.
Plain M3U lists, with no username and password in the link, aren't supported, and the page says so when one is pasted.
A redirect is followed only to the same request, and never from https to http.
Playing a channel or a past programme is the exception: the player goes where the service sends it.
These requests keep no cookies and use none of the media server's sign-in.

- **http and https.** An address typed without either is tried with https first and then http, and the one that answers is kept.
  Plain http isn't tried once https has taken the login, or when its certificate isn't trusted.
  An External EPG address typed without either works the same way, and isn't sent on over http after an untrusted certificate.
  Xtream puts the username and password in every address, so over http they aren't encrypted.
- **When the account ends.** Settings > Live shows the date the service gives, or Never when it says there's no end.
  With no date, or one that can't be read, there's no row for it until the service says the account is over, which shows Expired.
  A playlist saved before this was kept says Never until it's refreshed.
- **Streams.** The account says how many streams it allows at once, which Settings > Live shows, and the player keeps to it (see [Vivid core](cores/vivid.md#live-tvs-own-player)).
- **Busy services.** The categories and channels are asked for together.
  A service that turns the second request away gets one at a time.

#### Channels and events

Categories and channels keep the playlist's own names, and its order while Sort is Playlist Order.
Sort also has A to Z and, once there is one, the viewer's Custom Order, and neither changes what the service sent.
Hidden categories and channels are left out, and pinned categories are listed apart.
An empty list from a service that had channels before counts as a failed refresh, and the channels from before stay.

Some playlists keep channels for single events and put the event in the channel's name.
Vivid reads the event and its time from the name and puts it in the guide, as [Live Events](live-events.md) describes.
Nothing is looked up online for it.

#### The EPG

- **The whole EPG** is read after the channels, behind a page that's already showing.
  Vivid keeps only the playlist's own channels, from 6 hours ago to 72 hours ahead.
  A guide the service says hasn't changed isn't sent again, unless it went on past those 72 hours and less than 25 hours of what's kept are left.
- **Channel by channel.** The rows on screen are asked for one by one until the whole EPG covers them, up to four at once.
  That's all there is with a service that has no `xmltv.php`, which isn't an error.
- **Auto Refresh** reads the channels and then the EPG every 6, 12 or 24 hours, 24 to begin with, counted from the last time each worked.
  It only happens while Vivid is open: when Live's page opens, once a minute while it's up, when Vivid comes back to the front there, and when Settings > Live or a playlist's own settings open.
  Failed channels are tried again after 10 minutes and a failed EPG after an hour.
- **Low Data Mode.** Vivid doesn't fetch a whole EPG or an External EPG by itself there, and Refresh EPG still does.
- **Refreshing by hand.** Refresh Playlist and Refresh EPG are in the playlist's settings, and the round button in Live's sidebar refreshes every playlist.
- **Hiding and ordering.** The viewer can leave categories and channels out of the sidebar and the guide, pin categories under Favourites, put the rest in their own order, and rename categories and channels.
  Vivid still reads the whole playlist, and nothing about it is sent to the service.
  Categories come back in Edit Sidebar in Live, channels in Hidden Channels in the playlist's settings and a name by saving Rename Category or Rename Channel empty, and Reset Sidebar undoes all of it for that playlist.
  It tidies the lists and isn't a restriction: anyone using the profile can show everything again.
  [Playlists that sync](#playlists-that-sync) says how the choices are kept, and [the app design guide](app-design.md#playlists-on-iphone-ipad-and-iphone-duo) what's on screen on iPhone, iPad and iPhone Duo.
- **No category.** Channels the service puts in no category, or in one it doesn't list, are in one called Other at the end of the playlist, which Vivid makes up and doesn't save.
- **External EPG** is an XMLTV address the viewer adds to one playlist, plain, `.gz` or `.xz`.
  It fills in channels and times the playlist's own EPG leaves out, matched by the channel's guide ID and then its name.
  An address for a playlist rather than a guide is refused, Vivid never adds one by itself, and the one from before is kept when a refresh fails.

#### Searching Live

Search has a Live tab once Live is on and there's a playlist.
It looks through the channels and guides already on the device, so what's typed never goes to the playlist's service.
The channels on screen have their own guide asked for as they do in Live, when there's no whole EPG.

- **Channels** are matched on every word typed, in the playlist's name or the viewer's own, in every playlist whose channels have been read.
  Hidden channels and categories are left out.
- **On Now and Upcoming** look through the titles in the whole EPG and any External EPG, as far ahead as Vivid keeps them, from two letters on.
  An External EPG's programmes are found where Live shows them, in the time the playlist's own guide leaves.
  With neither there's nothing under them but events, as the guides read channel by channel aren't searched.
  Each moves to its own heading as it starts or ends.
- **Events** in a channel's name are found by their teams or title, and stand under On Now or Upcoming and not under Channels.
- **Several of the same.** The first few under a heading show each programme once before the same one on another channel.
- **Limits.** Up to 200 under each heading, with the whole count beside it.
- **Leaving it.** When the last playlist goes or Live is turned off, what was typed is cleared, so it isn't sent to the media server as a search of its own.

#### Catch-up

Some services keep what a channel has broadcast, and say so in the channel list with `tv_archive` and `tv_archive_duration`.
Vivid can list what has been on those channels and play it from the service.
It keeps none of it itself, and for a channel without catch-up it asks for nothing more than before.

- **How far back.** As many days as the service says, up to 14, less the last 10 minutes.
  A service that gives no number, or one over 31, which can't be days, counts as one day.
- **What has been on.** One channel's table is asked for when its past is opened, and not again for 5 minutes.
  The last eight stay in memory after that, only for the service's clock.
  Where the table says nothing, the guide already on the device fills in, and then plain hours.
  It holds only what's over, newest first, by the viewer's own days.
  One table is asked for at a time, and closing the list, switching profile or removing the playlist stops it.
  A programme the service says it didn't keep (`has_archive` 0) is only believed when another on the same channel says 1, and never of one that wasn't over yet.
- **The service's clock.** An archive is asked for by the time on the service's own clock, with nothing in the address to say which zone that is.
  [XtreamClock](../iosApp/iosApp/Live/CatchUp/XtreamClock.swift) uses the time written beside the programme when it's a whole number of quarter hours from its stamp and within an hour of the service's measured clock.
  Otherwise it's the clock measured from `time_now` and `timestamp_now` in `server_info`, then the zone named there, then UTC.
  When the named zone agrees with the measured clock, the zone is used for other days too, so a night the clocks change is right on both sides.
  The device's own zone is never used.
  The clock is saved with the playlist's settings on the device and doesn't sync.
  A playlist saved before this, or one that came from another device, has its account read once when an archive is first needed.
- **How much is asked for.** Whole minutes, from the minute the programme starts in, for its length and 5 minutes more, up to 12 hours.
- **Dispatcharr** runs on UTC and says so, so it needs nothing special.
  Since 0.33.0 it leaves past programmes out of its table unless it's asked for them.
  So where a table has programmes and none that's over, it's asked for once more with `prev_days`, for as many days as the channel keeps.
  A service whose table has a programme that ended five minutes ago or more is never asked twice, and when the second request fails the first table is used.
  Names go back only as far as Dispatcharr has kept its guide, with plain hours before that.
  A channel it has from an M3U source, or from a service with no archive, has no past.

This hasn't been checked against a real service yet.

#### Recording on a Dispatcharr server

A playlist that comes from a Dispatcharr server can record there, once the viewer connects it in Settings > Live > the playlist > Recording.
The server makes every recording and keeps it, and Vivid never records or stores one on the device.
Nothing is asked of a server until its playlist is connected, and no other playlist has the row.
Vivid knows the server by the message its Xtream account carries.

[DispatcharrClient](../iosApp/iosApp/Live/Recording/DispatcharrClient.swift) holds every request there is, and refuses to send any other.

| What | Request |
|---|---|
| Which version the server is, which needs to be 0.30 or later | `GET /api/core/version/` |
| Signing in, once, as Recording is connected | `POST /api/accounts/token/` |
| The user's API key | `GET /api/accounts/api-keys/`, or `POST /api/accounts/api-keys/generate/` for a user who has none |
| Who the key belongs to and what they may do | `GET /api/accounts/users/me/` |
| The recordings | `GET /api/channels/recordings/` |
| Recording a programme, now or later | `POST /api/channels/recordings/` |
| Stopping one that's under way | `POST /api/channels/recordings/<id>/stop/` |
| Cancelling a later one, or deleting a finished one | `DELETE /api/channels/recordings/<id>/` |
| Playing a finished one | `GET /api/channels/recordings/<id>/file/` |

- **Signing in.** It takes the username and password of Dispatcharr's own web page, or an API key.
  The playlist's XC Password can't record, so it isn't tried.
  What's typed is only for the server the page was opened for: if another device signs the playlist in somewhere else meanwhile, it's cleared and nothing more is sent.
  Over plain http nothing is encrypted on the way, and the page says so.
  The password is used once for a token that lasts half an hour, and neither is kept.
  A key the user already has is used as it is, and one is only made when the server says there's none, because making a new one would break whatever else uses it.
- **The key.** It goes only in the `X-API-Key` header, only to the playlist's own server, and never in an address, a log or an error.
  A redirect is followed only to the same page on the same server, and the player follows none at all for a recording's file (`followsRedirects`).
  These requests keep no cookies and use none of the media server's sign-in.
  It reaches the viewer's other devices through private iCloud, as the playlist's password does, so Recording is connected once (approved by blurbery, 2 January 2027).
  Disconnecting on one device disconnects them all, and leaves the key on the server, where another app may use it.
- **Who can record.** A user whose DVR Access is Manage, or an admin.
  A user who may only view recordings can watch them, and is offered nothing that changes one.
  Opening Recording in Settings asks again what the user may do, for when an admin has changed it.
  Settings says so when the user is an admin, as that key could change the whole server.
- **Which programme.** A recording is asked for with the programme's own times, and the server adds whatever it's set to add before and after.
  Each one is matched by its channel and its times, so cancelling one leaves every other alone.
  One made without a programme can be over several, and stopping or cancelling it is for its whole time.
  The list is read again just before recording, so a programme that's set already, here or elsewhere, isn't recorded twice.
  Two devices that ask at the same moment still can, as the server takes both.
- **Cancelling and deleting.** The server does both with one request, which takes the file away.
  So the list is read again first, and nothing is taken away if what was to be cancelled has begun, or if the number is for another recording by now.
  Nothing that was asked of one connection is used after the playlist is connected to another.
  A channel with no guide asks for how long: 30 minutes, or 1, 2 or 3 hours.
- **When the list is read.** As Live opens and once a minute while it's on screen, as Recordings opens, and as something is connected, recorded, stopped or deleted.
- **Playing.** A finished recording plays in the main player, straight from the file, by the road a download takes (`RecordingPlayback`).
  The media server is never told about it, and it's in no Continue Watching, history or tracker.
  How far it was watched is kept on the device, for the last 200.
- **A provider's streams.** A recording uses one of the provider's streams while it runs, which Settings says.

Series recording, recording for longer than the programme, and watching one while it's still recording aren't offered.
`LiveRecordingTests`, `LiveRecordingsTests`, `LiveRecordingMarkTests` and `LiveRecordingPlaybackTests` cover this, and it was used in the iOS and tvOS 27.2 simulators against a stand-in server.
It hasn't been checked against a real Dispatcharr server.

#### Where it's kept

| What | Where |
|---|---|
| The password, and the External EPG address, which can hold a login | Keychain |
| The key for recording | Keychain |
| Who Recording is connected as, and how far each recording was watched | The device's defaults |
| Name, server address, username, settings, favourites, groups, the service's clock and when each was refreshed | The device's defaults, as `vivid.livePlaylists.v1.<server>.<profile>` |
| Channel lists and guides | Caches, which the system can clear, apart for each server and profile |
| Channel logos | The artwork cache every poster uses |

Logos load from whatever addresses the playlist gives.
Neither the login nor an External EPG address goes in a log, an error, a diagnostics report or Now Playing.

Removing a playlist removes its password, External EPG address, channel list, guides and favourites.
It also forgets its recording key and how far its recordings were watched, as signing in to another account does; the recordings stay on the server.
Deleting a saved profile does the same for all of its playlists, unless another saved profile still uses the same server and viewing profile.
A Keychain item that can't be deleted is tried again later.
Logos already in the artwork cache stay until that's cleared.
Turning Live off stops every request to the service and keeps the playlists.
What has been on a channel is only ever in memory, and the address of a past programme, which holds the login, goes to the player and nowhere else.

Playlists and favourites also [sync through private iCloud](#playlists-that-sync).

`LivePlaylistReadingTests`, `LivePlaylistStoreTests`, `LiveExternalGuideTests`, `LiveRefreshTests`, `LiveCatchUpTests` and `LiveCatchUpStoreTests` cover this against stand-in services.

### Private playback handoff

[Continue on another device](playback/README.md#continue-on-another-device) uses a separate profile-scoped record with the existing encrypted CloudKit payload field.
It never changes either saved-account record.
The payload carries temporary request and receiver IDs, expiry, transfer state, content and edition IDs, position, speed and track indices.
Neither client shares a media URL, credential or PIN.
Both need the same current iCloud user and CloudKit environment.
Acceptance clears the snapshot and cancellation tries to clear it as well.
An expired record can be replaced by a later offer.
The record retains random request and receiver IDs and the outcomes of up to 32 previous transfers, without media details, so delayed replies can be resolved.

### Restore and troubleshooting

Use the same Apple iCloud account and the matching saved server account and viewing profile on each device.
On Apple TV, check the **current Apple TV user**, not only the App Store account or default user.
Vivid uses that user's private CloudKit database.
The eight-account limit applies on iPhone, iPad and Apple TV, including new accounts restored from iCloud.
It limits saved accounts per device/native TV user, not the number of devices using iCloud.
Existing saved accounts can still be updated at the limit.
A device on an older Vivid build keeps its four-account limit and restores up to four from iCloud.

Development and Production CloudKit databases are separate.
TestFlight uses Production; a development installation can use Development even with the same Apple account.
Deploying a schema makes its record types available in Production but does not copy Development records.
Correct signed entitlements alone do not prove that the Production schema or saved records exist.
The [12 September Production restore record](release/versioning.md#production-icloud-restoration) documents the schema repair and confirmed Apple TV restoration.

Keep at least one configured installation intact when diagnosing restore.
Open its profile/settings page and leave it active for about twenty seconds so the existing ten-second sync loop can publish, then use Restore from iCloud or Try Again on the other device.
Delivery is best effort and can take longer.
Do not delete the app, delete a saved account or disconnect a plugin just to test sync.

“Couldn’t restore from iCloud” means the restore attempt failed; inspect the device's CloudKit error and the Production schema before assuming a device fault.
“No saved accounts are available” can also appear when no iCloud account is available, so it does not prove that a signed-in private vault is empty.
Redact credentials and account details from diagnostic output.
Manual server setup remains available.

The vault restores saved connections and shared settings, not local caches.
When Vivid syncs MDBList itself, confirmed exports survive connection failures on that installation.
Vivid doesn't import watched history from MDBList.
OpenSubtitles' bounded download cache lasts only for the app session; temporary player files are removed when playback ends.
The subtitle chosen for each title is kept on the device so it returns on resume, and is not restored by the vault.
Restoring a key cannot recover files or checkpoints removed with an installation.

## Plugins on iPhone, iPad and Apple TV

For step-by-step setup and what each plugin adds, see the [plugins guide](plugins.md).

Settings > Plugins sits below Servers and Requests, with MDBList, Simkl and Trakt in a Watchlists group below TMDb and OpenSubtitles.
TMDb works without setup through Vivid's [TMDb relay](tmdb-relay.md), for trailers, ratings, Studios & Networks and collection rows, with no personal key.
MDBList accepts a personal API key from [MDBList Preferences](https://mdblist.com/preferences/).
A validated connection stays connected when history is empty or a later sync fails; sync messages appear separately.
MDBList, Simkl, Trakt and OpenSubtitles show a green dot beside Connected.
Simkl appears in Plugins only in builds that carry Vivid's Simkl app registration.
Trakt appears only in builds whose Trakt build settings are set, described below.
TMDb shows Connected with a green dot whenever TMDb is available.

OpenSubtitles accepts a personal consumer API key in Plugins.
It validates the key before saving it in this device’s Keychain, scoped to the server account and profile and synced through the encrypted private iCloud account vault.
During playback, open Subtitles → Find on OpenSubtitles, choose a language code and search, then choose a matching release to download and use.
OpenSubtitles lists Chinese and Portuguese only by region, so `zh` is sent as `zh-cn` (`zh-tw` for Traditional) and `pt` as both `pt-br` and `pt-pt`.
On Apple TV the menu shows the current language as one row that opens its own language list, with the results directly underneath.
Searches use the title and, for episodes, season and episode numbers.
Search text is trimmed and lowercased to match the API’s canonical URLs; credential-bearing redirects are accepted only for the same HTTPS search endpoint.
Failed searches distinguish missing configuration, network failures and HTTP response codes without displaying credentials or raw responses.
Downloads use OpenSubtitles’ quota; this API-key-only connection does not include account login or extra subscription allowances.
Files stay local, with no media-server upload.
Repeat downloads reuse a session-memory cache capped at eight files and 10 MiB; replacing an entry does not create another copy, and account/key changes clear the cache.
A failed repeat search keeps the previous results only for the same query, language, playback context and connection.
Downloaded tracks and their selection are retained across successful replacement loads for the same item, including quality changes.
Moving to another item or ending playback removes the temporary files.
The chosen file is also kept for that title and file version on this device, for the 40 most recent titles, so stopping and resuming restores it.
While an OpenSubtitles file is the main subtitle, Subtitle Delay (at the top of the iPhone and iPad Subtitles popover, and in the Sync column of the Apple TV player's Video tab) sets that file's own offset, up to 10 seconds either way, and the offset is kept with the remembered file; other subtitles keep the normal delay, and a different file starts at zero.
Apple TV offers 100 ms steps within 2 seconds and 500 ms steps beyond.
Apple TV keeps these in Caches, so tvOS may clear them to free space, in which case the title falls back to its normal subtitle choice.
Choosing another subtitle, Off or Auto forgets the file for that title.
Disconnecting OpenSubtitles or deleting the saved profile clears its selections here and on other devices when they sync.
Vivid tries to remove the files, but they can remain on a device if removal fails.
Live account downloads, subtitle timing and external playback routes still require device verification.

### Trackers a Silo server syncs itself

[SiloServerTrackers](../iosApp/iosApp/Plugins/SiloServerTrackers.swift) checks which of MDBList, Simkl and Trakt the Silo server offers (`GET /api/v2/watch-providers`) and which the active profile has connected (`GET /api/v2/watch-providers/{provider}/connection`).
Vivid checks when you open Plugins or a tracker page and before each of its own syncs.
It can reuse an answer for the same server, account and profile for up to a minute.
If Silo doesn't answer, Vivid delays its own sync by two minutes to avoid syncing alongside the server, and Sync now on Vivid's own connection says the server didn't answer.
An expired Silo session (401) counts as no answer, since this check doesn't renew the session, and is never read as a server without trackers or blamed on an MDBList key.
Vivid reads the active profile and its sign-in together and acts only when they name the same server and profile, so an answer for one profile is never kept or acted on under another's, even during a switch.
Simkl and Trakt sign-in check the server first, so a sign-in never starts on the device while the server keeps that tracker or offers to.
Vivid handles sync on Emby, Jellyfin, Silo v1 and Silo v2 servers that don't offer the tracker.

The paths below are relative to `/api/v2/watch-providers/{provider}`.

- **Already connected.** The page shows Connected without asking for a key or sign-in.
  There's no Sync now, because Silo keeps its own schedule (about hourly, with manual syncs limited to one an hour) and passes watchlist changes made through it on to the tracker straight away.
  The status line says "Last synced" with the newest of the connection's `last_inbound_sync_at`, `last_progress_sync_at`, `last_outbound_sync_at`, `last_favorites_sync_at` and `last_watchlist_sync_at`, or that the last sync failed when `last_error` is set.
  Disconnect removes the connection for every app using that profile (`DELETE /connection`) and keeps the history and lists.
- **Offered but not connected.** For a new connection, Vivid sends the MDBList key to Silo (`POST /auth/api-key`) or asks Silo for a Simkl or Trakt code (`POST /auth/device-code`) and checks for approval (`POST /auth/poll`).
  Silo keeps the key or sign-in for the profile.
  Vivid reads the settings with `GET /connection/settings` and sends the returned `ETag` in `If-Match` on `PATCH /connection`.
  It asks Silo to sync the watchlist both ways, including removals, export completed watches and turn off imports of watched history and resume points.
  If Silo refuses the settings, the connection stays and Vivid asks you to check what your server syncs.
- **Connected later.** An existing Vivid connection keeps working until Vivid sees that Silo has connected the same tracker for that profile.
  Vivid then stops its own sync and clears its sync records for that connection.
  It removes its MDBList key from the vault so other devices drop it when they sync.
  For Simkl and Trakt, each device deletes its own sign-in and tries to revoke it when it detects the server connection.

### Trackers Vivid syncs itself

The sign-ins, schedules and watchlist rules below apply when Vivid handles the connection.
On Silo v2, Vivid maps `GET /api/v1/watchlist` to `GET /api/v2/catalog` with `source=watchlist`.
That listing leaves out fully watched series and titles the profile can't see, even when they're still on the watchlist.
For MDBList, Simkl and Trakt, `SyncWatchlistEntries.complete` checks each missing title that the previous sync confirmed or the current sync just added.
It uses `GET /api/v1/watchlist/{id}` (`GET /api/v2/watchlist/{id}` on v2), where only a 404 counts as missing.
This keeps Vivid from adding a hidden title on every pass or treating it as a removal and taking it off the tracker.
On Emby and Jellyfin the watchlist is Vivid's own, so a confirmed title missing from the read counts as removed only once it's off that saved list.
A title skipped because the list changed between pages, or that the server left out, is never taken off a tracker.
Emby's and Jellyfin's listings already give each title's TMDb, IMDb and TVDB IDs and watched state, so matching reads them from the watchlist and search pages.
Only a title missing from those pages, or listed without an ID the tracker takes, is asked for by itself.
Trakt also asks for a Jellyfin film by itself before taking it off Vivid's watchlist, because Jellyfin 12 keeps a place on each version and the listing shows only one.
On Silo each title is asked for as before.

For MDBList, Connect validates the API key and shows Connected without waiting for watchlist work.
Vivid doesn't scan the media server or MDBList for past watches.
Movies and individual episodes completed or marked watched in Vivid are queued for MDBList after the media server confirms the watched write.
Offline completions join this path after their queued server update succeeds, dated when the viewing ended (or now, if the device's clock was ahead).
If a finished download was started again before Vivid was back online, only the later viewing's time is kept, so that finish is dated when it's sent.
Simkl and Trakt get the same times.
Pending sends retain their original timestamp across retries, and confirmed exports are deduplicated.
Repeat plays are not exported as separate rewatches.
Missing IDs and unconfirmed matches stay queued without blocking later items or watchlists.
Vivid checks while active, normally every ten minutes; new watches and watchlist edits request an earlier check.
Quota responses pause retries for an hour, including manual checks.

Watchlists sync movie and series additions and removals in both directions using the existing Vivid watchlist API.
The first sync combines the lists, except titles removed from Vivid's watchlist on Emby or Jellyfin, which are left alone; later removals win over conflicting additions.
Only titles available on the active server and profile are imported, with exact TMDb or IMDb matching.
Search narrows candidates by title, so different server titles can leave an item unmatched.
A search with more than 100 results is skipped: Vivid stops reading its pages once it has more than that, and waits an hour before searching for that title again, unless Sync now asks.
Progress also shows individual candidate checks.
For Emby and Jellyfin, this syncs Vivid’s account-scoped watchlist, not the server’s favourites.
That watchlist also syncs between the person's devices through iCloud, so each watchlist pass first takes in other devices' changes (see [Emby and Jellyfin watchlists](#emby-and-jellyfin-watchlists)).
Missing, ambiguous or conflicting matches remain untouched and are retried later.
An unavailable server item does not remove its MDBList entry.
Completed writes are read back before advancing the local sync baseline.
A watchlist reply with no movies or no series, or missing more than a quarter of either that the saved baseline has on MDBList (and more than five), is read once more, and only a title missing from both replies counts as gone.
Each pass changes at most 32 titles and removes at most 10 from the server watchlist, so a wrong reply can only take a few and a genuine clear arrives over several passes.
While removals wait for a later pass, a title also taken off in Vivid keeps its baseline, so if the list comes back it's removed from MDBList rather than restored.
In-app watchlist edits request another foreground check; Sync now runs a manual check.
Watchlist changes never call watched-state or playback APIs.

Vivid saves its own MDBList key in Keychain and syncs it through the encrypted private iCloud account vault.
Connection changes reach devices using the same iCloud account and saved server account/profile at their next successful vault sync.
MDBList and OpenSubtitles save explicit connection changes in the encrypted sync ledger immediately.
A missing local key does not count as a disconnect, and a successful vault sync restores the saved key even when its ledger entry has not changed.
Explicit Disconnect still removes the key across synced devices.
Sync checkpoints are local and account/profile-scoped.
An answer that arrives after the profile, account or key has changed ends the check, even when it's a 404, so it never changes another profile's checkpoint.
Interrupted syncs save confirmed export progress for retry.
Watchlist reconciliation still reads fresh remote watchlists.
Already-confirmed exports are skipped and stored identifiers are deduplicated.
The key, external media identifiers, watched dates and watchlist changes are sent to MDBList, never media-server credentials.
Disconnect removes the key and stops subsequent sync work without deleting history.

MDBList watched-history import and its local watched-status overlay are removed.
Watched indicators and resume positions come from the media server.
Existing local import records are discarded without changing either service's history.
Sync now sends pending completed watches and checks watchlists only.

Vivid signs in directly to Simkl with its device flow (`POST /oauth2/device`, then polling `/oauth2/token`), asking for `media:read media:write`.
iPhone and iPad show the code with an Open Simkl button for the approval page, pre-filled when Simkl sends an HTTPS link with the code.
Apple TV shows a QR code and the short code for simkl.com/pin.
Polling waits Simkl's interval (at least five seconds, five more on `slow_down`) and stops when the code expires, because a declined request sends no signal.
A grant without `media:write`, which Simkl issues silently for an unrecognised scope, is revoked and reported.
The app registration has no client secret, so its client ID is public; the device code is never shown or logged.
For Vivid's own Simkl connection, each device signs in separately because each refresh ends the previous access token.
Vivid keeps the 7-day access token and 180-day sliding refresh token in that device's Keychain for the server account and profile, outside the iCloud vault.
Tokens refresh 12 hours before they expire, or once after a 401; a refused refresh ends the local sign-in and keeps the sync checkpoint for the same Simkl account.
The checkpoint also saves that Simkl ended the sign-in, so the plugin page still says so after Vivid is opened again, and completed watches keep joining its queue (the latest 500) while watchlist sync stays off.
Signing in to the same account sends that queue; a different account, Disconnect, a Silo server that syncs Simkl for the profile, or removing the saved account drops it.
The Simkl account ID is saved with the tokens in Keychain, and Vivid compares it with the checkpoint's whenever it loads them.
If they differ, because the device lost power before iOS wrote the new checkpoint to disk, the old account's checkpoint and queue are dropped, as the sign-in had already done.
Watches in a checkpoint that names no account stay on the device but aren't sent after a new sign-in, because they could belong to another account.
A sign-in saved before the ID was kept carries on with the checkpoint beside it.
Disconnecting or removing the saved account deletes the tokens and tries to revoke the grant.
If Keychain refuses deletion during account removal, Vivid stops using the tokens and retries at the next launch or sync.

Simkl sync follows Simkl's activity-gated pattern.
Each check reads `/sync/activities` first and stops there when nothing has moved.
The first check reads the whole library (`/sync/all-items/movies`, `shows` and `anime`, splitting by status if Simkl says it's too large); later ones read only the types whose status timestamps moved, with `date_from` set to the saved snapshot, and compare `extended=simkl_ids_only` lists only when `removed_from_list` moved.
A list that's empty, or missing more than a quarter of that type's cached titles (and more than five), isn't trusted: Vivid reads that type again in full, and only a title missing from both replies counts as gone.
A reply that isn't readable JSON, such as one cut short, fails the check and changes nothing.
The library and its snapshot are kept together in Caches; if the system clears them, the next check reads the library again.
A copy saved by App Store 1.0.3 or earlier is read again too, because those versions could save an empty library after one bad reply; the checkpoint, sign-in and waiting watches stay.
That read is compared with the titles the saved baseline has on Plan to Watch, and is made even when Simkl sends no activity timestamp if there are any; one missing that many of a type is made once more, again keeping a title found in either.
The baseline remembers each title's Simkl type for this; one saved before that counts anime with shows, or with movies for an anime film.
If a title with no saved type is missing, the library is read a second time however few are missing, since an empty anime list wouldn't show among the shows.
When a second read still shows such a drop, the next check reads the library again before making the rest of the removals.
A title to add to Simkl is first looked for in the ID list, since a read can leave one out, and one Simkl already tracks is left as it is.
A title that's missing from such a read, though the cache or the saved baseline had it, is looked for in the ID list, and only one missing from both counts as gone.
That covers the first read after an update or after the system clears the cache, and a title with no saved type is looked for among the anime too.
Until a full read shows it again, a removal in Vivid waits, and the library is read again for it at the next check, then at most once a day.
While removals wait for a later check, a title also taken off in Vivid keeps its baseline, so if the list comes back it's removed from Simkl rather than restored.
Checks run on launch and foreground (at most every 15 minutes), about 90 seconds after a completed watch or watchlist edit, about hourly while the app stays open, and from Sync now (at most once a minute).
After a failed check only Sync now runs until its backoff ends: 5 minutes after a per-second limit or write lock, otherwise 5 minutes doubling with each failure in a row up to 2 hours.
The backoff still holds when Vivid is opened again.
A daily limit or a 412, described below, holds Sync now as well.
Requests go one at a time, and each write starts at least 1.1 seconds after the previous one finished.
Per-second limits and Simkl's short write lock are retried after a pause; a daily-limit response waits for `Retry-After`, and sync stops by itself when `X-RateLimit-Remaining` falls below 20, resuming after Simkl's reset at midnight US Eastern time.
A 412 pauses sync for six hours.

Completed watches use the same confirmed-write path as MDBList and go to `POST /sync/history` in one batch of up to 50: movies with their TMDb, IMDb and TVDB IDs, episodes with the series' IDs plus season and episode numbers and `use_tvdb_anime_seasons`.
Titles are never sent, so Simkl can't fuzzy-match the wrong item.
Each entry is confirmed from `not_found`, not the status code; an entry Vivid can't account for keeps the whole batch pending, which is safe because Simkl ignores a watch it already has (`allow_rewatch` is never sent).
Unmatched entries are retried up to five times.
An answer that arrives after the profile, account or sign-in has changed ends the check, even when it's a 404 or a failed lookup, so it never uses up a try or changes the watchlist baseline of another profile.
When Silo fails to say whether it syncs Simkl only after such a change, the new profile's status and next check stay as they were.
When two checks for one profile overlap while Silo is asked, only the first to get an answer runs, and a late answer to the other changes nothing.
Entries Simkl files as another kind of title are reported.
Watchlists sync with Simkl's Plan to Watch.
Server titles are matched to Simkl IDs through the library by exact ID, or through Simkl's `/redirect` lookup for titles it lists under other IDs (at most 40 a check, and none after one fails; a title Simkl can't find is looked up again weekly, and a failed or deferred lookup on the next check, while a 429 or 412 answer pauses the whole check: a 429 there waits 5 minutes, since lookups don't use the daily allowance).
Simkl titles reach the server watchlist only after a title search with an exact ID match (20 a check, unmatched ones retried daily).
A search with more than 100 results counts as unmatched, and Vivid stops reading its pages once it has more than that; watchlists are always read to the end.
Additions go through `POST /sync/add-to-list`, and only for titles Simkl doesn't have at all, so a title Simkl tracks as Watching, Completed, On Hold or Dropped is never moved.
Removals go through `POST /sync/history/remove` by Simkl ID alone, and only for a Plan to Watch title with no watched episodes and no last-watched date in a library read from the same check, because that endpoint also deletes history.
Vivid reads the title's type again just before, and a title that read no longer shows as only planned waits for the next check.
Simkl moving a title out of Plan to Watch after it's watched leaves it on the server watchlist; only a deletion from the Simkl library or a move to Dropped removes it there.
The watchlist runs before completed watches in each check, so a title is never removed after its watch is sent.
The baseline's Simkl side only changes from library reads, never from Vivid's writes.
A request that fails is tried again on the next check.
A watchlist pass that stops part-way, such as when Vivid goes to the background or the profile changes, runs again on the next check.
Vivid only adds titles Simkl's own lookup already found, so a `not_found` answer is rare; such a title isn't offered again until it leaves and rejoins the watchlist.
The baseline also remembers what Vivid last asked Simkl for, so the next read that shows it counts as Vivid's own change.
Adding a title and taking it off again before Simkl's next read still takes it off Plan to Watch, and taking one off and adding it back returns it.
Only a title Simkl accepted from Vivid counts as added, so one Simkl already planned isn't taken off this way.
Each pass changes at most 32 titles and removes at most 10 from the server watchlist.
Server writes are read back before the baseline moves.
Media-server credentials are never sent to Simkl.

Vivid signs in directly to Trakt with its device flow (`POST /oauth/device/code`, then polling `POST /oauth/device/token` with the client ID, plus the client secret only when the build has one).
iPhone and iPad show the code with an Open Trakt button for Trakt's activation page; Apple TV shows a QR code for that page and the short code.
Polling waits Trakt's interval (at least five seconds, five more after a 429) and stops when the code expires; a 404, 409 or 410 answer ends it as an expired code, and a 418 as declined.
Trakt's current developer portal gives new apps a client ID and no client secret, and the device flow, refresh and revoke all accept a client ID alone.
Vivid sends `client_secret` only for an older Trakt app that has one, and never sends an empty one.
Vivid's Trakt registration isn't committed.
The `VIVID_TRAKT_CLIENT_ID` and optional `VIVID_TRAKT_CLIENT_SECRET` build settings, empty in `iosApp/Signing/Vivid.xcconfig` and `iosApp/Signing/VividTV.xcconfig` and set in the ignored `iosApp/Signing/Local.xcconfig`, reach the app as the `VividTraktClientID` and `VividTraktClientSecret` Info.plist keys.
Refresh also sends `redirect_uri` `urn:ietf:wg:oauth:2.0:oob`, so the Trakt app must list that redirect URI.
While the client ID is empty, `TraktApp.isAvailable` is false: the plugin and Trakt's card and notice in Settings > About > Acknowledgements are hidden, and sign-in and sync do nothing, so CI and contributor builds need no setting and don't claim to use Trakt.
Removing a saved account still runs `TraktSyncStore.forget`, which clears the sync checkpoint and cached watchlist and tries to delete the tokens.
Without a client ID the revoke request is refused before it reaches Trakt.
The values end up in the built app, as any native app's would, so they're kept out of the repository rather than secret from a shipped build.
For Vivid's own Trakt connection, each device signs in separately because Trakt replaces the refresh token on every refresh.
Vivid keeps the access and refresh tokens in that device's Keychain for the server account and profile, outside the iCloud vault.
Expiry comes from Trakt's `expires_in`, counted from `created_at` when the device's clock is within a day of it.
Tokens refresh an hour before they expire, or once after a 401, one refresh at a time, and the new pair is saved before it's used; a refused refresh ends the local sign-in and keeps the sync checkpoint for the same Trakt account.
The checkpoint also saves that Trakt ended the sign-in, so the plugin page still says so after Vivid is opened again, and completed watches keep joining its queue (the latest 500) while watchlist sync stays off.
Signing in to the same account sends that queue; a different account, Disconnect, a Silo server that syncs Trakt for the profile, or removing the saved account drops it.
The Trakt account ID is saved with the tokens and checked against the checkpoint in the same way as Simkl's.
Disconnecting or removing the saved account deletes the tokens and tries to revoke the grant through `POST /oauth/revoke`.
If Keychain refuses deletion during account removal, Vivid stops using the tokens and retries at the next launch or sync.

Trakt sync reads `GET /sync/last_activities` first, and reads the watchlist (`GET /sync/watchlist/movies` and `/sync/watchlist/shows`, following Trakt's pages) only on the first check or when `movies.watchlisted_at`, `shows.watchlisted_at` or `watchlist.updated_at` moved.
A reply that's empty, or missing more than a quarter of the cached watchlist (and more than five titles), is read once more before it's used.
The watchlist and its snapshot are kept together in Caches; if the system clears them, the next check reads the watchlist again.
As with Simkl, a copy saved by App Store 1.0.3 or earlier is read again.
Checks run on Simkl's schedule, with the same backoff after a failure.
Requests send `trakt-api-version: 2`, the client ID as `trakt-api-key` and a Vivid `User-Agent`, go one at a time, and each write starts at least 1.1 seconds after the previous one finished.
A 429 with a `Retry-After` of 10 seconds or less is waited out and sent again, at most twice; a longer one ends the check for at least 5 minutes, or as long as Trakt asks.
A 403 or 423 pauses sync for six hours, Sync now included; a 420 (an account limit) holds automatic checks for a day; other failures use the normal backoff.

Completed watches use the same confirmed-write path as MDBList and Simkl and go to `POST /sync/history` in one batch of up to 50: movies with their TMDb, IMDb and TVDB IDs and `watched_at`, episodes with the series' IDs plus season and episode numbers.
Titles are never sent.
Trakt records every play it's sent, so a batch it accepts is never sent again.
Entries listed in `not_found` are retried up to five times; entries that the `added` counts, or a `not_found` row Vivid can't tie to an entry, leave unaccounted for are reported as unconfirmed instead of being sent again.
If the connection breaks after a batch may have reached Trakt (a time-out or a dropped connection, rather than no connection at all), the batch is reported as unconfirmed instead of being sent again.
A batch already on its way finishes and is recorded even if the check is cancelled, such as when Vivid goes to the background, or the profile changes meanwhile, and it always uses that profile's own sign-in.
A token refresh still running when the profile or server changes finishes and keeps the new pair for that profile, and only a sign-in removed meanwhile (Disconnect, or the saved account deleted) has the new grant revoked.
As with Simkl, a late answer ends the check, including a 404 or seasons that can't be read, so it never uses up a try or changes the watchlist baseline of another profile.
A late failure to say whether Silo syncs Trakt is ignored in the same way.
So is a late answer to one of two overlapping checks.
A watchlist pass that stops part-way runs again on the next check, as with Simkl.
Watchlists sync with Trakt's watchlist through `POST /sync/watchlist` and `POST /sync/watchlist/remove`, sending only IDs.
Server titles are matched to Trakt watchlist entries by exact TMDb, IMDb or TVDB ID and then remembered by Trakt ID; Trakt titles reach the server watchlist only after a title search with an exact ID match (20 a check, unmatched ones retried daily).
As with Simkl, Vivid stops reading a search once it has more than 100 results and counts it as unmatched.
Taking a title off Trakt's watchlist never touches history, so a removal in Vivid always goes to Trakt.
Trakt takes a title off its watchlist itself once it's watched, so a removal on Trakt only reaches the server watchlist while the server shows the title unwatched and not in progress.
A series stays on the watchlist if Vivid has sent any episode to Trakt or a season shows an episode watched or in progress.
It also stays if Vivid can't read its seasons or a season has no progress counts.
Emby and Jellyfin count a started episode as unplayed, so Vivid leaves the counts for a non-empty season unknown until at least one episode is watched.
A 420 on an addition turns the whole batch down, so nothing is recorded: additions wait a day (Sync now ends the wait), the status says the Trakt watchlist is full, and they're sent again once the day is up; titles waiting on the hold don't count as changes, so checks meanwhile stay quick.
A refresh that finds a newer pair saved by an earlier session for the same profile uses it instead of renewing again, and one Trakt refuses because that pair was renewed meanwhile picks up the saved one.
A watchlist reply with no movies or no shows, or missing more than a quarter of the cached ones (and more than five), is read once more, and only a title missing from both replies counts as gone; if there's no cache, because the system cleared it or an older version saved it, it's compared with the titles the saved baseline has on Trakt.
With no cache, a reply missing even one of those is read once more.
When the second read still shows such a drop, the next check reads the watchlist again before making the rest of the removals.
While removals wait for a later check, a title also taken off in Vivid keeps its baseline, so if the list comes back it's removed from Trakt rather than restored.
A 502, 504 or 520 to 524 reply to `/sync/history` can come after Trakt recorded the plays, so it's treated like a lost reply: unconfirmed, not sent again.
Each pass changes at most 32 titles and removes at most 10 from the server watchlist.
Server writes are read back before the baseline moves, and the baseline's Trakt side only changes from watchlist reads.
The baseline also remembers what Vivid last asked Trakt for, so the next read that shows it counts as Vivid's own change: adding a title and removing it again before Trakt's next read still removes it from Trakt, as with Simkl.
Media-server credentials are never sent to Trakt.

### Plugin verification

`SiloServerTrackersTests` uses simulated responses to check profile-specific connections, missing routes, an unanswered check, an expired session, an answer for an earlier sign-in, MDBList key and settings requests, rejected keys and settings, a connection whose later requests fail, server sign-in polling, Disconnect, the last-synced status, hidden Silo entries and an unfiltered Emby list.
The MDBList CI simulation covers the same wrong and genuine watchlist drops.
It also switches profile while the last watchlist title is looked up, and while Silo is asked who syncs MDBList, and checks that the late answer changes nothing for the other profile.
The MDBList and Simkl CI simulations also check a server that doesn't answer and one that syncs the tracker itself, and the Simkl one checks that a series Silo's listing hides is neither added again nor taken off Plan to Watch.
The new Silo connection and watchlist checks still need testing against a live server and on devices.

The shared plugin UI is available with all three server providers.
Jellyfin routes watchlist and watched writes through its own [native core](cores/jellyfin.md); live Jellyfin plugin-account scenarios still need verification.
Simkl is covered by focused unit tests of its request shapes, response parsing and watchlist rules, and by `scripts/ci/check-simkl-sync.sh`, which runs the real client and sync store against a simulated Simkl and media server: sign-in, the first sync, completed watches, each watchlist rule, an untrustworthy removal list, a wrong and a genuine drop of most titles with and without the cache, token renewal and a revoked sign-in, watches finished after a sign-in ends, the daily limit and disconnecting, while checking the request rules above.
That script also switches profile while a film, an episode's series, a watchlist title or a Simkl ID lookup is awaited, and checks that both profiles keep their waiting watches and nothing is sent.
It switches profile while Silo is asked who syncs Simkl too, and checks that the late failure doesn't show for the other profile or put off its check.
Both simulations also overlap two checks for one profile and answer the older one last.
Both check that writes start at least 1.1 seconds apart, and that a write the service is too busy for is tried again after the right wait and only so many times.
Vivid's own waits move a simulated clock on in both, so those intervals are checked in full without taking the time.
The Simkl one leaves the same title out of several full reads in a row, and checks that it doesn't come back after being removed in Vivid.
It also starts from a checkpoint as App Store 1.0.3 saved it, without types, and loses the anime list once.
It leaves one title out of the first read after an update from 1.0.3 or a later version, and after the cache is cleared, and checks that only a title really taken off Simkl leaves Vivid.
The Trakt one does the same with a title left out once.
Both start from an empty copy as 1.0.3 saved it, and check that nothing is removed, that the waiting watch is sent and that a real removal still arrives.
Live Simkl accounts haven't been tested: a code was requested with Vivid's client ID, but no sign-in was approved.
Trakt is covered by focused unit tests (`TraktClientTests`) of the availability guard, the device-code and token answers, token refresh and rotation, per-scope Keychain storage, request bodies, response confirmation, error mapping and the watchlist rules.
`scripts/ci/check-trakt-sync.sh` runs the real client and sync store against a simulated Trakt and media server, but not signing in: it covers wrong and genuine watchlist drops, with and without the cache, and watches finished after a sign-in ends: signing in again to the same or another account, Disconnect, a lost reply and a Silo server taking over.
Both simulations also put the old settings back after another account signs in, as a power cut can, and check that the first account's film is never sent, and that films saved without an account are neither sent nor deleted.
The Trakt one makes the same profile switch checks as the Simkl one, with a series' seasons in place of the ID lookup.
The MDBList, Simkl and Trakt simulations also search for titles with 100, 101 and 1,050 results, and check that the last stops after two pages, that the exact match among 100 is still found and that a watchlist of 150 is read to its end.
They check that Emby and Jellyfin aren't asked again for titles their listings identify, that the same titles are matched as on Silo, and that a watch keeps the time it's given.
The Simkl one also undoes a watchlist addition and a removal before the next check.
On 17 December 2026 ([PR #450](https://github.com/blurbery/vivid/pull/450), revision 03159af) a live sign-in with a secretless Development Trakt app connected and synced on an iPhone 18 Pro simulator (iOS 27.2), and a test script confirmed that Trakt accepts the device-code sign-in, a token refresh and a revoke without a client secret.
A Production Trakt app, Apple TV and physical devices haven't been tested live.
The following record dates from [PR #8](https://github.com/blurbery/vivid/pull/8) (merged 11 September 2026), which added MDBList and OpenSubtitles: the owner reported testing the preceding plugin build on iPhone and Apple TV, and that PR's follow-up fixes passed targeted checks, signed device builds and remote iOS tests/tvOS build checks; those follow-up builds were not installed.
It applies to that revision and does not establish every live account, quota, subtitle or cross-device scenario.

## Availability alerts

On iPhone and iPad, including iPhone Duo, Vivid checks the current profile’s server for playable copies when you opt in under Settings > General > Notifications.
Apple TV has no availability alerts.
A broadcast date or a completed request alone cannot trigger an availability alert.
Vivid asks Silo for watch details or reads the signed-in user’s item and media sources through the Emby or Jellyfin adapter.
It checks the item ID, type and file list, and for episodes the series, season and episode number.
The native adapters reject explicit playback restrictions, offline or virtual items and placeholders.
These checks do not start playback or test whether a file will stream.

Request Alerts follows the same source as My Requests, including Silo’s account-wide list or the configured Seerr user’s own requests.
Vivid reads one page at a time and checks up to four requests per refresh.
It checks the supplied library ID first, then searches by title and verifies the media type and TMDb ID.
Each refresh checks up to three overlapping pages of eight search results per request, six seasons and twelve episodes, starting with the earliest requested season.
Longer searches continue on later visits.
A declined request needs no search, so every request on the page Vivid reads is checked for one.
Vivid alerts once for a request it saw before it was declined, or one made after it began watching for declines, and it stays silent about any other, including those declined before the update that added these alerts.
A later page of a long list is read on a later visit, so a request there that was made before Vivid began watching and declined before Vivid first saw it stays silent too.
A request approved after all and then declined again doesn't alert twice.
Unlike availability, this includes Seerr 4K requests.
Vivid checks the previous page’s last result before continuing a title search.
A title search or series scan spread over several visits can find a playable episode, but cannot establish that the series was unavailable because a file can appear without its episode ID changing.
This can prevent an alert for a series with many placeholder episodes or seasons.
If the season list or the current season’s episodes change, Vivid checks the changed list again before deciding the request is unavailable.
A change to the active Seerr connection, including one from iCloud, triggers a fresh check when Request Alerts is on.
A series alert opens the series page after checking that a matching episode is still playable.
Its Play button then reads the season list, when the episodes were watched and one or two seasons' episodes, with one more season's when those settle nothing, picks the season and episode the series page would, and checks that episode's watch details.
An alert for several titles, or for a declined request, opens My Requests.
Silo names the profile that made each request, which decides whether the alert may show its title.
Vivid skips Seerr 4K upgrades because a standard copy cannot confirm a 4K request.
An item already playable on the first successful check stays silent, even if it arrived between submitting the request and opening Vivid.
Missing metadata or different title translations can prevent a match.
While Silo’s status is unknown, Vivid waits for confirmation.
If the status check fails, Vivid follows My Requests to the configured Seerr connection when available.
Each source keeps its own baseline for the profile until Request Alerts is turned off.
Vivid drops tracking records for requests it has not seen for 90 days.
Vivid keeps the last observation on this device so a failed read does not count as a missing title.
It holds hashed request identifiers and, for declines, when Vivid began watching, but never a title.
Turning the corresponding availability option off clears its saved observations and links.

## Silo's own requests on Apple TV, iPhone and iPad

A Silo server with media requests turned on fills Search's "Available to request" section and the request page from Silo itself, through the account's existing sign-in.
There is nothing to set up in Vivid.
[MediaRequestsSource](../iosApp/iosApp/Networking/MediaRequestsSource.swift) picks where requests go for the active account: Silo when its requests are usable, otherwise the account's [Seerr connection](#optional-seerr-requests-on-apple-tv-iphone-and-ipad), otherwise nowhere and the section stays hidden.
So a Silo account with requests on ignores a Seerr connection saved for it, and one with requests off still uses Seerr.
A Silo account doesn't fall back to Seerr while its first status check since sign-in or a switch is still running, or when Silo refuses the profile, so a request doesn't go to Seerr when Silo should have it.
If the check fails instead (offline, a timeout, a server error or a reply that doesn't decode), the account uses Seerr as it would with Silo requests off, and the check is tried once more ten seconds later (after a first 401, that's after its three-second retry also fails).
So Seerr can still be used while Silo has requests on whenever Vivid can't confirm that: after a failed check, during a foreground check that follows an earlier "off" answer, or when Silo says requests are on but not set up.
The privacy text says so.

[RequestsFeatureStore](../iosApp/iosApp/Networking/RequestsFeatureStore.swift) asks `GET /api/v2/requests/status` at session start, on each foreground, and after a sign-in, server switch, profile switch or switch to another saved account.
Requests are usable only when the answer has `requests_enabled` and `allowed` true and `state` is `available`.
When requests are on and set up but `allowed` is false, the profile is refused and gets no request results at all, not even from Seerr, as Silo asks of clients.
A 404 turns them off.
The check never renews the session, so a 401 is tried once more three seconds later, in the background, since the access token may still be renewing at launch.
Any other failure keeps an answer the server already gave, or else counts as a failed check, until the next check.
The answer starts unknown after every reset, so a Silo account shows no request results until the first check answers or fails.

Search, the request page and Request use `GET /api/v2/requests/search` (with the Search page's media type), `GET /api/v2/requests/detail/{media_type}/{tmdb_id}` and `POST /api/v2/requests`.
A series request names the seasons chosen when some are left out.
With every season chosen and none already requested it names none, so Silo asks for every aired season the library doesn't have yet.
For a series the library already has part of, it always names them, on every platform, because Silo refuses the unnamed kind when only seasons still to air are missing.
Approval, quotas, rating limits and where each request is sent stay with Silo.
A title Silo already says can't be requested shows Vivid's own words for its reason (such as Already requested or Request limit reached), and a refusal when you press Request shows the server's own wording.
A 409 or 429 also reloads the page, which then shows what the server reports: requested, unavailable, or the Request button again if the title is still requestable; if the reload fails, the page keeps what it showed.
Every call goes through `optionalSiloV2Request`, so an account that isn't Silo, or a Silo server that only speaks v1, sends nothing.
Search, detail, Request, My Requests and Cancel run only after the status check said requests are on, so a 401 from them renews the session once and is sent again, as an ordinary request's is.
Older v1-only Silo servers have no requests in Vivid; their `/api/v1/requests` routes are no longer used.
An answer from Silo or Seerr that arrives after the account, profile or request source changed is dropped.

Following another profile's request and Silo's Discover rows aren't in Vivid yet.
Silo's search lists a series already in the library as available, and Search leaves available titles out, so its missing seasons are asked for from its own page.
Request More Seasons in a series page's More menu opens the request page, on iPhone, iPad and Apple TV, for Silo's own requests and Seerr.
It shows only when that page would let the viewer ask for at least one season: both read the same rule (`RequestMediaDetail.offersMoreSeasons`), and neither lists specials.
Silo calls a series available once the library has any of it, so for one that still takes requests the page shows Request Series and the season choice; with nothing left to request it says In your library, or Open in Library once the title is found.
Silo takes one active request per series, so while one is open the page shows its status (Requested · Pending, then On the way), and neither the page nor the menu offers more seasons.
The page shows an accepted request at once, and keeps its seasons from being asked for again until Silo or Seerr sends fresh detail, even if the reload after it fails.
Once the library has the requested seasons, or the request is declined, cancelled or fails, the page shows Request Series again if a season can still be requested, and otherwise In your library.
`MoreSeasonsLookup` finds this out with one request for the series' detail, after the page's episodes have loaded and only if the series has a TMDb ID.
The answer is kept in memory for five minutes for that account, profile and request source, replaced whenever the series' request page loads, and dropped when a request for the series is made or cancelled; a page left open with the item showing asks again then (once the player closes, if it covers the page), keeping the item until the new answer, while one without it waits for the next visit, and if the request fails the item is hidden and nothing else is shown.
`SiloRequestsCodingTests` decode the status, search, detail and created-request replies and check the request body, `MoreSeasonsLookupTests` cover the shared rule, the seasons a request names and when the lookup asks again, and `TVRequestSeasonChoiceTests` cover choosing seasons on Seerr and that none is asked for twice.

### My Requests

My Requests lists the requests the signed-in user has made, newest first, as the same poster cards Search's "Available to request" shows, each with its status: Pending, Approved, Available, Declined, Cancelled or Failed.
Silo marks a request completed when its downloads finish, so Vivid also reads the request's `state`: one that is still `processing`, or only `partially_available`, stays Approved until the library has it, and `available` shows as Available.
The request page and the cards read the same `state` (`RequestLibraryState.shownStatus`), so a title My Requests calls Approved says On the way there, not In your library; once the page has found the title in the library it still says Open in Library.
Silo's search and detail leave completed requests out, so there `state` only comes with one that is still open.
Older Silo servers and Seerr send no `state`, so the status alone decides there, as it does for a value Vivid doesn't know.
It uses whichever request source `MediaRequestsSource` picks for the account, so it works the same with Silo's own requests and with Seerr, and the precedence above applies: Silo when its requests are usable, otherwise Seerr.
It opens from the My Requests button on Search, shown where the request results go whenever the account has a request source, and from Settings → Requests, which shows a My Requests row in that case too, including for a Silo account with no Seerr connection.
On iPhone and iPad, a request alert for several titles or a declined request opens it too.
Choosing a card opens the title's request page.
For an available title, Vivid checks the saved library index and any supplied library ID, then searches up to eight server matches by title if needed.
Open in Library appears only when the active profile can read a matching content ID, media type and TMDb ID.
Otherwise the button still reads “In your library”.
Pressing and holding a request that can still be cancelled offers Cancel Request, which asks for confirmation first.
Cancel is offered only for a request that is still pending and is the person's own: on Seerr the signed-in Seerr user's, and on Silo the account's, which covers every profile on it.

On Silo the list is `GET /api/v2/requests/mine` (50 at a time, following `page.next_cursor`), and Cancel is `POST /api/v2/requests/{id}/cancel` with an empty JSON object.
Silo's list holds every profile's requests on the account, and Silo keeps a cancelled request in the list as Cancelled.
A cancel Silo refuses (for example 409 once the request has been sent on) shows the server's wording and reloads the list.
On Seerr the list is `GET /api/v1/user/{id}/requests` (20 at a time, with `take` and `skip`) for the signed-in Seerr user, whose ID comes from the login reply or `GET /api/v1/auth/me`, and Cancel is `DELETE /api/v1/request/{id}`, which removes the request.
Vivid signs in to Seerr with the person's own username and password and never with an API key, so the list is that person's and not an administrator's.
Seerr's list carries no titles or artwork, so Vivid looks each title on a page up once through Seerr's movie or series detail, four at a time, and remembers up to 300 titles for the connection.
A lookup that fails isn't remembered, so it is tried again the next time the title is listed.
Seerr answers 401 both for an expired session and for a request the account may not delete, so a 401 signs in once more and asks again before it counts as a refusal.
The list reloads when it opens, when you pull down on iPhone and iPad, and when a request is made or cancelled on another screen; a cancel also updates Search results and an open request page.
Seerr deletes a cancelled request, so after a cancel there the row is removed, the paging position is dropped and the list reloads from the first page; if that reload fails, the last request appearing again asks for the first page once more.
Silo keeps the cancelled record, so its list is updated in place, unless a page was still loading when the cancel went through, in which case it reloads from the first page too.
A list, a further page or a cancel answer that arrives after the account, profile or request source changed is dropped, and a cancel is never sent for a list loaded under another account.
`MyRequestsTests` cover the Silo routes, queries and bodies (and that Emby, Jellyfin and v1-only Silo accounts send nothing), the Seerr list and cancel, the status and cancel rules, the Calendar Trending actions and the account-switch cases.

## Optional Seerr requests on Apple TV, iPhone and iPad

Settings → Requests sits between Servers and Plugins and holds the Seerr connection.
Enter a URL, username and password.
Local Seerr accounts use their email address; imported Jellyfin/Emby accounts use their username.
Plex-only sign-in is not supported by this form.

Vivid validates the login before enabling Search’s “Available to request” section.
The connection is scoped to the saved server account and viewing profile, with credentials in the current-user Keychain and an isolated ephemeral cookie session.
Disconnect removes the saved connection.
Redirects are rejected; configure the final URL, including any reverse-proxy base path.
A saved password can only be reused when both URL and username are unchanged.

Search, request details and [My Requests](#my-requests) use Seerr’s `/api/v1` endpoints.
Vivid escapes everything in a query's names and values except ASCII letters, digits and `-._~`, because Seerr refuses a search with a reserved character such as a colon or comma left as it is.
Movie requests use the default non-4K destination; series requests ask for all seasons, or for named ones: the seasons chosen when some are left out, and the rest of a series with a season already requested.
Permissions, quotas and destination configuration remain enforced by Seerr.
Without a configured connection, request results are hidden.
On a Silo account, the connection is used only once the server's status check has said [its own requests](#silos-own-requests-on-apple-tv-iphone-and-ipad) are off, not set up or unsupported, or the check has failed.
While the first status check since sign-in or a switch is still running, or when Silo refuses the profile, the account gets no request results (a later check keeps the last answer while it runs), and once the check has said Silo's requests are usable, Silo is used instead.
The mobile app uses this same account-scoped Seerr connection.

Run `scripts/ci/check-seerr-client.sh` for offline authentication, URL validation, query escaping, response mapping, session renewal, request-body, My Requests and cancel checks.
A live configured Seerr instance is still needed to verify its deployment-specific login and how that server handles requests.

The Requests page in Settings uses the `tray.and.arrow.down` symbol.

## Existing connection code

These shared files retain Silo behaviour and dispatch to the active provider’s adapter.
Provider-specific ownership is listed in the [Emby core](cores/emby.md) and [Jellyfin core](cores/jellyfin.md).

<table width="100%">
  <thead>
    <tr><th align="left">Owner</th><th align="left" width="10000">Responsibility</th></tr>
  </thead>
  <tbody>
    <tr><td><a href="../iosApp/iosApp/Networking/ServerRegistry.swift">ServerRegistry</a></td><td>Remembered servers, active server and transitions</td></tr>
    <tr><td><a href="../iosApp/iosApp/Networking/ServerIdentityResolver.swift">ServerIdentityResolver</a></td><td>Read the server&#x27;s advertised display name</td></tr>
    <tr><td><a href="../iosApp/iosApp/Screens/Auth/AuthService.swift">AuthService</a></td><td>Setup checks, login, session installation and profiles</td></tr>
    <tr><td><a href="../iosApp/iosApp/Networking/HTTPClient.swift">HTTPClient</a></td><td>Requests and request-identity boundaries</td></tr>
    <tr><td><a href="../iosApp/iosApp/Networking/MediaServerClient.swift">MediaServerClient</a></td><td>The shape the HTTP client calls on the Emby and Jellyfin adapters, their typed answers, and the mapped item the two cores fill from their own DTOs</td></tr>
    <tr><td><a href="../iosApp/iosApp/Networking/VividAPI.swift">VividAPI</a></td><td>Typed library and app-facing API calls</td></tr>
    <tr><td><a href="../iosApp/iosApp/Networking/ResponseCache.swift">ResponseCache</a></td><td>Cached responses</td></tr>
    <tr><td><a href="../iosApp/iosApp/Screens/Player/PlaybackSessionBridge.swift">PlaybackSessionBridge</a></td><td>Server playback sessions. The main file keeps session state, native start reporting and the Emby and Jellyfin stream helpers; start, planning, progress, stopping and the other workflows are in the <code>PlaybackSessionBridge+&lt;Area&gt;.swift</code> extensions beside it</td></tr>
  </tbody>
</table>

Vivid's screens ask for Silo-shaped `/api/v1` routes whatever the server.
For an Emby or Jellyfin account, `HTTPClient+NativeAdapters.swift` hands the request to that server's adapter after the same identity checks a Silo request gets: the connection must still be the captured sign-in, and an explicit `X-Profile-Id` must be its user.
A `get` that names the model it decodes can take a typed answer: the adapter decodes the server's reply into its own DTOs (`EmbyDTO.swift`, `JellyfinDTO.swift`) and maps it straight to that model, with no JSON object to serialise and decode again.
Item detail, catalogue pages (browse, search, favourites and the watchlist, but not an Emby collection's items), episode lists, Emby's season lists and Emby's episode files answer this way.
An item detail that asks for its trailers and extras (`extras=1`, from Apple TV's detail page) stays on the JSON route, which adds them.
So does one a title's page asks for itself (`page_details=1`), which adds the favourite flag and what the watch route answers, read from the item's own reply, so the page doesn't have to ask for them separately.
Pages asking for the same title at the same moment share that request, but a page that asks after a favourite or watched change was sent from a menu or a page never joins one sent before it.
Silo answers the item, its favourite flag and its watch details separately, as before.
Every other route, and every caller that reads the raw bytes (`requestData`, `getData`), gets the adapter's Silo-shaped JSON as before.
Jellyfin's season lists, and a Jellyfin season's detail when the season may count every version, stay on the JSON route, which recounts them from the grouped episode rows.
`EmbyTypedAdapterTests` and `JellyfinTypedAdapterTests` serve the same replies to both paths and check that they give the same models and send the same requests.
Both paths ignore a fractional `CriticRating` and keep decimal `CommunityRating` scores, including on Apple TV when the detail page requests extras.

`ServerRegistry`, the profile launch preferences and `AuthService` run on the main actor, where SwiftUI reads them, so every change to the saved servers, the active server and the remembered profiles, and every save, happens there, including the steps between awaits in sign-in, profile changes, sign-out and server switches.
At launch, `ServerRegistry.shared` can create the profile launch preferences and migrate remembered profiles.
Saving those preferences can trigger a check of the same registry, so Vivid waits until the current main actor job finishes before notifying widgets and Spotlight on iPhone and iPad or Top Shelf on Apple TV.
It sends one notice for changes saved together, so the check never tries to open the registry while it’s still being initialised.
When Vivid saves the time it went into the background, it sends that notice immediately so the widgets can update before iOS suspends the app.
`AuthService`'s network-only work, such as fetching the profile list and probing a server, stays off the main actor.
Code off the main actor reads the registry's lock-protected snapshots instead.
The request clients read only the active server ID from them; the address each request goes to comes from `TokenStore`, not from the registry's snapshots.
The image pipeline, downloads, profile avatars and player settings also read each server's addresses and the address in use.

Vivid supports Silo as a third-party media provider.
Its transport probes the public `/api/v2/system/info` document for each server base URL.
A supported v2 response selects the native v2 API; a missing discovery endpoint or the older HTML fallback retains v1.
Authentication, service and network failures do not trigger a downgrade.
When a proxy answers discovery for a server that is down (408, 429, or a 5xx other than 501), the request fails with that status, as it would if the request itself had met it, so error pages, downloaded copies and sign-in treat it as a server failure.
A result is reused for 60 seconds.
For up to ten minutes an older result is used straight away while a background check refreshes it; beyond that, requests wait for a fresh check.
Discovery sends no saved account or profile credentials.

The adapter preserves Vivid's existing screens and translates renamed endpoints, collection envelopes, decimal identifiers, catalogue cursors and settings capabilities at the networking boundary.
New-server catalogue windows retain the server's opaque cursor while Vivid keeps its current scrolling behaviour.
Browse filters become v2's JSON rule groups; watch status, favourites, watchlist, HDR and Dolby Vision rules are sent as true/false values and decades as whole-number years, because v2 compares the JSON type as sent.
Genres, content ratings and other text facets stay strings.
Servers read a bare `+` in a query as a space, so Vivid sends one in a search or filter as `%2B` to Silo, Emby and Jellyfin.
Silo's is escaped as each request leaves, after the v2 adapter and its paging have rebuilt the query.
Query values Vivid takes from an artwork address the server sent keep their meaning: a bare `+` there stays a space, and `%2B` stays a plus sign.
`QueryPlusSignTests` covers all three servers.
OpenSubtitles searches, MDBList's cursor and key, and the date Simkl is sent are escaped the same way, and an Emby or Jellyfin address given to an AirPlay receiver keeps the server's own encoding, with only the credential replaced; `OutsideServicePlusSignTests` covers these.
Silo v2 returns the resolution, audio language and subtitle language filter values inside `technical`, and Vivid reads them from there; replies that list them beside the other filters still work.
Older Silo requests retain their v1 routes, including `/api/v1/auth/setup`, `/api/v1/auth/login` and `/api/v1/theme/branding`.
Emby continues through its separate adapter.

Native v2 playback uses the server's installation identity and sequenced progress contract.
Silo saves nothing from a progress report numbered lower than the last one it accepted for that session, so each session's count carries over when requests move to another of the server's addresses, and is dropped when the account, profile or server changes or on sign-out.
A report cancelled by such a move isn't sent again: the next one carries the current position under the next number, so an older position can't replace a newer seek.
The installation identity is read again after the move, and after Silo answers that it changed, so a server that no longer has the session says so and Vivid starts a new one.
Its session-scoped stream references are retained, while account credentials remain request headers.
An AirPlay video receiver can't send headers, so on iPhone and iPad Vivid starts a separate native v2 playback attempt for it without header-authenticated media and hands it a URL carrying the `st` reference, never the account token; Jellyfin and Emby receiver URLs carry the account's access token instead (see [AirPlay video](playback/architecture.md#airplay-video)).
Vivid asks for proxy media origins (`authorized_media_origins_v1`) on its own playback starts when the server advertises them, on native v2 as on v1, except for an AirPlay receiver attempt and on a server whose proxy already failed on this device (see below).
Without that feature a header-authenticated attempt can't use a proxy node, so a server whose routing sends remux or transcode egress only through a proxy would have no route for Vivid.
A plan's stream URL is then either a relative `/api/v2/` path on the API origin, as before, or an absolute `/stream/v3/{session}` URL on a proxy origin, with `/master.m3u8` for HLS and `/segment/{name}` inside its playlists.
Vivid accepts a proxy URL only for the attempt's own session, with no query other than `seek`, and only over https unless the API server itself is plain http.
The proxy gets the account bearer, which is all it reads, and any headers the plan itself names; the `X-Profile-Id` and `X-Profile-Token` headers stay on the API origin.
Subtitles, fonts and every control request stay on the API origin, with the same headers as an API-origin stream.
The first time a proxy plan fails to open or play, or has a URL Vivid refuses, the failure replan reports `sourceRefused` and leaves that plan's key off the attempted list, so Silo answers with the same plan through its own origin, which it does even under proxy-only routing.
That retry doesn't count towards the attempt limit.
Failures about the media or the device, such as a decoder error, skip it, and a second failure of the same plan steps down the route ladder as usual.
A seek re-anchor or a new track, quality or output choice can put the plan back on the proxy, and it then gets its retry again.
The OpenSubtitles embedded-track probe does the same retry when its proxy stream won't open.
Once a retried plan's first frame plays, Vivid stops asking that server for proxy origins until the app restarts, so later plays start on the API origin, as before, rather than waiting for the proxy to fail again; if the server then refuses a start because its routing allows only proxy egress, Vivid asks for proxy origins again straight away.
Download registries and monitors consume every cursor page before reconciliation; file status reports retain the downloaded revision.
Native v2 progress bootstrap stages a complete account/profile replacement before publishing it, preserving pending offline events and downloaded files.
The pages read so far are saved as they arrive, at most about every five seconds, and when the read is cut short, the profile is left or Vivid goes to the background, so the next read carries on from there.
If Vivid closes first, the pages since the last save are asked for again: Silo answers a repeated request ID or cursor from the same snapshot until it expires.
It reads the profile's whole history, so it's skipped, and the saved copy dropped, while the profile has no downloads and no offline viewing waiting to be sent; the first download reads it again.
The older progress flow remains available for v1 servers.

Silo theme music is v2 only.
Detail pages read `themes` from `GET /api/v2/catalog/items/{id}` and play the first song when `GET /api/v2/catalog/themes/capabilities` reports `available` without refusing the profile.
The short-lived audio URL comes from `POST /api/v2/catalog/items/{owner}/themes/{theme}/playback` just before the song plays; a `converted` stream is downloaded to a temporary file first, because it has no length for `AVPlayer` to stream.
A theme grant may be an absolute URL on a proxy node's origin, and Vivid plays it when it's http or https; a root-relative one is resolved against the server like artwork.
These requests carry the normal account and profile headers but never start a token refresh, so a refused theme can't sign anyone out.

Silo scrub previews are v2 only as well.
The player reads `GET /api/v2/watch/{id}/trickplay?file_id=` through the same optional request when a file with video plays through a Protocol V3 plan, unless its version reports `trickplay_available` as `false`, then fetches the signed sheet URLs with no account headers.
Jellyfin's come from the playing item's `Trickplay` member.
Emby's come from the playing item's BIF file at `GET /Videos/{id}/index.bif?Width=320`, read by `Range` with the account's request headers once playback has started; see the [Emby core](cores/emby.md#playback-and-settings).
See the [Silo core](cores/silo.md) for the details.

Naming a missing episode in Next Up is v2 only on Silo too.
The player reads `GET /api/v2/capabilities/unavailable-episodes`, then `GET /api/v2/catalog/items/{season}/unavailable-episodes` when Next Up may have passed over an episode; see [Missing episodes in Next Up](cores/silo.md#missing-episodes-in-next-up).
The series, season and episode pages read the same two routes for the chosen season's episodes still to air; see [Upcoming episodes in a season](cores/silo.md#upcoming-episodes-in-a-season).
Emby and Jellyfin list missing episodes with the others, so they get no extra request.

Silo's advisory age is v2 only as well: its v2 item detail carries `advisory_age` and `advisory_source`, and its v1 detail doesn't.
Vivid reads them from the detail it already loads for a movie or series page and shows them whenever they're there; see [Advisory age](cores/silo.md#advisory-age).

The compatibility work follows the Silo v2 contract deployed from `dd8c474b40d1cc485bf37d3117f7c148a891d4a6`.
Cast and crew identifiers remain strings, watch-state timing fields map to Vivid's existing models, and batched settings use repeated query parameters.
Playback mutation IDs use the server's canonical UUID format, and related-title queries retain a consistent page size within each catalogue window.
Live tvOS checks cover profile selection, title and Spotlight details, and playback; they do not establish exhaustive settings, downloads or server-upgrade coverage.
Vivid does not deploy, administer or modify Silo as part of connecting to it.

The server's display name labels that connection.
It must not replace Vivid's app identity.
Authentication and profile flows remain provider-specific behind the shared sign-in form unless verified otherwise.

## Playback reporting

The platform engine supplies playback state and engine observations.
Vivid owns reporting that state to the selected server; upgrading the engine does not replace the app’s session bridge.

Vivid has no viewing threshold of its own for partial resume progress.
Once an item reaches its first frame it reports the real position, or the saved one until a resume that started early is back at it, and each server applies its own resume rules, as its own apps do: Silo keeps no position under its minimum resume percentage (an admin setting, 5% by default), and Emby and Jellyfin apply their resume settings.
Completion uses Vivid's separate 90%/credits/natural-end rules for both movies and episodes.
See [reporting and completion](playback/architecture.md#downloads-and-external-playback).

For Silo, `PlayerViewModel` runs a periodic progress report every ten seconds from the first frame.
A new item (or a Start Over) that never reaches its first frame reports position zero, which the Silo server ignores; reloads of an item that has already played report its position as before.
`PlaybackSessionBridge` posts position and pause state to `/api/v1/playback/{session_id}/progress` ([`+Progress`](../iosApp/iosApp/Screens/Player/PlaybackSessionBridge+Progress.swift)), sends Protocol V3 route events ([`+ProtocolV3Events`](../iosApp/iosApp/Screens/Player/PlaybackSessionBridge+ProtocolV3Events.swift)), and flushes final progress before stopping the session ([`+Stop`](../iosApp/iosApp/Screens/Player/PlaybackSessionBridge+Stop.swift)).
The Silo server owns playback persistence and watch history; its backend handlers do not belong in the Apple app.
Playback reporting is separate from Vivid's own diagnostics: problem reports and the latest playback record stay on the device unless someone sends them from Settings → Diagnostics, which posts them to the [diagnostics relay](diagnostics-relay.md), not to the media server.

The progress request fields match `blurbery/silo-server` at `d91fd15194d126cf67c85db1e908ddb163fee62d`.
This is a source-contract check, not an end-to-end device test of that server revision.
Preserve the existing client reporting when changing branding, and keep Silo, Emby and Jellyfin reporting separate when extending any provider.

Emby uses native PlaybackInfo negotiation, Ping until an item reaches its first frame and Sessions/Playing reporting from then on, with tick conversion and authenticated playback inputs.
Its account-scoped settings, subtitle wiring, download limits and device-check status are documented in the [Emby core](cores/emby.md).
This does not change the Silo reporting contract.

## Prism

Prism, Vivid's SharePlay Watch Together, has each person play the shared title from their own server, which can be Silo, Emby or Jellyfin and needn't match anyone else's; see [Prism](playback/README.md#prism).
Nothing about a server crosses SharePlay: only the title's canonical metadata and the playback state (play or pause, position, speed and clock readings) do.
The title is found on the active server with its own catalogue and item-detail requests, sent through routes the app already uses, so no provider gains a new endpoint.

<table width="100%">
  <thead><tr><th align="left">Step</th><th align="left" width="10000">Route</th></tr></thead>
  <tbody>
    <tr><td>TMDb ID</td><td>The saved library index of <a href="apple-tv-browsing.md#studios--networks">Studios &amp; Networks</a>, then <code>/api/v1/catalog/items/{id}</code> for the match. No server search.</td></tr>
    <tr><td>Search</td><td><code>/api/v1/catalog</code> with <code>source=query</code>, the title and <code>type=movie</code> or <code>type=series</code>, then <code>/api/v1/catalog/items/{id}</code> for the eight likeliest results (the same name first, then names holding it, then the rest in the server's order), to compare their TMDb, IMDb and TVDb IDs.</td></tr>
    <tr><td>Episode</td><td><code>/api/v1/catalog/series/{id}/seasons/{season}/episodes</code>, then the episode's details for its versions.</td></tr>
  </tbody>
</table>

Silo answers these routes itself, and its search results carry no provider IDs, which is why the details are read.
Emby and Jellyfin answer them through `EmbyAdapter` and `JellyfinAdapter`, each with its own endpoints and authentication; see the [Emby](cores/emby.md#prism) and [Jellyfin](cores/jellyfin.md#prism) guides.
The lookup lives in [PrismServerLookup](../iosApp/iosApp/Playback/Prism/PrismServerLookup.swift) and the matching rules in [PrismContentResolver](../iosApp/iosApp/Playback/Prism/PrismContentResolver.swift).
A signed-out device, or one with Who's Watching or a profile PIN in front of the library, looks nothing up; the join waits, with a banner saying what's needed, and goes ahead once a profile is chosen or the viewer signs in.
A Silo session the server ends during a long Prism pause (its paused timeout) is replaced with a fresh one at the group's position when the group plays.
The other saved profiles aren't searched.

## Adding a provider

The Emby adapter applies the following boundaries; they also govern future providers:

- Identify the provider before selecting its login and API flow.
- Keep provider, server and user identity attached to tokens, requests, caches and playback sessions.
- Translate provider metadata, images, resume positions and playback sources into Vivid's UI and player inputs.
  Decode the provider's replies into its own typed DTOs, and answer the busiest routes with typed models through `MediaServerClient`, with tests that hold them to the JSON route.
- Represent capabilities explicitly.
  A provider without a feature should not receive unsupported requests or expose a misleading control.
- Cancel and invalidate obsolete work when the provider, server or user changes.
  A late response must not overwrite the new selection.
- Handle each provider's realtime events and progress reporting separately.
  Do not assume the same endpoints, credentials, profiles or event schema.
- Preserve the existing Silo connection while developing and testing another provider.

Before advertising support, verify login/logout, library browsing, artwork, resume/progress, subtitles, playback, server switching and relevant failure cases against that provider.
Keep the same physical-device browsing checks for every provider.
