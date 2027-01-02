<p align="center">
  <img src="branding/vivid-mark-silver.png" width="96" height="96" alt="Vivid silver logo">
</p>
<p align="center"><strong>Vivid</strong></p>
<h1 align="center">App Design</h1>
<p align="center">A consistent interface across Apple devices.</p>
<p align="center"><a href="../README.md">Home</a> · <a href="README.md">Documentation</a> · <a href="../CONTRIBUTING.md">Contributing</a> · <a href="https://github.com/blurbery/vivid/releases">Releases</a></p>

---

Vivid's interface should stay clear, consistent and responsive on Apple devices.
Artwork provides the visual variety; the surrounding controls use restrained colours and readable contrast.

## Design ownership

> [!IMPORTANT]
> **Only blurbery approves Vivid’s design.**
> Do not change the app’s visual or interaction design, branding, animations or documentation layout without blurbery’s prior, explicit approval.
> Contributors and AI tools must preserve the approved design.

Follow the [design ownership policy](../CONTRIBUTING.md#design-ownership).
Reference the owner’s approval in any PR that changes the design; unapproved design changes must not be merged.

## Source of truth

<table width="100%">
  <thead>
    <tr><th align="left">Area</th><th align="left" width="10000">Current implementation</th></tr>
  </thead>
  <tbody>
    <tr><td>Colours</td><td><a href="../iosApp/iosApp/DesignSystem/Tokens/VividColours.swift">VividColours.swift</a></td></tr>
    <tr><td>Layout and motion tokens</td><td><a href="../iosApp/iosApp/DesignSystem/Tokens/VividLayoutTokens.swift">VividLayoutTokens.swift</a></td></tr>
    <tr><td>Type</td><td><a href="../iosApp/iosApp/DesignSystem/Tokens/VividFonts.swift">VividFonts.swift</a></td></tr>
    <tr><td>Button styles</td><td><a href="../iosApp/iosApp/DesignSystem/Controls/VividButtonStyling.swift">VividButtonStyling.swift</a></td></tr>
    <tr><td>First-run components</td><td><a href="../iosApp/iosApp/DesignSystem/FirstRun/FirstRunControls.swift">FirstRunControls.swift</a>, with the fields in <a href="../iosApp/iosApp/DesignSystem/FirstRun/FirstRunTextField.swift">FirstRunTextField.swift</a> (iPhone and iPad) and <a href="../iosApp/iosApp/DesignSystem/FirstRun/FirstRunInputField.swift">FirstRunInputField.swift</a> (Apple TV)</td></tr>
    <tr><td>Glass surfaces</td><td><a href="../iosApp/iosApp/DesignSystem/Surfaces/GlassSurfaces.swift">GlassSurfaces.swift</a></td></tr>
    <tr><td>Page backgrounds</td><td><a href="../iosApp/iosApp/DesignSystem/Surfaces/PageCanvas.swift">PageCanvas.swift</a></td></tr>
    <tr><td>Page chrome scroll state</td><td><a href="../iosApp/iosApp/DesignSystem/Surfaces/PageChromeScroll.swift">PageChromeScroll.swift</a></td></tr>
    <tr><td>Media rails and Apple TV Home rows</td><td><a href="../iosApp/iosApp/DesignSystem/Layout/MediaRails.swift">MediaRails.swift</a>, <a href="../iosApp/iosApp/DesignSystem/Layout/TVHomeRows.swift">TVHomeRows.swift</a></td></tr>
    <tr><td>Navigation, list, search and alert helpers</td><td><a href="../iosApp/iosApp/DesignSystem/Navigation/NavigationModifiers.swift">NavigationModifiers.swift</a></td></tr>
    <tr><td>Vivid identity</td><td><a href="branding/README.md">Branding guide</a></td></tr>
  </tbody>
</table>

`Aurora` is an existing source name.
Use the current tokens and components instead of copying values from another app, platform or old mockup.
Renaming code symbols is separate implementation work.

## Appearance

- Keep the content, selected action and current focus easy to distinguish.
- Use charcoal and black where appropriate, with readable foreground contrast.
- With Increase Contrast on in the device's Accessibility settings, facts, credits and synopses step up from 50, 60 and 72% to 80, 85 and 92%, and change as the setting does.
  Nothing else changes, and with it off nothing does.
  The player's own text and other labels with an opacity of their own don't follow it yet.
  Vivid's approved silver logo works on light and dark backgrounds.
- Settings > General > Language is the first row on iPhone, iPad and Apple TV, and Apple TV's General page opens on it.
  It offers System and the seven supported languages, each named in its own language, and takes effect after Vivid is reopened.
  See [Localisation](localisation.md).
- Vivid uses a black canvas on iPhone, iPad and Apple TV.
  The canvas has no animation, image loading or live blur.
  The loading logo, handoff, the saved-profile picker, first-run setup (the server choice, address and Silo setup pages, and Restore from iCloud on Apple TV; on iPhone and iPad it's a glass sheet), sign-in, Settings and browsing pages all sit on it, before and after login.
  Artwork and playback controls remain visible; playback retains its black canvas. iOS detail pages retain their original artwork-colour and glass surfaces.
  Earlier builds offered Graphite, Black and Native under Settings → General → Themes and saved the choice on the device under `vivid.appearance.theme.v1`.
  Vivid no longer reads that key and doesn't remove it, so a saved choice is left as it was.
  Apple TV's Theme Mode is separate and fades between colours over the black canvas: Spotlight Only follows the Home spotlight's slides, and Adaptive follows whatever has focus on every root page except Live and on the See All, library, collection and studio or network pages pushed over them.
  On Apple TV, General's Appearance group holds Theme Mode, which offers Off, Spotlight Only and Adaptive, described in [Apple TV Browsing](apple-tv-browsing.md#home-and-discovery-spotlight), Spotlight Layout, which offers Centre Stage and Original, described [there too](apple-tv-browsing.md#spotlight-layout), Detail Pages, which offers Centre Stage and Original, described in [its section](apple-tv-browsing.md#centre-stage), and Episodes & Extras, which offers Shelves and List, described in [its section](apple-tv-browsing.md#list).
  In Settings, the pane explains the selected mode and the footer says it applies to every profile on this Apple TV.
  Only Adaptive colours the room behind Settings, using the picture in the pane.
- Theme-aware documentation assets do not mean the entire app supports automatic light/dark appearance.
  Apple TV setup uses the silver Vivid mark and neutral controls; startup assembles its two vector pieces with the Glide animation.
- Preserve aspect ratios, truncation rules and stable layout as artwork loads.
- On Home, Continue Watching and Next Up cards show an episode's series background (on Emby and Jellyfin, the episode's own backdrop if it has one) and a movie's own background, on iPhone, iPad and Apple TV.
  The Home spotlight shows the same background for a slide, so an episode from those rows doesn't fill the spotlight with its episode still.
  Library, the player's On Deck and series pages keep episode stills.
- Reuse spacing, corner radius, typography and motion tokens from the implementation.
- Support readable text, meaningful accessibility labels and Reduce Motion.

## Apple TV layout

Home uses the discovery spotlight and collection-based media rows described in [Apple TV Browsing](apple-tv-browsing.md).
The spotlight's space is 960 points tall, 60 points in from every edge of the screen over a blurred, darkened copy of its own artwork, with rounded sliding cards shown one at a time.
In the Original layout, the default, each is a wide picture 720 points tall, with the logo hanging over its bottom edge and the metadata and overview under it, all on the left and lined up with the original detail page's logo.
The Centre Stage layout has a taller picture with everything in the middle (see [Spotlight layout](apple-tv-browsing.md#spotlight-layout)).
Its native focus targets use a fixed decorative gradient outline, without focus enlargement, parallax or a blurred colour glow.
Ordinary media cards retain native `.card` focus.
The library cards in Library's row draw their own focus instead, growing and lifting on a shadow.
Most Apple TV cards also draw a focus ring: white on the black canvas, and in the focused artwork's colour while Theme Mode is Adaptive (see [Apple TV Focus](apple-tv-focus.md)).
Server artwork uses subject-aware cropping; Spotlight makes no TMDb requests.
Root pages share the black canvas, except Home's first screen with Theme Mode on Spotlight Only and a spotlight on Home, and every root page except Live with Theme Mode on Adaptive (which also covers See All, library, collection and studio or network pages pushed over them), and a tab bar that hangs from the top edge like a notch, with Search and Profile dividers, without a separate corner logo.

When a Home row has more titles to show, a **See All** control follows the last card: a round glass button with a chevron, styled like the detail page's circles, with "See All" directly under it and the pair centred on the artwork. It gains the bright rim and lifts on focus.
It opens a page with the row's title and a grid of seven posters or four landscape cards across.
Continue Watching and Next Up keep their landscape cards, and selecting a Continue Watching episode opens its series at that episode when the series and season are known.
Back returns to the tile.

The bar offers Search, Home, Library, Live, Calendar and Settings/Profile; Library replaces the earlier Movies, Series and For You tabs and is always shown.
Live is off until it's turned on.
Library is one page: a row of library cards above Watchlist, Favourites, Collections and (on Emby and Jellyfin) Playlists sub-tabs, with each library opening on its own pushed page.
Sub-tabs and the Sort, Filter and A–Z pills share one height and the top bar's dark glass with its outline, and their focus is the bar's white outline rather than a white fill.
The notch, its tucked state on a scrolled page and the library row are described in [Apple TV Browsing](apple-tv-browsing.md#tabs-and-catalogue-pages).
Settings opens each category on its own page.
The 1,015-point list sits on the right, with grey panels, inset dividers and a white focus highlight.
A pane on the left shows a picture, title and explanation for the focused row.
Profiles, Add Profile, a profile's own page and About keep the pane, showing what their row on the Settings list shows; opened from Who's watching or first-run sign-in, the profile pages keep a centred column.
Wide pages such as Manage Servers and Addresses use a centred column without the pane.
See [Settings and startup](#settings-and-startup) for the layout and [Apple TV focus](apple-tv-focus.md) for navigation.
More Like This on tvOS uses Home’s Large poster size.
TV captions use one local server/profile setting across Search, Home, Library, library pages, Continue Watching and series episode cards: Title & Year, Title Only or Artwork Only.
Under posters, titles use 24-point medium text and secondary captions use 22-point text, both left aligned and on one line each, so they read from across the room.
Continue Watching, Next Up, the other landscape episode rows on Home and the Library tab's library cards use the same 24-point titles and 22-point secondary captions, on cards that keep their size.
Episodes substitute episode details for the year and keep them with Title Only, because their title is the series name.
Only Artwork Only hides an episode's season and episode line, and rows holding an episode keep room for that line.
Search keeps seven columns across the safe-area width with reduced spacing below its result tabs.
While its field is empty, [recent searches](server-connections.md#recent-searches) show as a row of chips and a bin above the tabs, just under the keyboard's divider line.
Once something is typed, people whose names match show in a [People row](server-connections.md#people) between the tabs and the results, on the same portrait cards and heading style as a title's Cast & Crew rail.
Collections, playlists, studios and networks whose names match show in [their own row](server-connections.md#collections-playlists-and-studios) above it.
Every Apple TV poster grid (Search and its Available to request results, the Library tab, library pages, collection and Studios & Networks pages, the Collections tab and Calendar's day view) shows seven posters across, each about 217 by 326 points.
Home's poster rows and the rails that match them (the Collections row, More Like This, collection rails, Studios & Networks rails and Calendar's Trending rails) show posters 220 by 330 points, and a person's filmography shows seven posters across like the other grids.
Cast & Crew photos are 180 by 270 points.

Detail pages keep their credit, playback-readout and action rows at fixed baselines through loading and episode changes.
Long-pressing Play or Resume opens a native context menu: Start Over when there's something to resume, and Shuffle on a series page.
This works on iPhone, iPad, the Duo and Apple TV.
On iPhone and iPad the menu ends with the [playback queue](playback/README.md#playback-queue) controls when the title can be queued.
Resume on a movie, episode, series or season page starts without asking first, up to seven seconds before the saved position.
On iPhone, the Duo and narrow iPad windows, the row under Play holds Favourite, Watchlist, Watched, Shuffle (series only) and More as 52-point circles over a hairline, in that order.
The circles have no captions, as in the iPad hero (blurbery's decision, 24 December 2026); VoiceOver still reads each action's name, state and hint.
The row is 14 points apart, centred and always on one line: in a narrow window the gaps close, to 4 points at the least, and the circles keep their size.
On movie and episode pages More opens the playback queue controls, with Start Over first when there's something to resume.
An episode that can be resumed but not queued, such as one played before its listed air date, has only Start Over there.
Series and season pages show the same More only while it has something in it, such as Start Over.
When a series still has seasons to request, its page's More offers Request More Seasons, which opens the request page; More goes when it has nothing in it.
When fewer actions are available, the centred row leaves no empty slot.
Turning Favourite or Watchlist on or off gives a selection haptic, as does a movie's Watched (an episode's, series' or season's Watched is a menu); the state loading in doesn't.
Download is not in the row: it stands in the page's top chrome, opposite the X or Back button, on movie, episode, series and season pages (blurbery's decision, 24 December 2026).
On movie and series pages Share stands there with it, the two on one piece of glass with no divider (blurbery's decision, 27 December 2026).
Share has the end by the screen's edge, or the end by the X on the Duo, so it stays put whatever Download shows; in the Duo's side strip the pill stands upright with Share on top.
A title with no TMDb or IMDb ID can't be shared, and its page shows Download alone.
On iPhone and iPad, full width or narrow, Share and Download stand in the top trailing corner, as far in from the edge as the X or Back button is from the other.
On the Duo they take the place Search gives its My Requests shortcut: under the X or Back button in the side strip, moving down with it when widgets make the status area longer, and beside it in portrait on the inner screen, where the status icons have the far corner.
They use the X or Back button's glass at the same size, 44 points and 50 on the Duo, and on iPhone their glass fades out with that button's as the title bar fades in.
They show only once the page has its details, and the X or Back button doesn't move for them.
The Download button is a circle: an arrow to download, a turning arc while a download is being prepared or is waiting, a green tick when it is saved, and an orange warning when it failed.
When downloads are off for the account there is no Download button, and Share alone is the circle; a movie downloaded before they were turned off keeps its button, so it can still be deleted, and a series keeps its own while one of its episodes is downloading.
While a transfer runs or is paused, it widens into a small capsule with a progress ring and the percentage, and the title in the iPhone bar keeps clear of it; beside Share, and in the Duo's side strip, which is barely wider than the circle, it stays a circle with the ring alone.
A series, season or series episode page shows the arrow, a filled arrow circle while the series is monitored and the arc while any of its episodes are downloading.
Tapping, the long press for Download Options, the menus for a running, saved or failed download and the series sheet all work as they did in the row.
"Download started" and "Couldn't start download" show under the button for two seconds.
On Silo, a title opened from a shared link, or Play on… in the menu that opens when Play is held, can offer Where to Watch, a glass panel over its artwork: this device first, then each Apple TV by name, dimmed while it plays something, laid out as the Download Options sheet is, with its glass X, grouped card and round tick (blurbery's decision, 27 December 2026).
The panel is the whole width at the bottom on iPhone and on the Duo's closed screen, where it sits below the side strip's controls, and a centred card where there's more room.
A title started from a phone shows a small glass "From your iPhone" capsule in the Apple TV player's top corner for six seconds.
Episode resume progress sits inside the native artwork button and moves with its focus effect.
The button owns its focus binding, accessibility description and context actions.
Media cards use native `.card` styling; playback readouts retain their existing equal-width icon layout.
Browsing cards retain their watched badges; episode information removes the old NOW VIEWING label and green-check styling.
Long descriptions open separately; they must not push the action row down.
Movie and series pages replace the old Details row with Media Information: separate Video & File and Audio glass panels.
On Apple TV the detail pages' text is sized to read from the couch; the sizes are listed in [Apple TV Browsing](apple-tv-browsing.md#detail-pages).
Video & File uses at most five equal-width columns; each audio track uses at most four.
Column count shrinks for sparse panels, but an incomplete final row retains the same column alignment.
Settings headings remain white at 50 points on Apple TV (40 at the original design size, drawn through `TVSettingsLayout.scale`), with the shared “© 2026 Vivid™” footer.

The player retains Vivid’s controls across both Lucid platform integrations.
On Apple TV, its slim timeline has round subtitle and sliders controls above it, remaining time below, and no separate rewind/play/forward button cluster.
Loading uses four staggered white bouncing dots at screen centre, with static dots for Reduce Motion.
On Apple TV, detail pages, grids, Calendar, Settings and sign-in use the same 12-point loading dots as Choose for me.
On iPhone and iPad, the Home and Calendar refresh pills use 6-point dots.
A series poster on Apple TV shows the 12-point dots over its dimmed artwork while Play/Pause finds its episode, dimmed as a profile picture is while the profile is being added.
The dots inside a first-run button and over a profile picture while the profile is being added stay compact so they fit.
Next Up has a top-right mini-player, bottom-left actions and no On Deck shelf on Apple TV.
The mini-player is the way back to the episode: moving up from the actions puts a white ring around it and Select returns to full screen.
Menu on Next Up closes the player.
For an episode with another one after it, whose credits marker runs to the end of the file, Next Up opens as the credits begin, in place of Skip Credits, with a short countdown to the next episode when Auto-play is on; see [Playback](playback/README.md).
When Next Up skips a missing episode, a line under the episode title says which one isn't available and there is no countdown, on Apple TV, iPhone and iPad; see [Playback](playback/README.md).
When a download is playing, the same line says the episode isn't downloaded.

## iPhone and iPad layout

Full-page loading and buffering use the same four-dot animation as Apple TV.
The dots are 6 points across in compact layouts and 9 points in regular layouts, with spacing and bounce scaled to match.
The bounce travels equally above and below the centre line, and Reduce Motion keeps the dots still.
Downloads and the episode picker place their loading captions below the centred dots.

On Home and Calendar, pulling down 90 points shows four dots in a glass pill centred across the screen.
On supported devices, a selection tick marks the threshold and a firmer tap confirms that releasing started the refresh.
Ease the pull back to less than 90 points before letting go to cancel.
Calendar refreshes the selected page, Upcoming or Trending.
Switching pages or changing the Trending filters dismisses the previous refresh pill.
Collections uses the system refresh indicator alone during a pull.
VoiceOver offers a Refresh action on both screens.

On iPhone, Settings opens with a miniature of Home above the search field, profile controls and four groups of pages.
On iPad, a floating glass sidebar keeps the page list beside the selected page when the window is at least 700 points wide.
Resizing the window keeps the open page, with any page opened from it, whether the sidebar shows or not.
Below 700 points its first screen has Back to the overview; widening the window on the overview opens General.
The [iPhone Duo](#iphone-duo) also shows two columns on its inner screen in landscape.
See [Settings and startup](#settings-and-startup) for the controls on each page.

The mobile app shares the TV feature owners, with touch layouts.
Home, Library, Downloads and Settings use the black canvas.
Movie and series details retain their original artwork-colour and glass surfaces.
Browsing cards use Home’s title size with left-aligned titles and years directly underneath the rendered title, without reserving an empty second title line at the default text size (see [Text size](#text-size)).
The shared Poster Titles setting offers Title & Year (the default), Title Only and Artwork Only across Home, Search, Library and library pages; episode cards retain episode information instead of a year, including with Title Only.
Artwork Only hides it, except that Continue Watching stills, and Next Up stills on Emby and Jellyfin, always keep their series title and episode line.
More Like This, a movie's collection row, Available to request, My Requests and the Collections and Playlists tabs follow the same setting.
The Downloads page uses glass storage and transfer cards, live byte and speed progress, and locally fetched movie or main-series posters.
A downloaded film with more than one edition names its edition after the year, for example "2003 · Extended", in the list, while it downloads and on its own page; a film with one edition shows only the year.
The name is saved when the download is asked for, so downloads from before this, or started on another device, don't show one.
Mobile headings use 30-point rounded bold text and smaller section labels; TV headings stay at 40 points, or 50 in Apple TV Settings.

### Text size

Every iPhone and iPad point size in this guide is the size with iOS's default text size; Apple TV sizes are fixed.
On iPhone, iPad and the iPhone Duo, Vivid's own text follows the Text Size the user picks in iOS Settings, up to xxxLarge, the largest size before the accessibility sizes (blurbery's decision, 16 December 2026).
It never draws smaller than its design size, so the default and smaller text sizes look exactly as they did before, and the accessibility sizes look like xxxLarge.
Text sets its size with `vividFont(size:weight:design:)` or a type-scale token such as `vividFont(.body)` from `VividFonts.swift`; only the exceptions listed below keep a fixed `font(.system(size:))`.
Each size, tokens included, grows along the iOS text style nearest it (11 points as Caption 2, 13 as Footnote, 15 as Subheadline, 17 as Body and so on), so small captions grow more than headings.
Once the text is larger than the default, card and row titles on Home, the detail rails, Library and Collections take a second line instead of truncating, using `vividLineLimit(_:)`, and each rail reserves that line so its cards stay level.
The detail page's metadata pills and the Home spotlight's pills wrap onto more lines instead of dropping pills.
The actions under Play are circles without captions, so the row keeps its size and its one line at every text size.
The Download button in a detail page's top chrome is a fixed-size control like the X or Back button, so its percentage keeps one size too.
Choose for me keeps the captions under its own actions: beside Play on the iPhone Duo's inner screen each action is only its circle's width, so those captions stay at their design size.
In the iPad hero, Play and the unlabelled circles beside it share Apple TV's look: one row of the same glass, which takes its colour from the artwork behind it (blurbery's decision, 22 December 2026).
Play, the selectors and the action circles wrap onto another line once the text has grown, so a long Play label such as German's "Wiedergeben" moves onto its own line with the full width instead of truncating beside the circles.
Play and the playback selector tiles keep their 52-point height as a minimum and grow taller with their text.
Icons inside fixed circles or fixed-width columns, text inside fixed-size controls and columns (such as the player's skip and level labels and the rotated Cast and Crew divider), badges on artwork, avatars, logos, PIN keys, calendar day numbers, the sign-in page's device code, the subtitle text (which has its own size setting) and Apple TV stay at fixed sizes.
Text that uses an iOS text style, such as the Settings forms, keeps the system's full Dynamic Type range.

### Navigation and saved lists

The tab bar is one continuous glass capsule in the bottom trailing corner on iPhone and iPad, in both iPad orientations: 20 points in from the trailing edge and centred 48 points above the bottom of the screen.
It rests minimised, showing only Search and the current tab's symbol in a round white highlight.
Tapping that symbol opens the bar towards the leading edge to Search, every tab and the profile, in that order; picking a tab, Search or the profile (which opens Settings) minimises it again, as does opening a page, a title, the player or one of the tab's own sheets.
With more than one saved profile, touching and holding the profile lists them in a native menu, with the current one ticked.
Choosing another switches to it, after its PIN if it has one, and a signed-out profile opens its account page.
VoiceOver offers the same switches as actions on the profile.
Its PIN pad covers the tabs as Settings does, so Live's preview stops, and a link that opens a title or a video closes it.
Minimised, the symbol carries a VoiceOver hint that it shows all tabs and the profile.
The tabs and Search are symbols and the profile is its picture, so at the larger accessibility text sizes touching and holding one shows its name in the Large Content Viewer, as the system tab bar does.
With more than one saved profile, touching and holding the profile opens its menu instead.
The open bar keeps a 20-point margin at both ends, so in a window too narrow for it the tabs tighten instead of touching the edge.
It floats over the page and stays put while scrolling, so Search and Settings can be opened from anywhere on a page, and closing them shows the page where it was left.
Home pauses the Spotlight timer and progress dot while Search, Settings or the player covers it.
Pages keep room under their content for the bar, so the last row scrolls clear of it.
This is the iPhone Duo's tab bar, on the same rimless glass; beside the Duo's side status bar it stands vertically in the strip instead; see [iPhone Duo](#iphone-duo).
Icons do not expand into text labels or scroll sideways.
Search and the signed-in profile sit outside the main destinations, separated by dividers.
The main destinations are Home and Library, then Live, Calendar and Downloads when they are on.
Live is off by default and is turned on in Settings > Live; it shares one setting per profile with the Apple TV's Live tab.
Its symbol is Apple's broadcast one, a dot with waves on both sides (`dot.radiowaves.left.and.right`), in both tab bars, the iPhone Duo's strip, the settings previews and menus.
Library replaces the earlier Movies, Series and For You tabs and is always shown.
Settings > General > Customise Tab Bar arranges only Home and Library, which both always show and can't be hidden; Downloads and Calendar keep their own show and hide controls, and Live has its switch in Settings > Live.
The saved menu keeps its Movies, Series and For You entries for other clients; moving Library before Home puts Home after all of them, and they keep their own order.
The stage in Customise Tab Bar shows the expanded bar on a miniature of Home.
It reflects the visible tabs, their order and the position of Search and Profile.
After Swap Search and Profile in the same editor, the profile leads the open bar and Search ends it, and Search still shows minimised.
Downloads appears immediately when enabled, without waiting for a server capability response.
Download permissions still apply when the page opens.
Calendar is on by default and always sits just before Downloads.

Search and Profile/Settings are full-screen pages on the black canvas that slide up from the bottom and slide down when closed.
On the iPhone Duo the slide looks the same but is drawn differently, so the page doesn't jump as it lands; see [iPhone Duo](#iphone-duo).
Each has one round glass X at the top left.
Dragging down closes Search or the Settings overview; Settings subpages keep their own back navigation.
Both pages remain portrait on iPhone. iPad Search and Settings support portrait and landscape.
On the iPhone Duo the X moves to the side strip or the top corner, and the inner screen rotates in both pages; see [iPhone Duo](#iphone-duo).
Tapping the search field opens the keyboard.
Search also opens it automatically on a half-folded iPhone Duo in portrait.
In Search and Settings, tapping empty space in the list, dragging the list or pressing Search on the keyboard hides it without clearing the query.
Dragging works even when all the results fit on one screen or there are no matches.
Clear removes the query and leaves the field ready for typing.
Closing Search hides the keyboard as the page starts to slide down.
While the field is empty, the profile's [recent searches](server-connections.md#recent-searches) show as chips with a bin at the top of the page, wrapping onto as many centred lines as they need on iPhone, iPhone Duo and iPad, where the result tabs appear once something is typed.
Movie and series results open above the retained search page, as full-screen pages on iPhone and iPad.
People whose names match show in a [People row](server-connections.md#people) above the results, under the type tabs, on the same cards and heading as a title's Cast & Crew rail, and a person opens their person page inside Search.
Collections, playlists, studios and networks whose names match show in [their own row](server-connections.md#collections-playlists-and-studios) above it.
With Live on and a playlist added, a Live tab stands after Series (approved by blurbery, 2 January 2027).
It lists the channels, what's on now and what's coming up that match, under Channels, On Now and Upcoming, each with how many there are ([Searching Live](server-connections.md#searching-live)).
A channel's row has its logo, its name, what's on with the time left, and its playlist and category; iPad and the open Duo add what's next.
A heading by itself lists everything, and with more than one each starts with up to four rows, with Show All when it has more.
Under On Now and Upcoming the programme's name leads, over the channel it's on, and each moves to its own heading as it starts or ends.
A playlist that couldn't be read says so when nothing was found.
A tap on a channel or on something that's on now opens Live with it playing, and a tap on something to come opens Live with its channel in sight.
Pressing and holding offers Add to Favourites and Add to Group.
On iPhone and iPad a requestable title's page is built from the same parts as a library movie's or series' page: the artwork hero with the title, the pills (year, a movie's running time or a series' seasons, and up to three genres), the age rating and TMDb score when the source sends them, the synopsis, a credit line (Directed by for a movie, Starring for a series) and a Cast & Crew rail.
The request button is the page's Play button, so it has the same glass, with its own rounded shape in iPad's hero, where a library page's Play is a capsule; its symbol and title show whether the title can be requested, is being requested, is pending, on the way, in the library, declined or unavailable, and it is disabled in every state but the first.
It fills the width on a narrow page and is as wide as its title on a wide one.
A press within a second of the page opening is ignored on every platform, so the double tap or second Select that opened the page doesn't send a request; that guard hasn't been tried on screen.
A series whose source lists more than one season shows them under the button as chips (S1, S2 and so on) while it can be requested: they all start chosen, tapping one leaves it out, and a season the library already has whole, or one already requested, can't be chosen.
On Seerr, a series whose open request covers only some seasons keeps the request button, so the rest can be asked for; that hasn't been tried against a Seerr server.
A season Seerr reports as pending or processing counts as requested, and a blocked one can't be chosen.
When the source rules every listed season out, the button is disabled, since a request would ask for nothing.
A series the library has only part of keeps the request button and its season chips while a season can still be requested, on Silo as on Seerr.
Each chip is glass, white while chosen, with a mark after the number: a plus on a season the request will ask for, a tick on one in the library and a clock on one already requested.
They wrap onto as many centred lines as they need, so none is off screen.
With every season chosen and none already requested, the request names none, so the server decides which seasons the whole series means, as before; otherwise it names the chosen ones, and with none chosen the button is disabled.
On Seerr only a season it has none of can be chosen, because Seerr drops a season it has in part from a request; such a season has no mark.
Apple TV's page offers the same choice in a row of chips under its button (see [Apple TV Browsing](apple-tv-browsing.md)).
The rail lists the cast, with the director, then writers and a series' creators ahead of it once a source sends their photos; Silo's own requests send the cast, and the director and creators as names, and Seerr sends writers' names as well.
The cards there aren't buttons, because a request source doesn't say who a person is in the library.
Crew show only when the source sends their photos, which neither does yet, so the rail is the cast for now, and a title whose people all come without photos, such as a long-running series Silo sends no cast for, has no rail; a cast member without a photo among others shows the placeholder.
The page has no navigation bar title or background, so the artwork runs to the top.
Request sources send no logo, so the page asks TMDb, through the relay, for the title's logo (Vivid's language, then English, then one with no words) and shows it in place of the spelled-out title once it arrives; a title with none, or a relay that doesn't have the route yet, keeps the text.
While the title loads, iPhone and iPad show only the loading dots, in the middle of the whole screen.
On Apple TV the page is built from the native movie and series page's parts; see [Apple TV browsing](apple-tv-browsing.md).
On iPhone and iPad a request card's year follows its title directly, whether the title takes one line or two.
When the account has a request source (Silo's own requests or Seerr), a My Requests button styled like a recent-search chip sits where the Available to request results go, on iPhone, iPad and Apple TV (on the iPhone Duo it stands next to the X instead; see [iPhone Duo](#iphone-duo)), and opens [My Requests](server-connections.md#my-requests): the user's requests as the same poster cards, with a status ribbon, where touching and holding a pending request offers Cancel Request.
Playback opens immediately; closing playback leaves the detail page and previous search results in place without dismissing and reopening Search.
Settings retains its own navigation stack.
Accounts use manual server setup and username/password sign-in, [Quick Connect](cores/jellyfin.md#quick-connect) on Jellyfin servers that have it turned on, [Emby Connect](cores/emby.md#emby-connect) on Emby, or [Device Sign-In](cores/silo.md#device-sign-in) on Silo servers that have it set up.
On a Silo server reached through its private network, such as Tailscale, the sign-in page can lead with a one-tap [network sign-in](cores/silo.md#network-sign-in) instead.

Library opens on a row of library cards above the Watchlist, Favourites, Collections and (on Emby and Jellyfin) Playlists page tabs and their Filter menu.
The row has a Libraries heading above it in the style of Home's row titles, which VoiceOver reads as a heading; it shows only while the row does.
When a movie, series or mixed library is available, Choose for me sits beside Libraries, moving below the heading when space is tight.
The picker explains each suggestion using the profile’s Watchlist, Favourites and watch history when available.
Library and Unwatched favour titles outside Watchlist and Favourites that share genres, studios or networks with those picks.
Choosing Watchlist or Favourites limits suggestions to that list.
Type starts on Both and can narrow the pool to Movies or Series.
Both aims for an even mix by suggesting a movie and a series in random order for each pair.
If only one type fits, the picker keeps suggesting that type.
When a title fails the playback checks, another eligible title of the outstanding type gets priority before personal ranking.
A series suggestion shows the season and episode number.
Unless you are resuming an episode or carrying on after the one finished last, Choose for me checks that earlier numbered seasons are complete.
Play opens that episode, and the time limit applies to its selected file.
When Both still needs a movie or series to complete a pair, Vivid looks beyond the current batch within the search limit before offering the other type.
Studio and Network use the same supported brands and aliases as Studios & Networks.
Vivid checks these filters locally so a spelling it has already seen does not exclude other aliases.
The picker remembers recent choices in memory across openings for the same signed-in profile.
Not interested sits beside Save for Later and hides the movie or series on this device for this profile.
Under Play, the action icons sit in equal columns with stacked captions for Save for Later and Not interested.
The icons stay in place when Save for Later changes to Saved.
Reset hidden titles in Filter clears those choices.
Each suggestion uses the usual detail artwork, genre, runtime and Play button.
Swiping up reveals the same artwork glass as movie and series details on iPhone, Duo and iPad.
On iPhone the suggested title fades into the glass bar as you scroll.
Swipe inward from the leading edge to return to Library.
On Duo the actions leave room for the fixed Back button as they scroll past it.
Another keeps the filters, skips titles already tried in this search and opens the next suggestion at the top.
Save for Later adds the movie or series to Watchlist.
The filter menu offers Library, Unwatched, Watchlist or Favourites, a server genre and a maximum of 30, 60, 90 or 120 minutes.
It can also keep to one film or series library, when there are two or more, and to one content rating, when the server reports any.
Clear filters resets every choice.
The first pick has no time, genre, library or rating limit.
The language filter starts at Any and stays in effect across Another.
It shows Original Language when available, or Audio Language for Emby and Jellyfin catalogues without original-language data.
Keep looking checks another batch without changing the filters, while Start Over lets previous matches appear again.
When every label fits whole in an even share of the row, as on iPad and the iPhone Duo's inner screen, the segments split the row evenly; when they don't, as can happen on iPhone, the segment row scrolls sideways with each label at its full width, keeps the selected segment in view, and the Filter button stays fixed beside it.
If no libraries load, the row's place shows the error with Retry, and the lists below still work.
The row holds every movie, series and mixed library once, as landscape cards about 60% of a Continue Watching card's width.
Each card shows the library's own image, or its symbol on a plain tile when the server has none, with the server's name for the library underneath.
Tapping a library pushes a page with a back button, the library's name and the Sort, Filter and A–Z controls over the poster grid.
On iPhone and iPad, each visible catalogue row loads posters two rows ahead at low priority, using the same image size as the cards.
Leaving the row cancels its remaining work.
If more titles can't be loaded while scrolling, the end of the grid shows “Couldn’t load more titles” with a Try Again button, and the page asks again by itself when the device's connection, or a Silo server that had stopped answering, comes back.
Holding a library card picks it up: the row zooms out a little so more libraries fit, the card follows the finger, and holding it near either end scrolls the row.
Letting go drops the card and keeps the row on it.
There is no wiggle mode and no save button; each move saves as it happens.
On Apple TV the same row sits above the sub-tabs, a library without an image shows a collage of its own posters, and the libraries are rearranged with the remote in a grid, as described in [Apple TV Browsing](apple-tv-browsing.md#tabs-and-catalogue-pages).
The row's order is saved per server and profile and syncs through iCloud with the profile's other synced preferences, the same way as Home sections, so rearranging on one device rearranges the others.
Other devices pick it up on their next launch or when the app returns to the foreground, not live; the last change wins, and a library added later appears at the end.
Below the row, the page switches in place between Watchlist, Favourites, Collections and Playlists.
Watchlist and Favourites combine movies and series in one view without Movie or Series pills.
On Emby and Jellyfin, Watchlist shows the title added last first, then titles with no saved date, A to Z; Silo keeps its own order.
On iPhone and iPad their cards show the title and year in the same style as Home's posters.
A Filter menu narrows either list: Show (All, Movies or Series), Original Language (one at a time, Silo only because Emby and Jellyfin do not report it) and Anime (Show everything, Only anime or Hide anime), and Watchlist adds Unwatched.
Show, Original Language and A–Z are sent to the server.
Anime is matched on the device from titles in libraries whose name includes "Anime", the Anime genre, or Japanese animation where the server reports the original language, so an Anime filter loads the whole list.
Unwatched goes by the watched tick on the posters, so it loads the whole list too, and a title whose watched state the server doesn't send stays.
On Apple TV the Filter menu sits beside A–Z in the sub-tab row; on iPhone and iPad it is a round button beside the sub-tabs, with A–Z inside the menu.
On iPhone and iPad the button is always offered, because every list has at least the A–Z choice.
Each list keeps its own filter.
On iPhone and iPad, Library keeps its list and filters, and Calendar keeps Upcoming or Trending, while another tab is open.
They last until Vivid closes or the profile or server changes, and aren't saved.
On Apple TV, an empty Watchlist or Favourites with a filter or an A–Z letter chosen says "No titles match these filters" (see [Apple TV Browsing](apple-tv-browsing.md)).
On iPhone and iPad it says the same, and an empty Collections or Playlists with a filter says "No collections match these filters" or "No playlists match these filters"; each offers a Clear filters button under the text, which does what Clear filters in the Filter menu does.
On Silo, Collections has its own Filter menu with Source, matched on the device: All, Server (collections set up on the server), Shared (personal collections other profiles share into a library) or Mine (this profile's own).
Mine includes the profile's own collections whether or not they are shared into a library.
On Apple TV, iPhone and iPad, a Silo profile's Collections has two headed groups: User Collections (the profile's own and those shared into a library) above the server's Collections, each A to Z, skipping a leading The, A or An.
A Source that matches only one kind leaves a single group, and Emby and Jellyfin show the Collections group alone.
On iPhone and iPad, these cards show the collection's name in the same style as a movie or series name on Home (one line, semibold), with no type line under it (User collection, Collection, or a Silo type such as Smart), because the group heading already says whether it's a user collection or the server's. A collection listed by more than one library appears once.
Opening one of the profile's own collections loads its titles through the catalogue, the same as a shared one.
Emby and Jellyfin collections are all the server's, so Collections has no Source filter there: Apple TV shows A–Z alone, and the iPhone and iPad Filter menu holds only A–Z.
Collections has A–Z too: a name is filed by the same sort key that orders the grid, so a leading The, A or An is ignored, and "#" takes names that don't start with A to Z.
A Source with nothing in it shows "No collections match these filters".
The secondary tabs scroll with each list, including Collections.
Collections combines personal collections with movie, series and mixed-library collections without a library dropdown.
Cached collection sections appear first; library requests run together and publish each completed result instead of leaving the page empty for the slowest response.
A library the profile can't see counts as empty, and one that fails to load leaves the rest on screen, so the page only shows an error when nothing loads: no library collections and none of the profile's own either.
This is the same on Apple TV, iPhone and iPad.
On iPhone and iPad, Silo's Collections reads the libraries the row above it already shows, as Apple TV's does, and asks the server for the library list only when the row has none yet or on a pull to refresh.
Silo signs each library's artwork link afresh in every library list, so asking again on each visit made the row load its artwork again.
A library added on the server shows its collections once the row has it, for example after the next launch, a return to the foreground or Home's refresh, and an open Collections page loads again when the row gains or loses a library.
Pulling Collections down to refresh also asks for the library list, so it finds a new library straight away; that refresh gives the row new artwork links, so its artwork loads again then.
On Apple TV, iPhone and iPad, Library also has Playlists after Collections on Emby and Jellyfin.
Playlists shows the server's video playlists on the Collections cards, A to Z, with A–Z and no Filter, and a playlist opens on the collection page with its titles in the playlist's order.
A collection's or playlist's page has Play at the end of its count line, which starts the first title you haven't watched and queues the rest (see [Playback queue](playback/README.md#playback-queue)).
An episode in a playlist shows its series' poster and title and its "S1 E2 · Title" line in the year's place, and opening it opens the episode.
Silo has no video playlists, so it has no Playlists tab, and a device left on Playlists from an Emby or Jellyfin account goes back to Watchlist.
On iPhone and iPad, an empty Playlists says "No playlists".
See [Playlists](server-connections.md#playlists) for what each server is asked.
Recommendations are not a Library section.
A library page opens its catalogue directly, with native Sort and Filter menus and an A–Z menu at the right of the same control row.
On iPhone and iPad a round Search button beside A–Z opens Search over the page, because the tab bar is hidden there.
It's left out when the menus leave no room for it, as with large text or long labels on iPhone, so they never move or shrink.
Choosing a letter or All sets the sort to Title A to Z, and changing the sort keeps the selected letter.
On iPhone and iPad, when a filter leaves a library page empty, its "No items found" state offers a Reset filters button that does what Reset filters in the Filter menu does, keeping the sort and the A–Z letter.
The library is chosen from Library's row, so the page has no library selector.
Music and pinned library destinations are excluded from the Apple menu and its editor.
The client no longer reads, caches or retries navigation-shortcut preferences; older cache entries are discarded while card settings and supported tab order remain.
Emby also removes retired shortcut rows from the current account’s local settings without changing its playback preferences.
Legacy Recommended/Library/Collections landing pages are removed; direct library links open the catalogue grid. iOS startup no longer fetches library-section landings, their artwork or the obsolete recommendations feed.
The full Home cache, current Spotlight and normal browse-page caches remain. iOS Spotlight reads Emby metadata from the shared persistent Home cache, including parent-series metadata for episode slides. iOS episode lists no longer request unused per-episode favourite states; tvOS uses the flags of a freshly fetched episode list for its menus and looks up the rest.
Season-page caching remains unchanged.

Calendar, on iPhone and iPad, switches between Upcoming and Trending with the same glass control as Library's page tabs.
Upcoming lists new episodes of series from the profile's Continue Watching, Next Up and Watchlist, and series it's caught up on, for the next 90 days, grouped by day under a two-week strip whose dots mark days with episodes.
If the day or the time zone changes while Calendar is open or Vivid is in the background, the days that have passed go and the page loads again, on Apple TV too.
Each row shows the series poster from the server, the season, episode and title, the air time and where the series came from, and opens the series.
Air times come from TVmaze through Vivid's relay (see [TMDb Relay](tmdb-relay.md)) as UTC times and are shown in the device's time zone and locale, so a 9 pm US episode appears the next day in Australia.
A streaming release with no set time keeps its listed day, and a series TVmaze doesn't know, or can't answer for at the time, uses TMDb's next air date, also without a time.
Ended series are skipped, a show in two libraries is listed once, and each series shows at most six episodes.
On Emby and Jellyfin, the Calendar asks the server for up to 50 episodes in progress and 200 in Next Up itself, whether or not Home shows those rows, because Home loads only 20 of each.
Next Up is ordered with the most recently added episode first, so a finished show whose new season has reached the server is found even when the server lists it far down Next Up.
Silo's Continue Watching and Next Up come from Home.
A series the profile has watched every available episode of leaves Next Up, so Upcoming also reads the server's watch history (Emby's and Jellyfin's played episodes, newest first, and Silo's `/api/v2/history`) and adds the series watched in the last 60 days, labelled Continue Watching.
History is read a page at a time until it reaches past 60 days, up to four pages (800 played episodes on Emby and Jellyfin, or four of Silo's pages), so a very busy profile can look back less far.
One with nothing coming in the next 90 days simply lists nothing, and a Silo server without the v2 history list, or one that refuses it, adds none.
Silo keeps a play in history after its episode is marked unwatched, so a Silo series whose history card says it isn't finished and has no episode still watched doesn't count as caught up; marking a show unwatched takes it off Upcoming at the next visit unless it's still in Continue Watching, Next Up or the Watchlist.
A card without episode counts is kept, so a Silo server that doesn't send them keeps the old behaviour.
Up to 40 Continue Watching series are kept, carried-over and caught-up ones included, with up to 15 of those places kept for caught-up shows so a long Next Up doesn't leave none, and at least 20 of the Calendar's 60 places stay for the Watchlist.
Each series' air dates are kept on the device for that profile and looked up again after 12 hours, or after 30 minutes when TVmaze or TMDb was busy, with the saved ones still showing meanwhile.
Every visit still reads the profile's Continue Watching, Next Up and Watchlist and rebuilds the list from them, so a series added or removed shows or goes straight away, and only new or due series are looked up.
If one of those reads fails, that source's series from the last visit stay rather than dropping out; a failed history read keeps only last visit's caught-up shows, and never fails the list on its own.
A series finished longer ago is checked for new dates too, on every server, while it hasn't ended.
Once a day the Calendar reads the profile's fully watched series (up to 2,000) and looks up the ten it checked longest ago.
If that daily read fails, the shows already found stay and it's tried again after an hour.
One with an episode in the next 90 days joins the list as a caught-up show, in up to ten places beside the 60.
Pulling down looks every series up again.
Trending is kept on the device too.
It refreshes after six hours for a complete read, on the next visit after an incomplete read or about 0.7 seconds after the last change to the active filter.
The saved Calendar is in the app's caches, and deleting the saved account removes it.
It starts again when Vivid's language or the device's time zone changes, because TMDb's episode names and Trending come in Vivid's language and the saved days are local.
TMDb's and TVmaze's dates are always read, and TMDb's date filters always written, as Gregorian dates in the device's time zone, while the month grid and the dates on screen follow the calendar the device is set to.
A day is counted from its own start, so the strip, the month grid and the season check stay right where clocks go forward at midnight and after a 25-hour day.
A file saved by a version that read those dates in the device's calendar has no `datesAreGregorian` mark, so on a device set to another calendar it keeps only the episodes with an exact time, once, and everything is looked up again.
Trending leads with Popular Series and Popular Movies, TMDb's most popular titles that came out in the past year, which have no date badge, then its most popular series premiering and movies releasing in the next 60 days; the Movies and Series filters each show one grid, the popular titles first and then the ones coming; choosing a title opens its library page when the profile has it, or its request page when the account has a request source.
On iPhone and iPad either page zooms out of the poster and back into it, as a title does from Home.
A title the profile's library already has carries an In library ribbon in the poster's top corner, where a coming title has its date; a title with both shows the date with the ribbon under it.
With neither, a sheet shows its poster, date and overview.
On iPhone and iPad the sheet looks the title up again while it's open: if the saved library index then has it, the sheet adds Open in Library, and otherwise, if the account then has a request source (Silo's own requests or Seerr), Request Movie or Request Series; either closes the sheet and opens that page over Calendar.
On Apple TV the sheet has no buttons, and Menu closes it (see [Apple TV browsing](apple-tv-browsing.md)).
The round calendar button opens a month view for the page it's on, with arrows through the months that page covers and the month and arrows in the sheet's bar, so a six-row month never pushes into the close button.
Upcoming's month marks days with new episodes and jumps the list to a picked day.
Trending's marks release days for the coming titles its filter shows, not the popular ones that are out already, and narrows Trending to the picked day's coming titles, with Show all to go back.
Trending's Filter button, at the end of the All, Movies and Series row, leaves out or keeps titles by country of origin and genre, and can hide anime.
On iPhone and iPad it's a glass capsule with a badge counting the groups that are on; on Apple TV it's a Filter pill that reads Filter · 2 when two are on.
It opens a native menu: Country and Genre each offer Hide or Only show above a list to tick, with the ticked ones first, then Hide anime and Clear filters.
Ticks keep the menu open, and nothing ticked means no filter.
The groups combine, so hiding Japan and India while showing only Comedy works, and Bollywood is the country India.
Anime is Japanese animation, by original language or country of origin, as Studios & Networks counts it, so Japanese live action stays.
TMDb numbers movie and series genres separately, so each genre maps to both where it can; series have no Horror, Romance, Thriller, History or Music genre, so showing only those leaves no series, and movies have no Reality.
While a filter is on, a line under the row says what it does, such as "Hiding India and Japan · Hiding Horror".
It applies to all four rails, the Movies and Series grids, the day view and the month's marked days, but not to Upcoming.
A change shows at once from the titles already loaded, and Trending reads its lists again for it shortly after the last tick; how "Only show" and "Hide" read TMDb is in [the relay guide](tmdb-relay.md#the-trending-filter).
After loading, an empty list with a filter on says "No titles match these filters" and offers Clear filters.
Without a filter it says "Nothing coming soon".
If either list for the selected category failed or was incomplete, the empty view says "Couldn't load what's coming" instead.
All counts failures in either category.
The prompt is "Pull down to try again." on iPhone and iPad and "Try again in a moment." on Apple TV.
An empty day says "Nothing coming out that day" with Show all to go back.
Apple TV keeps that day open even if all four lists are empty, while iPhone and iPad show the overall empty view in that case.
The filter is saved per server and profile and syncs through iCloud with the profile's other synced preferences.
If the viewer changes the filter while iCloud sync fetches records, applies account changes or retries a save after a conflict, the app counts that as an edit even if the viewer changes it back.
Air times are looked up the same way on Silo, Emby and Jellyfin, because the Calendar only needs each series' TVDB, IMDb or TMDb ID; only how it reads Continue Watching and Next Up differs, as above.
On iPhone and iPad, Settings > General > Notifications > New Episode Alerts offers Off, When It Airs, When Available on My Server and Both.
An existing On setting becomes When It Airs.
Request Alerts is a separate switch for My Requests.
Both controls default to off and stay on this device for the selected server and profile.
Turning on alerts asks for notification permission.
If iOS blocks notifications, Open Settings takes you to Vivid’s notification settings.

Availability alerts check the active profile’s library when Vivid opens or returns to the foreground, normally at most every 30 minutes.
There is no push service or background availability check, so an alert can arrive late or a short window of availability can be missed.
Vivid silently records what is already playable on the first successful check.
Vivid tracks numbered episodes in Upcoming for the 14 days before and after their scheduled date.
Each refresh checks up to eight seasons.
Settings keeps showing saved alert choices when iOS blocks delivery, so you can turn them off.
A grouped alert covers every episode in the group, while separate requests for the same series can each trigger an alert.
Each check of My Requests makes at most two request alerts, one for what's ready and one for what was declined.
A single ready title gets its own alert, headed by the title with "Your request is ready to watch.", and a Play button when the notification is held or pulled down.
Several at once share one alert, headed by their titles with, for example, "3 requests are ready to watch.", and opening it shows My Requests.
A declined request is headed by the title with "Your request was declined.", or by the titles with the number declined, and also opens My Requests.
It gives no reason.
Episodes arriving together for one series share an alert that opens the first matching episode still playable when tapped.
[Request checks](server-connections.md#availability-alerts) can take several visits to cover a long list.
Alerts for new episodes on the server never show titles, even without a PIN.
Request alerts follow the PIN rule New Episode Alerts use, described below: a profile with a PIN, or one Vivid can't be sure about, gets "A request is ready to watch." or "A request was declined." with no heading.
Silo's My Requests covers every profile on the account, so a request made by another profile is named only when that profile has no PIN either, and one Silo recorded no profile for is never named.
When any of those profiles gets a PIN, is removed from the device or can no longer be checked, request alerts already shown that name its titles are cleared, and one still on its way changes to the plain wording.
Vivid starts no new availability checks while the saved profile picker or return lock is up.
When either appears, Vivid cancels the scan and discards late results, although a server request already in progress may finish.
A tap waits for profile selection, unlock or the player to close, then checks the library item again before opening its details.
Play on a request alert waits for and checks the same things, then starts the film, or for a series the episode its page's Play would start, resuming where it was left.
If that episode can't be found or played, Play opens the series page instead.
If several alerts are tapped, the latest tap takes priority.
If the picker interrupts a lookup, Vivid checks the link again after the same profile unlocks.
An unverified availability link leaves a queued search alone.
A Calendar episode and a request for its series can each trigger an alert because one opens the episode and the other opens the series.
A failed server check can retry the next time Vivid comes to the foreground.
When iOS blocks notifications, both controls show the saved choices and let you turn them off.
A stale link, another profile or an unreachable server leaves the item closed.

Broadcast reminders work independently of library availability.
An episode with a TVmaze time notifies at that moment, even after a time-zone change, and one with only a day, such as a streaming drop or a TMDb date, notifies at 9:00 that morning.
An episode that has already notified, even if the notification was swiped away, isn't announced again if its time moves by less than 36 hours, such as when TVmaze adds a time to a day-only date or after a time-zone change; a postponed episode is announced on its new day.
Vivid keeps which episodes it announced, and when, on the device for each profile for 30 days, and deleting the saved profile removes the list.
Several episodes of a series at the same moment, such as a season drop, share one notification, for example "3 new episodes of Season 2".
Each notification shows the series title with the episode's season, number and name when known, and opens the series page.
With [Hide Episode Titles Too](playback/README.md) on, the Calendar's rows and these notifications leave the name out ("S1 · E5"), and VoiceOver doesn't read it.
Changing that switch rewrites the notifications already scheduled, with the same IDs and times, and leaves the ones already shown as they are.
For a profile with a PIN, Vivid's own or a Silo profile PIN, it says only "New episode" and "A new episode is out." (or how many), so nothing about what the profile watches shows on the Lock Screen; tapping it still opens the series once the profile is unlocked.
When a profile gets a PIN, set here, through iCloud or in Silo, its notifications already scheduled change to that wording and the ones already shown that name a series are cleared, even before the Calendar has loaded; other profiles' notifications stay as they are.
Removing the PIN brings the names back the next time the notifications are planned.
Only the next 14 days are scheduled, at most 20 notifications, leaving room within iOS's 64 pending notifications for downloads.
Rescheduling compares Vivid's pending episode notifications with the list, so nothing is duplicated, and download notifications are never touched.
Signing out, deleting the saved profile, switching server or profile (including a switch that lands on the profile picker) and turning the switch off remove the pending notifications, and the next profile gets its own when its switch is on.
The return lock's profile picker on the same server leaves them, since that profile is still signed in.
Signing out and switching server or profile also clear notifications already shown for another profile, whose links would open a series that profile can't find.
While the Calendar hasn't loaded the current profile's list yet, such as straight after launch or after a time-zone or language change empties its saved list, the pending notifications stay as they are, apart from a new PIN or Hide Episode Titles Too taking out their names, and the list is refreshed straight away.
There is no background refresh: when Vivid opens or comes back to the foreground it refreshes Upcoming the same way a Calendar visit does, at most every 30 minutes, so times that change while Vivid stays closed aren't picked up until then.
It refreshes straight away, whatever the 30 minutes, after turning the switch on, signing in or changing profile, and while the Calendar's list isn't loaded for the current profile.
Vivid builds broadcast reminders on the device from the saved Calendar.
Apple TV has its own Calendar root after Library, described in [Apple TV Browsing](apple-tv-browsing.md).

Download notifications and the downloads Live Activity follow the same PIN rule, for the profile the downloads belong to rather than the one in use.
For a profile with a PIN, a finished download says "A download is ready to watch offline.", a failed one says "Download failed", and episodes queued by series monitoring give only how many.
The Live Activity shows "Download", or how many there are, in place of the title and episode, on the Lock Screen and in the Dynamic Island, and setting a PIN while a download runs changes it straight away.
When Vivid can't tell whether the profile has a PIN, such as when the Keychain can't be read, it uses the same wording.
Other profiles' downloads keep their titles, and tapping either still opens the Downloads tab.
That closes a title page, Search or Settings that was open over the tabs, and waits for an open video to close first.
Straight after launch it also waits until the saved downloads have been read.
With the Downloads tab hidden, the tap selects Home and leaves whatever is open over the tabs.

Search, library pages, Watchlist and Favourites keep three posters per row on iPhone, filling each available cell rather than capping posters at 120 points. iPad grids adapt to the current window width.
Search uses smaller, readable result captions with truncation for long titles; this does not change Home poster preferences.
Poster widths fit their grid cells so orientation and Split View do not overlap cards.
Watchlist and Favourites retain three columns on iPhone.
The iPhone Duo's inner screen shows six posters across in landscape and four in portrait in all of these grids; see [iPhone Duo](#iphone-duo).
On iPad, Search, library pages, Watchlist, Favourites and collection poster grids use the available window width to fit evenly sized posters with small gaps in portrait, landscape and Split View.

The Library tab, its library row and hold-to-rearrange, the pushed library pages and the Home and Library tab bar editor were checked in the iOS simulator only.
None of it has been checked on a physical iPhone or iPad, and iCloud sync of the library order between devices has not been tested.

### Live on iPad and the open iPhone Duo

Live is an optional tab, off until it is switched on in Settings > Live, that turns a collection, a whole series, a studio or network, or a person into a channel whose titles play back to back by the clock.
A page at least 700 points wide, which is an iPad window of that width or the Duo's inner screen in landscape, gets the layout described here; anything narrower gets the iPhone one.
The page's own width decides, so folding the Duo, Split View and resizing a Stage Manager window all follow one rule, and the preview keeps playing through the change.

- **The top:** as on Apple TV, a poster stands at the leading side, the preview at the trailing side and the words between them on their centre line.
  The preview is 36% of the page wide (41% under 1,000 points, which covers the open Duo) and black until a channel is chosen.
  The poster is the movie's or series' own and as tall as the preview.
  The words are the channel's name, the title's logo, its episode or year line, its times with how long is left, and its overview.
  A series channel that still has its series' name leaves the channel's name out, because the logo already says it.
  There is no artwork behind them.
  Silo's lists carry a poster 300 pixels wide unless asked for large artwork, which only Apple TV does, so the larger one is read from the title's own page.
  While nothing plays, the top describes what's on the first channel.
  With no channels it says "Nothing on yet" and what Live is for.
- **The preview's buttons:** Start Over and AirPlay stand in one bottom corner and Full Screen in the other, only while something plays.
  Once the viewer has started a title over or opened a later one, Start Over and AirPlay give way to Back to Live.
  A tap on the preview opens what's playing full screen, which is Vivid's normal player.
- **The guide:** the now line divides it.
  On its leading side each channel's tile, its name and what's on stay put, the same row a playlist's channel has; on the other the rest of the evening is drawn to scale, each later title on its channel's line at its start time, with the hours along the top.
  The tile shows the logo of the title that's on, or its backdrop when it has no logo, or Live's plain symbol.
  The channel that's playing has a lighter shape behind its row and still bars after its name.
  Add Channel is the last row, with a plus on a fainter tile and how many channels there are of the ten at its end.
  The now line, the clock and the hours stand where a playlist's do, and beside the iPhone Duo's side strip the preview stands close to the strip for My Channels as for a playlist, so nothing moves between the two.
  The drawing is the one Apple TV uses, under a single scroll view that locks to the direction the finger starts in, with the system's own momentum and bounce.
  A tap on the clock returns to now.
- **Presses:** a tap on a channel plays it in the preview, part-way in where its timetable is, and a second tap opens it full screen.
  A tap on a later title opens its sheet with Watch Now.
  A press and hold anywhere on a channel's row, or a secondary click, opens the channel's menu: the native menu posters and episodes have, lifted from the channel's tile, its name and what's on.
  It offers Start Over, Back to Live once the viewer is behind, Edit Channel, Shuffle Again except for a series in order, Move Up, Move Down and Remove.
  When the menu closes the row is set down where the channel now is, and a removed channel's row just fades.
  A hold never also counts as a tap, the menu never opens while the guide is moving, and a touch that stops the guide presses nothing.
  A channel that couldn't load tries again when tapped.
- **The clock:** the now line and the hours follow the real clock while the page is open, and the words at the top say how long is left.
  When a title ends its row moves on by itself, and later titles keep arriving at the far end.
  The guide's place is kept as a distance ahead of now, so time passing never moves it, interrupts its momentum or takes it from under a finger.
  Coming back from the background reads every channel again for the present moment.
- **Larger text:** the words at the top grow with the text size and give up the overview, then the channel's name, before anything is cut off.
  The guide's rows, tiles and words grow by half as much, because the names and what's on share one column of fixed width and growing them all the way leaves no room for the title; its widths and scale stay, so it still lines up with the preview.
- **VoiceOver:** each channel is one element that reads its name, what's on and the time left, and is marked selected while it plays.
  Swiping up or down moves through its titles, and the guide with them: every channel then reads its title and start at that moment, a double tap opens a later title's sheet, and the guide stays at that moment until it has passed.
  Its actions are the channel menu's: Start Over, Back to Live, Edit Channel, Shuffle Again, Move Up, Move Down and Remove.
  Scrolling with three fingers moves a screen at a time and reads the time now beside the now line, which is the moment the channels then read, and while the guide is scrolled on, a Now button returns it.
- **Adding a channel:** Add Channel, the guide's last row, opens a sheet with a search field and four kinds: Collections, TV Series, Studios & Networks and People.
  Choosing one opens its set-up, with its line-up, Name, Shuffle or In Order for a series, Unwatched Only and, when it holds films, Tonight's Film.
  Something that is already a channel is marked In Live and opens as Edit Channel does.
  Live holds at most ten channels, and Add Channel goes once it has them.
  The iPhone page uses the same sheets.
- **Folding and resizing:** the page's width picks this layout or the iPhone's, and the player and the open sheet belong to the page above both.
  Folding the Duo, resizing a window, or the first playlist arriving from another device changes the guide under a sheet and keeps a half-finished set-up, with its name and options, as it was.
- **A set-up that can't be saved:** when another device has taken the last place meanwhile, the sheet stays open with everything that was chosen and says why under its main button.
- **Hardware keyboard:** the channels and Add Channel take the keyboard's focus, and Return or Space presses the focused one.
- **The Duo's side strip:** in landscape the page keeps to the width beside the strip and takes its proportions from that width.
  Live never sends the Duo a rotation request.

The iPad and open Duo page was checked in the iOS simulator only, on the demonstration library used to build it: an iPad in portrait and the open Duo in landscape with its strip on the trailing side, including right-to-left, the largest standard text size, folding, and a page left open and sent to the background across several title changes.
Since then blurbery has used it on a physical iPhone Duo, unfolded, with their own library.
It hasn't been checked on a physical iPad, in iPad landscape, Split View or Stage Manager, or with a pointer, a hardware keyboard or VoiceOver in use.

### Home spotlight

Home uses full-width artwork from the configured spotlight sections.
An episode slide shows its series background when one is known, the same as Home's Continue Watching and Next Up cards.
Selecting it opens the series at that episode.
Sharp artwork reaches the top; there is no separate top blur or sampled-colour band.
Home, Library and all settings pages explicitly hide the system’s top scroll-edge effect on iOS 26 and later; settings retain their navigation controls without a full-width glass bar.
The logo is bottom-aligned above a centred line of slim year and genre pills (up to two genres) followed by the outlined age rating chip, when available, with no star rating or description.
The line never wraps; the last genre is dropped when it does not fit.
The logo and metadata sit just above the page indicators near the first row heading.
On iPhone and iPad the background scrolls more slowly than the foreground, using the shared detail artwork component.
The decorative fade geometry is computed once and reused; its blur, parallax and appearance are retained.
The blurred copy behind it is drawn at a quarter size, blurred once and stretched, so scrolling never blurs it again.
An opaque blurred artwork layer sits beneath the sharp image.
On iPhone, the sharp image blends into it over a broad transition near the logo, then the softened colour extends behind the first row before an uneven fade reaches black.
On iPad, a faint blend reaches the carousel dots, softens into the first row and fades gradually to black.
It does not tint the entire page.

The whole spotlight slide opens the featured movie or series detail page when tapped, including the artwork around the logo.
Swiping still pages the carousel; the indicator buttons select slides separately.
The carousel wraps in both directions using duplicate boundary pages and an unanimated reset after the transition.
Its active indicator expands and fills over six seconds, matching TV timing.
Reduce Motion disables automatic rotation and progress animation.
VoiceOver pauses automatic rotation too, as on Apple TV, so a slide doesn't change while it's being read, and the selected indicator is drawn full as with Reduce Motion.
VoiceOver reads a slide's logo as the title's name, and marks the selected page indicator as selected.
Each indicator takes taps across its 44-point-tall frame and half the gap on either side of it, not only the 8-point dot.
Continue Watching has no play icon in its heading.
On iPhone and iPad, a Home row resting at its first card stays at its start when another title takes the front, so the new first card shows.
A row the viewer has scrolled, or is still scrolling, stays where it is.
Watched posters show a small translucent pill with a white circled tick in the top-right corner.
A film's poster offers Mark as Watched or Mark as Unwatched in its hold menu, first on iPhone and iPad and after Favourites and Watchlist on Apple TV, where the menu opens on its first item; series don't, because one press would mark every episode.
Silo can take a film off the Watchlist once it's watched, so a saved film's card asks a moment later and offers Add to Watchlist again if it has gone, without leaving the list on screen.
On iPhone and iPad, removing a card from Continue Watching or marking a film or episode watched from a card shows a glass pill at the top with the title's name and Undo, for five seconds, or twenty with VoiceOver or Switch Control.
Only the newest change offers Undo, and when Live's short message shows too, the later of the two sits under the other.
Undo puts back the watched state, the resume place and a film Silo took off the Watchlist, unless the title has been played or marked again since.
A film taken off the Watchlist by hand after the mark stays off.
The offer goes when Who's watching opens or the title's season or series is marked.
One that has failed stays through a mark on the season or series, so pressing it then can still take back its own episode's mark, and it stays if the server turns down a newer mark on the title itself.
If the server doesn't take it, the pill says so and stays for 30 seconds to be tried again.
Putting a film back on the Watchlist is tried three times by itself first, after the pill has gone, and the pill comes back if it still isn't there.
The old place is read as the card's menu opens, or beside a mark chosen before that answers, and the mark never waits for it, so when Vivid can't be sure of the place there's no Undo.
No server can refuse a change because the title has just been played, so a play on another device in the instant between Undo's read and its write can still be lost.
Marking a whole series watched has no Undo, and neither has Apple TV.
Episode cards and Continue Watching movies carry one status row along the bottom of the artwork, on iPhone, iPad and Apple TV, on Home and on the detail pages' episode cards.
One pill in the artwork's bottom-right corner shows the minutes left, which is the full runtime before the title is started.
Once the title is watched, the pill shows the same white circled tick on its own, with no minutes; a rewatch in progress shows its minutes left instead.
The pill's text is 18 points on Apple TV, 12 on iPhone and iPad and 10 on the small thumbnails of episode list rows, and the pill sits 12 points in from the artwork's right and bottom edges (7 on those thumbnails), in the same place whether or not there is a resume bar, so the cards of a row line up.
The resume bar runs along the artwork's bottom edge from one side to the other, the same length on an episode as on a movie: a square-ended white fill on a 30% white track with no label, clipped by the card's own rounded corners.
It is 6 points tall on Apple TV, 4 on iPhone and iPad and 3 on the list-row thumbnails, so the pill always stands clear of it, and a watched title shows its tick without a bar.
On Silo, an [upcoming episode](cores/silo.md#upcoming-episodes-in-a-season) on the detail pages shows the series' background, dimmed (the film symbol when the series has none), an Upcoming pill in place of the runtime and no Play button, and "Airs 5 Jan 2027" at Strong directly under its title, above any description.
Cards with no date line, such as the Apple TV season page's, put the day in the pill, as in `Upcoming · 5 Jan`.
On iPhone and iPad Home, a downloaded title's mark moves to the bottom-left corner of a card with the status row, leaving the right corner to the pill.
Wide stills on Home that aren't episodes or Continue Watching movies keep green circles with white ticks.
Home's episode cards name the episode beneath the series title.
On a card with the status row that line is the unpadded season and episode number, a middle dot and the episode's title, as in `S3 E7 · Episode title`; an episode with no title of its own shows `S3 E7`.
An episode missing its season or episode number keeps whichever it has, as in `S3 · Episode title` or `E7 · Episode title`.
On the detail pages the number is in the caption too: `3 · Episode title` on the Apple TV series shelf, and a small `EPISODE 3` line above the title on iPhone and iPad.
An episode with no title of its own takes the number as its title, so that `EPISODE 3` line is left out rather than repeating it.
An episode whose title is hidden by Hide Episode Titles Too looks the same, and on iPhone and iPad the space of the left-out line goes to the bottom, so the card keeps its height beside the others and when it's revealed.
Partly watched Home artwork without the status row keeps an inset white resume bar on a grey track, with the minutes left beside it.

### See All on Home

On iPhone and iPad, a small chevron follows a Home row's title when Vivid can load more titles than the row shows.
Tap the heading to open the full list, or use the heading with VoiceOver.
The page shows the cards from Home while the first page loads, then loads more as you scroll.
Pull down to refresh.

Posters use the same columns as collections, including on both [iPhone Duo](#iphone-duo) screens.
Continue Watching and Next Up episodes keep their landscape cards, two across on iPhone and more where space allows on iPad and the Duo's inner screen.
Tapping a card, using its Play button or touching and holding it for the menu works as it does on Home.

### Studios & Networks

iPhone and iPad Home pin a Studios & Networks row directly under the spotlight, without a heading.
Logo tiles are half the width of a Continue Watching still at Home's Large poster size and scroll like the other rows.
The row stays when the spotlight is turned off.
Each opens a brand page with the logo as its title, Popular TV Shows and Popular Movies rows and an All in Your Library grid, using the same matching, time windows, caching and saved picks as [Apple TV](apple-tv-browsing.md#studios--networks).
The grid's filter menu is a chip at the end of its heading row, in the library's Sort and Filter chip style, with the same type, sort and genre choices.
On iPhone and iPad the grid filters and sorts the titles when the list or filter changes.
In Settings → Home → Studios & Networks, touch and hold a preview tile to make the tiles wobble and keep dragging to move it, as with saved profile cards.
While the tiles wobble, a short hold picks one up again, the order saves when you let go, and − removes a tile; VoiceOver offers Move earlier and Move later.
The wobble honours Reduce Motion.

### Collections

iPhone and iPad Home pin a Collections row below the last server row, outside the 12-row limit, with the same Large posters, captions, heading and spacing as the other rows.
As on Apple TV, it only shows when Home has another row or a Spotlight; otherwise Home shows its empty state.
When the server has rows but every row with titles is hidden, that empty state says "Home sections are hidden"; on iPhone and iPad it adds a Show Home Sections button, which turns the hidden rows with titles back on in Home's order, as many as fit under the 12-row limit alongside the rows still shown, empty ones included.
Each poster opens the collection's page.
Show Home Sections restores server rows only.
To show a hidden saved library row, open Home Sections in Settings.
The list, automatic choice, caching and saved choices are the same as on [Apple TV](apple-tv-browsing.md#collections-row).
Settings > Home > Collections has a Show on Home toggle, a preview of the chosen posters five across, then All Collections, a grid of every collection's poster and name A to Z, skipping a leading The, A or An, with personal and server collections together, and Reset to Automatic.
Tap a collection in the grid to add it or remove it.
Touch and hold a preview poster to make the posters wobble and keep dragging to move it, as with Studios & Networks; − removes a poster while they wobble, and VoiceOver offers Move earlier and Move later.
The wobble honours Reduce Motion.

### Live on iPhone

The iPhone page of Live is its own design, not a smaller iPad page (approved by blurbery, 31 December 2026).
It's used in any window under 700 points wide: every iPhone, the iPhone Duo's cover screen and its inner screen in portrait, and a narrow Split View on iPad.
My Channels, a playlist and Favourites share one page, one row, one time bar and one set of gestures, so going between them moves neither the preview nor the time bar.
There is no timeline here: each row says what's on and what's next, and a bar of times chooses when.

- **Preview:** 16:9 from edge to edge under the status bar, black between two hairlines until a channel is chosen.
  On the iPhone Duo's cover it runs under the side strip, whose clock and signal stay readable over the picture.
  While one of the viewer's own channels plays, Full Screen stands in one bottom corner and Start Over and AirPlay in the other.
  Once the viewer has paused, rewound, skipped, started over or opened a later title, Start Over and AirPlay give way to Back to Live.
  On the Duo's cover Full Screen stands on the line of the clock and the tabs.
  A tap on the preview opens what's playing full screen.
  Nothing stands under the preview, because the row says what its channel is playing.
  The two exceptions are a page with no channels yet, which says "Nothing on yet" and what Live is for, and Edit Order.
- **Time bar:** one 42-point glass capsule, 16 points in from each side, with Now and then each half hour for as far as the timetable goes, a day at most.
  The chosen time is a near-white capsule with black text, which slides to the next one as it's chosen, and the bar slides sideways to keep it in view.
  Times follow the device's 12 or 24 hour clock with no AM or PM, and the first one after midnight carries its short weekday.
  A half hour that has passed drops off the bar, and if it was the chosen one the guide goes back to Now.
  Leaving the page or changing section goes back to Now too.
  Before iOS 26 the bar is a flat fill with a hairline edge.
- **Rows:** each row is 78 points high, with a logo on an 88 by 62 grey tile and three lines beside it: the channel's name, what's on in bold, and what's next with its start time.
  For one of the viewer's own channels the tile shows the logo of the title that's on, which is the series' own for an episode, or the title's backdrop when it has no logo, or Live's plain symbol.
  A title marked Tonight's Film says so on its line, and Hide Episode Spoilers covers episode names as it does elsewhere.
  The channel that's playing has a lighter rounded shape behind its whole row, a darker tile and four still bars after its name.
  Every row's text is cut at the same place, whether its channel is playing or not.
  Add Channel is the last row of My Channels, with a plus on a fainter tile and how many of the ten places are taken at its end.
- **Choosing a time:** a tap on a time, or a swipe sideways on the rows, changes what every row says where it stands, with a short crossfade.
  No row moves and the list keeps its place.
  A swipe goes one time on or back, the words give a little under the finger, and a selection haptic marks the step.
  At the last time the words only resist.
  A drag that starts mostly up or down always scrolls the list.
  Only the rows on screen are looked up, in the timetable already in memory.
- **Taps:** at Now a tap plays the channel in the preview, part-way in where its timetable is, and a second tap opens it full screen.
  With a later time chosen, a tap on one of the viewer's own channels, in My Channels or in Favourites, plays the title on then from its beginning.
  If that title is the one that's on now, the tap joins it where its timetable is, or opens it full screen once it's playing.
- **Holds:** at Now, pressing and holding lifts the row into the channel's menu, the native one posters and episodes have.
  First is the title that's next, with its time, which opens that title's sheet: one that starts and ends between two half hours can't be reached from the time bar.
  Then it offers Start Over, Back to Live once the viewer is behind, Edit Channel, Shuffle Again except for a series in order, Move Up, Move Down and Remove.
  With a later time chosen, holding one of the viewer's own channels opens the sheet of the title on then, with Watch Now.
  If that title is the one that's on now, the hold opens the channel's menu.
  Rows glide to their new places when a channel moves, and a hold never also plays.
- **Time passing:** Now follows the clock for as long as the page is open.
  The page wakes as each minute begins, and a row is looked up again only when its title has ended or its timetable has changed.
  The channel that's playing shows the title that's really on when that differs from the timetable.
- **Nothing to show:** a channel that's still loading, couldn't load or has nothing to play says so under its name.
  At Now a tap on one that couldn't load, is unavailable or has nothing to play tries again, and a tap on one that's still loading does nothing.
  A tap on All Watched opens Edit Channel, where Unwatched Only is.
  With no channels, the page says Nothing on yet over Add Channel.
- **Text size:** the three lines grow with the text and the row grows with them, so nothing overlaps; the tile keeps its size.
- **Right to left:** the page mirrors, and so do the swipes.
- **VoiceOver:** each channel is one element that reads its name, what's on, and what's next with its time, and is marked selected while it plays.
  With a later time chosen it says that time first.
  Its actions are the ones in its menu.
  Each time in the bar is a button, with the chosen one selected, and a three-finger swipe sideways goes one time on or back.
- **Reduce Motion:** words and tiles change without fading, and the chosen time's capsule doesn't slide.

blurbery has used the page on a physical iPhone Duo, folded and unfolded, with a playlist from a real service.
It hasn't been checked on a physical iPhone, on a small iPhone, with VoiceOver or Reduce Motion in use, right to left, or at larger text on a device.

### Playlists on iPhone, iPad and iPhone Duo

A viewer who adds an Xtream playlist in Settings > Live gets its live TV channels in Live beside their own (approved by blurbery, 31 December 2026).
[Playlists on Live](apple-tv-browsing.md#playlists-on-live) describes what a playlist is, how its channels and guide are read, and the page on Apple TV; this section covers what differs on touch.
With no playlist none of this exists: there's no handle, no sidebar and no Favourites, and Live is the viewer's own channels alone.

- **The handle and the sidebar:** a slim white capsule, 6 by 72 points, stands at the page's leading edge beside the guide's rows, and takes a touch 32 points wide.
  A tap or a drag on it, or a drag from the edge beside the guide, opens a glass panel that grows out of the handle and follows the finger.
  On iPhone and the closed iPhone Duo, a swipe back from Now on the rows opens it too.
  A tap beside the panel, a drag back, Escape on a keyboard or VoiceOver's scrub closes it.
  With Reduce Motion the panel fades in at its full size.
  The sidebar isn't there while a picture fills the screen.
- **Sections:** the sidebar lists My Channels, Favourites, Recordings while a playlist is connected for it, the viewer's groups, any pinned categories, each playlist and its categories, then Add Playlist and Edit Sidebar in a dimmer type at its end.
  A category's name starts where the symbols above it do, as playlists give them long names (approved by blurbery, 1 January 2027).
  Choosing one closes the sidebar and lists that section, starting at Now.
  A playlist's own name isn't a section: a tap on it closes or opens its list of categories, with a small arrow at the end of the row, and each device remembers which are closed (approved by blurbery, 2 January 2027).
  There's no list of every channel on a playlist, and none that joins two playlists, as that's what Favourites and groups are for.
  Channels the playlist puts in no category are together in one called Other, which is last in Playlist Order.
  A section with nothing in it says why in the guide's place.
- **Sort and refresh:** Sort, at the top of the sidebar, lists a playlist's categories in Playlist Order or A to Z, and in Custom Order once the viewer has moved one.
  Choosing another sort never loses the viewer's own order.
  Edit Sidebar is at the foot of its menu too.
  The round button at the other end of its row refreshes every playlist and its EPG, the one on show first.
  Its symbol turns while it works, and a pill at the bottom of the screen says "Refreshing Playlist and EPG", then "Playlist and EPG Updated" or a short reason when it couldn't.
  The sidebar stays open, and whoever is browsing keeps the channel that was at the top of the screen.
- **A playlist's guide under 700 points wide:** the page, rows, time bar and swipes are the ones [Live on iPhone](#live-on-iphone) describes, with the channel's own logo on the tile.
  A channel whose guide has a gap at the chosen time shows its name and what's next, and one with no guide shows its name alone.
  A section with no guide at all has no time bar.
  A tap plays the channel as it is now, whatever time is chosen.
  A playlist can hold tens of thousands of channels, so only the rows near the screen exist, and logos are read just ahead of the list as it moves.
- **A playlist's guide at 700 points and wider:** iPad and the open iPhone Duo keep the timeline, drawn as Apple TV draws it, with each logo on a tile and the playing channel's row on a lighter shape with still bars.
  Beside the Duo's side strip the preview stands close to the strip.
- **Hiding and moving:** pressing and holding a category in the sidebar, or right-clicking it, lifts its row into a menu of Pin Category, Move to Top, Rename Category, Hide Category and Edit Sidebar (approved by blurbery, 1 January 2027).
  Move to Top is left out for the first one.
  A playlist's name offers Edit Sidebar, and Move Up and Move Down when there's more than one playlist.
  A playlist whose list is closed has the same menu.
  My Channels and Favourites have no menu, as they always stay at the top.
  The rows move as the menu closes.
  A playlist's channel gains Rename Channel and then Hide Channel after Add to Favourites and Add to Group.
  Favourites has no Hide Channel, as taking a channel out is the way to be rid of it there.
  Hiding asks nothing and stops nothing: a channel that's playing plays on, and one in Favourites stays there.
  A pill where the sidebar's refresh notes stand, 84 points from the bottom of the screen, says "Sport Events hidden" with Undo for five seconds, or twenty with VoiceOver or Switch Control.
  When a refresh's note is there too, the later of the two stands above the other.
  Hiding the category that's open shows the next one in its playlist, or the one before when it was the last, and Undo opens it again.
  A playlist or category with nothing left to show says "Every channel here is hidden." in the middle of the guide's place.
- **Groups:** a group is the viewer's own list of channels from any of their playlists, and of Vivid's own channels (approved by blurbery, 2 January 2027).
  Each is a row under Favourites with a folder for its symbol, and its channels are in the order they were added.
  Pressing and holding a channel offers Add to Group, which opens the groups, ticked where the channel already is, over New Group.
  New Group asks for a name in the system's box, over a line that says which channel will be its first.
  A channel can be in several groups, and in Favourites as well, and hiding or removing it from one changes nothing in the others.
  In a group a channel's menu has Remove from Group in place of Hide Channel.
  A group's own row offers Move Up, Move Down, Rename Group and Delete Group, which asks first and leaves the channels in their playlists.
  A group with nothing in it says how to add a channel.
- **Round to the top:** a pull that starts with a guide's last channel in sight, in My Channels, a playlist, Favourites or a group, fills a ring under the last channel, and letting go of a full one goes back to the first (approved by blurbery, 2 January 2027).
  The words under it say "Pull for the top" and then "Let go for the top", and a light tap marks the moment.
  A list that's thrown to its end only springs back, and one that fits the screen has nothing to pull.
  With VoiceOver the ring isn't there, as its own gestures reach the top.
- **Renaming:** Rename Category, after Move to Top or after Unpin Category on a pinned one, and Rename Channel open the system's box with a text field (approved by blurbery, 1 January 2027).
  The current name is in it with a clear button, over a line with the playlist's own name for it, and Save keeps what's typed.
  Saved empty, it goes back to the playlist's own name, which the empty field shows faintly.
  Spaces are tidied and a name has up to 60 characters.
  The viewer's name then shows in place of the playlist's everywhere: the sidebar, Edit Sidebar, the guides, the preview, full screen, Now Playing, Past Programmes, multiview, the notes and Settings.
  A channel that carries an event only changes its short name, and the event, its time and LIVE are still the playlist's.
  A to Z goes by the names that are seen, for categories and in Favourites, and a renamed category glides to its new place with the list following it.
  Nothing that's playing stops, and the logo stays the playlist's.
  The viewer's own channels in My Channels have no Rename Channel, there or in Favourites, as Edit Channel has their Name.
  Folding or unfolding an iPhone Duo keeps the box and what's been typed.
- **Pinned categories:** Pin Category moves a category out of its playlist's list to under Favourites and the viewer's groups, with a pin for its symbol and after any pinned before it (approved by blurbery, 1 January 2027).
  It stays there whatever Sort, Hide All or a refresh does, and while its playlist is closed.
  Its menu is Unpin Category, which puts it back where it was in its playlist, Rename Category and Edit Sidebar.
  Two pinned categories with the same name each show their playlist's name at the end of the row.
  One the service drops isn't listed, and is back in its place if it returns.
  In Edit Sidebar they come first, under Pinned, with a filled pin in place of the eye: a press there unpins one, and the grip moves it among them.
- **Edit Sidebar:** the same glass panel, with its list changed for one of every category, hidden ones too.
  "Edit Sidebar" and Done take the place of Sort and refresh.
  Each category has an eye, its name and a grip, and two with the same name also show how many channels they have where there's room, which VoiceOver always says.
  A press anywhere but the grip opens or closes the eye.
  A hidden category's name dims to 42% and its closed eye stays bright.
  A row is picked up by its grip and lifts onto a lighter plate while the others make room, only among its own playlist's categories, and holding it near the top or bottom scrolls the list.
  A playlist's own row has Hide All, or Show All once anything in it is hidden.
  After Hide All the line under it says "New categories stay hidden."
  It opens in the viewer's own order when there is one, and as the sidebar was sorted otherwise.
  Everything is saved as it's changed, so Done, a tap beside the panel and Escape only leave.
  Opened from a row's menu it starts with that row where it was.
  A row that's held when another device or a refresh changes the list is put down where it was, and so is one that's held while the Duo folds.
- **Hidden things in VoiceOver:** the sidebar's rows have their menu as actions, with Move Up and Move Down as well.
  In Edit Sidebar each category reads its name and Shown, Hidden or Pinned, a double tap switches it, and Move Up and Move Down are actions.
  After something is hidden VoiceOver goes on to the row that took its place.
- **Event names:** many playlists keep channels for single events, with the match in the channel's name and no guide.
  Such a row goes by the channel's short name, with the event as what's on (approved by blurbery, 1 January 2027).
  While it's on, LIVE stands after the short name in red, 12% smaller and before the bars of the channel that's playing, with "Started 7:30 pm" under the event on iPhone and the closed Duo.
  Before then those say "Starts 8:30 pm · in 48m", or the day when it's more than 24 hours off, and the minutes count down.
  iPad and the open Duo say "Starts in 48m" in the channel's place and have the event at its time on the timeline, as on [Apple TV](apple-tv-browsing.md).
  Times are in the viewer's own time zone.
  When an event ends is never said, because nothing says so: its bright line fades out instead, and the time Vivid guesses only decides when LIVE goes, the row dims and that line has faded.
  One that's over stays in its row, at 42% white with Ended under it on iPhone and at 39% white on iPad and the open iPhone Duo, and a channel with none says No Event.
  One with no time, or a time whose zone isn't known, is named in its row just as brightly but never marked LIVE, with the time as the playlist wrote it under it on iPhone and at the top of the page elsewhere.
  [Live Events](live-events.md) says which names are read and how.
  Choosing a later time on iPhone dims the events that will be over by then, and LIVE goes until the bar is back at Now.
- **The preview:** a playlist's channel plays in the same preview through live TV's own player.
  A tap on the picture shows its quality pills for about four seconds, at the bottom corner opposite Full Screen: resolution, frame rate, sound, and the HDR type when there is one.
  The tap never enlarges it; Full Screen, or a second tap on the channel's row, does.
  Play and Pause stand beside Full Screen once there's a picture, for a channel at live and for a past programme (approved by blurbery, 1 January 2027).
  Skips and the timeline are only at full screen, and Apple TV has no button, as the remote's Play/Pause does it.
- **Catch-up:** a channel whose service keeps what it has broadcast has a small clock with an arrow running back at the far end of its name's line (approved by blurbery, 1 January 2027).
  [Catch-up](server-connections.md#catch-up) says which channels those are and what Vivid asks for.
  No other channel has a mark, a menu row or a timeline.
  A tap on a channel plays it live, even while something from its past is playing.
  One that's behind only because it was paused keeps its place, and the tap opens it full screen from there (approved by blurbery, 1 January 2027).
  - **The mark** is `clock.arrow.circlepath` in the name's own shade, 11 to 12 points on touch and 20 on Apple TV, and grows with larger text.
    Down the list the marks make one straight column, at the row's trailing edge on iPhone and beside the now line on iPad, the open Duo and Apple TV.
    On the closed Duo they stand clear of the side strip.
    A long name is cut before it, LIVE stays right after the name, and it's away in Edit Order, where the grip stands.
  - **The channel's menu** starts with Start Over, when the guide knows when what's on began and that's at least two minutes ago, then Past Programmes, then Back to Live when the viewer is behind on that channel.
    A divider separates them from the rows the menu always had.
  - **Past Programmes** lists what has been on that one channel, newest first, under Earlier Today, Yesterday and then the day and date, such as Wednesday 30 December.
    On iPhone, the closed Duo and the open Duo held upright it's a sheet at half height that can be pulled up, as their rows are as wide as the screen.
    On iPad and the open Duo on its side it's a popover from the channel's row.
    One changes into the other when the Duo folds or turns or a window gets narrower, and the list stays as it was.
    A press plays the programme in the preview, and a second one opens it full screen.
    The sheet closes as it starts, and the popover stays for that second press.
    An hour nothing is known about says No Guide and still plays, and one the service didn't keep is dim, says Unavailable and can't be pressed.
    When the service can't be asked it says Couldn't Load with Try Again, over whatever the guide on the device knows.
    Once two different programmes in a row haven't played, a line over the list says so, and the mark stays.
    It closes by itself when its playlist goes, the profile changes or a picture fills the screen.
- **Recording:** a playlist from a Dispatcharr server can record there once it's connected in Settings (approved by blurbery, 2 January 2027).
  [Recording on a Dispatcharr server](server-connections.md#recording-on-a-dispatcharr-server) says what Vivid asks for.
  Nothing is recorded on the device, and the words always say it's on the viewer's server.
  - **The menu:** pressing and holding a channel, or a later programme, offers Record on Server, and says under it which programme and until when or from when.
    On a channel it comes after Add to Multiview and the catch-up rows, where there are any.
    What's recording has Stop Recording in its place, and what's set to has Cancel Recording.
    Each acts on that one recording only, so cancelling one of several leaves the others.
    One made by the clock, from Dispatcharr's own page or for a length of time, can be over several programmes, and says its whole time.
    One that began while its menu was open isn't cancelled, and the note says so.
    A user who may only watch has none of these rows.
    A channel with no guide asks how long for next, from 30 minutes to 3 hours.
    A short note says what was done, or why it wasn't.
  - **The mark** is `record.circle`: red at the far end of the channel's name while it records, beside the catch-up clock on iPhone and in its place on iPad, the open Duo and Apple TV, and quiet beside a later programme's time once it's set.
    It's the only red in the guide beside LIVE.
  - **Recordings** is a row in the sidebar after Favourites, with the same lit look as any other section, and is there only while a playlist is connected.
    It lists Recording Now, Scheduled, soonest first, and Recorded, newest first, each with its channel's logo, title, time and channel, then until when, how long, or how much is left to watch.
    On iPhone and the closed Duo it's a sheet, and on iPad and the open Duo a popover from the sidebar's edge.
    A press on a finished one plays it in the main player from where it was left, and its menu has Play from Start and Delete Recording.
    Deleting asks first, as it goes for everyone who uses the server; stopping and cancelling don't.
  - **Settings > Live > a playlist > Recording** takes a username and password, or an API key, then says who it's connected as, what they can do, and Disconnect.
- **Behind live:** pausing a playlist's channel holds it, and Play carries on from there, whether or not it has catch-up.
  From two seconds behind, Back to Live stands in words where the pills do on the preview, and beside the round buttons at full screen.
  Full screen says how far behind beside the channel's name, such as "6m behind live", or when a programme that's over was on, such as "Yesterday, 7:30 pm".
  A channel without catch-up says "6m held" while it's paused, "12m held, then live" once there's room for no more, and "12m left, then live" while that plays out.
  On iPad and the open Duo the line under the title says it too.
- **A past programme that won't play at full screen** says why over Retry and Back, with Back to Live under them (approved by blurbery, 1 January 2027).
  Apple TV has Retry and Back to Live, as its remote has Back.
- **Full screen with catch-up:** the channel gains a line under the bottom row, where a film has its own (approved by blurbery, 1 January 2027), a skip back of 10 seconds and on of 30 either side of Play, and a round button that opens Past Programmes in a popover.
  The line runs from the programme's start to its end with both times beside it.
  It's filled as far as the viewer is, brighter as far as has been broadcast, and the rest can't be chosen.
  It has no thumb: the whole bar is the handle, as over a film, and grows from 6 to 12 points under a finger while everything else dims.
  The time on the clock stands over the finger, and dragging back past the start goes into the programme before, which is named under it when the guide knows it.
  Letting go within 10 seconds of now is live.
  The skip on is dim at live, skips pressed close together add up, and no picture is shown while dragging, as each would be another stream.
  On an upright iPhone and the closed Duo the format pills are in a line of their own under the channel's name, because the buttons leave too little room beside them (approved by blurbery, 2 January 2027).
  Everywhere else they're at the bottom, opposite the buttons, and step aside where Back to Live leaves no room for them in one line.
  With the [multiview](#multiview-on-iphone-ipad-and-iphone-duo) button and Past Programmes both there, Back to Live has a line of its own over the buttons on an upright iPhone.
  Right to left, the line fills from the right.
- **Catch-up in VoiceOver:** a channel's row ends with "Catch-up", and the menu's rows are actions.
  The day names in the list are headings, and each programme reads its time and title, then its length.
  The line is adjustable by 30 seconds and reads "8:24 PM, 6 minutes behind live".
- **Full screen on the iPhone Duo:** the controls run under the side strip as the picture does, so they're centred on it, and only the rows beside the camera keep clear, as over a film (see [iPhone Duo](#iphone-duo)).
  With the Duo upright the channel's name has a row of its own under the buttons.
  When Vivid leaves the screen a playlist's channel in the preview carries on in Picture in Picture, where the system opens its window.
  Where it doesn't, the channel stops, and starts again when Vivid is back.
  One of the viewer's own channels does so only from full screen.
- **Coming back:** while the app stays open, Live comes back from another tab to the category or list that was chosen, as far down as it was.
  A new launch, another profile or another server starts on My Channels, or on the first playlist while My Channels has nothing in it.
- **Favourites:** pressing and holding a playlist's channel offers Add to Favourites, or Remove from Favourites once it is one, and so does the menu of one of the viewer's own channels once there's a playlist.
  Favourites lists them together in the same rows, and its menu adds Sort By and Edit Order.
  In Edit Order each row shows its tile, its name and a grip; a row is picked up by its grip, the others make room, and holding it near the top or bottom scrolls the list.
  On the closed Duo with its strip on the trailing side, the grips stand clear of the tab bar, in line with Done, so every row can be picked up (approved by blurbery, 31 December 2026).
  The time bar is hidden until Done, and VoiceOver has Move Up and Move Down in its place; a swipe sideways changes no time there.
  Edit Order ends by itself when another device chooses another sort, as only Custom Order can be moved.
- **Folding and resizing:** the page's width picks the layout, the picture carries on through the change, and the guide opens at the same channel.

Playlists on touch were checked in the iOS simulator, on the iPhone Duo closed and open, with a stand-in playlist server.
blurbery has used them on a physical iPhone Duo, folded and unfolded, with a playlist from a real service.
On iPad and the open Duo a three-finger swipe sideways moves the guide on, and VoiceOver then reads each channel's title at that time with when it starts; pressing one of the viewer's own channels opens that title.
They haven't been checked on a physical iPhone or iPad, with VoiceOver in use, or right to left or at larger text on a device.
Catch-up and Back to Live have automated tests for their rules and haven't been looked at on a device, or with VoiceOver, right to left or larger text.
Hiding, moving and Edit Sidebar were checked in the simulator on iPhone, iPad and iPhone Duo, folded and unfolded while editing, with a stand-in playlist; they haven't been used on a physical device or with VoiceOver yet.

### The guide in the player on iPhone, iPad and iPhone Duo

At a playlist channel's full screen a round button with a list, before multiview's, opens the guide under the picture (approved by blurbery, 2 January 2027).
It's a button because a swipe up from the bottom goes Home, and a swipe elsewhere would be hard to find.
Apple TV opens [the same guide](apple-tv-browsing.md#live) with Down.

- **On its side,** and on the open Duo: the picture moves up, with the categories and a row of cards along the bottom.
  Each card has the logo over a line for how far what's on has got, the channel's name with how long is left, what's on, and when the next title starts and what it is.
- **Upright,** on the closed Duo and in a narrow iPad window: the picture is as wide as the screen, with the categories and a list of channels that say the same.
  Half folded, the picture is over the crease and the list under it.
- The screen turns with the device while the guide is open, and it changes from one to the other.
  A rotation lock that was on is back as it closes.
- It opens on the category the channel was chosen from in the guide, then the one the Live page is on if the channel is in it, then its own, with the channel in sight.
  One with more than the 1,000 channels a row takes comes after any that has room, and if there's no other, the channel stands first.
- The categories are multiview's, in the same bar, and so is the order of the channels.
  An event has LIVE, its start time or Ended in place of how long is left.
- A tap on a channel plays it in the picture with the guide still open.
  A tap on that channel again, on the picture or on the down arrow beside the categories, or Escape on a keyboard, fills the screen.
  The arrow is multiview's, in every layout (blurbery, 2 January 2027).
- A channel that's opening has its logo and the loading dots in the picture's place.
  One that won't play says why there, and a tap on it tries again.
- A full screen that goes back to multiview's pictures has no such button, as another channel would close them.
  My Channels has none, as its titles play in the film player.

It was used on a physical iPhone Duo on 2 January 2027, and in the simulator on iPhone, iPad and the Duo, closed, open and half folded.
It hasn't been tried with VoiceOver, larger text or right to left.

### Multiview on iPhone, iPad and iPhone Duo

Up to four of a playlist's channels play at once: one large and up to three small (approved by blurbery, 1 January 2027), or all the same size (approved by blurbery, 2 January 2027).
This section covers the screens on touch.
My Channels have no multiview, and a device that shows fewer than four says so.

- **The way in:** a round button with four small pictures is among the controls at the bottom of a playlist channel's full screen, after [the guide's](#the-guide-in-the-player-on-iphone-ipad-and-iphone-duo) and before Past Programmes, Audio, Subtitles and More.
  Pressing and holding another channel of a playlist offers Add to Multiview first, over a divider, while a playlist's channel plays and there's room beside it on that channel's account.
  It isn't offered for the channel that's playing, or for a second channel on an account that allows one stream.
- **The size Vivid has picks the layout,** so turning an iPhone, folding the Duo, Split View and resizing all keep every picture on and only change their places.
  - **Upright,** under 700 points wide: the large one runs from edge to edge, with the small ones 6 points under it and square corners, and the channels are a list below.
    The list is always there, as putting it away wouldn't make any picture bigger.
  - **On its side,** or from 700 points wide: the large one is at the left with a column of small ones beside it, exactly as tall as it is.
    With two channels the one small picture stands halfway up it.
    The large one's corners are 14 points and the small ones' 10.
    The channels are a row of cards along the bottom that comes and goes, and the pictures grow when it has gone.
  - **The Duo half folded:** the pictures are over the crease, laid out as on its side, and the list is under it.
  - Every picture is 16:9, and with one large, adding a third changes the size of nothing that's on.
    Right to left the large one is at the right, and no picture is mirrored.
- **Two layouts:** one large, as above, or all the same size.
  - Two the same size are side by side, or one over the other upright.
    Three are two over one, and four are a grid.
    They're as large as the room for pictures allows, with the same gaps, and their corners are 10 points, or square upright.
  - With two or more on, a small bar beside the categories has a button for each layout.
    Each is a drawing of the screen, and its lines follow how many pictures are on and which way up they're laid out.
    Where the channels are a row, it comes and goes with them.
  - The one chosen last is kept until Vivid closes.
- **The Duo's camera:** pictures run under the strip beside it, as the player does, but on the closed Duo the buttons and name of a picture in that corner keep 70 points clear of it, and the row of cards ends with 70 points of room on the open one.
- **The large picture's controls:** Close and the channel's name at the top, Channels (while the row is away) and Full Screen at the bottom.
  They're all on that picture, or on the one that's heard where they're the same size, and show for five seconds after a tap on it, a swap, a change of layout or removing a picture with its minus or hold menu.
  A picture under 260 points wide has no room for the name, so it has only the buttons.
  They stay while the large picture couldn't load, while something outside Vivid has stopped the pictures, and with VoiceOver or Switch Control.
  There's no Pause: every picture is at live.
- **Removing:** while the controls show, every picture has a small minus in its top corner, across from where Close is, that takes it off.
  The last one left has none.
- **Close:** with two or more on, it opens a menu (approved by blurbery, 2 January 2027).
  Back to Guide goes to the Live page, and the same channels come back when multiview is opened again.
  Close Multiview stops every channel and goes to the Live page with nothing in the preview, and none of them come back.
  With one on, Close goes straight to the Live page.
- **Fingers on a picture:**
  - With one large, a tap on a small one swaps it with the large one.
  - Where they're the same size, a tap moves the sound to that picture and nothing changes place.
    A tap on the one that's heard shows or hides its controls.
  - With one large, a small one can be dragged onto the large one, which gets a white edge, and swaps from where it's let go.
    Let go anywhere else, it goes back to its place.
  - Holding any picture offers Hear This One, Full Screen and Remove.
    The only picture on can't be removed.
- **The channels:** Live Now, Favourites, the viewer's groups, pinned categories and the rest in the sidebar's order, those of a closed playlist too, in a bar like Live's bar of times.
  Live ones come first, then ordinary programmes, events to come, and ones that are over or empty.
  The order is set as a category opens and never moves while it shows.
  - A tap on a channel adds it, or takes it off when it's on.
    Its tile flies from the card to its place among the pictures.
  - In the row, dragging a card up adds it too.
    One let go over the row goes back to its place.
  - A category with no channels says so in their place, such as "Nothing Live Now".
  - A plus or a minus says which a tap does, and a channel that's on has Live's still bars.
  - At a limit the other channels dim to 34%, or 55% with Increase Contrast, and lose their plus.
    One line says why, beside the categories or under them, and a tap on a dimmed channel only brightens it.
  - The first time on a mobile connection, that line says "Each channel uses its own mobile data." until a second channel is added.
    It isn't said again.
- **Sound** is the large picture's, or the one chosen where they're the same size.
  A small speaker at the bottom left of the picture that's heard shows with the controls and while channels are being chosen in the row.
  After Hear This One it stays on that small picture until the next swap or full screen.
  Where they're the same size it stays for as long as the one that's heard isn't in the first place.
- **A picture that isn't there** keeps its place with the channel's logo: Vivid's four dots while it opens, and a reason over Try Again once it has closed.
  A tap tries again.
  One that dropped out keeps its last picture, dimmed, under the dots.
  After a call or headphones coming out, Play stands in the middle of the large one, and it or a tap on any picture starts them all at live.
- **Motion:** every change of place is one movement on Live's own curve, 0.46 seconds: swapping, changing the layout, adding, removing, the channels coming and going, and full screen.
  A picture's corners, controls, speaker and words travel with it, and a tap part-way carries on from where the pictures are.
  With Reduce Motion everything changes place at once and the row fades in.
  Leaving for the Live page, the controls and the channels fade before the large picture shrinks into the preview.
- **Full Screen** is the ordinary player.
  Close and the multiview button there both go back to the pictures, each in its own place, and Close on those leaves multiview, asking how with two or more on.
- **Larger text:** the list's rows grow with it.
  The row of cards grows upwards into the room under the pictures, with two lines for the event, and the line that says why moves under the categories.
  Pictures never shrink for text, so the row stops growing where it would reach them, which on an iPhone on its side is straight away.
  Holding a card shows it large there.
- **A keyboard:** Escape puts the row of channels away, and then goes back to the Live page without asking, with the set kept.
  VoiceOver's escape does the same.
  Space starts the pictures again after something outside Vivid stopped them.
- **VoiceOver** has one element for each picture: its channel, what's on, where it stands and whether it's heard.
  A double tap makes a small one large, or opens the large one full screen, and the hold menu's rows are actions.
  Where they're the same size, a double tap moves the sound, or opens the one that's heard full screen.
  It says when a channel is added, removed, made large, heard instead or closed, and why.

All of it was checked in the simulator on iPhone Duo (closed, open and half folded, both ways up) and iPad (both ways up and in a narrow window), with a stand-in playlist, right to left, in German, at larger text and with Reduce Motion.
The layouts, the limits and VoiceOver's words have automated tests.
It was also used on a physical iPhone Duo on 1 January 2027.
The same-size layout, the minus on each picture and Close's menu came after that, on 2 January 2027.
They were checked in the simulator on iPhone 18 Pro (both ways up) and iPhone Duo (closed and open), in English and left to right only, and not yet on a physical device or an iPad.
It hasn't been used on a physical iPad, with VoiceOver in use or with a hardware keyboard, and calls and mobile data weren't tried.

### Add to Live

While the Live tab is on, whatever a channel can be made from offers Add to Live in its press-and-hold menu, on iPhone, iPad and Apple TV.
That covers collection and playlist cards (Home's Collections row and Library's Collections and Playlists), series posters (Home's poster rows, library and saved-title grids and Studios & Networks pages), the Studios & Networks tiles on Home, and people in Cast & Crew and in Search's People row.
A card that already has a menu gains the row at its end.
A card that had none gains a menu of Open and Add to Live, and only while Live is on: with Live off those cards are exactly as they were.
A series page's More menu has the row too, and on iPhone, where More shows only while it has something in it, Add to Live counts.
Collection, studio and person pages have no More menu and gain no button.
Films, episodes, More Like This posters, the cast on a request page and another profile's search results don't offer it.
The row reads Remove from Live once the thing is a channel.
Either way a short message says what happened, such as "Blockbusters added to Live", or that Live is full when all ten places are taken.
The message is a glass capsule near the top of the screen on iPhone and iPad and a dark one near the bottom on Apple TV, drawn on the window above whatever page, sheet or cover is showing, for about two and a half seconds.
It never takes a touch or the focus, and VoiceOver reads it out instead of landing on it.
Cards learn whether Live is on from one value the shell sets (`liveIsOn`), and the row looks the channel list up only when its menu is drawn (`AddToLiveMenuButton`), so nothing of Live is made or watched for someone who never turns it on, and a card never redraws for it.

### Mobile player

Quality, Audio, Subtitles, Song, Chapters and More each have a separate round glass button above the playback bar and open scrollable anchored popovers.
More, the ellipsis button at the end of the row, lists Speed and Sleep Timer as rows with their current value, then [Continue on another device](playback/README.md#continue-on-another-device) when the title can transfer, Watch with Prism and Stats.
Queue sits between Speed and Sleep Timer when this playback can use the queue, and opens the queue in place of the popover; Speed, Sleep Timer and Stats each open a page in the same popover with a back button, and their choices are ticked rows like Quality's.
Watch with Prism uses the `shareplay` symbol and reads Leave Prism during a session.
During an active Prism session, a Version row appears after Sleep Timer when the current title has multiple switchable versions.
Prism hides this row for a time-limited movie or episode from Choose for me to keep the selected file.
The "Prism · N watching" chip uses the sleep timer chip's style and sits beside it in the time row.
Sleep Timer offers After 2 Episodes and After 3 Episodes after End of Episode, and its chip then shows how many episodes are left, on every device.
On Apple TV the same rows close the Video tab's Sync column and the chip stacks under the sleep timer chip at the top right of the transport.
blurbery approved this placement on 16 December 2026; see [Prism](playback/README.md#prism).
Subtitle Delay is a native stepper at the top of the Subtitles popover while a subtitle is on.
The half-folded iPhone Duo deck shows More as a sixth tile.
See [iPhone and iPad controls](playback/README.md#iphone-and-ipad-controls) for what each does.
An open popover pins the controls, and the mobile presentation host stays mounted during buffering and quality reloads.
Quality changes use the existing position-preserving reload path.
The time on the right of the time row shows the finish time before the time left where both fit, as on Apple TV; blurbery approved it on 24 December 2026.
The Audio popover lists the tracks and then, under a divider, the audio settings: an Audio Delay stepper (50 ms per tap, with the value under its title and a Reset button beside the value while it isn't 0 ms), the Volume Boost toggle, a Boost Level menu that is dimmed and disabled while Volume Boost is off, the Enhanced Dialogue toggle and, when the engine has a compressor, the Night Mode toggle.
Choosing a track closes the popover; changing a setting doesn't.
The iPhone Duo's deck uses the same popover.
This placement is as implemented and awaits blurbery's design sign-off.
Chapters and subtitles come from the media, except on Silo HLS streams and remuxes, where the file's embedded text subtitles come from Silo's files for them; chapter ticks are absent from the timeline.
Rotate, Lock, PiP and AirPlay remain separate round buttons; the iPhone Duo has no Rotate button.
The AirPlay button shows for a server video playing on Lucid's own route; it's hidden for downloads, for Silo servers without the native v2 API and while Picture in Picture is active.
AirPlay to a speaker such as HomePod plays the sound there while video stays on the device; AirPlay to an Apple TV or a TV with AirPlay hands the title to the receiver, and the device keeps the black video area with the normal controls and no subtitles, and those controls drive the receiver (see [AirPlay video](playback/architecture.md#airplay-video)).
The timeline's touch area reaches past the bar, to 42 points over the video and 44 in the iPhone Duo's deck, without changing how anything looks or where it sits.
The badge for a double-tap skip adds up repeated skips (+10s, +20s, +30s); blurbery approved both on 24 December 2026, and the [playback guide](playback/README.md#iphone-and-ipad-controls) has the details.
All control groups appear together on tap; PiP keeps its place while disabled during source preparation.
The left brightness and right system-volume capsules appear with the controls; vertical drags adjust their levels and suspend auto-hide until release.
With VoiceOver or Switch Control on, the controls don't hide by themselves, the picture is an element that shows them, and the escape gesture closes the player; see the [playback guide](playback/README.md#iphone-and-ipad-controls).
A hardware keyboard has shortcuts for play or pause, skipping, volume, mute, subtitles, the picture mode and closing, with no visible change to the player; see the [playback guide](playback/README.md#iphone-and-ipad-controls).
Player unlock uses physical orientation when available, except on the iPhone Duo, where iOS turns the screen unless its Portrait Orientation Lock is on; see [iPhone Duo](#iphone-duo).
When the iPhone player opens locked to landscape, a video that fails before the screen has turned leaves it upright, so its message doesn't flip on its side; if Retry works, the screen turns at the first picture.
On iPhone, closing landscape playback restores portrait browsing without rotating the outgoing player. iPad retains its portrait and landscape browsing policy, including Search and Settings.
On the iPhone Duo, closing the player only re-checks the supported orientations, so the inner screen keeps the video's orientation, the player has no Rotate button, and half folded it uses its own control deck without Lock; see [iPhone Duo](#iphone-duo).

Next Up uses a top-right preview and bottom-left episode information and actions.
On iPad and the iPhone Duo the preview grows with the screen, and half folded on the Duo the video keeps the top half, with the panel below the crease; see [iPhone Duo](#iphone-duo).
Play Now is the Apple TV detail pages' glass Play pill on every device (the 280-point pill itself on Apple TV, and the shaded platter glass without the rim or a colour tint on iPhone and iPad) with the countdown beside it, followed by a round glass X that closes the player.
When the next episode fails to start, the same pill reads Try Again with a clockwise arrow.
There are no Keep Watching or Back buttons: tapping the preview returns to the episode full screen, or closes the player when there is no playback left to return to (an autoplay failure can end it).
The series logo (the movie's logo for a movie) takes the place of the name, falling back to the name as text when there's no logo or it hasn't loaded; on Apple TV an episode keeps its heading above the logo (Up Next, or Playing Next once the episode has ended) and its details below, while iPhone and iPad have no heading and show the episode line under the logo.
A movie shows the logo alone.
Behind everything is the series or movie background, decoded small, blurred once in the image pipeline and covered by a flat dark layer, so nothing is blurred live while the preview plays.
When the catalogue lists no background or can't be reached, Next Up uses the next episode's still, then the first On Deck item's artwork, then black.
A listed background that then fails to download stays black rather than trying the others.
The preview has a bright edge and a deep shadow so it stands off the artwork.
The updated menus were device-tested on iPhone 16 Pro Max. iPad layout and route-specific PiP/AirPlay operation have not been separately verified for this change.
The AirPlay video hand-off was checked on an iPhone with an Apple TV 4K and in Xcode's CarPlay Simulator; a real car hasn't been tried.

Silo, Emby and Jellyfin each have their own Combine Continue Watching and Next Up preference, saved per server and profile.
When the server already shows Next Up in Continue Watching (Silo's profile setting, or an older Emby Home layout), the switch is on and locked.
When enabled, Home retains resume metadata and removes duplicate items from Next Up.
Spotlight offers the same combined Continue Watching choice for all three, interleaving resumable and next episodes within its existing ten-item limit.
Silo leaves a row out of Home while it has nothing in it; the row keeps its saved place even when the others are rearranged, or a library row is saved to Home, in the meantime.
While Vivid combines the rows and Continue Watching is the one left out, the combined row keeps its place and its show or hide choice, using the row's name kept on the device.

### Settings and startup

Startup hands off in two sequential fades on the same black canvas: the loading logo fades out before the profile picker or destination fades in.
The full handoff remains 550 ms (200 ms with Reduce Motion), split 40% for the logo and 60% for the destination.
The profile-return animation uses the same sequence.
Controls remain disabled until the handoff finishes so the initial profile focus is applied after the reveal.
The logo assembly animation and profile layout are unchanged.

The Settings overview has four groups of pages.

- General, Home and Live
- Playback, Subtitles and Downloads
- Servers, Requests and Plugins
- Diagnostics and About

Apple TV omits Downloads.
Diagnostics shows the number of new reports when there are any.

On iPhone the stage shows a miniature of the current profile’s Home over the colour of its Spotlight artwork.
It moves up at half the list’s speed and fades as the list scrolls.
The overview stops tracking the scroll distance once the miniature has faded out at 210 points.
General and Home keep the miniature above their controls, while Playback and Subtitles use a film frame to preview changes.
Live has a picture of its own: a small Live page listing the viewer's channels, and on a playlist's page the sidebar open over that playlist's guide.
Settings > Live has the Live switch and, once it's on, a Playlists group: each playlist with how many channels it has, or Needs sign-in, and Add Playlist.
A playlist's page starts with one group: its Name, which a press changes, when its account ends, Streams at Once and Sign In Again (approved by blurbery, 2 January 2027).
Then come Refresh Playlist, Refresh EPG, Auto Refresh (Every 6 Hours, Every 12 Hours or Every 24 Hours), External EPG, Recording for a playlist from a Dispatcharr server, Hidden Channels, Reset Sidebar and Remove Playlist.
Hidden Channels shows how many there are, and its page lists each with its category; a press shows one again and leaves it listed with its eye open until the page is left, and Show All shows them all.
With none hidden the page still opens, and says how to hide one and that hidden categories are in Edit Sidebar (approved by blurbery, 2 January 2027).
Reset Sidebar is about that one playlist and asks first: it shows every category and channel again under its own name, unpins what is pinned and goes back to Playlist Order.
Sort is one setting for every playlist, so the others go back to Playlist Order too, unless it's Custom Order and one of them has an order of its own.
An order of its own is kept either way, for when Custom Order is chosen again.
The miniature and the film frame use the Home rows Vivid already holds; when a sign-in, profile switch or watched change has dropped them, opening either one joins Home's own request for them.
On iPad, the stage extends under a floating glass sidebar and the detail column opens on General.
Below 700 points wide, the window uses the iPhone overview.
Both share one navigation stack, so resizing the window keeps the open page.
Settings search on iPhone and iPad matches page titles, row titles and fixed search terms.
Searching for “autoplay” finds Auto-Play Next Episode and Still Watching, “autoskip” finds all three Auto-Skip controls and “buffering” finds Quality in the Streaming section.
Each language has its own search terms, such as “Mobilfunk” for Download over Wi-Fi Only in German, and those lists keep the English ones too.
A search shows up to 14 results, and when there are more, rows found only by a search term are left out before pages and rows found by name.
It excludes saved values, profile names and server addresses.
Selecting a result opens the page containing the control, including Appearance for subtitle styles.

On Apple TV, focus starts on General and Up reaches the profile controls.
The pane follows focus in the list and never takes focus itself.
Settings draws one pane for every page that has it, so opening or leaving a page changes only the list while the pane stays put and changes its picture where it stands.
The picture keeps one height whatever the length of the description under it.
Subtitles > Appearance shows its live preview of the style being edited in the same pane.
With Theme Mode set to Adaptive, the room takes its colour from the miniature, film still, subtitle scene or posters in the pane.
A symbol, missing artwork or a page without a pane leaves the canvas black.
Off and Spotlight Only keep Settings black.
Settings has no search field on Apple TV.

Selecting the current profile opens its account page.
Profiles appears when other profiles are saved, and Add Profile appears while there’s room for another account.
On the [iPhone Duo](#iphone-duo), the side strip can hold the account controls.
They stay under the X when the keyboard opens; a column too long for the space left runs under the keyboard.
Settings pages keep their panels 20 points clear of the side strip and of the inner screen's Settings sidebar.
Pages from elsewhere in the app opened inside Settings, such as My Requests, a request's page and Add Server, sit to the right of that sidebar.
Settings > Profiles lists the saved profiles, marks the current one with a tick and, when there’s more than one, offers Always Ask Who’s Watching (see [Saved accounts](server-connections.md#saved-accounts-on-apple-tv-iphone-and-ipad)) and Search All Profiles (see [Other saved profiles](server-connections.md#other-saved-profiles)).
Renaming a server in Settings > Servers changes its name for that profile only (see [Rename Server](server-connections.md#saved-accounts-on-apple-tv-iphone-and-ipad)).
Profile rows use an explicit editor destination: the signed-in or a signed-out profile opens that saved account, while Add Profile opens a new-account form.
Selecting another signed-in profile in Settings > Profiles switches to it, after its PIN if it has one.
Mobile account pages show the saved server address for Silo, Emby and Jellyfin, and centre Sign Out and Delete Profile in one shared group, separated by a divider with the same inset margins as the other Settings groups.
The short server label below each avatar is separate from that address.
Account isolation is unchanged.

Group footers say who a change affects and where it applies.
For example, most playback preferences apply to the named profile on this device, Language applies to every profile on the device, and poster titles, Hide Episode Spoilers and its options sync through iCloud for the named profile.
Server addresses are shared through iCloud by all profiles on that server.
When Vivid connects directly to Simkl or Trakt, the footer explains that each device needs its own sign-in.
For a [tracker Silo manages](server-connections.md#trackers-a-silo-server-syncs-itself), it explains that the connection applies to every app using the profile and that disconnecting keeps the history and lists.

Every mobile download sheet works the same way on Silo, Emby and Jellyfin: Choose Version, then Quality, then the Download rows.
Download Options for a movie or a single episode (on an episode page, Download → Download This Episode) has Choose Version on its own page with the edition, version and included media, and a Quality menu with the size per hour.
With Version on Auto and Quality on Original, Emby and Jellyfin download the file shown in the preview and use its size for the storage warning.
On Silo, Auto leaves the file choice to the server.
For a title with more than one edition, Version starts on the file the page shows instead of Auto, so the copy is of the edition Play offers.
For a smaller copy, the Audio row under Included Media names the language Vivid asks an Emby or Jellyfin server for, such as "English · Prepared by the server", using [the choice the download itself makes](playback/architecture.md#downloads-and-external-playback).
It reads just "Prepared by the server" on Silo and for Emby's conversion jobs, where the server chooses the track, and when the file doesn't say the track's language.
The series download sheet and Choose Episodes have the same two controls.
Their Choose Version page lists the versions found among the episodes' files, named like a movie's (for example "2160p · HEVC · HDR" or "1080p · H.264"), with how many episodes have each and roughly how much they'd download, after Auto (each episode uses the server's usual file).
Episode lists don't say which HDR format a file uses, so season versions read "HDR" rather than Dolby Vision.
Quality is Original or a smaller copy of the chosen version: a 4K version only offers 4K transcodes, a smaller version offers every lower bitrate, and Auto offers everything.
Changing to a version that can't make the chosen quality moves Quality to the highest one it can, and Quality is hidden for a version with no smaller copy on that server.
On an Emby account that can only use Emby's conversion service, Emby chooses the source for a smaller download, so Choose Version is unavailable while a smaller quality is picked.
Choosing a version registers each episode with its matching file: the same resolution and HDR range, otherwise another file at that resolution, and an episode with no file at that resolution uses the server's usual pick.
Auto at Original, or at a smaller quality the server takes for season requests, uses one season or series request; anything else goes one episode at a time, and transfers wait until the whole list is registered.
Silo and Jellyfin list every version in their season episode lists; Emby lists one per episode, so on Emby the sheet reads each episode's files from the episode itself (the first episode of every season, then the rest of the selected season, and the rest when Choose Version opens), and a version download checks any other episode's files as it registers it.
Silo refuses a download once an account has as many in progress as the server allows, counting every device, and doesn't tell apps the limit.
When a list reaches it, the rest wait in Downloads as "Waiting for your server" with the series poster, and are asked for again every 20 seconds (less often while Silo keeps refusing, up to every two minutes), when the app comes back or refreshes in the background, and shortly after a download is removed.
A waiting episode keeps the file and quality it was chosen at and is dropped rather than downloaded at another quality.
Adding them needs the app open or a background refresh.
Version and quality are chosen on each download; Settings → Downloads has no download quality default.
Each smaller quality is labelled with the highest resolution its bitrate allows, never above the source's (for example "4K · 20 Mbps" or "720p · 2 Mbps"; Silo's own reported resolution where it gives one) and an approximate size per hour.
Smaller-file choices follow the active server's download capabilities, separately from playback quality.
Silo retains its existing prepared-download API and only offers smaller qualities when the server has Downloads → Advanced → "Prepare device-friendly copies" on and the account's access group allows transcoded downloads; Emby and Jellyfin use the server's playback transcoder, with Emby's conversion service as a fallback.
Where an account can't download, there is no Download button, except to delete a movie already saved or while one of a series' episodes is downloading.
While Silo prepares a smaller download, its row shows the server's progress and time left (or its place in the queue), the poster, and an estimate of the converted size until the real size is known.
In-progress downloads offer Cancel All, and the series download sheet can cancel that series' unfinished downloads, including any waiting; finished ones are kept.
The storage card at the top of Downloads sums up what's on the device in one line under the storage figure, such as "12 ready · 9 hr 40 min to watch · 1 failed", in the card's small secondary text with steady-width digits.
Ready counts every download whose saved record says Play can start it, watched or not: a finished video with its playback details, which includes a copy kept after the server revoked it.
An unfinished or failed download never counts.
The line reads that record and no files, so a download whose video has gone missing still counts until Vivid's next storage check marks it failed, and playback details that have gone missing aren't noticed until Play reports them.
The time is what's left to watch: a finished title adds nothing, and a part-watched one adds what's left from where Play would resume.
A copy that would start from its beginning, because the saved place was made on another cut, adds its whole length.
The time is left out when the length of a ready, unfinished title isn't known, and the line says "all watched" once every ready title is finished.
The failed count shows only when something failed, downloads in progress keep their own line below, and with nothing ready and nothing failed the card looks as it did before.
With larger text the line wraps between its parts in languages that put spaces between words.
With two or more failed downloads, Needs Attention offers Retry All where In Progress offers Cancel All.
Retry All does what each row's own Retry does, once each, so the queue starts them oldest first, a few at a time, under Download over Wi-Fi Only and each series' storage limit.

Download settings stay on the device.
Settings > Downloads starts with Download over Wi-Fi Only, whose footer says it also waits on a Personal Hotspot and on Wi-Fi in Low Data Mode.
On Emby and Jellyfin, the Monitor Series sheet also offers Quality when the server can make smaller copies.
New Series Downloads sets the defaults for future series, including Delete Watched Episodes and Storage Limit.
Emby and Jellyfin also offer Episodes to Keep.
Under Clean-Up, Keep Watched Downloads controls whether the Downloads tab suggests removing finished items.
Used counts only the active profile’s downloads from the current server.

On a Silo profile, Requests starts with a Silo Requests row, above My Requests: a green light and Configured when the server takes requests for the profile, a red light and Not configured when it doesn't, Checking… while Vivid asks, and Couldn’t check, with no light, when the check fails.
Requests shows a My Requests row whenever the account has a request source, including a Silo account whose server handles requests itself, then the Seerr connection.
On a Silo profile whose server takes requests itself, a line under the Seerr connection says requests go to that server and Seerr is used only when Vivid can’t confirm that the server takes requests; on a profile the server refuses, it says the server doesn't let this profile make requests.
General contains Language, Posters and Tab Bar.
On iPhone and iPad, a Detail Pages group between Posters and Tab Bar holds Episodes & Extras.
Apple TV has Appearance with Theme Mode, Spotlight Layout, Detail Pages and Episodes & Extras after Language.
On iPhone and iPad, General also has a Notifications group with New Episode Alerts and Request Alerts, followed by iPhone Search or iPad Search.
Home contains Spotlight, Home Sections, Studios & Networks, Collections and Combine Next Up with Continue Watching, then a Storage group with Home Cache.
Combine Next Up with Continue Watching shows as on and locked, with a note, when the server already shows Next Up in Continue Watching (Silo's profile setting, or an older Emby Home); otherwise it's Vivid's own switch for that server and profile.
The Spotlight choice is kept while its rows are empty or missing, and the first Home rows fill in on Home without being saved (see [Apple TV Browsing](apple-tv-browsing.md#home-and-discovery-spotlight)).
The Spotlight row shows Automatic until a choice is saved, Off when no rows are chosen, or how many of its three places are used; Home Sections shows how many of the 12 rows are on.
Plugins contains TMDb (trailers, ratings, Studios & Networks, collection rows, the Calendar's Trending and any air dates TVmaze doesn't have), OpenSubtitles, then a Watchlists group with MDBList completed-watch export and two-way watchlist settings, Simkl sign-in, completed-watch export and Plan to Watch settings (shown only in builds with Vivid's Simkl registration), and Trakt sign-in, completed-watch export and watchlist settings (shown only in builds with Vivid's Trakt registration).

MDBList, Simkl and Trakt show connection status first, with sync controls and a separate Disconnect button when connected.
If Silo already has the tracker connected for this profile, the page shows Connected without a key field or sign-in.
It has no Sync now, since Silo syncs on its own schedule, and the status row shows when Silo last synced or that its last sync failed.
Disconnect then goes to Silo.
For a new connection, the page says when Silo will keep the key or sign-in.
MDBList takes a personal API key.
Simkl and Trakt show Waiting for approval, an activation code and Cancel during sign-in.
On iPhone and iPad, Open Simkl or Open Trakt opens the approval page.
When Vivid connects directly, Simkl can supply a link with the code filled in, while Trakt requires entering it by hand.
Apple TV shows a QR code for the approval link beside the activation code.

Home posters are always Large, so Settings > General > Posters controls the captions on browsing cards for the current profile.
Native switches use green; section labels and secondary actions use neutral grey while titles stay white.
Text on the Home spotlight, the detail pages and their cards uses one five-level scale from [`VividColours.swift`](../iosApp/iosApp/DesignSystem/Tokens/VividColours.swift), the same on iPhone, iPad and Apple TV, so a role looks the same wherever it appears.
Primary is for titles, the Movie or Series type label (set semibold) and focused or current names.
Strong, at 92%, is for names at rest, scores and values.
Body, at 72%, is for every synopsis: the hero's, a season's and an episode card's.
Secondary, at 60%, is for credit lines, cast roles, a Home card's second line and small uppercase labels.
Tertiary, at 50%, is for facts: the genres, year and runtime on a heading line, a season's episode count and year, air dates, dividers and idle arrows.
A synopsis is therefore always a clear step apart from the name above it and the facts beside it: an episode card's name, summary and air date are Strong, Body and Tertiary, and a season's synopsis and facts line are Body and Tertiary under its name, which is Primary as the current season.

Playback starts with Streaming.
Its footer explains that Vivid manages buffering automatically, and Quality still reports Buffer Ahead as Automatic to accessibility tools.
On iPhone and iPad, Quality opens a list with descriptions and a film preview that updates when a choice is made.
The list stays open, while Audio Language returns to Playback after a choice.
Apple TV uses menus for both.
Quality offers Auto (Recommended), Original Quality and three capped choices with a one-time buffering fallback (see [Quality controls](playback/README.md#quality-controls)).
A saved quality outside the list stays selected until another is chosen.
On iPhone and iPad, Mobile Data sits under Quality with the same page, choices and film preview, and starts on Same as Wi-Fi (see [Mobile Data](playback/README.md#mobile-data)).

Streaming also holds Background Playback on iPhone and iPad.
Background Playback also applies to a video that is already playing: turning it off while a video or Picture in Picture is running pauses that video the next time Vivid goes to the background, unless Picture in Picture is still showing it, and never while an AirPlay video hand-off is under way.
Left while an AirPlay receiver is still being tried, the video pauses on this device and starts on the receiver if one takes it.
On Emby and Jellyfin, [Cinema Intros](playback/README.md#cinema-intros) appears in Streaming and defaults to off.
On Silo, builds with the direct engine show [Direct Connections](cores/silo.md#direct-connections) in a separate Connection group.
It defaults to on and applies to every profile on the device.

Audio holds Audio Language, Volume Boost, Boost Level, Enhanced Dialogue and, when the engine has a compressor, Night Mode.
Boost Level is a menu and stays dimmed and disabled while Volume Boost is off (see [Volume Boost and Enhanced Dialogue](cores/player-engine.md#volume-boost-and-enhanced-dialogue)).
Lucid Engine 0.5.3, which the app pins, has a compressor and a limiter, so Night Mode is shown and the footer leaves out the distortion sentence; with 0.2.0 and earlier, which have neither, Night Mode is not shown.
The section's footer reads "Changes apply straight away, including to a video that’s playing.", then "While Volume Boost or Enhanced Dialogue is on, Dolby Atmos plays as standard surround sound.", which names Night Mode as well when the engine has a compressor, then, only without a limiter, "The loudest moments can distort at higher boost levels."
Audio Delay is not in Settings; it is set in the player.

Theme Music has a Play Theme Music switch and a Volume control from 5% to 100% in 5% steps.
The slider on iPhone and iPad saves on release, and Apple TV uses a menu.
Volume stays disabled while Play Theme Music is off (see [Detail pages and validation](#detail-pages-and-validation)).

Episodes has Auto-Play Next Episode, the Still Watching menu (Off, 3, 5 or 8 episodes), the Show Next Up menu, Auto-Skip Intros, Auto-Skip Recaps, Auto-Skip Credits, the [Hide Episode Spoilers](playback/README.md) menu (Off, Later Episodes or All Unwatched), What to Hide (Images and Descriptions, Images Only or Descriptions Only), Hide Episode Titles Too and Hide on Home Too.
The line under Hide Episode Spoilers says what the current choice covers.
The footer under the group says that Hide Episode Spoilers and its options sync through iCloud, as the other rows don't.
What to Hide and Hide Episode Titles Too dim while it is off, and Hide on Home Too dims unless it is All Unwatched.
Skip Times contains Intro & Credit Skipper, which looks up times on TheIntroDB and IntroDB.
Turning it off leaves the server’s markers in use.
The switch applies to the current profile on this iPhone or iPad and to every profile on this Apple TV.

On iPhone and iPad, Reset Playback Settings asks for confirmation and names the profile whose playback and subtitle settings will reset.
It lists the player’s Audio Delay, Subtitle Delay, Speed and Fit; Speed includes the speeds remembered for series, which reset on the profile's other devices too, as do the spoiler options.
In builds with the direct engine it also warns that the reset restores Direct Connections for every profile on the device, even when the current server hides the switch.
Cancelling leaves the settings alone.

The mobile Home tab bar ignores keyboard insets from the player; search and settings utility pages retain keyboard avoidance.
On the iPhone Duo the Search page itself doesn't move for the keyboard, and the pages inside it make room for it instead; see [iPhone Duo](#iphone-duo).

Subtitles starts with Use Device Settings, followed by Language, Backup Language, Show Subtitles, Show Forced Subtitles and Prefer SDH.
Show Subtitles on Skip Back has its own switch.
The backup language is used when full subtitles would play but the title has none in the main language.
Choosing the backup's language as the main language clears the backup.
Appearance shows Device, Default or Custom and opens a separate page with a sample that stays visible while the controls scroll.
Use Device Settings follows the language and style in Accessibility and disables the local overrides.
With it off, Custom Appearance lets the current profile change the font, text size and colour, outline, background and position on this device.
On Apple TV, Font, Outline and Outline Colour are set here, on the same saved choices the player reads (approved by blurbery on 29 December 2026); the player itself has no appearance controls.
Outline Colour is dimmed while Outline is off.
SDR, HDR and Dolby Vision Brightness, near the top of Appearance, dim every subtitle Vivid draws, image-based and ASS included, from 100% (the default) to 40% over each kind of video.
They suit the screen rather than the style, so they stay available with Custom Appearance off or Use Device Settings on.
Changing them, or the style, in Settings while Picture in Picture plays applies straight away.
The sample line shows HDR Brightness to begin with, then whichever of the three was used last.
The optional OpenSubtitles plugin adds manual search and download from the player’s subtitle picker.
Downloaded tracks remain temporary and use the existing subtitle renderer.
On a Silo server that translates subtitles, the same picker offers Translate Subtitles: a sheet on iPhone and iPad and a menu on Apple TV, each with the language first and then the tracks, and the translated track's row shows its progress (approved by blurbery on 16 December 2026).
Servers contains registered connections, the server's [Addresses](server-connections.md#extra-server-addresses) and Manage Servers; Sign Out remains in account settings.
About sits directly below Diagnostics in the main Settings selection on mobile and TV, and opens its own page with the circled-info SVG, Vivid mark (on Apple TV, in the Settings pane beside the page), version/build, the source commit it was built from (on iPhone and iPad, a link to its source downloads on vividapp.co), Open Source Licences, Acknowledgements, Privacy Policy and Contact, with Website after Contact on iPhone and iPad.
Open Source Licences is a list: "Source for this build" with that commit's source link, "Overview and provenance", then each library with its version and licence, and a Licence texts section with each shared licence text once.
Each row opens its own page with the entry's notice and its full licence text; on Apple TV the text is split into blocks the remote scrolls through. iPhone and iPad also link to the same texts at vividapp.co/licences.
TMDb attribution appears in Acknowledgements and on the TMDb plugin page, without a duplicate About-page block.
Dispatcharr has a card in Acknowledgements too (asked for by blurbery, 2 January 2027), with its logo and a line in English that Vivid isn't an official Dispatcharr app.
Below its introduction, Acknowledgements also says in English that Vivid is independent and isn't made, endorsed or supported by Silo, Emby or Jellyfin, whose names and logos belong to their owners.
In builds with Vivid's Trakt registration, Acknowledgements ends with a Trakt card: its thanks line is translated, and Trakt's notice, "Vivid uses Trakt but is not endorsed or certified by Trakt", stays in English, as Trakt's [API Use Policy](https://developer.trakt.tv/docs/api-use-policy) requires it in the app.
Mobile Contact prepares a message for Mail; Apple TV offers an email QR code.
No logs or account data are attached automatically.
The footer is “© 2026 Vivid™”.

Settings > Profiles marks the current account with a tick.
On Who’s watching the white ring marks the profile in the centre (on Apple TV it is the focus ring) and doesn't mark the signed-in account.
iPhone, iPad and Apple TV allow eight saved accounts and hide Add Profile at the limit.
On the Who’s watching arc the profiles to either side show their names alone, and the server is in the caption under the centre profile.
In Settings > Profiles each row shows the profile name and server, with the role when available.
Silo uses the viewing profile’s name, including for the primary profile, while Emby and Jellyfin use the username (see [Silo household profiles](server-connections.md#silo-household-profiles)).
Who’s watching is the same page on iPhone, iPad and Apple TV: the profiles sit on a shallow arc under the title, with no logo.
The chosen profile is in the centre of the screen at full size, floating gently inside a white ring, with its name and server in large text right under it; the others are smaller and dimmer along the curve with their names under them.
On Apple TV Left and Right turn the arc to bring the next profile into the centre, and Add Profile is the last place on it.
With three or more places the arc wraps around, so there are profiles on both sides of the chosen one; with an even number of places, four or more, the one directly opposite the centre is hidden until the arc turns.
On Apple TV the whole arc is one focus target: centre opens the profile in the middle (its PIN prompt, or its sign-in page when it is signed out).
Behind it a wall of library posters, tilted nine degrees, drifts slowly with alternate columns moving in opposite directions, darkened towards the edges.
A soft glow sits behind the chosen profile's picture in its main colour, or in a steady colour of the profile's own when it has an emoji or initial, and fades out on Add Profile.
The posters are small copies Vivid saves on the device, up to 40 per profile, each time the signed-in profile's Home loads, so the page needs no sign-in or server request; they stay out of the saved profile record and never go to iCloud.
They come from the rows the profile shows on Home, other than Continue Watching, In Progress and Next Up, so the wall shows nothing about what anyone watched.
Once the arc settles on a profile, the wall shows only that profile's own posters, so a child's profile never shows posters from a grown-up's library; the outgoing profile's posters stay until the new ones shuffle in tile by tile, and Add Profile keeps the wall it finds.
A profile with a Vivid PIN or a Silo profile PIN adds no posters, and deleting a profile, on this device or on another through iCloud, removes its posters.
Plain tiles stand in for a profile with a PIN, and for one whose Home hasn't loaded on that device yet.
With Reduce Motion the wall holds still and cross-fades between profiles' posters, the arc turns and rearranges without animation, the caption changes without a fade and the chosen profile doesn't float.
On iPhone and iPad the arc is Apple TV's scaled to the page, with the white ring always around the centre profile.
The centre picture takes about a third of the page's width, or three tenths of its height when that is less, between 96 and 180 points, and the ring, names, caption and title scale with it.
Where the page is wide enough the places keep Apple TV's spacing and the arc shows as many to each side as fit whole with their names in half the page's width, so a wide, short page such as a large iPhone in landscape can show two and a smaller iPad one.
On a narrow page, such as an iPhone in portrait or either iPhone Duo screen in portrait, the first profile to each side is drawn in to the screen's edge and the rest wait off screen until the arc turns.
The title and the “© 2026 Vivid™” footer keep Apple TV's places, and move closer to the edges on a short page, such as an iPhone in landscape, so they never meet the arc.
The poster wall keeps its tiles near the size of a poster card, so it has four columns on an iPhone in portrait and up to nine on a wide screen, with more posters in each column on a tall screen.
When the screen turns or folds the wall is laid out again and keeps drifting.
The drift follows elapsed time, so changing the device clock leaves the wall moving at the same speed.
It carries on through a change of profile, a sheet over the page and a return from the background.
Each account keeps separate local metadata caches and playback/subtitle preferences.
Saved account cards, login sessions and optional Vivid PIN records share a private iCloud vault across the three platforms.
Sign Out clears the saved session while retaining its card.
In Settings > Profiles, iPhone and iPad rearrange with Edit, and Apple TV by holding a profile to pick it up, moving it up or down, then pressing centre to drop and save (Back cancels).
On iPhone and iPad Who’s watching, swipe or drag sideways anywhere on the page to turn the arc; it follows the finger and settles on the nearest place, or one further in the direction of a flick.
An arc that doesn't wrap can be pulled a little past its ends and springs back.
Tap a profile to the side to bring it to the centre, and tap the centre profile, or its name under it, to open it: its PIN sheet (the [shared PIN pad](server-connections.md#pin-entry), with Face ID or Touch ID first when the profile has that turned on), its sign-in page when it is signed out, or the switch to it.
Tap Add Profile in the centre to add a profile.
Hold the centre profile for about a third of a second to pick it up: it lifts a little, stops floating and follows the finger slightly, and the others rock.
Each step dragged sideways carries it one place along the order, the others moving past it as they do on Apple TV, and it stops at the first and last place.
Release to drop it and save the order; releasing well above or below the arc, or leaving the app, puts the order back.
With VoiceOver the arc is one adjustable element: swipe up or down to turn it, double-tap to open the centre profile, and use the Move earlier and Move later actions to rearrange it.
On Apple TV Who’s watching, hold the profile in the centre to pick it up, move left or right, then press centre to drop and save; Back cancels.
The held profile stays in the centre while the others move past it.
Rearranging keeps the arc at its normal height, without Done or delete buttons.
Delete Profile is inside the profile’s account settings and still requires confirmation.
The visible profile selector, and the Settings profile rows and Profiles page, refresh iCloud every ten seconds while active and no move is in progress.
Apple TV wobble honours Reduce Motion.
Both surfaces use the same saved order, which syncs through iCloud.
Deletion removes the saved connection across iCloud devices and removes its saved server only when no other profile uses it.
It leaves the media-server account, library and any tracker connections on Silo in place.

Saved profile order, Home sections, the Library row's order, the Tab Bar switches, [Live's channels](server-connections.md#live-channels), the Calendar's Trending filter, spotlight choices, Studios & Networks choices, Collections choices, card captions and sizes, navigation and metadata preferences, and the Seerr, MDBList and OpenSubtitles credentials Vivid manages travel through the encrypted private vault.
On Emby and Jellyfin, Vivid's own watchlist (title IDs with dated additions and removals) travels the same way for the matching server user.
On Silo, the top menu, card captions and sizes, library page state and the other interface preferences belong to Vivid: they are never read from or saved to the Silo server, so a menu or card size saved in Silo's own apps doesn't change Vivid, and Vivid's choices don't change those apps.
Other synced values are saved on the server; if it permanently rejects one, the device keeps the server's value instead of sending it again on every launch.
[Series choices and the spoiler options](server-connections.md#playback-choices-that-sync) sync too; other playback and subtitle settings remain device-specific, as do downloaded media and metadata caches.

Fresh iPhone/iPad installs attempt the initial vault fetch and fall through to manual setup if restoration fails or takes longer than about five seconds (a session restore that has already started by then is allowed to finish first); a late restore never moves the person off setup (see [Saved accounts](server-connections.md#saved-accounts-on-apple-tv-iphone-and-ipad)).
An Apple TV that has never been set up makes the same five-second check, then opens the server choices when nothing was found, with optional iCloud restoration and Back/Try Again controls.
One saved profile opens directly when its session is valid and no PIN is required, except on a new Apple TV that got it from iCloud, where Who's watching asks until someone has chosen it; multiple profiles retain the saved selector order.
Server-backed preferences reconcile after the matching session is restored.
Changes sync after local edits and on foreground entry; delivery depends on iCloud and server availability.
Home metadata is stored on disk per server/profile, with up to 20 items per row and 10 spotlight candidates.
Home Cache shows cache state and clear controls.
Hiding a Home row removes its row-cache entry, while that section remains eligible for spotlight selection.

Apple TV Top Shelf shows Continue Watching and Next Up for the current native user’s active saved profile, however many saved profiles or Silo viewing profiles exist.
It is a full-screen carousel of backgrounds, each with its title, the server's summary when it has one and the time left for a title already started, and falls back to rows of posters when no title has a background.
The saved profile must be signed in with no PIN, Vivid must still remember the viewing profile (the profile launch behaviour, which only a choice saved by an earlier version can set, doesn't ask on every launch and its time-away lock hasn't expired), no profile choice may be pending, and on Silo the viewing profile must have no PIN.
A profile iCloud brought to a new Apple TV counts as pending until someone chooses it in Who's watching.
Anything else shows static Vivid artwork, including a Silo account whose profile list Vivid has not saved yet; the list is saved whenever the app reads it, which every signed-in launch does.
See [server connections](server-connections.md) for the full rule.
Silo uses its existing Home endpoint; Emby and Jellyfin fetch their own native resume and Next Up rows.
Each row keeps the server's order, so the next episode of a show in progress sits where the server put it rather than behind started films.
Episode cards use the main series poster: Emby and Jellyfin whenever the episode names a series, and Silo when its series lookup returns one, otherwise keeping the episode's own image, and retain their exact episode and resume position.
Account, viewing-profile and profile launch setting changes request a system refresh, as does Vivid leaving the screen.

Home reconciles server-owned watched and resume state using the platform/provider rules in [Home refresh](server-connections.md#home-refresh).
Successful watched-state and final playback-progress writes request a refresh; this is separate from private iCloud account sync.

### Detail pages and validation

On 12 September 2026, blurbery accepted the Settings and profile refinements after testing on iPhone and Apple TV.
The final mobile account divider and profile selection fixes passed signed device builds.
The [download regression run](https://github.com/blurbery/vivid/actions/runs/34677477571) passed before the later visual refinements.
This does not establish complete converted-download or offline-playback coverage for Emby.

Series details expose Episode, Season and Series watched actions in that order. iOS uses the Watched menu; tvOS places them in the three-dot More menu.

When a title has more than one edition (Theatrical, Extended, Director's Cut and so on), the hero adds the shown edition to its facts, after the runtime, and the playback selectors let you choose one.
On iPhone, the iPhone Duo and narrow iPad windows, the selector tiles under the overview name the edition.
Where the row gives each of four tiles at least 100 points, as both of the Duo's screens do, Edition is a tile of its own in front of Version, Audio and Subtitles, with the same icon-over-value layout.
That least width grows by half as much as the text does, so with larger text the Duo's outer screen changes to the shared tile while its inner screen keeps four.
Elsewhere, as on other iPhones, the first tile holds both: the edition's name in bold where the other tiles have their icon, over the version's short label.
Its menu lists the editions, each with its running time and a tick on the current one, then Version as a submenu.
On iPhone and iPad the menu also says Downloaded after the running time of an edition with a playable copy on the device, as in "3h 48m · Downloaded"; a copy whose edition can't be told marks none.
Either way Version lists Auto and only the chosen edition's files, and choosing an edition plays the file Auto picks inside it.
An edition's name stays on one line, up to 15% smaller if that makes it fit; a longer one takes two lines, up to a quarter smaller, and only then is cut short.
The three or four tiles always share one height, so a two-line name makes the whole row taller.
The full name is always in the menu and is what VoiceOver reads.
A title with one edition keeps the Version, Audio and Subtitles tiles as they were.
On a full-width iPad, Edition is a circle of its own beside Play, in front of Version and in the same glass and size (blurbery's decision, 24 December 2026).
Its menu lists the editions with their running times and a tick on the current one, and the Version circle lists Auto and only the chosen edition's files.
A title with one edition keeps the circles it had.
On Apple TV an Edition button sits right after Play, a glass circle like Audio and Subtitles that widens to its name while it has focus.
Its menu lists the editions, each with its running time, such as "Theatrical · 2h 47m", with a tick on the current one.
The Version menu in More then lists Auto and only the chosen edition's files, and choosing an edition plays the file Auto picks inside it.
A title with one edition has no Edition button on Apple TV, and its row and Version menu are as they were.
The page opens on the edition picked before, then the one in progress, then Standard, then Theatrical, then the server's first; see [playback](playback/README.md) for the full order.
Play, its progress and Start Over follow the edition shown: they offer Resume only on the edition the saved position was made on, or on every edition when that isn't known.
Series and season pages show the next-up episode's edition.
Compact series pages put it after the year and season count.
Season pages put it before the episode count and genres on iPhone, narrow iPad and Apple TV.
On a full-width iPad, the edition is the only fact in the season's technical row.
The runtime follows the chosen file when the title's files differ in length by more than a minute, when the file is a named edition, or when the title's own runtime is unknown; otherwise it's the title's runtime.

Cast and crew pages use Home-sized filmography posters on iPhone and iPad (three columns on iPhone and compact iPad), the seven-across grid on Apple TV, and the shared, left-aligned title/year caption settings.
Cached person metadata appears on reopening while fresh metadata and filmography load concurrently.
On iOS, iPadOS and tvOS, the shared person formatter displays Emby birth/death timestamps as calendar dates, including timestamps with seven fractional digits.
It preserves the source day, validates date and time/offset ranges and hides malformed values instead of showing raw numbers.
This applies to cached metadata too.
First-time missing metadata still depends on server enrichment.

Movie and series detail pages place TMDb Trailers before Cast & Crew, followed by server-only More Like This and Media Information on iOS and tvOS.
With Episodes & Extras set to List, the same sections are tabs instead of rows, and Media Information is part of Details (see [List](apple-tv-browsing.md#list) on Apple TV and [Episodes & Extras on iPhone and iPad](#episodes--extras-on-iphone-and-ipad)).
On Apple TV the Trailers row also lists the title's own trailers and extras from the server after the YouTube ones (see [Apple TV Browsing](apple-tv-browsing.md#trailers-and-more-like-this)); iPhone and iPad show the YouTube trailers only.
Movie pages add a row for the movie's TMDb collection (for example Scream Collection) between More Like This and Media Information.
The row needs a signed-in account and profile, lists only titles in the library in release order, includes the current movie, and is hidden when the movie has no collection or is the only one from it in the library.
Titles are matched against the library list Studios & Networks saves each day, so the row never searches the server, stays hidden until that list exists and picks up newly added films after the next daily refresh.
Selecting the current movie's card keeps the page in place.
Movie and series pages also show the TMDb user score after the quality badges on Apple TV, beside the age rating under the metadata pills on iPhone, and at the end of the technical row after the quality badges on iPad, as TMDb's Primary Short logo followed by the score to one decimal; it is hidden without a signed-in account and profile, without a TMDb match, or when nobody has rated the title.
Cast & Crew uses portrait posters at the same size as More Like This on iPhone and iPad, and 180 by 270 point photos on Apple TV, or 76 by 104 points in the list.
Directors come first, then writers and creators (anyone already shown as director is left out), then the cast in the server's billing order, each later group after a thin divider with a rotated WRITERS or CAST label.
Emby and Jellyfin list guest stars after the regular cast, keeping each group in billing order and showing character names when supplied.
Tapping an actor’s biography on iOS opens the full text in a scrollable sheet with a Done button.
On tvOS, the biography preview is selectable with the same focus ring as movie and series descriptions.
Selecting it opens the shared Liquid Glass reading panel titled Biography, with scrolling for long text and Back to dismiss.
The panels show the selected file’s available technical metadata, not invented values; series identify the selected episode.
Video/file bitrates display in Mbps, with Silo’s kbps and Emby’s bps normalised before formatting.
Audio retains kbps for sub-Mbps values.

Movie and series detail logos on iPhone and iPad align to the bottom of their artwork area, directly above the metadata, matching Home across different logo proportions.
The year, runtime or season count and genres are separate slim pills on one line that never wraps, with the shown edition's pill after the runtime when a title has more than one edition; the last genre is dropped when it does not fit.
Once the text has grown past the default size, every pill shows and they wrap onto more lines instead (see [Text size](#text-size)).
On iPhone and compact-width iPad windows (Slide Over and one-third Split View) the outlined age rating and TMDb score sit on a second row beneath the pills.
Regular-width iPad windows use the Apple TV-style hero instead, with the age rating in the heading and the TMDb score in the technical row; see [Responsive layout validation](#responsive-layout-validation).
On a Silo server that has one for the title, a movie's or series' page also shows its [advisory age](cores/silo.md#advisory-age) straight after the age rating: Apple's parent and child symbol (`figure.and.child.holdinghands`) and the age, such as "13+".
Common Sense's own logo isn't used, because its terms ask for written permission.
It has no box, so it can't be taken for the certification, and it's semibold and primary, like the heading's first word, so it stands out from the genres: 13 points on iPhone, the iPhone Duo and compact-width iPad windows, 15 on a regular-width iPad and 29 on Apple TV.
On iPhone it sits between the age rating chip and the TMDb score; on iPad and Apple TV it ends the heading, after the outlined age rating.
A title with an advisory and no age rating shows the advisory in the age rating's place.
On iPad and Apple TV, where no badge then stands between the genres and the age, the age follows the heading's own middle dot, so it doesn't run into the last genre; VoiceOver leaves the dot out.
It shows only when the whole line fits at full size with it, so it is the first thing to go and never shrinks the heading, drops a pill or wraps the line, including with larger text.
On Apple TV the heading with the age may run up to 80 points past the 900-point text column, into the empty space beside the heading line, so a series with two long genres still shows it; the heading without the age is still measured and drawn inside the column, and the synopsis, credit and technical row keep the column.
VoiceOver reads it as a sentence, such as "Common Sense suggests age 13 and up".
There is no setting for it.
Without an advisory, or on Emby and Jellyfin, the page is as it was.
The Play button is a 12-point rounded rectangle.
On detail pages, as on Home, the blurred background is a small flat image that is blurred once and stretched.
Compact iPhone movie and series details retain the blurred artwork background while sharp artwork moves upwards at roughly half the metadata’s speed.
Pulling down keeps artwork attached to the card’s top.
The full-screen iPhone presentation uses the system’s interactive zoom to return to its source card; the artwork’s parent does not clip its top-edge compensation.
Nested actor pages use Back, with pull-to-dismiss disabled.

Reduce Motion disables parallax and Reduce Transparency disables the blurred artwork surface; on iPad the blur below the hero becomes a solid dark fill.
Home retains its separate parallax.
Playback readouts remain compact equal-width glass pills.
Long descriptions open separately.
On iPhone and iPad, More on a movie or episode offers Play Next, Add to Queue and View Queue.
On series and season pages the queue actions apply to the episode on Play, and are in Play's long-press menu, and in More on a full-width iPad.
On iPhone and iPad, Vivid remembers a press of Play while episodes load and disables Play if none are available once loading finishes.
A remembered press only starts the episode it was for.
If the season list or the chosen season's episodes can't be read, “Couldn’t load episodes. Try again” takes the place of the episode cards, like the Trailers row's retry, and Play works again once they load.
A season you pick stays picked when it fails, episodes already on screen stay when a refresh fails, and a season with nothing in it still says “No episodes available”.
When nothing is in progress, a series page's Play offers the episode after the one finished last, watched before or not.
A page that looks like plain progress names its episode straight away, and dates that come later and say otherwise count from the next visit.
It needs clear dates from the server: without them, after several episodes were marked at once, after a jump back to an earlier episode while others are unwatched, or when the next episode is missing or hasn't aired, it offers the first unwatched episode.
The seasons and episodes never wait for those dates.
Only for a rewatch or a skipped episode, Play can wait up to two seconds to name its episode, and a press meanwhile plays the one it settles on.
The page opens on that episode's season when the dates arrive before the season list and that season's episodes aren't slow; otherwise the list stays on the season it opened on.
Request alerts, Siri, Choose for me, a collection's Play and Play/Pause on an Apple TV poster choose the same way, but Choose for me leaves out a series being watched again.
They read the dates at the press, so when those arrive too late for an open page, the page can name another episode until its next visit.
On a series page, once the episode on Play finishes, Play moves to the one after the last finished episode, including after autoplay and into the next season, rather than back to an earlier unwatched one.
After a shuffle it moves to the one after its own episode, and choosing another episode or season yourself always wins, so the page stays on it when it reloads after playback.
A page opened from Continue Watching stays on that episode's season in the same way.
On iPhone and iPad, coming back to a title page from a person or another title keeps the season, episode, version and audio you had picked.
When Vivid comes back from the background, the open title page is read again in place, so Resume uses a position saved on another device.
An episode on Play that was finished on another device meanwhile counts as finished, so Play moves on.
The first time you choose a season on a visit, or after coming back to Vivid, its kept episodes show at once and are read again unless the server has just sent them.
On Jellyfin, a remembered episode that the server no longer lists gives way to the season's usual next episode; if the list couldn't be read, Play stays disabled.
Downloads retain their progress rings and main-series artwork.
Retry states use the shared glass treatment; cancelled or stale detail requests do not flash an error while closing.

Series selectors publish the selected episode’s catalogue file and audio metadata without waiting for the slower watch response.
Cached metadata stays visible during refresh.
Only the two adjacent episodes are warmed after the active selection is ready; other-season warming waits behind that work.
Account/profile and request-identity checks reject stale results, and late responses preserve manual version and track choices.
Subtitle inventory still follows the [detail reader’s media-based rules](playback/architecture.md#tracks-subtitles-and-previews).

Theme music plays on movie, series, season and episode pages on iPhone, iPad and Apple TV when Settings > Playback > Play Theme Music is on, which it is by default.
When the page opens, Vivid asks the connected server (Silo, Emby or Jellyfin) for the title's theme song, fades it in at the Theme Music volume (30% unless changed) and plays it once, without looping.
A season or episode with no theme of its own uses its series' theme, and moving between a show, its seasons and its episodes keeps the same song playing instead of starting it again.
On Apple TV an episode with a series and season number opens on its series page, so it plays the series' theme; any other episode stays on its own page and plays its own theme, or its season's or series' theme when it has none.
Leaving the page fades the song out.
Starting a video stops it, and it doesn't resume when the video ends.
It pauses while Vivid is in the background.
It mixes with other audio rather than interrupting it, and it is skipped when other audio, such as music from another app, is already playing.
It also doesn't start while Picture in Picture is up, and it is tried again if the server was unreachable and comes back while the page is open.
On iPhone it stays quiet while the silent switch is on.
A title without a theme song or a server that doesn't offer one leaves the page silent, with no error.
A lookup that fails, for example on a slow connection, never shows an error either, and doesn't cut a song that is already playing straight away; that song still fades out after a four second hold unless a page that finds a song takes over.
On Silo it needs a server with the V2 API, and the theme has to be a regular `theme.mp3` file (or a file in a `theme-music` folder) in the title's folder; symlinked theme files are ignored.

The September 2026 iPhone detail update passed the [iOS test suite and tvOS build](https://github.com/blurbery/vivid/actions/runs/35821654660).
After the final series-loading fix was installed on iPhone 16 Pro Max, blurbery reported that media information appeared instantly.
This is device feedback, not a guarantee for every server or a new physical iPad check.

On 16 September 2026, blurbery confirmed the installed Lucid playback and subtitle updates worked on iPhone and Apple TV.
The iOS Settings overview was subsequently accepted with separate Profiles and Settings sections and joined native settings rows.
Both playback builds and 26 focused language-preference checks passed.
These observations do not establish every media format, output route or physical iPad behaviour.

On iPhone and iPad, Home’s spotlight surface fades to transparency over the black canvas.
Its artwork remains mounted while scrolling beyond the carousel so the extended fade does not disappear with a lazy row; poster shelves remain lazy, and offscreen spotlight rotation pauses.
On iPad, Home’s sharp artwork blends into a soft blur at the carousel dots and into the first row.
This preserves the iPhone fade and tvOS presentation.
Local signed build `0.14.3 (19)` passed and opened on the Mac as Designed for iPad; Home was visually inspected and the owner accepted the final layout.
Adaptive grid arithmetic filled all 22 checked width/spacing combinations.
Physical iPad rotation has not been verified.
The same application sources were subsequently uploaded as iPhone/iPad TestFlight `0.14.3 (16)`; see the [build record](release/versioning.md#recorded-apple-builds).

### Episodes & Extras on iPhone and iPad

Settings > General > Detail Pages > Episodes & Extras chooses what sits under the opening screen of movie and series pages: Shelves, the default, or List.
blurbery approved the List design on 27 December 2026.
The choice is saved on the device under `vivid.tv.detailExtrasStyle`, the key Apple TV uses, and applies to every profile on it.
The opening screens, season pages and episode pages are the same with either.

List has the Apple TV list's tabs: Episodes, Trailers, Cast & Crew, More Like This and Details, with Collection on a movie that belongs to one.
A section with nothing to show has no tab, and Trailers has one with a retry when they couldn't be loaded.
iPhone and the Duo's cover screen use the short names Cast and Similar.
Names that still don't fit scroll inside the bar.

- The tabs scroll with the page, then pin: under the title bar's glass on iPhone, in line with the clock on the Duo's cover and landscape inner screen, under the status icons on its upright inner screen, and level with the X on iPad.
  On an iPad window 1,000 points or wider the title's logo appears beside the X once they pin, when the tabs leave room for it.
- Changing tab never moves the opening screen.
  Once the tabs have pinned, a new tab or season starts at its own top, and tapping the current tab goes back to it.
- A button above the episodes names the season and opens a menu of the others.
- An episode's row has its number, title and length, and a tick or a ring when it's watched or part-way through.
  An episode still to air shows its date and can't be chosen.
- Tapping a row chooses that episode without playing it, as tapping a shelf card does, so Play, its selectors and Details follow it.
  Its picture has a Play button, and Watched and More sit under it.
  More has Start Over when there's something to resume, the queue controls, Favourite and, while the episode's title is hidden, Reveal.
  Touch and hold on a row has the shelf card's menu.
- On iPhone, the Duo's cover and iPad windows under 700 points, the chosen row opens in place, and tapping it again closes it.
  The tapped row holds its place on screen, and moves only as far as it must to show all of itself.
- On the Duo's inner screen and wider iPad windows, a panel beside the list shows the chosen episode and stays put while the list scrolls.
  In landscape on the Duo, the gap between them is on the fold.
  At accessibility text sizes the rows open in place there too.
- On the Duo's cover, the tabs, the list and every other section keep one width beside the status strip all the way down the page, so nothing moves as it scrolls past the buttons.
- The list never widens the page, which would move the opening screen and the Duo's controls.
- Hide Episode Spoilers, upcoming episodes and a season that couldn't be read follow the same rules as the shelves.

### Widgets, Siri and Spotlight

blurbery approved the widget design on 16 December 2026: Home-style backdrop cards.
Two widgets, Continue Watching and Upcoming, live in the Downloads Live Activity's extension (`iosApp/DownloadsActivity/HomeWidgets.swift`).
They use Vivid's black background and the text scale from `VividColours.swift`.
Their resume bar is drawn in the extension to match the look of Home's rail `ResumeProgressBar`: a white capsule over a 35% white track with a soft shadow, 3 points tall, rather than the square-ended status-row bar of Home's episode cards.

On the Home Screen each widget shows one card at a time, its artwork filling the widget under the heading, with the title, its second line and the resume bar at the bottom over a dark fade.
With more than one card, centred dots under the caption say which card is shown, and the widget pages: a tap on its left or right third shows the previous or next card (a faint chevron marks each side, raised on the small widget to clear its two-line title), wrapping around at both ends, and a tap in the middle opens the card shown.
With one card there are no dots or chevrons and a tap anywhere opens it.
Paging runs in the extension through an App Intent (`HomeWidgetPageIntent`) and doesn't open Vivid.
The intent only saves the card; WidgetKit then reloads both sizes of that widget, so it asks for no reload of its own.
The artwork, caption, resume bar and dots change in one step (`.transition(.identity)` under the card's ID, and `.contentTransition(.identity)` on the text).
With iOS's default fade and text blur, a second tap during the change left the tapped widget on the earlier card with a half-blurred title.
Each widget kind remembers its card in `selection.json` beside the snapshot, so two widgets of the same kind page together.
The file also holds the card that led the list at the time: when another card leads it (something newer to continue, or a day's episodes gone), or the remembered card has left the list, the widget goes back to the first card.
A widget pages through at most six cards.
The small widget wraps a long second line onto two lines rather than cutting off the episode; text stops growing at the xx-Large text size so the caption always fits.

| Size | Continue Watching | Upcoming |
| --- | --- | --- |
| Small | One card filling the widget: artwork, the title and its second line, and the resume bar | One card, with when it airs and its episode as the second line |
| Medium | The same, wider, with a larger title | The same, wider |
| Lock Screen rectangular | The title, its episode or year, and a progress bar | The series, then when it airs and its episode |
| Lock Screen inline | The title and its episode or year | The series, when it airs and its episode |
| Lock Screen circular | A progress ring around a play symbol | Not offered |

Continue Watching lists Home's Continue Watching entries, then Next Up, each title once, with each episode on its series backdrop as Home shows it.
A card's second line is the episode ("S2 E4") or the year; on Upcoming it's the day ("Today", "Tomorrow" or the date, with the time when it's known) and the episode.
Upcoming uses the series backdrop when Continue Watching has one, otherwise the series poster, and drops a day's episodes at midnight.
A card in Continue Watching resumes a movie or episode and opens anything else; an Upcoming card opens the series.
When the [privacy rules](server-connections.md#widgets-siri-and-spotlight-on-iphone-and-ipad) hide the rows, each Home Screen widget shows its heading, a symbol and "Open Vivid to see your shows here.", the same for every reason.
Upcoming shows the same placeholder until the Calendar's Upcoming list has loaded once for the profile, and an empty list says there's nothing to continue or no new episodes.
On the Lock Screen, hidden or empty rows show "Vivid" inline, a play symbol in the circle, and the widget's name over "Open Vivid" in the rectangle.
While the device is locked, the cards' titles, details, progress, artwork and page dots (how many cards there are) are redacted as iOS draws private widget content; the paging chevrons stay visible.

Siri, Spotlight and the Shortcuts app offer three App Shortcuts: Resume Watching ("Resume in Vivid", "Continue watching in Vivid"), which opens Vivid, Search ("Search Vivid") and Play a Title ("Play Severance in Vivid", "Play something in Vivid").
Search opens Search with the words in the field, as Apple TV's Siri search does.
On iPhone and iPad it closes an open item's details first, and while the player is open on screen it waits until the player closes; a video playing on in the Picture in Picture window doesn't hold it up.
The phrases are a published contract: add new ones rather than rewording these.
Asking Siri itself to play a title by name ("Play Severance in Vivid") needs iOS 27.3 or later on a device with Apple Intelligence, because Siri passes a request for a film or series only to apps with Apple's video schemas (`SiriVideoIntents.swift`) and otherwise opens Music or the Apple TV app.
On earlier versions, use Play a Title from Shortcuts or Spotlight.

Resume Watching is also a control on iPhone and iPad, a button people can add to Control Centre, the Lock Screen or the Action button (`iosApp/DownloadsActivity/ResumeControl.swift`).
It has the App Shortcut's name and `play.circle` symbol, and never shows what would play.
It runs the same action, `ResumeVividIntent`, which opens Vivid and resumes the first title in Continue Watching, or only opens Vivid when there's nothing to resume or the privacy rules hide the rows.
The app and the extension both compile that intent, because iOS needs it in both before a control can open the app; the lookup and the privacy checks are in the app only.
The control hasn't been checked on a device yet.

On iPhone and iPad, Settings > General ends with iPhone Search or iPad Search.
Show Library in iPhone Search or Show Library in iPad Search is on by default.
The footer explains which profiles can make their library available to the device’s built-in search.
It's Apple's Spotlight, but the setting doesn't say Spotlight, because people read that as Home's spotlight.
See [server connections](server-connections.md#widgets-siri-and-spotlight-on-iphone-and-ipad) for what it adds and when it removes it.

### iPhone Duo

Vivid lays itself out for both iPhone Duo screens: the 466 × 678-point cover screen and the 669 × 951-point inner screen.
Every Duo change keys off the Duo's model identifier, through `PhoneDuo.isDuo` or the `onDuo` modifier, which applies a Duo-only change on the Duo and leaves the view exactly as it was elsewhere, so other iPhones, iPads and Apple TV are unchanged.
The exceptions are detail pages, the tab bar and glass.
`PhoneDuo.usesDuoDetailDesign` and the `onDuoDetail` modifier also switch on for iPad, which shares the Duo's detail parallax and artwork glass under its own Apple TV-style hero.
The minimised corner tab bar and the platter glass, both first made for the Duo, are used on every iPhone and iPad; see [Navigation and saved lists](#navigation-and-saved-lists) and Glass below.
`PhoneDuoSafeguardTests`, which CI runs on an iPhone that isn't a Duo, check that the gate stays off there and that the shared detail actions keep their usual sizes, gaps and stacking.

- **Orientation:** the cover screen browses in portrait like other iPhones.
  The inner screen rotates while browsing, Search and Settings included.
  Folding or unfolding only asks iOS to re-check the supported orientations; Vivid sends no rotation request, because iOS replays one after the next unfold and pins the inner screen in portrait.
  Opening or closing Search or Settings follows the same rule on the Duo, so a page opened on the cover screen leaves the inner screen free to rotate after an unfold, and it comes up the way the device is held.
  Other iPhones still get a portrait request when one of these pages opens.
  The player follows the same rule: on the Duo it opens the way the device is held instead of locked to landscape, whatever the saved lock, and sends no rotation request at all.
  So a video started on the cover screen in portrait plays in portrait, unfolding shows it in landscape on the inner screen, and folding again brings it back to portrait on the cover.
  A fold releases the player's lock, and the Duo's lock isn't saved for the next video.
  The Duo's player has no Rotate button, only Lock.
  The button could only work by sending a rotation request, and a request made on the cover screen held the inner screen that way after an unfold, against the device, through closing the player, until the app was quit.
  The inner screen takes no rotation requests at all (iOS reports its orientation mode as `alwaysAll`, as on iPad), so the button did nothing there and nothing sent there could undo the hold.
  Marking the app as requiring full screen doesn't help: iOS then answers a portrait request on the inner screen by shrinking the app into a phone-sized window.
  The Duo's screens turn with the device.
  Lock holds the cover screen through the supported orientations.
  The inner screen ignores those, so on the Duo a lock also asks iOS to hold the scene's orientation through `UIViewController.prefersInterfaceOrientationLocked` (iOS 26 and later), the control iOS gives iPad-style windows.
  SwiftUI has no modifier for it and the player's view controllers are SwiftUI's own, so on the Duo Vivid answers through `UIViewController`'s default getter; other devices are untouched.
  Half folded, the player's portrait hold goes the same way, since that only happens on the inner screen.
  In the simulator on iOS 27.2 the inner screen's scene reported `isInterfaceOrientationLocked` as true with Lock on and false with it off, and blurbery confirmed that Lock holds the screen against a turn; the half-fold hold wasn't tried.
  Vivid no longer turns the Duo's player from the motion sensor, so with iOS's Portrait Orientation Lock on the video turns only if iOS turns it, which may leave it in portrait after an unfold.
  That case hasn't been tested.
- **Player controls:** on the cover screen the video fills the whole screen, but the safe area leaves out the side strip, so controls laid out in it stood to one side of the picture.
  The player hides the status icons, which leaves only the camera at one end of the strip to avoid.
  So on the Duo the controls layer, the Skip Intro and Skip Credits buttons and the loading dots run under the strip, in portrait and landscape, and the play and 10-second skip buttons, the brightness and volume capsules and the loading dots are centred on the whole screen.
  The selectors, timeline and times reach both edges, and the Skip Intro and Skip Credits buttons, which sit at the bottom right, stand 24 points from the screen's edge, in each case except with the strip on the right in landscape.
  The top row (close, the title, PiP and AirPlay) always stays beside the strip, in line with Lock, the close button shown while loading and player notices, which are separate layers that keep to the safe area.
  The camera is at the top of the strip in portrait and when the strip is on the left in landscape; with the strip on the right in landscape it's at the bottom, and there the bottom rows (the selectors, timeline, times and the Skip Intro and Skip Credits buttons) stay beside the strip as well.
  The inner screen has no strip under the player and is unchanged, as are other devices.
- **Side status bar:** on the cover screen, and on the inner screen in landscape, iOS runs the status bar down an 84-point strip on one side.
  The tab bar stands vertically in that strip on the status icons' line, only as tall as what it shows, with a round highlight on the selected tab.
  It ends 20 points above the bottom of the screen, as far as the platter behind the camera and status icons starts below the top.
  It rests minimised, showing only Search and, under it, the current tab's symbol in its highlight.
  If the selected tab isn't in the bar, the first tab's symbol stands in without the highlight, so the bar can always be opened.
  Tapping that symbol opens the bar to Search, every tab and the profile, in that order; picking a tab, Search or the profile (which opens Settings) minimises it again.
  The bar grows upward from its bottom end, so Search slides up as it opens.
  With Search and Profile swapped in Settings, the profile leads the open bar and Search ends it, and Search still shows minimised.
  Library, Search and Calendar move their page tabs to the bottom; Library's row of libraries stays at the top.
  Beside the strip the tabs' pill is capped to the open tab bar's length (308 points with four tabs), so the two pills are the same size while the bar is open.
  The tabs float over the page there, so the whole of each tab takes a tap and the gaps between them pass nothing to the posters behind.
  There the page tabs are 50 points tall, as tall as the tab bar is wide, and end 20 points above the bottom of the screen, level with the tab bar.
  On the cover screen, the Home and Calendar refresh pills and the system refresh indicators on other pages centre on the whole screen while the list stays beside the status strip.
  The scrolling glass strip at the top of Home, Library and library pages is off there.
  Home's spotlight artwork runs under the strip, and keeps its slower-moving parallax on the inner screen.
  The spotlight's slides run under the strip too: the logo, metadata and page dots are centred on the whole screen rather than beside the strip, and a swiped slide comes in from the screen's edge.
  The logo and metadata keep the width they had beside the strip, so a logo that fills it reaches 22 points into the strip on the cover screen.
- **Loading your Home:** the page shown while a profile opens centres its logo, status text and loading dots on the whole screen, not beside the strip, with the dots under the text.
- **Portrait tab bar:** the inner screen in portrait has no side strip, and the platter lies across its top trailing corner.
  The same minimised tab bar lies across the bottom trailing corner, as on other iPhones and iPad: 20 points in from the trailing edge and centred 48 points above the bottom, as the platter is from the top.
  It opens towards the leading edge, so its trailing end stays put.
  It floats over the page and stays put while scrolling, as the side bar does; pages keep room under their content for it, so the last row scrolls clear.
  Page tabs stay at the top of their pages there at full width, 50 points tall like the tab bar.
- **Search and Settings slide:** on the Duo iOS lays a navigation bar out differently unless its page stands exactly where it rests: 14 points higher, with a 20-point wider trailing margin on the cover screen.
  A slide that really moves the page therefore ended with the title and search field jumping into place.
  On the Duo, Search and Settings stay at their resting position through the open and close slides, and the whole drawn page slides as one layer in a 0.34-second Core Animation.
  Pulling a page down to dismiss it still moves the page itself, as before, so the bar's layout may shift while it's dragged; that hasn't been looked at.
  Other iPhones and iPad keep the usual move from the bottom.
- **Glass:** every glass surface on iPhone and iPad uses the glass made for the Duo: UIKit's regular Liquid Glass under a 30% black shade, with no colour tint, to sit close to the platter behind the Duo's camera and status icons.
  On iOS 27.2 the platter's body is darker than regular glass, close to the app's page background, so it disappears on a flat dark page; the shade brings Vivid's surfaces down towards that.
  The match was judged by eye in the simulator and isn't exact: Vivid's glass keeps a faint bright rim the platter doesn't have.
  `vividGlass` and Vivid's glass button styles use it on iOS 26 and later, through `PhoneDuo.usesPlatterGlass`; iOS 18 to 25 keeps its material and rims, and Apple TV keeps SwiftUI's Liquid Glass with its tints and rims.
  It started as a Duo-only change and now covers every iPhone and iPad, so their glass pills, buttons and player controls match.
  The rims Vivid draws on the tab bar, Search's type tabs, Play and a menu's main action are left off.
  With no tint, the player's Play and Pause symbol is white on the same glass as the other controls rather than dark on a white disc (on iOS 18 to 25 too, where the player's flat fill never took the tint), and an expanded series card in Downloads has the same glass as a collapsed one.
  UIKit's glass can't react to a touch, so the X, back and Play buttons, Next Up's Play Now and the Downloads menus' main actions shrink and dim a little while they're held.
- **X and back:** whenever the tab bar is hidden, a page's X or back button, a 50-point glass circle, stands where iOS stands a navigation bar's own back button on the Duo.
  On the cover and in landscape that's in the strip: centred on the status icons' line 48 points in from the screen's edge, 4 points under the band iOS keeps for the icons, so its centre is 199 points down on the cover and 149 in landscape.
  On the inner screen in portrait it's the top leading corner, centred 44 points in and 48 points down, level with the status icons in the opposite corner.
  This covers detail and actor pages, Search, Settings, Settings pages and pages opened from the tabs.
  First-run setup's address page and Add Server's choice, address and sign-in pages use it too; Silo's setup page and the first-run sign-in page have no Back, as on other iPhones.
  The signed-out pages and the pages shown while a sign-in finishes (Silo's profile choice and the failure page) sit outside the tab shell, so they measure the strip themselves.
  Their centred column is centred on the whole screen on the inner screen, keeping the strip's width clear on the far side, and stays beside the strip on the cover.
  The positions were measured against Apple's Settings and a plain navigation bar in the simulator on iOS 27.2.
  On pages inside a navigation stack the button is added to the navigation controller's view, above the navigation bar, while its page is the one on screen.
  Drawn in the page it sat under the bar, and a bar that reached down over it took its taps: My Requests' large title did in portrait.
  The Search page doesn't move for the keyboard (its pages make room for it themselves), so the X stays put on the cover screen while typing.
  Vivid keeps edge swipe back on pages whose back button moved; that hasn't been tested yet.
- **Search:** the Duo's Search has no navigation bar, so nothing darkens behind a bar as the page scrolls.
  Its field is a 50-point glass pill on the line a navigation bar's row takes, 48 points down, and results fade out under it as they scroll up.
  On the inner screen the field, the recent searches, the page's messages and the type tabs are centred on the whole screen: in portrait the field stands between the X and the status icons, 140 points clear of each edge, and in landscape it keeps the strip's width clear at both sides and is at most 640 points wide.
  Results keep the width beside the strip there, like every other grid.
  The cover is too narrow for that, so there the field and the tabs stay beside the strip, in line with the results.
  The recent searches and the bin wrap onto as many centred lines as they need instead of scrolling sideways.
  Before anything is typed, the Search Vivid prompt is centred in the room under the recent searches and above the keyboard; when a full history leaves too little room on the cover, the prompt is left out.
  My Requests is a second glass circle next to the X, under it in the strip and beside it in portrait, where the keyboard never covers it and it stays in reach while results are showing; the Duo's page has no My Requests button of its own.
  Beside the strip the type tabs stand at the bottom, 8 points above the keyboard while it's up.
  My Requests has no navigation bar on the Duo either: its title stands on the same line, centred like Search's field, and on the inner screen its No requests yet, loading and error messages are centred on the whole screen.
  Its cards fill the same columns as Search's results and the library's grids: three on the cover, four on the inner screen in portrait and six in landscape.
- **Status bar widgets:** iOS 27.1 reports the band it keeps clear at the top of the strip, or of the top corner in portrait, for the camera, the status icons and any widgets added there.
  With just the time and connectivity icons it ends 170 points down on the cover, 120 in the inner screen's landscape strip and 82 in its portrait corner, and the layouts above are placed for that.
  When widgets make it longer, the X and back buttons in the strip, Search's My Requests button under the X and the Settings avatar bar move down by the same amount.
  In portrait the X and back buttons are in the opposite corner and stay put.
  The tab bar stays put until the band comes down to about its top, and then its tab rows get shorter so its bottom stays put.
  Builds without the iOS 27.1 SDK keep the usual positions.
- **Scroll bars:** pages are meant to show no scroll bar on the Duo.
  They're hidden at the app's root view, which every SwiftUI scrolling page inherits, and separately in the four player views that ask for a visible scroll bar on other devices: the quality, chapters and Song lists and the track sheet.
  Other devices keep theirs.
  This hasn't been confirmed on screen yet, and a UIKit scroll view that doesn't read SwiftUI's setting could still show one.
- **Grids:** Library-page, Search, Watchlist, Favourites and collection grids fit posters to the inner screen: six across in landscape and four in portrait.
  The cover keeps three.
- **Detail pages:** the inner screen keeps the iPhone portrait design in both orientations, with its parallax and artwork glass, and no glass bar or title fading in while scrolling.
  Play shares a row with Favourite, Watchlist, Watched, Shuffle and More (Shuffle on series only, More while it has something in it), whose circles match Play's height with even gaps and have no captions; the row, synopsis, credits and playback selectors sit in one 560-point column centred under the logo, and the season chips are centred.
  Download stands next to the X or Back button: under it in the side strip and beside it in portrait.
  In landscape a Studios & Networks logo is centred on the whole screen.
- **Artwork across a fold:** folding or unfolding redraws artwork at the new screen's size.
  On iPhone and iPad, artwork that is already showing stays up while the new size loads and is swapped in once it is ready, so Home's spotlight stays sharp instead of dropping back to its blurred preview.
  If the new size fails to load, the earlier picture stays.
  The same holds when an iPad turns or its window is resized; Apple TV is unchanged.
- **Settings** uses the iPhone overview on the cover and in portrait.
  In landscape on the inner screen, the left column holds search and the page list, and the detail column starts on General.
  Selecting a page starts its detail column at the first screen.
  Folding, unfolding or rotating keeps the page that's open, with any page opened from it, and the left column selects that page.
  So a page chosen on the inner screen stays open on the cover, with Back to the overview, and unfolding on the overview opens General.
  The side strip keeps the avatars under one glass control.
  The X closes Settings at the first screen and Back returns one level in the detail column on a pushed page.
  With more than one profile, the list includes Profiles for switching or rearranging them.
- **Half folded:** folded like a laptop with the inner screen in portrait, Search focuses its field so the keyboard opens on the lower half (not while a detail page, the player or a pushed page covers it), and the player moves the video above the crease with a control deck below it (see the [playback guide](playback/README.md#iphone-and-ipad-controls)).
  Next Up keeps the video filling the top half there, with its panel below the crease, rather than shrinking it into a mini player.
  This reads the hinge and the crease with iOS 27.1 APIs, which only build with the iOS 27.1 SDK; CI builds with Xcode 26 and leaves the half-fold behaviour out.
- **Launch:** the starting logo is centred on the whole screen rather than beside the strip.
- **Who’s watching:** the arc, title and footer are centred on the whole screen rather than beside the strip, on the cover screen and on the inner screen in both orientations.
  On the cover screen the profile to the strip's side sits in the strip, below the status icons.

blurbery checked these layouts in the iPhone Duo simulator (iOS 27.1, Xcode 27.1), folding and turning it with Device Hub, including the half-folded player and Search.
None of these layouts has a recorded check on a physical iPhone Duo.
Live is the exception: blurbery has used it on one, folded and unfolded (see [Playlists on iPhone, iPad and iPhone Duo](#playlists-on-iphone-ipad-and-iphone-duo)).
Settings keeping its page across a fold was checked in the simulator on iOS 27.2 (Xcode 27.2) with Playback, Servers, a profile's own page, and pages opened from Playback, Profiles and My Requests.
The Next Up sizes on both screens and its half-folded layout were checked in the simulator with a placeholder video, not with real playback reaching Next Up.
The player opening in portrait on the cover screen, turning to landscape after an unfold and back to portrait after a fold was checked in the simulator on iOS 27.2 (Xcode 27.2).
The centred player controls and loading dots on the cover screen in portrait were checked in the simulator on iOS 27.2, with Chapters tapped in the strip and its popover opening from the button.
Search, My Requests and the X, back and My Requests buttons were checked in the simulator on iOS 27.2 (Xcode 27.2) on the cover and on the inner screen in portrait and landscape, with the keyboard up and down and across folds with a page pushed, in Search, Settings and a page opened from Home; no widgets were added to the status bar for it.
The cover screen in landscape, either way round, and the camera's place at the bottom of the strip there weren't looked at; that place is worked out from the portrait layout.
Edge swipe back, the player turning with the device on the inner screen, its lock on the inner screen and its release on a fold, real hinge angles and the PiP and AirPlay buttons in the half-folded deck, which the simulator can't show working or weren't run there, still need a device.
Moving down for widgets was checked on the inner screen in landscape by making the band 40 points longer in a test build; adding a real widget hasn't been tried yet.
Artwork across a fold was checked by folding and unfolding with Home showing; an iPad turning or resizing its window and a new size failing to load are described from the code and haven't been run, and the blurred spotlight never showed in the simulator before the change.
Home's spotlight centring was checked in the simulator on iOS 27.2 on the cover screen and on the inner screen in both orientations, and the swipe by hand on the cover screen; no frame was captured mid-swipe.
A strip on the leading side, status bar widgets, VoiceOver and Reduce Motion weren't checked for the spotlight.

## Diagnostics reports

Vivid keeps crash, freeze and problem reports on the device so testers can send them without anyone having to notice or describe a problem.
Nothing is uploaded automatically.
Reports leave the device only when someone chooses to send them.

| Source | Platforms | What it records |
| --- | --- | --- |
| MetricKit | iPhone, iPad | Crashes, hangs, CPU and disk-write exceptions and slow launches, with call stacks. tvOS has no MetricKit. |
| Crash capture | iPhone, iPad, Apple TV | The crash signal, and the name and redacted reason of an uncaught Objective-C exception, read on the next launch. The handler only writes four bytes and restores the previous handler, so Apple's crash reports and MetricKit still see the original crash. |
| Exit marker | iPhone, iPad, Apple TV | The app ending while in the foreground without a crash signal: a system kill after a freeze or on low memory, or an unknown cause. |
| Freeze watchdog | iPhone, iPad, Apple TV | The main thread not answering for 1 second, or 2 seconds while the app is still opening, and [where it was stuck](#where-the-app-froze). |
| Playback failures | iPhone, iPad, Apple TV | Playback that ends in failure, with the failure reason, play method, server type and the position rounded to the minute. |
| App errors | iPhone, iPad, Apple TV | Essential-tier error log lines that point at the app, such as unreadable server responses. |
| Download failures | iPhone, iPad | A download that failed for good: the stage (registration, preparing, transfer, saving or the server's own preparation), server type, HTTP status or `URLError` code, an error token, the quality preset, whether it was part of a season or series download, and how many retries it used. No titles, item or download IDs, file names or error text. |

Standalone MetricKit reports contain the system's diagnostic details and any available call stacks, without Vivid's activity or recent events.
Reports Vivid captures itself can include what the app was doing (opening, browsing or playback, the play method, how many minutes playback had run, memory warnings, and the app's memory use, peak and remaining headroom, sampled every 30 seconds and at each memory warning) and about the last 40 essential app events.
Those events come from the existing `DiagTrace` lines, which use fixed messages and state tokens; they go through the diagnostics redactor, and playback session IDs and the per-launch run ID are removed.
The redactor replaces each server host with a `[host:…]` token, a short SHA-256 of the host mixed with random bytes made at launch and kept only in memory, so one host keeps the same token across a launch's events but tokens can't be matched between launches or checked against a guessed domain.
MetricKit call stacks are allow-listed rather than redacted, because their binary UUIDs and offsets are needed for symbolication.
Vivid walks MetricKit's nested frames iteratively and saves each stack as a flat list in depth-first order, with a `depth` on each frame (0 for a root).
It keeps up to eight stacks, 256 levels deep, with a limit of 3,000 frames across the report.
In earlier builds, encoding deeply nested frames could overflow the stack of the background thread reading the payload and crash Vivid at launch.
Vivid flattens older reports on first read and keeps their original IDs.
If the rewrite fails, the original file stays in place for the next read.
A new report's ID depends on the stored form of the stack, so flattening the same payload can give it a different ID.
While Vivid holds converted MetricKit reports, it checks for a replay by reconstructing the earlier ID from the incoming diagnostic, including its build, exact end time, details and retained frames.
It encodes the old nested form on a separate thread with a larger stack.
At the frame or depth limit, Vivid records whether it cut off any children so it can reproduce the earlier ID.
A stored report that names the nested form and can't be read without recursion is removed, never decoded.
No titles, item IDs, server addresses or account details are recorded.

Server reachability enters the report context only when it changes.
Recording it on every response rewrote the exit marker each time, and because any settings write wakes iCloud preference sync, a signed-in Apple TV re-read its server settings every two to three seconds, including during playback.

The exit marker and the background context are kept in their own settings store, which iCloud preference sync ignores.
So are the edition picks and places, which playback saves every 10 seconds for a title with more than one edition.
The marker is still rewritten every 30 seconds and after every freeze.
While it shared the standard store, each write woke the sync's capture, which reads Keychain and both settings stores on the main thread.
A capture that took a second or more would freeze the app, and that freeze's marker write would start the next capture 2 seconds later.
This is the likely cause of an iPad report of six freezes in 22 seconds during playback, but it was inferred from the code, not reproduced.
A capture that takes 250 ms or longer now adds `preference capture slow` to the recent events, with its duration only, so a freeze report can confirm or rule it out.
The line times only the capture's own reads on the main thread, not the server settings request or iCloud sync that may follow.

The health monitor skips setup under the test runner.
With a debugger attached at launch it skips signal capture and the freeze watchdog, but still starts MetricKit on iPhone and iPad.
When there’s no crash signal, Vivid ignores an exit marker from a debug session, an earlier build or before a device restart.
Network errors only count when they point at the app; connectivity, timeouts, TLS, server 5xx, and 401, 403, 404, 408 and 429 responses do not.
Cancelled playback, and network failures while the device is offline or the server is unreachable, are not playback failures.
When a Silo start the viewer chose, or a later re-plan, ends with a terminal failure, the playback failure records that failure's reason code.
The code comes from Silo when it refuses the plan, such as `routing_policy_unsatisfied` or `route_capacity_unavailable`, or from Vivid when it rejects the plan, such as `invalid_replan` for an incompatible plan or `attempt_limit_reached`.
Other re-plan endings, such as a replacement plan the player can't run or a re-plan with no active Silo attempt, use the message-based reason.
A refused autoplay load records no playback failure: it shows the Next Up error instead.
A recovery load that fails ends at Retry and records one.
Vivid only accepts a code of at most 32 lowercase letters, digits and underscores that starts with a letter, which limits it to a short token; it checks the shape, not what the code says.
A code named like a message-based reason (`timeout`, `not_found`, `auth`, `cancelled`, `decode`, `remux`, `network` or `playback_error`) is ignored, so a server can't trigger their special handling, such as `cancelled` never being reported.
Other playback failures record a reason read from the error message, such as `timeout` or `decode`, or `playback_error` when none fits.
On a Silo server where the direct connection has come up in any way, a playback failure also records `direct` (whether the failing attempt was on Silo's direct path) and the direct connection record described under [Silo direct connections](#silo-direct-connections).
Likewise, cancelled or paused downloads, revoked downloads, an account or profile switch, a season with nothing left to download, connectivity, timeout and TLS failures (a background transfer can't tell whether the server was down), and other network failures while offline are not download failures, and at most 10 are recorded per launch.
Only Vivid's own quality presets are recorded; anything else is recorded as `other`.
A signal the app survives is cleared when it next goes to the background, and a watchdog answer delayed by the process being suspended is ignored.
On iPhone and iPad, Vivid looks for a crash or unexpected exit with the same process ID and no call stack.
It adds the MetricKit crash details and stack to that report, marks it as a crash and keeps its original ID, sent state, context and recent events.
The extra MetricKit ID used to recognise a replay and the flag marking a converted stack stay on the device.
Earlier builds kept the exit marker's ID and recording time without the extra MetricKit ID or payload end time.
For those converted crashes, Vivid matches the process ID, build, stack and crash details to recognise a replay.
A freeze's own stack is kept in a separate field, so it doesn't count as that report's call stack and doesn't stop the merge.
Freeze tracking stops in the background. tvOS has no `sigaltstack`, so a main-thread stack overflow there appears as an unexpected exit.

Reports have plain-English titles such as “Crashed during playback: invalid memory access”, “Froze while browsing”, “Server rejected a settings change” or “Couldn't start a download”, with the technical code (for example `SIGSEGV`, `HTTP 422 · PUT /api/v2/settings/values/{id}` or `transfer · URLError -3003`) underneath.
Each also has an issue ID such as `VD-3F9A2C`, derived only from the kind, title, stable code and, when present, the top stack frame or the failing request, so the same problem matches across devices, days and app versions.
App errors include the request method and its templated path (IDs and setting keys become `{id}`), so two different failing requests get different IDs while the same request keeps one.
Similar reports are grouped into one row.

App errors, playback failures, download failures and watchdog freezes often repeat on every launch, and a season download can fail episode by episode.
A repeat of the same issue from the same source within 24 hours of the first report is counted on that report rather than added as a new one, so the list shows “happened 12 times” instead of 12 rows.
Each report keeps the details and recent events from its first occurrence, plus how many times it happened and when it last happened.
A repeat that froze somewhere new adds its stack too, up to three stacks that differ on one report.
A repeat after 24 hours starts a new report.
The 24-hour repeat count doesn't apply to crashes, unexpected exits or MetricKit reports.
On Apple TV the QR summary's count includes these repeats.

The store keeps at most 20 reports for 14 days, with a 2 MB cap on iPhone and iPad and 1 MB on Apple TV, where the files live in Caches.
When space runs out, app errors go first, then performance reports, so a burst of errors cannot push out a crash.
The store keeps at most five app errors.
App errors, watchdog freezes, playback failures and download failures each have a limit of ten reports per launch.
On iOS the folder is excluded from backups.

On iPhone and iPad, Settings → Diagnostics is the first row of the last group, followed by About.
Its row shows how many reports have not been sent.
Send posts only the unsent reports, exactly as the detail pages show them, to the [diagnostics relay](diagnostics-relay.md), which emails them to `diagnostics@vividapp.co` through Resend and keeps a copy for 30 days; each group and each report can also be sent on its own.
A report counts as sent only when the relay confirms it with a reference such as `VR-7K2M9Q`, which is shown under the button so the person can quote it, and it counts as unsent again if the same problem repeats afterwards, so those occurrences are sent next time.
If the send fails, the button explains why: offline, too many sends (with the wait), the service busy, or a report the service refused, which can't be retried.
Other Options sends the file with Mail, marking the reports sent when Mail reports them sent, or with the share sheet.
Apple TV has the same list and report pages and the same sent tracking.
Send to Vivid opens a page listing what will be sent, with Send first; Show QR Code is the fallback, a `mailto:` summary of each problem: issue ID, title, code, count and date, a line of facts (what was happening, memory use and likely cause), then as many of the app events that led up to it as fit.
It stays under 1.8 KB so it scans easily, so the full report is still on the Apple TV.
Delete All Reports is on both platforms.

### Where the app froze

A freeze report's `freezes` field says where the main thread was.
On Apple TV, which has no MetricKit, it's the only stack a freeze leaves.
It takes no part in the report's group, issue ID, repeat count or sent state.

The watchdog checks every half second.
While the main thread isn't answering it takes a sample at each check, up to four, which normally covers about the first two seconds of a freeze.
Samples from a freeze too short to report are dropped.
Each sample reads the main thread's registers in one kernel call, then follows the chain of frame pointers up its stack.

- The main thread is stopped only inside that call, which always restarts it before returning.
  Running any code of Vivid's while it's stopped could leave the app frozen for good, if the thread held the memory allocator's or dyld's lock.
- Every stack read goes through the kernel, so a bad address is an error rather than a crash.
- The stack can change while it's read, so a sample of a busy thread can hold a wrong or missing frame.
- Taking a sample allocates nothing and looks nothing up.
  Addresses are matched to images on another queue, once the freeze is over or the exit marker is written.

If a freeze reaches 2 seconds, the exit marker is written first, as before, and the samples so far are added to it a moment later.
If the system then ends the app, the unexpected exit or crash report carries the samples that reached the marker, with no `durationMs`.
The marker keeps only the length of the freeze when the app ends before they're added, when no sample could be taken, or when the lookup needs a lock the frozen main thread holds.

Each entry in `freezes` has the build it came from, `images` with the UUID of each image named, a `signature` that tells different places apart, and `samples`:

| Field | Meaning |
| --- | --- |
| `afterMs` | How long the watchdog had been waiting for an answer when the sample was taken. The freeze can have started about half a second earlier. |
| `count` | How many samples in a row were identical. A high count suggests it was stuck in one place; samples that differ suggest it was still working. |
| `frames` | Innermost first, as `Vivid +0x1a2b3c +0x1f00`: an image, then the offset of each neighbouring frame in it. The first offset is where the thread was and the rest are return addresses. |
| `linkRegister` | The caller of the first frame when that frame is a system call, which has no frame record of its own. Otherwise it's usually out of date. |

A stack of more than 120 frames keeps the inner 80, the outer 40 and up to 40 of Vivid's own frames in between, and says how many it left out.
At most 1,024 frames are read, and a sample that stops there ends with `(more frames not read)`.
Only image names, image UUIDs and offsets are kept, never addresses, symbol names or anything else read from the stack.

The app's own image is `Vivid` on iPhone and iPad and `VividTV` on Apple TV.
To read one of its frames, find the archive for the entry's `build`, check that its dSYM's UUID matches `images`, then give `atos` the offsets:

```sh
# Apple TV; use Vivid in place of VividTV for iPhone and iPad.
dwarfdump --uuid VividTV.app.dSYM
atos -o VividTV.app.dSYM/Contents/Resources/DWARF/VividTV -arch arm64 -offset 0x1a2b3c 0x1f00
```

A debug build's code is in `Vivid.debug.dylib` or `VividTV.debug.dylib` inside the app, which `atos` can read directly.

A return address points just after the call, so the line shown can be the next one.
System frames need the device support files for that exact OS version, which Xcode copies from a device running it; the image names alone often show enough.

### Latest playback

Settings → Diagnostics also keeps one record of the latest playback, for problems that don't end in a failure, such as choppy video, audio dropouts or lip-sync drift.
A reload continues the record only while it is still open and the source URL is unchanged.
Opening a different URL starts a new record, even for the same title.
It records the setup (audio output and channels, display HDR formats and refresh rate, Match Content, server type, play method and whether the player opened with video turned off), the media as decoded and as output (codecs, resolution, dynamic range, frame rate, passthrough or decoded audio), totals for dropped, decoder-dropped and late frames, worst A/V sync, rebuffering, seeks, display switches, reloads, audio output changes, audio session interruptions, route changes, the player's holds, media services resets and audio faults, how playback ended (including the failure type), and a per-minute timeline covering every played minute, with the app's memory use and anything that went wrong in it.
Apple TV's When it happened list shows only the minutes that had a problem.

On iPhone and iPad it also counts how often the player controls appeared and the shortest time they stayed.
When they go away within 1.5 seconds of appearing, it records what showed them and what hid them as fixed tokens, such as `video_tap>background_tap` or `control>new_load`, with a count for each pair and the last 10 with how long the controls stayed.
The controls normally stay 5 seconds after the last tap, so these catch the controls vanishing straight after a tap.
A background tap within 1.5 seconds of the controls appearing keeps them up rather than hiding them, so `>background_tap` early hides only appear in records from builds before that change.
If a tester sees that happen but the record shows no early hides, the controls stayed on in the player's state and the overlay disappeared on screen instead.
The controls the player shows by itself when a video ends aren't counted, because Next Up hides them straight away.
The summary shows these as Player controls and Controls hid early, and the headline mentions any early hides.
Apple TV doesn't record them, because pressing Menu dismisses the controls at once by design.

Played time only counts while video is on screen, so opening, buffering before the first frame, pauses and seeks are not playback.
The 5 seconds after starting, seeking, resuming, recovering from buffering, a display switch starting or ending, a speed change or an audio track switch are warm-up: dropped frames there are counted separately, late and decoder drops and A/V sync readings are ignored, and buffering that begins then isn't a rebuffer.
That buffering is still recorded as waiting to load, with the total and the longest single wait, so playback that got stuck after a seek shows up; a wait of 10 seconds or more is named in the headline.
Paused time after playback starts is recorded too, so the gaps between played time and a session's length are accounted for.
While the app plays audio in the background on iPhone or iPad, video frame drops and A/V sync aren't counted; picture in picture still counts.

Every played minute also records Vivid's highest memory use in that minute, as the system counts it against the app's limit, so a session the system closed for low memory shows how fast memory climbed.
The timeline stops at 240 minutes, so after four hours of playback its last minute keeps the highest reading of all the time after it.
The summary gives the first and highest readings, and on Apple TV each problem minute shows its reading.
The summary also says whether the display refresh is a whole multiple of the video's frame rate, with both rates; when it isn't, motion can look uneven even with no dropped frames.
That's expected on fixed 60 Hz phone screens and something Match Content can fix on Apple TV.
The record also counts stalls: the playhead not moving for 2 seconds or more in steady playback without buffering.
This catches a stalled audio clock, which A/V sync can't show, because video waits for the audio clock and the drift stays near zero.
It keeps the longest single stall and the last 10 stalls, each with its length, when the playhead stopped and what it followed, such as `passthrough,after_interruption 12 s at 1325 s`.
A stall's length runs from when the playhead stopped to the last position sample that still found it there.
It counts at most 5 seconds for each gap between position readings.
What it followed is worked out when the stall is noticed, at least 2 seconds after the playhead stopped, depending on when the next position reading arrives.
The first token is the audio path at that moment (`passthrough`, `pcm` or `audio_unknown`), followed by any of `after_hold`, `after_interruption` and `after_route_change` that happened from 15 seconds before the playhead stopped up to that moment, so an event in the gap before the stall was noticed counts as well.
`stallContexts` counts the stalls by that key.
Resuming starts 5 seconds of warm-up, when a stall can't begin, so a freeze straight after Play is timed from the last warm-up reading and still names the hold it followed.
Times written as `at 1325 s` are whole seconds since the session opened, paused time included.

The record keeps counts and fixed tokens for audio session events and local holds.
They show what happened around a stall without establishing its cause.
The Apple TV summary shows the stall count and total duration, and When it happened gives the time stalled in each affected minute.
The full record adds the longest stall, recent stalls and their context, interruption and route details, holds, resets and recovery steps.

- Interruptions: how many began and ended, how many endings came with the system's suggestion to resume, and the last 10, such as `began:default at 1325 s` and `ended:should_resume at 1410 s`.
  On iPhone and iPad each beginning is also counted by the system's reason: `default`, `app_was_suspended`, `built_in_mic_muted`, `scene_was_backgrounded`, `route_disconnected`, `device_unauthenticated`, `other` or `not_reported`.
  Apple TV gives no reason.
  The recorder listens for the interruption notification itself while a session is recording, so an interruption the player didn't pause for is still counted.
  It records each one as the notification arrives on the main queue.
- Route changes: a count for each of the system's reasons (`new_device_available`, `old_device_unavailable`, `override`, `wake_from_sleep`, `no_suitable_route`, `configuration_change` or `unknown`) and the last 10 with the output port type before and after, such as `old_device_unavailable:headphones>speaker at 1325 s`.
  Port types use the audio output tokens, or `none`.
  A change is counted as its notification arrives on the main queue, and its entry in the list follows once the output the route changed to has been read off the main thread.
  That output is read just after the change, so two changes close together can show the same output, and a change right before playback stops may be left out of the list but is still counted.
  Vivid's own category changes are left out, and the audio output changes total still counts only a new device, a lost device and an override.
- Holds: each time the playback controller holds the player for an [interruption or a lost personal output](cores/player-engine.md#interruptions-and-lost-headphones), counted once when the hold begins, as `interruption` or `output_lost` when Vivid meant to be playing (the play intent or Picture in Picture's Play) and `interruption_while_paused` when an interruption began without either.
  The engine's own state doesn't decide this: Picture in Picture's Pause clears the play intent like the player's own Pause, so an interruption after it counts as `interruption_while_paused`.
  Losing headphones over a paused title alone starts no hold.
  If a title is still on its way, including between episodes, losing headphones can start a hold without pausing a committed player.
  An active recording counts that as `output_lost_while_paused`.
  Headphones lost during an interruption keep the hold that is already open, under the name it began with, until Play.
  A hold that a replacement load carries into a new record isn't counted there, and nor is its end, unless a later interruption or lost output pauses playback under it.
  What ended each hold is counted as `play`, `window_play` (the Picture in Picture window), `interruption_ended` or `session_end`, with the total seconds held and the last 10 ended holds, such as `interruption>play 42 s at 1325 s`.
  A hold still open when the record was saved is in the first count only.
  The app's hold reports these to the recorder at the places it sets and clears a hold, and the report changes nothing in the player.
  Stopping, reloading or replacing a player doesn't end the app's hold.
  When the record itself ends, it closes any hold it has been counting as `session_end`.
  A restart of the system's media services holds an open player too, counted as `media_services_reset`, or as `media_services_reset_while_paused` when nothing was playing.
- Media services resets: how many times the system's media services restarted while a player was open (`mediaServicesResets`), and what the player then did about its [dead engine](cores/player-engine.md#after-a-media-services-reset), as a count for each step (`mediaServicesRebuilds`) and the last 10 with their times (`recentMediaServicesRebuilds`), such as `started at 1325 s` and `rebuilt at 1326 s`.
  A reopen records `started`, then `rebuilt`, `failed`, `cancelled` or `deferred` if the title ended before it reopened.
  If a reset interrupts startup and the engine fails to open, `started` records the retry for either an ordinary load or a rebuild.
  A reset that has to wait records `deferred`, and a player with nothing to rebuild records `not_needed`.
  For a Silo stream that has to start again at the playback position, `reanchor_requested` means Vivid asked Silo to reanchor the stream.
  Only a committed plan records `reanchored`.
  A fresh session on a server without reanchoring support records neither step.
  A new recording never receives another recording's delayed results, with one exception: the recording the reset's own rebuild goes on in.
  When the replacement starts a new recording, it takes the later steps, such as `reanchored` or `rebuilt`.
  It counts the latest reset's steps so far again at the time it adds them to the new recording.
  Earlier resets contribute to the old totals only.
  `mediaServicesResets` stays with the recording that saw the reset.
  A rebuild whose load the engine failed ends the record first, so with no retry it shows as `started` with a failed ending and no later step.
  A replacement can therefore have rebuild steps without a reset count.
  A record with neither resets nor recovery steps omits all three fields.

- Audio start: `setup.followedPrevious` says whether the title followed another in the same player, as `automatic` (Next Up's count, a queue) or `viewer` (Play Now), and is left out for a player's first title and for a reload.
  `audioStart` keeps the first 24 steps of the audio output, in tenths of a second since the session opened, such as `previous_player_closed at 0.3 s` and `player_playing at 1.4 s`.
  The steps are the replaced player closing, the passthrough `AVPlayer`'s own state (`player_paused`, `player_playing`, or `player_waiting` with its reason), `playback_not_engaged` and `compressed_start_failed` (see [slow AirPlay starts](cores/player-engine.md#slow-airplay-starts)).
  `playback_not_engaged` alone is part of every working AirPlay start.

`audioStart` can fill up in a long session, so later changes of the passthrough `AVPlayer`'s state aren't in the record.
To confirm a parked clock, compare successive positions even when the player reports playing.
Startup is split into the time to the first frame and the time until the playhead first moves; until then a shown first frame is held and isn't played time.
Each audio route is recorded with its reported output latency, Apple's reported rendering mode and the channels the output port negotiated, as counts and tokens only, never port or device names.
On iPhone and iPad it also notes whether video is on an external screen.

The AirPlay readings below are for AirPlay audio, where Lucid keeps playing on the device; during an AirPlay video hand-off on iPhone or iPad, Lucid is paused and the receiver plays its own stream.
On AirPlay, Lucid's audio clock comes from Apple's audio output: AVPlayer for compressed AC-3 and E-AC-3, the sample-buffer renderer's synchroniser for PCM.
On HomePod with compressed audio, device traces show AVPlayer's clock stays parked until the speakers play, about the route's 2.0 s reported latency, and blurbery confirmed audio in sync on that route, so A/V sync there is measured against what is heard.
Before the anchor-start fix that parked clock ran video 2.4 s ahead of the sound while A/V sync read near zero; the stall and startup counts now show that case.
On the PCM path over AirPlay, A/V sync is measured against Apple's synchroniser clock rather than what is heard.
Up to Lucid Engine 0.5.1 it could read near zero while the sound was [early after a start or a seek](cores/player-engine.md#audio-support).
0.5.2 corrects that for the bounded PCM output Apple TV uses over AirPlay, measured on an Apple TV 4K (3rd generation) with a HomePod stereo pair; PCM from iPhone and iPad is unchanged.
The reading still can't show what the speakers play.
Apple's rendering mode is a read-only result, and Vivid has seen it report not applicable while Atmos content was playing on HomePod, so it isn't proof either way.
AirPlay receivers don't report which formats they decode.
A value the player didn't report is listed under Not measured instead of showing zero; on AirPlay the receiver's formats are always unknown.
The output dynamic range is what the display can show, not only what the player sent.
Lucid asks for Dolby Vision for every Dolby Vision video without checking the display, so on a display that doesn't list Dolby Vision the record gives the base picture's range (HDR10 or HLG) when the display lists it and SDR otherwise, and the summary's Video row adds what it was shown as.
Until the display's formats are known the player's own label stands, and the record works the output out again whenever it reads them, so the order the two arrive in doesn't matter; a read that finishes after a newer one is ignored.
The lowest network speed is the lowest rate the player read the stream at while filling its buffer, taken once it has been filling for 5 seconds.
With a full buffer, or at the end of the file, the player reads only as fast as the video plays, which says nothing about the network, so those readings are left out.
A playback that never spent 5 seconds filling lists the network speed under Not measured.
Values come from properties the player already publishes, plus a read of two frame counters and the app's memory footprint (one cheap system call) once a second and of bitrate and display rate every 10 seconds, off the render path.
Apart from that memory read, the main thread only updates counts; Apple's audio-route and HDR queries, JSON encoding and file writes run on a background queue, the writes in order; codec and format names are kept only when they are short tokens, so no free text, addresses or titles reach the record.
The record stays under 64 KB however long the video, and is saved when playback stops, when the app goes to the background and once a minute.
Launch with `-vividDisableSessionRecorder` to turn recording off for comparison.

On every device the Latest Playback page has Send Latest Playback, which posts the record to the diagnostics relay and shows the reference or the reason it failed.
Above Send, an optional What happened? field lets the tester describe the problem in up to 500 characters; it's added only to the copy that's sent (never to the saved record), trimmed, with control and text-direction characters removed, and the relay puts it in the email body.
The problem-report Send on iPhone and iPad and Send to Vivid on Apple TV have the same field.
On iPhone and iPad, Other Options (Mail or the share sheet) attaches the same file Send would, note included.
Sending a single group or report from its own page doesn't carry the note, and on Apple TV Show QR Code opens an email on the phone, where the tester can write instead.
On iPhone and iPad the page also shows exactly what is sent and Other Options (Mail or the share sheet).
On Apple TV it shows the summary and the problem minutes, with focus starting on Send.

### Silo direct connections

Everything Vivid does about a Silo server's [direct connections](cores/silo.md#direct-connections) is recorded, so a report can say why a title did or didn't use the direct path without anyone reproducing it.
The record is kept in memory for the run of the app and appears in three places.

- Every change of the connection's state or its reason, every enrolment answer and every engine start is an essential line in the recent-events trail (`network/SiloDirect`, with `outcome`, `error_code`, `status` and `duration_ms`), and each title's use of the direct path is a `playback/SiloDirect` line with its `reason`.
  A failure is a warning, not an error, so a path that didn't come up never files an app error.
  Repeated identical renewal failures are counted, not repeated, and a state that hasn't changed (the switch off, an address that can't use the direct path) writes nothing on a trip to the background and back.
  A server that says no each time it is asked again writes its line once: the state moves to `starting` only after the server has said yes.
  A Silo replan of a plan on the direct path adds `direct_decision` (`keep`, `keep_after_failure`, `leave_counted`, `leave_uncounted`, `leave_instead_of_reanchor` or `drop_for_intent`) to its `playback/PlaybackSession` "protocol v3 replan requested" line.
  A failure replan on the direct path also adds `direct_failure_class` (`media`, `transport` or `unknown`) and `direct_evidence` (`gone`, `path_down`, `transport_failed`, `healthy`, or `none` when the engine wasn't asked), and any replan after an engine failure adds the engine's integer `failure_code`.
- A playback failure report carries `direct` and the whole record as `direct_connection`.
- The latest playback record carries the record as `setup.directConnection`, taken when the record is saved.

Crash, freeze and unexpected-exit reports carry two context values instead: `direct_connection` (the state) and `direct_engine_loaded`, which is present only when the engine's library was in the process.

The record holds the switch (`row`), the state (`off`, `ineligible`, `starting`, `ready`, `cooling_down` or `disabled_for_run`) with its reason token, the failure count and pause, the capability document's head (`state`, `allowed`, `protocol_revision`, the API host's state, the HTTP status and its age), the enrolment (state, counts of enrolments, renewals and failures, the last HTTP status and problem code, the lease length and whether the node key is stored), the engine, the last 24 state changes, the last 40 engine events, and for the latest playback whether it asked for the direct path, what the plan said, how many replans kept it, and why and how long after the start it fell back.
The engine part holds whether the build carries it, whether it is loaded and how long loading took, its version (`vdc`, `api`, `status_schema`, the protocol revisions and what it is built from), a load failure's reason and the loader's scrubbed text, the times to a gateway and to a confirmed path, the engine's own state, path, error (code, name, scrubbed message and HTTP status), the `cause` of a missing path when the engine names one (the same members with the operation that failed) and every count it reports by dotted name (such as `gateway.gateway_421`, `gateway.path_lost`, `coordination.registration.failed` and `coordination.ticket_rejections`), the last failed start with its code and HTTP status, and the receive window granted.
An engine event is one line: its sequence number, type, error name, HTTP status, operation, path, the class of the endpoint, times and byte counts, and the engine's text with URLs, addresses, ports and host names replaced.
A failed start's own events, read from the engine's process ring, are kept with a `start` prefix.
Before an engine is stopped its status and unread events are read once more, so the record of a failure holds the events and counts that explain it, including for a start that never got a path.
A device where the direct path has never got as far as the server (the switch is off, or the address can't use it) records only `row`, `state` and `reason`.
The state is `cooling_down` only while a pause lasts; once it has ended the state is `off` with the reason of the pause.
An engine event that two reads return at once is recorded once.
Reason tokens are fixed, such as `row_off`, `engine_open_failed`, `engine_symbol_missing`, `engine_api_mismatch`, `http_address`, `local_route`, `overlay_address`, `server_disabled`, `not_allowed`, `host_unavailable`, `unknown_revision`, `capability_failed`, `capability_changed`, `device_limit`, `session_expired`, `ticket_rejected`, `ticket_rejected_repeatedly`, `coordination_failed`, `gateway_closed`, `lease_expired`, `engine_failed`, `not_ready`, `start_interrupted`, `stalled`, `start_stalled`, `path_lost`, `left_after_failure` and `playback_failed`.

Nothing in it identifies the server or the network.
A ticket, a node key, the gateway's secret and port, and the bearer never enter it.
Nothing made from the node key enters it either, because a value that stays the same for as long as the key does could link separate reports.
Earlier versions kept an eight-digit fingerprint of the node key.
Vivid removes it when it reads a latest playback record or problem report they saved, so it is never shown, exported or sent.
An endpoint is reduced to its class (`public_ipv4`, `private_ipv4`, `cgnat_ipv4`, `ipv6`, `private_ipv6` or `loopback`) where it is read, so the address is never held.
Engine text goes through the diagnostics redactor and then has keys, IPv4 and IPv6 addresses, host names, credentials and long hex or opaque runs replaced.
An address is replaced whole however the engine writes it: with a port or a scope, in brackets or a list, or as an IPv4 address inside an IPv6 one.
Times and three-part version numbers stay readable; a four-part version number reads as an address and is replaced.
A device that has never touched the direct path (every Emby and Jellyfin account, every account in a build without the engine, and a Silo one before its first check) has no record, and its reports are unchanged.
A build without the engine writes no trail line and no context value either, so nothing about direct connections is recorded for any account in such a build.
The relay accepts the record without change, because it sits inside sections the relay doesn't inspect.

Debug builds accept `-healthHangTest` and `-healthCrashTest` to block the main thread or crash shortly after launch; launch without a debugger so the monitor is active.
The blocked main thread also gives a freeze report with a known stack, which is a quick way to check `freezes`.
MetricKit payloads only arrive on devices, or through Xcode's Simulate MetricKit Payloads.

## Responsive layout validation

The results below belong to the stated development revisions.
For current TestFlight availability and exact build source mappings, use App Store Connect.
The [recorded Apple builds](release/versioning.md#recorded-apple-builds) preserve historical validation.

The [complete iOS CI suite](https://github.com/blurbery/vivid/actions/runs/34210945327) passed at `d6f5eef`: 836 tests passed, two optional live-fixture tests skipped, zero failures.
The [tvOS simulator build](https://github.com/blurbery/vivid/actions/runs/34209587128/job/102007142684) passed at `ed4734b`; the application source is identical between those revisions.
CI required explicit numeric/collection conversions for Xcode 26.3 and corrections to two stale test expectations, without changing the tested behaviour.
The skipped checks require `VIVID_LIVE_FIXTURE_PATH` and `VIVID_EMBEDDED_FIXTURE_URL`; their absence is not playback coverage.
The isolated TMDb checks passed too.
Documentation-only commits made on top of that revision reused these results rather than rebuilding unchanged app code.

The mobile platforms share features and styling, with adaptive grid columns where iPad has room.
Movie, series and actor details open full-screen. iPhone and iPad use native interactive zoom for catalogue details, retaining X and returning to the tapped poster when a matching source is available.
Spotlight and source-less routes use the system’s centred zoom.
Each detail stays on the title that was opened, with no sideways paging between titles.
On iPad, in a regular-width window, movie, series and season details copy the Apple TV hero in both orientations; Slide Over and one-third Split View keep the iPhone layout.
Sharp artwork stays fixed on screen while the page scrolls over it.
In landscape the hero fills the screen; in portrait it ends about three quarters down so the seasons and the first row show.
The logo, a heading (Movie, or Series and the season count, then genres and the outlined age rating; season pages show the episode count and genres), the synopsis, the credit and a technical row (year, runtime, the shown edition when there's more than one, quality badges such as 4K, DV P8.1 and CC, and the TMDb score) sit at the bottom left.
For an episode, the technical row shows the abbreviated air date in place of the year when available.
Below them, a glass Play sits beside icon-only glass circles for Audio and Subtitles (plus Version when there's a choice, and Edition when there's more than one), Watchlist and More.
Share and Download are in the top trailing corner, opposite the X or Back button, as on iPhone.
More holds Start Over first when there's something to resume, then the playback queue controls, Shuffle on a series, Favourite, Add to Live on a series while Live is on, the Watched actions and Request More Seasons when the series has seasons to request.
A blurred, darkened copy of the same fixed artwork eases in from just above the seasons, or the first supporting row, and is opaque just below them.
It slides up over the sharp artwork as the page scrolls and covers the whole screen once its soft edge has passed the top.
The contrast shade behind the hero text fades out under that edge at the same darkness, so only sharpness changes across it.
With Reduce Transparency on, the blur is a solid dark fill, so the edge also darkens.
The season tabs sit at the left edge.
Actor pages use Back within the retained detail stack; dragging down does not navigate back.

Detail controls sit inside the top safe area: the X or Back button at the leading end and Share and Download at the trailing end, on the same glass.
On iPhone, the scroll-driven glass title background extends to the top screen edge; iPad and the iPhone Duo have no glass title bar.
The title in that bar stays between the two controls, and gives up room for the Share and Download pill, or for Download alone when it widens to show a transfer's percentage.
The native top scroll-edge blur is hidden.
Returning from an actor or nested detail preserves the iPhone title bar at the retained scroll position; opening another title starts fresh.
Home pauses its spotlight and progress indicator until detail dismissal completes, then resumes the remaining slide time.
The covered source page does not accept touches or accessibility focus.

iPad Search uses a centred field capped at 640 points; its filters and Library's page tabs are capped at 520 points, above full-width content.
Settings subpages keep their content centred within 760 points, tightening for narrower windows.
Search and Settings support iPad rotation, although the earlier Mac layout check did not verify physical iPad rotation.
Horizontal Home and detail shelves intentionally scroll; they are not full-page grids.

The spotlight tap-area fix, three-column iPhone Search and Home-only poster settings were build-checked, installed over the existing iPhone app and launched.
Their installation is not a claim that the owner completed every interaction check.

Four `MobilePosterLayoutTests` checks passed on an iPad Pro 13-inch (M5) simulator running iOS 26.5.
The focused checks exercise actual SwiftUI poster-card sizing across 320–1366-point widths, compact and regular grid densities, all poster scales, and width changes: 240 poster configurations and 40 tab-bar configurations.
The full-width tab bar used in those checks was at most 420 points wide and tightened its spacing in narrow windows.
An unconstrained-card control reproduces the narrow-window overflow that fitted widths prevent.
These checks do not establish authenticated, end-to-end verification of every page.

No physical iPad verification is recorded for this revision.
Real-device browsing, rotation, multitasking, playback and external routes remain unverified; earlier observations do not validate the current revision.
The simulator layout checks cover mobile sizing only; Apple TV results are recorded in the [TV guide](apple-tv-browsing.md#validation).

## Interaction

Use native touch, keyboard and Siri Remote behaviour for each platform.
Keep focus targets stable while images load or leave memory.
Prefer existing component ownership over adding another gesture or focus handler.

For TV layout, read [browsing guidance](apple-tv-browsing.md) and [focus guidance](apple-tv-focus.md).
Exercise slow clicks, rapid movement, reversals and return navigation on a physical Apple TV when changing those paths.

The design is Vivid's. Server names identify connections and capabilities, not the app's branding.

On iPhone, iPad and the Apple TV season page, long-pressing a season opens its native watched/unwatched menu.
On the Apple TV series page the action sits at the end of the season selector's menu, for the shown season.
Series menus order watched actions as Episode, Season, then Series, targeting the Play/Resume episode.
Marking a movie or episode watched clears its resume point on the page, including when the change covers its season or series.
Once all episodes have loaded, the season’s Watched menu and season chip both reflect whether every episode is watched.
If the server refuses the change, the page restores the previous state.
A season selected while the list refreshes stays selected.
If a watched change interrupts the first season list request, Vivid fetches the list again when the change finishes.
This includes a refresh when the page already shows cached seasons but still needs to select one.
Season and episode pages keep their own season selected.
If a movie or episode refreshes during a watched change that the server refuses, the page uses the refreshed progress.
On tvOS, browsing episodes leaves the main resume target unchanged.
The series menu does not include Show Series Info.
Episode advancement waits for an unloaded season rather than skipping it, and the movie page responds to the remote Play/Pause button.

On tvOS, Manage Servers uses a centred 1,200-point column without a preview pane.
