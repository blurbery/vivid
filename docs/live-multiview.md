<p align="center">
  <img src="branding/vivid-mark-silver.png" width="96" height="96" alt="Vivid silver logo">
</p>
<p align="center"><strong>Vivid</strong></p>
<h1 align="center">Multiview</h1>
<p align="center">Several of a playlist's channels at once: how they share a device, an account and one pair of speakers.</p>
<p align="center"><a href="../README.md">Home</a> · <a href="README.md">Documentation</a> · <a href="../CONTRIBUTING.md">Contributing</a> · <a href="https://github.com/blurbery/vivid/releases">Releases</a></p>

---

Multiview shows up to four channels at once: one large with up to three small ones beside it, or all of them the same size.
It's for the channels of the viewer's playlists.
My Channels has none, because its titles play in the film player, which plays one thing at a time.

The button is at full screen on a playlist's channel, and a channel's menu on the Live page can add it beside the one that's playing.
Someone who never uses either has one player and nothing more: `LiveBroadcastPlayback.multiview` is nil until then, and no second engine, timer, observer or request exists.

[App Design](app-design.md) and [Apple TV Browsing](apple-tv-browsing.md) say how it looks.
This guide is about how it works.

## The parts

What both kinds of screen share is in `iosApp/iosApp/Live/Multiview/`, with the players and the page's host in `iosApp/iosApp/Live/Player/`.
The screens are in `iosApp/iosApp/Screens/Live/Multiview/` for iPhone and iPad and `iosApp/iosApp/tvOS/Screens/Live/Multiview/` for Apple TV.

| Part | What it does |
| --- | --- |
| `LiveMultiview` | The pictures, the first being the large one, which one is heard, the layout and the spot each keeps in it |
| `LiveMultiviewWork.swift` | What the screens may ask: add, remove, make large, hear, change the layout, try again, full screen |
| `LiveMultiviewCare.swift` | Opening the streams, the sound, leaving the app, calls and what to close |
| `LiveStreamLedger` | The streams open on each account, and how many it allows. Plain values |
| `LiveMultiviewGuard` | When a device has too much on. Plain values |
| `LiveMultiviewMemory` | The last set and its spots, the layout chosen last, and what was learned about accounts and the device. Gone when Vivid closes |
| `LiveMultiviewLayout` | A place for each picture in each layout, on each shape of screen. Plain values |
| `LiveMultiviewLayoutIcon` | The drawing of the screen on each layout's button |
| `LiveMultiviewScreen` | The buttons, names and channels over the pictures |

