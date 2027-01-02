<p align="center">
  <img src="branding/vivid-mark-silver.png" width="96" height="96" alt="Vivid silver logo">
</p>
<p align="center"><strong>Vivid</strong></p>
<h1 align="center">Apple TV Focus</h1>
<p align="center">Stable focus and predictable Siri Remote controls.</p>
<p align="center"><a href="../README.md">Home</a> · <a href="README.md">Documentation</a> · <a href="../CONTRIBUTING.md">Contributing</a> · <a href="https://github.com/blurbery/vivid/releases">Releases</a></p>

---

Every interactive zone in Vivid needs exactly one focus owner.
Let the tvOS focus engine own movement through a stable graph of focusable controls, or build one custom focusable composite control.
Do not mix the two models.

## Focus Models

Use one of these patterns for a given control.

### Native Focus Graph

Use this for ordinary rows, grids, button groups, sheets, and menus where each actionable item can be a real focus target.

- Render stable `Button`, `NavigationLink`, or `.focusable(true)` items.
  Every actionable element must be reachable by directional movement alone; tvOS has no Tab-key or pointer fallback.
- Use `.focusSection()` on a container so directional movement can enter it and land on its nearest focusable child, for example a sidebar column that does not line up with the grid beside it.
- Use `.focusScope(namespace)` together with `prefersDefaultFocus(in:)` and `resetFocus(in:)` to define where default focus lands inside that scope.
  `focusScope` does not affect directional movement; `focusSection` does.
- Use `@FocusState`, `prefersDefaultFocus`, `defaultFocus`, or `resetFocus` to seed or restore focus, not to fight the focus engine on every move.
  `defaultFocus` is evaluated when the view first appears and on automatic focus-state updates, not on user-driven moves, unless you pass `priority: .userInitiated`.
- Do not move focus programmatically in response to app state unless the focused item disappeared.
  Apple's Human Interface Guidelines say to avoid changing focus without the user's interaction; the exceptions are moving focus to a neighbour when the focused item is removed, and giving it to the player's press view when nothing on screen has it.
- Rely on the system focus effect.
  Use `.focusEffectDisabled()` only when the control draws its own focus appearance, and keep that appearance visually consistent with the platform (scale, lift, highlight).
- Keep the focused subtree mounted and structurally stable while moving focus.
- Attach `onMoveCommand` only at intentional boundaries, such as "Up from the first card returns to the top menu."
  Do not intercept normal in-zone movement.
- Move focus geometry with layout (`padding`, `frame`, alignment), not `.offset`, because tvOS resolves focus from layout frames.

Player skip prompts claim initial focus after mounting when the transport is hidden, so Select activates the skip directly.
A directional move reveals and focuses the timeline; during an intro countdown, Left/Right stays within the Cancel/Skip row and Up/Down opens the timeline.
The cinema intro prompt uses the same focus state: Skip claims focus, and while Skip All shows, Left/Right stays within the Skip All/Skip row.
Once controls are visible, normal focus movement owns navigation.
Revealing controls must not seed Skip again, and skip focus sections must wrap the buttons rather than their full-screen positioning frames.
Visible skip prompts sit above the measured transport stack with a 32-point gap, clearing the title, shortcuts and timeline.
Every skip prompt label, countdown Cancel included, has a minimum width rather than a fixed one, so a longer translation widens its button.
The remote Play/Pause command remains owned by the player shell.
While the controls are hidden, the press view that hears the remote asks for focus once when it appears with nothing focused, however long the picture took to come; it never takes focus from another control.
Skip and countdown Cancel use a native focusable view that consumes Select once on press-down, including its release/cancellation.
Their glass labels are passive; there is no second SwiftUI Button gesture waiting for release.
Arrows and Menu continue through the native responder chain.

The player panel's Song tab keeps one button in the same place through every state (Identify song, Stop, then Save to Shazam or Try again), changing only its label and action, so focus stays put when a result arrives.
When the item can't be identified the buttons go, and focus moves to the Song tab pill so Menu still has a handler to reach.

The playback queue uses native menus in More and on episode cards.
In the queue sheet and the player’s Info panel, each title owns one menu with Play Now, Move Up, Move Down and Remove where available.
The remote moves focus between titles, and selecting a command changes the order.

Next Up has four focus targets: Play Now, the round X, the auto-play toggle and the mini player.
When the next episode failed to start, Try Again takes Play Now's place as the same target, so it has focus when the screen appears; there is no auto-play toggle below it then.
The mini player sits above and to the right of the actions, outside the focus engine's straight-line search, so the action row sends Up to it and it sends Down or Left back to the row.
With a next episode, the row also sends Down to the auto-play toggle and the toggle sends Up back to the row.
Those are the only moves the screen intercepts.
Select on the mini player returns to the episode, or closes the player when no playback is left.
If that left Next Up during the credits that opened it, Menu brings Next Up back before it leaves the player.
The player surface is drawn above the slot and takes no focus, so the slot's button reports its focus through `PlayerPreviewBoundsKey` and `PlayerSurfaceLayout` draws the white ring.
Menu on Next Up closes the player.

The custom touch-surface contact observer must set `allowedPressTypes = []`.
It only handles touch events; accepting the default Select press without finishing its lifecycle can block the focused button's activation, even when that button highlights and dims.
See Apple's [tvOS gesture-recogniser note 111175673](https://developer.apple.com/documentation/tvos-release-notes/tvos-17-release-notes).
The observer remains non-preventing for touch gestures.

Good local examples:

- `TVCatalogGrid`
- `TVLibraryCollectionsView`

### Composite Focus Control

Use this when the visual control is one logical selector even though it renders multiple highlighted rows or columns.
A cascading selector is the main example.

- Make one container the real focus target with `.focusable(true)` and a single `@FocusState`.
  On tvOS the default `interactions` set already includes `.activate`, so `.focusable(true)` and `.focusable(true, interactions: .activate)` behave the same; use the explicit form only if the view is shared with iOS.
- Render rows as passive labels; do not make them `Button`s and do not attach per-row `.focused(...)` bindings.
- Store the highlighted row/column in ordinary `@State`.
- Handle all D-pad movement for the composite with one `onMoveCommand`.
- Commit the highlighted selection on Select, usually with `onTapGesture` on the focused container.
  Use `onExitCommand` for Menu/Back and `onPlayPauseCommand` for Play/Pause.
  Do not use `onKeyPress` for the Siri Remote; Apple documents it as hardware-keyboard input only.
- Add useful accessibility labels and button/selected traits to the composite or its rendered labels so VoiceOver still describes the action.

### Player Info

When a title can transfer, Down from the Info tab focuses **Continue on another device** first.
Down again enters the overview, and Up at the top returns to the button before the tab bar.
The same button offers **Cancel handoff** until final confirmation starts.
If the action disappears while focused, focus returns to the tabs.
Brief buffering keeps the action mounted.
With no handoff action, Down enters the overview directly and Up at the top goes straight to the tabs.

## Do Not Mix Models

The broken pattern is a hybrid control:

- row `Button`s participate in native focus,
- the same rows also use `@FocusState`,
- a parent or window-level handler manually changes that focus in response to directional presses.

That gives the same physical remote press to multiple owners.
A single directional press can change the highlighted item several times, lose panel focus or reach the tab bar behind the panel.

When this happens, stop adding press interceptors.
Decide which focus model the control should use, then remove the other one.

## Current tab and Settings ownership

Home, Library, Live and Calendar are direct root tabs; Live and Calendar show only while they're turned on.
Library has a row of library cards above its Watchlist, Favourites, Collections and (on Emby and Jellyfin) Playlists sub-tabs, and Calendar exposes Upcoming and Trending.
Choose for me is a native button beside the Library filters, leaving the path from the library cards up to the top menu clear.
On the Library root page, Choose for me, Filter and A–Z show the same focus outline as the sub-tabs without growing or moving.
The picker uses the movie detail page’s action row and requests Play as its initial focus.
The last focused control stays wide while the others collapse to circles, including while the Filter menu is open.
Another replaces the suggestion in place without moving focus back to Play.
The system handles movement between buttons, closing the filter menu and going back to Library.
Selecting a library card pushes that library's page onto the navigation stack; a library is not a sub-tab.
Calendar's sub-tab row works like Library's: one scroll view holds both sub-tabs so the row stays mounted.
Entering Calendar lands on the current sub-tab, once for each entry, and only Up to the top menu is a boundary hand-up.
Coming back from a title leaves focus where the navigation stack restores it, as in Library.
Its Calendar pill, where Library keeps Filter and A–Z, opens a month view whose day buttons and month arrows are the only focus targets; days with nothing on them aren't focusable.
Trending posters put only the artwork in the native card button, with a 24-point gap above the captions so the focus lift never covers the title.
Trending's All, Movies and Series filters are a row of their own under the sub-tabs, with the Filter pill at its right end; the row's focus section is the page's full width, so Up from any poster lands on a filter.
The Filter pill is a native button-style menu whose ticks keep it open.
Outside the day view, an empty filtered list offers a focusable Clear filters button in its own focus section unless the selected category failed to load.
A picked day keeps its Show all pill beside the day's name even if no titles remain anywhere in Trending.
Show all returns to the lists without clearing the filter.
Selecting a Trending poster pushes its library or request page, and Menu returns focus to the poster.
The Profile control opens Settings directly; holding Select on it for half a second opens Who's watching when more than one profile is saved.
The hold is a high-priority long press on the button, as on library cards, so its release never also opens Settings.
Back on a Who's watching page opened this way returns to Home when the same profile is still signed in and has no PIN; otherwise it leaves the app, as at launch.
For a Silo profile Vivid asks the server for its PIN first, and stays on Who's watching when it has one or can't be asked.
Do not restore the removed Movies/Series/For You/Profile dropdowns when fixing focus.
The Movies, Series and For You tabs themselves are gone too: Library replaced them.

Entering Library lands on the library row: the library card that last had focus, or the first when that library is no longer offered.
With no libraries to show, it lands on the current sub-tab.
Each entry request lands once, and coming back from a pushed library page leaves focus where the navigation stack restores it, with no focus claim of Vivid's own.
Up from the library row hands off to the top menu.
The row's Libraries heading takes no focus, and moving up to the row from the sub-tabs brings the page back to its top natively, heading included.
Up from the sub-tab row (the sub-tabs, Filter or A–Z) moves to the library row natively; only without libraries does it hand off to the top menu.

Holding Select on a library card opens the arrange grid as a full-screen cover: every library at once, each rocking.
The cover is its own focus scope, and focus starts on the library whose card opened it.
Select picks a card up, any direction moves it and Select drops it; each move saves as it happens, so there is no save button.
Back closes the grid, as it closes any full-screen cover, and focus returns to the row; the page no longer handles Back for arranging.
While a card is picked up every other card is disabled, so a direction moves the card and never focus, and focus can't leave the grid.
The grid uses one button per card in every state and keys cards by library, so a picked-up card keeps its identity and its focus as it changes place.
Nothing scrolls sideways, and the row itself never rearranges in place or scrolls to follow a card.
The rocking angle is read from the clock on every frame and the card's view structure never changes, so picking a card up or dropping it doesn't drop focus.

