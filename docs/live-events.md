<p align="center">
  <img src="branding/vivid-mark-silver.png" width="96" height="96" alt="Vivid silver logo">
</p>
<p align="center"><strong>Vivid</strong></p>
<h1 align="center">Live Events</h1>
<p align="center">How Vivid finds the match, fight or race in a channel's name and knows when it's on.</p>
<p align="center"><a href="../README.md">Home</a> · <a href="README.md">Documentation</a> · <a href="../CONTRIBUTING.md">Contributing</a> · <a href="https://github.com/blurbery/vivid/releases">Releases</a></p>

---

Many playlists keep channels for one event at a time and name them for it: "Harbour AU 12: Cricket Mariners v Tides @ Dec 31 6:00PM AEST".
Those channels seldom have a guide, and one they do have is often another channel's.
Vivid reads the name instead, so the event takes its place in the guide at its own time, in the viewer's time zone, and is marked LIVE while it's on.

It all happens on the device.
Nothing is looked up online, and reading a name sends nothing anywhere.
A favourite still syncs with its channel's name through the viewer's private iCloud, as every favourite does.

## What a name becomes

| In the name | In the guide |
| --- | --- |
| A time Vivid can place | How long until it starts, then LIVE, then dimmed once it's over |
| A time it can't place | The event, with the time as the playlist wrote it, and never LIVE |
| No time | The event by itself |
| "NO EVENT", or nothing after the channel's number | No Event |
| Anything not plainly written for an event | The channel as it always was |

[App Design](app-design.md#playlists-on-iphone-ipad-and-iphone-duo) and [Apple TV Browsing](apple-tv-browsing.md) say how each looks.

## Which names are read

A name has to be a channel with its number, then a colon or a bar, then the event.
A dash counts too after a channel named for events, games, matches or pay-per-view, because radio stations are written with a dash as well: "TIDE 101 - Harbour".

| Written like | Read as |
| --- | --- |
| "@ 31 Dec 07:00 PM ET", "@ 31 Dec 08:30 PM Oslo", "NOV 28 04:00PM ET" | That zone's time |
| "@ Dec 31 08:15 PM ET - Second Feed" | The same, with the feed kept in the title |
| "LIVE EVENT 02 - 8pm Harbour Slam", "PPV 08: Final @ 06:30 pm" | New York's time unless it names another zone, on the day the playlist first had that name, or the night before's while that's still on |
| "EPL02: Albion 19:30 Wanderers 30/12" | London's time, for the leagues and cups of England and Scotland |
| "(2026-12-31 13:30:00)", "15 February 2025 15:00", a zone that isn't known, or none | A time that can't be placed |

The short name of the channel before the event is what every page shows for it.
When the viewer has renamed the channel, their name takes its place after the reading, so the event, its time and LIVE are always the playlist's.
A name Vivid can't read as an event is all name, so the viewer's stands for the whole of it until the playlist writes one it can read.

## When it's on

- **Zones.** EST, CET and the like mean that place's clock, summer and winter, as playlists use them loosely.
  AEST is always Brisbane's, which is how playlists use it in summer.
- **Years.** A day without one is in the year that puts the event nearest, and never more than 30 days ahead.
- **Starts.** One up to three minutes before a quarter hour is that quarter hour, because some playlists give the time the picture starts.
- **Ends.** No name says when its event ends, so Vivid guesses by the sport and never shows the guess: 2 hours 15 minutes for football, 3 hours for basketball and ice hockey, and 4 hours for the rest.
- **No day.** Only channels for events and pay-per-view, and for games and matches written with a dash, are taken to mean today, as they change their names daily.
  A name that's still there once its day and the event are both over, or that names another day of the week, may be on again or only left behind, so it's shown as it's written.
  So is a favourite that has left its playlist, and a name with a place after the time, which could be its zone or its title: "8pm London Derby".
  Vivid keeps the day each such name first appeared with the saved channel list.
- **Clocks going forward.** A time the clock skips that night can't be placed.
- **Times that can't be placed** count as over once they must be, wherever they were.

## Beside a guide

A name with a time that's placed, or that says there's no event, is believed over the channel's guide.
The guide's own entry for the event, told by a team or name they share, gives its description.
A name with any other time, or none, gives way to a guide with different programmes, and is shown over one that only says nothing is on.
A channel whose name stops at its number has no event unless its guide has something.

## The code

The app's side is in `iosApp/iosApp/Live/Events/`, apart from playlists so that other parts of Live can use it:

- [LiveEvent](../iosApp/iosApp/Live/Events/LiveEvent.swift) is the event, and where it stands at a moment: none, unplaced, upcoming, live or over.
- [LiveEventReader](../iosApp/iosApp/Live/Events/LiveEventReader.swift) reads a name.
  Each way of writing one is a rule of its own, tried in order.
- [LiveEventClock](../iosApp/iosApp/Live/Events/LiveEventClock.swift) turns written times into moments.
- [LiveEventSport](../iosApp/iosApp/Live/Events/LiveEventSport.swift) tells the sport, and how long one runs.
- [LiveEventGuide](../iosApp/iosApp/Live/Events/LiveEventGuide.swift) weighs the name against the channel's guide.
- [LiveEventText](../iosApp/iosApp/Screens/Live/Events/LiveEventText.swift) has the words and the LIVE mark every page shares.

To read another way of writing a name, add a rule to `LiveEventReader.rules`, and names like it to `iosApp/Tests/LiveEventTests.swift`.
Use made-up channels and teams there, never a real playlist's.

## Validation

`LiveEventTests` covers every form above, the zones, the sports and the guides.
On 1 January 2027 it was also run over a real playlist of 27,953 channels in the iOS 27.2 simulator, where a game named by New York's, London's and Brisbane's time was placed at the same moment.
It hasn't been used on a physical device yet.
