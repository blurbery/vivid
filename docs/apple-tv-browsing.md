<p align="center">
  <img src="branding/vivid-mark-silver.png" width="96" height="96" alt="Vivid silver logo">
</p>
<p align="center"><strong>Vivid</strong></p>
<h1 align="center">Apple TV Browsing</h1>
<p align="center">Responsive navigation, artwork and series rails.</p>
<p align="center"><a href="../README.md">Home</a> · <a href="README.md">Documentation</a> · <a href="../CONTRIBUTING.md">Contributing</a> · <a href="https://github.com/blurbery/vivid/releases">Releases</a></p>

---

Vivid's Apple TV Home uses a discovery spotlight above collection-based media rows on the black canvas described in [App Design](app-design.md#appearance); with Theme Mode set to Spotlight Only and a spotlight on Home, Home's first screen sits on a backdrop in the current slide's colour and the black canvas returns below it.
With Adaptive, every root page except Live, and the See All, library, collection and studio or network pages pushed over them, sits on a backdrop in the colour of whatever last had focus.
The Library tab holds every library with Watchlist, Favourites, Collections and, on Emby and Jellyfin, Playlists, and each library opens on its own page.
With a movie, series or mixed library, Choose for me opens a single suggestion from Library.
While loading the first suggestion or finding another, it shows the same full-size loading dots as Home.
It uses the movie detail page’s full-screen backdrop, pinned logo, poster, synopsis and expanding controls.
The reason for the suggestion sits above the year, runtime and available file badges.
Active filters appear above the details, and Filter opens the menu at the end of the action row.
The picker explains each suggestion using the profile’s Watchlist, Favourites and watch history when available.
Library and Unwatched favour titles outside Watchlist and Favourites that share genres, studios or networks with those picks.
Choosing Watchlist or Favourites limits suggestions to that list.
Type starts on Both and can narrow the pool to Movies or Series.
Both aims for an even mix by suggesting a movie and a series in random order for each pair.
If only one type fits, the picker keeps suggesting that type.
Watchlist and Favourites check membership again before showing each suggestion.
A series suggestion shows the season and episode number.
Play opens that episode, and the time limit applies to its selected file.
Studio and Network use the same supported brands and aliases as Studios & Networks.
The picker remembers recent choices in memory across openings for the same signed-in profile.
Not interested sits beside Save for Later and hides the movie or series on this device for this profile.
Reset hidden titles in Filter clears those choices.
Save for Later uses Watchlist.
Filter offers Type, Duration, Source and Language, plus Genre, Studio and Network when available.
Clear filters restores the defaults without resetting hidden titles.
Choose Original Language to narrow the picks further.
When an Emby or Jellyfin catalogue has no original-language data, Audio Language checks for a matching track on the chosen file, including dubs.
Another keeps those choices and skips titles already tried.
Keep looking continues a search that paused after a batch, and Start Over repeats an exhausted search.

## Home and discovery spotlight

- The spotlight contains at most ten unique items, drawn in turn from up to three selected Home rows.
  New selections start with the first three populated rows.
  While every selected row is empty, missing or not loaded, the first three populated rows fill in, but they are never saved or synced as the choice, so the selected rows return with their items.
  A selected row that still has items is never joined by others, and turning every row off still hides the spotlight.
  A row that is gone for good stays in Settings as Unavailable Home row until it's removed there.
  Configure these separately from row visibility in Settings → Home → Spotlight.
