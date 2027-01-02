<p align="center">
  <img src="branding/vivid-mark-silver.png" width="96" height="96" alt="Vivid silver logo">
</p>
<p align="center"><strong>Vivid</strong></p>
<h1 align="center">Plugins</h1>
<p align="center">Set up TMDb, MDBList, Simkl, Trakt and OpenSubtitles, and see what each one adds.</p>
<p align="center"><a href="../README.md">Home</a> · <a href="README.md">Documentation</a> · <a href="../CONTRIBUTING.md">Contributing</a> · <a href="https://github.com/blurbery/vivid/releases">Releases</a></p>

---

Vivid works fine without plugins.
TMDb is built in.
OpenSubtitles and MDBList use a personal API key, and Simkl and Trakt use a short sign-in code.
If your Silo profile already has a tracker connected, you can skip its setup.
This guide walks through setting each one up and what you get once it's connected.

<table width="100%">
  <thead>
    <tr><th align="left">Plugin</th><th align="left" width="10000">What you get</th><th align="left">What you need</th></tr>
  </thead>
  <tbody>
    <tr><td><a href="#tmdb"><strong>TMDb</strong></a></td><td>Trailers, TMDb ratings, Studios &amp; Networks on Home, movie collection rows, the Calendar's Trending titles and the logo on a requestable title's page</td><td>Nothing. It's built in</td></tr>
    <tr><td><a href="#mdblist"><strong>MDBList</strong></a></td><td>Finished movies and episodes sent to MDBList, and your watchlist kept in sync both ways</td><td>A free MDBList account and API key for a new connection</td></tr>
    <tr><td><a href="#simkl"><strong>Simkl</strong></a></td><td>Finished movies and episodes sent to Simkl, and your watchlist kept in step with Simkl's Plan to Watch</td><td>A free Simkl account</td></tr>
    <tr><td><a href="#trakt"><strong>Trakt</strong></a></td><td>Finished movies and episodes sent to Trakt, and your watchlist kept in step with Trakt's watchlist</td><td>A free Trakt account</td></tr>
    <tr><td><a href="#opensubtitles"><strong>OpenSubtitles</strong></a></td><td>Subtitles searched and downloaded from a movie or episode page, or while you watch</td><td>A free OpenSubtitles.com account and API key</td></tr>
  </tbody>
</table>

## Before you start

> [!IMPORTANT]
> Sign in to your server and choose your profile before connecting a plugin.
> Each connection belongs to the server account and profile you're using.

To find the plugins:

- **iPhone and iPad:** open the tab bar by tapping the current page's symbol, tap your profile picture to open Settings, then choose **Plugins**.
- **Apple TV:** select your profile picture in the top bar to open Settings, then choose **Plugins**.

