<p align="center">
  <img src="../branding/vivid-mark-silver.png" width="96" height="96" alt="Vivid silver logo">
</p>
<p align="center"><strong>Vivid</strong></p>
<h1 align="center">Playback</h1>
<p align="center">Apple TV and iPhone/iPad playback integration.</p>
<p align="center"><a href="../../README.md">Home</a> · <a href="../README.md">Documentation</a> · <a href="../../CONTRIBUTING.md">Contributing</a> · <a href="https://github.com/blurbery/vivid/releases">Releases</a></p>

---

Apple TV, iPhone and iPad use **Lucid Engine**.
Vivid provides the controls, queues and server integration.
See the [Lucid Engine guide](../cores/player-engine.md) for output behaviour and device verification.

Read the [playback architecture](architecture.md) for current responsibilities and validation boundaries.
The [player bridge specification](player-bridge-spec.md) describes, by behaviour, Vivid's Swift bridge between Lucid Engine's adapter and libmpv.
The [Lucid Engine patch specification](lucid-engine-patch-spec.md) does the same for Vivid's engine patches, and the [Lucid Engine architecture](../cores/lucid-engine-architecture.md) guide shows how the two fit together.

## Apple TV controls

Vivid supplies the player UI for every playback path.
On Apple TV, the bar uses a slim timeline, with a subtitle shortcut beside a round sliders control above its right end.
The sliders control opens a compact panel with Home-style tabs for Info, Stats, Video, Audio, Song, Chapters and [Queue](#playback-queue) when applicable.
The Audio tab lists the tracks beside an Options column, which shows the track's Channels and Codec and holds Delay, Volume Boost, Boost Level, Enhanced Dialogue and, when the engine has a compressor, Night Mode.
The column scrolls as focus moves down its rows, and Boost Level is dimmed and disabled while Volume Boost is off.
This layout is as implemented and awaits blurbery's design sign-off.
Delay opens the panel's picker, titled Audio Delay, with 81 values from −2000 to +2000 ms, and Boost Level opens the same kind of picker and is disabled while Volume Boost is off.
The three switches flip in place, focus returns to the row when a picker closes, and movement between the rows and columns is native.
Each change applies to the playing video straight away; see [Changing audio settings during playback](../cores/player-engine.md#changing-audio-settings-during-playback).
Song identifies the music playing with Shazam and can save it to the viewer's Shazam library; see [Song identification](architecture.md#song-identification).
Chapters scroll vertically with remote focus.
The Video tab holds Quality, Speed (0.75×, 1.0×, 1.25×, 1.5× or 2.0×, plus the current speed when it is another value) and Aspect, then Subtitle delay, Auto-play next, Sleep timer and Watch with Prism; see [Sleep timer](#sleep-timer) and [Prism](#prism).
The subtitle shortcut opens a glass selection menu, with embedded tracks, Off and a native OpenSubtitles submenu; subtitle options include the opened media’s tracks and, when connected in Plugins, manual OpenSubtitles search and temporary SRT downloads.
Embedded bitmap subtitles such as PGS end the previous display set when its replacement begins, preventing successive dialogue images from stacking.
The time row includes remaining media time; the remote retains play/pause and seeking.
The controls remain Vivid’s SwiftUI UI.
Lucid Engine presents video in the existing persistent surface; Vivid’s dots provide loading presentation.
Picture readiness comes from the active sample-buffer display layer.

When an episode with another one after it has a credits marker that runs to the end of the file (ending within 10 seconds of it, and starting in the second half), Next Up opens as the credits begin instead of a Skip Credits prompt, whatever the Show Next Up setting says: the credits play on in the preview, a short countdown starts the next episode when Auto-play is on (unless an episode in between is missing, see below), and Play Now is the skip.
Returning to the episode from the preview during the credits keeps Next Up away until the episode ends or the viewer seeks back before the credits; Menu on the Apple TV remote brings it back (and closes the player from there), and on iPhone and iPad the Skip Credits button does.
Automatic credit skipping doesn't act on these credits.
A movie or last episode with a queued successor also opens Next Up when these credits begin.
Credits shorter than the Show Next Up setting still open it only when they begin, never over the scene before them.
Without a queued successor, movies and last episodes keep Skip Credits and automatic skipping, as do credits that stop earlier.
An episode with no marker has no Skip Credits and shows Next Up before the end according to the Show Next Up setting: at the end, or 10 seconds, 30 seconds (the default), 1 minute or 2 minutes before it.
For streaming playback in episode order, Next Up checks the rest of the current season before requesting later seasons.
Next Up and Play on series and season pages can start an episode as soon as the server lists a file for it, even before its air date.
They skip episodes with an empty file list and check the air date only when the server omits the list.
When streaming in episode order, if Next Up skips an episode that has aired but that the server says has no file, it names the first one, such as "Episode 2 isn't available", or "Season 2, Episode 1 isn't available" when it's in a different season from the one playing.
Next Up then never counts down or plays on by itself, before the end, during the credits or after the end, whatever the Auto-play setting says; Play Now still plays the episode shown.
An episode that hasn't aired or has no known air date doesn't count as missing, and neither does an episode or season the server doesn't list.
Shuffle, queued titles and specials don't stop for missing episodes, and downloads have their own rule, described with offline Next Up below.
On Emby and Jellyfin this works when the server lists missing episodes, which each user turns on in their Emby or Jellyfin display settings.
On Silo it needs a server that offers its [missing-episodes list](../cores/silo.md#missing-episodes-in-next-up), which an administrator can turn off.
Without either, the server leaves missing episodes out, so Next Up goes straight on to the next one listed.
Skipped episodes stay visible in the list.
Shuffle and Queue still exclude episodes with a future air date.
Near the end of an episode, Next Up places the continuing 960 × 540-point player preview at the top right and Play Now with a round X along the bottom left.
Play Now is the detail pages' glass Play pill at its fixed width, and the autoplay countdown remains beside it when active.
The preview is the Keep Watching control: on Apple TV, moving up from the actions focuses it with a white ring and Select returns to the episode full screen (replaying the last ten seconds if it had ended), or closes the player when there is no playback left to return to.
The X closes the player, and so does Menu on the remote.
The logo of the series (or of the movie, when a movie reaches Next Up) replaces the name, and its dimmed, softened background sits behind the screen.
Without a logo, or until it has loaded, the name shows as text, and when the catalogue lists no background, or can't be reached, Next Up falls back to the next episode's still, then On Deck artwork, then black (a listed background that then fails to download stays black); see [App design](../app-design.md).
Before EOF the countdown follows remaining media time, except when the credits opened Next Up, where it is the fixed ten-second count.
A [playback hold](../cores/player-engine.md#interruptions-and-lost-headphones) stops automatic advancement.
The remaining-time count follows playback again after Play.
Pausing during the credits, from the player, the Lock Screen, Picture in Picture, an AirPlay receiver's own remote or a Prism group, or by leaving the app with Background Playback off, keeps the ten-second count where it is, and Play lets it continue; buffering doesn't stop it.
Seeking back before the credits from outside the player, such as the Picture in Picture window, the Lock Screen or a Prism group, while the count is running stops it and closes Next Up, which opens again when the credits are reached.
After the end the count runs whether or not anything is playing.
The fixed timer during credits or after the end stops even if a call begins and ends between ticks.
Ending the hold or finding the next episode late cannot restart the postroll timer.
The viewer can turn autoplay back on after the hold, choose Play Now or return with Keep Watching.
When the next episode can't be started, Next Up says so and shows Try Again in Play Now's place, and Play/Pause on the Siri Remote does the same.
Try Again starts that episode as the viewer's own pick, with no countdown before it.
It plays from the episode's own saved place, except that a shuffled episode and a download already watched on this device start from the beginning, as they do with Play Now.
If it fails again, the player shows Unable to Play with Retry, as for any title the viewer picked.
A shuffle offers the episode after the failed one with Play Now instead, unless it was the last, and a queued title that fails goes to Retry with its place in the queue kept.
Vivid prepares the next streamed episode in advance for normal series playback and Shuffle.
Queued titles wait until Play Now or the end of the countdown so each can use its own edition and track choices.
Vivid opens no stream and reports nothing as playing until the episode starts.
A change of episode or sign-in, a change between network kinds, or going offline and back drops what was prepared, and a change of version, audio, subtitle or quality negotiates the stream again; see [Preparing the next episode](architecture.md#preparing-the-next-episode).

On iPhone and iPad, a downloaded episode played offline goes on to the next downloaded episode of the same series, with the same Next Up prompt, credits behaviour, countdown and Auto-play.
The next episode is found on the device, never on the server, in streaming's order: the rest of the season, then the next season that isn't specials.
A season with nothing downloaded is passed over, specials only follow specials, and the last special goes on to the first downloaded regular episode.
When the next downloaded episode is in the same season but skips a number (S01E01 then S01E03), Next Up names the first one missing, such as "Episode 2 isn't downloaded", and waits for Play Now with no countdown, as it does when streaming.
It does that only when the gap is certain, and otherwise plays on: across seasons, for specials, when a playable download that could belong to the season has no episode number, and when the file playing may hold more than one episode but Vivid can't tell which.
When Vivid knows which episodes the file playing holds, those never count as missing, but one after them does: after a file with episodes 1 and 2, going on to 4 names episode 3.
Only the file playing is checked this way, so an episode held only inside another download that starts at an earlier number is still named as missing.
Emby and Jellyfin say which episodes a file holds, and downloads made before Vivid saved that play on across a gap.
Silo doesn't say for a download, so a file at least a quarter longer than the episode's listed runtime, or one with no runtime to compare, counts as a possible double episode.
A download whose video or manifest is missing is passed over for the one after it, and another download of the episode playing (from another library, say) never comes next.
On the last downloaded episode there is no Next Up prompt, and the end shows "No next episode is available."
When Vivid has read the season's list since it opened and an aired episode follows, it names that one instead, for example "Episode 5 isn't downloaded".
Next Up looks again as it opens and again before Play Now, so a next download deleted mid-playback (from Downloads in Picture in Picture, or by series monitoring) is never started.
A file that is there but can't be opened shows "Couldn't start the next episode" with Try Again, as a failed streamed autoplay does.
The episode left saves its position, and its watched state once it has reached the completion point, to the offline queue, which is sent at the next download sync or once the connection returns.
The next episode resumes from its own saved offline position (or starts from the beginning when it was already watched on this device, rather than in its credits), starts with the audio the usual rule picks from its own tracks, carries this viewing's audio language and subtitle choice as streaming does, and uses the intro, credits and recap markers saved with it.
Offline Next Up has no backdrop, logo or On Deck, because those come from the server: the name shows as text over black.
Playback that started offline stays offline when the network returns, so the chain keeps playing downloads.
The tvOS On Deck shelf is removed.
Loading and next-episode transitions use four staggered white bouncing dots at screen centre; Reduce Motion keeps them still.

While a video plays, Apple TV publishes it to Now Playing, so it shows on a connected iPhone and in Control Centre.
When the video ends, the player withdraws it from Now Playing instead of leaving a paused, finished item, because tvOS 27.2 has been seen showing a Now Playing badge in the top-right corner when playback stops.
It comes back as soon as playback starts again: the next episode, or Keep Watching.

Apple TV also publishes the title's subtitles there, for the subtitles control in the Apple TV Remote on iPhone, on Silo, Emby and Jellyfin alike.
It lists the tracks the player's own Subtitles menu lists, in the same order, and marks the one showing.
A choice made there is the same as one made in that menu, so it carries to the next episode, can reload playback for a subtitle the server draws in, and turns the second subtitle off with Off.
Two tracks with the same name, and forced tracks, also show their format and flags.
Turning subtitles on without choosing one brings back the last subtitle shown in the series (or the title, outside one), then the one the automatic choice would pick, then a full track in a language from the viewer's settings, their device or the audio.
A title with no subtitles publishes none.
Choosing a track from an earlier episode's list does nothing, while turning subtitles off always applies to the episode playing.
While a stream is being replaced, choices from the remote are refused until it has opened.
Vivid publishes this through the shared `MPNowPlayingInfoCenter` and `MPRemoteCommandCenter`, because Lucid Engine has no `AVPlayer` for an `MPNowPlayingSession`.
Apple documents the options and commands but not when the iPhone shows its control for them, so that still needs checking on an iPhone with an Apple TV.
iPhone and iPad publish no subtitle options, and audio tracks aren't published on any device.

## Playback queue

Open More on a movie or episode, or press and hold an episode card.
On a series or season page, the queue actions apply to the episode shown on Play: they are in More on Apple TV and a full-width iPad, and in Play's press-and-hold menu on iPhone and iPad.
On iPhone and iPad you can also press and hold Play.
Play Next puts the title first and Add to Queue puts it last.
You can mix movies and episodes and add the same title more than once.
Play on a collection or playlist page starts its first unwatched title, or a series' next episode, and puts up to 100 of the titles after it at the front of the queue.
Each series adds its next episode, and the queue stops before a twenty-first series.
That is the episode the series page's Play offers, unless it hasn't aired yet.
An episode that hasn't aired yet isn't queued, even when its file is already there, though Play starts one.
A title listed twice in a playlist plays twice.
With everything watched it starts from the first title.
Play on another collection takes out what the last one left; titles you queued stay, after the new ones.
Starting any other title with ordinary Play takes them out too, so an episode is followed by its own next one.
Next Up leaves queued titles alone during a hold.
A new queue pick can end the hold, but a pick made before a later hold began stays in the queue if the sheet was still closing in the player.
If you switch versions before adding a title to the queue, your audio choice carries over only when exactly one track matches its language and title.
The queue numbers repeats and shows the edition of a title that has more than one, including with Version on Auto.
Each entry keeps its own audio and subtitle picks for that file, including Subtitles Off and downloaded OpenSubtitles selections.
Changing the OpenSubtitles key or profile invalidates queued downloads.
If a refresh removes the selected edition before you queue it, the queue uses the edition now shown and drops the old file’s track indexes.
If an edition disappears during playback preparation, Vivid drops its audio and subtitle indexes before asking the server to start the replacement file.
The player carries your quality setting across queued titles, unless [Mobile Data](#mobile-data) decides the next one.

Choose View Queue there, or open Queue from More in the mobile player or the Queue tab in Apple TV's options panel.
On iPhone and iPad, use Edit to drag titles into order or swipe to remove one.
On Apple TV, select a title and choose Move Up, Move Down or Remove.
Play Now starts that selection and leaves the others in order.
Starting a title with ordinary Play leaves the titles you queued intact.

Next Up offers queued titles before the following episode and follows the usual autoplay and sleep timer settings.
When the queue is empty, the normal Next Up rules apply to the current title.
A [Live channel](../cores/vivid.md#lives-player) is the exception: Next Up offers the channel's own next title, and the queue waits.
If SharePlay starts joining before the player opens, the queued title stays in the queue without starting locally.
A failed or cancelled start leaves the title in place.
Retry it or remove it from the queue.
Downloads, Shuffle, SharePlay and Live channels keep their own playback order.

The queue lives in memory on this device for the active server and profile.
Returning to the profile picker, changing accounts or servers, signing out or quitting the app clears it.
It works with Silo, Emby and Jellyfin and leaves saved playlists unchanged.

## Shuffle

Shuffle, on a series page's Play long-press menu and in its More menu (its own button in the row under Play on iPhone and the Duo), plays every episode of the regular seasons in a random order, each from its start.
Specials are left out, and so are episodes that are missing or haven't aired yet, even with a file.
If any season fails to load, Shuffle doesn't start, rather than quietly leaving that season out.
It always streams from the server: a download plays on in season order through Offline Next Up, not in the shuffled order.
The player follows the order through the usual Next Up prompt and countdown, so audio, subtitles and quality carry on as they do between episodes: the audio language picked in this viewing, then Settings > Audio Language, then English; and quality as autoplay handles it, where Original or a lower fallback quality carries over and otherwise each episode uses Settings' quality.
When subtitles are on (picked in the player, or Settings set to Always) and an episode lacks their language, Shuffle falls back to Settings > Subtitles' languages and then English rather than turning them off.
A subtitle choice saved for the series isn't widened this way: an episode without a match starts with subtitles off, as it does outside Shuffle.
Auto is left as it is, so it never adds English subtitles over English audio.
Subtitles that were off stay off.
If the server can't be reached, answers with an error, or there's nothing to play, an alert says so; leaving the page while the order is gathered cancels it.
An episode that fails to start is skipped: Next Up offers the one after it.
Starting anything else ends the shuffle.
The series' own Play target keeps to the series order, moving on only when the episode it points at is finished.

## iPhone and iPad controls

Mobile playback retains Vivid’s controls, remaining time and pause indicator.
The time on the right shows when the title finishes and how much is left, such as "10:42 PM · 1:02:03 left", with the wording and calculation Apple TV uses; tapping it switches to the full length and back.
The finish time follows the playback speed (the group's during a [Prism](#prism) session) and the position being scrubbed to, moves with the clock while paused, and isn't shown until the length is known.
Where the whole row doesn't fit, as on a narrow iPhone in portrait with the sleep timer and Prism chips both up, only the time left shows.
While playing, controls dismiss after five seconds without interaction.
Holding a control suspends dismissal and releasing it restarts the five seconds.
A tap on the dimmed background hides the controls, except within 1.5 seconds of them appearing: then it restarts the five seconds, so a finger that just misses a centre button, or a quick second tap, doesn't hide them before play or pause can be reached.
Back 10 seconds, play or pause and forward 10 seconds each take taps across an 80-point square around their 44-point circle, so the three targets meet and a tap between or just beside the circles still presses the nearest one instead of hiding the controls.
The progress bar takes touches above and below its 20-point row as well: 10 points above it over the video, 12 above it in the half-folded iPhone Duo's deck, and 12 below it.
That makes the area 42 points tall over the video, where the round buttons end 10 points above the row, and 44 in the deck.
A touch on the row scrubs as soon as it lands.
A touch in the added area scrubs once it has moved 10 points, more sideways than up or down; a tap there restarts the five seconds, so a finger that just misses a button beside the bar neither jumps to another part of the title nor hides the controls.
If the system interrupts a scrub (an alert, a system gesture or the iPhone Duo folding), the preview closes and playback stays where it was.
The time button below the bar is drawn over the added area and keeps its own taps.
Paused playback keeps controls visible until the viewer dismisses them.
Six separate round glass buttons open scrollable anchored Quality, Audio, Subtitles, Song, Chapters and More popovers.
Song starts identifying as it opens and shows the song Shazam finds, with Save to Shazam and Apple Music; see [Song identification](architecture.md#song-identification).
Quality shows the selected mode and compact one-line descriptions; choosing another mode uses the existing quality-change path and preserves position.
The host stays mounted during buffering and reloads, and open popovers pin the controls.
Chapters show names and start times; selection seeks and closes the popover, with no timeline chapter ticks.
More opens a short list: Speed, [Queue](#playback-queue), Sleep Timer, [Continue on another device](#continue-on-another-device), [Watch with Prism](#prism) and Stats, each shown when it applies to what's playing.
Speed offers Apple TV's 0.75×, 1.0×, 1.25×, 1.5× and 2.0×, plus the current speed when it is another value, and is remembered as [Playback speed](#playback-speed) describes.
Holding the video still plays at 2× until released and then returns to the chosen speed, except during a Prism session.
On iPhone, a double-tap skip on the video and the start of that 2× hold each give a light haptic.
The skip's badge adds up double taps on the same side while it's showing: +10s, +20s, +30s.
It starts again at 10 once it has faded or the direction changes, and above 10 its symbol is the arrow without a number.
A skip that moves the title by less than 2 seconds, because it's already at the start or the end, repeats the total instead of adding to it.
Sleep Timer is described under [Sleep timer](#sleep-timer).
Stats shows the live readings Apple TV's Stats tab does (source, media, buffer, network and engine) in one column, and stays open while the video plays.
Both name why the server converts a stream when Vivid knows; see [Why the server converts](#why-the-server-converts).
Choosing a speed or a sleep timer closes the popover.
Audio and Subtitles select available tracks directly, including Off and supported secondary subtitles.
Under the tracks and a divider, the Audio popover holds the audio settings: Audio Delay, Volume Boost, Boost Level, Enhanced Dialogue and, when the engine has a compressor, Night Mode.
Audio Delay is a stepper that moves 50 ms per tap, with the value under its title and a Reset button beside the value while it isn't 0 ms.
During an AirPlay video hand-off these settings are dimmed and disabled, because the receiver plays its own stream.
Boost Level is a menu, dimmed and disabled while Volume Boost is off.
Choosing a track still closes the popover; changing a setting doesn't, and the change applies to the playing video straight away.
The iPhone Duo's deck uses the same popover.
With OpenSubtitles connected in Plugins, the subtitle picker also offers manual title/language search and temporary subtitle downloads.
While a subtitle is on, the Subtitles popover starts with a Subtitle Delay stepper that moves it in 100 ms steps, up to 10 seconds either way, the same delay Apple TV's Subtitle delay sets.
The delay stays for the title you're watching and the next episodes of its series in the same viewing (autoplay, Play Now, Shuffle and the queue), then goes back to 0 for the next thing you open, even the same title again.
Retry, a quality change, another version, AirPlay and a restart of the device's media services keep it.
A queued title or a Prism group's title from another film or series starts at 0, and so does a film after its cinema intros.
Vivid doesn't save the delay: a value saved by an earlier version stays on the device unread, and Reset Playback Settings on iPhone and iPad clears it.
An OpenSubtitles file keeps its own remembered offset instead, as described in [OpenSubtitles](../plugins.md).
On a Silo server with subtitle translation turned on, the Subtitles popover also has Translate Subtitles under Find on OpenSubtitles.
It opens a sheet with the language (Translate to, which starts as the Subtitles language setting, or Vivid's language) and the text tracks that can be translated; tapping a track starts the translation and closes the sheet and the popover.
The translated track appears as its own ticked row, named by its language, with "Translating… 42%" under the name until the server finishes, and a notice says that lines near where you're watching appear first.
Playback carries on meanwhile, and the lines use the same subtitle style, position and delay as any other text subtitle.
If the server turns the request down or the translation fails, a notice says why, and the subtitle that was showing before comes back unless you've picked another one, or Off, since.
Apple TV has the same entry as a menu in the Subtitles shortcut menu, with a Language submenu above the tracks.
Emby and Jellyfin sessions, downloads and an AirPlay hand-off don't have it; see [Silo](../cores/silo.md) for how it works.
Rotate, Lock, PiP and AirPlay remain separate round buttons; the iPhone Duo has no Rotate button.
AirPlay to an Apple TV or a TV with AirPlay hands the title to the receiver, and the controls then drive it; see [AirPlay video](architecture.md#airplay-video).
PiP stays in place but disabled while preparing.
Tapping PiP closes the player straight away, without sliding down, back to the page it was opened from, so the rest of the app can be used while the video plays on in the window.
If PiP can't start, the player stays, or opens again if it had already closed, with a notice saying the video isn't ready for PiP yet or that iOS couldn't start it, and playback carries on.
If Vivid has to rebuild the window for a new picture, for example when playback moves between the native and software video routes, the player opens again instead of playback ending.
The window's restore button opens the player again on the same session, straight away rather than sliding up, so the window's own animation carries the video back; closing the window ends playback and saves progress.
A server Stop or Terminate while the player is closed for PiP ends the session and closes the window.
When Vivid goes to the background while a video is playing, iOS can start PiP by itself, except while an [AirPlay video](architecture.md#airplay-video) hand-off has the title; the player then stays open behind the window, so returning to Vivid puts the video back in the player.
Loading uses four staggered white dots.
On the iPhone Duo's cover screen the controls, the Skip Intro and Skip Credits buttons and the loading dots run under the side status strip, which centres the play and 10-second skip buttons and the loading dots on the whole screen, while the top row stays beside the strip, as the bottom rows and the Skip Intro and Skip Credits buttons do when the camera is at their end of it; see [iPhone Duo](../app-design.md#iphone-duo).
There is no mobile Info pill.

Tap the picture to reveal vertical brightness and volume controls on the left and right.
Drag either capsule up to increase its level or down to decrease it; percentages show the current levels.
These controls support VoiceOver adjustments and stay visible during a drag.
Brightness adjusts the player's screen and keeps the level through Next Up and the next episode, then restores the previous one on exit unless it was changed elsewhere.
If brightness changes externally, the next player adjustment uses that newer level as its restore point.
Volume adjusts the system output through Apple's native volume control and follows the physical volume buttons and Control Centre.
Audio outputs without volume control disable the slider.
System-volume changes require a physical device; Simulator cannot verify them.
The existing hidden-controls gestures, transport buttons and timeline retain their behaviour, apart from the timeline's touch area and the skip badge's count described above.

With VoiceOver or Switch Control on, the controls stay up once they're showing instead of hiding after five seconds, including when either is turned on while they're up; the auto-hide starts again when both are off.
While they're hidden, and while a title loads, the picture is one element named Player controls, and a double tap, or Switch Control's select, shows them.
The escape gesture (a two-finger scrub) closes the player as the Close button does, also on Next Up and beside a playback failure.
From inside an open popover, sheet or the AirPlay route list the gesture belongs to that presentation and doesn't close the player.
Next Up, the failure panel and the half-folded iPhone Duo's deck have their own buttons, so the picture isn't an element there.
Player notices aren't announced.
Nothing changes with both off, and Apple TV isn't affected.
The code is in `iosApp/iosApp/Screens/Player/iOS/MobilePlayerVoiceOver.swift`.

A hardware keyboard controls the player on iPhone and iPad through the same paths as the on-screen controls, with nothing new drawn on screen.

| Key | Action |
| --- | --- |
| Space | Play or pause. |
| Left, Right | Back or forward 10 seconds, as the centre buttons do; holding the key gathers the skips into one seek. |
| Up, Down | System volume up or down one sixteenth, and the controls appear so the volume capsule shows the level. |
| M | Mute: the system volume goes to zero, and M again restores the earlier level (25% if it was already zero). |
| S | Open the Subtitles popover. |
| F | Fit, then Fill, then Stretch, then Fit again. |
| Escape | Close the player, also while loading, on Next Up and beside a playback failure. |

The keys do nothing while a popover, sheet or the AirPlay route list is open over the player, or while a text field such as the OpenSubtitles search is being typed in.
Keys held with Command, Control, Option or Shift are left alone.
Holding Space, M, S, F or Escape acts once.
On iOS and iPadOS 18 to 25 that relies on the system reporting the key press; if it doesn't, a held key can act a second time.
The shortcuts give way to system behaviour, so with Full Keyboard Access on, Tab, Space and the arrows keep moving and pressing the focused control.
They are not listed in the shortcut list iPadOS shows while Command is held.
Volume and mute change the system output only, never the player's own gain, so they do nothing on an audio output without volume control or in Simulator.
F shows no label naming the new mode, unlike a pinch.
The code is in `iosApp/iosApp/Screens/Player/iOS/MobilePlayerKeyboardShortcuts.swift`.
The key routing has unit tests; the shortcuts haven't been tried with a hardware keyboard on a device.

On the iPhone Duo, folding the inner screen like a laptop while it's in portrait moves the video, with its subtitles, above the crease without reloading playback, and puts a control deck below it that stays up.
The deck is built from rounded squares: a full-height close tile; an info card with the poster (an episode shows its series poster), the show and episode line, the title and as much of the synopsis as fits in whole sentences; PiP over AirPlay, dimmed while unavailable; large back 10, play/pause and forward 10 tiles; the timeline; and Quality, Audio, Subtitles, Song, Chapters and More as six equal tiles.
Taps and gestures on the video, the loading dots and the skip buttons stay above the crease.
The player holds portrait while half folded, and the lock button hides.
The deck was checked in the iPhone Duo simulator; see [iPhone Duo](../app-design.md#iphone-duo).

The capsule layout, brightness gesture feedback and control visibility were checked in the iPhone simulator.
Physical brightness, system-volume synchronisation, output-route changes, VoiceOver and iPad layout still need device verification.

Player unlock uses the phone’s physical orientation when a reliable sensor reading is available, except on the iPhone Duo, where iOS turns the screen with the device unless its Portrait Orientation Lock is on, and where the player has no Rotate button; see [iPhone Duo](../app-design.md#iphone-duo).
Mobile Next Up places the continuing preview at the top right and episode information and actions at the bottom left.
Half folded on the iPhone Duo the video keeps filling the top half instead, with the information and actions below the crease.
Play Now is a glass capsule matching the Apple TV detail pages' Play pill, with the autoplay countdown and a round X that closes the player beside it.
Tapping the preview returns to the episode full screen, replaying the last ten seconds if it had ended, or closes the player when there is no playback left to return to.
Preview sizing reserves room for the actions.
On iPhone the preview keeps a fixed size, while on iPad and the iPhone Duo it grows with the screen; [Playback architecture](architecture.md#mobile-presentation) has the sizes.

## Continue on another device

While a movie or episode is playing, choose **Continue on another device** in More on iPhone or iPad, or Info on Apple TV.
Keep Vivid open and go to Home on the other device within 60 seconds.
Unlock the same profile on the same server and iCloud account, check the title and choose **Continue on this device**.
The first device to accept claims the offer.
You can withdraw the offer with **Cancel handoff** in the original player until Vivid starts confirming the switch in iCloud.
Once confirmation starts, the cancel option disappears and the sending player temporarily blocks seeks.
If iCloud cannot confirm the outcome, Vivid stops retrying after 20 seconds or a profile change and skips the uncertain final progress write.
Playback may need to restart from the last saved position.
The receiving device has ten extra seconds to collect a confirmation that iCloud saved before the offer expired.

Vivid takes a fresh position when you accept and requests the same edition, speed, audio and primary subtitle selection.
The original player waits for playback to advance on the other device before closing.
If either player closes during acceptance, its final progress report waits for confirmation of which device owns playback.
If a request expires or the edition is unavailable, keep watching on the original device.
The devices need a connection to iCloud and the server, which must allow both streams during the switch.
Downloads, local-only or secondary subtitles, Picture in Picture, AirPlay video, Prism sessions, time-limited Choose for me picks and queues do not transfer.
Forced lines Auto shows with no language chosen don't stop a transfer: an embedded text track goes with it, and a picture-based one or a server's file is left off.
After a successful transfer, Next Up uses the receiving device’s own queue.
Subtitle Delay starts at 0 there.

## Cinema intros

Cinema Intros plays an Emby or Jellyfin server's trailers and pre-rolls before a movie, as those servers' own apps do.
It is a toggle in Settings > Playback, in the first group, off by default and saved per device and profile like the other playback preferences; Reset Playback Settings on iPhone and iPad turns it off again.
The toggle only shows while the signed-in server is Emby or Jellyfin: Silo has no intros to play.
blurbery approved the setting, the badge and the Skip controls on 16 December 2026.
While playback is held after a call or lost headphones, an intro that ends or fails loads what follows paused, and Skip still plays it.

While it is on, opening the player on a streamed title first asks the server for the item and its intros, with three seconds for both answers.
Vivid doesn't know what kind of title it is until the item answers, so every such start waits for that one request, episodes and extras included, and anything that isn't a movie about to start from its beginning then loads as usual.
A movie with intros plays them in the server's order, at most ten, and then starts as it was asked to, with the file, audio and subtitle picks from its detail page.
No answer in time, an error or an empty list goes straight to the title.
Nothing is asked, and no intros play, before a start at a given position (Continue Watching), a download, a shuffle, a Prism session, a title started while an AirPlay route is chosen, or a title reached through Next Up or On Deck inside the player.
A movie with a saved resume point plays without intros unless Start Over was chosen.

While an intro plays, a badge sits bottom right where Skip Intro does, reading "Trailer 1 of 2" or "Pre-roll 2 of 2" (just "Trailer" or "Pre-roll" for a single intro) and "Up next:" with the movie's title.
Skip moves to the next intro, or to the movie after the last one, and Skip All, shown while another intro follows, goes straight to the movie.
On Apple TV Skip takes focus as Skip Intro does, so Select skips; on iPhone and iPad the buttons also show while an intro is loading.
An intro that ends moves on by itself.
One that fails to load or play goes straight to the movie without an error, leaving out the intros after it, so intros can't keep the movie from playing; an intro's session start is given 15 seconds.

An intro is never reported.
Its session is only kept alive (`/Sessions/Playing/Ping`) and then ended the way a load that never reached its first frame is: Emby gets no report and only has a transcode cleared, and Jellyfin gets a `/Sessions/Playing/Stopped` marked `Failed`, with no position, which retires the session without saving watch state.
So an intro writes no progress, no resume point and no watched state for the intro or the movie, and sends nothing to MDBList, Simkl or Trakt.
The movie's own reports start at its first frame as usual.
Next Up, On Deck, skip markers and the AirPlay button are left out during an intro, and an intro's end isn't the end the sleep timer's End of Episode waits for.
Choosing an AirPlay route during an intro skips the rest and hands the movie over as usual, and a Prism session that arrives loads the group's title over the intro; Watch with Prism during an intro shows a "Not Yet" notice saying Prism can start once the movie begins.

The policy, parsing and both lookups are covered by `iosApp/Tests/CinemaIntrosTests.swift`, with the player's moves through a queue of intros.
Cinema Intros hasn't been played against a live Emby or Jellyfin server with intros configured, on any device.

## Playback speed

A speed picked during an episode on iPhone, iPad or Apple TV is remembered for its series, beside the [audio and subtitle choices](#audio-selection-and-startup).
It applies to every later episode of that series, including the next episode, the playback queue and downloaded episodes offline, and to nothing else.
Picking 1.0× forgets it and also sets the saved speed to 1.0×, so the next episode plays at normal speed.
A speed picked while a title is still loading shows at once and is saved when that title opens, and is dropped if the load fails or another title is chosen instead.
A film has no speed of its own: a speed picked during one is the saved speed, which films and every series without a choice start at.
Vivid gives the engine the speed before it opens a title, so playback starts at it rather than changing after the first sound.

The group's speed in a [Prism](#prism) session wins, then a speed brought by [Continue on another device](#continue-on-another-device), then the series' speed, then the saved one.
A group's speed, a transferred speed and the temporary 2× while holding the video are never remembered.
Reset to defaults in the player's Audio or Subtitles menu forgets the series' speed from the next start, and Reset Playback Settings on iPhone and iPad forgets it for every series of the profile, on its other devices too.
Series speeds follow the saved profile to its other devices through [private iCloud](../server-connections.md#playback-choices-that-sync).

## Sleep timer

The sleep timer is in More on iPhone and iPad and in the Video tab on Apple TV, with Off, 15, 30, 45 and 60 minutes, and End of Episode, After 2 Episodes and After 3 Episodes while an episode plays, streamed or downloaded.
A timed choice pauses playback when it runs out, stops a Next Up countdown that was about to start the next episode, and keeps a next episode that was still loading paused until Play is pressed; it keeps counting across episodes and while paused.
End of Episode lets the episode play to its end and then stops there, and credits that would have opened Next Up play through; credits that Auto-Skip Credits skips are still skipped, as that setting is left alone: Next Up shows with no countdown, and Play Now still starts the next episode.
It turns itself off when the episode ends, or when Play Now moves on before that, so it never carries over to the next episode.
After 2 Episodes and After 3 Episodes count the episode playing as the first.
Each episode counts once, when it plays to its end or when Play Now, autoplay or a pick from the queue moves on from it.
Reloading an episode or changing its quality doesn't count, and neither does a next episode that failed to start.
Until the last episode, Next Up counts down and plays on as usual; the last one stops exactly as End of Episode does.
A movie played from the queue isn't counted and doesn't stop the timer, which waits for the next episode.
Choosing an episode count again, or another one, starts over from the episode playing.
In a Prism group, the group moving to another title also counts as finishing an episode, except on the last one, where the group's move leaves the timer on as it does End of Episode.
Auto-play next itself is left as the viewer set it.
Once the timer has stopped playback Apple TV can go to sleep by itself, while an ordinary pause keeps it awake; see [Player engine](../cores/player-engine.md#video-and-presentation).
A hold on playback after a call or lost headphones doesn't change the timer, and the timer never ends a hold.
Still Watching (Settings > Playback, off by default) stops autoplay when nobody is there: after 3, 5 or 8 titles have started by themselves without a press or touch between them, Next Up waits with Play Now and no countdown, and Apple TV can sleep.
Any press starts the count again, on the remote, the screen, a keyboard, the Lock Screen, headphones, Picture in Picture, an AirPlay receiver or an iPhone or iPad controlling the Apple TV.
Live and Prism are never stopped, and while the sleep timer runs it decides alone.
While a timer runs, a moon chip shows the time left, "End of Episode", "End of Movie" or the episodes left, such as "2 episodes left", in the time row on iPhone and iPad and at the top right of the transport on Apple TV.
The timer lasts until the player closes, carrying on while Picture in Picture plays after the player has closed for it, and is never saved.
When a movie has a queued successor, End of Movie stops autoplay at the end of the film.
Without another queued title, a movie stops on its own.
A downloaded episode offers it too, since it plays on to the next downloaded episode, and it holds that next download in the same way.

## Prism

Prism is Vivid's Watch Together.
It uses Apple's SharePlay (`GroupActivities`), so people in a FaceTime call, or invited from Messages, watch the same title together on iPhone, iPad, the iPhone Duo and Apple TV, with no relay server of Vivid's.
Each person plays the title from their own Silo, Emby or Jellyfin server, which can be a different server from everyone else's.

Watch with Prism, with the `shareplay` symbol, is a row in the player's More popover on iPhone, iPad and the iPhone Duo (the half-folded deck's More tile opens the same popover), after Sleep Timer.
On Apple TV it's a row in the Video tab's Sync column, under Sleep timer.
During a session the row reads Leave Prism, and a chip reading "Prism · N watching" (N counts everyone, this device included) sits beside the sleep timer's moon chip: in the time row on iPhone and iPad, and under it at the top right of the transport on Apple TV, where it takes no focus.
Without a FaceTime call, iPhone and iPad open Apple's SharePlay sheet to pick people, and Apple TV shows a notice asking for a FaceTime call first.
blurbery approved this placement on 16 December 2026.

### What is shared

The SharePlay activity, `PrismActivity`, carries only the title's canonical metadata (`PrismTitle`): movie or episode, the TMDb, IMDb and TVDb IDs, the season and episode numbers, the title, the series title, the year and the sharer's running time, with a random session ID.
For an episode the IDs are its series', which every server matches more reliably than episode IDs.
The running time is shared in whole seconds.
Server addresses, logins, tokens, user and profile IDs, server item and file IDs and anything else about a library are never sent, and every value is checked and trimmed (`PrismTitle.sanitised()`) before it is sent and after it arrives.
The privacy policy describes this under Watch with Prism (SharePlay).

### Finding the title

When a session arrives, `PrismContentResolver` looks the title up on the active server in this order: TMDb ID, IMDb ID, TVDb ID, then the title and year (a year either side).
A TMDb ID is first tried against the library index that [Studios & Networks](../apple-tv-browsing.md#studios--networks) saves, which needs no catalogue search; a hit still reads that item's details from the server.
Otherwise Vivid searches the server for the title and reads the details of the eight likeliest results to compare their IDs, so a title matches by ID even when the search found it by name.
A result whose IDs say it is a different title, such as a remake with the same name, never matches by name, and two titles with the same name and no year to tell them apart match neither.
An episode is found through its series and then its season and episode numbers.
Each server answers through its own routes; see [server connections](../server-connections.md#prism).
A server whose metadata language gives a title another name can only match it by ID.

When the title has several versions that are different cuts (running times more than 20 seconds apart), Vivid plays the one whose running time is closest to the sharer's; versions of one cut, such as a 4K and a 1080p file, are left to the viewer's quality choice.
If it still differs by more than 20 seconds (a Theatrical cut against an Extended one, say), a notice says so, and while the session runs a Version row in More (Video on Apple TV) lists the versions with their running times to switch to another, which reloads at the group's position, keeps this viewing's quality and automatic subtitles, and then takes up the group's play or pause and speed again.
The row lists only the versions of the title the player is showing, so it is hidden while the group's next title loads.
For a time-limited movie or episode from Choose for me, Prism hides the Version row to keep the selected file.
If a group pins a different cut of the same title, Prism leaves the group and keeps the local stream playing.
When the server lists no version durations, only the title's runtime in whole minutes, the warning allows a minute more.

A session that opens Vivid from FaceTime waits for the saved login to be read before deciding anything.
When Who's Watching or a profile PIN is in front of the library, or nobody is signed in, the join waits instead of failing: a short banner over the picker or sign-in says "Choose a profile to join Prism" or "Sign in to join Prism", and once a profile is chosen or the viewer signs in, Vivid finds the title and joins by itself.
The banner takes no touches or focus, and a join still waiting after 15 minutes leaves the session quietly.
While Who's watching waits for an open video on iPhone and iPad, those 15 minutes start once it can show.
If the library is locked again later in the session, the group's next title loads as soon as it's unlocked.
If the title isn't on the viewer's server, or the server couldn't be reached, Vivid says so instead of joining: as a notice when the player is open, so playback carries on untouched, and otherwise as an alert, with Try Again when the server couldn't be reached.

### Keeping in step

Vivid plays through Lucid Engine rather than `AVPlayer`, so it can't use `AVPlaybackCoordinator`.
`PrismSyncCoordinator` runs `PrismSyncEngine`, a deterministic state machine, over a reliable `GroupSessionMessenger`.

- Every play, pause, seek, speed change and title change the viewer makes is a new group state with a revision; the highest revision wins on every device, with ties broken the same way everywhere, so there is no leader to lose.
- States carry the sender's clock time, and each device estimates the others' clock offsets from timed pings, keeping the sample with the shortest round trip, so a state that took a while to arrive still lands at the live position.
  A state that arrived before the first ping was answered is read again as soon as one is.
  A device that passed a state on before it knew the writer's clock passes on its corrected copy too, so someone who took the state from it stays in step even after the writer leaves.
- Drift under 0.4 seconds is ignored as jitter.
  Up to 2.5 seconds the player plays 5% faster or slower until it is within 0.15 seconds, and beyond that, or while compressed audio passes through or AirPlay has the title, it seeks.
  A seek that is still landing counts as buffering, and each corrective seek that doesn't bring the player into step waits twice as long before the next, so a stream that is slow to seek isn't sought over and over.
  Nothing is corrected while buffering, or for 1.5 seconds after a change is applied (corrections resume as soon as buffering ends if it ran longer), or while the viewer is paused on their own device.
  A device that plays while the group is paused, through a path that isn't the viewer's (a retry, say, or a recovery reload resuming by itself), is paused again at the group's position.
  A device paused by a call, Siri or an alarm, or because its headphones went away, doesn't pause the group, and is held until the viewer presses Play there, in the player or in the Picture in Picture window.
  A device the viewer had already paused in the player when the call came is held only until the call ends.
  Headphones that go away while the device is still loading its title hold it until the viewer presses Play, like a device that was playing.
  Prism sees a hold the moment it begins, not at the next tick, and nothing is sent or applied because of that.
  While a device is held on the group's title and the group is playing, the group's play and position aren't applied there, and nothing is kept to apply later.
  The group's Play is checked against the hold again as it is carried out, so a hold that begins while a seek ahead of it is applied still stops it.
  It still takes the group's speed and follows a group pause.
  Drift correction leaves a held device alone.
  The group's new title still loads on a held device, but it opens paused and the hold stays.
  The group's Play isn't applied to that title even if the call ends before its first picture, until the viewer's own action there or a new state from the group.
  That is so whether the group asked for the title during the call or just before it began.
  Playback of the outgoing title while the new one loads cannot release the group's held Play.
  A renewal or a reload to reach a seek outside the current stream opens paused during a hold.
  Keep Watching after the end, Play Now and a pick from the queue are the viewer's own and end the hold at the press, so what follows runs as with no hold.
  When Next Up or Play Now changes the title here, Prism checks the start again after looking up the title.
  If a hold began during preparation or the lookup, even one that has since ended, Prism announces the title paused unless the viewer pressed Play again.
  A Play refused because the device is held, such as the resume after committing a timeline selection that began while playing, or a Silo remote command, isn't sent to the group; the seek of that selection still is.
  A pause or a speed change the viewer makes there while it is held is sent at the group's position, so the stale position of the held player doesn't rewind everyone.
  The viewer's next Play there resumes a paused group from the group's position too and asks the device to seek there.
  Until the device is seen at the group's position, a pause or speed change from it still goes out at the group's position, so a seek that never landed can't rewind everyone.
  Applying the group's state there meanwhile, a new state from someone else or the reapply after a reload, only asks for another seek and doesn't count as seeing it there.
  A held device that a group pause moved to the pause position is seen there while still held, so its Play doesn't seek again.
  A Play after a hold the group played on through also moves the device to the group's position.
  A device whose hold ended with the call stays paused until the viewer presses Play or the group next changes its state, as with a viewer paused on their own device.
  Unlike a viewer paused on their own device, a reload there that reaches its first picture doesn't take the group's Play from before or during the call, and a device that was stopped on an error isn't renewed by it.
  An action of the viewer's that changes nothing for the group, such as a seek in the old title while the group's title loads, doesn't end that either.
  When the viewer presses Play, nothing is sent to a group that is already playing, and drift correction keeps the device in step after it joins.
  See [Interruptions and lost headphones](../cores/player-engine.md#interruptions-and-lost-headphones).
  Someone whose reply to a late joiner went astray answers the joiner's older state with the current one, so nobody is left playing on their own.
- Only the viewer's own actions are sent: on-screen controls, the remote and keyboard, the system's media controls, Picture in Picture's buttons and Silo's remote commands, though not an administrator's, which stay with this device's server session.
  Auto-Skip Intros, Auto-Skip Recaps and Auto-Skip Credits count as the viewer's own seeks, so the group skips with them; skipped only on one device, drift correction would pull it straight back.
  A pause or a speed change made while the group's next title is still loading keeps the group's position, and a seek in the old title isn't sent.
  Actions in something that isn't the group's title, with nothing of the group's on its way, aren't sent at all.
  Every load and reload in the player (a seek outside the loaded stream, a quality or track change) takes up the group's state again once it has started.
  Changes applied from the group never are, and an action that wouldn't change the group's state (Play while the group plays, or a seek to where it already is) is dropped, so seeks and pauses can't bounce between devices.
- Someone who joins late asks for the state and goes straight to the live position once their copy has loaded.
  Until it arrives they never offer their own position while others are in the session, so a slow join can't pull everyone back to the start.
  Their copy opens from the start rather than their own resume point until the group's position arrives.
- When the group moves to another episode (Next Up, Play Now or autoplay on anyone's device) everyone else finds it on their own server and loads it in the open player.
- A player stopped on its Retry screen, such as a Silo session the server ended during a long pause, is loaded again with a fresh session at the group's position when the group plays, instead of waiting for the viewer to press Retry.
  Tries that fail wait 5, then 10 seconds before the next, and after three the viewer's own Retry is left.
- Someone leaving takes nothing with them, because every device holds the whole state, and they can rejoin.
- Closing the player, or Leave Prism, leaves the session; the others keep watching.
  On iPhone and iPad the player closing for Picture in Picture doesn't: the session carries on in the window and after the player is brought back, and is left when the window or the player is closed.

While a session runs the group's speed applies without replacing the viewer's saved speed.
When the session ends, Vivid restores the speed from handoff if present, otherwise the [series' speed](#playback-speed), otherwise the saved speed.
During the session, choosing a speed then changes the group's speed and not the saved one or the series' one, and the hold for 2× on iPhone and iPad is off.
When the group moves to another episode, the session's SharePlay activity moves with it, so someone who joins after that is offered the episode the group is on.
When the Sleep Timer stops playback, timed or at the end of an episode, this device leaves the session, so the group's next action or episode can't start it playing again; everyone else watches on.
Without a session none of this runs, and playback, the Sleep Timer, AirPlay, Picture in Picture, external displays, skip markers, subtitle and audio delays and progress reporting behave exactly as before.

SharePlay needs the `com.apple.developer.group-session` entitlement, which `iosApp/Vivid.entitlements` and `iosApp/VividTV.entitlements` (and their personal variants) hold, so a signed build needs the Group Activities capability on its App ID.
On iPhone and iPad the activity can move to an Apple TV, which runs the same activity in Vivid for Apple TV.

The code is in `iosApp/iosApp/Playback/Prism/`, with the player's side in `iosApp/iosApp/Screens/Player/PlayerViewModel+Prism.swift`.
`PrismTitleTests`, `PrismClockSyncTests`, `PrismSyncEngineTests`, `PrismSyncCoordinatorTests`, `PrismContentResolverTests` and `PrismPlayerIntegrationTests` cover the metadata and its privacy guarantee, the matching order, versions and missing titles, the clock and drift arithmetic, the state machine, echo suppression, late joins, buffering, leaving and rejoining, and teardown, on iPhone and Apple TV.
A debug launch argument (`-VividPrismPreviewParticipants 3`) shows the session interface without a call.
With it, the chip and the More rows were checked on iOS 27.2 simulators: the iPhone Duo's cover screen in portrait and its inner screen in landscape, and an iPad Pro 13-inch.
Without a FaceTime call, Watch with Prism opened Apple's SharePlay sheet, which the simulator then closed because it has no people picker.
The half-folded deck (it shares the time row and the More popover), the iPhone 18 Pro and the Apple TV layout and focus weren't looked at on screen.
A real SharePlay session needs physical devices in a FaceTime call, which the simulator can't make, so the sync between devices can't be checked there.
On 22 December 2026, blurbery reported having used it with no issues; the devices, system versions and servers weren't recorded, and the timing between devices hasn't been measured.

## Quality controls

Settings and the in-player controls offer five choices when the source supports quality changes:

| Choice | Behaviour |
| --- | --- |
| Auto (Recommended) | No selected bitrate ceiling; use the existing compatibility pipeline. |
| Original Quality | Preserve the source without transcoding; requires compatible playback and sufficient bandwidth. |
| 4K (80 Mbps) | Resolution/bitrate ceilings; one buffering fallback to a 20 Mbps ceiling. |
| 1080p (10 Mbps) | Resolution/bitrate ceilings; one buffering fallback to a 4 Mbps ceiling. |
| 720p (4 Mbps) | Resolution/bitrate ceilings; one buffering fallback to a 1.5 Mbps ceiling. |

The captions are compact single lines inside the open controls, such as “If buffering: up to 20 Mbps.”
The closed Settings Quality row shows only the selection.
These are ceilings, not promised output bitrates or forced encoding targets; the provider may choose a lower bitrate or resolution.
On Apple TV HD, Emby and Jellyfin also apply the device's decode limits to every choice, including Auto and Original, so 4K, HEVC and other video outside them is transcoded rather than played as the original file (see the [Emby](../cores/emby.md#playback-and-settings) and [Jellyfin](../cores/jellyfin.md#playback-and-limits) guides).
On Apple TV 4K, iPhone and iPad without AV1 hardware, Silo, Emby and Jellyfin apply the AV1 software limit (1080p, 30 fps, 3 Mbps) to every choice in the same way, so AV1 outside it is transcoded even on Original (see the [Silo](../cores/silo.md), [Emby](../cores/emby.md#playback-and-settings) and [Jellyfin](../cores/jellyfin.md#playback-and-limits) guides).
Emby and Jellyfin do the same with XviD and DivX video over 1080p, 30 fps, 8-bit or 20 Mbps on every device.
This is pause-and-reload recovery, not seamless adaptive streaming.

The three capped modes are opt-in and local to the device/profile.
After eight continuous seconds of eligible buffering with less than one second buffered ahead, a mode can request its lower ceiling once.
Playback must already have started, and the active quality must match that mode.
Startup, pause, seeking, scrubbing, offline/audio-only playback, errors, an in-flight quality replan and the last ten seconds of a known-duration item are excluded.
Recovery or an ineligible phase cancels the timer.
Source, position and selected tracks use the existing session/recovery path; the lower temporary ceiling does not overwrite the saved maximum.
Original, Auto and older saved presets are not silently enrolled, and failed or rejected changes cannot trigger an unrelated fallback.

On a hot device (thermal state `.serious` or worse), a picture larger than 1080p that is being decoded on the processor is swapped once for a 1080p transcode of the same file, unless the stream is already on the 1080p or 720p mode; the transcode isn't carried to the next episode and doesn't enrol the item in a buffering fallback; see [Device heat and Low Power Mode](architecture.md#device-heat-and-low-power-mode).

The next episode only inherits Original or a capped mode (including a buffering fallback), and not when [Mobile Data](#mobile-data) decides it.
On Auto or another Settings quality it resolves its quality afresh, exactly as pressing Play on it would, so Auto plays each episode's best version (4K or 1080p) directly instead of being pinned to the previous episode's resolution and transcoded down to it.
On Apple TV HD, Emby and Jellyfin still transcode a version beyond the device's decode limits, such as 4K, so Auto doesn't play it directly there.
On Auto and Original, a file picked by hand or resumed from Continue Watching is asked for without its resolution, so the server doesn't shrink a file that is taller than its label (Silo calls a 2560x1440 file 1080p) and the player marks Auto or Original.
On an older saved preset, from before the capped modes, a file picked by hand is still asked for at its own resolution.
Silo's v2 API leaves Original out of a plan's qualities, because it plans Original as Auto, so Vivid keeps the choice itself: Original stays marked in the player and carries to the next episode, even when the server has to convert the file.

When a title has more than one edition (cut), Vivid settles the edition first, and quality only picks the version inside it.
A title opens on the edition you picked for it before, then the one a part-watched or finished title was last played on, then Standard, then Theatrical, then the server's first.
On a series or season page, the episode list says which edition was last played when it names one, because Play resumes from the list's position and the episode's own details can be older.
Picking a file in the Version menu picks its edition, for that film or, on an episode, for the whole series: episodes that don't have it use the rest of the order.
Choosing an edition in the iPhone and narrow iPad tiles does the same and puts Version back on Auto, so no file is pinned.
A page stays on an edition chosen there even with the server away and only another edition downloaded.
Auto in the Version menu keeps the edition and lets quality choose the file in it.
The pick stays on this device for the saved profile, isn't synced, and goes when the profile is deleted.
Watching another edition of a film moves the pick to it once the server has its position, or it's finished.
A pick made while the server is still answering a report sent before it, such as the last one as the player closes, stays.
On Silo, if the server says another edition of a film was watched since the pick, on another device say, that edition counts instead; a series' pick can't follow the profile, because Silo keeps no edition for a series.
Emby and Jellyfin don't say which edition a part-watched title was played on, so when Vivid doesn't know it either, the title opens on the best fit across all its files, as a title with one edition does.
A start from Home, Siri or a link plays the edition in progress.
Next Up and Shuffle play the series' edition, and a queued title keeps the edition its page showed.
A quality change during playback stays in the edition that's playing.
If Silo answers a start with a file of another edition, Vivid ends that session and asks for the edition's other files, then plays the other edition from its own place, or from the beginning.
A shuffled episode always plays it from the beginning.
A quality or track change answered that way is refused and playback carries on; a recovery ends at Retry.

Every server keeps one saved position for a title, and it belongs to the edition it was made on.
Pick another edition and Play reads Play, starts it from the beginning and offers no Start Over; pick the first one again and Resume comes back.
Another version of the same edition keeps the position.
The queue, Next Up, links and downloaded copies follow the same rule.
Vivid reports nothing for the other edition until it has played for 30 seconds and is past the first 5% of the title, or has reached the completion point, so looking at it and going back keeps your place.
Each position is checked as it's sent, so seeking back near the start later in that viewing doesn't clear anything either.
The 5% is every server's default minimum: Silo ignores a position before it, and Emby and Jellyfin clear the one they have.
Handing it to an AirPlay receiver in that time doesn't change this: neither session gives a position until then.
Once the server has the new edition's position, going back starts the first one from the beginning.
Vivid keeps the last position of each edition on the device, because Silo names the last file started, even one closed straight away, and Emby and Jellyfin name none.
The server's position belongs to the edition whose own is nearest, within 30 seconds, so a report the server passed over changes nothing and a title watched further elsewhere isn't misread.
When Silo names another edition than that one, only the unchanged position counts: one that's merely close was reached in the edition Silo names, on another device say.
An offline viewing the server hasn't heard of yet keeps its own place for its edition; when the server's place is of the same edition, the further one counts.
When the edition isn't known, such as a title last watched in another app on Emby or Jellyfin, or one whose file has been removed, every edition offers Resume.
Known limit: Emby and Jellyfin don't tell Vivid their minimum, so on a server set above 5% another edition closed between 5% and that minimum clears the saved position.

[EditionState](../../iosApp/iosApp/Screens/Detail/Core/EditionState.swift) holds these rules for title pages and the player, and [EditionMemory](../../iosApp/iosApp/Screens/Detail/Core/EditionMemory.swift) keeps the picks and the edition of each place.
They are saved with every progress report, in a settings store of their own that iCloud preference sync ignores, and stay on this device.

When a title has more than one file, a file picked on the detail page is the one the player asks for.
If that file is no longer on the server the usual rule applies, and Silo can still play a lower file when the picked one can't play directly on the device.
Otherwise the detail page shows the edition's highest quality file within the Settings quality, and between files of the same resolution the one with the higher bitrate.
The player and the detail page rank 1440p between 1080p and 4K, and 8K above 4K.
With the 4K setting, both choose a 4K file over an 8K one; Auto and Original don't limit the resolution.
They use the height for a size such as 1440x1080, which counts as 1080p.
When no file has a recognised resolution within the cap, both prefer a file with an unknown resolution over one known to exceed the cap.
A part-watched title shows the file it was last played on instead, which only Silo reports.
A finished or unstarted title has no remembered file, so a better file added to the server since the last viewing is picked up.
The player follows the same rule with two differences: a start from Continue Watching resumes on the last-played file when the title has one, and with Original, 4K or a capped quality set, any other start takes the best fit for that quality before the last-played file.
For a movie or single episode from Emby or Jellyfin, Auto at Original quality downloads the file shown in Download Options, using the same rule as the detail page.
Silo chooses the file when Version is Auto.

When playback carries its quality into another load (the next episode, a retry, a seek reload or a renewed or recovered session), it also repeats the bitrate ceiling that playback actually ran with.
The ceiling is never re-derived from the carried quality's name, which previously turned an uncapped 1080p preference into a 10 Mbps ceiling (and Auto on a 720p file into 2 Mbps) and made the server transcode files it had been sending untouched.
A new in-player choice still sets its own ceiling, and an offline item hands the next episode the saved Settings ceiling.

Playback preferences remain local per device/profile, apart from [series choices and the spoiler options](../server-connections.md#playback-choices-that-sync).
Lucid Engine sizes its packet cache for each device, from 272 MiB on Apple TV HD and 3 GB iPhones and iPads to 512 MiB on 8 GB devices, with a back buffer that keeps a 10 second skip back of an 80 Mbps remux in memory on Apple TV 4K and on iPhones and iPads with 4 GB or more; on Apple TV it also reads at most 60 seconds ahead (see [Buffering and quality](../cores/player-engine.md#buffering-and-quality)).
Settings shows Automatic buffering and omits the unused lossless-audio toggle.
AC-3 and E-AC-3 use compressed output at normal speed; other formats use decoded PCM.
Receiver output requires device verification.
Settings > Playback > Audio holds Audio Language, Volume Boost (125%, 150%, 175% or 200% of the standard level) and Enhanced Dialogue, which lowers music and effects so voices stand out.
It also holds Night Mode, which turns loud sounds down and quiet sounds up, but only when the linked engine has a compressor; Lucid Engine 0.5.3, which the app pins, has one, so the switch is shown; with 0.2.0 and earlier it is not.
While any of these enhancements is on, AC-3 and E-AC-3 are decoded at every speed, so Dolby Atmos plays as surround sound; see [Volume Boost and Enhanced Dialogue](../cores/player-engine.md#volume-boost-and-enhanced-dialogue).
Changes apply straight away, including to a video that is playing.
Audio Delay, from −2000 to +2000 ms in 50 ms steps, is set only in the player and saved like the other playback settings; see [Audio Delay](../cores/player-engine.md#audio-delay).
Settings > Playback > Theme Music, right after Audio, holds Play Theme Music, on by default, and its Volume, from 5% to 100% with 30% as the default.
iPhone and iPad set the volume with a slider in 5% steps, and Apple TV with a menu of the same steps, which also lists any other saved value.
Both are saved per device and profile like the other playback preferences, and Reset Playback Settings on iPhone and iPad turns Theme Music back on at 30%.
Vivid reads the playback preferences again as soon as the server or profile changes, on iPhone, iPad and Apple TV, so a details page, the theme music and the next video follow the new viewer's quality, theme music and spoiler choices without Settings or the player being opened first.
If you delete the saved profile and add it again, Vivid reloads its settings even if nobody else signed in between.
While it is on, a movie, series, season or episode page plays the title's theme song from the server (Silo, Emby or Jellyfin) quietly in the background, as described in [Detail pages and validation](../app-design.md#detail-pages-and-validation).
The Intro & Credit Skipper toggle controls the public TheIntroDB and IntroDB lookups.
Auto-Skip Intros, Auto-Skip Recaps and Auto-Skip Credits are separate switches, all off by default, and stay available while it is off.
Auto-Skip Recaps was part of the intros switch, and copies its choice the first time.
Hide Episode Spoilers is a menu, off by default, that blurs the preview and scrambles the description of episodes the viewer hasn't watched, keeping the episode title readable, in the series, season and episode page lists on iPhone, iPad and Apple TV, for Silo, Emby and Jellyfin alike.
Later Episodes covers the episodes after the viewer’s current position, and is what the switch in earlier versions did, so anyone who had it on keeps it.
All Unwatched covers every episode not marked watched: the one the viewer is up to, part-watched ones, upcoming ones and Specials too.
What to Hide, under it, chooses Images and Descriptions (the default), Images Only or Descriptions Only.
With Later Episodes, the position is the episode in progress, otherwise the first unwatched episode of the season the viewer is up to, or the episode the series page's Play offers when that's further on; watched, in-progress and current episodes stay readable, Specials are never covered, and opening a covered episode shows its page as normal.
A viewer who has watched every available episode is up to the season's next [upcoming episode](../cores/silo.md#upcoming-episodes-in-a-season) on Silo, so only the upcoming ones after it are covered.
Hide Episode Titles Too, below those and off by default, shows a covered episode as its number, "Episode 5", instead of its title.
It dims while Hide Episode Spoilers is off, keeps its own value, and has no effect until that is on again.
It covers the same page lists, the episode named under Media Information on the iPhone and iPad series page, Choose Episodes when downloading, the Calendar and, on iPhone and iPad, [New Episode Alerts](../app-design.md#navigation-and-saved-lists), and VoiceOver reads only the number too.
The Calendar doesn't know how far the viewer is, so it hides the name of every upcoming episode.
Top Shelf, the widgets, the Downloads list and an episode's own page keep the title, and so does Home unless Hide on Home Too is on.
Hide on Home Too, off by default, covers unwatched episodes on Home's rows, their See All pages and the Spotlight.
It needs All Unwatched and dims without it, because Home's rows don't say how far through a series the viewer is.
A card is blurred only when it shows the episode's own still: Continue Watching and Next Up normally show the series background, which stays sharp.
Newer Silo servers say whether an image is a still (`poster_is_episode_still` and `backdrop_is_episode_still`); on an older one Vivid takes an episode's backdrop as its still, and on Emby and Jellyfin the image link names the item it belongs to.
While What to Hide covers images, a Spotlight slide that would show a still shows the poster instead, or no artwork when the poster is a still too.
While it covers descriptions, the Apple TV Spotlight leaves the episode's description out.
With Hide Episode Titles Too on as well, those cards and Apple TV's Spotlight line show only the season and episode numbers, and the iPhone and iPad Spotlight names the series.
Marking an episode watched or unwatched on its card uncovers or covers it straight away.
While titles are hidden, a covered episode's menu has Reveal, which shows its title, preview and description until the page is closed.
An upcoming episode has no menu, so it has no Reveal.
A hidden episode added to the queue, from its card or from Play or More on its series or season page, is listed there by season and number only.
These choices are saved for the server and profile and follow it to its other devices through [private iCloud](../server-connections.md#playback-choices-that-sync), and Reset Playback Settings puts them back to their defaults on all of them.
[Live](../apple-tv-browsing.md#live) follows them too, and covers every unwatched episode with either choice, because a timetable doesn't say how far the viewer is.
The softened preview is the still decoded at 64 by 36 points (multiplied by the screen scale) and blurred once in the image pipeline, then cached like any other decoded image, so no blur filter runs per frame and the full-size decode is skipped; if the blur cannot be produced the card shows its placeholder rather than the sharp still.
Search, the player, Top Shelf and the widgets are unchanged by any of these settings, and so is Home unless Hide on Home Too is on.

### Why the server converts

Delivery in Stats says how the stream arrives: Original HTTP, Remux, Remux HLS or Transcode HLS.
An Emby or Jellyfin transcode is Remux HLS when the server only repackages the video, even if it converts the audio, and Transcode HLS otherwise, including when a subtitle is drawn in or Vivid can't tell.
The Route row in Apple TV's Info tab uses the same words, except that a file played as it is reads Original.
While the server converts a stream, Stats on iPhone, iPad and Apple TV adds a Reason row under Delivery, in the same style as the rows around it.
It says one of Video format, Audio format, File format, Resolution, Subtitles, Selected quality, Server limit or Bitrate limit, and never shows a server's own text or codes.
With several reasons, a cause in the video comes first, then a subtitle drawn into the picture, the audio and the file.
Server limit appears only when Vivid can tell the limit is the server's, and Bitrate limit when it could be either's.
Selected quality covers a quality Vivid stepped down to by itself as well as one the viewer picked.
Direct play, downloads and reasons Vivid doesn't know show no row.
The row belongs to the stream that's open, so it changes with a quality or track change and never describes the title before; see [the architecture](architecture.md#tracks-subtitles-and-previews) for where each server's reason comes from.

## Direct-stream recovery

Lucid Engine owns media transport on both platforms.
Vivid handles credential renewal through its bounded reload boundary, preserving the current position.
When iOS or tvOS restarts its media services, which leaves the engine dead, Vivid opens the same source again on a new engine at the player's position, with the viewer's tracks, and keeps it paused until the viewer presses Play.
That covers Silo plans, Emby, Jellyfin and other URL streams, and downloads.
A reset leaves Next Up in place at the end of a title, even if an AirPlay receiver disconnects.
Keep Watching plays the last ten seconds, while a seek alone leaves the player paused.
A transfer awaiting acceptance holds up the sender’s rebuild, and an earlier acceptance on the receiving device cannot start playback after a reset.
If Picture in Picture closed the player, the rebuild waits for the full-screen player to return and uses the latest position requested during that wait.
Vivid checks for audio output changes again after the rebuild if the route changed while it waited or opened the stream.
If Silo lacks reanchoring support for a progressive remux, Vivid starts a fresh session at the saved position.
If a route fails or Silo reports the session missing during a replan, the next route or renewal uses the latest seek.
A newer load cancels a pending renewal.
If a committed AirPlay receiver loses its session in a reset and local playback fails to open, Retry resumes at the saved position.
See [After a media services reset](../cores/player-engine.md#after-a-media-services-reset).

## Mobile Data

Settings > Playback > Mobile Data on iPhone and iPad picks the quality for titles started on mobile data.
It offers Same as Wi-Fi, which is the default and follows Quality, and Quality's five choices.
Every cellular connection counts, including 5G with Allow More Data on 5G turned on, which [iOS otherwise treats like Wi-Fi](https://developer.apple.com/videos/play/wwdc2021/10103/).
So does a Personal Hotspot, because it uses another device's allowance, and any network with Low Data Mode on, Wi-Fi included.
The choice stands in for the saved quality and bitrate ceiling in the request each server already gets, so it works the same on Silo, Emby and Jellyfin and also picks between a title's versions.
Vivid doesn't use Silo's `metered` field, which Silo ignores.

A title decides once, as it starts.
Moving between Wi-Fi and mobile data while it plays changes nothing, and neither does a seek, Retry, session renewal or Silo replan of the same title.
The next episode or queued title is a new start: on mobile data it takes the Mobile Data choice, and on Wi-Fi it doesn't inherit one.
A quality picked in the player wins for that title.

Downloads, downloaded copies and Watch with Prism don't use it.
An AirPlay video receiver fetches its own stream, so it's asked for the Quality setting's resolution and bitrate limit, or the quality picked in the player.
It keeps the file that's already open: when a title has a separate file for each resolution and Mobile Data opened the smaller one, the receiver plays that file too.
Title pages still show the version Quality would choose.
The choice is kept with Quality, for this profile on this device, and isn't synced.
Reset Playback Settings puts it back to Same as Wi-Fi.

## Audio selection and startup

Before loading, Vivid uses track metadata already supplied by the provider to prefer a compatible audio track in the chosen language.
AAC, AC-3, E-AC-3, MP3, ALAC, FLAC and PCM are eligible.
A track labelled as an audio description or a commentary starts by itself only when its language has no normal track, even when the file marks it as the default.
Vivid never leaves a chosen language, or the language of the file's default, to avoid one.
When the device asks for audio description (Settings > Accessibility > Audio Descriptions), a track labelled as one starts instead, in the language that would have been chosen; a track picked by hand still wins and carries to the next episodes.
With neither to go by, such as Original Language in a file that marks no default, the first normal track sets the language, so an English commentary listed before the Japanese soundtrack doesn't.
The label is read from the track's titles (`AudioTrackPurpose`), because none of the servers flags these tracks: clear labels in English, German, Spanish, French, Japanese and Simplified Chinese, or AD or DVS in capitals with nothing beside it but a language or the track's format.
An unlabelled track counts as a normal one, whatever its channel count.
An unavailable preferred audio language falls back to English, then the file default when English is absent.
An explicit manual choice wins.
If no compatible same-language alternative exists, the original choice remains available to the decoder fallback.
This is a selection policy, not a guarantee that every codec/profile will play.

On Silo, Emby and Jellyfin, a manual choice takes priority, followed by the language chosen earlier in this viewing, the series preference and Settings > Playback > Audio Language.
A description or commentary picked by hand carries as that kind of track, so the next episode, or the series when it's remembered, starts with the same kind in that language when the file has one, and the normal track otherwise.
Another title outside that series, such as one a Prism group or Next Up moves on to, keeps only the language.
An Emby or Jellyfin download saved before Vivid kept the file's own track titles is judged by the server's display title alone.
During an episode on iPhone, iPad or Apple TV, choose a track, then use Remember for this series in the player's Audio or Subtitles menu.
The Audio menu saves the current language when known, and whether the track is a description or a commentary.
The Subtitles menu saves the primary subtitle language and track characteristics, including forced and hearing-impaired flags, or Off.
Each menu's Reset to defaults removes that preference and the series' [playback speed](#playback-speed) for future starts, and leaves the current tracks and speed playing.
When a saved subtitle choice applies, it's read once when the episode starts, so a later Remember or Reset, or a change to the device's caption settings, doesn't change the episode already playing.
A choice that arrives from another device waits for the next episode too.
A remembered full-dialogue subtitle never falls back to a forced (signs-only) track, even when Show Forced Subtitles is on.
When an episode's signs track and full track match it equally well, the full track plays, unless the signs track is what was remembered.
These choices are kept for the saved profile and series, apply to downloaded episodes on iPhone and iPad too, and follow the profile to its other devices through [private iCloud](../server-connections.md#playback-choices-that-sync).
Deleting the profile removes its choices, including when the deletion comes from another device through iCloud.
No server's remembered audio track is used, and audio picks aren't saved to the server, so a title starts with the same audio on every server.
Before anything is picked, the detail page's Audio control shows the track playback will start, worked out by the same rule: a default TrueHD English track with an E-AC-3 English one beside it shows as E-AC-3, because that's what plays, and the subtitle preview beside it is worked out against that track.
Its Auto row reads "Use your Playback audio preference" on iPhone, iPad and Apple TV.
Apple TV's playback readout still describes the file's default track, as described in [Apple TV detail pages](../apple-tv-browsing.md#detail-pages).
When you switch versions on a detail page, Play and Queue keep your audio choice if exactly one track in the new file matches its language and title.
Vivid recognises equivalent language codes such as `en` and `eng` and ignores capitalisation in track titles.
If there is no unique match, or a refresh changes the displayed file, the selectors, Play and Queue use the usual audio preferences.
A manual audio choice carries through autoplay when the language is available and falls back to Settings when it is missing.
Starting a series afresh uses its saved audio language when available, otherwise Settings.
On iPhone and iPad, closing the player clears the detail page’s audio and subtitle picks.
Apple TV keeps the audio pick on a cached movie page and clears the next episode’s audio and subtitle picks when you return to a series or season page.
A subtitle track or Off chosen on the Apple TV detail page applies to the next play of that file.
A track switched to in the player stays through quality changes, Silo replans, session renewals and Retry.
If a quality change on Emby or Jellyfin opens another version of the title, Vivid keeps the audio language you chose when that version has it, and otherwise uses the usual preferences.
A subtitle language you picked in the player stays when that version has a track in it that automatic selection can use, and otherwise subtitles are off; subtitles you turned off stay off.
A transcode that carries only the track it was asked for keeps that track through those reloads rather than falling back to the file's first.
A downloaded file starts with the audio the same rule picks from the tracks it carries, not the track the server had chosen when it was downloaded.
On iPhone and iPad, a manual audio choice on the detail page carries over only to an Original download of the same file that lists the chosen track.
A smaller copy can have different tracks in the same positions, so Vivid uses the usual language preference for that copy.
This applies both when you choose Play Downloaded and when Vivid plays the download automatically because the server is unreachable.
On Emby and Jellyfin, a smaller copy holds a single audio track, in the language that same preference picks when the download is added, so changing Audio Language later needs a new download; a copy made by an Emby conversion job has the track Emby chooses.
Retry on a download keeps the track that was playing, even on an older download that saved no list of its audio tracks.
Emby and Jellyfin progress reports name the playing audio and the viewer's subtitle selection, not the ones the session started with; a skip-back replay's track isn't reported, and an OpenSubtitles file is reported as no subtitles because the server doesn't have it.
On a transcode, which carries only the audio it was asked for, the audio and any embedded subtitle stay as the session asked; a server subtitle file is still named.
Volume Boost, Enhanced Dialogue, Night Mode and Audio Delay apply to whichever track plays.

Silo original-file and offline audio ordinals resolve to actual stream IDs inside the normal demux open, before decoder creation.
Emby and Jellyfin map the selected ordinal to their native stream index during PlaybackInfo negotiation.
Selecting an alternate track adds no separate media probe and does not wait for the read-ahead target to fill.
Direct-file switching uses discovered tracks; packaged server routes depend on their negotiated track inventory.
A packaged Silo plan (a remux or transcode) carries only the selected audio, so the Audio menu lists the file's tracks from the catalogue and a pick is a server replan; see the [Silo server core](../cores/silo.md#shared-player-boundary).
An Emby or Jellyfin transcode also carries one audio track, so its Audio menu lists the file's tracks too, and a pick reloads playback at the same point with that track.
Lucid applies available embedded-track changes locally; quality changes negotiate a new server plan while retaining the playback position.

Audio selection uses Lucid’s discovered track inventory, or the file's catalogue tracks on a packaged Silo plan or an Emby or Jellyfin transcode as described above, and this device's Audio Language setting for the server and profile.
See [audio support](../cores/player-engine.md#audio-support) for output behaviour and the limits of the current device checks.

## Downloads and resume updates

On iPhone and iPad, detail download actions show a live ring while the item is registering or transferring and settle into the completed state when the transfer finishes.
The Downloads page uses glass storage and progress cards, shows transferred bytes and speed, and keeps the main series poster for episode, season and whole-series work.
Artwork can arrive as a relative path or a same-server absolute URL; another origin is rejected rather than sent through the authenticated server client.
Each download also saves the text subtitle files the server lists for it (SRT, VTT, ASS and SSA files stored beside the media on Silo, Emby and Jellyfin, plus subtitles downloaded to a Silo server), up to 10 MiB each, and offline playback offers them beside the file's embedded tracks.
Embedded tracks are already in an original file, so they aren't fetched separately.
A subtitle file that can't be fetched never fails the download.
Completed downloads from before this change, including ones the server has since revoked, fetch their files once, the next time the app opens with the server reachable.
Emby and Jellyfin subtitle files keep the server's stream index, so a track has the same ID offline as when streaming.
Downloads, their artwork and subtitle files remain local to that device and do not sync through the iCloud account vault.
Downloads belong to the server and profile that made them.
When the profile changes, Vivid loads that profile's downloads before it shows them, the Used total or Remove All Downloads, and Remove All Downloads removes nothing when the active server or profile isn't the one its confirmation was shown for.
Download over Wi-Fi Only keeps a new transfer off cellular, Personal Hotspots and any network with Low Data Mode on.
A download it holds says "Waiting for Wi-Fi", and its hold menu offers Use Mobile Data for that download alone, which lasts until it finishes, is deleted or the server replaces its file.
A paused or retried download continues from where it stopped only when the request it was started with still fits the setting.
One started with mobile data allowed starts again from the beginning once the setting is on, unless Use Mobile Data was chosen for it.
One started on Wi-Fi only by an earlier version continues from where it stopped, and until it finishes it can still use a Personal Hotspot or a network in Low Data Mode, as that version allowed.
It says it's waiting on cellular alone.
Turning the setting off starts the downloads waiting for Wi-Fi that have received nothing, and each keeps the place it had under its series' storage limit.
One that has part of its file keeps to Wi-Fi for as long as it continues from where it stopped, and choosing Use Mobile Data for it asks before discarding that part.
The answer counts for that transfer and file alone: if more has arrived it asks again, and if the server has replaced the file nothing changes.
Each request follows the setting of the profile that is active when it is handed over.

Vivid reports the real playback position from the first frame, apart from the early start below, and leaves partial resume rules to each server, as Silo, Emby and Jellyfin's own apps do.
Each server decides how far in a position must be before it keeps a resume point.
Play or Resume on a part-watched title, or picking one from the queue, starts seven seconds before the saved position, but not back in an intro or recap already passed when Vivid knows its times, and not when the position is under a minute.
Until playback is back at the saved position, that position is what Vivid saves, unless the viewer seeks, so opening and closing a title doesn't move it.
The one exception is Silo without API v2 losing the connection before the first report, which can leave the position seven seconds early once.
Next Up starts a title exactly where it was left, with Play Now too.
So do Prism, a transfer from another device, Play on…, a start with an AirPlay receiver already chosen, and every reload of a title already playing.
A title left paused when Vivid leaves the screen is saved once, so coming back or closing the player doesn't replace a later position from another device; playing or seeking saves again.
On iPhone, iPad and Apple TV, series and season pages offer Resume and Start Over only after 30 seconds and with more than five seconds left when the duration is known.
On iPhone and iPad the same rule applies to the downloaded series button, the downloaded episode or movie page and offline playback.
Completion is separate: 90%, a valid credits marker or verified natural end can mark even short content watched.
A Live channel saves no position, and marks a title watched only once at least half of it has played at full screen; see [Live's player](../cores/vivid.md#lives-player).
See [reporting and completion](architecture.md#downloads-and-external-playback) for provider and offline behaviour.

When playback that has reached its first frame (or, for audio-only playback, started playing) closes, Vivid sends the final resume position before the remaining session teardown.
Home and open detail state refresh as soon as that progress write completes, on mobile and Apple TV.
Opening the player leaves Home intact until a title has played or reached completion.
The media server still owns the saved watch state and determines when Continue Watching advances or disappears.

## Source entry points

- [VividPlaybackController](../../iosApp/iosApp/Screens/Player/VividPlaybackController.swift): video engine ownership, loads, transport and events.
- [PlaybackSessionBridge](../../iosApp/iosApp/Screens/Player/PlaybackSessionBridge.swift): server playback sessions (start, progress, replans and stop) for Silo, Emby and Jellyfin.
  The main file keeps session state, native start reporting and the Emby and Jellyfin stream helpers; the workflows are in the `PlaybackSessionBridge+<Area>.swift` extensions beside it, such as `+Start`, `+ProtocolV3Replan`, `+Progress`, `+Stop` and `+DirectPath`.
  What it hands the player is in [PlaybackSessionModels](../../iosApp/iosApp/Screens/Player/PlaybackSessionModels.swift); the Silo capability check and the cancellation shield for `/api/v1/playback/start` are in [PlaybackV3CapabilityGate](../../iosApp/iosApp/Screens/Player/PlaybackV3CapabilityGate.swift) and [PlaybackCancellationShield](../../iosApp/iosApp/Screens/Player/PlaybackCancellationShield.swift).
- [VividLoadSpec](../../iosApp/iosApp/Screens/Player/VividLoadSpec.swift): prepared online/offline source inputs.
- [PlaybackTimelineMapper](../../iosApp/iosApp/Screens/Player/ProtocolV3/PlaybackTimelineMapper.swift): server, source and presentation clocks.
- [PlayerViewModel](../../iosApp/iosApp/Screens/Player/PlayerViewModel.swift): app-facing playback state.
  Its behaviour is grouped by area in the `PlayerViewModel+<Area>.swift` extensions beside it, such as `+SessionLoad`, `+Recovery`, `+MediaServicesReset`, `+TrackSelection` and `+NextUp`.
- [PlayerView](../../iosApp/iosApp/Screens/Player/PlayerView.swift): the player screen, with its state and layers.
  Its appearance and dismissal, the iPhone and iPad controls, the Apple TV remote and the Apple TV timeline preview are in the `PlayerView+Presentation`, `+Mobile`, `+TVRemote` and `+TVTimelinePreview` extensions beside it.
  The failure panel is in [PlaybackFailurePanel](../../iosApp/iosApp/Screens/Player/PlaybackFailurePanel.swift), the Next Up screen in [PlayerNextUpScreen](../../iosApp/iosApp/Screens/Player/PlayerNextUpScreen.swift) and its `+Mobile` and `+TV` extensions, and the playback notifications in [PlayerPlaybackEvents](../../iosApp/iosApp/Screens/Player/PlayerPlaybackEvents.swift).

Silo uses its existing playback protocol.
A Silo server that offers direct connections is played over them when the address in use allows it, with Settings → Playback → Direct Connections as the one switch, on by default; see [Silo direct connections](../cores/silo.md#direct-connections) and the [direct path in the player](architecture.md#silo-direct-path).
The [Emby core](../cores/emby.md) and [Jellyfin core](../cores/jellyfin.md) each map their own authentication, PlaybackInfo and session reports into Vivid’s shared player on mobile and Apple TV.
Jellyfin does not use Emby’s adapter or Silo Protocol V3.
The media engine and shared controls retain their existing behaviour; provider-specific features and verification limits are listed in each core guide.

A successful compile does not verify format support, HDR, surround audio, PiP, AirPlay or hardware-specific behaviour.
Record those results against the actual build and device.

The Apple TV round sliders control uses a fixed custom focus treatment above the timeline.
A small pause symbol appears below the timeline’s left edge while paused, beside elapsed time; remaining watch time stays on the right.
The playhead is a horizontal oval with a thicker centre.
Next-up artwork is a background layer constrained to the viewport so it cannot push Play Now or the countdown below the screen.

Select the timeline and swipe left or right to preview the target time.
While the film is paused, a clear sideways swipe on the focused timeline does the same without Select, and the rest of that swipe moves the target; Select or Play/Pause then plays from there, and Back leaves the film paused where it was.
Only a fairly straight, mostly horizontal swipe across about a third of the clickpad within a second counts, so a resting thumb, a swipe up, a click or a circle on the ring doesn't start one, and nothing changes while the film plays.
When the server has seek-bar previews for the file (Silo, Jellyfin and Emby), a still of the target appears above the playhead, and in the hold-to-seek panel.
Without server previews, Vivid makes the still itself from the file's own keyframes when the file is played as stored; transcodes and a few other cases show the target time only, as does a hot device or one in Low Power Mode.
Repeated swipes move farther through the item; Select confirms and Back cancels.
Before the target has moved, Up also cancels, going to the Subtitles and Options buttons with the film still paused.
Play/Pause also confirms, and always plays from the chosen time, even if the film was paused when the selection began.
It does the same in a hold-to-seek session.
Directional button seeking remains available, and during a selection each click of Left moves the target back 10 seconds and each click of Right moves it forward 30.
Circular clockwise/counterclockwise seeking has been removed so it does not compete with horizontal swipes.
`scripts/ci/check-tv-remote-wheel.sh` checks the swipe deadzone and distance, the button steps, counting each click once and the hold-to-seek speed ladder; it keeps its old name from the circular seeking it used to test.

Apple TV requests the source frame rate and dynamic range through Apple’s display manager.
Enable Match Frame Rate and Match Dynamic Range in the Apple TV system settings to allow the TV to switch modes.
The preview on the Live page never asks for a switch: matching waits until its picture fills the screen, as the [player bridge specification](player-bridge-spec.md#817-a-picture-that-doesnt-fill-the-screen-live) describes.
Closing playback releases Vivid’s preferred display criteria.
The first start keeps a small decoded buffer ready; it does not wait for the full read-ahead target.

### Vivid-owned intro, recap and credits markers

Playback > Intro & Credit Skipper is enabled by default and preserves an explicitly saved Off choice.
The server's valid markers for the selected file appear first, so prompts are there while a lookup runs.
A credits marker from any source that starts in the first half of the file is taken to be wrong and ignored, so it never shows Skip Credits, skips automatically, opens Next Up or marks the item watched; when a looked-up one is ignored, the selected file's own credits are used if they start in the second half.
While the toggle is on, every streamed episode with season and episode numbers and a series TMDb or IMDb ID is looked up on TheIntroDB, whose markers take priority; IntroDB fills any intro, credits or recap TheIntroDB lacks, and the server's markers fill only what neither service has.
While it is off, no public lookup is made and only the server's markers are used.
Silo supplies the selected file's intro, credits and recap, Jellyfin its media segments (intro, credits and recap) and Emby its chapter markers (intro and credits).
Separate automatic-skip settings control automatic skipping whichever source supplied the markers, and valid ranges supply manual prompts, except for credits that open Next Up (see above), which get neither an automatic skip nor, on Apple TV, a Skip Credits prompt.
No automatic skip happens while the viewer has paused, is scrubbing, is choosing a time on Apple TV or is holding to seek, or in the preview on the [Live page](../cores/vivid.md#lives-player).
The intro and recap countdown stops then, leaving the manual Skip button, and starts again from five once playback carries on inside the marker; a pause or scrub shorter than a second may leave it counting.
On iOS, prompts stay hidden while playback is loading or buffering.

TheIntroDB requests prefer the series TMDb ID and fall back to IMDb, and send the length of the file being played, when it is known, to help match the times to its cut; IntroDB requests use the series IMDb ID and episode numbering.
Neither receives media-server credentials or API keys.
Each provider has a bounded one-hour cache, kept per episode and file length.
Errors preserve markers already available, and requests are cancelled or ignored when the item, file or session changes.
Movies can use selected-file markers, but public lookups are episode-only.
A download plays with the intro, credits and recap markers saved in its manifest when it was downloaded, with the same prompts and automatic skips, and makes no public lookup even when the device is online.
See [marker timing](architecture.md#introdb-marker-timing) for duration handling and exact precedence.

Run `bash scripts/ci/check-introdb-client.sh` for the focused request and range checks.
Earlier IntroDB playback was verified on Silo-backed Apple TV.
TheIntroDB-first lookups through its v4 API, recaps and wider provider/device coverage still need verification on device.
Jellyfin media-segment and Emby chapter markers haven't been checked against a live server.

Both subtitle menus use the same embedded-track inventory and ordering.
In the player and the detail menus, Silo, Emby and Jellyfin sessions also list the server's text subtitle files beside the embedded tracks, and an OpenSubtitles file chosen for a title comes back when that title plays again.
The detail menus list that file, ticked, as "OpenSubtitles · file name" for as long as it's remembered, and choosing it keeps it.
On Silo that includes the subtitles the server stores for the file (downloaded, uploaded or made by Silo's AI), which Auto can pick and the detail page's Auto preview counts too, and one Silo finishes making during playback joins the player's menu straight away.
When Silo transcodes or remuxes, its stream carries no subtitle tracks, so the player lists the file's own text tracks from the files Silo serves for them.
They are listed like the embedded tracks, with the same name, language, format and Default, Forced and SDH labels, and Auto, a detail-page choice, a quality change and the next episode treat them the same way.
They differ in four ways: each is fetched from the server when chosen, so it can take a moment to appear; Vivid's overlay draws it rather than Lucid, apart from ASS and SSA; one can't be the second subtitle; and an ASS track's own fonts aren't used.
If the server can't deliver one, subtitles go off with a notice and it can be chosen again.
The file's PGS, VobSub and DVB tracks aren't listed while Silo transcodes or remuxes, so one chosen while the file played directly is dropped when playback moves to such a stream.
Settings → Subtitles owns subtitle language, behaviour and appearance; the menus omit settings shortcuts.
Its Appearance page has every style choice on iPhone, iPad and Apple TV, including the font and the text outline with its colour.
They apply while Custom Appearance is on and Use Device Settings is off; otherwise subtitles use Vivid's default style or the device's.
The outline is off by default, and its colour can be changed only while it's on.
The outline's thickness follows the text size and has no setting of its own.
With Auto (the default for Show Subtitles), the full subtitles in the chosen language play when the audio is in another language, or when its language can't be told.
When the audio is already in that language, only that language's forced track plays (if Show Forced Subtitles is on), so subtitles appear just for foreign dialogue and signs.
A track counts as forced when the file flags it as forced, when the server marks its subtitle file as forced, or when its name says Forced.
The name can say it in another common track language, such as Français (Forcés), Español (Forzados) or 中文（强制）.
There the word has to be a label, in brackets, between dashes or beside only the language and words like Sous-titres, so a title such as Le Mariage forcé isn't a forced track.
With Show Forced Subtitles off, a forced track is never picked automatically, even when it's the language's only track.
A track named only for its signs and songs, such as Signs & Songs or English Signs, isn't forced, but Vivid picks a track with the dialogue ahead of it when the two match your settings equally well.
Language order, an exact region and the SDH preference still come first.
Prefer SDH, off by default, picks SDH and CC tracks before plain ones in the chosen language; Use Device Settings follows the device's own preference instead.
A region counts however the language is written, so `por-BR` is the same as `pt-BR`.
A name that adds them to the dialogue, such as Dialogue + Signs, Full + Karaoke or English (Signs & Songs included), counts as a full track.
On Emby and Jellyfin the file's own name for the track decides this, even when the server's name leaves it out, including on a transcode and in a smaller download.
A smaller download saved by 1.36.0 or earlier has only the server's name.
A signs track with no such alternative is still picked, and the file's default flag doesn't decide between two full tracks in a chosen language.
Always plays the full track in the chosen language.
Off means no subtitles, forced ones included, except during a skip-back replay (described below).
A Backup Language under Language is used when full subtitles would play but the title has none in your language, so an Arabic viewer with an English backup gets English subtitles on an English film without Arabic ones.
Its full track also beats a signs-only forced track in your language.
The backup never counts as your language for Auto's audio check: with Auto and audio already in your language, only that language's forced track plays, as before.
It isn't used when Language is None, and does nothing with Off.
Choosing the backup's language as Language clears the backup.
Missing automatic subtitle-language matches, in both languages, turn subtitles off.
Switching audio runs Auto again, so English audio keeps the forced track and Japanese audio gets the full one.
With Use Device Settings on, the device's caption display mode, languages and style take over, and Vivid reads them again each time it comes back to the foreground and when playback starts.
As in Apple's own players, Automatic shows subtitles in the device's language when the audio is in another language (and only that language's forced track when it isn't), Forced Only shows the forced track in the audio's language (or by the caption languages when the audio's language can't be told), and Always On uses the caption languages.
Always with Language set to None still shows subtitles: in the device's language when the file has them, otherwise the file's default track, otherwise its best full track, and a signs-only forced track only when the file has nothing else.
Auto with Language set to None shows only the forced track in the audio's language, if Show Forced Subtitles is on, and nothing when the audio's language isn't known.
Those lines never make a server draw subtitles into the video, so picture-based ones don't show on an Emby or Jellyfin transcode, and none are sent to an AirPlay receiver.
A saved series subtitle choice takes priority over these settings unless you choose a track or Off for this viewing.
Vivid ignores each server's own remembered subtitle mode and track.
Before anything is picked, the detail page's Subtitles control shows what playback will choose, worked out by the player's own rules with the audio the player will start: for example "Auto: English (Forced)" or "Auto: Off" with Auto, the track with Always, and "Off" with Off.
With no subtitle language chosen, a picture-based forced track it names doesn't show when Emby or Jellyfin converts the video, which isn't known until playback starts.
The control shows for every file, including one without subtitles, where it reads "Auto: Off" (or "Off") and still offers OpenSubtitles search.
On every device, Show Forced Subtitles is greyed out while Show Subtitles is Off or Use Device Settings is on.
With Use Device Settings on, the subtitle style comes from Accessibility, including the caption font chosen there (Apple's default system caption font uses Vivid's sans-serif), and the Appearance page keeps its style choices greyed out until Use Device Settings is turned off.
SDR, HDR and Dolby Vision Brightness (Settings → Subtitles → Appearance, all 100% by default) dim subtitles for screens where their white glares beside a dark picture.
HDR covers HDR10, HDR10+ and HLG, and a Dolby Vision file uses the Dolby Vision level even on a screen that shows it as HDR10.
They darken the colours without making the text see-through, and are saved per profile on the device.
They apply to every subtitle Vivid draws, including image-based ones (PGS and VobSub) and styled ASS, which otherwise keep their own look.
Subtitles a server has burnt into a transcoded picture are part of the video, so they don't change.
Choosing an embedded track, a server subtitle file or Off, in the player or on the detail page before playing, applies to that viewing, including next episodes that play on, and leaves the Subtitles settings unchanged.
An OpenSubtitles file stays with its own title.
On Emby and Jellyfin, a quality change keeps the subtitle that's on, not a server subtitle file chosen before it.
With Show Subtitles on Skip Back on in Settings → Subtitles (the default), skipping back up to a minute while subtitles are off shows them until two seconds after playback is back where the skip started, then turns them off again.
It also takes over from a forced track, which goes back on afterwards.
It applies to the skip-back controls and double-tap on iPhone and iPad and to Left on the Apple TV remote.
Scrubbing, hold-to-seek, chapters, marker skips and the lock screen and Control Centre controls don't start a replay, and any of them ends one that's showing.
The subtitles shown are the full track in the first of these languages the title has: the subtitle language and Backup Language from Settings → Subtitles (or the device's caption settings with Use Device Settings), the device's languages, then the language being spoken.
Failing those, a track with no language tag is shown, and a title with none of these shows nothing.
Only embedded tracks and server subtitle files already loaded are used: not an OpenSubtitles file, and not a Silo subtitle file that hasn't been fetched yet.
Skipping back again while they're showing keeps them on, up to a minute before the furthest point a skip has started from; further back than that turns them off.
Choosing a subtitle or Off yourself ends the replay and keeps your choice.
A replay isn't a subtitle choice: it doesn't carry to the next episode, isn't reported to Emby or Jellyfin, and a reload during it comes back with your own selection.
It doesn't start while an Emby or Jellyfin transcode is drawing a subtitle into the video, while playing to an AirPlay receiver, when the skip itself needs the stream reloaded, or while a Silo replan or quality change is under way.
One that starts while a stream is being prepared for an AirPlay receiver ends when the hand-off to the receiver engages.
When Emby or Jellyfin transcodes, the title's PGS, VobSub and DVB subtitles are listed too, after the text ones.
The server draws the chosen one into the picture, so choosing or leaving one reloads playback at the same point, and Auto leaves them alone while the server is known to be only repackaging the video.
Plain-text appearance and delay reach the native renderer and downloaded-text overlay, which draw the same appearance at the same size and place, while authored ASS and bitmap styles remain intact, and a subtitle the server draws in takes neither.

Intro, recap and credits buttons use Liquid Glass and retain their clearance above the controls.
On Apple TV the focused skip button has a visible highlight, and Up or Down from the standalone prompt reveals the transport controls.
Skip prompts are hidden while the settings HUD is open.
On iOS they also remain hidden during loading and buffering.