- The spotlight uses separate rounded cards and shows one at a time: the cards either side rest just off screen and only come into view while the carousel slides.
  Each slide is a native focus target in a horizontal scroll view, with a fixed decorative gradient outline around its picture and no focus enlargement or colour glow.
  The system owns directional focus and scrolling.
  Automatic rotation remains on a six-second timer; each automatic advance uses a 0.45-second transition, disabled by Reduce Motion.
  Rotation stops the moment a slide is pressed, and an advance already under way snaps back to the pressed card without animation, so the zoom leaves from and returns to the card that was chosen.
  It resumes once Back has landed on Home, or after two seconds if no page opened, and the card then gets its full six seconds.
  Each card's saved logo and backdrop record the slide they were drawn for, so a card whose slide has changed since never flies an older slide's artwork, and the flight back is dropped if Search or another page replaces the one that opened, or Vivid resets to Home, the profile picker or sign-in.
  Its layout height is 960 points, 60 points in from every edge of the screen, with no page dots under the cards.
  The picture is a wide band at the top of that space, 1,800 by 720 points (2.5:1) in the Original layout, with the logo over its bottom edge and the details line and overview under it on the blurred artwork.
  [Centre Stage](#spotlight-layout) makes the picture 800 points tall and puts the whole logo on it.
  Behind the card, the current slide's artwork fills the whole first screen, blurred and darkened by 28%.
  The picture draws the same artwork at the same full-screen size and position and shows the part behind it, so the two are one picture.
  The picture's edges fall into a soft shadow, the same on all four sides, and the space around it darkens from nothing at the picture towards the screen's edges in one smooth falloff, to about a fifth black at the top and sides and nearer two fifths at the bottom, so the picture reads as the far wall of a recess rather than a card lifted off the screen.
  That shading is drawn once, steps aside while the carousel slides (it is fitted to a picture at rest) and returns over half a second once the slide has landed.
  The blurred copy's resting blur is worked out once per slide, at a quarter of the screen size, and the copy is then stretched, so at rest nothing is blurred live; only the focus pull described below adds a live blur, on that quarter-size image.
  It cross-fades over 0.8 seconds when the slide changes (at once with Reduce Motion).
  It hides when a slide is pressed and returns as Back starts, fading in over 0.3 seconds while the picture shrinks back into the card; with Reduce Motion, or for a slide with no logo to fly, there is no flight and it stays put.
  Nothing of the spotlight shows until the current card's picture and logo are ready: the card, its text, the blurred artwork and the shading then fade in together over 0.4 seconds, and the countdown pill waits for them, so Home never opens on a block of the slide's colour.
  A picture or logo that fails its first try counts as ready, so the slide shows its colour or title instead; after a passing failure Vivid tries again, and one that arrives later fades in over the same 0.4 seconds (the picture appears at once with Reduce Motion).
  The same holds when focus moves to a card that isn't ready yet: the blurred artwork, shading and pill wait with it.
  Home's rows start below the first screen, and Home rests on either the spotlight or the rows, never in between: Down from the spotlight is one focus-driven scroll that carries the spotlight off and puts the first row under the tab bar, and Up from the first row returns to the top.
  Leaving the spotlight is a focus pull, as with a film camera: the picture is held still while the rows rise over it, goes out of focus, and only then fades into the page.
  It follows the scroll's position, so it lasts exactly as long as the scroll, and Up plays it back, the picture arriving blurred and then sharpening.
  A copy of the card's picture comes in over the card during the first 5% of the scroll, while it is still sharp, and the card is then hidden, so the card is never seen half faded; the copy blurs and darkens until it matches the blurred artwork around it, which then blurs on to 96 points and fades out.
  The picture's changes of opacity after that happen under a blur that hides them, so it reads as focus and not as a fade.
  The outline and the countdown pill go with the card.
  The logo, details and overview do not: the pull is drawn inside the card, over its picture and under its text, so they stay sharp while the picture goes out of focus behind them, ride up with the page growing by up to 10%, and fade out between 30% and 55% of the scroll, before they reach the tab bar.
  Home's scroll starts fast and slows to a stop both ways, so the pull is spread differently by direction: going down the blur builds across 5% to 90% of the scroll and slows to its far end, fading out from 66%, and going up the picture sharpens between 50% and 5%, over the slow end of the scroll.
  The direction is kept per Home feed and set each time Home comes to rest, when the pull is either not showing or fully sharp, so a new feed starts on the way down and reversing in the middle of a scroll plays the same spread back.
  The blur is live but only ever applied to quarter-size images (480 by 270 points), with the card's shape drawn into the copy once, and the radius is zero while the spotlight is at rest.
  With Theme Mode on Off or Adaptive the rows then sit on the black canvas or the Adaptive backdrop; with Spotlight Only, the slide-colour backdrop described below scrolls with Home, so at the rows' resting place it is still solid behind the first 110 points of the screen and fades out over the next 520, with the black canvas below that.
  Once Home's scroll has come to rest on the rows, rotation waits and the pill hides, and the slide gets its full six seconds when focus returns.
  Each card instead carries a small pill tucked under its picture's bottom-right corner, 80 by 6 points, 20 points below the picture and 26 points in from its right edge, that fills over the card's six seconds, so it's clear the spotlight moves on by itself.
  It stops while rotation is paused and carries on from where it was, starts again from empty when the slide changes, and travels with its card.
  Cards before the current one show a full pill and cards after it an empty one, so moving forward the card leaving goes out full and the one arriving comes in empty; moving back, the card leaving empties as it goes.
  Each wait is one linear animation rather than a per-frame update.
  The pill is hidden when there is only one slide and while VoiceOver is on, since the spotlight doesn't rotate then.
  With Settings > General > Appearance > Theme Mode set to Spotlight Only (the default, Apple TV only), Home's first screen sits on an opaque backdrop in the current slide's colour instead of the black canvas: nearly black at the bottom left, rising to a dim shade of the colour at the top right, with a matte finish.
  The colour is the artwork's main colour rather than a plain average, which mixes hues into a muddy grey: a small copy of the artwork is sorted into 24 hue bins weighted by how colourful each pixel is, the strongest run of three neighbouring bins (about 45 degrees of hue) wins and only its pixels are averaged, and artwork with little colour leans back towards its average so black and white images stay neutral.
  The backdrop keeps that colour saturated all the way into the dark corner, lifts hues that look dim at the same brightness (blue, red and purple) by up to 30% so they match bright ones, and keeps the top right a soft lift rather than a sheen.
  A fixed, faint grain tile sits over it to give the matte look and break up banding; it doesn't animate and fades with the colour.
  A slide with no saved tint has it worked out once, off the main thread, by the same small image load the focus outline's tint uses (the outline uses this colour too), and the backdrop keeps the previous colour until it is ready.
  Tints saved by earlier versions are worked out again.
  A slide with no artwork, or whose tint can't be worked out, fades the backdrop out to the black canvas rather than keeping the last slide's colour.
  A new slide's colour fades in over the old one across 1.6 seconds (at once with Reduce Motion), and only opacity animates.
  The backdrop is part of the scrolling page: it is solid for the first 1,100 points and fades out over the next 520, which are off screen until Home scrolls, so the black canvas returns without an edge.
  Slide changes update only the backdrop, not the Home feed.
  Theme Mode is the first row in the Appearance group, above [Spotlight Layout](#spotlight-layout) and [Detail Pages](#centre-stage), and opens an Off, Spotlight Only and Adaptive menu.
  The pane explains the selected mode and the footer says it applies to every profile on this Apple TV.
  It replaced an On and Off Spotlight Gradient row, and anyone who had that off starts on Off.
  Off shows the black canvas and looks up no backdrop colour, though the focus outline's tint is still prepared for each slide; Adaptive is described below.
  A Home without a spotlight has no backdrop.
  The positions and sizes in the rest of this item are for Original, the default; [Spotlight layout](#spotlight-layout) lists what Centre Stage changes.
  The logo, the metadata line and the overview sit on the left under the picture, all starting 100 points from the screen's left edge, the same as the detail pages' logo (their heading sits beside the poster), so the logo flies straight up when a title opens.
  The picture carries no darkening for them.
  The logo hangs over the picture's bottom edge and casts a soft shadow on the picture only, down and to the right by up to 38 points and never more than about a third of the logo's height, which puts it in front of the picture.
  The logo also keeps a faint close shadow of its own for definition, which its flying copy carries too.
  The focus outline has a soft gap where the logo or title crosses that edge, taking in the bottom-left corner, so no line shows through the letters.
  The logo fits within 680 by 225 points, and its transparent margins are trimmed when it loads, so logos with empty space in their image still sit right on the metadata line.
  The logo's box ends 60 points below the picture's bottom edge on every slide, and the details line and overview are stacked down from it.
  A movie's or series' metadata line is the detail pages' heading: its type, up to two genres and the content rating in an outlined badge, with no year, runtime or score (a series doesn't show its season count, which the spotlight doesn't have).
  The type is semibold in the brightest text level and the genres after it are medium in the quiet facts level; an episode's line is split the same way after the word Episode.
  The overview under it is in the Body level, a step brighter than those facts, as every synopsis on the detail pages is.
  It is set at the heading's own size, 29 points with a 22-point badge, so it reads from across a room.
  An episode's line shows Episode, its episode code, title and runtime, then its content rating, also at 29 points.
  If the server gives no runtime and the duration is missing or too large to express in minutes, the line leaves out the runtime.
  Either line sits in a slot 44 points tall and 900 points wide, the same for every slide, so two genres and a badge fit without shrinking.
  Under them, the item's overview is left-aligned, set at 28 points, 900 points wide and up to three lines.
  A slide with no logo shows its title instead, in up to two lines within the same 900 points.
  When the whole overview won't fit, the slide shows as many complete sentences as do, so a long overview ends at a full stop rather than mid-sentence.
  Only a first sentence too long for three lines on its own still ends in an ellipsis.
  An item without an overview shows none, and neither does an unwatched episode while [Hide on Home Too](playback/README.md) covers descriptions.
  While it covers images, that setting also swaps an episode's own still for the poster as soon as it is turned on, or shows no artwork when the poster is a still too, and it takes the title out of the episode's line when titles are hidden.
  Selecting a slide zooms its detail page out of that card, and Back zooms it back in; each carousel position is its own zoom source, so loop copies of a slide stay distinct.
  Over the zoom, the picture opens out to the full screen as its corners square off and its edge shadow clears, the logo flies from the card to the page's logo corner, and the page's text, poster and buttons fade in once the backdrop is in place; Back runs the same in reverse.
  These are copies drawn above the app (`TVSpotlightLogoFlight`): the move takes about half a second and the backdrop copy then fades out over a quarter of a second, so they're on screen for about 0.8 seconds.
  The logo's copy is put on screen, still, in the same update that hides the real logo, at both ends, so the logo never blinks.
  It casts no shadow of its own on the picture: the card's shadow of the logo stays on the picture under the picture's copy, so it fades out as that copy covers the card and back in as it uncovers it.
  Only the logo's close shadow travels with the copy, clearing on the way to the page, whose logo has none.
  They're moved by Core Animation so they keep pace with the system zoom while the page is being built, with the real card and page logos hidden while they're in the air.
  The tab bar fades out and back in with the transition.
  Other ways into a detail page, and Reduce Motion, keep the standard push.
  While the carousel slides, the logo travels 30% further than its picture, the details line 23% and the overview 17%, the logo's shadow 10%, and a picture that is off-centre is drawn up to 8% smaller, so the text reads as nearer than the pictures.
  Nothing is moved at rest, and Reduce Motion turns this off.
  On Apple TV the spotlight artwork keeps to the image's middle band, moved only as far as keeping the subject's top in view needs, so the zoom into the full-screen detail backdrop barely moves the image.
- With Theme Mode set to Adaptive (Apple TV only), one full-screen backdrop sits behind Home, Library and Calendar (Live stays black) in the colour of whatever last had focus, with the same shading and grain as Spotlight Only, whose Home backdrop is then off.
  While the Spotlight has focus it takes the slide's saved tint and follows the slides as they turn; a poster, a Continue Watching or Next Up card (also when they're combined into one row) or a collection takes the main colour of the artwork the card shows, a landscape card's series backdrop or thumbnail included.
  Studios & Networks tiles and the tab bar don't change it, so moving from the Spotlight to Studios & Networks keeps the Spotlight's colour.
  The backdrop sits outside the pages, so changing tabs keeps the last colour until something new takes focus, and cards on detail pages and Search don't change it.
  The focused card's ring takes the same colour, brightened so it stands off the backdrop, and a detail page's episode cards, cast photos and trailers keep the colour the page was opened in (see [Apple TV Focus](apple-tv-focus.md)).
  The pushed browsing pages are the exception: a row's See All page, a library page, a collection's page and a studio's or network's page each open already in the colour on show instead of fading in from the black canvas, and their posters drive the colour while they are the page on show.
  When Home shows and nothing has set a colour yet, such as just after Adaptive is turned on, it starts on the current slide's colour.
  Focus has to rest on a card for 200 ms before its colour is looked up, so moving quickly along a row does no colour work for the cards it passes; the look-up reads the bytes the card already downloaded, makes a 48-pixel thumbnail off the main thread, keeps nothing in the shared decoded-image cache, and is remembered for the session.
  Cards report focus with a plain call and only the backdrop observes the colour, so a focus move never rebuilds a page, row or card, and with Off or Spotlight Only the call returns before doing any work.
  A new colour fades in over the one on screen across 0.9 seconds (at once with Reduce Motion), and one that arrives mid-fade starts from the blend that's showing, so quick moves never snap.
  Only opacity animates.
  The colour is kept while the player is open and starts again from the black canvas for a new profile or sign-in.
- Each card's space is 960 points tall (its picture is the top 720, or 800 in Centre Stage) and 120 points narrower than the available viewport, with 60-point gaps that match the side margins, so no neighbouring card shows at rest.
  Server backdrops fill the card without stretching (for an episode, its series background when one is known, the same as Home's Continue Watching and Next Up cards; a card keeps the artwork it was built with, unless Hide on Home Too covers or uncovers its still), using the existing face/head, person and saliency detection to guide cropping.
  Wide framing can still trim the image, especially with multiple subjects; detection cannot guarantee perfect composition.
  There is no spotlight TMDB lookup or blurred neighbouring-image overlay.
  Configured TMDb access supports trailers and Emby IMDb-to-TMDb identity resolution; the spotlight makes no TMDb requests.
  The owner approved the sliding card design on Apple TV, and later the one-card-at-a-time layout, the countdown pill, Spotlight Only (first called Spotlight Gradient) and Adaptive in this form.
  The owner later approved the wide picture with the text under it, the recess shading and the depth effects, after trying them on an Apple TV.
  The owner accepted the native focus conversion on Apple TV at `00177cf`.
- Selecting a slide opens its page.
- Play/Pause starts what the title's poster would: it resumes a film or episode, or plays a series' next episode, and rotation holds until the player opens.
  An episode with a known series and season opens its series directly on that episode, the same as its Continue Watching card, so the page doesn't open the episode first and then swap to the series.
  While the series loads, its page shows the background the card was showing: the series background, or on Silo the one Vivid looked up.
  On Emby that's the episode's backdrop, which is the series background unless the episode has one of its own.
  An episode missing its series or season opens its own page.

- Moving Up from the first row to the eagerly mounted spotlight uses native directional focus and scrolling, without a forced focus handoff or manual scroll animation.
  Explicit focus requests remain for tab-bar entry and detail returns.
  While a spotlight exists, the first row does not keep a high-priority default-focus preference.
  Remembered horizontal card selections do not invalidate the whole Home feed.
  The owner reported smoother navigation after the native `.card` conversion and accepted the resulting Home behaviour on Apple TV.

### Spotlight layout

Settings > General > Appearance > Spotlight Layout chooses where a slide's logo, metadata line and overview sit: Original, the default, or Centre Stage.
Centre Stage puts all three in the middle of the screen and makes the picture taller, so the whole logo sits on it and the blur starts just above the metadata line.
The choice is saved on the Apple TV under `vivid.tv.spotlightStyle` and applies to every profile on it.
The small television in Settings shows the chosen layout.
iPhone and iPad don't have the setting.

- Centre Stage's picture is 1,800 by 800 points; Original's is 1,800 by 720.
  The card, the shading around it, the focus pull and the countdown pill all take the height from `TVSpotlightStyle.pictureHeight`, so they line up in both.
- The carousel, the focus pull's timing and the metadata line's contents are the same in both.
- The logo keeps the same box and height, 20 points above the picture's bottom edge, and is centred by its lettering as on the [Centre Stage](#centre-stage) detail page.
- The logo's shadow on the picture falls straight down by up to 11 points instead of down and to the right, so it is even on both sides.
- The overview is that page's synopsis: as many whole sentences as fit two lines, at 30 points, with the lines set to about the same length.
- The focus outline runs all the way round the picture, as no logo crosses it.
- The metadata line and overview sit 16 points lower, clear of the picture.
- As Home leaves for the rows the text grows from the middle of the screen instead of from the left.
- The setting is separate from Detail Pages, and the logo flies between either Spotlight layout and either detail page.
  With either one on Centre Stage, the page's text clears in the first 0.1 seconds of the way back, before Home's text shows.

## Studios & Networks

- Home pins a Studios & Networks row directly under the spotlight, without a heading.
  With the spotlight turned off, the row tops Home and takes focus first.
  Six logo tiles span the spotlight card's width with 30-point gaps, and the row scrolls sideways to the rest, up to 20. Every tile is built up front, so focus can return to one scrolled out of view.
  Tile size is fixed.
  Without a signed-in account and profile, or when no brand has enough matches, the row is absent and the spotlight hands focus straight to the first row as before.
- Down from the spotlight lands on the row, returning to the last tile used; Up, Down and swipes out of the row use native focus, as between other Home rows: Down lands on the card below in the first media row and Up returns to the spotlight.
  With the spotlight turned off, Up from the row returns to the top menu.
  When Home has nothing at all to show, [focus rests in the top menu](apple-tv-focus.md#current-tab-and-settings-ownership).
  Returning from a brand page puts focus back on the tile that opened it.
  An earlier manual Down handler raced native focus on Siri Remote swipes and pulled focus to the remembered Continue Watching card, so the row no longer claims focus for vertical moves.
  It is not a Home section: it is excluded from the 12-row limit, the Home Sections editor, Spotlight sources and Top Shelf.
- The catalogue covers Netflix, HBO, Apple TV, Disney+, Prime Video, Hulu, Peacock, Paramount+, Stan, BritBox, AMC, FX, Crunchyroll, Hallmark, Pixar, Marvel Studios, A24, Lucasfilm, DreamWorks, Studio Ghibli, Sony Pictures, Warner Bros., Universal, Walt Disney Pictures, DC and 20th Century Studios.
  TMDb supplies each logo, shown as a white silhouette; the lettering of Marvel's block and the Warner Bros. and DC shields is knocked out, the near-square shields and the 20th Century Studios logo may use a little more of the tile's height so they don't look smaller than the wide wordmarks, and Apple TV uses a wordmark in the system typeface because its TMDb logo carries the Apple mark.
  The wordmark is drawn once and scaled like the logos, so its letter spacing is the same on every tile size.
  Sony Pictures' one-line logo is redrawn from the full-size TMDb image with SONY stacked above PICTURES (scaled to the same width) beside its emblem, so it reads at tile size; if the logo ever stops splitting into an emblem and two words, it's shown unchanged.
  Saved results that predate a newly added brand are matched again on the next load instead of waiting for the daily refresh.
- Each brand reads up to 100 popular series and movies from TMDb discover, and a network reads 200 films.
  TMDb's weekly trending lists are read whole, about 10,000 series and 10,000 movies, once for every brand: a smaller brand's titles sit far down them.
  The relay answers them in 20 blocks of 500 titles each, cut down to what matching needs, four at a time.
  A list counts only when every block arrives, as a gap would move later titles up; otherwise each brand keeps its trending titles from the last refresh, and Vivid reads only the trending lists again when Home or a brand page next loads an hour or more later (at most once an hour after that) and matches them with the saved library, instead of waiting a day for a full refresh.
  Series come from the network or company, studio films from the company, and network films from the US streaming lists, which are the most complete.
  Stan only streams in Australia, so its films come from the Australian list.
  BritBox mostly streams BBC and ITV series, and TMDb credits it with only a handful of its own, so its series come from its streaming list as well, and so do Crunchyroll's, as TMDb credits it with only a handful of the anime it streams.
  A service with several plans counts all of them (Peacock Premium and Premium Plus; Paramount+ Essential and Premium), BritBox and AMC+ count their Amazon, Apple TV and Roku channels where TMDb lists them, Crunchyroll and Hallmark+ count their other channels TMDb lists, and AMC also counts its own app.
  Hallmark's series come from Hallmark Channel and its films from Hallmark+.
  Sony includes its Columbia Pictures, Sony Pictures Animation and TriStar labels, Walt Disney Pictures includes Walt Disney Animation Studios, DreamWorks includes DreamWorks Pictures, Warner Bros. includes Warner Bros. Animation and Warner Bros. Television, DC includes DC Films and DC Entertainment, and 20th Century Studios includes 20th Century Fox.
  Only titles in the library are kept, matched by TMDb ID when the server lists one and otherwise by exact title and year; Silo list results don't currently include TMDb IDs.
  A brand needs six matches to appear.
- All in Your Library has no cap.
  It holds every library title the server tags with the brand, plus every TMDb match the server doesn't tag, and the match counts and automatic picks count the same titles.
  Silo sends each title's networks and studios with the library list, and Emby and Jellyfin keep a series' network with its studios, so a network counts both and a studio counts studios only.
  Each brand has a fixed list of names, matched whole and ignoring case, accents and spaces around them, so Disney Channel never counts as Disney+.
  The list is TMDb's names for the brand's networks or companies, plus older names a server may still use, such as Apple TV+, Lucasfilm Ltd., DC Comics and Paramount+ with Showtime.
  HBO also counts HBO Max and Max, FX counts FXX, DreamWorks counts DreamWorks Pictures and its television arms as well as DreamWorks Animation, and Warner Bros. counts every name that starts with Warner Bros., such as its Animation, Television and regional studios.
  BritBox also counts the BBC and ITV channels, because servers tag its series with the channel that first showed them; BBC America doesn't count.
  Hallmark counts Hallmark, Hallmark Channel, its Mystery (formerly Movies & Mysteries), Drama and Family channels, Hallmark+ (formerly Hallmark Movies Now) and Hallmark Media, which makes its originals.
  Servers rarely tag films with a streaming service, so most of a network's films come from its TMDb streaming list, which is why that list is read 10 pages deep instead of five.
  A film the server does tag with the network's name, as a network or as a studio, counts as well.
  A series a network only streams still isn't included when TMDb and the server credit it to another channel.
- A brand page shows the logo, then Popular TV Shows and Popular Movies (up to 20 each, at the Home poster size), then the All in Your Library grid.
  A filter menu at the end of the grid's heading row shows All, Movies or TV Shows (offered when the brand has both), and has Sort and Genre submenus.
  Sort offers Title, Date Added, Release Date, Year and Runtime, plus Resolution on Silo.
  It starts with the newest additions first.
  Choosing the current key again reverses the order, and the key shows its direction as in the library's Sort menu.
  Genre narrows to one genre.
  The button shows the type and any genre, and is highlighted while either narrows the grid.
  Titles without a value for the sort go last in either order, and changing the type drops a genre none of its titles have, so the grid never empties.
  The choice lasts while the page is open.
  The menu is native, in the library pill style, and its heading row is a focus section, so Down from any rail card lands on the filter and Down again reaches the grid.
  The rails use the same reusable collection row as Home.
  The grid's first row is built up front so Down from the filter always reaches it; the rest is the grid Library's lists and library pages use, which builds rows as they near the screen, prefetches nearby artwork and redraws only the row that changes.
  The page only redraws when that brand's own rows change, not while other brands load or refresh, and the daily library read and TMDb matching run off the main thread.
  Both rows lead with the brand's titles in this week's TMDb trending list, in trending order, and fill the rest from its popular titles: network rows from titles with episodes aired or a release in the past 12 months, falling back to all-time popular when fewer than six match, and studio rows from their all-time most popular, because studios release few films a year.
  TMDb's trending list is one worldwide list with no network, studio or region filter, so a trending title counts for a brand when it's one of the brand's library titles (anything All in Your Library lists, or a title from its past-12-months list).
  Some brands have fewer than 20 library titles trending anywhere in a given week, such as A24's series or Studio Ghibli, and their rows fill up from popular.
  The rows leave out talk shows (TMDb's Talk genre) and anime (Japanese animation, by original language or country of origin), except on Crunchyroll and Studio Ghibli; All in Your Library still lists them.
  Rows with fewer than six matches are hidden.
- Settings > Home > Studios & Networks has a Show on Home toggle, a live preview and pick grids with match counts.
  Hold Select on a preview tile to pick it up.
  It keeps the normal card focus look while every preview tile wobbles and the others dim slightly, and focus stays on it, so left and right move it and centre places it.
  Press Play/Pause to remove it instead; Menu leaves arrange mode.
  The wobble honours Reduce Motion.
  Six to 20 brands can be picked.
  While Show on Home is on and fewer than the required number are chosen (six, or every brand that matches when fewer than six do), Menu shows an alert saying how many more to choose (or to turn off Show on Home) instead of leaving, as iPhone and iPad hide Back until then; with enough chosen, Menu leaves the page.
  The preview shows six at a time and scrolls sideways, keeping a picked-up tile in view as it moves.
  Tiles that can't be picked (20 are already chosen, or a brand has fewer than six matches) are dimmed but still take focus and do nothing when selected, so every pick grid stays reachable even when none of its brands can be chosen.
  The pick grids aren't lazy, so Down from the networks always reaches the studio tiles instead of skipping to Reset to Automatic, and each row aligns at the top.
  Picks default to the 20 brands with the most matches; a chosen set is kept as chosen, topped up only when it drops below six, saved per server and profile and synced through the encrypted private iCloud vault.
- The first load starts while Vivid prepares Home, and TMDb's lists download while the library is read, with up to 12 TMDb requests in flight plus four trending blocks.
  Movies and series are read side by side.
  For each, the first page gives its size and the rest load four pages at a time, so up to eight library requests run at once; a server that sends smaller pages than asked, or no total, has that type read one page at a time.
  After a sign-in or profile setup, Home waits up to two minutes for it, so the row is there when Home first appears; a failure never holds Home.
  Switching to a saved profile doesn't wait.
  Results and the library index are cached on disk per server and profile.
  Home shows the saved row instantly and refreshes in the background once a day, keeping the saved row while it works.
  An app left open gets the daily refresh too: results more than a day old are refreshed when Home or a brand page appears, and after a refresh that fails, a visit at least three hours later tries again, so a library read that keeps failing late doesn't write most of the library to disk again every few minutes.
  Watched ticks on brand pages come from that saved data, so they can lag by up to a day.
  When Home or a brand page opens with less than 15 minutes left on a signed Silo poster, Vivid can read the library pages again for artwork without matching against TMDb or rewriting the index.
  It keeps poster and backdrop links separately from the index for saved rows, brand grids, Search and collection rows.
  A new signed poster or backdrop replaces both links for that title.
  Unsigned or missing links replace the pair only when the old poster or backdrop was signed or the saved row remembers that it was.
  This lets a row follow later changes and removals after Silo stops signing a title's artwork, without changing titles whose artwork was always unsigned.
  Rows kept after a failed match retain that history, as do titles carried over when a trending list fails.
  When the same title turns up twice, the later links count.
  Vivid sets the next expiry from signed posters in this read, then carries over links for missed titles from the previous refresh of the same index.
  Neither backdrops nor missed posters bring the next refresh forward or trigger the longer cooldown.

  Vivid saves a separate file when it has links for 1 to 5,000 titles, counting entries with missing artwork and titles carried over.
  With more, the full set lives only in memory, though the saved rows can still hold refreshed links.
  Vivid restores the file only for the matching index and discards it when a new index replaces that one.
  Vivid discards an incomplete poster refresh or one interrupted by a profile switch or a replacement index.
  Changes to library membership and server tags wait for the daily library read.
  The daily refresh doesn't reuse a library index saved before server tags were read, but it does reuse one from the last day whose posters have lapsed, and a poster refresh then fetches their links.
  When the saved posters have expired or are about to by the daily refresh, they take the fresh library read's links as soon as it finishes, before TMDb is matched, so they don't stay blurred if matching is slow or fails.
  Starting a poster refresh or a new library read records the attempt, so a failure keeps the current links and normally waits at least 15 minutes before another poster refresh.
  If a completed poster refresh still has a signed poster with less than 15 minutes left, the cooldown becomes three hours.
  Failures keep that longer cooldown until a poster refresh returns no posters near expiry or a new library read succeeds.
  That longer cooldown survives a relaunch even if Vivid couldn't save the links.
  An empty set of links keeps its cooldown too.
  For any other successful refresh with entries, the cooldown survives only if Vivid saved the separate file.
  Without it, Vivid checks the saved rows and index for expiring posters again on launch.
  Results matched by an earlier version are matched again on the next load, keeping the saved row while it works.
  Emby and Jellyfin poster URLs don't expire, so they skip the poster refresh.
  Removing the saved profile invalidates pending poster refresh writes before deleting the cached rows, artwork links, complete and unfinished indexes, partial files and load record.
  For each server and profile, the same lock protects deletion, saving the link file and creating and publishing the poster refresh's results file.
  A refresh still encoding its files cannot put them back after deletion or remove a later refresh's links.
  The first load reads the whole library once, which can take a minute or two on a large library (Home stops waiting for it after two minutes); the settings page shows live progress and asks to keep Vivid open.
  Vivid builds a separate SQLite database on the device, adding each page with its progress so the whole library needn't fit in memory.
  A simulated read of about 250,000 titles kept the app under 200 MB.
  After each successful page, Vivid commits the batch if at least 30 seconds have passed since it began and it has added at least a quarter as many titles as were already committed.
  At ten minutes the next successful page commits the batch regardless of growth.
  Duplicate titles and rolled-back pages add nothing to that count.
  Closing the database tries to commit the remaining pages, including after a failed read.
  An abrupt stop can lose the open batch.
  A compatible read restarted within an hour of its original start resumes from the last commit.
  Search, brand pages and collection rows keep the previous index until both movies and series are complete and the final commit succeeds.
  Titles arrive in title order, so frequent commits can rewrite the same index pages and their journal copies many times.
  SQLite keeps each page's savepoint copies in memory.
  In an earlier simulation with 150,000 titles and a database of about 320 MB, batching commits and keeping those copies in memory reduced writes from about 1 GB to about 440 MB.
  The read and the TMDb matching wait while the player is open and carry on when it closes.
  The saved results keep each brand's All in Your Library as title IDs; a brand page reads its titles from the database when it opens.
  Results are written to disk a brand at a time.
  Updating from a version that kept the library as JSON keeps the saved row on Home while the first load runs (unless its saved results are over 24 MB; if the app closes while they are read, they are dropped rather than read again), then removes the old files.
  If the new file can't be saved, the old results stay for the next launch to try again.
  If the system clears the database but not the results, the library is read again, at most every 15 minutes.
  If Vivid crashes or is closed while open during two loads in a row, as tvOS does when a very large library uses too much memory, Studios & Networks stops loading on its own so Vivid can still open.
  A saved row stays on Home; with no saved row, the settings page shows the load failed with Try Again, which starts it again.
  An app update also starts it again, and so does a day passing since the last one was cut short; if that one is cut short too, loads stop again.
  Only the process that was running the load counts, and a load cut short while Vivid is in the background (closed by the system or crashed there), or while the player is open (when the load is waiting), doesn't count.
  A poster refresh counts when it's cut short, but one that finishes doesn't clear the count, because it doesn't show that a library read can finish.
- Search uses the saved library index too, matching titles on the device with typos, spacing and punctuation allowed, so the library is read even when Show on Home is off.
  Titles brand matching can't key, with neither a TMDb ID nor a year or whose keys another title already holds (such as a second copy of a film), are kept in it for Search.
  See [Search matching](server-connections.md#library-index).

Home applies the shared 12-section limit to Jellyfin as well as the other providers.
Silo, Emby and Jellyfin each offer their own Combine Continue Watching and Next Up option; it's on and locked when the server already shows Next Up in Continue Watching (Silo's profile setting, or an older Emby Home layout).
When enabled, Spotlight’s Continue Watching choice includes both sources, interleaved within the ten-item limit; the Home row retains resume ordering and removes duplicate Next Up items.

## Collections row

- Home pins a Collections row below the last server row.
  Whenever it shows, it is the bottom row, and it sits outside the 12-row limit.
  It holds up to 20 collections as posters at Home's Large size with the Home caption setting (the second line is the collection's title count), and selecting one opens the collection's page.
  Down from the last server row and Up back are native, and returning from a collection's page puts focus back on the card that opened it.
  The row reserves the same height as a poster row and uses the same nearby-row artwork window.
  It only appears on Home, and it is absent when Show on Home is off, nothing is chosen or the server has no collections.
  It also needs something else on Home: with every Home row hidden and no Spotlight, Home shows its empty state without it.
- The list is the server's own collections (what Library's Collections shows with Source set to Server) plus, on Silo, the profile's own personal collections (what Source set to Mine shows).
  Emby and Jellyfin return every box set in one request; Silo is read from each movie, series and mixed library, and a collection that appears in more than one library is shown once.
  The profile's own collections are read from its collections list; other profiles' shared collections are left out.
  A library the profile can't see (Silo answers it with Library not found) counts as having no collections.
  The list is cached per server and profile, so Home shows the row straight away.
  Saves, reads and deletions of that cache run in order, and removing an account deletes its cached list, so a save still under way can't bring it back.
  Home reads it again when it is 30 minutes old or a signed Silo poster is within 15 minutes of expiring, and pulling to refresh on iPhone and iPad or opening the settings page reads it at once.
  After a failed read it waits 5 minutes before another visit tries again, so a slow server isn't asked on every visit; pulling to refresh and the settings page still read at once.
  If the server turns down one of the list's posters (403, 404 or 410, as when a signed link has expired or the poster was replaced), Vivid reads the list again by itself, as pulling to refresh does, so the posters get new links instead of staying blurred.
  That happens at most once every 5 minutes, however many posters fail at once, and not for a link the last such read brought back unchanged.
  A read already under way counts as that read; if it fails, Vivid reads the list again, and if that fails too, the next refused poster after 5 minutes tries again.
  A timeout or rate limit doesn't count.
  If one Silo library or the personal list fails to load, the others still show, with the previous list's collections from what failed kept.
  That partial list isn't cached or treated as fresh, so the next Home visit reads the server again, and editing choices meanwhile keeps the ones from that library.
  Collections removed from the server drop out of the row.
- Settings > Home > Collections has a Show on Home toggle, a live preview of the chosen posters, the collections A to Z, skipping a leading The, A or An, in carousels of 20 (on Silo, the profile's own collections come first, then the server's, each A to Z), and Reset to Automatic.
  Select a poster in a carousel to add it to the row or remove it; up to 20 can be chosen, and once 20 are chosen the others dim and do nothing.
  Hold Select on a preview poster to pick it up: every preview poster wobbles, left and right move it, centre drops it and Play/Pause removes it; Menu leaves arrange mode.
  The wobble honours Reduce Motion.
  The carousels show posters only; VoiceOver reads each name.
  They are built up front so Down always reaches the next carousel and then Reset, and each builds the posters near the screen as it scrolls.
  Posters load for the carousels around focus and stay loaded once shown, so scrolling back never blanks a row.
  Automatic shows the 20 server collections with the most titles, ties A to Z skipping a leading The, A or An, with Silo's smart collections (which have no count) last.
  The profile's own collections only show when chosen.
  Choices are saved per server and profile and synced through the encrypted private iCloud vault.
- On Emby servers before 4.10.0.4, the user's Emby Home settings can also add Emby's own Collections row, so two rows with that name can appear.
  Vivid doesn't hide the server's row.

## Device metadata cache

Settings → Home → Home Cache lists Spotlight and the enabled Home rows, including Continue Watching.
Each entry has a separate clear-cache button.
Only enabled Home rows are retained, capped at twenty items per row; the spotlight is capped at ten.
Disabling a row or receiving refreshed content removes obsolete entries and artwork references.
Each Home load also saves up to 40 small poster copies for Who's watching, from the enabled rows other than Continue Watching, In Progress and Next Up; a profile with a PIN saves none (see [App Design](app-design.md)).

`TVHomeMetadataCache` stores versioned snapshots in the Apple TV cache directory, isolated by server and viewing profile.
A snapshot saved in another language isn't used, because it holds row titles Vivid named itself.
Cached rows, libraries and spotlight details hydrate the existing response cache before network refresh.
A hidden row that feeds the spotlight is rebuilt from its saved slides on Silo, Emby and Jellyfin, for the spotlight only.
Turning a row back on, on this device or through iCloud, saves the copy Home already has, so the row and a spotlight it feeds are still there on the next launch if the server can't be reached before then.
Artwork uses the local `VividImagePipeline` cache with bounded prefetching.
These are disposable caches: tvOS may reclaim them, and clearing them does not remove server media or watched history.

On iPhone, iPad and Apple TV, repeated artwork lookups reuse the last calculated server/account/profile cache key without changing its on-disk format.
Home snapshot saves combine queued updates for the same account; writes already running finish normally, and reads and account deletion preserve queue ordering.
No debounce delay is added, and in-memory Home updates remain immediate.
These changes reduce redundant work; app performance and playback still require device verification.

Cold launch and profile/login preparation read and decode the Home snapshot asynchronously on its serial I/O queue before routing to Home.
First paint still hydrates from memory and does not wait for fresh server content.
Concurrent preparation shares one read; an intervening activation, clear, deletion or profile change invalidates that result.
Direct callers outside these preparation paths retain the synchronous fallback so cached first paint remains available.
The snapshot format, size cap and Settings clear/save controls are unchanged.

On iPhone, iPad and Apple TV, display, crop, palette and disk warming can share an artwork transfer within the same server, account and profile.
The full URL must match unless the links differ only in a recognised signature or the fragment of a recognised signed link.
Those signed links share a disk entry too, while each decode still uses the full URL, size and image options.
If the server rejects another signature or forbids reuse, a waiting request can retry with its own link, as [Server connections](server-connections.md) describes.
Cancelling one consumer leaves the others running.
Cancelling the last consumer or clearing its account cancels the transfer.

Home uses a vertical `VStack` of reserved-height `VividCollectionMediaRow` rails with the full metadata cache, expanded artwork cache and nearby-row warming.
Feeds with six or fewer media rows use CollectionHStack, and longer feeds use native horizontal collections.
Row dimensions follow Home Sections visibility and the caption setting; Home posters are always Large.
A Home poster is 220 by 330 points, and a landscape card (Continue Watching, Next Up, episode rows and library cards) is 400 by 222 points.
The episode rail on season pages and the older movie layout uses 400 by 225 point stills, the size of the series page's episode shelf.
The 12-row limit excludes Spotlight; empty enabled rows reserve a slot.
Row focus updates are isolated from the feed.
The owner accepted the cleanup and native card effects on Apple TV.

The tvOS discovery Home raises the decoded artwork cache budget to 320 MiB on Apple TVs with more than 3.5 GB physical memory, or 192 MiB on smaller models, with a 600-image count limit.
It warms one screenful of exact display-sized artwork for the focused row, the next three rows and the preceding row, each starting around that row's remembered card, using two concurrent requests.
It restores the normal cache budget and cancels queued warming when Home disappears, the app leaves the foreground or a memory warning arrives.
Existing memory-pressure and playback cache clearing remain.
These are cache budgets, not measured app memory or strict process limits.
Metadata and disk caching remain separate; layout and drawing still occur.
The owner reported smoother navigation, but peak memory and a controlled performance comparison have not been measured for the final source.

Home hydrates its snapshot immediately, then follows the [Home refresh policy](server-connections.md#home-refresh).
While Home is visible and active, Emby and Jellyfin refresh five minutes after the last successful refresh and Silo thirty minutes after, which keeps Silo's signed artwork links valid.
Final playback-progress writes and watched-state changes also request updates.
Hidden requests wait until return, and stale responses cannot replace newer state.
Continue Watching advances or disappears once the server response reflects the change.
Cached startup is intended to reduce waiting, but no before/after device benchmark is recorded for this revision.

## Tabs and catalogue pages

The tab bar hangs from the top edge of the screen like a notch and contains Search, Home, Library, Live, Calendar and the profile/settings avatar as available.
Library replaces the earlier Movies, Series and For You tabs.
It is always shown and can't be hidden, because it is the only way to the libraries and the personal lists.
Calendar has its own show/hide eye in Settings > General > Customise Tab Bar, outside the reorderable destinations, and when shown always sits just after Library, or after Live when that's on too.
It shares the profile setting with the iPhone and iPad Calendar tab.
Live is turned on and off in Settings > Live instead, is off until then, shares its setting with iPhone and iPad in the same way, and sits between Library and Calendar.
Its symbol is Apple's broadcast one, a dot with waves on both sides (`dot.radiowaves.left.and.right`), the same as on iPhone and iPad.
While Live is on, collection, series, studio and cast cards offer Add to Live when pressed and held; see [Add to Live](app-design.md#add-to-live).
Dividers separate Search and Profile.
While focus is below the bar it closes to Search, the selected tab's symbol in the highlight and the avatar.
Once the bar has focus the other tabs come back as their symbols, the same ones as on iPhone and iPad.
For the first quarter of a second they, Search and the avatar are drawn but can't take focus, so entering the bar always lands on the selected tab (see [Apple TV Focus](apple-tv-focus.md)).
A tab shows its name only while it has focus, so opening and closing the bar change its width and nothing else.
Search opens from its magnifying glass to "Search" while it has focus, and the avatar gives way to "Settings", both inside the shared highlight.
One white highlight glides from tab to tab, the symbol fades out before the name fades in, and the whole bar follows focus on one spring animation (none with Reduce Motion).
Choosing a different tab closes the bar around it over 0.16 seconds and opens the page 0.19 seconds after the press, so the close doesn't stutter while the page is built; with Reduce Motion the page opens at once.
VoiceOver reads every tab's name.
Focusing a tab gives that individual control a lift.
The avatar opens Settings directly, and holding Select on it opens Who's watching when more than one profile is saved.
Root pages have no separate Vivid logo in the top-left corner.
The notch is dark glass with sides that flare out slightly where they meet the top edge, rounded bottom corners and a thin white outline along its sides and bottom that fades out into the top edge, so the notch grows out of the edge.
The selected or focused pill is a white outline with a faint fill rather than a solid white pill, and that one highlight glides between Search, the tabs and the avatar.
When Home, Library or Calendar is scrolled more than about 60 points from its top and the bar has no focus, the notch tucks down to just the current tab's symbol, slightly dimmed, keeping the faint selected fill but not the white focus outline, so it covers less of the page.
It opens again at the top of the page or when it takes focus, for example on Menu.
On Library, moving focus from the library row to the sub-tabs scrolls the page about 65 points, because the Libraries heading puts the sub-tabs that much further down, so the notch tucks as soon as focus leaves the library row; moving back up to the row returns the page to its top and opens it again.
Home's spotlight, Library's Libraries heading and row of libraries, and Calendar's sub-tabs sit just under the notch (`VividTheme.Skyline.barTopInset` is 0).
On Home the gap between the notch and the spotlight is about 30 points, and the gaps between the spotlight and Studios & Networks and below Studios & Networks are 30 points.

Library opens on a row of library cards: every movie, series and mixed library, each once, as landscape cards the size of Home's Continue Watching cards.
The row has a Libraries heading above it, set like a Home row's title (36 points, semibold, at the row's leading edge) and read by VoiceOver as a heading; it shows only while the row does.
Each card shows the library's own image, with the library's name underneath as the server gives it, with nothing shortened.
A library the server has no image for shows a collage of its own posters instead: four tall strips standing side by side, leaning 12 degrees so the joins run diagonally across the card.
The four are a random pick from the library's 40 most recently added titles, made once per library each time the app starts, from one small catalogue request.
A request that fails is made again the next time the card appears; one that succeeds is not repeated, even when it found no posters.
Until the posters arrive, and when none of those 40 titles has one, the card shows the library's symbol on a plain tile.
Below the row are the Watchlist, Favourites and Collections sub-tabs the For You tab used to hold, followed on Emby and Jellyfin by Playlists.
Selecting a library pushes a page with the library's name, the same native Sort, Filter and A–Z menus and the poster grid the Movies and Series pages had, now seven columns across, without the old category dropdowns or mixed Recommended/Browse landing page.
A mixed library such as Sports is one card, and its page shows movies and series together; it used to appear under both Movies and Series, filtered by type.
Movie and series libraries still ask the server for their own type; classification depends on the server's metadata.
A mixed library asks for every type, and its Filter menu adds a Type choice to narrow it to movies or series.
The library each Movies and Series page used to remember is no longer kept.

Holding Select on a library card opens the arrange grid over the page: every library at once in rows of five, each rocking gently (0.6 degrees each way, about three times a second, and not at all with Reduce Motion).
Select picks a card up, any direction moves it and Select drops it.
Left and Right move it one place, running on to the next or previous row at a row's end; Up and Down move it a whole row, and Down from the row above a short last row goes to the end.
The libraries in between close up behind it.
A hint at the top says what Select and Back do, and changes while a card is picked up.
There is no save button: each move saves as it happens, and Back closes the grid.
Each move starts from the saved order, not from the grid as it was last drawn, so presses made faster than it redraws each count.
In the grid a library still on its plain tile also has its name on the tile.
The row itself never rearranges in place: on a row longer than the screen, following a moving card meant scrolling the whole row, which a tester with identical plain tiles saw as the card going the wrong way.
Library cards draw their own focus: they grow and lift on a shadow with no system card platter, and a picked-up card grows a little more.
The other media cards keep the native card style.
The row's order is saved per server and profile and syncs through iCloud with the profile's other synced preferences, the same way as Home sections, so rearranging on one device rearranges the others, iPhone and iPad included.
Other devices pick it up on their next launch or when the app returns to the foreground, not live, and the last change wins.
A library added later appears at the end of the row.

Opening a library paints its saved first page straight away, then fetches that page again once and swaps the new one in behind the posters already showing.
The saved page is kept in memory until the app quits or the profile changes, and later pages are fenced to the time the first page loaded, so without this refetch a newly added title stayed hidden everywhere in the grid until the sort changed or the app restarted.
Coming back from a title or returning to Vivid with a grid on screen doesn't refetch, and once the grid has loaded past its first page it is left as it is, so your place in the list is kept; opening the library again, changing the sort or filter, or choosing a letter loads it fresh.
A watched, Favourites or Watchlist change made on a title's page, and a title finished in the player, is marked on its poster in place instead.
If a later page fails, the posters stay in place and Try Again below the grid requests the same page.
The spinner replaces Try Again during the request, and a sort or filter change starts a fresh grid without the old retry.

Sort, Filter and A–Z use native tvOS menus.
A–Z is available whatever the sort; choosing a letter switches that library to Title A to Z, as on iPhone and iPad.
Changing the sort keeps the selected letter, and choosing All clears the letter and restores Title A to Z.
On a library page, **Save to Home** stays available while filter options load.
The Filter menu shows the options when ready or **Retry filters** if loading fails.
The menu owns focus while presented and restores it to its trigger on dismissal.
Up and Down between this control row and the grid use native focus, so Siri Remote swipes and clicks behave the same: Down from the row lands on the poster below, and entering the row returns to the last control used.
A pushed library page has no top menu above it, so it needs no boundary handler, and Menu goes back to Library.
An earlier version disabled the grid and sub-tabs while the row had focus and moved focus manually on clicks, which left swipes stuck on the row.

Below its library row, Library has Watchlist, Favourites, Collections and, on Emby and Jellyfin, Playlists sub-tabs, with no Sort control.
Each sub-tab has an independent native A–Z menu; choosing All restores the unfiltered list.
Collections has A–Z too: a name is filed by the same sort key that orders the grid, so a leading The, A or An is ignored, and "#" takes names that don't start with A to Z.
Watchlist and Favourites also have a native Filter menu left of A–Z (Show, Original Language and Anime, and Unwatched on Watchlist), and Silo Collections has one in the same place (Source; Emby and Jellyfin have none), as described in [App Design](app-design.md).
Each sub-tab keeps its own filter and shows "Filter · n" when filters are on.
Coming back from a title refreshes Watchlist, Favourites, a collection or a playlist as far as you had scrolled, behind the posters already showing, so you keep your place (see [Watchlist and Favourites](server-connections.md#watchlist-and-favourites)).
Holding a poster on Watchlist or Favourites and removing it from that list takes it out of the grid once the server has saved the change.
If a later page of Watchlist, Favourites, a collection or a playlist fails, the posters stay and Try Again below the grid asks for that page, as on a library page; moving through the posters doesn't ask again until it's pressed.
A collection or playlist the server says isn't there or isn't allowed clears instead and shows the error.
When Watchlist or Favourites has nothing to show and a filter or an A–Z letter is chosen, it says "No titles match these filters"; with neither, it says "Your watchlist is empty" or "Your favourites are empty".
Playlists, only on Emby and Jellyfin, shows the server's video playlists on the Collections cards in one Playlists group, A to Z, skipping a leading The, A or An, with A–Z and no Filter; audio playlists are left out.
Selecting one opens the collection page with the playlist's titles in its own order.
Play sits at the end of the count line above a collection's or playlist's titles; the first poster still takes focus when the page opens.
Empty, it says "No playlists yet", or "No playlists match these filters" with a letter chosen.
Silo has no video playlists, so it has no Playlists sub-tab, and an Apple TV left on Playlists from an Emby or Jellyfin account goes back to Watchlist.
Entering Library lands on the library row, on the library that last had focus or else the first; coming back from a library page leaves focus where the navigation stack restores it.
Up from the sub-tabs, Filter or A–Z (whichever the sub-tab has) moves to the library row natively, and Up from the library row hands off to the top menu.
With no libraries to show, entry lands on the current sub-tab and Up from the sub-tab row hands off to the top menu instead.
Up and Down between the sub-tab row and the posters use native focus, landing on the poster below and returning to the current sub-tab; only Up to the top menu is a boundary handler.
The sub-tabs and the Sort, Filter and A–Z pills, here and on Calendar, library pages and Studios & Networks, share one height and the top bar's dark glass with its outline; focus is the bar's white outline rather than a white fill.
A manual Down claim used to race native focus and made the grid jump to its first poster.
Collections combines movie and series collections, and on Silo adds this profile's own collections to User Collections, which comes first, above the server's Collections.
It paints cached per-library sections immediately, refreshes source libraries together and publishes each response as it arrives instead of waiting for the slowest library.
The library list is the account's, so it can include libraries the profile hides or isn't allowed; Silo answers those with Library not found, and they count as empty.
A library that fails to load leaves the others on screen, and the page only shows an error when nothing loads.
Posters load for the rows around the cards on screen; a card the lazy grid drops counts as off screen, so the window follows the scroll instead of staying on rows already passed.
When no card counts as on screen, as after returning from a collection, the window follows the remembered focus.
Catalogue grids use seven posters across, each about 217 by 326 points, with deliberate space above the first row for focus enlargement.

Calendar is laid out like Library's lists, with Upcoming and Trending sub-tabs and a Calendar pill on the right where Library keeps Filter and A–Z.
Upcoming shows the same episodes as on iPhone and iPad (see [App Design](app-design.md)), as cards grouped by day, three across; choosing one opens the series.
Trending has the All, Movies and Series filters iPhone and iPad have, in a row under the sub-tabs, with the Filter pill for country, genre and anime at the row's right end and a line under the row saying what it hides or keeps (see [App design](app-design.md)).
All shows Popular Series and Popular Movies rails of titles that came out in the past year, without badges, then rails of series and movies coming soon with local date badges; Movies and Series each show one grid, seven across, the popular titles first and then the ones coming.
An empty Movies or Series grid offers Clear filters when its own lists loaded with a filter on, even if the other category failed to load.
A title the profile's saved library index already has carries the In library ribbon a request card has, under its date badge when it has one.
Choosing a poster opens the title's full page, as on iPhone and iPad: its library page when the profile has it, or its request page when the account has a request source (Silo's own requests or Seerr).
With neither, a sheet shows its date and overview, and Menu closes it.
While a Silo account's request check is still running, the press waits up to five seconds for its answer before falling back to the sheet.
If the check or a retry finds a request source while the sheet is open, the request page replaces the sheet.
Closing the sheet, leaving Trending or changing profiles cancels the pending navigation.
Its posters are 220 by 330 points in the rails and seven across in a day's releases, with the same 24-point titles and 22-point second lines as other posters.
The Calendar pill opens a month view of the page's window: on Upcoming, choosing a day with a dot scrolls to it; on Trending, it marks and shows the coming titles the filter shows for that day, with Show all to go back.

Search uses seven posters across the available safe-area width, without the previous extra horizontal insets or width cap.
Collections, playlists, studios and networks whose names match come first, in one row on Library's Collections cards and Home's logo tiles.
With Live on and a playlist added, a Live tab stands after Series, and the field says "Search movies, series and channels..." (approved by blurbery, 2 January 2027).
It lists what matches under three headings, each with how many there are: Channels, On Now and Upcoming ([Searching Live](server-connections.md#searching-live)).
A heading by itself lists everything, and with more than one each starts with up to four rows, with Show All when it has more.
Each programme moves to its own heading as it starts or ends.
A row is the guide's: the channel's logo on its tile, its name over what's on and how long is left, then what's next and its time, and the category and playlist at the far end.
Under On Now and Upcoming the programme's name leads, over the channel it's on.
Focus is the guide's grey box around the logo, the name and what's on, never the whole row.
A press on a channel or on something that's on now opens Live with it playing in the preview, and one on something to come opens Live with its channel in sight and plays nothing.
Holding Select offers Add to Favourites and Add to Group.
Above the grid, under the Top Results, Movies and Series tabs, a [People row](server-connections.md#people) shows the cast and crew whose names match, on the Cast & Crew rail's portrait cards under the same heading style, and choosing one opens their person page.
The row is its own focus section, meant so that Down from the tabs lands on its first person, Down again reaches the grid, and Up goes back the same way (see [Apple TV Focus](apple-tv-focus.md)).
Search leaves the row out when nobody matches.
Below the grid, other saved profiles with matches each get a row headed by their picture, name and server nickname (see [Other saved profiles](server-connections.md#other-saved-profiles)).
Available to request results, from Silo's own requests or Seerr, use the same seven columns.
Under them, whenever the account has a request source, a My Requests button styled like a recent search opens [My Requests](server-connections.md#my-requests), which Settings → Requests opens too.
My Requests shows the user's requests seven across as the same cards with a status ribbon; choosing one opens its request page, and pressing and holding a pending request offers Cancel Request, which asks for confirmation.
Its grid uses the native focus graph, as the request results do.
A requestable title's page is built from the native movie and series page's parts: the backdrop behind the page, the title pinned in the top-left corner (its logo from TMDb, through the relay, when it has one, and text until that arrives or when there is none), the poster, the heading (Movie, or Series and its number of seasons, then up to two genres and the age rating), the synopsis, which opens the full description, a credit line (Directed by for a movie, Starring for a series), and the technical row with the year, a movie's running time and the TMDb score.
The request button stands where Play goes and is the Play button itself, kept wide and widened further when its title is longer than Play's label; its symbol and title follow the request's state as on iPhone and iPad.
It dims while the page checks or sends a request, when the source rules out every season of a series, and when no season is chosen.
On the button, Select does something only on Request Movie or Request Series, and only while it isn't dimmed.
A series whose source lists more than one season shows them in a row under the button while it can be requested, in the season page's chips, and the poster, text and button sit 60 points higher to make room.
They all start chosen, and Select leaves one out or puts it back.
After a request that left some out, none is chosen, so a second press of the button can't ask for the rest by mistake.
A plus marks a season the request will ask for, a tick one in the library and a clock one already requested; the last two are dimmed and ignore Select, as does a season Seerr has only part of, which has no mark.
VoiceOver says why a season can't be chosen, and “Unavailable” for one Seerr has only part of.
Moving down scrolls the hero away to a Cast & Crew rail with the cast, and the director, then writers and a series' creators ahead of it once a source sends their photos; selecting a card does nothing, because a request source doesn't say who a person is in the library.
Crew show there only when the source sends their photos, which neither does yet, and a title whose people all come without photos has no rail.
A series page was checked in the Apple TV simulator on tvOS 27.2 with a Silo account, for a series already requested: the page's layout, the request button taking focus as it opens, Down to the Cast & Crew rail, Up back to the button and Menu back to Search.
A movie's page, a title that can still be requested and the button's other states have not been run on Apple TV, and nothing was checked on a physical Apple TV.
The results sit closer to the Top Results, Movies and Series tabs.
While the field is empty, the profile's [recent searches](server-connections.md#recent-searches) sit in a row above the tabs, with a bin that clears them; the page moves up so the row sits in the space just under the keyboard's divider line, about as far from the line as from the tabs, which stay where they are.

### Siri search

A short press of the Siri Remote's Siri button anywhere in Vivid brings up Apple's dictation prompt.
Say what you want to watch and Vivid opens Search with those words in the field and the results showing, on Silo, Emby and Jellyfin alike.
Typing still works afterwards: the words can be edited in the search field like any other search.
Holding the button still opens Siri.

tvOS never gives apps the Siri button itself, so this uses App Intents' in-app search (`ShowInAppSearchResultsIntent`, tvOS 17.2 and later): tvOS runs `SearchVividIntent` with the spoken words, and Vivid hands them to its own `vivid://search?q=` link.
That link waits behind sign-in, profile selection and the background profile lock like a Top Shelf link.
A Top Shelf title opens only for the profile it was chosen under, while a search opens for whichever profile is chosen.
Then Search replaces whatever screens were open, exactly as if Search had been picked in the top bar.
Back returns focus to the bar.
A playing video closes the way Menu closes it, so its progress is saved first.
Search resets to Top Results so an earlier Movies or Series filter can't hide the title.
A request with no words is ignored, so it can't close a video or the screens you're on.

Use a short tap.
A hold is handled by tvOS, which starts Siri; Vivid doesn't receive it.
There are no spoken phrases on Apple TV: an earlier build registered "Search Vivid" as an App Shortcut, but saying it to Siri on an Apple TV did nothing, so it was removed.

Validation so far: on 15 October 2026 the owner confirmed on an Apple TV 4K (3rd generation), tvOS 27.0, running a signed Release build of `83d8417`, that a short Siri press in Vivid brought up Apple's prompt and the spoken title opened Search with its results, and that "Search Vivid" spoken to Siri did nothing.
The tap still worked on a Release build of `6fa8bd8`, after the phrases were removed.
The `vivid://search` routing was also checked in the Apple TV 4K (3rd generation) simulator from Home, from an open Search, from a detail page, during playback and from a cold launch.
The prompt and speech recognition are Apple's, and depend on Siri and Dictation being available for the Apple TV's language and region and on Settings → General → Dictation.
Vivid receives only the resulting text.
On iPhone and iPad the same intent is offered to Siri, Spotlight and the Shortcuts app instead (see [Widgets, Siri and Spotlight](app-design.md#widgets-siri-and-spotlight)).

Library requests load seventy items at a time.
Artwork retention uses a moving eight-row window that follows visible rows, falling back to current focus before visibility is known.
It keeps a small look-behind and releases earlier decoded image references as scrolling advances.
Visible and upcoming posters are warmed before the look-behind, with two requests at a time; queue updates can refill evicted images.
Visible or focused catalogue cards always remain eligible to load, and distant cards release their image through the same image view without replacing its subtree.
Lightweight item metadata remains available for navigation; this is not a fixed total app-memory limit.
Seven-column catalogue grids request the next page with four rows remaining and recheck when a row becomes visible or a page arrives.
A library page of seventy fills exactly ten seven-poster rows, so its last row is only part filled when a page comes back short, such as the last one.
Search, collection pages and a person's filmography page by sixty, which isn't a whole number of seven-poster rows, so their last row is usually part filled while more pages load; each new page fills that row and can leave a new part-filled one.
The grids keep posters decoded for eight rows around the screen, two of them behind the first visible row.
Native card controls, focus styling and layout are unchanged.
The owner confirmed that the installed scrolling follow-up resolved the Movies and Series focus/artwork issue.

Shared artwork loads retain a consumer for each visible image or prefetch request.
When a visible image joins a prefetch for the same size, Vivid raises the priority of the shared download and queued decode on all platforms.
Cancelling one consumer preserves work needed elsewhere; cancelling the last consumer stops the shared transfer and skips any decode still queued.
Account changes continue to cancel outgoing work and prevent it from repopulating memory.
The same cancellation behaviour applies on iPhone and iPad.

Decoding older saved menus drops the retired Calendar entry while preserving supported destinations.
The Calendar tab described above isn't part of the saved menu: its own setting shows or hides it.
This does not modify any media-server backend.

## Live

Live is an optional tab, off until it is switched on in Settings > Live, that turns a collection, a whole series, a studio or network, or a person into a channel whose titles play back to back by the clock.
This section covers its Apple TV page; the channels and their timetables are described in [Live channels](server-connections.md#live-channels), and the player in [Live's player](cores/vivid.md#lives-player).

The page reads left to right, as time does.
A poster stands top left, 270 by 405 points and as tall as the preview at the other end: the focused title's own, a movie's or a series'.
The posters of what's on now are kept in memory, so moving between channels changes them at once; any other loads when the box has rested on its title.
With no title to show, its place keeps the preview's thin edge, with a plus for Add Channel, so the words never move.
Beside it are the words for whatever has focus, on the same centre line: the channel's name, the title's logo, its episode or its year and genres, its times and time left, and up to three lines of overview.
A series channel that still has the series' own name leaves the name out, since the logo already says it.
An unwatched episode's name and description are covered here, in the guide's rows and in the VoiceOver list wherever Hide Episode Spoilers covers them, and the page follows the setting when it changes.
The preview sits top right, 720 by 405 points, black and empty until something is chosen.
There is no artwork behind them: the page is plain black.
The guide fills the lower half.

The guide is divided by the now line.
Left of it, pinned, each channel has a tile, then its name over what's on now, the same row a playlist's channel has.
The tile shows the logo of the title that's on, the series' own for an episode, made ready for the tile's grey as a playlist's logos are; a title with no logo has its backdrop fill the tile, and one with neither has Live's plain symbol.
A tile changes with its row's hand-over, because the next title's is read ahead at the tile's own size, away from the main thread.
How long is left is said in the words above the guide, not in the rows.
Right of it is the rest of the evening to scale, 5.5 points a minute: each later title set on its channel's line at its start time, with its time above its name, and the bright part of the line is the wait until the next title starts.
On a channel the focus box takes in the tile, the name and what's on, and it is as tall as the box on a later title, which hasn't changed.
An episode too short for its name goes by its number on its own series' channel, such as S1:E2, and any title too short for its time is only a line until the focus box is on it, which grows to hold its words.
A title whose start has scrolled under the line keeps its words beside the line until its end carries them out.
The clock stands over what's on now, and the hours run along the top; the first hour of another day carries the day's name.
Times use the viewer's own locale and clock.
The channel that's playing has a lighter shape behind its row, the focus box's own shape, and still bars after its name.
Add Channel is the last row while there is room for another channel, up to ten: a plus on a fainter tile, with how many channels there are of the ten at its end.
The now line, the clock and the hours stand exactly where a playlist's do, so going between My Channels and a playlist moves none of them.

The guide behaves like a broadcast guide.
The now line and the clock follow the real clock.
When a title ends its row moves on by itself: the next title crosses the line and the new wait grows out of it.
The rows are read again once a minute, always from now to 28 hours ahead, so later titles keep arriving at the far end for as long as the page is open.
A row whose timetable is the one it had, moved on by the clock, keeps everything already drawn.
The channel that's playing shows the title that's really on and its own time left, which can differ from the timetable, and the words above the guide follow it.
Coming back after the app was in the background, or after any gap of more than five seconds, the rows change straight to what's on without the hand-over animation.

One press on a channel plays it in the preview, part-way in where the timetable is, and a second opens it full screen.
A later title plays from its beginning.
Holding Select on a channel or one of its later titles opens its menu: Start Over, Back to Live once the viewer has paused, rewound, skipped or started over, Edit Channel, Shuffle Again (not for a series in order), Move Up, Move Down and Remove.
The rows, their words and their symbols are the ones iPhone, iPad and iPhone Duo show (`LiveChannelMenu`); only the menu's dark panel is Apple TV's own.
Rows that change place glide there.
The remote's rules are in [Apple TV Focus](apple-tv-focus.md#lives-guide).

Choosing a channel happens where the guide was, with the preview still above: a round search control, the four kinds (Collections, TV Series, Studios & Networks, People) and a row of tiles.
Something that is already a channel is dimmed and marked In Live, and pressing it edits that channel.
A press reads the channel from the server and opens its set-up in the same place: Add to Live (Done when editing), Name, Episodes for a series (Shuffle or In Order), Unwatched Only and, when it holds films, Tonight's Film, beside the channel's line-up.
Add to Live brings the guide back with the new row focused, its line drawn out of the now line as the line-up's cards land on it.
Back returns from the set-up to the picker and from the picker to the guide.

A channel with nothing to show still has its row and can take focus, with a few words in place of a title: Loading…, Couldn’t Load, Unavailable, All Watched or Nothing to Play.
The words above the guide then explain, and a press on a channel that couldn't load tries again.
With no channels the page says Nothing on yet, the now line fades out below the header and Add Channel has focus.

The page is always black, whatever Theme Mode shows behind the other tabs, and Live never changes that backdrop's colour.
The one focus box is dark glass with a 4-point rim: white, or with Theme Mode Adaptive the focused title's own colour, looked up from its poster through `TVAdaptiveAmbience.ringColour` and faded in over 0.9 seconds.
The picker's tiles and the set-up's rows use the same colour.
The box has to rest for 200 milliseconds before its title's poster, logo and colour are asked for, as on Home, so passing over titles starts no request; a poster or logo already in memory shows at once.

Moving through the guide costs no layout.
The guide is one UIKit view shared with iPad and the open iPhone Duo (`LiveGuideCanvas`) that draws only the titles on screen and up to a whole screen either side, from a pool of labels that are drawn once and afterwards only moved.
Every word is white and takes its shade from its layer's opacity, so a focus change fades shades on the render server and draws no text.
A step is one glide handed to the render server whole.
Once a second the guide compares a few numbers; its words change once a minute, the now line's place every few seconds, and a row is touched when its title ends.
Nothing is created, observed or kept in memory until the tab is opened.

### Playlists on Live

A viewer who adds an Xtream playlist in Settings > Live gets its live channels in the Live tab as well; its films and series are never asked for.
What Vivid asks the service for, and where it's kept, is in [Live TV playlists](server-connections.md#live-tv-playlists).
With no playlist the page is exactly as described above: no sidebar, no grabber and nothing added to the page's views.

- A slim grabber stands at the page's leading edge, centred on the guide's rows, and brightens while the box is on a channel.
  Left from a channel, or from Add Channel, opens the sidebar out of it: a Liquid Glass panel over the page, which stays where it is and isn't dimmed.
  With Reduce Motion the panel fades in at its full size.
- The sidebar lists Sort, My Channels (Vivid's own channels, as above), Favourites, Recordings while a playlist is connected for it, the viewer's groups, any pinned categories, each playlist with its categories exactly as it names them and in its order, Add Playlist and Edit Sidebar.
  A press on a playlist's name closes or opens its categories, with an arrow at the end of the row, and the panel stays open (approved by blurbery, 2 January 2027).
  There's no list of every channel on a playlist.
  Channels the playlist puts in no category are together in one called Other, which is last in Playlist Order.
  A category's name starts where the symbols above it do, which leaves room for long ones.
  Sort changes the categories between Playlist Order and A to Z in place, and Custom Order once the viewer has moved one.
  At the other end of Sort's row a round refresh button reads every playlist and its guide again, the playlist that's showing first.
  Its symbol turns while that runs, or dims with Reduce Motion, the panel stays open and nothing on screen moves, and the note Add to Live shows says Refreshing Playlist and EPG, then Playlist and EPG Updated or why it didn't work.
  Choosing a section shows it and closes the panel; Back and Right close it and leave the guide as it was.
  Live opens on My Channels at every launch, or on the first playlist's first category while My Channels has nothing in it.
  While the app stays open, coming back from another tab shows the section that was chosen, with the box on the channel it was on.
- Groups are the viewer's own lists of channels, from any playlist and from My Channels, under Favourites with a folder for their symbol (approved by blurbery, 2 January 2027).
  Add to Group in a channel's menu turns the menu into the list of groups, ticked where the channel already is, with New Group at its end.
  New Group brings up the system keyboard, and the channel is the new group's first.
  Holding Select on a group offers Move Up, Move Down, Rename Group and Delete Group, which asks first.
- At the end of a guide longer than the screen, a line under the last channel says "Press Down again for the top" (approved by blurbery, 2 January 2027).
  Holding Down or swiping stops at the last channel, and one more press goes to the first.
  My Channels does the same from Add Channel.
  A guide that fits the screen stays where it is.
- A category, a group or Favourites has a guide of its own in the same place (`LivePlaylistGuideCanvas`), with the rows My Channels has: the channel's logo on a tile, then its name over what's on, and one box around all three.
  The top half shows the channel's logo in the poster's place, its name as the playlist has it, what's on in words, its times and what it's about; a channel with no guide says so.
- A channel whose name carries an event, such as "Harbour AU 12: Cricket Mariners v Tides @ Dec 31 6:00PM AEST", shows the event ([Live Events](live-events.md), approved by blurbery, 1 January 2027).
  Its row goes by the short channel name ("Harbour AU 12").
  While the event is on, LIVE follows that name in red, the event is the row's title, and its bright line fades out where it's guessed to end.
  Before then the row says "Starts in 48m" and the event stands at its time on the timeline, as a stop for the remote like any later title.
  One further off than the 28 hours the guide shows has its name in the row instead.
  Once it's over its name stays in the row, dim, and a channel with no event says No Event.
  The top half shows the short name, with LIVE while it's on, the event as the title, and "Started 7:30 pm", "Starts 8:30 pm · in 48m" or that it ended; VoiceOver says the same.
  One with no time, or a time whose zone isn't known, is named in its row without LIVE, and the top half shows the time as the playlist wrote it.
  The same is drawn on iPad and the open iPhone Duo.
  One of Vivid's own channels among the favourites keeps its poster and its title's logo.
- The first press plays a playlist's channel in the preview and the second opens it full screen, in the live player (see [Vivid core](cores/vivid.md)).
  Two quick presses of Back go to the top menu, however far down the list the box is, and Down from there returns to the same channel.
  Back returns to the preview, and from My Channels reopens full screen while a playlist's channel plays.
- A channel whose service keeps what it has broadcast has more in its hold menu, over the rows below (approved by blurbery, 1 January 2027).
  Start Over plays what's on from its start, and is there only when the guide says when that was.
  Past Programmes opens the list below, and Back to Live is there while that channel is behind.
  A press on a channel still plays it live, even while something from its past is playing.
  One that's behind only because it was paused keeps its place, and the press opens it full screen from there.
- Past Programmes takes the guide's place, under the same preview and words.
  It lists everything the service still has, the newest first, with each day at the left (Earlier Today, Yesterday, then the date), and each programme's time, title and length.
  A day's heading stays at the top while its programmes show.
  The words above describe the programme the box is on, with its day and time.
  The first press plays it in the preview and the second opens it full screen, and the row that's playing has the guide's still bars and lighter shape.
  An hour nothing is known about says No Guide and still plays, and one the service says it didn't keep is dim, says Unavailable and doesn't play.
  When the service can't be asked, Try Again stands over the hours that are known, and the words above say why.
  After two programmes in a row on a channel wouldn't play, a line says so beside the list's title.
- With a playlist connected to its Dispatcharr server in Settings (approved by blurbery, 2 January 2027), a channel's menu has Record on Server, after Add to Multiview and the catch-up rows where there are any, and so does the menu of a later title, which Right reaches in the row.
  A user who may only watch has no such row.
  What's recording has Stop Recording there, and what's set to has Cancel Recording, for that programme alone.
  The box stays on the programme afterwards, with its mark: red beside the channel's name while it records, and quiet beside a later title's time.
  A channel with no guide asks how long for next, in the same menu.
- Recordings, after Favourites in the sidebar, takes the guide's place under the same preview and words, and its row is lit like any other section.
  Recording Now, Scheduled and Recorded stand at the left, and each row has the channel's logo and the title, then the channel, when, and until when, how long or how much is left.
  The box goes round the logo and the title only, never the whole row (blurbery, 2 January 2027).
  A press plays a finished one in the main player from where it was left, or the channel of one that's recording, and holding offers Stop, Cancel, or Play from Start and Delete, or only Play from Start to a user who may only watch.
  Only a delete asks first.
  [Recording on a Dispatcharr server](server-connections.md#recording-on-a-dispatcharr-server) says what the server is asked.
- While a playlist's channel is paused or behind, the words above the guide say so in place of its time left, such as "7:30 pm to 9:00 pm · 16m behind live", and name the past programme when that's what is playing.
- At full screen a channel with a past has a timeline under the format pills and the circles, where a film has its own (blurbery, 1 January 2027): what's on from its start to its end, brighter as far as it has been broadcast and white as far as the viewer has got.
  With focus it has a puck with the time over it, and a skip moves that before the picture follows, into the programme before or after if it goes that far.
  The caption says how far behind live the viewer is, or when a past programme was on, and a Past Programmes circle opens the same list in the player's own panel, with the same still bars on the programme that's playing.
  A channel with no past has none of these, and once it's paused or behind it gains Back to Live and a caption such as "6m held", or "12m held, then live" when no more of it can be kept.
  A past programme that won't play offers Retry and Back to Live.
- At full screen Down opens the guide under the picture, pressed or with a clear swipe, and the controls have Guide over a small arrow at the bottom to say so (approved by blurbery, 2 January 2027).
  The picture moves up to 1040 by 585 points, with the categories and a row of channels under it, which are the ones and the order [Multiview](#multiview) has.
  It opens on the channel that's on, in the category it was chosen from in this guide, then the one the Live page is on if the channel is in it, then its own.
  One with more than the 1,000 channels a row takes comes after any that has room, and if there's no other, the channel stands first.
  Each card has the logo over a line for how far what's on has got, the channel's name with how long is left, what's on, and when the next title starts and what it is.
  An event has LIVE, its start time or Ended instead, as nothing says when one ends.
  Going along the cards plays nothing: a press plays a channel in the picture, with the guide still open, and another fills the screen with it.
  One that's opening has its logo and the loading dots in the picture's place, and one that won't play says why, with Try Again for another press.
  Back, Up from the categories or 15 seconds alone closes it.
  The TV stays in the mode it's matched to, and is matched to another channel once the picture fills the screen again, so going through several never turns it black.
  It isn't there at a full screen that goes back to multiview's pictures, where another channel would close them, and Down opens the playback options there.
  My Channels has none, as its titles play in the film player.
- On an Apple TV that has multiview, holding Select on a playlist's channel offers Add to Multiview over everything else, while another playlist's channel is playing that it can go beside.
  It isn't there when both are on one account that allows a single stream.
- Holding Select on a category in the sidebar offers Pin Category, Move to Top, Rename Category, Hide Category and Edit Sidebar, in the channel menu's dark panel beside the glass.
  The first category has no Move to Top.
  A playlist's own row offers Edit Sidebar, with Move Up and Move Down when there's more than one playlist.
  A category that was open gives way to the next one in its playlist, or the one before when it was the last.
- Pin Category moves a category to under Favourites and the viewer's groups, after any pinned before it, and Unpin Category puts it back where it was.
  It stays there whatever Sort, Hide All or a refresh does, and two with the same name each show their playlist's.
  In Edit Sidebar the pinned ones come first, under Pinned: a press unpins one and a hold moves it among them.
- Rename Category, and Rename Channel in a playlist channel's menu, bring up the system keyboard with the current name in it.
  Done keeps what's typed and Back leaves it as it was, and the box is on the same category or channel after either.
  Done on an empty name goes back to the playlist's own.
  The name shows wherever the playlist's did, multiview and full screen included, and only a channel's short name changes when it carries an event.
- Edit Sidebar, from that menu or the sidebar's last row, lists every category in the same panel, hidden ones dimmed with a closed eye.
  A press hides or shows a category, and a hold picks it up to move it within its playlist.
  The small line under the title says what the remote does where the box is.
  A press on a playlist's name is Hide All, or Show All once anything on it is hidden, and after Hide All a line says New categories stay hidden.
  Two categories with the same name show how many channels each has.
  Everything is saved as it's done; Done and Back only leave.
- Holding Select on a playlist's channel offers Add to Favourites or Remove from Favourites, with the short note Add to Live shows, then Add to Group, Rename Channel and Hide Channel.
  In a group Remove from Group takes the place of Hide Channel.
  A hidden channel leaves its category, stays in Favourites and in groups, and plays on if it's playing.
  Hide Channel isn't offered in Favourites, or once 1,000 channels are hidden, when hiding a category is the way.
- After hiding, the same short note says where to show it again: Edit Sidebar for a category, Settings > Live for a channel.
  The note can't take focus, so there's no Undo on Apple TV.
- Settings > Live > a playlist has Hidden Channels, with how many there are, and Reset Sidebar.
  In Hidden Channels a press shows a channel again, its row stays with an open eye until the page closes, and Show All shows every one.
  With none hidden it still opens, and says how to hide one and where hidden categories are shown again.
  Reset Sidebar asks first, then shows everything under its own name, unpins what's pinned and goes back to Playlist Order, for that playlist only; it dims when there's nothing to reset.
  Sort is one setting for every playlist, so the others go back to Playlist Order too, unless it's Custom Order and one of them has an order of its own.
  In Favourites a playlist's channel has Rename Channel too, and the menu also has Edit Order and Sort By, which steps through Custom Order, A to Z and Recently Added behind the open menu without losing the viewer's own order.
  While there is a playlist, the menu of one of Vivid's own channels in My Channels has Add to Favourites after Shuffle Again.
- In Edit Order the evening steps back and each row gets a grip.
  A press picks the focused channel up; moved while the button is still down, it is put down as the button comes up; let go without moving, it stays up, Up and Down carry it, a press puts it down and Back takes it home.
  With nothing picked up, Back leaves Edit Order.
  If another device changes the favourites while a channel is picked up, it's put down where the order now has it, and Edit Order ends by itself when the last favourite goes or another sort is chosen there.
- An empty Favourites says No favourites yet, and a playlist that is still being read, couldn't be read or has nothing to play uses the page's own words (Loading…, Couldn’t Load, Nothing to Play), and one whose channels are all hidden says so; a press tries a playlist that couldn't be read again.
  Under VoiceOver that press is a Try Again button in the list.
  When the last playlist goes, Live is back on My Channels.
  If that's empty, Live opens the next playlist that's added.

The focus model is described in [Apple TV Focus](apple-tv-focus.md#lives-sidebar-and-playlists).

### Multiview

Up to four of the playlists' channels at once, one large and the others small beside it (design approved by blurbery, 1 January 2027), or all the same size (approved by blurbery, 2 January 2027).
Apple TV 4K (1st generation) shows two, and it and the 2nd generation show a 4K channel only by itself; Apple TV HD has no button for it, and neither does My Channels.

- The four-picture circle at full screen opens it with the channels up, or brings back the last set of pictures while the channel that's on is one of them.
  Add to Multiview in a channel's menu opens on the pictures in the layout chosen last: with one large that's the playing channel, and where they're the same size the playing one keeps the sound.
- **Choosing:** the pictures move up and the channels stand under them: the categories, with Live Now first (every event that's on, in any playlist), then Favourites, the viewer's groups, pinned categories and the rest in the sidebar's order, those of a closed playlist too, without hidden ones.
  Under those is a row of cards, each with the channel's logo on Live's grey tile, its short name with LIVE, a start time or Ended after it, and what's on.
  What's live comes first, then channels with programmes, events to come, and what's over or empty; the order is set as the row opens and doesn't move.
  A category shows at most 1,000 cards, with what was live as the row opened always among them.
- A press adds a channel, whose tile flies up from its card, and a press on one that's on removes it, marked by the plus or minus in its corner.
  The only one on has neither.
- **Layouts:** with two or more on, two small buttons stand in the middle between the pictures and the categories.
  Each is a drawing of the screen, and its lines follow how many pictures are on.
  One is for one large picture and the other for pictures the same size: two side by side, three as two over one, and four as a grid.
  The layout changes as the remote goes from one button to the other, and the pictures glide there as they do in a swap, with nothing loading again.
  The one chosen last is kept until Vivid closes.
- While choosing, the large picture is 1024 by 576 points with others beside it, which leaves room for the layouts, and a picture on its own is 1120 by 630.
- At a limit the channels that can't be added dim and a line beside the categories says why: four are on, what the playlist allows, or what this Apple TV can show.
  They can still be looked at, and a press on one brightens the line.
- **Watching:** Back, a swipe up from the layouts to the pictures (or from the categories, with one picture on), or 15 seconds alone puts the channels away and the pictures grow, with 18 points between them.
  They fill the width of the screen, except that three or four the same size fill its height.
  The name of the picture with the ring stands under them with a button that brings the channels back, and both go with the ring after 5 seconds.
  Over three or four the same size, the name and the button show on the lowest, with a shade behind them.
- With one large, a press on a small picture grows it into the large place while the large one shrinks into the one it left, in 0.56 seconds on Live's own curve.
  A press on the large one fills the screen, and Back from there returns to the same pictures.
  With Reduce Motion the pictures change place at once.
- Where they're the same size, a press on a picture moves the sound to it and nothing changes place.
  A press on the one that's heard fills the screen, and it goes back to its own spot afterwards.
- With one large, the large picture is the one that's heard.
  Holding Select on any other picture offers Hear This One, Full Screen and Remove.
  A speaker shows which is heard: with the ring, or for as long as it isn't the picture in the first place.
- A picture that isn't there keeps its place, with its logo and the dots while it opens, or why it closed and Try Again, which a press does.
- There's no pausing.
  After a call or anything else outside Vivid stops the pictures, Play stands in the large one and a press on any of them, or Play/Pause, starts them all at live.
- **Leaving:** Back from the pictures opens a small menu in the middle of the screen (approved by blurbery, 2 January 2027).
  Back to Guide goes to the Live page, and the same channels come back when multiview is opened again.
  The picture that was large, or heard where they're the same size, plays on in the preview.
  Close Multiview stops every channel and goes there with nothing in the preview, and none of them come back.
  Another Back takes the menu away, and so does Left, or Right in right-to-left languages.

With right-to-left languages the large picture is at the right and the rest is mirrored with it.
Increase Contrast dims the channels that can't be added less.
The remote's rules are in [Apple TV Focus](apple-tv-focus.md#multiview).
It was checked in the tvOS 27.2 simulator on 1 January 2027, on a stand-in playlist with up to four channels on, and the swap was looked at frame by frame in a recording.
The two layouts and both ways of leaving were checked there on 2 January 2027, and so was the change of layout frame by frame.
blurbery used them that evening on a physical Apple TV 4K (3rd generation), and they worked well.
It was also used on a physical Apple TV 4K (3rd generation) with HomePods on 1 January 2027, before the two layouts, with four channels on.
How many pictures it drops there hasn't been measured.

## Startup and Settings

The removed marquee, legacy Browse/Recommended landings, music tab, pinned library shortcuts and tab dropdowns no longer run their former tvOS startup prefetch/cache paths.
Startup retains Home and profile warmup.
Home row artwork selection stays bounded, and already-warmed candidates are skipped before queuing.
Library and each library page load their own current-page caches when opened.

Cold startup uses Vivid’s two-piece Glide logo, with Reduce Motion and a static-logo fallback.
The pieces assemble once; when content is ready, the logo fades out before the destination fades in, following the [shared startup handoff](app-design.md#settings-and-startup).
Startup routing resolves local and private-iCloud account state, but does not wait for a full network population of Home.
A usable restored session can open Home, while no usable session returns to server selection instead of an old provider login.
Cached Home content can then appear while refresh continues.
Saved-account selection, iCloud deletion and PIN rules are described in [Server Connections](server-connections.md#saved-accounts-on-apple-tv-iphone-and-ipad).

Settings opens on General, with the profile controls above four groups of pages.
The groups are General, Home and Live, Playback and Subtitles, Servers, Requests and Plugins, then Diagnostics and About.
Choosing a category pushes a page onto the Settings navigation stack.
On split pages the list is on the right and the pane on the left follows focus with a picture, title and explanation.
The pane never takes focus.
With Theme Mode set to Adaptive, the room takes its colour from the pane’s picture independently of the browsing backdrop.
A symbol or a page without a pane leaves the room black, as do Off and Spotlight Only.
Wide pages such as Manage Servers and Addresses use a centred column.
Home Cache is under Home and Settings has no search field on Apple TV.

Diagnostics opens with Latest Playback, the details of the last thing played, then lists the reports kept on the Apple TV.
Send to Vivid sends them to the diagnostics relay, with a QR code as the fallback for emailing a summary; see [Diagnostics reports](app-design.md#diagnostics-reports).
About contains the app version and build, the source commit, privacy, licences, Acknowledgements and Contact.
TMDb attribution is in Acknowledgements, without a duplicate About-page block.
Below its introduction, Acknowledgements also says that Vivid is independent and isn't made, endorsed or supported by Silo, Emby or Jellyfin; the line isn't focusable and sits above the cards, so it shows without scrolling.
In builds with Vivid's Trakt registration, the last card is Trakt's, with Trakt's notice.
The Contact page shows an email QR code.

Playback starts with Streaming, which has a Quality menu and a footer explaining that Vivid manages buffering automatically.
Emby and Jellyfin add Cinema Intros to Streaming.
On Silo, builds with the direct engine have a separate Connection group for [Direct Connections](cores/silo.md#direct-connections), on by default for every profile on this Apple TV.
Audio holds Audio Language, Volume Boost, Boost Level, Enhanced Dialogue and, when the linked engine has a compressor, Night Mode (see [Volume Boost and Enhanced Dialogue](cores/player-engine.md#volume-boost-and-enhanced-dialogue)).
Theme Music has Play Theme Music and a Volume menu from 5% to 100% in 5% steps, with a default of 30%.
Boost Level and Volume dim and skip focus when their switches are off.
Episodes includes the Show Next Up menu and the [Hide Episode Spoilers](playback/README.md) menu.
What to Hide and Hide Episode Titles Too sit under it, and dim and skip focus while it is off.
Hide on Home Too comes last, and dims and skips focus unless the menu is on All Unwatched.
Skip Times holds Intro & Credit Skipper, which applies to every profile on this Apple TV.
Subtitles includes Show Subtitles and opens Appearance on a separate page with a live sample.
Appearance has SDR, HDR and Dolby Vision Brightness, then Font, Size, Colour, Outline and Outline Colour, the background's Style, Opacity and Colour, and Position.
Everything but the brightness rows needs Custom Appearance on, and Outline Colour also needs Outline on (see [Settings and startup](app-design.md#settings-and-startup)).
Playback and Subtitles read local preferences without loading server-managed player settings.

Settings > Profiles ticks the signed-in account.
On Who’s watching, the white ring marks the centre profile that has focus.
General's Customise Tab Bar editor saves changes automatically and arranges only Home and Library with readable move controls, without a Pin Libraries section or Done button.
Home and Library always show and can't be hidden; Calendar keeps its own show and hide control below them, and Live's switch is in Settings > Live.
The saved menu still keeps its Movies, Series and For You entries for other clients: moving Library before Home puts Home after all of them, and they keep their own order.
Its preview includes Search and Profile, which can swap ends without joining the main tab order, and Live and Calendar in their fixed places.
The preview stays expanded above the controls and shows the first tab selected.
It uses the same labels, dividers and notch as the main tab bar.
Below the destinations, a Calendar section has its own eye, since that tab isn't reordered with them; the crossed-out eye means the tab is hidden.
Live has no control here: it's switched on and off in Settings > Live, and hiding it keeps its channels.
Crash and problem reports are covered in Diagnostics.
Home timing/geometry capture is opt-in through a developer launch argument, as described in the focus guide; local player stats remain available.
The shared footer reads “© 2026 Vivid™”.
Privacy and open-source notices use matching scrollable panels with thin focus highlights; licence text is loaded off the main thread and split into readable focusable blocks.
Search uses the same black canvas.

## Detail pages

Settings > General > Appearance > Detail Pages chooses how the movie and series pages open: [Centre Stage](#centre-stage), the default, or Original.
Episodes & Extras, under it, chooses what sits below the opening screen: Shelves, the default, or [List](#list).
The two settings are separate, so either opening screen works with either lower page.
The rest of this section describes Original, and the shelves, season and episode pages that both share.

### Centre Stage

The logo, the details and the buttons sit in the middle of the screen, over the title's full-screen artwork.
The setting leaves everything below the opening screen alone.
The choice is saved on the Apple TV under `vivid.tv.detailPageStyle` and applies to every profile on it.
The picture beside the setting shows the chosen layout with the Home spotlight's titles.
Choose for me, request, season and episode pages don't change with it.

- From the top: the logo, one line of facts (genres, year, runtime or seasons, the content rating and Silo's advisory age), and the synopsis, cut to the whole sentences that fit two lines.
  Selecting the synopsis opens the full description, and its focus ring fits the text rather than the row.
- The buttons never change size.
  Play or Resume stays in the exact middle, with Watchlist and one more button on its left, and Audio & Subtitles and More on its right.
  The second button is Shuffle on a series, Edition on a movie with more than one, and Watched on any other movie; Shuffle and Watched then leave More.
  A series episode with more than one edition gets an Edition button on the right.
- The line under the buttons shows the credit, picture and sound quality, CC and the TMDb score while Play has focus, and the focused button's name and setting otherwise.
- Audio & Subtitles opens one panel with both lists side by side.
- One soft copy of the artwork and one dark layer rise with the scroll, so the background carries through to the shelves instead of changing look.
  The logo rides up with the page and settles at the top, still centred.
- Moving back up to the buttons returns to the one last used.
- The Spotlight logo flies to the logo of whichever layout is chosen, and back from it.
  In Centre Stage the page's text clears in the first 0.1 seconds of the way back, before Home's text shows in its place.
- A logo is centred by its lettering, so a faint glow or a thin flare at one side doesn't push it off centre.
- The loading page takes the chosen layout's shape.

### List

The list replaces the shelves on movie and series pages with one screen of tabs: Episodes, Trailers, Cast & Crew, More Like This and Details, with Collection on a movie that belongs to one.
A section with nothing to show has no tab, and one that is still loading joins the bar when it's ready.
The page opens on its first tab, which on a movie is usually Trailers.
The choice is saved on the Apple TV under `vivid.tv.detailExtrasStyle` and applies to every profile on it.
iPhone and iPad have [their own version](app-design.md#episodes--extras-on-iphone-and-ipad).
Season and episode pages don't change with it.

- The page is exactly one screen tall, so it never scrolls past the point where the logo settles, and the background is the opening screen's own blurred artwork.
  It doesn't follow the focused episode.
- In Centre Stage the logo rises to the top centre as it does over the shelves, with the tabs under it.
  In Original the logo stays in its corner, with the tabs level with it on the trailing side.
- The tabs are one dark glass bar.
  Moving along it changes the section straight away, and Select or Down goes into it.
- Rows, people, tabs and buttons take the opening screen's focus look: dark glass with a bright rim.
  The round buttons and the season button are made of the same `TVDetailCentredGlass`.
  Posters keep the ring they have in the shelves, and the file details take the rim alone.
- Episodes shows one season at a time.
  Each row has the episode's number, title and length, and a tick or a ring when it's watched or part-way through; an episode still to air shows its date instead of its length.
  The season button above opens a list of seasons.
- Beside the list, a panel shows the focused episode's still, code, air date, length or time left, title and summary, with Watched and More one press to the right.
  The line above the title names the round button in focus.
  With the season button in focus the panel shows the season's poster and synopsis, and a button that marks the season watched.
- The still is 640 by 360 points, which is 1280 by 720 pixels on a 4K Apple TV, so most aren't stretched.
- The list uses the same pages as the shelf, so spoilers, upcoming episodes, a season that couldn't be read and Try Again follow the same rules.
- The first visit opens on the Play target's episode.
  Going up to the opening screen and back down returns to the same tab and the same place in it, for as long as the page is open.
  Nothing is saved, and a new Play target, such as the next episode after watching one, moves the list to it.
- Cast & Crew has three columns, with a small photo beside each name.
  More Like This and Collection use the shelves' poster rail with 290-point posters.
  Details shows the title's facts on the left and the file's video and audio information on the right.

### Original

The tvOS movie and series pages retain the layout adapted from Apple's [media catalog sample](https://developer.apple.com/documentation/swiftui/creating-a-tvos-media-catalog-app-in-swiftui), with a curved, softly feathered material mask.
The native-only comparison (`ef2bc5d`) was reported smooth on Apple TV but lost the full-page transition.
The retained implementation uses the hero and shelf stopping positions, deriving the starting side from the native scroll context’s original target rather than a changing hero-visibility flag.
SwiftUI still supplies the scroll animation.
The owner approved this page lock on Apple TV; the complete approved design is saved at `checkpoint/tvos-approved-page-lock` (`bac9b7d`).
The blur boundary dips in the centre and rises towards both sides, as far as 70% of the way down the screen, with an edge feathered over 11% of the screen height; the curved material boundary rises with native scroll progress until it covers the supporting shelves, and descends with the page on return.
The material no longer waits for a visibility-triggered fade.
The artwork remains fixed while the shelves scroll, and on the movie and series pages the logo stays fixed with it, as described under the series shelf below.
The earlier design let the main logo scroll away with its metadata and controls and faded a separate, smaller logo in at the top centre above the shelves; the owner confirmed that on Apple TV before replacing it.
Only the loading page still has that centred shelf logo: it fades in over 0.25 seconds once the page has scrolled past the hero logo, fades out over 0.08 seconds on the way back, and changes immediately under Reduce Motion.
The hero layout is described below; the loading layout matches it.
A soft elliptical shade sits behind the hero's heading, synopsis and details only, about 50% black across the text and eased out to nothing on one smooth 64-stop curve.
Its size and position come from the hero's text block, from the heading down to the action row, so it follows that block when the layout changes.
It replaced a broader three-stop contrast fade centred left of the poster, which shaded the artwork above the poster and showed banding on pale artwork; that fade had itself replaced the intersecting linear gradients rejected during Apple TV testing.
It moves upward and fades away with scroll progress, with extended-linear rendering intended to reduce banding.
Scroll-surface state is isolated from the content and focus state.
The loading page's shelf logo threshold follows the same position.
The previous pre-contrast design is preserved at Git tag `checkpoint/tvos-before-hero-contrast` (`6619b27`).
The owner approved the earlier contrast and scroll-linked blur on Apple TV, and the lower, softer material edge and the text-only shade on the Apple TV simulator.
Apple's sample licence is retained in the source.
This is an adaptation of Apple's public sample, not the Apple TV app's private source.

The movie and series hero puts the title logo in the top-left corner, 100 points in from the top and left.
Logo images have their transparent margins trimmed when they load, so a logo's visible edge sits at that corner (the loading page's shelf logo is trimmed the same way).
The left edge is trimmed to where the logo turns solid (over half opaque), as long as that removes no more than 15% of its visible width, so a soft shadow or glow baked into the image doesn't push it in.
A logo with a deliberately faint left part keeps it, so its solid part sits a little in from the edge; the other edges keep anything more than faintly visible.
The poster sits under the logo, from the top of the heading line to the bottom of the action row, with the heading, synopsis, credit line, technical row and action row shifted right beside it.
It is 290 by 435 points, so the heading starts 535 points above the screen's bottom edge, and the text beside it runs in a 900-point column.
The action row ends 100 points above the screen's bottom edge, matching the left margin.
A title without a poster keeps a plain tile in its place, and the poster's size is fixed rather than measured, so the details never move.
The hero's sizes all come from `TVDetailHeroLayout`: the poster's height sets where the heading starts, and each row has a fixed box with room for scripts whose lines stand taller than Latin ones.
Pages with few shelves still scroll the whole hero away.

The action row (Play or Resume, Audio Tracks, Subtitles, Watchlist and More) shows one control wide with its label and the rest as circles, so the row keeps one width and nothing beside or above it moves.
The focused control is the wide one; the last control used stays wide while its menu is open and after Back, so opening a menu never swaps it for Play.
Play is wide when the page opens.
Icons stay fixed where they sit in the circle; a label is centred between the drawn edge of its symbol and the end of the pill.
The controls use Liquid Glass with a 26% black tint and no fill, and the focused control adds a bright gradient rim at 2.5 points.

Movie, series, season and episode pages play the title's theme song from the server quietly in the background while Settings > Playback > Play Theme Music is on, as described in [Detail pages and validation](app-design.md#detail-pages-and-validation).
The song fades in when the page opens, plays once, carries on while moving between a show, its seasons and its episodes when they share it, and fades out when the page closes.
An episode with a series and season number opens on its series page, so it plays the series' theme; any other episode stays on its own page and plays its own theme, or its season's or series' theme when it has none.
Playing a video stops it, and it doesn't start again when the video ends.
It pauses while Vivid is in the background.

Series episodes form one native horizontal shelf across seasons.
On the movie and series pages the hero's logo stays fixed in its corner at the same size while the page moves between the hero and the shelves: the hero fades out under it and the shelves fade in below it.
Neither fades out completely, because the focus engine skips a fully transparent view and focus could no longer cross between them.
The logo leaves with the shelves once the page scrolls on past the first shelf (the episodes on a series).
Coming back up to the season selector returns the page to that same resting position, the fold, with the logo whole.
The system's focus scroll brings the page up.
When that scroll would stop less than 300 points below the fold, the fold snapping moves its stopping position to the fold.
That applies only to a scroll heading up: a short scroll down is left alone, so moving down to the Cast & Crew row on a movie with trailers brings the names under the portraits on screen and moving across the row keeps the page there.
When the page is already 200 points or less below the fold, the selector is on screen and focus doesn't scroll, so the page scrolls itself back to the fold.
Moving up onto the episode row alone leaves the page where it is.
On the movie page, coming back up to the first shelf settles on the fold through the same snapping.
Only the loading page still uses the smaller centred shelf logo, if it is scrolled before the title loads.
The season selector is the shown season's name (Season 4, or Specials) in large text, fixed at the top of the shelf under the logo.
Below it are the season's own title (when it has one), its episode count and year in 26-point text, and up to four lines of its synopsis, up to 1,300 points wide.
The season synopsis is set like the series synopsis in the hero, at 28 points in the same Body level of the [text scale](app-design.md).
It is the only season control and takes focus across the shelf's whole width, so focus reaches it from any episode and from anywhere on the action row.
Left and Right step to the previous and next season; two arrows after the name show which ways are open, and a bar sits under the name while it has focus.
The name reserves the width of the widest season name with the same number of digits, so the arrows sit close to the name, level with it, hold one place across the single-digit seasons and step out once for the two-digit ones.
A step shows the new season's name, synopsis and poster straight away, then selects the season and jumps the episodes after 150 milliseconds on the same season, so holding a direction doesn't load every season passed.
Stepping away and back to the season already being browsed selects nothing and leaves the episode row where it was.
Select opens a menu of every season with its episode count and a tick on the shown season; picking one jumps to it immediately.
The shown season's poster stands on the trailing side, 290 by 435 points like the hero's poster (both use one size), with its bottom edge on the bottom of the season header.
It turns over to the next poster when the season changes (a plain swap under Reduce Motion), falls back to the series poster when the season has none, and never takes focus or opens anything.
It doesn't turn when the next season shows the same picture, such as two seasons that both fall back to the series poster.
The header's height is fixed at 270 points, so the selector and the episode row never move with the synopsis length, and the next shelf's heading starts below the screen's bottom edge.
A season with no synopsis of its own shows the series synopsis in its place.
With Hide Episode Spoilers on, unless What to Hide is Images Only, numbered seasons after the one the viewer is up to show the series synopsis instead of their own, including ones already watched during a rewatch.
A viewer who has watched every available episode is up to the last season they started or, on Silo, the season of the next [upcoming episode](cores/silo.md#upcoming-episodes-in-a-season) when that is later.
Seasons after it are held back too, including one with no episodes yet and one whose progress Vivid doesn't know until its episodes load.
Specials are never held back and always show their own synopsis when they have one.
The approved baseline before this layout is tagged `checkpoint/tvos-approved-detail-flow` (`a8ab50c`).
When focus first enters the shelf from the hero, the selector shows the Play target's season and the episode row opens on that episode.
The episode row aligns a card to its leading edge (`.viewAligned`), so landing on an episode never nudges the row to reveal part of the previous one.
The owner approved this layout on an Apple TV simulator and on an Apple TV 4K (3rd generation) with a development build.

Episode focus updates the shown season immediately.
During accelerated remote scrolling, scroll geometry keeps the shown season on the visible rail when the previously focused episode has moved offscreen, without changing playback selection or triggering season jumps.
An episode up to two cards past either edge still counts as on the rail, because the row is on its way to it, so the season and its poster change once at a season boundary and don't flick back while the row catches up.
The last shown season remains when focus moves down to the lower shelves.
Moving up to the action row prepares the shelf for entry again, so it shows the Play target's season.
Rapid boundary crossings still need confirmation on Apple TV.
Episode artwork shows a compact duration or minutes-remaining badge, watched state and a progress bar along its bottom edge when applicable.
Focusing an episode updates the selected season.
The shelf takes favourite flags from an Emby or Jellyfin episode list it has just fetched.
For Silo, and for seasons it already held, such as prefetched ones, it checks them in batches of six when the season opens, including visits from Continue Watching.
Moving between seasons keeps each completed batch and any saved changes, so returning to a season only requests missing answers.
Returning to the detail page from another screen checks the shown season again, keeping the existing flags visible until the answers arrive.
A change saved during that check takes precedence over the server's earlier answer.

The route warms remaining season metadata sequentially in nearby-season order.
It warms the first six stills of the two seasons either side of the shown one, at low priority with two requests at a time.
Changing season drops the stills still waiting and warms the new neighbours'; leaving the page stops the rest, except any a card on screen is also loading.
Missing pages retain a Load Season action.
While that button has focus the header shows the season it would load, without selecting it.
It is only for a season that hasn't been fetched yet; one the server says is empty has neither a button nor a message.
A season whose episodes failed to load says “Couldn’t load episodes” over a Try Again button in its place in the row, and picking it in the selector moves the row there.
While that message shows, other seasons that haven't been fetched leave the row, so no Load Season button stands beside it; they stay in the selector and come back once the failed season has loaded and a season has been picked there.
If the season list itself fails and none is kept, the same message and Try Again stand where the season selector goes.
Pressing either button again while it loads does nothing more, and a season chosen meanwhile wins.
The separate season and episode pages show the same message and Try Again in place of their episode rail when its episodes couldn't be read.
Native `.card` buttons provide episode artwork focus; cards include the episode's number, title, summary and date, with watched/resume and context actions retained.
Under each 400 by 225 still, the caption is set like Home's Continue Watching captions.
The first line is the episode number and name together, as in “3 · The Long Way Home”, in the 24-point card title style on one line, with the number in the Secondary level and the name brightening with focus.
The summary, on up to three lines, is 22 points in the synopsis' Body level, and the air date under it is the same size in the quiet facts level, so name, summary and date are three distinct levels.
The still carries Home's status row: an 18-point pill in the bottom-right corner, the same size as on Home's cards, with the minutes left or the watched tick alone, and a 6-point resume bar along the still's bottom edge from one side to the other, clipped by the still's rounded corners.
The old series page-scroll coordinator, viewport lock, season pager, transition timers and handoff helpers have been removed.
Separate episode and season detail pages retain their existing layouts, with the same larger synopsis and credit line; their hero is taller to hold them (739 points, or 789 for an episode with a source row and a facts row), and the season page's series capsule stands above the title block in the hero's top margin.
Their episode rail's titles are larger too, at 28 points, and its stills carry the same status row, the pill and the edge-to-edge bar, in place of a caption runtime and a green watched badge.

The owner supplied an 89-second Apple TV reference recording.
It establishes the requested appearance and interaction; it does not measure Apple's internal rendering performance.
The owner approved the overall page flow on Apple TV.
The owner confirmed the season selector and the rail's movement on season changes on an Apple TV 4K (3rd generation); Reduce Motion, startup, memory and the full playback regression checks remain unverified.
No claim of matching Apple's frame timing is made.

Outside the continuous series shelf, captions under posters use 24-point titles and 22-point secondary text, aligned to the left.
Continue Watching, Next Up, the other landscape episode rows on Home and the Library row's library cards use the same 24-point titles and 22-point secondary text, on cards that keep their size.
When the server supplies the viewer's list status, holding Select on a landscape media card on Home or in See All offers Favourite and Watchlist actions.
If the latest change fails, the menu returns to the server's value for that title.
The same caption setting applies to catalogue posters, Home, Continue Watching and series episode cards.
Long titles remain truncated.
Emby season selectors use numbered labels such as Season 4, with Specials for season zero; Silo’s season titles are unchanged.

The series hero always shows the main series plot, season count and genres; episode facts, playback selection and controls retain their existing behaviour.
Movie and series pages retain the credit line, playback readouts and action row within the lower hero.
Separate episode pages retain their existing positions.
Seeded movie and series loading screens share the loaded page’s hero and logo positions, including a placeholder tile in the poster's place with the details shifted beside it.
Header focus scrolls again snap to the top, and entry into the supporting shelves snaps to the hero boundary.
The snap thresholds are unchanged; only the source of the starting-page decision differs.
These opening-position refinements await Apple TV verification.
Movie and series details use a compact text heading with Series or Movie, the season or released episode count for series, separate genres and an outlined content rating.
When Silo has one for the title, its [advisory age](cores/silo.md#advisory-age) follows the content rating as a semibold parent and child symbol and the age, such as "13+", when the heading has room for it at full size.
Only a heading with the age may run past the 900-point column, by up to 80 points (`TVDetailCompactHeading.advisoryRoom`), and the hero's clip is opened that far over the heading line alone.
The genres and season/episode count match the muted credit text.

Home cards use section payloads and artwork caches; focusing them starts no detail or playback preload.
Destination metadata loads after selection or explicit Play/Resume.
See [Home sections and background work](apple-tv-focus.md#apple-tv-home-sections-and-background-work) for the current request and cache boundaries.
Cached movie playback fields hydrate before the first render.

Play owns initial detail focus, with synopsis focus enabled only after Play has received focus.
Play stays focusable while the title loads.
On series and season pages, pressing Play while episodes load keeps the button pressed and starts the episode once it is ready.
Leaving the page, changing the selection, a failed load or an empty result cancels the press.
The main synopsis aligns with the other editorial text, is set at 28 points like the Home spotlight's overview, shows up to four lines on movie and series pages (three above Read more on the older layout that season and episode pages use; the loading page shows the same number of lines for each) and gains only a white focus ring, without a focused fill or shadow.
The ring stands a little outside the text, so it never touches the letters, without moving the text; the hero clips its editorial block to its height but leaves the ring that room at the sides.
The sizes are chosen to read from across the room: the heading is 29 points, the credit line 27 points, and the technical row 29 points with 22-point badges.
Selecting it opens a compact Liquid Glass panel sized to the description, with scrolling for longer text.
Starring retains its fixed baseline.
The bottom row shows the year and runtime (followed by the shown edition, such as Extended, when a title has more than one), white-filled resolution badges, including 1080P and 4K, with outlined dynamic-range, ATMOS and CC badges.
Once the file's video details load, the dynamic-range badge names its format as one badge (for example DV P8.1, DV P7, DV P5, HDR10+, HDR10, HLG or HDR), and an SDR file shows its video codec instead; until then the catalogue summary's DV or HDR mark is shown.
ATMOS appears only when the source default audio metadata identifies it, and CC indicates available subtitle tracks.
There are no Apple TV, Dolby or Atmos logos, SDH badges or AD badges.
These hero changes apply only to tvOS.

On both iOS and tvOS Home, episode thumbnails carry the same status row as the episode detail cards: one pill in the bottom-right corner with the minutes left (the full runtime before the episode is started) or the watched tick alone, and the resume bar along the bottom edge.
The iOS Home feed applies this through HomeStillCard, including Continue Watching and Next Up.
Poster cards keep their watched tick without a runtime, and a movie's landscape card carries the status row only in Continue Watching.

A single-season series retains the released episode count, excluding future air dates; undated entries count only when a file is available.
Movie and series skeletons share the loaded title, heading, synopsis, Starring and technical-row geometry.
An episode's skeleton reserves the two metadata rows an episode under its series title shows; an episode whose series title can't be found loads into the shorter one-row hero, 50 points shorter.
Other detail pages retain twelve-point gaps between credits, readouts and actions.
Plots wrap within the hero's text column (900 points on movie and series pages, 750 on the older layout); Read more opens a separate scrollable Description panel.
Version selection lives in the detail options menu, with Auto and individual files.
A title with more than one edition (Theatrical and Extended, say) has an Edition button right after Play on movie, series and season pages, in the same glass circle as the other controls.
Its menu lists each edition with its running time and ticks the one shown; choosing one keeps it for the title, or for the whole series on an episode, and leaves the file inside it to Auto.
Version then lists Auto and only that edition's files.
Without a saved profile to keep the edition for, choosing one picks the file Auto plays inside it instead.
On series pages this is the three-dot More menu, with Favourites followed by Episode, Season and Series watched actions.
Long-pressing the primary movie or series action opens a native menu with Start Over when it says Resume, and Shuffle on a series.
It uses the existing playback action and selected file without adding another button to the row.

On other detail pages, the equal-width Version and Audio playback pills use white icons, a translucent background and a thin glass-style edge.
The Version pill shows 8K, 4K, 1440P, FHD for 1080p or HD below 1080p.
It shows the file's dynamic range when available (for example DV P8.1, DV P7, HDR10+, HDR10, HLG or HDR), otherwise the video codec.
Audio shows the source file’s default codec and channel layout.
Playback audio preferences and device compatibility are applied without changing this source readout.
There is no subtitle readout pill.
The audio and subtitle selectors remain available; with nothing picked, they show what playback will choose from Settings (see [Audio selection and startup](playback/README.md#audio-selection-and-startup)).
Quality badges render from the existing card/catalogue summary during opening, then use full source-track metadata when available; cached episode playback metadata is read on the first render.
Series and season pages show version, audio and subtitle choices from cached or newly received episode metadata and keep them if the playback request fails.
The season page can show those choices from the episode's cached playback response alone, even if the catalogue request fails.

Play on a series or season page opens the file the page shows, such as the one a part-watched episode was last played on.
When the file Play asks for has gone from the library since the page loaded, another file of the same edition plays if there is one.
Without one, or when Silo can't play any of them, another edition can play instead.
When the saved position is known to belong to another edition, it reads Play and starts from the beginning; otherwise it resumes.
A series page opened again after browsing another season goes back to the season it opens on, and browsing alone never changes the episode on Play.
After playback, the series Play button skips episodes with an empty file list.
The series page also stays on the season it was showing and reads each season that played again, so Resume starts from the new saved position.
An unfinished episode shows the position the player closed at straight away, until the server's answer replaces it.
When Vivid comes back from the background, the open title page is read again in place without changing its season, so Resume uses a position saved on another device.
A page under another one reads its episodes when you go back to it.
A read never replaces a change made on the page after it started, or a later read.
An episode marked unwatched after it finished isn't marked watched again by the refresh.
An unfinished rewatch moves the position and leaves the episode watched.
It accepts a listed file even before the air date and checks the date only when the server omits the file list.
On series and season pages, Resume, the progress bar and Start Over use the same position as playback, past 30 seconds and with more than five seconds left when the duration is known.
Continue Watching carries the exact season and episode into the detail route.
That season takes priority over cached progress, and the episode carousel refreshes its selection when the requested episode changes.
Playback metadata for the selected episode loads its catalogue and watch requests together; cached movie pages begin refreshing watch metadata on open.
Uncached data still requires a server response.

Play/Pause on a series poster starts the episode the series page's Play would, with the same file, edition and resume point, and so does Play Next Episode at the top of the poster's hold menu.
It works in Home's rows and their See All pages, the Library, library, collection, playlist, person and Search grids, and on studio and network pages.
More Like This, a movie's collection rail and another profile's search results don't offer it.
Holding a More Like This poster opens Mark as Watched for a film, Favourites and Watchlist; no watched tick is drawn on it.
The season list, when the episodes were watched, the episodes and the file details are read from the server at the press, so an episode watched elsewhere isn't offered again, unless the series is being watched again.
If that takes longer than 0.3 seconds, the poster dims and shows the loading dots until the player opens.
Another press while it waits does nothing.
Moving focus off the poster, opening something, pressing Back, leaving Vivid or a call cancels it.
When nothing can play or the server doesn't answer, the series page opens instead.
Play/Pause on films and episodes starts them as before.

Poster, collection, episode, trailer and cast cards use native `.card` focus without custom scaling; the only border is the focus ring described in [Apple TV Focus](apple-tv-focus.md#current-tab-and-settings-ownership).
Trailer and cast captions sit outside the artwork buttons, and cast portraits are 180 by 270 points.
Resume progress is part of the native artwork label and moves with it.
Marking a movie or episode watched hides the resume bar and removes Resume and Start Over, including when the action covers the episode’s season or series.
If the server refuses the change, the page shows the progress from a refresh that arrived during the write when there is one, otherwise the progress from before the change.
Watched posters keep their translucent tick pill, and a watched episode still shows the tick alone in its status row's pill.
Episode buttons own the rail focus binding, accessibility description and context actions so focus-driven season updates, Play/Pause and VoiceOver activation address the same control.
Movie and series pages now end with Media Information for the selected file or episode: separate Video & File and Audio glass panels.
Video & File has up to five equal-width columns; audio has up to four.
Sparse panels use fewer columns, while incomplete final rows keep their column alignment.
Missing metadata is omitted.
Video/file bitrates use Mbps with provider-specific unit conversion; audio below 1 Mbps uses kbps.

Earlier Home profiling investigated gradient-stroke rendering on ordinary media cards; those cards now use native `.card`.
Spotlight retains its separate decorative outline.
Those manually driven recordings do not benchmark the final source.
The owner’s smoother-navigation reports are device feedback, not measured GPU frame timing.

## Trailers and More Like This

TMDb powers trailers, the TMDb rating, Studios & Networks and movie collection rows.
Requests go through Vivid's [TMDb relay](tmdb-relay.md), so there's no key to set up; Settings > Plugins > TMDb shows the connection status and TMDb's attribution.
Without a signed-in account and profile, trailer rows are hidden.
Detail-page requests select up to three unique YouTube trailers, preferring the main trailer and, for series, trailers for the latest season.
Results are cached; the physical Apple TV opens YouTube to play them.
A movie's or series' own trailers and extras from the server follow the YouTube trailers in the same row: Silo's extras, and on [Emby](cores/emby.md) and [Jellyfin](cores/jellyfin.md) the title's local trailers and special features.
They play in Vivid's player from the start, so the row still appears for a title with no YouTube trailer and on an Apple TV without the YouTube app.
Their cards show the extra's name, or its kind when it has none, over its runtime, with the server's still for it when there is one and a film symbol otherwise.
The Emby and Jellyfin lists haven't been checked against a live server or on a physical Apple TV.
The movie and series technical row ends with the TMDb user score after the quality badges, for titles TMDb matches and has votes for.

More Like This is independent of TMDb.
Emby and Jellyfin use their native similar-items endpoints on Apple TV.
Silo uses the active server/profile catalogue, filters by shared genres, studios or networks, and samples up to three hundred candidates across the matching catalogue after reading its count.
Genre overlap dominates ranking, followed by production and release era.
Ties use a stable title-independent order.
Up to ten results are shown, excluding the current item and wrong media types.
This is bounded metadata matching, not a full-library semantic recommendation engine; sparse metadata can produce few or no matches.
Its posters and loading placeholders use Home’s Large poster size.

## Source map

<table width="100%">
  <thead><tr><th align="left">Area</th><th align="left" width="10000">Entry points</th></tr></thead>
  <tbody>
    <tr><td>Home and spotlight</td><td><a href="../iosApp/iosApp/tvOS/Components/TVHomeDiscoveryFeed.swift">TVHomeDiscoveryFeed</a>, <a href="../iosApp/iosApp/tvOS/Components/TVHomeSpotlightCarousel.swift">Spotlight carousel</a>, <a href="../iosApp/iosApp/tvOS/Components/TVHomeSpotlightArtwork.swift">Spotlight slide</a>, <a href="../iosApp/iosApp/tvOS/Components/TVSpotlightStyle.swift">Spotlight layout</a>, <a href="../iosApp/iosApp/tvOS/Components/TVHomeSpotlightBackdrop.swift">Spotlight backdrop</a>, <a href="../iosApp/iosApp/tvOS/Components/TVHomeRowArtwork.swift">Row artwork loading</a>, <a href="../iosApp/iosApp/tvOS/Components/TVHomeScrollDiagnostics.swift">Scroll diagnostics</a>, <a href="../iosApp/iosApp/tvOS/Components/TVThemeMode.swift">Theme</a>, <a href="../iosApp/iosApp/tvOS/Components/TVHomeSpotlightPreferences.swift">Spotlight and Home card preferences</a>, <a href="../iosApp/iosApp/tvOS/Components/TVSpotlightBackdropImage.swift">Artwork framing</a>, <a href="../iosApp/iosApp/tvOS/Components/TVSpotlightLogoFlight.swift">Spotlight to detail flight</a></td></tr>
    <tr><td>Studios &amp; Networks</td><td><a href="../iosApp/iosApp/Components/StudiosNetworksStore.swift">StudiosNetworksStore</a>, <a href="../iosApp/iosApp/Components/StudiosNetworksCatalogue.swift">brand catalogue</a>, <a href="../iosApp/iosApp/Components/StudiosNetworksMatching.swift">matching</a>, <a href="../iosApp/iosApp/Components/StudiosNetworksSources.swift">library, TMDb and disk reads</a>, <a href="../iosApp/iosApp/Components/StudioNetworkLibraryFilter.swift">library filter</a>, <a href="../iosApp/iosApp/Components/StudioNetworkLogo.swift">logos</a>, <a href="../iosApp/iosApp/tvOS/Components/TVStudiosNetworks.swift">Apple TV row, pages and settings</a></td></tr>
    <tr><td>Collections row</td><td><a href="../iosApp/iosApp/Components/HomeCollectionsStore.swift">HomeCollectionsStore</a>, <a href="../iosApp/iosApp/tvOS/Components/TVHomeCollections.swift">Apple TV row and settings</a></td></tr>
    <tr><td>Local metadata</td><td><a href="../iosApp/iosApp/tvOS/Caching/TVHomeMetadataCache.swift">TVHomeMetadataCache</a></td></tr>
    <tr><td>Catalogue grids</td><td><a href="../iosApp/iosApp/tvOS/Screens/Catalogue/TVPosterGrid.swift">TVCatalogGrid</a>, <a href="../iosApp/iosApp/tvOS/Screens/Catalogue/TVPosterArtworkPrefetch.swift">artwork window</a>, <a href="../iosApp/iosApp/tvOS/Screens/Libraries/TVLibraryPagingModel.swift">Library paging</a></td></tr>
    <tr><td>Library tab</td><td><a href="../iosApp/iosApp/tvOS/Screens/Libraries/TVLibraryRootPage.swift">Library page</a>, <a href="../iosApp/iosApp/tvOS/Screens/Libraries/TVLibraryCardRow.swift">library row</a>, <a href="../iosApp/iosApp/tvOS/Screens/Libraries/TVLibraryPage.swift">pushed library page</a>, <a href="../iosApp/iosApp/Components/LibraryRowOrderStore.swift">row order</a></td></tr>
    <tr><td>Navigation and Settings</td><td><a href="../iosApp/iosApp/tvOS/Shell/AppleTVShell.swift">TVMainTabView</a>, <a href="../iosApp/iosApp/tvOS/Screens/Settings/TVGeneralPane.swift">General</a></td></tr>
    <tr><td>Live</td><td><a href="../iosApp/iosApp/tvOS/Screens/Live/TVLivePage.swift">TVLivePage</a>, <a href="../iosApp/iosApp/tvOS/Screens/Live/TVLiveModel.swift">page state</a>, <a href="../iosApp/iosApp/tvOS/Screens/Live/TVLiveGuide.swift">the guide's focus target</a>, <a href="../iosApp/iosApp/tvOS/Screens/Live/TVLiveGuideNavigation.swift">remote rules</a>, <a href="../iosApp/iosApp/Screens/Live/Guide/LiveGuideCanvas.swift">the drawn guide</a>, <a href="../iosApp/iosApp/Screens/Live/Guide/LiveGuideMetrics.swift">its sizes</a>, <a href="../iosApp/iosApp/tvOS/Screens/Live/Multiview/LiveMultiviewTVScreen.swift">multiview</a></td></tr>
    <tr><td>Siri search</td><td><a href="../iosApp/iosApp/AppIntents/SearchVividIntent.swift">SearchVividIntent and search link</a>, <a href="../iosApp/iosApp/Screens/Search/SearchPage.swift">SearchView</a></td></tr>
    <tr><td>Startup</td><td><a href="../iosApp/iosApp/tvOS/Components/VividStartupView.swift">VividStartupView</a>, <a href="../iosApp/iosApp/Startup/StartupPrefetch.swift">StartupContentPrefetcher</a></td></tr>
  </tbody>
</table>

## Validation

On 12 September 2026, the owner accepted Home navigation, detail-card refinements and the iOS-style Settings palette on Apple TV using local Release `0.14.3 (18)` through `00177cf`.
The review follow-up `06ed084` changed episode button focus/accessibility wiring and invalid timestamp validation only; it did not replace that installed build.
Targeted date checks passed, and [CI passed the iOS tests and tvOS simulator build](https://github.com/blurbery/vivid/actions/runs/34695468089).
No focused VoiceOver/device check of that follow-up is recorded.
Documentation-only updates made straight after that run reused those results because application sources were unchanged.

The Library tab, its library row and rearranging, the pushed library pages, Adaptive on those pages, the restyled sub-tabs and pills, the tucking notch and the Home and Library tab bar editor were checked in the tvOS simulator only, not on a physical Apple TV.
Adaptive on collection pages and on studio or network pages was checked in the tvOS simulator after those pages moved to the shared page modifier; library pages were not rechecked after that move.
Opening a collection from inside a library page, and returning to these pages from a detail page, were not checked.
None of it has been checked on a physical Apple TV, and iCloud sync of the library order between devices has not been tested.

The results below belong to the stated development revisions.
For current TestFlight availability and source mappings, use App Store Connect.
The [recorded Apple builds](release/versioning.md#recorded-apple-builds) preserve historical validation only.

The 9 September 2026 UI revision (`594d1e1`) passed a signed VividTV Debug device build and was installed on the Apple TV 4K (3rd generation), tvOS 26.6, as 0.14.3 (1).
Signing and keychain identifiers were unchanged.
At that time, the focused-card resume-overlay revision still needed physical confirmation; the earlier overlay approach did not clear reliably while focused.
Installation and compilation do not establish that the updated behaviour passes.
Automated build and regression results for that source revision are recorded in [Player Regression CI](https://github.com/blurbery/vivid/actions/runs/34356358281).

The earlier app checks are recorded through `v0.13.0` (`2ee9005c`).
Device validation on 8 September 2026 covered Apple TV 4K (3rd generation), tvOS 26.6: smaller Search captions/year, Media Information, quality controls, normal and DTS audio through HomePod (2nd generation), the 20-second Auto buffer, Home refresh, profile deletion and Emby season labels.
This was a local development build, 0.6.0 (1), not TestFlight.
The paired iPhone checks are in [App Design](app-design.md#detail-pages-and-validation).
No measured benchmark, universal output-format certification or physical iPad check is recorded.

Before treating a revision as device-verified, record its exact commit, Apple TV model and OS, server version, and results.
Check cold/warm startup, multiple accounts, manual sign-out, optional PINs, spotlight cycling, Continue Watching returns, the Library row and its rearranging, library pages, sort/filter changes, paging beyond seventy items, reverse scrolling, cache clearing and Settings navigation.
The changed shared code also needs iOS validation; the current tvOS build does not cover those platforms.

The Live page was checked in the tvOS 27.2 simulator on 28 December 2026, on a stand-in library, and blurbery used it that day on an Apple TV 4K (3rd generation) with a Silo server.
The frame times below come from the simulator.
With `-perfHitchLog`, two 22-second runs of a step every 0.13 seconds (Right and Left, then Down and Up) reported no late frames in about 1,700 and 1,500 frames; an earlier build dropped two or three single frames at the start of the sideways run.
Opening the picker for the first time cost one frame 40 to 70 milliseconds late.
These are a Mac's numbers, with nothing decoding video above the guide, and say nothing yet about an Apple TV.

Read [focus ownership rules](apple-tv-focus.md) before changing navigation.
Preserve series season/episode focus, context-menu restoration, and cancellation of obsolete artwork work.

## People, sections and series menus

Cast and crew filmography uses the same seven-across grid as the other catalogue grids, with shared title/year captions.
The portrait at the top of a person's page is 200 by 300 points.
Watchlist and Favourites no longer show Movie or Series pills on iOS or tvOS; the Filter menu's Show choice separates them instead.
Library’s secondary tabs scroll with Watchlist, Favourites and Collections.
Person details reuse the active profile’s response cache while refreshing in the background; filmography and filter availability load alongside the person request.
Missing biographies and photos still depend on server enrichment.

Movie and series detail pages order the supporting sections as Trailers, Cast & Crew, More Like This, the movie's collection and Media Information, omitting unavailable sections; a series puts its episodes first.
Their text is sized for the couch too: cast names are 24 points with 21-point roles and group labels, trailer titles are 25 points over a 21-point second line, and Media Information uses 30-point panel titles, 20-point labels, 26-point values and track titles and a 22-point file name.

The season selector's menu ends with Mark Season Watched or Unwatched for the shown season.
The series More menu starts with Version, Start Over and the playback queue rows, then has Shuffle with Detail Pages on Original (Centre Stage has a button for it instead), the favourite action and, while the Live tab is on, Add to Live.
Its watched actions are ordered Episode, Season, then Series, targeting the Play/Resume episode.
It ends with Request More Seasons when the account's request source still takes a request for one of the series' seasons (see [Silo's own requests](server-connections.md#silos-own-requests-on-apple-tv-iphone-and-ipad)).
Its season action changes that episode's season even while another season is selected; with no Play target it changes the selected season.
Saving a favourite, watchlist or watched change reloads the page without changing its season.
The main series Play button retains its initial resume/next episode while browsing other episodes or seasons; explicitly playing a card and playback completion can update that target.
A page that opens from kept details checks the target once its first load ends, so an episode watched on another device isn't offered again.
Play stays dimmed for up to two seconds while the server's dates could still name another episode, and dates that arrive later count from the next visit.
If the target is finished on another device while Vivid is in the background, Play moves on when you come back.
Finishing a shuffled or queued episode leaves Play on its own episode while that one is still unwatched.
Profile arrangement suppresses the large native button highlight and uses a ring around the selected avatar.
The owner confirmed these refinements on the device.

More Like This on tvOS movie and series details uses Home’s dense poster width at Home’s Large poster size, with the Home caption setting.

tvOS trailer thumbnails match the continuous series episode shelf at 400 × 225 points, with the title and secondary text left-aligned to the card.