A [Siri search](apple-tv-browsing.md#siri-search) opens Search with one navigation-path assignment that replaces every pushed screen, not a pop followed by a push, so the root's pop-to-root focus handling never runs for a screen that isn't shown.
It marks the bar as the owner after Back, as the bar's Search button does.
Focus inside Search stays with the native search field and grid, and the hand-off pins no focus target.
The row of matching collections, playlists and studios comes first, as its own focus section.
Between the tabs and the grid, the [People row](server-connections.md#people) is the Cast & Crew rail itself, a horizontal focus section whose first person is its default focus, meant so that Down from the tabs lands there and Down again reaches the grid.
It appears only once its people arrive, beside the titles, and when they arrive after the grid it pushes the grid down; it never takes focus as it appears, so focus stays where it is.
Moving focus through it hasn't been checked on the simulator or a device yet.
Below the grid, each [other saved profile's row](server-connections.md#other-saved-profiles) has its header button in its own full-width focus section and its posters in another, meant so that Down from any column of the grid reaches the first header and Down again enters its posters.
The rows set no default focus, so one arriving after the grid shouldn't take focus.
The rows have been seen on the Apple TV simulator, but moving focus through them hasn't been checked on a device yet.
The one exception is a cold launch: Search opens while the startup hand-off still disables the content, so when the content is enabled the shell asks the focus engine to re-resolve once (the same request the focus watchdog makes), which lands on the search field.

Media cards across Home, Search, Library, library pages and detail pages use SwiftUI’s native `.card` button style, including collection posters, episodes, trailers and cast.
The system owns their focus lift, shadow and animation; cards add no custom focus scale or shadow, and the only border is the focus ring described below.
The library cards in Library's row and in its arrange grid are the exception: they draw their own focus, growing and lifting on a shadow with no system card platter, so only the focus ring shows around a card while it rocks in the grid.
A picked-up card grows a little more.
Some cards also draw a 4-point focus ring inside their button label, so it moves with the lift: every card in Home's rows (Continue Watching and Next Up included), Home's Collections row and the Collections grid, the Studios & Networks tiles, Library's library cards, the posters on the Library tab's own grid and on a See All, library, collection, studio or network page, and on detail pages the episode cards, cast photos, trailers, More Like This and a movie's collection rail.
On a native card the ring has the system card's 16-point continuous corners, since the `.card` style clips its label to them and would shave a ring drawn at the artwork's 12 points.
Trailer cards set an 18-point border shape, so their ring uses 18; library cards have no system platter, so theirs keeps the artwork's corners.
The ring is white on the black canvas, and while Theme Mode Adaptive shows a colour it takes that colour's hue at full brightness with the saturation held back, so it stands off the dark backdrop of the same hue.
A detail page has its own backdrop, so with Adaptive on its episode cards, cast photos and trailers keep the ring colour the page was opened in: the colour the Adaptive backdrop was showing, taken once as the page opens.
That is the colour of the card or Spotlight slide that opened it when that card reports focus; a page opened from Search, Calendar, a person's page or another detail page's episode, cast or trailer card takes the colour the backdrop last showed.
Each More Like This or collection rail poster takes its own colour, once focus has rested on it as the backdrop requires, and a page opened from one opens in that poster's colour.
That hand-over ends a second after focus leaves the poster.
A poster's look-up is shared while it runs and its colour remembered, up to 400 posters before the memory is cleared; one that finds nothing is tried again the next time focus rests on the poster.
`TVFocusRing` reads the button's focus from the environment and builds its stroke only while focused, so a focus move re-evaluates two small views and only the focused card observes the Adaptive ring colour or looks one up.
Search, Calendar, a person's page and the Spotlight draw no ring, except the cast photos in Search's People row, which are the Cast & Crew rail's cards and keep its ring, and the collection posters and logo tiles in the row above it.
Resume progress is inside the artwork button so it moves with the native effect.
So are the loading dots a series poster shows while Play/Pause finds its episode: they never change the card's size, focus target or ring.
That wait belongs to the focused poster, and losing focus cancels it; nothing moves focus because of it.
Trailer and cast captions sit outside the native card button; its effect follows only the thumbnail or portrait poster.
The Cast & Crew rail's group dividers are plain views with no focus target, so directional movement goes straight from one poster to the next and the first person in the first group stays the rail's default focus.
More Like This uses the same Large poster size as Home, including its loading placeholders.
Watched and current-episode indicators remain content status cues.
Full Home metadata caching is retained.

The spotlight presents its large slides as individual native buttons with a fixed-size, 1.5-point glass-like gradient outline, without enlargement, parallax or a blurred colour glow.
The outline is a decorative stroke that ignores hit testing and accessibility, with no material, gesture handler or additional focus target.
Its two soft colour stops reuse the section artwork’s cached tint, retaining white highlights and the original white gradient when no tint is cached.
This lookup starts no image request or colour analysis and adds no observation callback.
They sit in a horizontal scroll view, with 60-point side margins and 60-point card spacing, so the neighbouring cards rest just off screen.
The system moves focus and scrolls between cards.
Automatic rotation runs while Spotlight is on screen, independently of focus, and pauses when it leaves the vertical viewport or Home has settled on its rows.
It also stops while a pressed slide opens its page, while Play/Pause finds what to play, and until Back has landed on Home again (see [Apple TV Browsing](apple-tv-browsing.md#home-and-discovery-spotlight)).
The carousel remembers its current card when returning from a detail page.
Cold entry centres card 1 with the last card laid out off screen on its left.
Native focus handles left and right movement, including held directions across repeated loops.
Physical positions continue in the direction of travel; crossing card 1 never assigns focus to another copy.
A bounded window keeps three loops available on either side and recycles only distant positions before an edge approaches.
The focused card retains its identity when that window shifts.
For native focus movement, recycling compensates the exact horizontal offset when the position window changes, including partial movement between cards.
A non-animated ScrollPosition update preserves native scroll velocity, so removing leading copies neither exposes empty distant cards nor cancels the current movement.
The offset measurements are retained without invalidating the Home or artwork views on each frame.
If native deceleration leaves a small alignment error after recycling, the carousel centres the same card once horizontal scrolling is idle, without changing focus or handling vertical input.
Automatic movement while the top menu owns focus recycles after its horizontal animation finishes, reissuing the current card anchor in the same non-animated layout transaction.
While the spotlight itself has focus, focus only moves to the new card once an automatic scroll ends, so recycling on the scroll never ran there and a focused spotlight used to stall on the last rendered copy after about three loops of automatic advances.
The rotation countdown now recycles the window, when the current card is near its edge, up to one second into each wait (half the remaining time when less is left), while the carousel is still and well before the next advance.
Native button targets are laid out eagerly so held movement cannot outrun lazy focus targets; artwork views are limited to the current card and its three neighbours on either side.
The logical slide index and pill use the slide count independently of physical position.

Startup, profile selection and login preparation must finish before the first six-second countdown can start on visible, authenticated Home.
The current card must be centred and its mounted artwork ready.
Initial presentation never rewrites a directional focus move.
Artwork readiness belongs to each mounted physical card, expires when that view leaves, and cannot be replaced by a timeout.
A terminal missing or failed backdrop uses the existing background and text as its ready fallback, so it does not block rotation indefinitely.
Cancellation does not mark artwork ready.
The countdown pauses until the selected card actually reaches the centre.

The top menu remains a native upward destination while browsing the spotlight, then resumes its row-boundary suppression when entering lower rows.
Spotlight Up uses native movement without an additional manual menu-focus request.
The whole top bar declares the selected page tab as its default focus destination for user-initiated entry, so Up returns to Home, Library, Live or Calendar rather than whichever utility is closest.
Until focus has rested in the bar for about a quarter of a second, the selected tab is also the bar's only focusable item, so a touch surface swipe up lands on it exactly as a click does and cannot angle or carry across to Search or Settings.
When a root page is scrolled more than about 60 points from its top and the bar has no focus and no tab opening, the notch tucks down to the current tab's symbol.
It opens again when the bar takes focus (for example on Menu) or the page returns to its top, so tucking needs no focus handling of its own (see [Apple TV Browsing](apple-tv-browsing.md#tabs-and-catalogue-pages)).
Library's sub-tabs and grid sit past that mark: moving focus from the library row to the sub-tabs scrolls the page about 65 points, so the notch tucks as soon as focus leaves the row, and moving back up to the row returns the page to its top.
The Left and Right hand-offs between the tabs and the utilities wait for the same quarter second, on purpose: they do nothing until the bar has settled.
Once settled, movement within the bar remains native.
Moving across the top menu only changes focus; Down returns to the currently selected page.
Home with nothing to show (no rows with titles, or every row and Spotlight hidden) has nothing to focus, so once it has settled the top menu takes focus on the Home tab and stays reachable.
Settled means the server has answered, or a refresh failed and left the rows already there, and no shown saved library row is still waiting for its first results.
While Home is loading the menu stays closed, so a normal launch lands on Home's content, and a load that fails gives focus to Try Again.
Rows that arrive while the viewer is in the menu leave focus there; Down then enters them.
Menu, Left and Right work as they do whenever the top menu has focus on Home.
A centre click on a different tab closes the bar around it and opens that page 0.19 seconds later (at once with Reduce Motion); moving focus, pressing Menu, the bar losing focus, or a page or the player opening from elsewhere (such as a Siri search) in that gap drops the choice, so it never overrides Search, Settings or Home (see [Apple TV Browsing](apple-tv-browsing.md)).
Cache readiness alone cannot advance the carousel during initial placement.
The rotation countdown resets when the slide changes, and when a slide is pressed or played, so it gets its full six seconds once Home is back; temporary off-screen or scrolling pauses retain elapsed time.
Home settling on its rows also resets it, so the slide gets its full six seconds when focus returns to Spotlight.
Focus changes alone do not pause or reset the counter.
Visible loop copies keep stable identities throughout navigation.

Each root owns its own sub-tab selection.
A focus move within Library must not change Calendar's sub-tab.
Keep card identities stable across paging and artwork eviction.
Home's spotlight retains a fixed 960-point layout and focus height; the system owns directional movement.
Home's vertical scroll view has a scroll target behaviour with two resting places, the top and the rows page (990 points down, which puts the first row under the tab bar).
The focus engine still chooses and performs every scroll; the behaviour only moves a target that would end between the two, to the top when the engine is heading within 150 points of it (showing the whole Spotlight card) and otherwise to the rows page.
It goes by where the engine is heading, not the direction of travel, so moving along the first row or arriving at it from the row below never scrolls back to Spotlight.
Do not finish or replace that scroll with a programmatic one: it races the focus engine's own scroll and either loses or stutters.
The spotlight's focus pull during that scroll is drawn with `visualEffect` only, read from each layer's own layout position, so it writes no state and re-evaluates no view while Home moves.
Its one piece of state, the direction, is written when Home's scroll comes to rest and handed to the effects by value.
Each layer applies whichever of blur, opacity and hold-in-place offset it needs in one effect (the card has no blur): an effect further out that moves a layer changes the position that layer reads, so a layer held in place by a parent reads the scroll as not having moved.
Down performs one explicit handoff, to the Studios & Networks row when it is showing and otherwise to the first row, preserving the remembered tile or card independently of a moving Spotlight slide; explicit detail return restores the launching tile or card when it still exists.

Settings uses one navigation stack for pushed category/account pages; avoid nesting another stack in a pushed Settings page.
The Home Sections editor retains hidden row definitions even when Emby skips their item requests, so reopening the editor always permits re-enabling those rows.

Home uses the discovery feed.
Its visible rows reserve a stable card-strip height using Home's Large poster size and the caption setting.
Poster and landscape rows retain different artwork heights; missing metadata still reserves its caption line.
The reserved caption height follows the card type: poster and landscape rows both reserve 24-point and 22-point caption lines, each from the sizes its own cards draw with.
Cards align at their top edge and row headings reserve one fixed line.
Current Home uses a VStack with row heights reserved from the existing card and caption geometry, with up to 12 enabled media rails plus Spotlight.
VividCollectionMediaRow uses CollectionHStack for up to six media rows and native horizontal collections for longer feeds.
Both paths use UIKit cell reuse and continuous scrolling.
The focus engine picks each resting offset, so the last card of a row comes fully on screen with its focus lift; this was checked on the Apple TV 4K simulator for Continue Watching and a poster row with Large posters.
Where the row then rests against the right gutter was not measured.
Do not go back to the package's leading-edge snapping: it re-aligns every scroll to a card's left edge and only reaches the end of a row on an exact match, which left the last card of a row running off the right edge (88 points short for Large landscape cards, 160 for Large posters).
The rails on a studio or network page use the same setting, but their row ends have not been checked on a device or simulator.
Rows built on a SwiftUI `ScrollView` keep their side gutter as a scroll content margin (`contentMargins`), not as padding inside the content, so the row scrolls far enough to show it after the last card.
The proven single-rail experiment was extended to poster and episode/resume shelves without changing their Vivid cards or dimensions.
Native card buttons own focus; the collection cells are not additional focus targets.
This gives vertical focus exact row positions without a separate estimated-total-height frame.
Off-screen card views stop their own image requests when their artwork gate closes.
Separate disk and nearby-row workers can still prepare off-screen artwork within the [background-work budgets](#apple-tv-home-sections-and-background-work).
Home Sections visibility and ordering are applied before layout, so hidden rows leave no empty space.
This sizing is scoped to Home-style feeds and does not change detail rails, Spotlight or caching.
The standalone recommendation route uses the same rows without a spotlight.
The full-screen marquee and its focus callbacks and backdrop rendering have been removed.
The independent Home spotlight retains its own artwork and metadata.
Home retains its card appearance and full metadata cache.

Each collection cell owns its own native focus binding.
Horizontal focus only records the remembered item and reports row ownership; it does not publish a row-wide focus selection.
Entry and Detail return issue a single-use request, consumed before writing focus.
An off-screen target may consume it on mounting while its row still owns restoration.
Changing the row owner immediately cancels the previous row's pending request through non-observable bookkeeping; any card focus in the row also cancels it.
A 750 ms expiry is the backstop for targets that never mount.
An unconsumed Spotlight handoff has one non-animated mount-and-request fallback if focus still belongs to Spotlight.
Detail return and item removal do not retry, and leaving the row view cancels pending restoration.
Removing the focused item requests the item now at the same index, or the preceding item when the last card was removed.
An empty shelf leaves neighbour selection to the native focus engine.
No delayed claims, polling, generation counters or normal-navigation focus retries are used by Home.

Row ownership is observed by the affected rows and a separate artwork worker, without making it a dependency of the entire feed.

When Home can load more titles for a row, both collection paths put **See All** after the last card.
The heading stays out of the focus path between rows.
The tile has its own focus ID and no artwork request. It keeps the cards' slot width so the rail's geometry stays uniform, and draws a round glass control at the slot's leading edge, styled like the detail page's circles: a bright rim, shadow and lift on focus, with "See All" directly under it, the pair centred on the artwork.
Focusing it keeps the last screenful of titles in the artwork window.
Removing the last title still moves focus to the preceding title.

Select opens a grid with the row's existing cards and the first card as its default focus.
The grid keys cards by content ID and loads more as the end comes into view, without requesting focus again.
After a successful watched or list change on a detail page, the grid refreshes on return and restores focus by content ID, falling back to the same position or the last remaining card.
Continue Watching and Next Up grids do the same after playback, whether it started from a card or a detail page; under a detail page the refresh waits for the return, so Back lands on the card that opened it first.
When another refresh is already running as a list arrives, the remembered card is kept for the later list.
Back uses the row's single-use return request to restore the tile while it still exists.
Check this on both short and long feeds, including a refresh that removes the tile and a return from detail inside the grid.
The earlier row-end checks did not cover See All.

Startup warms row artwork without fetching the removed marquee’s first-item backdrop, logo or tint; landscape episode cards and the independent spotlight retain their artwork. tvOS startup no longer prefetches the former Recommendations feed, library-section landings, legacy Browse page or first Series detail.
Library and each library page load through their own caches when opened; Home and profile warmup remain active.
Apple TV Spotlight uses the Home section payload and its artwork cache.
It does not fetch full item details, seasons, episodes or playback data; a missing backdrop uses the section artwork fallback.
Its full Home snapshot also retains versioned subject-crop decisions (including no detected subject) and sampled tint colours by artwork URL. tvOS prepares current Spotlight backdrops sequentially and shares in-flight analysis with visible slides.
Preparation updates do not invalidate the Home view; removed artwork and Spotlight cache clearing discard associated records.
Existing snapshots remain readable.
Image decoding and GPU presentation still occur after a cold launch.

tvOS Home hydrates its snapshot immediately.
[Home refresh](server-connections.md#home-refresh) defines entry, provider-specific timers and deferred updates while Home is hidden.
Unchanged rows and snapshots are not republished or rewritten.
The unused row warmer and unreachable personal-root shell have been removed.
The tvOS bar supports Search, Home, Library, Live, Calendar and Settings/Profile only.
Library is always shown and can't be hidden; Live is off until it's turned on.
Music, library shortcuts, Recommended library landings and their dropdown focus machinery are removed, including their tvOS customisation options.
Shared saved menu data remains compatible with other clients.
The saved menu keeps its Movies, Series and For You entries, and the first of them marks where Library sits in the bar.

Local Home diagnosis can be armed with the `--home-scroll-diagnostics` launch argument.
Adding `--home-scroll-diagnostics-autostart` starts one capture eight seconds after the feed arms, without requiring notification delivery.
The `com.blurbery.vivid.home-diagnostics.start` Darwin notification starts a 60-second capture (90 seconds when image diagnostics are on); the corresponding `.stop` notification ends it early.
The capture records scroll geometry, row positions, collection-row body evaluations, focus indices, Spotlight phases/alignment/recycling, restoration requests/consumption/expiry/cancellation, display-link callback timing, CPU usage and process memory in `Library/Caches/vivid-home-navigation-diagnostics.json`.
It does not record media titles, artwork URLs or account details.
Display-link timing measures app callbacks, not GPU presentation time.
Without the launch argument, the diagnostic observers remain inactive.

Vivid's page canvas is solid black on iPhone, iPad and Apple TV, as described in [App Design](app-design.md#appearance).
On Apple TV, Theme Mode can cover the black canvas with a colour backdrop: Spotlight Only covers Home's first screen in the spotlight's colour when Home has a spotlight, and Adaptive covers every root page except Live, and the See All, library, collection and studio or network pages pushed over them, in the colour of whatever last had focus (see [Apple TV Browsing](apple-tv-browsing.md#home-and-discovery-spotlight)).
Neither takes focus, and Adaptive's colour follows focus without changing it.
The shared canvas sits behind `ContentView`, outside the routed subtree and tab transitions, and is available before profile selection.
Theme Mode changes preserve native focus targets, artwork effects and the 200 ms tab content crossfade.
About reading pages inherit the canvas through Settings navigation; the saved-profile PIN presentation reuses it in its separate modal container.
Video retains its black playback canvas.

## Native catalogue menus and detail controls

Sort, Filter and A–Z are real native menus.
Do not restore the removed centred sort/filter panels or their directional interception.
On a library page, **Save to Home** stays available while filter options load.
The Filter menu shows the options when ready or **Retry filters** if loading fails.
Dismissal belongs to the native menu and should return to its trigger without a delayed focus repair.
If a later library page fails to load, Try Again appears in a full-width focus section below the posters without taking focus.
Down from the last row reaches the button.
Selecting Try Again returns focus to the last loaded poster as the spinner replaces the button.
If the request fails again, the button returns without taking focus.
Watchlist, Favourites, collections and playlists use the same button in the same way.
When the focused title leaves one of these grids, after its hold menu took it off the list or a refresh no longer has it, focus moves to the title now in its place, or to the last one.
A hold menu's change reaches the page only once the closing menu has given focus back, so the poster never goes from under it; if focus is on another of the page's controls by then, it stays there.
This hasn't been checked on an Apple TV yet.
Library keeps one Filter selection and one A–Z selection per sub-tab.
Its Filter menu is a native menu in the sub-tab row, left of A–Z: on Watchlist, Favourites and Silo Collections.
On a collection or playlist page the count line is one focus section, so Up from any poster in the first row reaches Play.
Emby and Jellyfin Collections and Playlists have no Filter, so A–Z stands alone there; the sub-tab row is one focus section either way, so leaving a pill out changes no focus path.
Up from it moves to the library row natively, like the sub-tabs and A–Z.
Choosing a Collections or Playlists letter only narrows the loaded grid, like its filter.
The sub-tabs and the Sort, Filter and A–Z pills share one height and the top bar's dark glass, and their focus is the bar's white outline rather than a white fill.
Changing a Collections filter only narrows the loaded grid; it does not reload collections or claim focus.
Every sub-tab shares one scroll view, so the sub-tab row stays mounted and selecting Collections or Playlists keeps focus on that sub-tab.
Collections and Playlists use the same card grid, rebuilt when switching between them so neither shows the other's cards while it loads.
When Collections had its own scroll view, selecting it rebuilt the row and dropped focus onto Watchlist.

Settings opens on General and restores the selected category when you return to the overview.
Up reaches the profile controls above the categories.
In Settings > Profiles, holding a profile picks it up for reordering within its row: the picked-up row owns up/down movement, centre drops and saves, and Back cancels.
Focus returns to that row afterward.
Deletion belongs to the profile editor, outside the reorder list.
Do not land on Add Profile and then redirect.
Detail action geometry and loading placeholders share the same fixed baselines.
The Description popup owns a separate scrollable set of text focus targets and closes with Back.
A title with more than one edition has an Edition button between Play and Audio in the detail action row.
It is a native button-style menu like Audio, Subtitles and More, with a focus target of its own, so Left and Right reach it natively and it stays wide while it is the row's last-focused control.
Its menu is a native picker, which tvOS opens on its first row, as it does the row's other menus, and closing it returns focus to the button.
If the button goes while it was the wide control, as when the next episode has one edition, Play is wide again and the focus engine chooses the neighbour that takes focus.
In the Apple TV simulator on tvOS 27.2, on a film with four editions, Right from Play reached Edition and Left returned to Play, Up reached the synopsis, Down reached the first trailer, and choosing an edition returned focus to Edition.
Down from the synopsis landed on the third control in the row whichever control focus had left, with and without an Edition button.
The [Centre Stage](apple-tv-browsing.md#centre-stage) layout has its own row, and its buttons don't change size.
The page opens on Play, and focus coming back to the row from the synopsis or the shelves goes to the button last used, because the system's own pick is only the nearest one.
On a series page Play keeps focus while it waits for its episode, and moving off it while the server's dates could still change that episode releases the page's one focus claim, so naming the episode doesn't pull focus back.
Audio & Subtitles opens a full-screen cover whose two columns are separate focus sections; choosing a row or pressing Back closes it and returns focus to the button.
Series and season pages with more than one edition, and the button going away, weren't tried.

The Apple TV “Who's watching?” picker is one composite focus target, the arc of profiles (`TVProfileOrbit`), which starts with the first profile in display order in the centre.
The remembered-profile badge does not change that starting profile.
The arc owns Left and Right, which turn it, and no profile on it is a focus target of its own, which is what lets it wrap around.
After the arc mounts and the startup overlay enables it, the picker waits for the scene to be active and the saved-account store to be idle (no profile being selected, no error or PIN prompt showing), allows 150 ms for the enabled native control to settle, then gives the arc focus.
The signed-in profile's refresh runs alongside and isn't waited for.
Receiving focus marks the initial handoff complete.
Refreshes do not repeat these requests, and PIN or sign-out overlays prevent them from taking focus.
Profile activation and automatic-login preferences remain separate from this focus choice.
The owner confirmed the initial profile focus and theme selection behaviour on Apple TV with the earlier row of profiles; the arc's initial focus has been checked on the simulator only.

The playback timeline and Info/subtitle shortcuts share one directional boundary.
Up from an idle timeline enters the shortcut row; Down returns to the timeline.
Closing a panel restores its shortcut.
Pausing with Select also starts a time selection.
Until its preview has moved, Up leaves the selection without seeking, keeps the film paused and enters the shortcut row; a mostly vertical swipe doesn't count as moving it.
Once the preview has moved, or while a hold is moving it, the scrub keeps ownership until committed or cancelled.
Select during playback records the hold generation before pausing and requesting timeline focus.
If a [playback hold](cores/player-engine.md#interruptions-and-lost-headphones) begins before the viewer commits, the player stays paused even if the interruption has ended.
Moving the playhead still commits the seek.
Leaving it in place skips the seek.
Remote Play/Pause remains available without a separate on-screen transport cluster.
While a time is being chosen, on the timeline or in a hold-to-seek session, Play/Pause lands on that time, closes the selection as Select does and plays, whether the press arrives through `onPlayPauseCommand` or as the Now Playing toggle or play command.
It is the viewer's own Play, so it ends a playback hold.
A separate Now Playing pause command only pauses.
While paused with nothing selected, a clear sideways swipe on the focused timeline starts the same time selection as Select (`TVPausedSwipeRule`), and `TVPausedSwipeObserver` follows that finger until it lifts.
It leaves focus alone: the timeline keeps it, and an upward swipe still enters the shortcut row.
The Left and Right move commands that swipe sends don't also step the selection.
During a selection one click of Left or Right can reach the timeline as a window press, a move command or both.
`TVArrowPressLifecycleRecognizer` follows the physical press without recognising anything, and `TVArrowClickFilter` counts each press once, whichever report comes first.
A move command with no press behind it, as a swipe sends, counts on its own.
Keep both handlers and send any new selection step through the filter.

Settings' Reopen Vivid, Reset Custom Appearance?, Delete All Reports? and Remove this address? alerts use `tvSystemAlert`, which presents a `UIAlertController` directly.
In Settings on tvOS 27, SwiftUI's `.alert` left the focused button's label white on its white platter, and changing the alert's UIKit tint or forcing a dark appearance didn't fix it.
UIKit's own alert looks the same and turns the focused label dark itself.
My Requests' Cancel Request? confirmation and the incoming playback handoff prompt on Home use `tvSystemAlert` on Apple TV for the same reason.
In the player’s Info pane, the handoff action uses a black label on its white focus background.
Vivid's other SwiftUI alerts and confirmation dialogs on Apple TV haven't been checked for this yet.

A requestable title's page uses the native detail page's shell, so it has the same focus sections: the request button in the hero, a series' seasons under it while they can be chosen, and the Cast & Crew rail below.
The request button is the page's default focus, and the page gives it focus once when it appears.
It stays one focusable button in every state, because a disabled control can't hold focus; states other than Request Movie, Request Series and Open in Library ignore Select, as does a Request Series dimmed because no season can be requested or none is chosen.
A season that can't be chosen stays focusable too, so it can be read and never drops focus.
If the seasons go while one has focus, the row stays until the button has taken it.
The synopsis can take focus only after the button has, as on a library page, and Up from the button never acts as Back.
Cast cards take focus and ignore Select.
In the Apple TV simulator on tvOS 27.2, for a series already requested, the button had focus as the page opened, Down reached the rail, Up returned to the button and Menu went back to Search; the synopsis, Select on a cast card and a title that can still be requested weren't tried.
Because the button has focus as the page opens, a press within a second of the page opening is ignored on every platform, so a second Select or a double tap that opened the page doesn't send a request.
That guard compiles but hasn't been tried.

### The detail pages' list

The [List](apple-tv-browsing.md#list) lower page keeps native focus, and narrows what the focus engine may choose instead of moving focus afterwards.
Its tabs, season button, rows and panel overlap in every direction, so the nearest control is often the wrong one: from the tabs, a round button in the panel sits closer than the current episode.

- `TVDetailListFocus.canFocus` and the episode list's own `canFocus` disable everything but the one sensible target until focus is inside: only the showing tab from above or below, only the current row from the tabs or the season button, and only what the panel is about from the panel.
  The poster rails are the exception: they are one row, so a default focus is enough.
  Once focus is in the list, every row is open, so moving through it is the system's own.
  A focused control is never disabled.
- With VoiceOver running nothing is disabled, so it reaches every control in any order.
- `TVDetailListScroll` keeps the focused row in one place, so its neighbours are always on screen, and turns the system's own scrolling off, as it would pull against that.
- SwiftUI puts an invisible focus stop just past the end of a scroll view's content (`UIKitFocusableFillerItem` in the focus log, which `-UIFocusLoggingEnabled YES` turns on).
  With nothing else below the last control, Down lands on it, nothing is lit, and Back then leaves the page.
  `TVDetailFocusFloor`, a thin view along the bottom of the list page, sits above that stop and turns the move down in `shouldUpdateFocus(in:)`, so focus stays where it was.
- Down on the last episode moves to the next season's first.
  The row that had focus is gone by then, so the list sets focus itself, and holds it against the engine's own pick until the new row has it.
  While a season is still loading, focus waits on the season button.
- Any focus on the lower page asks the page to settle on the fold (`TVDetailScrollState.bringToFold`), because the tabs sit too near its top for the system's focus scroll to bring up the whole page.
- Back goes from the panel's buttons to the row or season they are about, from a section to its tab, then to the opening screen's button last used, then leaves the page.
- The season button and the rows share one focus section as tall as the page, so Left from the season's panel reaches the button above it.

### Live's guide

The [Live](apple-tv-browsing.md#live) tab's guide is one composite focus target, `TVLiveGuide`, the second model above.
Up and Down have to keep the moment in time, and what's on now stays pinned left of the now line while the evening scrolls under it.
Rows of native buttons can do neither: the focus engine picks the nearest frame, and titles scrolled under the pinned names could still take focus.

- The focus engine sees one SwiftUI button with no focus effect.
  Under it is a passive UIKit drawing, `LiveGuideCanvas`, which takes no focus and is hidden from VoiceOver.
- Where the one box sits is plain state in `TVLiveModel`.
  A press changes that state and moves the drawing directly, with no SwiftUI pass in between; the words above the guide follow by observing the model.
- The rules are values in and out in `TVLiveGuideNavigation`, with their tests in `iosApp/Tests/TVLiveGuideNavigationTests.swift`.
  A channel and what's on it are one stop, left of the line, and every later title is a stop of its own.
  Right goes to the next title and Left comes back, ending on the channel.
  Up and Down land on whatever the next channel shows at the moment Right or Left last chose, so going down and back up returns to the same title; a title that is what's on now gives the channel's stop.
  Add Channel is the last row, and Up from it returns to the last channel.
- Up from the first row hands off to the top menu, the only boundary hand-up, as on Calendar.
  The box goes while the menu has focus, the words stay as they were, and Down lands on the channel the menu was reached from.
  Opening the tab lands on the channel that's playing, or the first.
- Select plays the focused title in the preview, and a second Select on it opens full screen.
  Holding Select for 0.45 seconds opens the channel's menu instead, from the channel's stop or any of its later titles.
  The hold is a high-priority long press on the button, as on library cards, so it wins while the button is still down and its release never also opens.
- Menu reopens full screen while something plays, and goes to the top menu when nothing does.
  Two quick presses go to the top menu from any channel, whatever is playing, so a long list always has a way out.
  One press waits 0.3 seconds for another before it acts, so the second is never left to the top menu, where it would leave Live or the app (`TVLiveModel.pressBack`).
  Play/Pause pauses and resumes what's playing.
- An arrow press steps as its button goes down and repeats while it is held.
  `TVLiveArrowPresses` watches the arrows' press and release from the window with a recogniser that never recognises, so it takes nothing from the focused button; it steps at once, then after 0.45 seconds steps every 0.13 seconds until the arrow comes up.
  SwiftUI also sends one move command for each arrow press, and in the tvOS 27.2 simulator it arrives as the button comes up, once, however long the arrow was held.
  That command is the press's echo, so `TVLiveArrowFilter` drops it: it is owed one for each press, up to 0.6 seconds after the release.
  A move command with no arrow press behind it is a swipe's, and steps.
  As in the player, whichever of the two reports is heard first, a click counts once.
- Each step is one 0.34-second glide, eased out.
  Its whole path, the words held beside the now line included, is handed to the render server as keyframes, so nothing runs per frame and a step that arrives mid-glide takes over from where the guide is on screen.
  With Reduce Motion the guide moves at once.

The channel's menu, the picker and a channel's set-up are native focus zones of ordinary buttons, and the guide is disabled while any of them is open, so there is only ever one owner.
Back works layer by layer: the set-up returns to the picker it came from, the picker to the guide, and the menu closes on Back or Left.
When a zone opens or closes, the page sets focus once, on the next turn of the run loop, to what that zone owns: the menu's first row, the picker's first tile that isn't a channel yet (or the tile the set-up came from), Add to Live, or the guide.
That is a programmatic move this guide allows, because the item that had focus has gone or been disabled.
The picker's search and a channel's name are ordinary buttons, and a press brings up the system keyboard through a text field that is never a focus target (`TVLiveTextEntry`), so tvOS's white field platter never shows and focus is back on the button when the keyboard goes.
Up from the tiles lands on the kind that's showing, the row's default focus, not on whichever control is nearest.

The box never ends up on nothing.
After the menu closes it is on the menu's channel; after a channel is removed, on the row that took its place, or the one before it, or Add Channel when none are left; after a move, on the moved channel.
When a title ends, its row moves on without the box moving; when the focused later title starts, it becomes what's on now and the box goes with it to its channel.
The same check runs before each step and whenever the rows are read again, including after hours in the background.
A later title that keeps the box drifts towards the now line with the evening.
Once it is 84 points past the line, where titles come to rest, the guide moves back with the clock, less than a point at a time and never during a glide, so the box stays where it is on screen.
With the guide back at now it drifts the last stretch to the line, and its title starts there.
Coming back from full screen, the page claims focus for the guide again.

With VoiceOver running the drawn guide gives way to `TVLiveAccessibleList`: one ordinary button for each channel, which says what's on and how long is left and carries the menu's rows as named actions, followed by the channel's next three titles and Add Channel.
Back does what it does in the drawn guide: whatever is playing in the preview opens full screen again, a playlist's channel included, and with nothing playing, or pressed twice, it goes to the top bar.
A guide with two axes doesn't fit one adjustable element, which is why this path is a separate list.

These were checked in the tvOS 27.2 simulator on 28 December 2026 with real remote button presses, sent by a UI test to the app running on a stand-in library with no player behind the preview.
Single presses of each arrow stepped once; arrows held for 1.2 to 2.5 seconds stepped at the press and then every 0.13 seconds, and stopped at the release with no step after it; Up held from a lower row stopped in the top menu.
A short Select played the channel and a one-second Select opened the menu with no press following it, from a channel and from a later title.
Down moved through the menu, and Menu and Left each closed it with the box back on its channel.
Menu on the guide went to the top menu with nothing playing and asked for full screen with something playing, and Down from the top menu landed on the first channel.
Down has since changed to land on the channel the menu was reached from.
Add Channel opened the picker on the first tile that wasn't a channel, Right moved along the tiles, Up landed on the showing kind, the search control and Name each brought up the system keyboard and took focus back after Menu, and Add to Live returned focus to the guide on the new row.
Menu left the set-up for the picker and the picker for the guide.
The same pages were also driven through `TVLiveModel` with the focus engine's focused item read after each change: titles ending under an open page, the focused later title starting, coming back hours later, and moving, shuffling and removing channels all left the guide focused.
Swipes on the clickpad, a physical Siri Remote and Apple TV, VoiceOver itself, and closing full screen (the player isn't part of this page) have not been tried.

### Live's sidebar and playlists

With a playlist added in Settings > Live, the Live tab gains a sidebar and a second guide (see [Apple TV Browsing](apple-tv-browsing.md#live)).
With no playlist none of this exists: there is no grabber, Left from a channel does nothing, and the page's views, focus and remote are the ones described above.

- The page keeps its one focus state.
  `TVLivePage.Target` has one more case, `playlists`, for everything `TVLivePlaylists` owns: the sidebar's Sort and rows, the sidebar's own menu, Edit Sidebar's list and Done, a playlist's guide, its menu's rows, and Past Programmes.
- Left from a row's first stop (a channel and what's on, or Add Channel) opens the sidebar.
  Left from a later title still steps back along the row.
  `TVLiveModel` only reports the press; while the sidebar is open or another section shows, the page's own guide is stood down (`standDown`), which disables it and takes its box away, and it returns to the same stop when it stands up again.
- The sidebar is a native focus zone of ordinary buttons, like the channel's menu: Sort, then My Channels, Favourites, Recordings while a playlist is connected for it, even with nothing in it, the viewer's groups, any pinned categories, each playlist and its categories, Add Playlist and Edit Sidebar.
  It opens on the current section, which is scrolled to the middle of a long list first.
  Its rows are made as it opens, so the row is offered focus again for a moment until it has it.
  The rows are revealed through a mask while the glass grows, because a fully clear view can't take focus.
- Up from My Channels reaches Sort and stops there.
  Sort's row is a focus section whose default focus is Sort, so Up from any row lands on it and not on the refresh button at the row's other end.
  Right from Sort reaches the refresh button, and Right from the button closes the panel, as Right does from the rows: each row and the button carry that one move command, and Sort carries none.
  `TVLiveFocusWall`, a thin focusable view above Sort and another under the list, turns the move down in `shouldUpdateFocus(in:)`, so focus never leaves the panel for the top bar or the scroll view's own filler stop.
- Select on Sort changes the order in place and keeps focus.
  Select on a section shows it and closes the panel.
  Select on a playlist's name closes or opens its categories and keeps both focus and the panel.
  Opened while the current section is in a closed playlist, the sidebar starts on that playlist's name, or on the section's own row when it's pinned.
  Back closes the panel, and so does Right; both leave the guide as it was.
  Select on Add Playlist opens the form Settings > Live opens, as a full-screen cover over the page.
  A playlist added there is shown as if it had been chosen; closing the form without adding returns focus to Add Playlist.
- Holding Select for 0.45 seconds on a category, a group or a playlist opens a menu beside the panel (`TVLiveSidebarMenu`), a zone of its own with the sidebar's list disabled while it's open.
  The hold is a high-priority long press on the row's button, as on the guide.
  Back and Left close only the menu, back onto its row.
- After a category is hidden, focus goes to the category that took its place, or to the one before when it was its playlist's last, or to the playlist's own row when none are left (`TVLiveSidebarEditing.heir`).
  After Move to Top, Pin Category or Unpin Category it stays on the category, which is scrolled to first, because a row a long way off doesn't exist until then.
  When another device takes away the row that has focus, the same rule finds the next one, and a menu whose row has gone closes.
  Sort and the refresh button keep focus through any of it.
- If the category that's hidden is the one that's open, the store chooses the next one in its playlist with something to play, or the one before when there's none after it, then a pinned one, and the guide under the panel changes to it at once, with its box still away.
  With nothing left to show, the guide says so in the playlist's place.
- The open panel keeps 40 points from the screen's own edges.
  The grabber it grows out of belongs to the guide's rows and is placed with the page.
- A playlist's or Favourites' guide is a composite focus target of its own, `TVLivePlaylistGuide`, over `LivePlaylistGuideCanvas`.
  Its box is plain state in `TVLivePlaylists` and its rules are `LivePlaylistGuideNavigation`'s: the page's own rules, with headings passed over and a held Up or Down gathering speed through a long list.
  `TVLivePlaylistPressView` watches the arrows as the page's own guide does, counting the repeats.
- Up from the first channel hands off to the top menu, and Down from it lands on the channel the menu was reached from.
  A section with nothing in it still answers Left and Up.
- Down on the last channel of a guide longer than the screen goes to the first, in both guides, and only for a press of its own (`TVLiveLoop`).
  A held Down stops there, and so does a run of quick presses or a swipe, because the press counts only once the box has stood still for 0.3 seconds.
  In My Channels the last row is Add Channel while there's room for more, so that's where it goes round from.
  There's no way round from the top, as Up from the first channel is the top menu's.
- Select plays the channel in the preview and a second Select opens it full screen, through the live player (`LiveBroadcastPlayback`), or through the normal player for one of Vivid's own channels among the favourites.
  Holding Select for 0.45 seconds opens the menu: Add to Favourites or Remove from Favourites, Add to Group and Rename Channel, then Hide Channel in a category or Remove from Group in a group, and in Favourites Edit Order and Sort By, which steps in place with the menu open.
  After a channel is hidden the box is on the channel that took its place, or the one before; with none left the page says why, and Left and Up still work.
- Add to Group is the menu's second step (`TVLiveGroupMenu`): the same panel with the groups and New Group in it, which opens on the first and scrolls when there are more than fit.
  Back and Left return to the channel, and a press on a group closes the menu with a short note.
  In the group that's showing, taking a channel out moves the box as hiding one does.
- Rename Channel, Rename Category, Rename Group and New Group close their menu first, so the box is back on the channel, or focus on the sidebar's row, before the keyboard comes up.
  The keyboard is the system's, brought up by a text field that's never on the page to take focus (`LiveRename`), and focus is where it was when it goes.
  A renamed category that moves under A to Z, or a renamed favourite, takes focus with it.
- On a channel whose service keeps its past, the menu starts with Start Over, when the guide knows when what's on began and that's at least two minutes ago and still kept, Past Programmes and, while that channel is behind live, Back to Live, and opens on its first row.
  The menu keeps the rows it opened with, so none goes from under the remote when the channel catches up with live meanwhile.
- In Edit Order the guide stays one focus target.
  While it's open the press watcher also follows Select going down and coming up, with a recogniser that never recognises, so one rule (`LiveEditOrderRemote`) covers both ways of moving a channel: hold, move and let go, or press, move and press again.
  Back takes a picked-up channel home, and leaves Edit Order when nothing is picked up.
  Outside Edit Order Select is not watched, so the button's own press and hold are all there is.
- Edit Sidebar takes the place of the sidebar's rows in the same panel (`TVLiveSidebarEditPanel`).
  Its list is a composite focus target, because rows that change places under native focus lose it, and there can be hundreds.
  Its box is plain state in `TVLiveSidebarEditing`, and `TVLiveSidebarEditCanvas` draws only the rows on screen and on the way there, so a held Up or Down lays out nothing else.
- Done is the only other zone there.
  Whichever of the list and Done doesn't have the remote is disabled, so the focus engine can't move between them by itself: Up from the first row hands over to Done, and Down comes back to that row.
  A held Up stops at the first row.
- In that list a press hides or shows and a hold picks a category up.
  From there it's `LiveEditOrderRemote` again, told `selectDown` as the hold lands: moved while the button is still down, the category is put down as it comes up; let go without moving, it stays up until a press puts it down or Back takes it home.
  A press on a pinned category unpins it, and the box goes to the next one as if it had gone.
  "Pinned", over them, never takes the box.
  A press only counts for the row it began on, in case the list changes before the button comes up.
  The press that puts a category down, and the release of a hold, never also hide it.
  A category stays within its playlist, and the order is saved once, as it's put down.
- Back takes a picked-up category home, then leaves Edit Sidebar for the sidebar's rows, then closes the panel.
  Leaving lands on the row the box was on if it still shows, otherwise on the current section.
- If another device changes the order of the picked-up category's playlist, or takes a category away, the lift ends and the box stays on its category or goes to the one that took its place.
  A change that only hides or shows one leaves it picked up.
- With VoiceOver running the drawn guide gives way to `TVLivePlaylistAccessibleList`, one button for each channel with the menu's rows as named actions, and Move Up and Move Down in Favourites in place of picking a row up.
  The way into the sidebar is a button where the grabber is, in a focus section as tall as the guide so Left from any row reaches it.
  A playlist that couldn't be read and has no channels to list has a Try Again button in their place, which takes the default focus.
  This list has no picking up, so turning VoiceOver on ends Edit Order and closes an open menu, and the remote goes to the channel the box was on.
- With VoiceOver the sidebar's rows carry their menu as named actions, with Move Up and Move Down for a category as well.
  Edit Sidebar's drawn list gives way to a list of buttons: each says Shown, Hidden or Pinned, a press switches it, and Move Up and Move Down take the place of picking it up.
  Turning VoiceOver on puts a picked-up category down where it is.

The menus, Edit Sidebar and their rules have tests in `iosApp/Tests/TVLiveSidebarEditingTests.swift`.
They were used in the tvOS 27.2 simulator on 1 January 2027 with real remote button presses, sent by a UI test to the app on a stand-in playlist.
They haven't been tried on a physical Apple TV or with VoiceOver.

#### Past Programmes

Past Programmes (`TVLivePastView`) takes the place of the guide it was opened from, and is a composite focus target like it.

- There's one owner at a time.
  The guide stays mounted underneath, clear and disabled, with its box away and its place kept.
  The sidebar can't be opened, so the grabber goes too.
- The box is plain state in `TVLivePastList`, and `TVLivePastCanvas` draws only the rows on screen and on the way there, so a held Up or Down through two weeks lays out nothing else.
  It gathers speed by the guide's own rule (`LivePlaylistGuideNavigation.stride`) and stops at either end: Up from the first row never reaches the top bar, and Left and Right do nothing.
- It opens on the programme that's playing, or the newest.
- The list is a focus target from the moment it opens, with or without anything in it, so Back always works.
  While it's being read, or when there's nothing, it has words and no box.
  One that couldn't be read starts with a Try Again row, which keeps the box while it asks again; then the box goes to the newest programme.
- Select plays a programme in the preview, and a second Select opens it full screen, by the player's own rule.
  A programme the service says it didn't keep can have the box, and a press on it does nothing.
  Coming back from full screen, the list still has the remote.
- Back closes the list at once and the box is back on its channel.
  It's never the first of two quick presses; those still go to the top bar from the guide.
- The list closes by itself when its channel, or the channel's past, goes in a refresh, when the section changes and when Live is left.
  The box then follows the rules for a hidden channel.
- With VoiceOver the drawn list gives way to one button for each programme under headings for the days.
  While there's nothing to list, one button says why and holds focus.
  In the channels' list, Start Over, Past Programmes and Back to Live are named actions, and a channel with a past says Catch-up at the end of its label.

These rules have tests in `iosApp/Tests/TVLivePastTests.swift`.
Past Programmes and the timeline below were used in the tvOS 27.2 simulator on 1 January 2027 with real remote button presses, sent by a UI test to the app on a stand-in playlist.
They haven't been tried on a physical Apple TV or with VoiceOver.

#### Recordings

Recordings (`TVLiveRecordingsView`) takes the guide's place from its row in the sidebar, and is a native focus zone of ordinary buttons, as a server has dozens and not thousands.

- The guide stays mounted underneath with its box away, and the zone is `recordings`.
  Left from a row opens the sidebar on Recordings, and closing the sidebar comes back to the same row.
- Each row's button is only as wide as the guide's box, round the logo and the title.
  The rest of the row is words that can't take focus.
- Holding Select opens the row's menu beside it with the rows disabled, and the box stays drawn round the held row.
  Back closes only the menu.
- While the menu or the delete question is up, focus the system moves by itself doesn't move the box, and the row that was asked about has it back afterwards.
  When a row goes, the box is on one beside it.
- With nothing to list, the words hold focus, so Left and Back still work.
- Back leaves the list for the guide that was there, with its box where it was and its clock running.
  So does losing the last connection, when another device disconnects it.
  Coming back from the player, the row that was played has the box.
- In the guide, Record on Server, Stop Recording and Cancel Recording close the menu with the box still on the programme that was held, where every other row of the menu returns it to the channel.

It was used in the tvOS 27.2 simulator on 2 January 2027 with real remote button presses, sent by a UI test to the app on a stand-in server.
It hasn't been tried on a physical Apple TV or with VoiceOver.

#### Live TV at full screen

`LiveBroadcastTVControls` is a native focus graph: the circles are buttons, and with nothing showing one press sink has the remote.

- On a channel with a past, the timeline stands under the circles as one focusable view, as a film's does, and there's a circle for Past Programmes.
  Back to Live, a button with its words, is there on any channel that's behind.
- On an Apple TV that has multiview, the first circle opens it.
  The controls are gone while its pictures are on screen, and a full screen reached from them opens on that circle, where Back returns to the pictures.
- The controls open on the circle whose panel was opened last, never on the timeline.
  Down from any circle goes to the timeline, and Up returns to the control Down left from, through the circles' own default focus.
  Under those, or under the circles on a channel with no past, is Guide, a button in a focus section as wide as the screen, and the guide opens as focus reaches it.
- On the timeline Left skips back 10 seconds and Right goes on 30.
  The player adds quick presses up and goes half a second after the last.
  Select pauses and plays, or sends a skip that's still waiting at once.
  Left and Right are read from the buttons (`TVSideArrowObserver`), as on a film's timeline at rest, so a thumb brushing the clickpad doesn't skip.
- Back to Live, the timeline and the Past Programmes circle can go while they have focus, as when a channel plays up to live.
  Each stays until focus has moved to the options circle.
- In the Past Programmes panel every row is a button, and the row that says what it's waiting for, or Try Again, keeps its place until the list has focus.
- Back closes the panel, then the bar, then full screen, as it does without any of this.
- With nothing showing, a press of Down opens the guide, and so does a swipe of at least 300 points down that goes twice as far down as sideways (`TVLivePlayerGuideSwipe`).
  At a full screen that goes back to multiview's pictures there's no guide, and a press of Down opens the options.

#### The guide in the live player

`TVLivePlayerGuide` is a native focus graph: an invisible button over the picture, the categories and the cards, each row in a focus section as wide as the screen.
The focus engine makes every move, and `TVLivePlayerGuideModel.canTake` disables the stops it shouldn't find, as multiview's rules do.
What it lists is `LivePlayerGuideList`'s on every device, which reads multiview's list of channels (`LiveMultiviewChannels`) and uses none of its focus rules or screens.

- It opens on the card of the channel that's on.
  Up from any card lands on the category that's shown, and Down returns to the card that was left, or the first of another category's.
- The cards follow the ring along the categories once it has rested for 0.2 seconds; Down or Select before that takes the remote to the new category's first card.
- Up from any category reaches the picture, which closes the guide, as Back does.
- With VoiceOver every stop can take focus, nothing goes by itself, and the picture and Guide need a press.

The rules have tests in `iosApp/Tests/TVLivePlayerGuideTests.swift`.
It was used in the tvOS 27.2 simulator on 2 January 2027 with real remote button presses, sent by a UI test to the app on a stand-in playlist.
The swipe, VoiceOver and a physical Apple TV haven't been tried.

#### Multiview

`LiveMultiviewTVScreen` is a native focus graph: a real button over each picture, one under them, the two layouts, the categories, the cards and the rows of the hold menu and the one Back opens.
The focus engine makes every move.
`TVLiveMultiviewNavigation` decides which stops can take focus from the one that has it, as plain values, and the rest are disabled, so there's only ever one place to land where geometry could mean several.

- With one large, Right from it lands on the small one used last, and Left from any small one goes back to the large one.
  Up and Down go through the small ones and stop at the top.
- Where they're the same size they're a grid, and the focus engine finds its way between them.
  Down leaves it from the lowest: either of two, the third of three, and the third or fourth of four.
- Down from the last small one, the large one or the lowest of a grid reaches the channels button while watching, and what's under the pictures while choosing: the chosen layout, or the category that's shown with one picture on.
  Up from the button returns to the picture it was reached from.
- While choosing with two or more on, the two layouts are between the pictures and the categories.
  Up from any category lands on the chosen one, and Left and Right go from one to the other and change the layout at once.
  Down from either returns to the category that's shown.
- Up from the layouts goes to the pictures and puts the channels away, as Back does (approved by blurbery, 2 January 2027).
  With one picture on there are no layouts, and Up from any category does it (approved by blurbery, 1 January 2027).
- Down from the categories lands on the card that was left, or the first of another category's.
  The cards follow the ring along the categories once it has rested for 0.2 seconds; Down or Select before that takes the remote to the new category's first card.
- The pictures, the layouts, the categories and the button under the pictures each have a focus section as wide as the screen's row of them, so a move finds one that isn't straight ahead.
  Three or four pictures the same size reach down behind the channels button, so while watching their own buttons end just above it.
  Down only finds what's below the one that has focus.
- The buttons are invisible and never animate.
  The ring, the speaker and what stands in a missing picture's place are drawn in another layer, one for each picture, and move with it on Live's curve.
  A swap therefore moves the rings and not the focus: the remote stays at the place pressed, and the next press swaps back.
  What's drawn on a picture fades by its opacity alone (`animation(_:body:)`).
  With `animation(_:value:)` a fade that starts in the same moment as a swap takes the ring's size and place along at its own, shorter time.
- While the pictures are only being watched, the ring, the name and the button go after 5 seconds.
  Any arrow shows them again and moves, Select and a hold only show them, and Back opens the menu for leaving.
  The arrows are heard by a recogniser that never recognises, as on the guide, because one with nowhere to go moves no focus.
- Back goes one step: the hold menu, then the channels, then a menu in the middle of the screen with Back to Guide and Close Multiview (approved by blurbery, 2 January 2027).
  It never hides the ring first, and never leaves without asking.
  The menu has the remote to itself, opens on Back to Guide, and nothing goes by itself while it's up.
  Another Back closes it with the ring where it was, and so does Left, or Right in right-to-left languages.
  With nothing pressed for 15 seconds the channels go by themselves.
  Play/Pause does nothing but start every picture again after something outside Vivid, such as a call, stopped them.
- Holding Select for 0.45 seconds on a picture opens its menu, which has the remote to itself.
  Back or Left closes it with the ring where it was.

The screen puts focus somewhere itself only when what had it has gone or the page has changed: on the first channel that can be added as the channels open, or the first that can be removed at a limit; on the large picture, or the one that's heard where they're the same size, as they go, or back from full screen; and after Remove on the picture that took its place, or the one above.
It's offered again for a moment, as on the rest of Live, because a card far along the row has only just been made.
Until it lands, where the focus engine leaves focus meanwhile isn't taken for a move.

With VoiceOver every stop can take focus and nothing goes by itself, but an open menu still has the remote to itself.
One Back opens the menu for leaving, once any other menu or the channels have been closed by one of their own.
Going past the layouts changes nothing, and a press chooses one.
Each picture says its channel, what's on, which picture it is and whether it's heard, and carries the hold menu's rows as named actions.

The rules and the pictures' places have tests in `iosApp/Tests/TVLiveMultiviewTests.swift`.
They were used in the tvOS 27.2 simulator on 1 January 2027 with real remote button presses, sent by a UI test to the app on a stand-in playlist, and by hand on a physical Apple TV.
The two layouts and the menu for leaving were used the same way in that simulator on 2 January 2027, and by hand on a physical Apple TV that evening, but not with VoiceOver.
Swipes weren't checked by themselves, and it hasn't been tried with VoiceOver.

## References

- Human Interface Guidelines, Focus and selection (system focus effects, do not move focus without user interaction, every tvOS element must be reachable):
  https://developer.apple.com/design/human-interface-guidelines/focus-and-selection
- UIKit, About focus interactions for Apple TV (focus engine rules; only the engine moves focus directionally):
  https://developer.apple.com/documentation/uikit/about-focus-interactions-for-apple-tv
- SwiftUI Focus overview (focusable, FocusState, focusScope, focusSection, default focus, resetFocus, focus effects):
  https://developer.apple.com/documentation/swiftui/focus
- SwiftUI `focusSection()`:
  https://developer.apple.com/documentation/swiftui/view/focussection()
- SwiftUI `focusable(_:interactions:)`:
  https://developer.apple.com/documentation/swiftui/view/focusable(_:interactions:)
- SwiftUI `defaultFocus(_:_:priority:)`:
  https://developer.apple.com/documentation/swiftui/view/defaultfocus(_:_:priority:)
- SwiftUI `onMoveCommand(perform:)`, `onExitCommand(perform:)`, `onPlayPauseCommand(perform:)`:
  https://developer.apple.com/documentation/swiftui/view/onmovecommand(perform:)
- Focus Cookbook sample (WWDC23, "The SwiftUI cookbook for focus"):
  https://developer.apple.com/documentation/swiftui/focus-cookbook-sample

## Series episodes

Episode cards bind the rail’s existing `FocusState` directly to their native button.
The button also owns its accessibility description and context menu; separate captions do not hide or replace its activation action.

When opening a series from Continue Watching, keep the exact Play/Resume episode available during the downward handoff through the season selector.
The selector is one control that shows the episode’s season on first entry, so focus has no nearer, incorrect season to land on.
Its focus section spans the shelf’s width; without that, focus skips it from most episodes and action-row controls.
On first entry into the episode row, seed the exact episode, including late episodes that cannot align to the leading edge.
Explicit season selection or episode browsing releases this entry preference; returning to the hero prepares it again.
Keep the selector’s Left and Right stepping and its dwell, its season menu, the scrolling geometry and playback selection.
A step that returns to the season already being browsed must not reselect it, or the row loses its place.
An explicitly requested episode waits for its card instead of falling back to the first episode while loading.

Load Season, and the Try Again that takes its place when a season fails, are one button, which keeps focus while its season loads, then hands it to the season's first episode, which takes its place in the row; an empty season hands it to the season selector.
When the season list fails, Try Again stands in the selector's place, keeps focus while the list loads and hands it to the selector.
Focus only moves if it was still on the button when the episodes or seasons arrived.
The separate season and episode pages' Try Again hands focus to the rail's first card in the same way; an empty season has none, so tvOS chooses where focus goes.
Once any of these buttons has had focus, Play no longer claims focus when its episode arrives, so the page stays on the shelf.
The owner checked these hand-overs on the Apple TV simulator, before a failed season's button changed from Load Season to Try Again under a message.

## Settings and setup pages

Settings has one profile panel above four category groups.
The same white highlight marks the focused row in each group.
On split pages the list on the right is 1,015 points wide.
Moving focus updates the picture, title and explanation in the pane on the left.
Keep the pane outside the focus graph and hidden from accessibility so it never competes with the row.
The room behind the list takes its colour from the pane only with Theme Mode set to Adaptive.
Wide pages such as Addresses and Manage Servers use a centred column without the pane.
See [Settings and startup](app-design.md#settings-and-startup) for the shared layout.

General starts on Language, Home on Spotlight, Playback on Quality and Subtitles on Use Device Settings.
A dependent control such as Boost Level stays visible but skips focus while disabled.
In an inline field, the native text field takes focus and carries the row’s accessibility label and hint.
On a split page, focusing the field updates the pane.

The Spotlight, Home Sections and Customise Tab Bar editors push onto the existing navigation stack.
Each has one white page heading; Spotlight and Home Sections retain their Done buttons and saved-value actions.
[Saved library rows](server-connections.md#saved-library-rows) open in a glass panel from the library filter menu or the pencil in Home Sections.
The Filter menu keeps **Save to Home** available while filter options load and offers **Retry filters** if they fail.
Back dismisses the editor without saving.
A saved row that gains its first rule or loses its last gets a new ID while its page is open.
Home Sections keeps naming its buttons by the old ID, so the pencil that opened the page is still there when it closes.
This has not been checked on an Apple TV or its simulator.
On Home, saved rows use the same media row views and focus memory as server rows.
Results arrive together after the queries finish.
Moving focus does not start catalogue requests.
About and its Privacy, Licences, Acknowledgements and Contact pages use the black canvas.
Privacy and Licences push full-page reading destinations onto the existing Settings navigation stack, like Acknowledgements.
Earlier full-screen covers left the About content visible behind the reading text; the pushed destinations avoid that presentation.
Back pops the reading destination and returns to About.
The reading destination uses the black canvas.

Option rows use SwiftUI `Menu` with a checkmark on the saved choice.
A stored quality outside the current presets stays checked and disabled until another choice is made.
tvOS handles opening the menu, dismissing it and returning focus.
Category back navigation still returns to its triggering category.
Keep page surfaces non-interactive so they never enter the focus graph.

Menu always does something visible on Settings editor pages.
In Studios & Networks it leaves arrange mode first; while Show on Home still needs more brands it presents a `tvSystemAlert` saying how many more to choose instead of leaving, since iPhone and iPad hide Back in that state.
In a saved-account editor, Menu pressed while a sign-in, sign-out or deletion is still running shows a line asking to wait, with the editor's other status text, instead of leaving: that work holds the account switch and can't be stopped partway.
The line clears when the work finishes and Menu leaves as normal again.
These pages keep their own `onExitCommand`.

A Settings page with no control on it makes its text focusable, with no focus effect, because Back can only reach a page that has something in focus.
Diagnostics with nothing recorded, My Requests while it loads or is empty, Contact, the diagnostics QR code, and Studios & Networks and Collections while they load all do this.
Sync now on the MDBList, Simkl and Trakt pages dims but isn't disabled while a sync runs, and ignores Select: a disabled control loses focus, which would jump to Disconnect.

Menu pressed while the focus engine holds nothing can't reach any page's `onExitCommand`, so tvOS would take it and send the app to the Home Screen.
That could happen for a moment after an option menu closed or a page went.
The shell catches that press on its window, only while nothing has focus and no player is on screen, and asks the focus engine to pick an item again.
If nothing has focus 0.3 seconds later it runs the focus watchdog's repair, or only asks the focus engine again while a cover, sheet or alert is presented.
If nothing has focus 0.8 seconds after a caught press, Menu goes to tvOS until focus next arrives anywhere or ten seconds pass, so Menu can always leave the app; a press inside that 0.8 seconds is caught again.

The server address page leaves Menu to the navigation stack: Back pops the page, which cancels a connection in progress.
While it connects, Cancel sits beside Connect.
When Cancel goes, because the search was cancelled or finished, focus is set back to Connect (or to Continue when the search ended with an offer to carry on as another server type): a programmatic move this guide allows, because the focused item disappeared.
The same rule covers that offer: it replaces Connect, so focus on Connect moves to Continue when it appears, and focus on Continue or its Cancel moves back to Connect when it goes; focus on any other control stays put.
In the Settings Add Server and Add Profile form, the submit row keeps focus while the server type is checked, and only focus on that row, or no focus at all, moves to the offer's Continue row; when the offer goes, focus on its Continue row moves back to the submit row.
Restore from iCloud starts on Back, the only control while it checks; pressing Try Again moves focus to Back before Try Again goes, for the same reason.
On the server choice page Restore from iCloud sits under the provider cards in a full-width focus section, so Down from any card reaches it without a programmatic move.

## Home navigation reference

The Home row container and refresh lifecycle follow [Swiftfin's PosterHStack](https://github.com/jellyfin/swiftfin/blob/bcb58ff59b41cac4aee043bc595883a785c77713/Shared/Components/PosterHStack.swift) and [ContentGroupViewModel](https://github.com/jellyfin/swiftfin/blob/bcb58ff59b41cac4aee043bc595883a785c77713/Shared/ViewModels/ContentGroupViewModel/ContentGroupViewModel.swift).
Vivid keeps its own card views, actions, account-scoped metadata snapshot and artwork cache.
CollectionHStack is pinned in `iosApp/project.yml`; its dependency licences are bundled with the app.
The earlier six-row configuration has the historical device feedback recorded below; broader hardware, return-navigation and context-menu coverage should still be checked when those paths change.

## Home investigation outcome

Home keeps fixed vertical row frames and prepares nearby artwork for up to 12 media rows.
Feeds with six or fewer media rows use CollectionHStack.
Longer feeds use native horizontal collections and keep the focused row, its neighbours and the path to the viewport attached.
Destination metadata loads after selection, rather than while browsing Home.
The trial that forced faster vertical deceleration was removed after worse device feedback.
Old MediaRow and lazy-row comparisons describe superseded Home implementations; they are not instructions to restore those paths.

Home's existing row artwork gate also controls decoded-image residency.
Closing it clears the image request and warmed fallback, releasing the image held by the leaf without removing the row or its native focus controls.
Ordinary disappearance preserves image state and cached decodes: opening detail also makes Home disappear, and must not empty its return viewport.
Explicitly retired display and warm-fallback decodes are evicted from memory; compressed disk artwork and profile snapshots remain.
Neighbouring rows prepare artwork around their remembered card, clamped to include a full final screenful, rather than restarting at the first card after horizontal traversal.

Earlier profiling found substantial SwiftUI hosting/layout work during remote traversal.
It did not establish image-download concurrency, a safe-area callback loop or GPU texture volume as the sole cause.
The owner later reported smooth traversal with six enabled media rails plus Spotlight.
That supports the earlier capped configuration on the tested device, without proving a universal performance fix or establishing uncapped performance.

The [original investigation and per-build measurements](https://github.com/blurbery/vivid/blob/39a8f097ac3804a2fc503a9f0377e24f295afb15/docs/apple-tv-focus.md#collection-rollout-validation) remain in source history.
Those local diagnostic build numbers are independent of TestFlight counters, and their results apply only to the recorded workloads and revisions.

### Longer Home feeds on Apple TV

The local build numbers below follow the trial in order, so an earlier build's behaviour may have been replaced by a later one.
The current code is the layout described from build 69 on.

On a physical Apple TV, blurbery reported severe lag moving down between rows in local build 37, before repeated horizontal traversal.
That twelve-row trial kept all the horizontal collections mounted and changed when distant artwork was retired.
No trace isolated the cause.

The early trial kept Home's fixed vertical geometry and original artwork timing.
Only six media rows at a time hosted horizontal collections.
Build 39 kept up to two destinations either side of focus ready during each move.
Build 40 tried preparing the second neighbours 32 ms later while keeping immediate neighbours available.
On the same physical Apple TV, blurbery reported that navigation felt worse than in build 39.
In a separate build 39 recording, the median longest display callback gap was 93.0 ms for 137 vertical moves with a collection appearance and 32.2 ms for 95 moves without one.
Each window ended at the next move or after 150 ms, whichever came first.
This association does not establish the cause or measure remote input latency.

Local build 41 removes the delay and reuses six row slots in vertical order.
When the window moves by one row, only the departing slot takes a different section.
Padding above and below the group reserves the heights and spacing of the omitted rows.
Each section keeps its last card ID independently.
A reused slot cancels the previous section's pending focus request and scrolls to the remembered card or the first card without asking for focus.
The card can return at a different horizontal position.

In a 90-second build 41 recording, six collections stayed mounted throughout 144 slot changes.
After the first sustained horizontal run, the median wait from vertical focus change to the next display callback was 98.3 ms for 121 moves with a slot change and 15.3 ms for 96 moves without one.
This measures a different interval from the build 39 comparison.
Local build 42 skipped repositioning when the collection confirmed the target ID at the expected index and the card fitted fully within the horizontal viewport.
If the collection was unavailable, still scrolling by drag or deceleration, or had pending updates, it used the previous positioning path.
Its `rail.position.skip`, `rail.position.begin` and `rail.position.end` events are no longer recorded.
Check that the remembered card stays visible and opens the right item after moving six rows away and back.
Studios & Networks and Collections remain separate.

In a 90-second recording of build 42 on Apple TV 4K, all 122 vertical moves that reused a slot waited over 50 ms for the next display callback.
One of the 95 moves without reuse exceeded 50 ms.
Local build 43 compares individual cards when a collection supplies its visible content again.
A change to the section, item data, display settings or artwork source still refreshes the card.
Actions use the current row’s callbacks and ignore events from a previous section.
The `rail.bind` event records the old and new item counts, shared ID count, whether the card shape changed and the horizontal offset at binding.
Compare `image.rail.cell.make`, `image.leaf.CollectionMediaCell.body` and `image.cell.appear` to separate requests for a view from evaluations of its body and appearances.
The counters can include measurement views, focus updates and artwork changes.
Check that progress and badges still update for unchanged media IDs and that returning from detail restores the right row.

Build 43 recorded 132 slot changes with no shared item IDs between outgoing and incoming sections.
Every one waited more than 50 ms for the next display callback.
Local build 44 uses a fixed-size horizontal UIKit collection for each of the six active slots on longer feeds.
The ordinary six-row feed still uses `CollectionHStack`.
Each slot remembers horizontal offsets by section and checks that the remembered card fits before reusing an offset.
Otherwise it calculates a position from the card width, horizontal margins and viewport before laying out the new section.
Switching sections reloads the collection without animating a deletion and insertion of every card.
An insertion or removal within the same section still uses the collection’s batch update path once layout is ready.
Each SwiftUI card remains the focus target.
Compare `rail.position.initial` with `rail.position.laidOut` to check the requested offset, actual offset and whether UIKit put the target in its visible set.
Test moving across and then down, rapid reversals, a Continue Watching removal, returning from detail and a change between landscape and poster cards.

Build 44 reached all twelve rows and the median wait on a slot change was 44.0 ms over 72 moves, compared with 97.4 ms over 132 moves on build 43.
The manual runs differed in pace and horizontal positions.
The build 44 recording also showed eleven backwards jumps of six posters and one of three wide cards during horizontal navigation.
Local build 45 enables UIKit cell prefetching and clears a reused cell’s old hosting configuration before assigning another card.
The `rail.nativeFocus` event records the focused UIKit cell index and horizontal offset when the focus system supplies a view.
Compare it with the SwiftUI `focus` event and check movement in both directions across multiple screen widths.

The 230 UIKit focus reports on build 45 matched SwiftUI in sequence, including a backwards jump from the ninth to the second poster as the scroll offset continued to increase.
Build 46 keeps the fixed row layout and gives each reusable cell a persistent hosting controller.
Its flow layout requests one more card pitch on either side of the viewport.
The layout keeps the existing card frames and insets.
Use `rail.willDisplay` and `rail.didEnd` during horizontal movement to check whether the next button exists before focus reaches it.
During a slot change the outgoing cell’s end event may carry the incoming row index.
Verify quick presses, held movement to the end of each row, immediate reversals and Up or Down partway through a horizontal scroll.

On the physical Apple TV, a four-second Right hold on build 46 stopped at the eighth of twenty posters on both tested rows.
The next cell needs a focusable button before UIKit calls `willDisplay`.
Build 47 attaches the hosting controller when UIKit requests the cell, keeps it attached through reuse and uses standard flow layout with prefetching.
On the same two rows, all 76 horizontal moves reached consecutive cards in both directions.
The first time the ninth card gained focus, UIKit had yet to call `willDisplay` for it.
When testing this path, compare the full order of focused indices with the expected sequence through the last card and back.
A test runner completing a series of presses does not prove that focus moved.

Build 69 of the longer-feed trial gives each section a stable row frame and its own horizontal collection.
The focused row and its neighbours stay attached, along with any rows between focus and the scrolling viewport.
Home checks the frame on a row change and detaches the collection only after both focus and the viewport have passed it.
This keeps a fast hold from removing artwork while it is still crossing the screen.
The detached collection keeps its horizontal position and reusable cells.
The `rail.count` event counts row wrappers, so it cannot tell you how many collections are attached.
The trial disables collection prefetching and attaches each card’s hosting controller when UIKit requests the cell.
The row already accounts for safe area margins, so the individual hosting views ignore safe areas.
Check the gap beside the first and last cards, including while a card is focused, in both poster and landscape rows.
On a memory warning, Home cancels pending artwork preparation and closes distant artwork gates while keeping the focused row and its neighbours available.
Build 73 rechecks the same row frames when vertical scrolling reaches idle, because a hold can leave focus several rows ahead of the screen.
In build 75, the destination collection starts updating neighbouring rows when UIKit confirms the focused card.
SwiftUI still updates artwork and focus memory, and handles entry from the pinned rows when needed.
The `rail.nativeFocus` marker follows that collection update, so compare display gaps across the whole route when testing against earlier builds.
In the longer-feed trial, media rows wide enough to fill Home use their card buttons directly for directional focus.
An extra focus section on each full row made tvOS search for fallback targets when reversing from Collections.
Short rows retain their focus section so a press from an empty column can still enter the row.
The ordinary six-row feed, Spotlight, Studios & Networks and Collections keep their existing focus sections.
When testing, reverse from Collections immediately, after waiting two seconds and after holding Down against the bottom.
Compare the display interval containing `rail.nativeFocus` with the wait from the SwiftUI `focus` event to the next display callback.
Check both moving from the last card into a shorter row and changing the length of a focused row during a refresh.
Artwork stays available across short reversals and extra prefetching waits until focus pauses for 350 ms on long feeds.
With Collections focused, the prefetch window starts at the last media row.

To include both pinned rows, add `--home-diagnostics-pinned` to the three image diagnostic launch arguments.
This extends the recording limit to 180 seconds and records Studios & Networks as row -1 and Collections as row 100.
The `pinned.count` event gives the number of available cards.
Check that the media rows appear in order between these two indices and that a horizontal sweep reaches both ends without a jump.
Record the initial Spotlight handoff separately from the first directional press.
Compare the entire run's gaps between display callbacks as well as the first callback after focus changes.
These intervals cannot measure remote input latency or GPU presentation.

For a local build that repeats rows in smaller libraries, add `VIVID_HOME_ROW_TRIAL` to the active Swift compilation conditions for that build only.
Debug and trial builds accept `--home-trial-rows` followed by 6, 8, 12, 16 or 20.
The trial repeats populated visible rows with independent row IDs, leaving the saved layout unchanged.
The cards still open the original media and watched actions apply to the real items.
With `--home-trial-include-hidden`, available hidden rows from this profile fill the extra places before repeats.
Ordinary Release builds display up to 12 real media rows and never repeat sections to fill the screen.

First compare individual Down presses and short Up reversals with six rows and twelve rows on the same device.
Then traverse each row horizontally, reverse at the bottom and repeat without relaunching.
Check for blank strips, skipped rows, lost focus and delays returning from detail.
Scroll diagnostics record `rail.mount`, `rail.unmount` and `rail.count` from the horizontal collections' appearance callbacks.
The `rail.reuse` event records a change of section in an existing slot.
The appearance events measure view appearances, not allocated memory or the lifetime of UIKit objects.
Compare the count with frame gaps and process memory over successive passes.
On a physical Apple TV 4K, blurbery reported that lag no longer seemed to build up in local Release 1.1 (39), based on `608fce14` with the twelve-row trial and per-series playback changes.
Horizontal scrolling felt smooth and vertical navigation was fairly smooth, with some stuttering during rapid Up or Down presses.
This run used repeated rows and did not measure frame times or memory.
Twelve distinct populated rows and focus restoration after returning from detail still need checking.

### Image diagnostics

Adding `--home-image-diagnostics` to the two capture launch arguments enables aggregate image-pipeline accounting and omits per-row geometry observation.
In this mode, automatic capture waits for the first Home row to gain focus and records for 90 seconds, instead of starting eight seconds after arming.
It retains outer scrolling, focus, row-body events and frame/resource samples.
No URLs, media identifiers, headers or account information enter the output.
The diagnostic helper holds single-use waiter tokens only; it never cancels or reprioritises the actual task.
Both decoded-image flights and shared artwork byte flights are observed.
Byte-flight awaiters are image jobs or raw-data consumers, so an abandoned image job can still remain an active byte-flight waiter.

`image.*` counters are deltas since the previous sample, normally one second; use event timestamps for rates if the main thread delays sampling.
Absent delta counters mean zero.
`image.flight.active` and `image.dataFlight.active` contain [flights, awaiters, flights with no awaiters].
Completed-abandoned means no uncancelled waiter remained when the shared task completed, not that its cached result can never be useful.
Cancellation counters observe caller cancellation; a shared byte transfer is cancelled when its final consumer leaves.
Decoded-image flights retain their existing cancellation policy.
Active-flight thresholds are retained for crossings of multiples of 32 and emitted with the next summary.

`image.decode.operations` contains [total, userInitiated, utility, executing].
`image.timing.*` contains [sample count, p50 milliseconds, p95 milliseconds], with at most 512 durations per metric per interval and a dropped-sample counter.
`flightStartWait` measures shared-task scheduling; `dataWait` includes byte-flight coalescing and data retrieval; `decodeQueue.demand/utility` and `decode.demand/utility` measure the operation's enqueue-to-start and decode durations separately.
URLSession task metrics distinguish cache from network transactions and HTTP versions.
`taskToRequest` includes connection setup as well as queueing, not pure connection-slot wait; DNS and connection durations are reported separately.
`requestToResponseEnd` measures the request/response interval.
These summaries are attributed when a stage or transport task completes, not a full per-request trace, and cannot establish which operation caused an individual frame delay.

Leaf-body counts cover CollectionMediaCell, CachedAsyncImage, VividLazyImage and ThumbhashImage.
Lazy task starts and cancellations, cell appearance/disappearance, artwork-gate changes and actual memory-warning notifications are counted separately.
Their correlation distinguishes possible causes without labelling every cancellation as recycling; it is not a guaranteed one-to-one classification of gate versus disappearance cancellation.

### Apple TV Home sections and background work

Home allows up to 12 media rows on iPhone, iPhone Duo, iPad and Apple TV.
Spotlight has its own slot even when hidden.
The pinned Studios & Networks row sits outside this limit: up to 20 logo tiles in one scrolling focus section, with no poster artwork or prefetch window.
In a physical Apple TV 4K test of local build 53, the remote runner reached all 12 Studios & Networks tiles, 234 media positions across twelve trial rows and 20 Collections cards in both directions.
The trial repeated populated media sections, each with its own focus memory.
The test still measured vertical stutter, including 11 of 22 changes between media rows that took over 50 ms to the next display callback on the complete sweep.
The Collections row pinned below the last row is also outside the limit: up to 20 posters in one focus section, gated by the same nearby-row artwork window as the server rows.
The first layout update on a 12-row client imports the earlier order and hidden choices when no newer layout exists.
Updated clients sync the new layout separately so older clients cannot overwrite it when they hide rows beyond six.
Earlier automatic hides are indistinguishable from manual ones and can be reversed in Home Sections.
Each server/profile layout remembers which rows it has already shown; refresh only hides newly appearing rows that would exceed the free slots, and never switches off a row that was already showing.
Layouts saved before this tracking had their hidden rows reset once, returning to the first six rows enabled, because the earlier refresh could hide rows the user never switched off.
Layout saves are written in a stable order and skipped when nothing changed, so iCloud preference sync does not see unchanged layouts as new values.
Before applying the row limit, Home reloads the stored layout, so a save cannot replace a Combine Next Up or row choice made on another device.
Both settings editors block enabling another row until a slot is freed.
Empty enabled rows remain in the editors so their reserved slots can be freed; Home only displays them once they contain items.
Hidden rows remain available in Settings.
Hidden server rows can still supply Spotlight.
Saved library rows never supply Spotlight.
The existing per-server-row limit of 20 items is unchanged; combining Continue Watching and Next Up can merge two such lists.

Apple TV Home uses section payloads for cards, badges and Spotlight labels.
Focusing a card starts no detail or playback preload.
Continue Watching cards also skip per-item detail enrichment.
Spotlight no longer fetches or persists full detail payloads, and older tvOS snapshots discard those payloads when read.
Detail navigation and explicit Play/Resume retain their normal loading paths.
Other screens keep their own caches and loading behaviour. iOS Spotlight retains the metadata enrichment it uses for its visible year, genre and age rating labels.

These are configured budgets and task limits, not measured total memory use:

| Work or storage | Current code behaviour |
| --- | --- |
| Home metadata | Up to 20 items per server row, with up to 12 media rows displayed. The shared response cache and Home model retain the current response, which can also contain hidden row definitions and Spotlight sources. |
| Persistent Home snapshot | Enabled rows, up to 10 Spotlight slides from up to three sources, navigation library summaries and crop/tint records. Writes and reads reject snapshots over 8 MiB; this does not cap live memory. |
| Full Home artwork download | All unique enabled-row artwork URLs plus Spotlight artwork can queue for disk caching, including off-screen rows. This worker allows two requests at once. |
| Startup decoded artwork | Up to 28 Home images are queued through a shared worker with two active requests. |
| Nearby decoded artwork | A screenful from the current row, three following rows and one preceding row. A separate worker allows two active requests. With a focused row it waits 120 ms for up to six rows or 350 ms for longer feeds. Without a focused row it starts immediately. |
| Shared decoded-image cache | While Home warms artwork, a 192 MiB target on devices with at most 3.5 GB physical memory, otherwise 320 MiB, and a 600-image count target. These NSCache targets exclude images retained directly by views. |
| Shared artwork disk cache | Up to 256 MiB per account/profile artwork scope. |
| Image decoding | Two decode operations at once. Visible image loads and Spotlight crop/tint preparation also use the pipeline, so prefetch-worker limits are not a global request limit. |
| tvOS Home refresh while visible | Emby and Jellyfin five minutes after the last successful refresh, Silo thirty minutes, or sooner with backoff after a failure. Entry and explicit refresh/mutation events can also refresh Home. |

The app shell also loads profiles, library names and presentation preferences for the visible navigation and badges.
It does not use those library summaries to preload Library's lists, library pages or detail pages.
Home-specific requests can fan out by provider: Silo uses its Home endpoint, Emby loads required row contents, and Jellyfin loads resume, next-up and latest-library rows.

Before this change, a 180 ms card-focus pause could fetch two payloads for a movie, up to three for an episode, or four for a series (detail, seasons, one season's episodes and watch data).
Those responses entered a shared dictionary with no TTL or count/byte limit.
Home no longer populates that dictionary with speculative destination responses.
Removing this work does not by itself establish that uncapped scrolling is smooth on physical Apple TV hardware.

### Earlier capped configuration

blurbery reported smooth cold launches and repeated fast horizontal/vertical traversal on Apple TV after manually reducing Home to six media rails plus Spotlight.
This supports the smaller Home configuration on that device, without proving that hosting-view count alone caused the earlier lag.
Build 43 included the automatic limit and settings controls and was installed in place on Apple TV. blurbery subsequently confirmed that tvOS works well.

Validation: the signed Release VividTV device build and the iOS/tvOS CI run for `a584044` passed.
The later Add Profile loading presentation in `a584044` had not been installed on Apple TV at the time; the owner’s installed-build confirmation does not establish device coverage of that change.

Spotlight retains its existing crop-before-display sequence, readiness gate, six-second rotation timing and native navigation.
Shared image transport retries a temporary connection, DNS or timeout failure once, including Silo, and caps each resource transfer at 45 seconds; prefetching keeps only that single retry.
Images loaded on demand by visible views can try up to three more times, after 2, 5 and 15 seconds, for those transport failures and HTTP 408, 500, 502, 503 and 504.
Spotlight's picture and logo get the same tries: the slide still counts as ready at the first failure, so its reveal and rotation don't wait, and a picture or logo that arrives later fades in.
If those tries run out, artwork on screen is asked for again when the app returns to the front or when the connection comes back while it stays open (`ConnectionMonitor` going from offline to online).
The reconnect only restarts artwork that failed for one of those reasons, and a load already under way isn't started twice.
Each try goes to the server's address in use at the time, and artwork from an address or account left meanwhile isn't shown after a failure.
An outage of the artwork alone, with the server still answering, doesn't change `ConnectionMonitor`, so that artwork waits for the next foreground or for the view to come back on screen.
Other HTTP, decoding and cancellation failures are not retried.
Regression checks cover recovery, persistent failure and cancellation; the subsequent all-poster stall was reproduced even after clearing artwork and Home metadata.
Spotlight crop preparation now runs serially on a bounded Core Graphics thumbnail with CPU-only Vision requests, avoiding synchronous UIImage preparation alongside artwork decoding.
A physical Apple TV check confirmed Silo → Emby → Silo artwork loading and playback on both providers with this crop change.

Window recognisers dedicated to remote buttons also set `allowedTouchTypes = []`, so a Menu or arrow observer cannot cancel a focused button’s clickpad touch.
The scrubber pan bridges accept indirect touches but no button presses.