Each picture is a `LiveBroadcastPlayer` of its own, with its own engine, and keeps every rule in [Live TV's own player](cores/vivid.md#live-tvs-own-player) for opening, reconnecting and giving up.
Its `role` is `alone`, `large` or `beside`.

`LiveBroadcastPlayback.player` is always the large one.
The page, Picture in Picture, Now Playing, the sleep timer and leaving the app read that and nothing else, so they work as they do for a single channel.

## Two layouts

`LiveMultiviewLayout.Style` is `large`, with one large picture and the others small beside it, or `even`, with all of them the same size (approved by blurbery, 2 January 2027).
A picture on its own has the same place in both.

Where they're even, the one that's heard has the large one's part.
It's always `tiles[0]`, so what this guide says of the large one goes for it, and what it says of the small ones goes for the rest, whatever their size.

- `order` has the spot each channel keeps, which is the order they were added in.
  `shown` is the pictures from the first spot to the last, and `places(in:)` has a place for each of those.
- With one large, `shown` is `tiles`.
- `setStyle` changes the layout.
  A small one that was being heard becomes `tiles[0]` as they go even, so the sound doesn't change.
- The layout chosen last is in `LiveMultiviewMemory.style`, for the next time multiview opens.
  It lasts until Vivid closes and is never saved.

## Changing places

With one large, pressing a small picture makes it the large one.
The two players trade places in `tiles`, and nothing else happens to either: no load, no request and no new view.
A test holds that line.

Where they're even, a press moves the sound and no picture.
The two still trade places in `tiles`, so the page goes by the new one, but `order` stays as it was.
One that fills the screen goes back to its own spot afterwards.

A change of layout moves the pictures in the same way as a swap, and opens nothing that's playing again.
Just after a call, one that becomes the large one before its turn to start joins live there and then.

- `LiveBroadcastHost` draws every picture in a list that never changes order, each under its player's identity, so SwiftUI moves the view it has.
  The engine's surface never leaves its parent.
- On Apple TV a picture is laid out at the size of the screen and scaled.
  On iPhone and iPad it's laid out as wide as the screen and scaled, for as long as multiview is open.
  Neither asks the engine to fit its picture again.
- Everything that moves goes through `LiveBroadcastPlayback.arrange`, in one animation with Live's own curve, for 0.56 seconds on Apple TV and 0.46 on iPhone and iPad.
  A press part-way starts from where the pictures are.
- The large one is always in front, so the one growing passes over the one shrinking.
- With Reduce Motion they change places at once and fade up for 0.2 seconds.

The sound changes as the pictures start to move.
Everything that costs something, or speaks to the system, waits until they stand still: deinterlacing, buffers, subtitles, Now Playing and Picture in Picture.

Changing an HLS channel's quality would tear its picture down, so a swap never does.

## What a small picture goes without

| | Large | Small |
| --- | --- | --- |
| Held ahead | 96 MiB at most, as any channel | 32 MiB at most |
| Interlaced channels | Deinterlaced | Shown as they are |
| Subtitles | The viewer's choice | None |
| Picture and sound format | Read twice a second | Read every five seconds |
| A busy server | Asked up to seven more times | Asked twice more as it opens |
| Now Playing, Picture in Picture | Yes | No |

A channel that opens while others are on is in stereo with nothing passed through to a receiver, so its output never has to change.
The one that was already playing keeps the sound it opened with, 5.1 included.
Either keeps what it has until it's next opened.

## Sharing one device

Several engines can play at once, but the audio session, an external screen and the latest-playback report are one each for the whole app.
`VividMPVPlayer.isBesideOthers` has a player leave all three alone.
It's off for every film, episode and single channel, and `LiveBroadcastPlayerTests` reads the options of an ordinary load back to check they haven't moved.

- **The audio session.** Closing one picture never gives it back, which would stop the others.
  The one that's left on its own owns it again.
- **Silence.** Every picture goes on decoding its sound, which keeps its clock, and all but one are muted at their output (`ao-mute`).
  mpv's own volume is applied before a queue of several seconds, so it can't be used to change what's heard.
  A new output opens unmuted, so each one is told again, and until it has taken the mute it's given silence.
- **One output on Apple TV.** HomePods and other AirPlay speakers play whichever output opened last, muted or not, so an added channel took the sound from the large one.
  On Apple TV, and on iPhone and iPad while they play over AirPlay, a silent picture has no output: Lucid's `ao` is `null`, which still keeps its clock.
  Changing what's heard opens an output there, so the sound takes a moment to follow, where a mute changes at once.
- **Speakers.** Every output that opens asks the session for its own number of channels.
  The heard one asks again after any other opens.
- **The TV's mode.** Match Content is never asked while several pictures show.
  The TV stays in the mode it's in, so opening them from a channel it's already matched to never blacks the screen out (blurbery, 2 January 2027).
  Where that's 24, 25 or 30 Hz, a faster channel beside it is less smooth until one fills the screen.
  The large one at full screen is matched as any channel is.
- **The health record** counts one player, however many are open.

## What an account allows

A playlist's service says how many streams its account may have, and Vivid keeps to it.
There's no setting for it.
The count is by account, the server and username, so two playlists on one login share it and another account's channels can still be added.
Where a service gives no number there's nothing to keep to, and the device's limit applies.

- **Replacing one.** A removed channel's place is free at once.
  The next one on that account is asked for only once the old stream has closed.
- **HLS** is used only where the service has nothing else, or the endless stream wouldn't open or kept running dry, as on any channel, and a service goes on counting an HLS viewer for about ten seconds after they've gone.
  Where that would put an account over, the next channel waits it out.
- **A refusal** is the new picture's alone.
  It asks twice more, then says so in its place.
  Nothing else is touched, and a press tries again.
- **Cutting off.** Some services end the stream that's on when another opens.
  If one stops arriving within five seconds of another opening on the same account, the newer one is closed, the older one comes back, and the account is taken to allow that many until Vivid closes.
  Two that go on ending each other, as an account does that allows fewer than it says, are told from a line that drops by taking turns: each stops as the other is asked for, twice running.
  The one added last is closed then, and that account is held to fewer only until multiview closes, as it's a guess.

No stream is ever opened to find out.

## What a device allows

| Device | Pictures |
| --- | --- |
| Apple TV HD | No multiview, and no button |
| Apple TV 4K, every generation | 4 |
| iPhone and iPad with 6 GB of memory or more | 4 |
| iPhone and iPad with less | 2 |

`LiveMultiviewDevice` has them.
A 4K channel can have one other beside it, whichever is large, and plays alone where two is the most and on Apple TV 4K (1st and 2nd generation).
Apple lists one 4K stream at 60 pictures a second for those two, and four 1080p channels at 60 have as many pixels a second, so they may be at their limit.
Four haven't been tried on either yet.
Until a channel has opened, Vivid goes by 4K or UHD in its name.

`LiveMultiviewGuard` looks at the pictures every five seconds while multiview is open.
What it closes is always the small one added last, and never the large one.
Its place stays and says why.

- **Dropping more than 15% of its pictures**, any of them, for three looks in a row: the newest goes.
  A look that can't be read, as while one reconnects, begins the count again.
  A channel drops some as it opens, as the sound moves to another and when its service stutters, so less than that closes nothing.
- **Seriously hot**: nothing can be added, and after 30 seconds one goes, then another every 30.
  At critical heat every small one goes at once.
- **A memory warning**: the small ones hold 16 MiB, and one goes at another warning within 30 seconds.
  Any that are still waiting for their turn to open stay closed then, until the viewer asks for them.
  On Apple TV 4K (1st and 2nd generation) one goes at the first.

Nothing of this is remembered: one that was closed can be tried again, and as many can be added as the table says.
Drops aren't counted on a simulator, which decodes everything in software.

## Always at live

There's no pausing in multiview.
A channel that was paused, behind or in its past goes to live as multiview opens, and again on the way back from full screen.
The Lock Screen and Control Centre have the channel's name and no commands.

A call, Siri, headphones coming out or a restart of the system's media services stops every picture.
Nothing starts by itself.
One Play, wherever it's pressed, starts them all at live.

Full screen from multiview is the ordinary player, and can be paused.
The others play on behind it, unseen and unheard, so Back has nothing to wait for.

## Leaving and coming back

- **Back to the Live page:** the large one shrinks into the preview and the others close.
  Back on Apple TV, and Close on iPhone and iPad with two or more on, ask how to leave first (approved by blurbery, 2 January 2027).
  Back to Guide is `leaveMultiview()`, which remembers the set.
  Close Multiview is `closeMultiview()`, which stops every stream, leaves the preview empty and forgets the set.
  A keyboard's Escape and VoiceOver's escape on iPhone and iPad remember it without asking.
- **Coming back:** opening full screen again brings a remembered set back to the same places, and choosing another of its channels makes that one large, or the one that's heard where they're even.
  One that has been paused or gone back on is opened by itself, where it was.
  A channel that wasn't among them, another profile or closing Vivid forgets them.
  So does taking the others away.
  The layout is kept all the same.
- **Leaving the app:** the small ones close, and the large one goes by Background Playback as any channel does.
  Where nothing plays on, as on Apple TV, its stream closes too, and it joins live again on the way back.
  Vivid asks the system for the time to finish closing them, as one left half open goes on counting at the service.
  They open again one at a time on the way back.
- **Picture in Picture** has the large one, and starting it closes the small ones.
- **The sleep timer** is one for them all.
  When it ends the small ones close and the large one pauses.
- **Another page, another video, or a change of server or profile** stops everything.
- **A playlist that's removed** takes its small pictures with it.
  The large one plays on until the viewer comes back from it.

Nothing is saved, synced or reported.
The log has counts and reasons, and never a channel, address or account.

## Checking a change

`LiveMultiviewTests` plays several channels from a loopback server that counts its open streams.
It covers accounts, refusals, the swap, one closing, leaving, calls and memory warnings.

These need a device, as a simulator decodes on the Mac and has no TV, receiver or HomePod:

- how many channels of each kind play without dropping pictures, and for how long before the device is hot
- that no black frame shows in a swap
- the gap in the sound as another picture is heard, over HDMI, AirPlay and HomePod
- whether a silenced picture can be heard for a moment when a channel changes its sound format
- how an interlaced channel looks small