You can leave Vivid for a moment to approve a code or copy an API key.
The plugin's page stays open, even with [Always Ask Who's Watching](server-connections.md#saved-accounts-on-apple-tv-iphone-and-ipad) on, unless you're away for 15 minutes or more.

TMDb and OpenSubtitles come first, then MDBList, Simkl and Trakt under **Watchlists**.
Simkl and Trakt each appear only in builds that include the app registration for that service.

<table width="100%">
  <thead>
    <tr><th align="center">iPhone</th><th align="center">Apple TV</th></tr>
  </thead>
  <tbody>
    <tr>
      <td align="center" valign="middle"><img src="images/plugins/plugins-list.jpg" width="260" alt="The Plugins page on iPhone, listing TMDb and OpenSubtitles, then MDBList and Simkl under Watchlists"></td>
      <td align="center" valign="middle"><img src="images/plugins/tv-plugins-list.jpg" width="460" alt="The Plugins page on Apple TV, listing TMDb and OpenSubtitles, then MDBList and Simkl under Watchlists"></td>
    </tr>
  </tbody>
</table>

> [!TIP]
> Vivid saves your OpenSubtitles key and any MDBList key it manages in Keychain.
> Both sync through Vivid's encrypted iCloud vault for the same server account and profile.
> Enter the key on your iPhone or iPad to save typing it on Apple TV.

Vivid stops polling each tracker when it has no local connection for the current profile.
It checks again when you switch profiles, connect a tracker or receive an MDBList key through iCloud.

## When your Silo server syncs them

This section is only for Silo; on Emby and Jellyfin, Vivid always syncs the trackers itself.
A Silo server can sync MDBList, Simkl and Trakt separately for each viewing profile.
Check the note at the bottom of the plugin page to see whether your server keeps the connection.
One connection on the server works across all the apps and devices that use that profile.

<table width="100%">
  <thead>
    <tr><th align="left">On the server</th><th align="left" width="10000">What Vivid does</th></tr>
  </thead>
  <tbody>
    <tr><td><strong>Already connected</strong></td><td>The page shows <strong>Connected</strong> without asking for a key or sign-in.
    There's no <strong>Sync now</strong>: the server syncs on its own schedule (Silo syncs about every hour and allows a manual sync once an hour), and watchlist changes you make in Vivid reach the tracker straight away through the server.
    The page says when the server last synced anything (history, resume points, favourites or the watchlist), or that its last sync failed.</td></tr>
    <tr><td><strong>Offered but not connected</strong></td><td>For a new connection, Vivid sends your MDBList key to Silo or asks Silo for a Simkl or Trakt sign-in code.
    If Vivid already syncs that tracker itself, it carries on until you connect it on the server.</td></tr>
    <tr><td><strong>Connected later</strong></td><td>When Vivid sees the server connection, it removes its own connection and sync records for that tracker and profile.</td></tr>
    <tr><td><strong>Not offered</strong></td><td>Vivid syncs the tracker itself, as it does on Emby and Jellyfin.</td></tr>
  </tbody>
</table>

For a new connection, Vivid asks Silo to sync watchlist additions and removals both ways and send finished movies and episodes to the tracker.
It also asks Silo to turn off imports of watched history and resume points from the tracker.
If the page asks you to check what your server syncs, the connection worked but the server didn't apply those choices.
Check your server's settings to see which changes it shares.

If Silo doesn't answer when Vivid checks for a connection, Vivid puts its own sync on hold for two minutes.
A fully watched series can stay on Silo's watchlist even when it disappears from view.
Vivid [checks for hidden entries](server-connections.md#trackers-vivid-syncs-itself) before treating them as removed.
On Emby and Jellyfin, a title missing from the server's reply counts as removed only once it's off the watchlist Vivid keeps itself.

**Disconnect** removes the server connection for every app using that profile and keeps your history and lists.
Deleting a saved profile in Vivid leaves the server connection in place.

## TMDb

TMDb (The Movie Database) adds trailers, ratings, Studios & Networks, collection rows and the Calendar's Trending titles to Vivid.
There's nothing to set up: Vivid's TMDb lookups go through Vivid's [TMDb relay](tmdb-relay.md), which uses Vivid's own TMDb key.
**Settings > Plugins > TMDb** shows Status **Connected** with a green dot, and TMDb's logo and attribution.
Vivid deletes any personal TMDb key an earlier version saved, for every saved profile on the device, and the deletion syncs to your other devices.

### What you get

<table width="100%">
  <thead>
    <tr><th align="left">Feature</th><th align="left" width="10000">Where it shows up</th></tr>
  </thead>
  <tbody>
    <tr><td><strong>Trailers</strong></td><td>A Trailers row on movie and series pages, just before Cast &amp; Crew. It shows up to three trailers with the official ones first, and series show trailers for their latest season. Episode pages show their series' trailers. On iPhone and iPad, tapping a trailer asks first: Open plays it in the YouTube app, or on youtube.com if the app isn't installed, and Cancel keeps you in Vivid. On Apple TV they play in the YouTube app, so it needs to be installed.</td></tr>
    <tr><td><strong>TMDb rating</strong></td><td>TMDb's user score on movie and series pages, next to the other badges. It only appears when TMDb has votes for the title.</td></tr>
    <tr><td><strong>Studios &amp; Networks</strong></td><td>A row of up to 20 studio and network logos pinned under the Spotlight on Home. Each one opens a page for that studio or network with Popular TV Shows and Popular Movies (led by what's trending on TMDb this week and filled from its popular titles, without talk shows or anime except on Crunchyroll and Studio Ghibli; each row shows once at least six of your titles match), plus All in Your Library: every title in your library from that studio or network, with a filter.</td></tr>
    <tr><td><strong>Collections</strong></td><td>On a movie that's part of a collection, a row such as "Scream Collection" with the films from it that are in your library, in release order. It appears when you have at least two of them.</td></tr>
    <tr><td><strong>Calendar</strong></td><td>The movies and series under Trending, and the air dates under Upcoming that TVmaze doesn't have.</td></tr>
    <tr><td><strong>Request page logos</strong></td><td>The title logo on the page of a movie or series you can request, which Silo and Seerr don't send.
    A title TMDb has no logo for shows its name as text.</td></tr>
  </tbody>
</table>

<table width="100%">
  <thead>
    <tr><th align="center">TMDb rating</th><th align="center">Trailers</th><th align="center">Studios &amp; Networks</th></tr>
  </thead>
  <tbody>
    <tr>
      <td align="center" valign="top"><img src="images/plugins/tmdb-rating.jpg" width="260" alt="A movie page on iPhone (Jurassic World Rebirth) with the TMDb rating under the year, runtime and genres"></td>
      <td align="center" valign="top"><img src="images/plugins/trailers.jpg" width="260" alt="The Trailers row on a series page on iPhone (The Boys), above Cast and Crew"></td>
      <td align="center" valign="top"><img src="images/plugins/studios-networks-home.jpg" width="260" alt="The Studios and Networks row under the Spotlight on Home on iPhone, showing sample text wordmarks"></td>
    </tr>
  </tbody>
</table>

On Apple TV, the TMDb rating sits after the quality badges, trailers sit just above Cast & Crew, followed by any trailers and extras your server has for the title, and Studios & Networks runs across Home under the Spotlight, six tiles at a time, scrolling sideways to the rest.
With **Episodes & Extras** set to List in Settings > General, on any device, Trailers and Collection are tabs under the title instead of rows.

<table width="100%">
  <thead>
    <tr><th align="center">TMDb rating on Apple TV</th><th align="center">Trailers on Apple TV</th></tr>
  </thead>
  <tbody>
    <tr>
      <td align="center" valign="middle"><img src="images/plugins/tv-tmdb-rating.jpg" width="420" alt="A movie page on Apple TV (Dune: Part Two) with the TMDb rating after the quality badges"></td>
      <td align="center" valign="middle"><img src="images/plugins/tv-trailers.jpg" width="420" alt="The Trailers row on a movie page on Apple TV (Dune: Part Two), above Cast and Crew"></td>
    </tr>
  </tbody>
</table>

<p align="center"><img src="images/plugins/tv-studios-networks-home.jpg" width="760" alt="The Studios and Networks row on Home on Apple TV, showing sample text wordmarks"></p>

<p align="center"><sub>These screenshots use sample text wordmarks in place of the real studio and network logos that the app shows.</sub></p>

Studios & Networks is on from the start.
Its first load happens while Vivid prepares Home after you sign in or set up a profile: Vivid reads your library, with the networks and studios your server lists for each title, and matches it with TMDb, downloading TMDb's lists at the same time, and Home opens once it's done, so the row is already there.
On a large library that can take a minute or two.
Home stops waiting after two minutes, or if the load fails, and the row then appears once it's ready.
After that the saved row loads straight away and Vivid refreshes the matches daily.
On Silo, Vivid can [refresh expiring poster links](apple-tv-browsing.md#studios--networks) sooner, without matching the library again.
It chooses from Netflix, HBO, Apple TV, Disney+, Prime Video, Hulu, Peacock, Paramount+, Stan, BritBox, AMC, FX, Crunchyroll, Hallmark, Pixar, Marvel Studios, A24, Lucasfilm, DreamWorks, Studio Ghibli, Sony Pictures, Warner Bros., Universal, Walt Disney Pictures, DC and 20th Century Studios, and uses the 20 with the most matching titles in your library unless you pick your own.
A studio or network only shows once at least six titles in your library match it.

To choose your own, open **Settings → Home** and choose **Studios & Networks**.
From there you can:

- turn **Show on Home** on or off
- pick six to 20 from **Networks** and **Studios** (fewer only when fewer than six brands match your library)
- use **Reset to Automatic** to go back to Vivid's picks

### Good to know

- Trailers, ratings and collection rows need your server to have identified the title.
  Silo needs a TMDb ID.
  Emby and Jellyfin can also use an IMDb ID, which Vivid looks up on TMDb.
  TMDb's Studios & Networks lists, and the other films in a collection row, are matched with your library by TMDb ID where your server lists one, and otherwise by exact title and year.
  All in Your Library also has every title your server tags with that network or studio, even one with no TMDb ID or year.
- More Like This comes from your server and works without TMDb.
- Collection names and the Calendar's Trending titles and overviews come back in Vivid's language when TMDb has a translation, and in English when it doesn't. Studios & Networks stays in English.
  MDBList, Simkl, Trakt and OpenSubtitles pages and messages follow Vivid's language too.
  See [Localisation](localisation.md).
- This product uses the TMDB API but is not endorsed or certified by TMDB.

### If something goes wrong

- **No trailers, ratings or Studios & Networks.**
  Check you're signed in to a server and have chosen a profile.
  If you have, Vivid's TMDb relay may be busy or over its daily limit, so try again later.
- **No trailers on Apple TV.**
  Install the YouTube app from the App Store.
- **Studios & Networks stopped loading after Vivid closed while it loaded.**
  If Vivid closes twice in a row while Studios & Networks is loading, it stops loading on its own so Vivid can still open.
  With no row saved yet, choose **Try Again** in **Settings → Home → Studios & Networks**.
  Otherwise it tries again a day later, or after an app update.

## MDBList

MDBList keeps your watched history and a watchlist in one place that other apps can use too.
You can send finished movies and episodes to MDBList and sync your watchlist both ways.

### Set it up

1. Open **Settings > Plugins > MDBList**.
   If you see **Connected**, you're all set.
2. Sign in at [mdblist.com](https://mdblist.com) and copy your API key from [Preferences](https://mdblist.com/preferences/).
   If there isn't one yet, generate it there.
   On iPhone and iPad, **Get your free API key** opens the same page.
3. Paste it into **MDBList API key** (on Apple TV, **Personal API key**) and choose **Connect**.
   If the page says your server keeps the connection, Vivid sends the key to Silo for this profile.
4. Look for the green dot beside **Connected**.

<table width="100%">
  <thead>
    <tr><th align="center">iPhone</th><th align="center">Apple TV</th></tr>
  </thead>
  <tbody>
    <tr>
      <td align="center" valign="middle"><img src="images/plugins/mdblist-settings.jpg" width="260" alt="The MDBList plugin page on iPhone, before connecting"></td>
      <td align="center" valign="middle"><img src="images/plugins/tv-mdblist-settings.jpg" width="460" alt="The MDBList plugin page on Apple TV, before connecting"></td>
    </tr>
  </tbody>
</table>

### What you get

If [your Silo server syncs MDBList](#when-your-silo-server-syncs-them), its settings decide what syncs and when.
Here's how Vivid syncs MDBList itself on iPhone, iPad and Apple TV.

<table width="100%">
  <thead>
    <tr><th align="left">Feature</th><th align="left" width="10000">How it works</th></tr>
  </thead>
  <tbody>
    <tr><td><strong>Watched history</strong></td><td>When you finish a movie or episode, or mark one as watched, Vivid sends it to MDBList once your server has saved it. Downloads you watch offline are sent once your server catches up, still with the time you finished unless you started one again first.</td></tr>
    <tr><td><strong>Watchlist sync</strong></td><td>Movies and series you add to or remove from your watchlist in Vivid change on MDBList too, and changes made on MDBList come back to Vivid. If all your movies or all your series, or more than a quarter of either and more than five, suddenly disappear from MDBList, Vivid checks again and then takes no more than ten off your Vivid watchlist at each check, so clearing a long list on MDBList takes a few checks to reach Vivid. The first sync combines both lists, except titles you removed from Vivid's watchlist on Emby or Jellyfin, which are left alone. Titles from MDBList are added when they're on the server you're using. On Emby and Jellyfin this is Vivid's watchlist, not your server favourites, and it also syncs between your devices through iCloud.</td></tr>
    <tr><td><strong>Background sync</strong></td><td>While Vivid is open it checks about every ten minutes, and sooner after you finish something or change your watchlist. Routine checks wait until you close the player. <strong>Sync now</strong> runs a sync straight away, and the MDBList page shows its progress.</td></tr>
  </tbody>
</table>

### What it doesn't do

- Vivid's own sync doesn't bring history from MDBList into Vivid or your server.
  Watched status and resume points still come from your server.
- Marking a whole season or series as watched isn't sent.
  The individual episodes you finish are.
- Marking something unwatched doesn't remove it from MDBList.
- Undo after Mark as Watched doesn't remove it from MDBList either.
- Disconnecting keeps your existing history and watchlist on MDBList.
- Deleting the saved profile clears Vivid's own sync position on this device, so it starts a fresh comparison if you add the profile again.

### If something goes wrong

If [Silo handles sync](#when-your-silo-server-syncs-them), check the status on the plugin page and the settings on your server.
These tips cover Vivid's own MDBList connection.

- **"Check your MDBList API key and try again."**
  Copy the key again from your MDBList Preferences.
- **"MDBList's request limit was reached.
  Sync will try again later."**
  Vivid waits an hour before trying again, and **Sync now** waits too.
- **"Sync finished. … watched items could not be matched or confirmed and will be retried."**
  Vivid matches watched items by their TMDb or IMDb ID (or TVDB for episodes), so titles your server hasn't identified stay unmatched and are tried again later.
- **A watchlist title from MDBList doesn't appear in Vivid.**
  Vivid only adds it when it finds the same title on your server by name and ID.
  If your server names it differently, Vivid tries unmatched titles again about an hour later.
  When both lists stay the same, Vivid checks the matches about once an hour.
  **Sync now** checks them straight away.
- **"This batch is synced.
  More watchlist changes remain for the next check."**
  Each sync changes up to 32 watchlist titles, so a large first sync carries on at the next check, about ten minutes later.

## Simkl

Simkl tracks the movies, shows and anime you watch, and keeps a Plan to Watch list.
You can send finished movies and episodes to Simkl and keep Plan to Watch in step with your Vivid watchlist.

### Set it up

1. Open **Settings > Plugins > Simkl**.
   If you see **Connected**, you're all set.
2. Create a free account at [simkl.com](https://simkl.com) if you need one, then choose **Sign in with Simkl** in Vivid.
3. Approve the connection on Simkl.
   - **iPhone and iPad:** Vivid shows your code.
     Choose **Open Simkl** and enter the code if it isn't filled in, or go to [simkl.com/pin](https://simkl.com/pin) on another device and enter it.
     Sign in, approve the connection, then come back to Vivid.
   - **Apple TV:** scan the QR code with your phone, or go to [simkl.com/pin](https://simkl.com/pin) on any device and enter the code shown.
4. Look for the green dot beside **Connected**.
   When Vivid handles sync itself, it starts the first sync straight away.

> [!NOTE]
> If [your Silo server syncs Simkl](#when-your-silo-server-syncs-them), it requests the code and keeps the sign-in for your profile.
> Otherwise, sign in separately on each device.
> Simkl ends a sign-in's old access each time it's renewed, so one sign-in shared between devices would keep cutting the others off.
> Vivid saves the sign-in details in that device's Keychain, outside iCloud.

Vivid never sees your Simkl password.
When Vivid requests the code itself, it asks for permission to read and update your lists and the code lasts 15 minutes.

### What you get

If [your Silo server syncs Simkl](#when-your-silo-server-syncs-them), its settings decide what syncs and when.
Here's how Vivid syncs Simkl itself on iPhone, iPad and Apple TV.

<table width="100%">
  <thead>
    <tr><th align="left">Feature</th><th align="left" width="10000">How it works</th></tr>
  </thead>
  <tbody>
    <tr><td><strong>Watched history</strong></td><td>When you finish a movie or episode, or mark one as watched, Vivid sends it to Simkl once your server has saved it, with the time you finished. Downloads you watch offline are sent once your server catches up, still with the time you finished unless you started one again first. Episodes are sent with the show's IDs and their season and episode numbers, numbered the way your server numbers them, anime included.</td></tr>
    <tr><td><strong>Plan to Watch sync</strong></td><td>Movies and series you add to your Vivid watchlist go on Simkl's Plan to Watch, and titles you add to Plan to Watch on Simkl come to your Vivid watchlist when they're on the server you're using. Removing a title from your Vivid watchlist takes it off Plan to Watch, as long as you haven't watched any of it. If all your movies or all your series, or more than a quarter of either and more than five, suddenly disappear from Simkl, Vivid checks again and then takes no more than ten off your Vivid watchlist at each check, so clearing a long list on Simkl takes a few checks to reach Vivid. The first sync combines both lists, except titles you removed from Vivid's watchlist on Emby or Jellyfin, which are left alone. On Emby and Jellyfin this is Vivid's watchlist, not your server favourites, and it also syncs between your devices through iCloud.</td></tr>
    <tr><td><strong>Once you start watching</strong></td><td>Simkl moves a title from Plan to Watch to Watching or Completed once you watch it, and Vivid keeps it on your watchlist. Deleting a title from your Simkl library, or marking it Dropped, takes it off your Vivid watchlist.</td></tr>
    <tr><td><strong>Background sync</strong></td><td>Vivid checks Simkl when you open it, a minute or two after you finish something or change your watchlist, and about once an hour while it stays open. <strong>Sync now</strong> runs a check straight away, and the Simkl page shows its progress. Most checks only ask Simkl whether anything has changed, so they use very little of Simkl's daily request allowance. If a check fails, the next automatic one waits, 5 minutes at first and longer each time up to 2 hours, even if you open Vivid again. <strong>Sync now</strong> doesn't wait, except after Simkl's daily limit or while Simkl is limiting Vivid's requests.</td></tr>
  </tbody>
</table>

### What it doesn't do

- Vivid's own sync doesn't bring history from Simkl into Vivid or your server.
  Watched status and resume points still come from your server.
- It doesn't send what you watched before connecting.
  Only what you finish after that is sent.
- Marking a whole season or series as watched isn't sent.
  The individual episodes you finish are.
- Marking something unwatched doesn't remove it from Simkl.
- Undo after Mark as Watched doesn't remove it from Simkl either.
- It never moves a title Simkl already has as Watching, Completed, On Hold or Dropped back to Plan to Watch, and never removes a title you've watched any of.
- Ratings, rewatches, live "now watching" scrobbling and custom lists aren't synced.
- Disconnecting keeps your history and lists on Simkl.
- Deleting the saved profile removes Vivid's own sign-in from this device.
  If Keychain can't delete it straight away, Vivid stops using it and tries again at the next launch or sync.
  If you add the profile again and sign in before then, Vivid keeps the new sign-in.

### If something goes wrong

If [Silo handles sync](#when-your-silo-server-syncs-them), check the status on the plugin page and the settings on your server.
These tips cover Vivid's own Simkl connection.

- **"The Simkl code expired.
  Sign in again to get a new one."**
  Choose **Sign in with Simkl** again.
- **"Simkl didn't allow Vivid to update your lists.
  Sign in again and allow access."**
  Vivid needs permission to update your lists as well as read them.
  Sign in again and allow it.
- **"Your Simkl sign-in has ended.
  Sign in again to keep syncing."**
  Vivid was removed from Simkl's Connected Apps, or the sign-in went unused for six months.
  Sign in again.
  Vivid carries on from where it was for the same Simkl account.
  Movies and episodes you finish in the meantime wait on this device, up to the latest 500, and are sent to Simkl with the time you finished them once you sign in again.
  If you sign in to a different Simkl account, or your Silo server connects Simkl for your profile, they're dropped instead.
  Vivid also keeps your Simkl account's ID with the sign-in on this device, so they can't go to the other account, even if the device loses power while you're signing in.
- **"Simkl's daily request limit was reached.
  Sync will continue after it resets."**
  Simkl gives each account a daily request allowance, shared by every app you've connected to it.
  Vivid stops a little before it runs out and carries on after Simkl resets it at midnight US Eastern time.
- **"Simkl is unavailable.
  Sync will try again later."**
  Vivid couldn't reach Simkl, or Simkl had a problem.
  Vivid waits before checking again, 5 minutes at first and longer each time it fails in a row, up to 2 hours, even if you open it again.
  Choose **Sync now** to try straight away.
- **"Simkl is busy.
  Sync will try again shortly."**
  Simkl asked Vivid to slow down.
  It checks again in 5 minutes.
- **"Simkl is limiting requests from Vivid.
  Sync will try again later."**
  Simkl has paused Vivid's access for now.
  Vivid waits six hours before trying again, and **Sync now** waits too.
- **"Sync finished. … watched items could not be matched or confirmed and will be retried."**
  Vivid matches by TMDb, IMDb or TVDB ID, so titles your server hasn't identified stay unmatched.
  They're tried a few more times, then left.
- **A Plan to Watch title from Simkl doesn't appear in Vivid.**
  Vivid only adds it when it finds the same title on your server by name and ID.
  If your server names it differently, it stays unmatched and is tried again the next day.
- **You also use a Simkl plugin on Emby or Jellyfin.**
  Both can send the same watch.
  Simkl ignores a watch it already has, so you won't see it twice.

## Trakt

Trakt keeps track of the movies and shows you watch, and keeps a watchlist.
You can send finished movies and episodes to Trakt and sync your watchlist both ways.

Vivid uses Trakt but is not endorsed or certified by Trakt.

> [!NOTE]
> Trakt appears in **Settings > Plugins** only in Vivid builds that include Vivid's Trakt app registration.
> Builds without it, such as one you build yourself without your own registration, don't show Trakt at all.
> To build with your own, create an app at [developer.trakt.tv](https://developer.trakt.tv) and set its Client ID as described in the [signing sample](../iosApp/Signing/Local.xcconfig.sample); Trakt's current apps have no Client Secret, and Vivid doesn't need one.

### Set it up

1. Open **Settings > Plugins > Trakt**.
   If you see **Connected**, you're all set.
2. Create a free account at [trakt.tv](https://trakt.tv) if you need one, then choose **Sign in with Trakt** in Vivid.
3. Approve the connection on Trakt.
   - **iPhone and iPad:** Vivid shows your code.
     Choose **Open Trakt** to open Trakt's activation page in your browser and enter the code, or go to [trakt.tv/activate](https://trakt.tv/activate) on another device and enter it there.
     Sign in, approve the connection, then come back to Vivid.
   - **Apple TV:** scan the QR code with your phone, or go to [trakt.tv/activate](https://trakt.tv/activate) on any device, and enter the code shown.
4. Look for the green dot beside **Connected**.
   When Vivid handles sync itself, it starts the first sync straight away.

> [!NOTE]
> If [your Silo server syncs Trakt](#when-your-silo-server-syncs-them), it requests the code and keeps the sign-in for your profile.
> Otherwise, sign in separately on each device.
> Trakt replaces a sign-in's renewal key every time it's used, so one sign-in shared between devices would keep cutting the others off.
> Vivid saves the sign-in details in that device's Keychain, outside iCloud.

Vivid never sees your Trakt password.
A code Vivid requests directly from Trakt usually lasts 10 minutes.

### What you get

If [your Silo server syncs Trakt](#when-your-silo-server-syncs-them), its settings decide what syncs and when.
Here's how Vivid syncs Trakt itself on iPhone, iPad and Apple TV.

<table width="100%">
  <thead>
    <tr><th align="left">Feature</th><th align="left" width="10000">How it works</th></tr>
  </thead>
  <tbody>
    <tr><td><strong>Watched history</strong></td><td>When you finish a movie or episode, or mark one as watched, Vivid sends it to Trakt once your server has saved it, with the time you finished. Downloads you watch offline are sent once your server catches up, still with the time you finished unless you started one again first. Episodes are sent with the show's IDs and their season and episode numbers, numbered the way your server numbers them.</td></tr>
    <tr><td><strong>Watchlist sync</strong></td><td>Movies and series you add to or remove from your Vivid watchlist change on your Trakt watchlist too, and titles you add to your Trakt watchlist come to your Vivid watchlist when they're on the server you're using. The first sync combines both lists, except titles you removed from Vivid's watchlist on Emby or Jellyfin, which are left alone. On Emby and Jellyfin this is Vivid's watchlist, not your server favourites, and it also syncs between your devices through iCloud.</td></tr>
    <tr><td><strong>Once you start watching</strong></td><td>Trakt takes a title off its watchlist by itself once you watch it, and Vivid keeps it on your watchlist. Removing a title from your Trakt watchlist takes it off your Vivid watchlist only while your server shows none of it watched. If all your movies or all your series, or more than a quarter of either and more than five, suddenly disappear from Trakt, Vivid checks again and then takes no more than ten off your Vivid watchlist at each check, so clearing a long list on Trakt takes a few checks to reach Vivid.</td></tr>
    <tr><td><strong>Background sync</strong></td><td>Vivid checks Trakt when you open it (once 15 minutes have passed since the last check), a minute or two after you finish something or change your watchlist, and about once an hour while it stays open. <strong>Sync now</strong> runs a check straight away, unless one started in the last minute, and the Trakt page shows its progress. Most checks only ask Trakt whether your watchlist has changed. If a check fails, the next automatic one waits, 5 minutes at first and longer each time up to 2 hours, even if you open Vivid again. <strong>Sync now</strong> doesn't wait, except while Trakt is refusing Vivid's requests or your Trakt account is locked.</td></tr>
  </tbody>
</table>

### What it doesn't do

- Vivid's own sync doesn't bring history from Trakt into Vivid or your server.
  Watched status and resume points still come from your server.
- It doesn't send what you watched before connecting.
  Only what you finish after that is sent.
- Marking a whole season or series as watched isn't sent.
  The individual episodes you finish are.
- Marking something unwatched doesn't remove it from Trakt.
- Undo after Mark as Watched doesn't remove it from Trakt either.
- Ratings, rewatches, live "now watching" scrobbling, check-ins, collections and custom lists aren't synced.
- Disconnecting keeps your history and watchlist on Trakt.
- Deleting the saved profile removes Vivid's own sign-in from this device.
  If Keychain can't delete it straight away, Vivid stops using it and tries again at the next launch or sync.
  If you add the profile again and sign in before then, Vivid keeps the new sign-in.

### If something goes wrong

If [Silo handles sync](#when-your-silo-server-syncs-them), check the status on the plugin page and the settings on your server.
These tips cover Vivid's own Trakt connection.

- **"The Trakt code expired.
  Sign in again to get a new one."**
  Choose **Sign in with Trakt** again.
- **"Vivid wasn't approved on Trakt.
  Sign in again to try once more."**
  Vivid was declined on Trakt's approval page.
  Choose **Sign in with Trakt** again and allow it.
- **"Your Trakt sign-in has ended.
  Sign in again to keep syncing."**
  Vivid was removed from Trakt's Connected Apps, or Trakt ended the sign-in.
  Sign in again.
  Vivid carries on from where it was for the same Trakt account.
  Movies and episodes you finish in the meantime wait on this device, up to the latest 500, and are sent to Trakt with the time you finished them once you sign in again.
  If you sign in to a different Trakt account, or your Silo server connects Trakt for your profile, they're dropped instead.
  Vivid also keeps your Trakt account's ID with the sign-in on this device, so they can't go to the other account, even if the device loses power while you're signing in.
- **"Sync finished.
  Your Trakt watchlist is full, so some titles weren't added.
  Make room on Trakt or upgrade your Trakt account."**
  Free Trakt accounts can only keep a limited number of titles on their watchlist.
  Vivid tries those titles again a day later, or straight away when you choose **Sync now**, so once there's room they're added.
- **"Your Trakt account has reached a list limit.
  Make room on Trakt or upgrade your Trakt account."**
  Trakt turned down a change because of the same limit.
  Vivid waits a day before its next automatic check; **Sync now** tries straight away.
- **"Your Trakt account is locked or deactivated.
  Check it on trakt.tv."**
  Sign in on trakt.tv to see why.
  Vivid waits six hours before trying again, and **Sync now** waits too.
- **"Trakt is refusing requests from Vivid.
  Sync will try again later."**
  Vivid waits six hours before trying again, and **Sync now** waits too.
- **"Trakt is unavailable.
  Sync will try again later."**
  Vivid couldn't reach Trakt, or Trakt had a problem.
  Vivid waits before checking again, 5 minutes at first and longer each time it fails in a row, up to 2 hours, even if you open it again.
  Choose **Sync now** to try straight away.
- **"Trakt is busy.
  Sync will try again shortly."**
  Trakt asked Vivid to slow down.
  It checks again in 5 minutes, or later if Trakt asks for longer.
- **"Sync finished.
  Trakt didn't confirm … watched items.
  Check them on Trakt."**
  Trakt may have recorded those watches but didn't confirm them: it counted fewer than Vivid sent, or the connection broke after they were sent.
  Trakt keeps every play it's sent, so Vivid doesn't send them again in case they'd show up twice.
- **"Sync finished. … watched items could not be matched or confirmed and will be retried."**
  Vivid matches by TMDb, IMDb or TVDB ID, so titles your server hasn't identified, or that Trakt can't find, stay unmatched.
  They're tried a few more times, then left.
- **An episode is missing on Trakt, or shows up as a different episode.**
  Trakt can number a show's seasons and episodes differently from your server, most often for anime.
  Vivid sends your server's numbers, so those episodes may not match.
- **A watchlist title from Trakt doesn't appear in Vivid.**
  Vivid only adds it when it finds the same title on your server by name and ID.
  If your server names it differently, it stays unmatched and is tried again the next day.
- **You also use a Trakt plugin on Emby or Jellyfin.**
  Both can send the same watch, and Trakt keeps every play it's sent, so you may see it twice.
  Turn off watched-history sending in one of them.

## OpenSubtitles

OpenSubtitles lets you search for and download subtitles when your server doesn't have the one you want.

### Set it up

1. Create a free account at [opensubtitles.com](https://www.opensubtitles.com) and sign in.
2. Open [API consumers](https://www.opensubtitles.com/en/consumers), create a new consumer (call it something like Vivid) and copy its API key.
3. In Vivid, open **Settings → Plugins → OpenSubtitles**.
   On iPhone and iPad, **Get your API key** opens the same page.
4. Paste it into **OpenSubtitles API key** (on Apple TV, **Personal API key**) and choose **Save Connection**.
5. Status shows **Connected** with a green dot.

Vivid only needs the API key.
It never asks for your OpenSubtitles username or password.

<table width="100%">
  <thead>
    <tr><th align="center">iPhone</th><th align="center">Apple TV</th></tr>
  </thead>
  <tbody>
    <tr>
      <td align="center" valign="middle"><img src="images/plugins/opensubtitles-settings.jpg" width="260" alt="The OpenSubtitles plugin page on iPhone, before connecting"></td>
      <td align="center" valign="middle"><img src="images/plugins/tv-opensubtitles-settings.jpg" width="460" alt="The OpenSubtitles plugin page on Apple TV, before connecting"></td>
    </tr>
  </tbody>
</table>

### What you get

<table width="100%">
  <thead>
    <tr><th align="left">Where</th><th align="left" width="10000">How to use it</th></tr>
  </thead>
  <tbody>
    <tr><td><strong>Player on iPhone and iPad</strong></td><td>Tap the Subtitles button and choose <strong>Find on OpenSubtitles</strong>. Check the title, enter a language code such as <code>en</code>, <code>fr</code> or <code>pt-br</code>, then tap <strong>Search</strong>. <code>zh</code> searches for Simplified Chinese (use <code>zh-tw</code> for Traditional) and <code>pt</code> for both European and Brazilian Portuguese. Pick the release that matches your file and Vivid downloads it and switches to it. It shows in the subtitle list as "OpenSubtitles · file name".</td></tr>
    <tr><td><strong>Player on Apple TV</strong></td><td>Open the Subtitles menu and choose <strong>Find on OpenSubtitles</strong> at the bottom. Vivid searches straight away in your subtitle language from Settings → Subtitles, or English. Use <strong>Language</strong> to search in another language, then choose a result. Chinese searches for Simplified Chinese, and Portuguese for both European and Brazilian Portuguese.</td></tr>
    <tr><td><strong>Movie and episode pages</strong></td><td>The Subtitles selector also has <strong>Find on OpenSubtitles</strong>. On Apple TV with <strong>Detail Pages</strong> set to Centre Stage, movie and series pages have it in the <strong>Audio &amp; Subtitles</strong> panel instead, and nothing is searched until you move to that row. The subtitle you pick is used when you start playing. <strong>Auto</strong> shows what your Subtitles settings will pick for that file instead, such as English (Forced), and the selector is there even for a file without subtitles of its own.</td></tr>
    <tr><td><strong>Playback queue</strong></td><td>Each queued title keeps a copy of the selected subtitle in memory for that edition.
You can queue the same film with different subtitles.
A later pick for ordinary Play leaves those entries alone.
Changing profiles, changing the API key or disconnecting invalidates the queued subtitle.</td></tr>
    <tr><td><strong>Next time you watch</strong></td><td>Vivid remembers the subtitle you chose for each title (your 40 most recent), so it comes back when you play that title again. The Subtitles selector on the movie or episode page lists it as "OpenSubtitles · file name" with a tick, so you can see it's kept.
It stays until you choose another subtitle, Off or Auto, disconnect OpenSubtitles or delete the saved profile.
Apple TV may clear these to free up space.
A file in an older regional encoding, such as GBK or Big5 for Chinese or Windows-1252 for French, is recognised by itself. A very short or damaged one can still show wrong characters.</td></tr>
  </tbody>
</table>

This works with Silo, Emby and Jellyfin on iPhone, iPad and Apple TV.

### Good to know

- Each download counts towards OpenSubtitles' download limit.
  Vivid connects with the API key only and doesn't sign in to your OpenSubtitles account, so account allowances don't apply.
- Searches use the title, plus the season and episode for episodes.
  They don't match your exact file, so choose a release that matches yours.
  If the timing is still off, use **Subtitle Delay**: in the player settings on Apple TV, or at the top of the Subtitles popover on iPhone and iPad.
  It moves that subtitle up to 10 seconds either way and remembers the setting.
- If you pick another subtitle or Off in the player while a file is still downloading, your newer choice stays.
- Downloaded subtitles stay on your device.
  Nothing is uploaded to your server.
- Disconnecting removes the key for this server and profile and forgets the subtitle Vivid remembered for each title.
  Disconnecting on another device or deleting the saved profile clears the selection here too.
  Files can remain on the device if removal fails.
- Subtitles your Silo server stores for a file (downloaded, uploaded or made by Silo's AI) don't need the plugin.
  They're listed in the Subtitles menus with the file's own tracks.

### If something goes wrong

- **"Check your OpenSubtitles API key.
  An account may be required by OpenSubtitles for this download."**
  Copy the key again from your API consumers page.
- **"OpenSubtitles' download or request limit has been reached.
  Try again after your quota resets."**
  You've used your downloads for now.
  Try again once OpenSubtitles resets your limit.
- **"Connect OpenSubtitles in Settings > Plugins before searching for subtitles."**
  This profile isn't connected yet.
  Each profile needs its own connection.
- **"The connection or playing item changed.
  Please search again." when saving or disconnecting the key.**
  Sign in to a server and choose your profile first, then try again.
- **"No subtitles found.
  Try another title or language."**
  Try the original title, or another language.

## More detail

Screenshots are from iPhone and Apple TV. iPad looks much the same as iPhone.

[Server Connections](server-connections.md#plugins-on-iphone-ipad-and-apple-tv) covers how plugin keys sync, what's stored on each device and current verification limits.
Seerr requests aren't a plugin: they have their own **Settings → Requests** page, covered in [Server Connections](server-connections.md#optional-seerr-requests-on-apple-tv-iphone-and-ipad).
That page also opens [My Requests](server-connections.md#my-requests), which lists what you've requested through Seerr or a Silo server's own requests and lets you cancel a request that is still pending.
The in-app Privacy Policy under **Settings → About** explains what TMDb, MDBList, Simkl, Trakt and OpenSubtitles receive.
