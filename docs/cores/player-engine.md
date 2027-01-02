# Lucid Engine

## Apple playback

Lucid Engine powers iPhone, iPad and Apple TV playback.
Both app targets use the same pinned Lucid Engine package, [`blurbery/lucid-engine`](https://github.com/blurbery/lucid-engine) (product `LucidEngine`), and Vivid-owned `VividMPVPlayer` adapter.
Vivid owns controls, queues, server negotiation, progress reporting, settings and presentation; Lucid owns media transport, demuxing, decoding, timing and embedded tracks.
The obsolete standalone playback package has been removed.

Generate the Xcode project from `iosApp/project-ios.yml` for iOS or `iosApp/project.yml` for tvOS with XcodeGen.
Keep their package graphs separate.
Source ownership and dependency provenance are recorded in the [third-party notices](../../THIRD_PARTY_NOTICES.md).

## Video and presentation

Lucid renders into Vivid’s persistent player surface.
Changing controls, opening menus or presenting Next Up does not create a second player.
Apple TV requests frame rate and dynamic range through Apple’s display manager, respecting Match Content.
The iOS bridge retains its media-time presentation path; the tvOS host-clock presentation path remains platform-specific.

On Apple TV, the visible player disables the app's idle timer while Vivid is active, including during an ordinary pause.
It enables the timer again, so Apple TV can sleep, once a timed sleep timer has run out, or once playback has ended with no Next Up countdown running and no next episode still being looked up that could start one (`PlayerViewModel.allowsDeviceSleep`).
It can also sleep on the screen left when Silo ends a session that was paused for too long.
End of Episode, After 2 or 3 Episodes, a film or last episode that finishes, and a next episode that fails to start from Next Up all count as ended.
A title from the queue that fails to start stops at the Retry screen instead, which keeps the screen awake.
Pressing Play or seeking, or starting something else, disables the timer again; a recovery that reopens a title the sleep timer paused doesn't.
Leaving the player or making the app inactive restores normal screen saver behaviour.
Returning to the active player applies the same rule without changing the playback state, so a title the sleep timer paused is still paused and Apple TV can sleep again.
iPhone and iPad never set the idle timer for the player.
This is covered by unit tests; Apple TV actually going to sleep hasn't been checked on hardware.

Apple TV starts content matching as soon as mpv supplies a complete decoded video-output snapshot and measured cadence, without waiting for audio startup.
If that information is unavailable, the first playback-ready snapshot remains the fallback.
Playback continues through the switch; Vivid adds no HDMI startup pause.
The TV's physical blackout can cover advancing playback.
Final decoded criteria are still reconciled at playback readiness, and stale snapshots cannot change the display after a source ends.
A separate commit lock serialises the early and cached writes with source transitions without holding the property-cache lock.
Consecutive episodes retain the existing display-criteria reuse.
Apple TV testing confirmed the earlier switch; other display routes and extended episode chaining remain unverified.

The iOS adapter exposes its sample-buffer layer to the Picture in Picture coordinator and honours background-playback preferences.
A load that starts while the Picture in Picture window is up, such as the next episode or a reopened stream, gives its new core the Picture in Picture state before the file opens, so the window keeps its subtitles.
If Picture in Picture has closed the full-screen player, that load waits for the player to return, because Lucid needs a window to open in, and closing the Picture in Picture window ends it.
Scrub previews use the server's preview sheets first, on every platform; see [Tracks, subtitles and previews](../playback/architecture.md#tracks-subtitles-and-previews).
Without them, native AVAsset frame extraction supplies iOS scrub previews for formats Apple can read.
Sources AVFoundation cannot play are excluded from AVAsset image generation; timeline scrubbing remains available.
Apple TV has no AVAsset frame extraction; its stills without server sheets come from the keyframe reader.
A keyframe still reader that calls Lucid Engine's FFmpeg directly, outside the player's libmpv context, makes the stills where the server has no preview sheets, on iPhone, iPad and Apple TV; see the same section for its gates.

### Interlaced video

Every player sets mpv's `deinterlace` option to `auto` (`VividPlayerCoreBase.videoFilterOptions`), and in mpv's `on_preloaded` hook, before any decoder exists, each file gets `auto`, or `no` when it has HEVC video (`VividPlayerCoreBase.deinterlaceMode(forTracks:)`) or is a small picture in [multiview](../live-multiview.md).
With `auto`, mpv deinterlaces only pictures the decoder flags as interlaced: broadcast and Live TV recordings, DVDs and interlaced VC-1, with FFmpeg's `bwdif` at the field rate, so 1080i50 and 576i play at 50 frames a second and 1080i59.94 at 59.94.
HEVC is left out because it codes interlaced video as separate field pictures, which FFmpeg outputs one at a time, each flagged interlaced; deinterlacing those would treat every field as a woven frame, so interlaced HEVC plays as before.
Progressive pictures never enter the filter, so progressive playback, every Dolby Vision path included, is unchanged.
A flag is not the same as content, though: progressive films carried in interlaced coding (25p films on 1080i channels, many PAL film DVDs, MBAFF-coded files) are flagged interlaced and are now deinterlaced too, at 50 frames a second, as other players with automatic deinterlacing do.
Match Content follows mpv's `deinterlace-active` and asks for the doubled rate; once the deinterlacer has run in a file, the field rate stays for the rest of that file, so a stream that switches between interlaced and progressive pictures changes the display mode once, not at every switch.
mpv removes the filter without draining it when the pictures turn progressive, so one frame is lost at each such switch; that is upstream mpv behaviour.
VideoToolbox frames are copied to memory for the filter, converted from NV12 or P010 to 4:2:0 planar (`bwdif` takes no semi-planar format), deinterlaced into two frames (with NEON only for 8-bit) and uploaded again by the video output; this cost applies to interlaced sources only and has not been measured on a device.
The filter and its conversions were already in the engine, so this works with every published engine release.
`LucidDeinterlaceTests` plays interlaced MPEG-2 and H.264, field-coded HEVC and a progressive control through Lucid's own mpv and FFmpeg in software, as the simulators decode, with the player's own per-file decision; the VideoToolbox copy runs only on devices ([patch specification](../playback/lucid-engine-patch-spec.md#14-lucid-engine-040), section 14.1).

### HDR10+

HDR10+ metadata in HEVC prefix SEI messages already reaches VideoToolbox: FFmpeg passes those messages into each compressed sample, and VideoToolbox copies the metadata to the decoded buffer, which the display layer receives ([patch specification](../playback/lucid-engine-patch-spec.md#514-hdr10-metadata), section 5.14).
This was checked on a Mac with a real VideoToolbox session, not yet on iPhone, iPad or Apple TV, and the engine's VideoToolbox glue test keeps the messages in the sample.
HDR10+ carried outside the bitstream, as VP9 in WebM carries it, does not reach VideoToolbox.

## Player bridge

Vivid's own Swift bridge connects `VividMPVPlayer` to libmpv.
It was written from the [player bridge specification](../playback/player-bridge-spec.md), and it is the only bridge the app uses.
`VividPlayerCoreBase` and `VividPlayerCore` own the mpv context, event loop, requests and ordered delivery.
The video surface, Match Content and EDR, external displays and lifecycle observation are separate components beside them in `iosApp/iosApp/Playback/MPV/`.
Console lines from the bridge start with `[VividPlayerCore]`.

With this bridge and Lucid Engine 0.1.0, the complete iOS simulator suite (as a normal and as an optimised build) and the Apple TV simulator suite pass in CI, and both apps build for devices.
The app now pins release 0.5.3 ([Builds](#builds)).
The full device checklists in bridge section 16.3 and patch specification sections 9.5, 12.7, 13.7 and 14.2 remain outstanding.

### The end of a title

With `keep-open=yes`, mpv pauses itself on the last picture at the end of a file, and the title stays loaded so the viewer can rewind from Next Up.
Play at the end doesn't restart the title: with the pinned mpv, the adapter's unpause was seen to leave mpv paused on the last picture, with no change to `pause` reported, so the adapter still held the request to play.
A rewind from the end lands paused and waits for Play, whether or not Play was pressed at the end first.
For that, `VividMPVPlayer.seek(to:)` drops a Play pressed at the end, or in the quarter second before the adapter confirms the end, and writes `pause` ahead of the seek, without waiting for mpv to take it, so mpv is paused before the playhead leaves the end.
A request to play made before the end, such as playback running into an end that turns out to be false, is left alone, and so is a Play pressed during an end that is called off before it's confirmed.
Before this, a rewind after Play at the end left the adapter reporting playing over a paused mpv, with the clock on the seek target until a Pause and Play.
The player's own request to play is dropped with it, for any rewind from the end that lands paused, so a reload, an AirPlay hand-off or a speed change made while the rewind waits doesn't start playback.
That applies when the target needs a new plan or a fresh load too.
A Play pressed in the same turn as the seek belongs to it and plays on from the target: Next Up's Keep Watching presses Play just after asking for its rewind, and a Prism device that presses Play at the end is sent the group's position just after.
`PlayerViewModel.commitSeek` takes a `VividPlaybackController.SeekRequest` as the seek is asked for, which records whether a Play was still on its way to the engine, and the controller compares it when the seek runs; either order plays, and the adapter writes the unpause again behind the seek when the Play had already reached mpv at the end.
`PlaybackEndSeekTests` covers these rewinds and both orders in the iOS and tvOS simulators; none has been tested on devices yet.

## Audio support

At normal speed, AC-3 and E-AC-3 use compressed output through the Apple AVPlayer resource loader, unless Volume Boost, Enhanced Dialogue or Night Mode is on.
Other formats use decoded PCM through sample-buffer audio.
Lucid owns scheduling; Vivid adds no second audio clock, fixed synchronisation offset or local HLS producer.
Non-unit playback speed switches to PCM before applying the tempo change and restores compressed output on return to 1x.
On AC-3 and E-AC-3 tracks each switch first seeks in place, so Lucid drops the audio already queued for the old output.
Otherwise it plays that queue out, several seconds over AirPlay, with the picture held, then shows the picture without sound until it catches up.
While Volume Boost, Enhanced Dialogue or Night Mode is on, AC-3 and E-AC-3 are decoded at every speed, so the adapter requests no output switch or seek for a speed change; see [Volume Boost and Enhanced Dialogue](#volume-boost-and-enhanced-dialogue).
For fully seekable PCM with no timed video, Lucid Engine 0.4.1 adds a separate [engine refresh](../playback/lucid-engine-patch-spec.md#610-mpv-speed-changes-with-queued-pcm-and-no-video-0050) on speed changes.
Turning the first of them on, or the last off, during playback makes the same switch as a speed change; see [Changing audio settings during playback](#changing-audio-settings-during-playback).
[Audio Delay](#audio-delay) only reschedules the picture and changes nothing in the audio path.

When tvOS playback starts with AirPlay selected, the PCM layout list permits 7.1, 5.1 and stereo, choosing the closest source layout instead of forcing stereo or upmixing.
DTS remains locally decoded; Vivid does not request DTS-to-AAC server conversion.
Other outputs retain `auto-safe`.
Apple’s output API may negotiate a different layout, so an eight-channel player request does not prove eight-channel HomePod delivery.

Vivid's audio output in Lucid Engine enables a four-second PCM read-ahead limit for tvOS AirPlay.
Refills wait when the renderer has at least one second queued and input cannot satisfy a complete read.
A serial-queue timer drives bounded refills and is cancelled on pause, stop and teardown.
On the first start after a seek/reset, the driver replaces the bounded PCM renderer and synchroniser, preserving volume and mute and rejecting delayed notifications from the old renderer.
Explicit renderer failures request an audio reload.
Releases up to Lucid Engine 0.5.1 started the synchroniser before the first buffer was queued, and HomePods then played the sound early.
On an Apple TV 4K (3rd generation) with a HomePod stereo pair, a microphone put AAC and DTS 0.27 to 1.15 s early after a start and about 0.1 s early after a seek, and in place after a pause.
That covers every decoded format, and AC-3 and E-AC-3 too when they are decoded.
Engine patch `0053`, in release 0.5.2, queues the first buffer first.
An engine built with it measured within 0.03 s of the in-sync baseline in 24 of 24 AAC and DTS starts, seeks and pauses, and the picture waits for the speakers for 0.8 to 1 s at a start, as it does for compressed audio.
Ordinary pause/resume and EOF retain their sink.
HDMI, iOS and compressed AC-3/E-AC-3 retain their existing output policy.

Compressed AC-3/E-AC-3 output over AirPlay has its own startup handling.
When a new item starts on an AirPlay route, AVPlayer's clock stays at zero after play is requested.
Trial traces on Apple TV 4K with HomePod speakers (2.0 s reported output latency) showed it still parked after four seconds.
It engaged about 0.85 s after the driver's existing seek-to-start recovery, which runs two seconds after the rate is applied.
Because no audio was pulled while the clock was parked, mpv previously ran video about 2.4 s ahead of the audio until the lead next drained.
This happened at 0:00 and when resuming part-way through.
Mid-play seeks engaged in about 0.5 s and pause/resume in about 0.6 s, with no seek.
On an AirPlay route, Vivid now enables `ao-avfoundation-compressed-anchor-start`.
While the applied rate has not moved the clock, the driver makes a small read every 100 ms, capped at four seconds beyond the startup lead. mpv's audio clock therefore stays on the parked playhead, and video holds its first frame until audio starts.
The option is off by default, so HDMI and the PCM path are unchanged.
The driver also accepts `ao-avfoundation-compressed-start-grace` (default two seconds) for the recovery deadline.
A longer grace only delayed the start, because the recovery is what starts AirPlay's clock, so Vivid sets it to one second on AirPlay routes.
On Apple TV 4K that cut a resumed AC-3 start from 2.9 s to 1.9 s to engage.
Mid-play seeks and resumes engage in about 0.6 s, inside the shorter grace.
Debug traces record when the clock engaged, whether the seek fired and how many anchor reads ran.
A title's first start on AirPlay never engages without that recovery, so the driver also accepts `ao-avfoundation-compressed-first-start-grace`, which applies only until the first start engages.
Vivid sets it to 0.25 s on AirPlay routes, and the recovery then runs once the item is ready.
Later seeks and resumes keep the one-second grace.
The driver's `ao-avfoundation-compressed-buffer` sets how much audio mpv queues for this sink before playback starts (two seconds by default).
On AirPlay routes Vivid uses 1.25 s, because on a resume the extra audio can take over a second to arrive while the stream ramps up, and the picture holds until it does.
Exactly one second was too little: the driver's next read could come up short of its one-second priming reserve, and mpv rebuffered straight after starting.
Resuming from pause has the same parking on a smaller scale: AirPlay left the clock on the paused playhead for about 0.7 s while mpv's clock and the picture ran on, and the picture then froze for about half a second to let the sound catch up.
With `ao-avfoundation-compressed-anchor-resume`, which Vivid enables on AirPlay routes, the driver keeps re-anchoring mpv to the paused playhead with the same small reads until the clock moves, for at most two seconds.
On Apple TV 4K the clock moved 0.61 s after each of three resumes, the picture held until then, and picture and sound stayed within 0.03 s of their pre-pause offset with no freeze.
On Apple TV 4K resuming a 4K Dolby Vision MKV with AC-3 audio, the clock engaged 0.8 to 1.3 s after play instead of 1.6 to 2.9 s, and the picture-to-playback wait fell from up to 1.5 s to under 0.5 s, with no rebuffering.

Incoming packets cannot keep postponing the first compressed-audio seek-to-start recovery while the audio clock is stopped; slow-source extensions before the PCM fallback apply only after that recovery.
The audio output also defers an opportunistic read when its input cannot satisfy the request and enough audio is already queued, so prefetch is not reported as an output underrun that pauses the whole player.
Reads resume as input arrives or the queue drains, preserving real starvation and end-of-file handling.
The engine's audio output host vectors cover these decisions.
With the previous package's patched driver, blurbery confirmed in the local 0.14.3 (30) Apple TV build that the prefetch change removed the pause after the switch.

These options need an engine with Vivid's audio output, which Lucid Engine includes ([Builds](#builds)).
The device results in this section were measured with the previous engine package and Vivid's earlier audio patch: the tvOS native workflow run `35690129461` and signed debug build passed for `c1a6aca`, and on Apple TV 4K (3rd generation), tvOS 27.0, using HomePod gen 2 speakers, blurbery confirmed seeking with audio in sync after earlier candidates had reproduced buffering and seek failures.
This is user-reported device validation of that earlier build; device results with Lucid Engine are not recorded here yet, and long sessions, other routes and a full provider matrix remain unverified.
The [earlier observations](https://github.com/blurbery/vivid/blob/39a8f097ac3804a2fc503a9f0377e24f295afb15/docs/cores/player-engine.md#audio-support) remain available in source history.

Vivid owns the shared audio session across episode changes.
Its native driver uses `ao-avfoundation-manage-audio-session=no`, leaving activation and final deactivation to the app.
Final deactivation uses one shared teardown group to wait for retired native players from every player instance to finish and checks a per-load ownership token, so delayed cleanup cannot release a newer session.
This prevents an old player's asynchronous teardown, or a failed output probe, from deactivating a replacement player's session.
The app also avoids reapplying an unchanged playback category, mode and route-sharing policy.
Native channel negotiation remains enabled; standalone driver users retain session management by default.
Theme music on detail pages also uses the shared session: it sets the `.ambient` category only when no video player or Picture in Picture is up, never deactivates the session, and the engine sets its playback category again when a video loads, so video always wins (see [Detail pages and validation](../app-design.md#detail-pages-and-validation)).

The ownership race is confirmed in code and covered by a shared-session test double.
HomePod startup timing and long episode sequences still require physical-device validation; this change does not remove AirPlay's own buffering or prove the cause of every silent-audio report.

An explicit audio choice wins.
Automatic selection prefers the requested language, then English, then the file default when English is unavailable.
Provider ordinals and discovered source stream IDs remain distinct.
Track switches use the media inventory; server-packaged streams depend on their negotiated inventory.

Stats retain the selected source codec, bitrate and channel description, with the output format shown separately.
The compressed carrier’s two channels are not labelled as stereo.
Stats names Atmos in the output only while compressed E-AC-3 or AC-3 is playing and Apple reports its Dolby Atmos rendering mode, on iOS and tvOS 26 and later; an E-AC-3 source alone does not establish Atmos output.
The ATMOS badge on Apple TV's detail pages describes the file, not what is playing.

### Slow AirPlay starts

Lucid gives up on compressed audio one `ao-avfoundation-compressed-start-grace` after its recovery seek, which on AirPlay is one second, and moves the title to decoded audio (`native compressed playback did not start`).
HomePods can take longer than that.
On an Apple TV 4K (3rd generation) with tvOS 27.2.1 and a HomePod stereo pair, E-AC-3 test clips that changed the TV's frame rate or dynamic range at every start took 0.81 to 1.93 s from the recovery seek when given time, and 10 of 16 were given up on at one second.
A first title is affected as much as one that follows another.
With the hold below, none of 31 AC-3 and E-AC-3 starts on the same set-up were given up on, against 11 of 31 without it, taken in turns across natural endings, cuts part-way through, starts at 30 seconds, quick skips, changes of audio format, and changes of frame rate or range.
Seeks were alike with and without it: some engaged by themselves in about 0.6 s and the rest needed the recovery seek and took about 2 s.
After giving up, the picture carries on as soon as decoded audio opens, without waiting for the speakers.

Once the recovery seek has run, the adapter turns on `ao-avfoundation-compressed-hold` for three seconds (`holdAirPlayStart`).
Lucid doesn't give up while the hold is on, still notices the clock the moment it starts, and has its own second again afterwards, so audio gets about four seconds.
A start that works is no different, and one that never works moves to decoded audio about three seconds later than before.

The grace itself stays at one second, because it also decides how soon a seek whose clock sticks gets its recovery seek.
A new seek ends the hold for the same reason.

`AirPlayStartHoldTests` covers when the hold starts and ends.
It hasn't been checked on a newer Apple TV, a single HomePod or other AirPlay speakers, and the measurements read the audio clock rather than the sound itself.

### Volume Boost and Enhanced Dialogue

Settings > Playback has an Audio section on iPhone, iPad and Apple TV.
It holds Audio Language (moved there from Streaming on iOS and from the Playback group on tvOS), Volume Boost with its Boost Level, Enhanced Dialogue and, when the linked engine has a compressor, [Night Mode](#night-mode).
Volume Boost, Enhanced Dialogue and Night Mode are off by default.
Boost Level offers 125%, 150%, 175% and 200% of the standard level, starts at 150%, keeps its value while Volume Boost is off and is disabled until it is turned on.
All of them are saved locally for each server, profile and device, like the other playback preferences, and never sync.
Reset Playback Settings on iOS turns the three switches off, restores 150% and sets [Audio Delay](#audio-delay) back to 0 ms.
A change applies straight away, to a video that is already playing as well as to the next load; see [Changing audio settings during playback](#changing-audio-settings-during-playback).
The player's Audio popover on iPhone and iPad and the Audio tab of the Apple TV player panel hold the same switches, with Audio Delay.

`VividMPVAudio` in `iosApp/iosApp/Playback/MPV/VividMPVPlayer.swift` turns the three into Lucid options.
The filters share one FFmpeg graph in mpv's `af`, written as a single `lavfi=[...]` entry.
Its stages run in a fixed order, and each is present only when the engine has its filter: Enhanced Dialogue's `firequalizer` while Enhanced Dialogue is on, Night Mode's `acompressor` while Night Mode is on, then the `alimiter`, while Volume Boost is on (applying the boost) or Night Mode is on (at `level_in=1.0000` when Volume Boost is off).
Every stage takes any channel layout and keeps the channel count, and the compressor and limiter turn every channel down together, so a surround mix keeps its balance.
Lucid Engine 0.5.3, which the app pins, has all three; 0.2.0 and earlier have `firequalizer` but neither `acompressor` nor `alimiter`.
See [Filters the engine has](#filters-the-engine-has).

- **Volume Boost** raises the signal by 20·log10(level/100): +1.94, +3.52, +4.86 and +6.02 dB, so 200% doubles the signal level.
  mpv's `volume` property is not used for this, because its scale is cubic (`volume=200` is eight times the level).
  The boost combines with the player's existing 0 to 1 volume and mute.
  Without a limiter, which is the case with Lucid Engine 0.2.0 and earlier, the boost is mpv's `volume-gain`: software gain in decibels on decoded audio, applied after any filter.
  Nothing follows that gain, so a boosted peak above full scale clips; the loudest moments can distort at higher levels, which the Settings footer says.
  With a limiter, the boost moves into the graph as its last stage, `alimiter=level_in=<gain>:limit=0.95:attack=5:release=50:level=0:latency=1`, and `volume-gain` stays at its default of 0.
  `level_in` is the boost as a linear gain, from `1.2500` to `2.0000`, and the limiter then holds peaks to 0.95 of full scale (−0.45 dBFS) on every channel, turning a boosted loud moment down instead of clipping it.
  That holds for the channels Lucid hands the system, and any mix-down to the route comes after the limiter.
  With `audio-channels=auto-safe` the audio output passes the track's own layout to `AVSampleBufferAudioRenderer` (it never narrows mpv's channel map), so on a route with fewer channels (iPhone speakers, headphones, a stereo TV) the system mixes a 5.1 or 7.1 track down.
  On tvOS with an AirPlay route at load time, `audio-channels` is `7.1,5.1,stereo`, so mpv converts a track whose layout isn't one of those before the output, also after the limiter.
  Whether either mix-down of a boosted track can still exceed full scale has not been measured.
  `volume-gain` cannot be used there, because mpv applies it after the filters, where nothing could limit it.
  `level=0` stops the limiter raising its result back to full scale, and `latency=1` takes its 5 ms look-ahead back off the timestamps.
  The Settings footer leaves out the distortion sentence when the engine has a limiter.
- **Enhanced Dialogue** is a single FFmpeg `firequalizer` stage, which handles any channel layout and never adds gain.
  With a front centre channel (3.0 and up), the centre keeps its level and every other channel, LFE included, drops 6 dB.
  Without one (mono, stereo, quad and the rest), the 1.5 to 4 kHz speech band keeps its level, bass below 120 Hz drops 8 dB and the rest drops 2 to 3 dB.
  It runs before the mix-down to the route, so iPhone speakers and headphones also hear the louder centre of a 5.1 or 7.1 track.
  Zero-phase mode moves timestamps back by the filter's 10 ms delay, keeping audio in sync, and mpv rebuilds the filter for the new layout when the audio track changes.
- **Passthrough.** mpv's gain and filters cannot change a bitstream, so while any of the three is on `audio-spdif` stays empty at every speed.
  AC-3 and E-AC-3 are then decoded to PCM like every other format: E-AC-3 with Dolby Atmos plays its 5.1 or 7.1 bed without height objects, and a receiver shows multichannel PCM.
  The adapter then writes `audio-spdif` empty in both directions and skips its seek in place because the output is never swapped.
  With all of them off, Lucid's options are exactly as before, apart from `audio-delay`, which is always set and is `0.000` by default.

Measured on a Mac with mpv 0.41.0 (Lucid's mpv version) and Homebrew's FFmpeg 9.0.2, whose `firequalizer` differed from Lucid's FFmpeg at the time, 8.0.1, only by an extra input check: with the exact `af` string Vivid builds, 1 kHz, 3 kHz and 60 Hz tones on every channel came out with the front centre unchanged (within 0.03 dB) and the other channels 6.0 dB lower in 5.1(side) and 7.1, and at −2, 0 and −8 dB in stereo and mono.
`volume-gain` raised the level by exactly the four values above.
Switching between stereo, 5.1 and mono tracks during playback and seeking kept the filter running, with no "Disabling filter" error, and the filter added roughly 0.2% of one Mac core on 96 kHz 7.1.

The limiter and compressor stages were first measured on a Mac with Homebrew's FFmpeg 9.1, before any Lucid Engine had the two filters; `LucidAudioEnhancementTests` now measures them through Lucid's FFmpeg 8.0.4 as well (below).
The measurement used the exact stage strings Vivid builds and 3 kHz sines on every channel, in mono, stereo, 5.1(side) and 7.1.
The results were identical on all four layouts, and each kept its channel count.
- A full-scale sine boosted to 200% peaked at −0.45 dBFS, the limiter's ceiling, instead of 6 dB over full scale.
- A sine peaking at −20 dBFS came out exactly 6.02 dB higher at 200%.
- Night Mode with the limiter raised a sine peaking at −40 dBFS by 6.02 dB and lowered a full-scale sine by 8.6 dB, which brings the two 14.6 dB closer together.
- Neither the compressor nor the limiter (with `latency=1`) moved the onset of a tone burst by a single sample.

`LucidAudioEnhancementTests` measures through Lucid itself: it decodes generated tones with the adapter's options to mpv's PCM file output and checks each channel's level, the largest sample and that no filter was disabled.
It builds the options for the filters the linked engine has.
When the engine has the limiter and compressor, it measures the limiter's ceiling, the exact boost below it and Night Mode's effect on a quiet and a full-scale tone.
With an engine without them (0.2.0 and earlier) it checks that Volume Boost builds no graph, that Night Mode leaves the options at their defaults with passthrough kept, and that playback with every setting on logs no filter error on mono, stereo, 5.1 and 7.1.
Its probe test also requires the linked engine to have both filters, so a pin back to an engine without them fails it.
The live-change tests load paused and wait for mpv's first `PLAYBACK_RESTART` event, then write the properties a live change plans and an `audio-delay`.
They seek back to the start to discard samples buffered with the old settings, then measure one second of settled output before the end of the tone.
They cover Volume Boost and Enhanced Dialogue, and turn Night Mode on and off when the engine has the compressor and limiter.
With Lucid Engine 0.3.0 linked, the class passed on iPhone 18 Pro and Apple TV 4K simulators (iOS and tvOS 27.2) before the live-change harness was revised.
CI runs the class on both platforms.
Before that seek was added, the live-change tests failed intermittently in CI: the tvOS failure read the level from before the change on both channels, and it wasn't reproduced on a Mac, under CPU load included.
It isn't confirmed yet that the seek ends those failures.
When one of them reads the wrong level, it prints and attaches what the render did: the first channel's level in each quarter second of the output, each property it set, the seek and the unpause with the status each returned, where playback was and what was set when the file loaded, at each playback restart and seek and at the end, and the newest 400 lines of the engine's events and log, timed from the load.
`AudioEngineOptionsTests` covers the option strings and the live-change plans for engines with and without the two filters, without an mpv context.
Listening tests on Apple devices, receivers, AirPlay and Bluetooth have not been run for Volume Boost with the limiter, Night Mode, Audio Delay or changes during playback.

### Night Mode

Night Mode turns loud sounds down and quiet sounds up, for listening at low volume.
It is FFmpeg's compressor: `acompressor=threshold=0.1:ratio=4:attack=10:release=300:knee=2.8:link=maximum:detection=rms:makeup=<gain>`.
Sound above −20 dBFS RMS, measured on the loudest channel, rises a quarter as fast as it does in the source.
The compressor reacts in 10 ms and lets go over 300 ms.
With a limiter after it, the stage adds 6 dB of make-up gain (`makeup=2.00`), so quiet sound comes up, and the limiter stage follows with `level_in=1.0000` when Volume Boost is off.
The make-up gain needs the limiter, because the start of a loud sound passes before the compressor reacts; without a limiter the stage uses `makeup=1.00` and only turns loud sound down.
The engine pipeline enables the two filters together, so the second case is not expected in a published engine.
The compressor looks at nothing ahead of time, so it adds no delay.
`loudnorm`, which the engine also has, is deliberately not used, because its analysis window holds audio back for seconds.

Night Mode counts as an enhancement like the other two: while it is on, AC-3 and E-AC-3 are decoded to PCM, and Dolby Atmos plays as its surround bed.
Without a compressor, which is the case with Lucid Engine 0.2.0 and earlier, a saved Night Mode is ignored entirely (`VividAudioEnhancement.supported(by:)`): no filter is set, passthrough stays, and the Night Mode switch is left out of Settings and the player.
The saved value is kept, so it applies once the app links an engine that has the compressor.

### Filters the engine has

Lucid Engine's FFmpeg enables an explicit list of filters.
Release 0.3.0 was the first with `alimiter` and `acompressor`, which the [engine pipeline](lucid-engine-build.md#differences-from-todays-binaries) enables.
Both filters remain in the pinned release, 0.5.3.

mpv builds a `lavfi` graph only when playback starts and disables the whole graph when it names a missing filter, so Vivid checks before it puts a filter in a graph.
The C shim in `iosApp/CShims/VividAudioFilterC/` provides `vivid_audio_filter_available(name)`, which calls `avfilter_get_by_name` in the linked libavfilter.
`LucidAudioCapabilities` (`iosApp/iosApp/Playback/MPV/LucidAudioCapabilities.swift`) holds two flags, `limiter` and `compressor`, and reads them once for the process (`.linked`).
The adapter and `PlayerSettings.audioCapabilities` both start from that value.
The adapter's copy is private state that nothing outside it writes.
Tests replace only `PlayerSettings.audioCapabilities`, and the `VividMPVAudio` functions take a `capabilities:` argument, which is how `AudioEngineOptionsTests` covers engines with and without the filters.
With Lucid Engine 0.5.3 the limiter and Night Mode are available: when Volume Boost is turned on it moves into the graph's `alimiter`, and Night Mode is offered, off until it is turned on.
With an engine without the filters (0.2.0 and earlier) Volume Boost is `volume-gain`, Enhanced Dialogue is its `firequalizer` graph, and Night Mode is not offered.

### Audio Delay

Audio Delay moves the sound later or earlier against the picture, for speakers and headphones that add their own delay.
It runs from −2000 to +2000 ms in 50 ms steps (`VividAudioDelay`), and a positive value plays the sound later than the picture.
It is set only in the player: the Audio popover on iPhone and iPad and the Audio tab of the Apple TV player panel.
`PlayerSettings.audioDelayMs` saves it under `player.audioDelayMs` for each server, profile and device, like the other playback settings, and it never syncs.
A stored value is snapped to a step when it is read, and Reset Playback Settings sets it to 0.

The delay is mpv's `audio-delay`, in seconds.
The adapter sets it as an option on every load, so it survives reloads, track switches and next episodes, and as a property when it changes during playback.
It works the same for compressed passthrough and PCM.

Checked against the mpv 0.41.0 source and Vivid's patches:
- `audio-delay` never touches the audio output or its samples.
  mpv only reschedules video against its audio clock (`mpctx->delay` in mpv's `player/command.c` and `player/video.c`).
- A change during playback does no reset, reinitialisation or seek.
- Vivid's audio output patches (mpv `0012` to `0018`) never read it, so the AirPlay anchor, grace and recovery logic and the bounded tvOS PCM look-ahead are unaffected.
- Both timing modes of Vivid's video output (the host clock on tvOS, media time on iOS) follow mpv's schedule, so the delay applies once.

Consequences:
- A step briefly holds a few video frames (sound earlier) or drops a few (sound later) while the picture takes up the change.
  Each change calls the session recorder's settling window, so the frame-drop and A/V sync statistics ignore the adjustment.
- With a positive delay the picture can run for up to that long without sound at a file start, a keyframe seek or a resume, before the audio joins, because mpv 0.41 pads no silence there.
- A compressed start is only as fine as one AC-3 frame, about 32 ms.
- Subtitles follow the picture, and `time-pos` follows video.

Audio Delay has not been tested on devices yet.

### Changing audio settings during playback

Volume Boost, Boost Level, Enhanced Dialogue, Night Mode and Audio Delay apply to a video that is already playing.
Before this, Lucid read them only when it loaded a title.
`PlayerViewModel.observeAudioSettings()` watches `PlayerSettings` through Observation, so the in-player controls, Settings > Playback while Picture in Picture plays, and Reset Playback Settings all reach the engine.
It calls `VividPlaybackController.setAudioEnhancement` and `setAudioDelay`, which call `VividMPVPlayer.setAudioEnhancement(_:)` and `setAudioDelay(milliseconds:)` in `iosApp/iosApp/Playback/MPV/VividMPVPlayer+Transport.swift`.
The adapter ignores a value it already has, and each load still reads the saved settings.

`VividMPVAudio.liveChanges(...)` plans the property writes for an enhancement change, and only values that differ are written, except after a failed change (below): `af`, `volume-gain` and `audio-spdif`.
- When the first enhancement turns on at 1x, `audio-spdif` is emptied first and `af` and `volume-gain` follow, because neither can work on a bitstream.
- When the last one turns off at 1x, `af` and `volume-gain` are cleared first and `audio-spdif` then returns to `ac3,eac3`.
- Only when that `audio-spdif` write swaps the output, which is on an AC-3 or E-AC-3 track, does the adapter queue `seek 0 relative+exact` just before it, the same pattern as a speed change.
- Nothing seeks when the track is already decoded: at a speed other than 1x, with another enhancement already on, or when only the boost level changes. The one exception is the change after a failed one, which writes `audio-spdif` again and so seeks on an AC-3 or E-AC-3 track.
- On any other codec at 1x, `audio-spdif` is still written, as a speed change does, and nothing seeks.
  Through release `0.3.0`, mpv rebuilt its decoder and filters but kept the output, so the picture stood for about as long as the output's queue.
  In release `0.4.0`, mpv patch `0019` keeps the audio chain for an immediate write on a track decoded to PCM on the player thread ([engine 6.9](../playback/lucid-engine-patch-spec.md#69-mpv-an-audio-spdif-write-that-leaves-the-decoder-as-it-is-playercommandc)).
  The new list must select no passthrough decoder for the track.
  Timelines, threaded decoders, queued callbacks and PCM after a failed passthrough attempt still take the usual rebuild path.

The writes queue behind any speed change in the same serial task, because both write `audio-spdif` and each is planned from the state the one before it leaves.
The plan is made when the queued change runs, not when it is asked for, from the enhancement and speed Lucid last took in full and the track playing at that moment, so an audio track switch or a failed earlier change can't leave it planned for the wrong output.
A failed write stops the rest and playback carries on; the failure is traced (`mpv_audio_enhancement_failed`).
The order of the writes means stopping part-way never leaves a filter or gain on a bitstream, and the adapter goes back to the enhancement Lucid last took in full for the next speed change.
Lucid may still hold part of the failed change, so the next enhancement change, the same one asked again included, writes all three properties rather than only the ones that differ.
During an AirPlay video hand-off on iPhone or iPad the receiver plays its own stream, which these settings don't reach, so `VividPlaybackController` holds them back from the paused Lucid and the player's audio settings are dimmed and disabled.
The adapter holds back a change that was already queued when the hand-off began as well, and stops one that is part-way through its writes, which the next change then rewrites in full.
A speed change that returns to passthrough after a failed enhancement change clears `af` and `volume-gain` first.
When Lucid takes the title back without a reload, the view model applies the saved settings again; a reload reads them itself.
The Settings pages read these switches from `PlayerSettings` directly, so a change made in the player shows there too.
Writing `af` rebuilds mpv's filters and keeps the output.
`volume-gain` is applied as the driver reads, so over tvOS AirPlay PCM a change is heard after the audio already queued, up to the four-second look-ahead.
Audio Delay is a single `audio-delay` write, described [above](#audio-delay).
Device check 90 in the [patch specification](../playback/lucid-engine-patch-spec.md#142-device-checks-added-to-95) covers live changes to `audio-spdif`.

### Interruptions and lost headphones

During AC-3 or E-AC-3 passthrough, the `AVPlayer` clock can stop while mpv still counts as playing.
Through Lucid Engine 0.3.0 the picture could then freeze until the viewer paused and played, or sought.
In 0.4.0, mpv patch `0017` keeps watching the clock after playback starts.
After a route change or another event, the sink can retry rate 1 once per event window but needs to see the clock move again before it can fall back to PCM.
It only falls back for a stall if the player stops reporting playback and every readable clock stays still after a retry despite enough audio having been delivered.
The block on passthrough applies only to that mpv instance, format and reload.
Patch `0018` logs the player's time-control state and reason for waiting (see [the audio output](lucid-engine-architecture.md#audio-samples)).
An interruption or a lost route latches the stall watch off until mpv unpauses the output.
The adapter sets `ao-avfoundation-compressed-hold` only for [slow AirPlay starts](#slow-airplay-starts), and reads the time-control line only for the latest-playback record.

The hold belongs to the app, not to one player: `VividPlaybackHold` reads the audio session's interruptions and route changes once, and pauses every `VividPlaybackController` with a committed load that the viewer wanted playing.

- When an audio session interruption begins, each such player pauses through its ordinary `pause()`, so the controls, Now Playing and the play intent agree.
  Playback is then held until the viewer's Play.
- When the interruption ends, nothing resumes, whatever the system suggests, and the hold stays.
- An interruption over a player that was already paused pauses nothing, and holds it only until the interruption ends.
  Each interruption takes its own end, so an alarm that rings during a call ends with the call still holding, and the viewer's Play leaves none pending.
  An interruption that holds nothing, with no player open or a player that is closing, isn't kept, and if iOS ever sent a second begin for one interruption, the hold would stay until the viewer's Play.
- On iPhone and iPad an interruption whose reason is a disconnected route pauses and holds nothing, as the route change below does that.
  An interruption's end carries no reason, so Vivid keeps the interruptions that have begun in order and takes an end as the end of whichever began last.
  A route-disconnected interruption that begins during a call takes the next end, so it can't end the call's interruption, and a call that begins after one takes its own end.
  The end of a route-disconnected interruption often never arrives, so it stops waiting after 5 seconds and can't take a later call's end.
- When headphones, a Bluetooth or USB output or a car goes away (a route change of `oldDeviceUnavailable` whose previous outputs included one), playing players pause the same way, following Apple's guidance, and playback is held until Play.
  AirPlay, HDMI and the built-in speaker don't count.
  An output that goes away during an interruption holds playback until Play even when it was already paused.
  So does one that goes away while a player is open with nothing committed yet (its title still being prepared or opened), or while a hand-off the viewer accepted is on its way: the title then opens paused instead of starting on the speaker.
  The next episode counts as waiting from the start of the change, even while the previous episode is paused and Vivid is still sending its final progress and stopping its session.
  Losing the output over a paused title with no replacement on the way holds nothing.
- The first Play after an interruption began, of either kind, or after one of those outputs went away asks for the audio session again (`setActive(true)`) before the engine starts.
  A refusal doesn't stop the Play, and the next Play asks again, from whichever player makes it.
- Play and Pause in the Picture in Picture window go through the controller's `play()` and `pause()`, like the player's own.
  The window's Pause clears the play intent, so a Play still waiting can't win over it, and the window's Play applies the speed set while the player was paused, such as a Prism group's.
- Leaving the app with Background Playback off pauses an open title through the controller's `pause()` too, so it stays paused on return, and a reopen or recovery meanwhile opens paused, until Play.
  A load still opening keeps its play intent and plays when it finishes.
  So does a title whose AirPlay receiver is still being tried, so the receiver starts playing; if none takes it, it stays paused.
- An engaged AirPlay video hand-off is paused by a hold too, and the receiver doesn't start, change speed or resume after its first seek until the viewer's Play.
  The receiver's own remote can still start it, without ending the hold.
  That remote never changes the play intent, so Next Up's credits count and the automatic skips read `VividPlaybackController.isPlaybackWanted`, which asks the receiver once it has started the title.
- What the engine reports never ends a hold.
  Stopping, reloading or replacing a player keeps it, so a reload or the next player opens paused.

Only the viewer's own action on this device can end a hold and start playback in one step.
That is the player's Play, its gestures and keyboard, the Siri Remote, Play on the Lock Screen, in Control Centre or from a Bluetooth accessory, the Picture in Picture window's Play, Play Now and Keep Watching on Next Up, Retry, Skip on a cinema intro, and picking a title or a queued item.
Each is stamped when it happens (`ViewerStartStamp`), and counts only if it happened after the hold began and after anything added to it, so a request made before a call that is delivered during it, such as a hand-off or Choose for me, opens paused.
An action that is delivered later keeps the stamp of the press itself: a queue pick that waits for its sheet to close, Shuffle while it gathers episodes, Play pressed before the next episode is known, and Choose for me's Play.
A hold that begins between the press and the delivery opens the title paused, or leaves an in-player queue pick in the queue, and a later Start Over or Play Downloaded choice is a press of its own.
That holds even when the hold has ended by itself before the delivery, such as a call that came and went while the title loaded or while a hand-off waited for the other device: `VividPlaybackHold.permitsPlay` refuses a stamp from before any hold that began, or was added to, after it, whether or not that hold is still in place.
`VividPlaybackController.playOrigin` holds the current request to play, or is nil after Pause.
At the start of `beginFreshLoad` and before the Cinema Intros lookup, `pendingStart` records the hold generation for an automatic start and remembers how many times the viewer has pressed Play.
A call that begins and ends during either wait invalidates that start.
An automatic retry keeps the original generation unless a later viewer Play replaces it.
When preparation finishes, `resolvedStart` takes a newer viewer Play still in force.
A Play left over from the outgoing title cannot replace the pending start.
If the viewer presses Play while the title opens, the controller uses the stamp of that press in place of the original request.
A later hold still keeps the title paused.
Series and season Play, Shuffle and a queue pick count as a waiting player while episodes load or the queue sheet closes, until the player takes over or the request is dropped.
An external Play link counts as a waiting player from arrival through sign-in and presentation, but delivery of the link is automatic and never ends a hold.
The title opens paused if a hold is still in place or a new hold began after the link arrived.
The first picture reports the actual playback state to Now Playing, so a paused load reports a rate of zero.
On Apple TV a player page's stamp goes when the page is popped or replaced, so an equal page pushed later never inherits it.
Once a hold is in place, every further interruption and every further loss of headphones adds to it, even while no player has a committed load (a title the viewer picked is still being prepared, say), so a Play or a title asked for before that addition doesn't start playback after it.
With no hold in place, a call over a player that is open but has nothing committed (a title still being prepared) holds it until the call ends, and the old start stays invalid afterwards.
With no open or expected player and no existing hold, an interruption or lost output holds nothing.
A player page appearing on screen is never the viewer's action.
`VividPlaybackController.beginLoad(_:shouldPlayWhenReady:origin:)` takes the origin, automatic by default, and `PlayerViewModel.beginFreshLoad` and `loadVivid` pass it on: an automatic load opens paused while held and asks the hold again once the engine has opened.
Automatic callers start playback with `play(origin: .automatic)`, which a hold refuses; the plain `play()` is the viewer's and ends the hold.
A viewer's action that starts playback a little later, such as Play Now, a queue pick, Keep Watching's seek back from the end, Skip on a cinema intro or a title they picked, ends the hold at the press (`VividPlaybackHold.acceptViewerStart`), so what follows runs as with no hold and a Prism group hears of the Play.
The hold's pause had dropped the play intent the title ended with, so when Keep Watching's seek back can't stay on the loaded stream, the reload or reanchor it causes takes the viewer's Play (`VividPlaybackController.playWhenSeekReloads`) and opens playing.
A call that ends while an intro is being prepared still leaves the movie paused if the intro fails, unless the viewer pressed Play after the call.
That Play carries through to the movie even if the intro fails to open.
Skip ends the hold before the next intro is prepared, so a film that takes the place of an intro that then can't load isn't held back, while a hold that begins after the Skip still keeps that film paused.

Everything else waits during a hold:

- Recovery reloads, same-route reopens, credential and session renewals, replans, and quality, track and burn-in reloads open paused.
  A replan's replacement keeps the play or pause the viewer last chose, so it opens paused while held.
- Next Up cannot advance during a hold.
  The fixed timer during credits or after the end stops at its next tick, even if the call ended between ticks.
  The count based on remaining playback time pauses with the episode and follows it again when the viewer plays.
  Ending the hold alone doesn't restart the fixed timer.
  The viewer can turn autoplay back on after the hold or choose Play Now, and after the viewer's Play the episode's own end plays on as usual.
  If the next episode arrives after a call that came and went while the postroll was open, it stays available for Play Now without a countdown.
  Next Up doesn't reserve or load a queued title meanwhile.
- A cinema intro that ends or fails still moves on, and the next intro or the movie loads paused.
- The automatic intro and credits skips wait: an intro countdown stops without skipping and starts again once the viewer plays, and credits are skipped at the first time report after that.
- A Silo server's or administrator's `unpause`, and `play_pause` on a paused player, are refused with `player_not_ready`, with no "resumed" notice and no Play sent to a Prism group.
  Pause, seek, stop and terminate work as before.
- A scrub that began while playing cannot automatically resume across a hold on iPhone, iPad or Apple TV.
  Apple TV remembers the hold generation at selection, so a call that ends before the viewer presses Select again still cancels the automatic resume.
  Moving the playhead still commits the seek, including one outside the loaded stream.
  Leaving the Apple TV timeline without moving sends no seek.
  Play/Pause during a selection or a hold-to-seek session is the viewer's own Play, so it ends the hold and plays from the chosen time.
- The sleep timer is separate: it pauses and cancels autoplay as before, and never ends a hold.

Holding and waiting aren't sent to a Prism group, though a chosen time played with Play/Pause sends it the seek and at most one Play; see [Keeping in step](../playback/README.md#keeping-in-step).
While the group is playing, its Play and position aren't applied to a held device on the same title, and drift correction leaves the device alone.
The group's Play is checked against the hold again as it is carried out, and a Play refused for a hold is never sent to the group.
The group's new title, a renewal and any reload a seek causes open paused on a held device, and the hold stays.
A group that was playing while the device was held, whatever the device showed then (the group's title, another while the group's loaded, or an error), has that Play, its position and any renewal left unapplied after the hold too, when the hold ends by itself: `PrismSyncEngine.groupPlayHeld` stays set, so the first picture of a reload or of the group's title doesn't apply the Play, and a player stopped on an error isn't renewed.
The group title itself opens paused even if the call ended before the engine started opening it.
Playback of the outgoing title cannot clear `groupPlayHeld`.
Prism checks that the player is ready, playing the group's current title and no longer held before it clears the flag on a tick.
When Next Up or Play Now changes the title here, Prism checks the original start again after looking up the title for the group.
If a call came and went during preparation or the lookup, Prism announces the title paused unless the viewer pressed Play again.
The viewer's Play, a local action that changes the group's state or a new state from the group also clears the flag.
If the device is still held when a new group Play arrives, the hold applies again.
A pause or a speed change the viewer makes on a held device is sent at the group's position, not at the place the held player stopped.
The viewer's next Play there resumes a paused group from the group's position, and moves the device itself there, as it does after a hold the group played on through.
Prism sees a hold the moment it begins (`VividPlaybackHold.holdBeganNotification`), not at its next tick.

A restart of the system's media services holds playback in the same way and rebuilds the player paused; see [After a media services reset](#after-a-media-services-reset).
Theme music on detail pages plays through its own player and isn't held back.
Each hold, what ended it and how long it lasted go into the [latest playback](../app-design.md#latest-playback) record, along with the interruptions and route changes the audio session reported.
None of this has been tested on devices yet.

### After a media services reset

When iOS or tvOS restarts its media services it posts `AVAudioSession.mediaServicesWereResetNotification`, and every AVFoundation object the app holds is dead, including Lucid's audio output and its passthrough `AVPlayer`.
Vivid answers in two steps, and neither of them plays anything.

- `VividPlaybackHold` reads the notification beside the interruptions and route changes.
  While a player is open it holds playback until the viewer's Play, pauses every player that was playing through its ordinary `pause()`, and has the next Play ask for the audio session again.
  It does this before any player hears of the reset, so a Prism group and every automatic path find the hold already in place.
  A player that was already paused is held as well.
  An accepted hand-off counts as an open player while the receiving device waits for the sender, so an earlier press cannot start playback after a reset.
  Other pending starts, including an external Play link waiting for sign-in, count too.
  With no open or expected player it does nothing.
- Each `VividPlaybackController` counts the reset and tells its player, and `PlayerViewModel` then opens what was open again on a new engine (`PlayerViewModel+MediaServicesReset.swift`).
  A new load sets the audio session's category and activates the session before building a new Lucid core.
  A load or background restore records the reset count when it builds that core (`coreBuilt(for:)`).
  A reset during an activation retry leaves the new core alone, while one during file opening can invalidate it.
  Nobody asked for that load, so the hold opens it paused, and only the viewer's own Play resumes.
  Play during startup ends the hold, but a later Pause still leaves the new engine paused.

The rebuild works like the reopen after a dropped connection: one at a time, behind the loading spinner, and a failure of the rebuilt load is the rebuild's to answer.
It has no allowance to spend and waits for no network.
The position is the player's own, read again just before the new load starts, and never the dead engine's.
A seek the rebuild was given, and any made while it runs, is kept apart from that engine's clock (`PlayerViewModel.resetRebuildSeek`): a late clock sample from the dead engine is dropped instead of moving the player off the target, and the new engine opens there.
If the viewer seeks while the replacement opens, Vivid queues the latest target and seeks once the engine is ready, including on downloads.
A seek made while Silo prepares a replacement plan is checked against the new stream's window.
If it falls outside that window, Vivid asks for another plan after the first commits.
If a Silo route fails, Vivid carries the latest target into the next route and checks it against that route's window too, even if the failed load already took the queued seek.
If there is no next route, Retry keeps the target.
With no reset, none of this code does anything.

- A Silo plan opens the committed plan again with the credential the account holds now.
  If the plan requires fresh headers, Vivid checks the committed session and rebuilds the request.
  If either check fails, stream recovery handles the failure without reusing the old request.
  Silo starts a progressive remux at the playback position because reopening its URL would rewind playback.
  If the server lacks reanchoring support or Vivid cannot start the replan, Vivid requests a fresh session at the saved position with the current file and track choices.
  If Silo explicitly ends the session, Vivid honours that decision without trying another route or renewing it.
  If Silo reports the session missing, the new session starts at the latest seek made while the reanchor was waiting.
- An Emby, Jellyfin or other URL stream opens the same URL again with the same headers and the same server session.
- A download opens its file again.

The viewer's choices come back through the same steps a reopen uses.

- The audio track that was playing is asked for again by its place in the file, and a Silo stream that carries only the chosen track still carries it.
- The subtitle comes back whatever its kind: one of the file's own, a server's subtitle file, a download's, a Silo file or stored subtitle picked on the device, an OpenSubtitles file with its offset, a second subtitle, and a Silo translation that is still running or finished.
  Off stays off.
  A second subtitle is only put back in the same file of the same item: when a reanchor or the next route adopts another version, the id would name an unrelated track there, so it is dropped.
  On Emby and Jellyfin, an embedded track chosen after a quality change takes precedence over the subtitle file carried by the earlier request.
  A reset keeps stored subtitles Silo announced after the plan opened, including a finished translation.
  If a translation finishes while the new engine opens, the 20-second timeout waits for both the selection to return and the stored subtitle fetch to finish before it can remove an empty live track.
  Vivid resolves their paths again with the current API credentials and keeps the current OpenSubtitles offset, even during an adjustment.
- Subtitle style, Audio Delay, Volume Boost and its level, Enhanced Dialogue and Night Mode are read from Settings by every load, with [this viewing's subtitle delay](../playback/README.md#iphone-and-ipad-controls), and the player applies the subtitle style and delay again once the load has opened.
- Speed, including a Prism group's speed, volume, mute and the picture's aspect are applied again to the new engine.
- A fresh Silo session carries the current quality choice, while a reopen keeps the same stream.

A touch-and-hold for 2× and a replay's borrowed subtitles are not kept, as with any other reload.

What it leaves alone, and what it waits for:

- A fresh load, replan, same-route reload or reopen that is in flight when the reset arrives is left to finish.
  If the reset interrupts engine startup and the load fails, Vivid tries the same source again at its requested position and checks the hold again.
  The retry honours Play pressed after the reset unless the viewer has since paused or another hold has begun.
  A seek committed during that startup reached no engine, so the retry opens at its target instead, or queues it as a reanchor when the stream can't reach it.
  A reopen waiting for playback to settle hands control back to the reset as soon as it sees that its engine predates the reset, and checks once more when its 12 seconds run out, so a reset during the last moment isn't taken for a readiness timeout.
  A load that finishes on an engine started after the reset needs no further rebuild.
  An early end the dead engine reported in the meantime is dropped with it.
  Events from any other load epoch are discarded.
  While the active load still has the invalidated engine, Vivid ignores its first frame, playing state, failures, restore failures, clock and end events, even after the pending rebuild flag clears.
  A late first frame or audio-only start from that engine cannot start progress reporting.
  A start already recorded still counts.
  Even near the end, the title stays incomplete and Next Up waits for the replacement to reach the end.
  An end the player had already taken before the reset stays as it is.
  A rewind that rebuilds the engine drops a Play left at the end, but keeps a Play pressed with the seek, including Keep Watching.
- A newer load (Next Up, a queued title, a Prism group's title, a seek that reloads, a quality change, a hand-off) cancels a rebuild and owns the outcome, including the position.
  If Silo has lost the session, starting a new load cancels the renewal even while Vivid is saving the old title’s progress.
  Vivid checks that the same load and session are still active before it renews them.
- A second reset during a rebuild is checked when that rebuild ends.
  Only an engine built before the latest reset needs another rebuild.
  If the second reset stops the new engine opening, Vivid tries the same source and position again.
  Nothing rebuilds a second time without a new reset.
- A title that has ended keeps showing its end, with Next Up as it was, and nothing runs the end of the item again.
  Keep Watching plays the last ten seconds on a new engine.
  A seek alone rebuilds at the requested time and leaves playback held.
  If the seek falls outside the stream, even before the start of a Silo HLS playlist, Vivid asks for a new plan or reloads at the requested time.
  A seek outside the stream that arrives while a rebuild runs is queued as a reanchor behind it, and a later seek takes the queued one's place (`commitSeek`), so the earlier target can't overtake it once the new engine has opened.
- The Retry screen, a player that is closing and a session torn down in the background are not rebuilt.
  Retry and the Play that restores a torn-down session each build a new engine themselves.
- On iPhone and iPad an engaged AirPlay video hand-off ends as it does when the receiver's item fails, because the receiver's player is dead too.
  Lucid takes the title back at the player's position through the hand-off's usual fresh load, which starts a normal server session, or in place when no receiver session had been committed, and that load is then rebuilt.
  Both stay paused until Play, and the receiver can be picked again afterwards.
  The fresh load restores the secondary subtitle if the same file opens.
  If it fails, Retry keeps the receiver's last position.
  At the end of the title, Vivid ignores late failures and route changes from the dead receiver so Next Up stays in place until the viewer picks another title or seeks back.
  A title already loading retires the previous receiver itself.
  Seeking back opens the local player at the requested position without sending another seek to the dead player.
  A probe or a receiver session still being prepared is dropped by the rebuilt load, as by any load.
- If Picture in Picture has closed the full-screen player, the rebuild waits for the player to return so Lucid has a window to draw in.
  A seek during that wait sets the position for the rebuild, including when the latest seek needs a new plan.
  The player ignores Picture in Picture skips from a previous load epoch.
  It adds each current skip to the player's source time and calls `commitSeek`, so consecutive skips build on the latest target and each goes to Prism once.
  Playback stays held until the viewer presses Play.
- While a transfer to another device awaits acceptance, the sender keeps its load and withholds progress reports.
  A cancelled transfer lets it rebuild, while an accepted transfer retires it.
  A device receiving a transfer confirms it only after Play and once playback has moved.
- If the audio output changes while a reset is waiting or the replacement stream is opening, Vivid checks the current route once the rebuild or reanchor finishes.

A rebuild that fails takes the ordinary failure path (`handlePlaybackError`).
An Emby or Jellyfin stream or a download ends at Retry, or at a new session when the server says the old one has gone, and a Silo plan whose rebuilt stream wouldn't open ends at Retry as well.
The position is put back to where playback was before the failure is handled, or to the latest seek target the rebuild was given or had queued, even when the failed load had already disposed its engine and cleared that queue.
Retry then resumes there, and the resume point saved on the way out, the final progress report when the player closes and a transfer to another device all carry that position.
A reanchor or next-route replan made for a reset that is abandoned with nothing taking its place ends at Retry as well, because the engine the reset killed can't be gone back to.

Vivid releases the saved source and its headers when the load ends or another load replaces it.
The [latest playback](../app-design.md#latest-playback) record counts each reset it sees.
If the stream address changes or the old record has closed, recovery starts a new record and leaves the reset count in the old one.
The record includes reset counts, recovery outcomes and the times of recent steps.
Apple TV omits these details from its summary but includes them when the viewer sends the record.
If several resets share a recording, its totals include them all.
Only the latest reset's steps follow it into a new recording, timed from when the recorder adds them there.
The simulator can't restart its media services, so the tests post the notification to an engine that still works.
What a real reset does to Lucid's teardown, to Picture in Picture and to an AirPlay receiver has not been tested on devices.

## Buffering and quality

Lucid keeps packets in memory ahead of the playhead (`demuxer-max-bytes`), to ride out a slow network, and behind it (`demuxer-max-back-bytes`), so a skip back plays from memory instead of opening a new request.
These are limits, not startup fill requirements.
mpv lends the back buffer whatever forward space is unused, so over a long play the cache grows to the sum of the two.
That sum is the real memory ceiling; the forward limit only decides the split once a stream fills both, which a high-bitrate remux always does.
An 80 Mbps remux needs about 9.5 MiB a second, so a 10 second skip back needs about 100 MiB behind the playhead.
Until December 2026 every device kept 256 MiB ahead and 16 MiB behind, about 1 second of such a remux once the forward buffer filled, so every skip back fetched from the server again.

`VividDemuxerCacheBudget` picks the split at each load from the device's memory.
A live TV playlist's channel is the exception: at live it gets 96 MiB ahead and nothing behind, or up to 64 MiB behind where its past can be played, and more once the viewer pauses it; a small picture in [multiview](../live-multiview.md) gets 32 MiB ahead and nothing behind (see [Live TV's own player](vivid.md#live-tvs-own-player)).

| Device memory | Ahead | Behind | Ceiling | Measured behind at 80 Mbps |
| --- | --- | --- | --- | --- |
| Apple TV HD (2 GB) | 192 MiB | 80 MiB | 272 MiB | 7 s (about 15 s of a 40 Mbps 1080p remux, calculated) |
| Apple TV 4K, first and second generations (3 GB) | 192 MiB | 128 MiB | 320 MiB | 11 s |
| Apple TV 4K, third generation (4 GB) | 256 MiB | 160 MiB | 416 MiB | 15 s |
| iPhone and iPad with 3 GB | 192 MiB | 80 MiB | 272 MiB | 7 s |
| iPhone and iPad with 4 GB | 256 MiB | 128 MiB | 384 MiB | 11 s |
| iPhone and iPad with 6 GB | 256 MiB | 192 MiB | 448 MiB | 19 s |
| iPhone and iPad with 8 GB or more | 256 MiB | 256 MiB | 512 MiB | 25 s |

The measured column is how far before the playhead mpv's seekable cache started, playing a 1080p H.264 file encoded at a constant 80 Mbps with a keyframe every 2 seconds, through the shipped Lucid Engine in the iOS Simulator, read from a local file with `cache=yes` so the read-ahead was always full.
It sits below the budget's simple arithmetic because mpv drops the partial keyframe interval at the back and the decoder's queued frames count as played.
With the old split the same run kept 1 second.
With an 18 Mbps file the old split kept 5 seconds on iPhone and iPad, while Apple TV already kept everything played (45 seconds in the run) because of its 60 second read-ahead cap; now every device keeps everything played except 3 GB iPhones and iPads, which keep 35 seconds.
A 10 second skip back was served from memory wherever the measured column is above 10 seconds, and fetched from the file below it.
Device memory use and network behaviour have not been measured on hardware yet.

Apple TV HD and 3 GB iPhones and iPads keep the 272 MiB ceiling they already had, split differently, because nothing shows they have memory to spare.
Larger devices get a back buffer that holds a 10 second skip back of an 80 Mbps remux, including the keyframe before the target.
Read-ahead stays at 256 MiB on 4 GB devices and up; on Apple TV HD, the first two Apple TV 4K generations and 3 GB iPhones and iPads it drops to 192 MiB, still 20 seconds of an 80 Mbps stream.
The split is also checked against the memory the process has left, from `os_proc_available_memory`: the cache may take at most a third of it, because decoders, the video output's pools and subtitles allocate after the load.
Past that both sides shrink in proportion, never below 64 MiB ahead and 16 MiB behind; a side held at that floor takes the difference from the other, so the total stays within the third whenever the floor fits.
On a device a report of 0 means the process is already over its limit, so the split drops to that floor; the Simulator reports 0 because it has no limit, so there the device's split always applies.
A reload of the same title in the same playback session (the same stream URL, so the same item and version, on a device of the same memory class) reuses the first load's split instead of measuring again, because the previous load's cache may not be freed yet and would make the rest of the title run with a smaller back buffer.
This holds whatever triggers the reload: a reconnect, audio recovery or a header refresh.
A new title or version, a full stop of the player, or a memory warning during the title makes the next load measure afresh.
A failed load keeps the split, so a retry of the same title gets it too.
A memory warning during playback sets `demuxer-donate-buffer=no` and `demuxer-max-back-bytes` to 16 MiB, which drops the rest of the back buffer and leaves the read-ahead alone, so playback doesn't stall.
A live TV playlist's channel doesn't use this: its own player answers a memory warning, by letting go of a paused channel or holding less of a past programme.
mpv applies demuxer options only when its demuxer thread next runs, and nothing wakes it for an option change: while playing that's the next packet read, so the cut is immediate, but while paused, or once the whole file has been read, it waits until playback resumes or the next seek.
The cut lasts until the next load, and because unused read-ahead is no longer lent to it, the back buffer then stays at 16 MiB even on Apple TV at low bitrates, where it used to hold minutes.
The trace records the split as `mpv_cache_budget`, with the memory it was chosen from and whether a reload reused it, and a memory warning's cut as `mpv_cache_shed_requested`.

On Apple TV Lucid also reads at most 60 seconds ahead (`cache-secs`).
That doesn't lower the ceiling, but when a minute of the stream is smaller than the read-ahead limit, the rest of the budget keeps what was just played: below about 27 to 36 Mbps the back buffer holds more than the table shows.
iPhone and iPad have no such cap, so they keep reading ahead to the limit through a train tunnel or a lift, at the cost of a back buffer limited to the table.
Vivid's managed reader, which serves direct play from Silo, Emby and Jellyfin, holds up to another 64 MiB ahead of Lucid, described below.
A resume or reload starts on the keyframe at or before the requested position rather than exactly on it, so playback can begin up to one keyframe interval earlier, usually under a second.
An exact start first downloads and decodes everything from that keyframe to the position, about 5 MB for a 4K remux, before the first picture; on Apple TV 4K resuming a 4K Dolby Vision MKV, the first picture needed 0.7 MB instead.
Seeks during playback stay exact, because Vivid asks for exact positions and the default precision returns after the first picture.
Settings shows Automatic buffering and omits the unused lossless-audio toggle.

Direct play of a stored file is read by Vivid rather than Lucid's own HTTP reader: Silo's original file over HTTPS or through the direct path's loopback gateway, and Emby or Jellyfin direct play over HTTPS.
Lucid opens a `vividstream://` source through libmpv's stream callbacks, and Vivid asks the server for ranges with the current login.
Silo redirects stay on the same origin.
Emby and Jellyfin can redirect media to another HTTPS origin, where Vivid sends only the range, validator and encoding preferences, without account headers, cookies or saved credentials.
Vivid refuses a redirect that repeats the account token in the destination.
An Emby or Jellyfin credential refusal ends the read without trying Silo's token refresh.
A Silo token refreshed by progress reporting reaches the live stream without a reload, an expired token is refreshed and the read resumes at the same byte, and a dropped connection reconnects at the first byte not yet received.
When the registered media URL itself returns HTTP 404 on open or on a range Lucid needs, Vivid keeps that status through a Lucid error or early end.
A redirected destination, a sidecar or a range discarded before Lucid needs it cannot report the session missing.
Parallel reads require a known length and a strong ETag on the first range.
Vivid sends the first strong ETag in `If-Range` on subsequent requests.
The range Lucid needs can resume if the server omits the tag or returns the weak form of the same tag.
A request started ahead of Lucid must return the exact strong tag, even if Lucid reaches that range before the response arrives.
The final URL after redirects must match the opening response, including the encoded path and query but ignoring the fragment.
A query can select another file, so even a change to a signed query costs parallel reads.
If the URL changes or the tag is missing or weakened, Vivid discards the unverified response, cancels outstanding requests ahead and reads one range at a time for the rest of the stream.
A different opaque tag value on the same resource or on a request Lucid needs stops playback.
Without a strong opening tag, Vivid requests one range at a time and checks the length and any available tags.
Those checks can miss a same-length replacement without a reliable tag.
Vivid fetches the file in closed 8 MiB ranges, up to four at once, and never more than 64 MiB ahead of Lucid, then hands Lucid the bytes in order.
One request reads one stretch of the file on the server, so a single connection is capped by how fast the server's storage returns one sequential read.
On 20 December 2026 a Silo server whose media sits on a shared network mount read a 4K Dolby Vision remux (74 Mbit/s video) at 106 to 114 Mbit/s with one reader, and single 8 MiB reads stalled for up to 9.8 seconds; four readers together read 353 Mbit/s.
That evening an Apple TV 4K (3rd generation) on the direct path received a steady 56 Mbit/s with one connection and rebuffered seven times in two and a half minutes.
After opening, and after a seek outside the ranges already fetched, one range is in flight until Lucid has read 1 MiB in sequence, so the demuxer's probes of the header and the index don't start four ranges each.
A seek forward into ranges already fetched or on their way keeps them.
If a capped or interrupted response stops short of the target, the next request starts at the target.
Only bytes delivered to Lucid reset the stall deadline.
Vivid retries a transient failure from the first missing byte after 250 ms, doubling the delay up to four seconds.
A range ahead of Lucid gets one retry, then waits until Lucid needs it.
Vivid stops retrying a stalled head range after 45 seconds without progress.
Time the app spends suspended during a wait or back-off doesn't count, so a read held up when the viewer left the app starts a fresh 45 seconds on return and can reconnect.
A file of unknown length uses one range at a time and reuses only bytes already received on a forward seek.
When a 206 response extends beyond the requested range, Vivid keeps only the range and ends the request.
If the server ignores the first range and returns the whole file with a 200, Vivid reads that response sequentially without seeking.
The reader pauses the transfer and waits for space when its buffer fills, on a session private to that reader.
It releases the bytes Lucid has read as it goes, so memory stays bounded however long the file is.
Once a range has been accepted, a 200 fails the read even at byte zero because Lucid has already registered a seekable stream.
It used to read one open-ended request, ended at 64 MiB and restarted at 16 MiB, and before that it suspended the request, but URLSession kept delivering a fast transfer after `suspend()`, so on a fast link one stream could take in gigabytes and the system closed the app for low memory.
Stopping the player cancels every read straight away, including one still connecting. libmpv can still cancel a stream for a moment after closing it, so each stream's handle is a number Vivid never reuses rather than the reader's address, and that late cancel finds nothing instead of a released reader.
Plain-HTTP servers on the network, server HLS, transcodes and sources Emby or Jellyfin flags as live or still recording keep Lucid's own HTTP reader, and downloads are read from the device.
For a stored file that Lucid's reader serves over the network (from a plain-HTTP server, or with the managed reader turned off) it gives a stalled connect or read 30 seconds rather than mpv's default minute (`network-timeout`).
That includes a growing Emby or Jellyfin direct-play source whose URL keeps `Static=true`.
Server HLS keeps the minute so a slow transcoded segment isn't skipped.
mpv's file reader already reconnects a dropped file at the first byte not yet read; Vivid adds the same reconnect for server HLS (`stream-lavf-o` `reconnect=1,reconnect_delay_max=7`), except on Silo's direct path.
If a stream still ends early, it's opened again at the playback position: the same route for a Silo plan, server HLS included (a progressive remux is re-anchored instead, and the direct path replans), and the same stream for Emby, Jellyfin and other URL streams; downloads are never reopened; see [Dropped connections](../playback/architecture.md#dropped-connections).
Setting the `vivid.experiment.managedStreamReader` user default to false returns these streams to Lucid's reader.

Automated tests cover reconnects, credential refresh, seeking, cancellation, changed files, redirects, parallel ranges arriving out of order, a failed range ahead of the reader and the single range of a probe against a scripted origin.
The parallel ranges, the direct path's gateway and Emby and Jellyfin on the managed reader have not been played on a device yet.
User-reported device validation: blurbery played 4K Dolby Vision episodes and films (E-AC-3 Atmos and TrueHD Atmos, up to a 79 GB remux) and 1080p episodes through Next Up on Apple TV 4K (3rd generation), mostly with a five-minute access token.
Across repeated token expiries, a long pause and skips well after the opening token had expired, the Silo logs showed every stream request accepted with no credential refusals.
Silo request logs from 2 and 3 October 2026 add H.264 sources with E-AC-3, AAC and DTS audio on Apple TV 4K (3rd generation) with tvOS 27.0, including a DTS film played for about an hour, and a short HEVC Dolby Vision (profile 8) play with DTS audio on iPhone 16 Pro Max with iOS 27.0.
Every stream request was accepted.
The logs confirm delivery, not the audio output itself, and the iPhone play did not run long enough for a token to expire.
E-AC-3 passthrough over AirPlay, a plain-HTTP Silo server, iPad hardware and CPU or frame-time cost were not tested separately.
The user default above applies to all three providers.

When the playback plan names an audio track, usually the one the device can play or pass through, Vivid selects it in mpv's `on_preloaded` hook.
That runs after the file's tracks are known but before mpv makes its own default pick or runs the initial seek.
Without a planned track, mpv's language preference still decides.
It used to switch tracks after the file loaded. mpv had already started the resume seek on its default track by then, so the switch triggered mpv's refresh seek, which starts one second before the playback position, and the first seek was discarded.
On Apple TV 4K (3rd generation) with tvOS 27, resuming a 4K Dolby Vision MKV over a long-distance connection in Debug builds of `ec84691` with and without this change, the time from the file loading to playback starting fell from between 5.3 and 5.8 s to between 2.0 and 3.6 s. The same selection still runs after the file loads, where mpv already has that track.

Quality preferences remain device/profile-local.
Vivid sends the selected resolution and bitrate limits to the server, then loads the returned original or transcoded stream through Lucid.
Quality changes preserve position and track choices through the existing session boundary.
On Emby and Jellyfin a quality change can open another version of the title, where audio and subtitles are [matched by language](../playback/README.md) instead of by track number.
Offline playback uses the downloaded file.
See [quality and playback settings](../playback/README.md) for the bounded buffering-fallback modes.

## Subtitles and chapters

Chapters and embedded subtitles come from Lucid’s actual media inventory.
With Emby and Jellyfin, the player also mounts the server's text subtitle files as external tracks, and on a transcode offers the file's bitmap tracks for the server to draw into the video; Silo's external files are offered the same way and fetched when chosen.
Silo's HLS streams and remuxes carry no subtitle streams, so there the file's embedded text tracks are listed from the plan as files fetched when chosen; see [Playback architecture](../playback/architecture.md).
The detail and in-player Subtitles menus share track labels, ordering and selection identities.
The detail reader is bounded and scoped to the chosen account, content and file; it produces no audio, video or viewing-progress updates.

Settings → Subtitles owns subtitle language, behaviour and appearance.
Automatic selection turns subtitles off when the requested language is absent.
Plain-text styling and delay apply to embedded text tracks, which libass draws, and to downloaded text files, which Vivid's overlay draws, and the two look the same: libass is set up from the overlay's sizes, so the text has the same size, place, wrap width, box, outline and edges.
Rounded corners, the soft drop shadow and Apple's SF font stay overlay-only ([what libass can't draw](lucid-engine-architecture.md#subtitles)).
Authored ASS and bitmap styles remain intact.
Device checks of full external ASS styling remain outstanding.

Downloaded ASS sidecars retain their authored text and render through Lucid using temporary local files, removed when the load ends.
Plain-text sidecars continue to use the app overlay, which keeps their bold, italic, underline, strike-through and colour tags and `{\an8}` placement, stacks overlapping lines as libass does, and stays inside the fitted picture with Zoom on.
On iPhone and iPad they are also handed to Lucid, unselected, and drawn by it while Picture in Picture runs, so they show there too.
Full external ASS visual verification on devices remains outstanding.
Detail selectors distinguish automatic preference, explicit Off, embedded choices and staged downloads.

OpenSubtitles is optional.
On tvOS, search is a native submenu beside embedded tracks.
User-selected downloads are context-checked and retained across replacement loads of the same item, and the chosen file is remembered on the device so resuming the item restores it.
See [track and subtitle ownership](../playback/architecture.md#tracks-subtitles-and-previews) for limits and cleanup.

## Builds

Both platform specs pin [`blurbery/lucid-engine`](https://github.com/blurbery/lucid-engine) at `0a47391a316be1d3ddfd4764cec1a24e97968ebd`, the commit of its release [`0.5.3`](https://github.com/blurbery/lucid-engine/releases/tag/v0.5.3), and link its `LucidEngine` product.
Vivid's [engine pipeline](../../engine) built the package at `0820d24f` in run 52511707670.
It built mpv 0.41.0, FFmpeg 8.0.4, libass 0.17.5, dav1d, libdovi and their supporting libraries from upstream source with Vivid's patches.
The one prebuilt part is the Rust standard library inside libdovi, from the Rust project's pinned `rust-std` archives.
mpv and FFmpeg are LGPL-2.1-or-later as built.
FreeType is 2.15.0, with Apple's HVF driver on, which draws [Chinese subtitles](lucid-engine-build.md#chinese-subtitles).
The versions of the remaining media libraries are those of release [`0.1.0`](https://github.com/blurbery/lucid-engine/releases/tag/v0.1.0) (`53ebeac793f251df987a8d80b997e7fe8064d1b7`, built at `fcb6782` in run 38458337996).
Release [`0.2.0`](https://github.com/blurbery/lucid-engine/releases/tag/v0.2.0) (`ea151e923d70afd25b72785e4191c562d6b6430b`, built at `29b96e7` in run 48240217850) changed only `Libmpv` among the media zips.
Release [`0.3.0`](https://github.com/blurbery/lucid-engine/releases/tag/v0.3.0) (`79a6bd597d0f7b25b1ce0c910070430bed59ff20`, built at `54c023b` in run 49038915059) added the [limiter and compressor](#filters-the-engine-has) to FFmpeg and changed only the seven FFmpeg zips.
Release `0.4.0` adds mpv patches `0017` to `0019` and [drops Vulkan, shaderc, Little CMS, MoltenVK and libbluray](lucid-engine-build.md#what-the-engine-no-longer-builds).
FFmpeg keeps only the `spdif` muxer and has no encoders.
That leaves 18 media frameworks and `VDC`, which now uses shunpike `v0.2.1`.
Since `0.2.0`, mpv has been built with `-Dcplugins=disabled`, so with Lua and JavaScript already off it has no plugin or script loader and no script options.
libplacebo can still `dlopen` optional system libraries, none of which ship in the app.
Both mpv contexts still set `config=no` and `load-scripts=no`, and accept that this engine has no `load-scripts` option; release `0.1.0` still had the C plugin loader, which the app never used.
Both app targets also depend on the release's `SiloDirect` product with `link: false` and `embed: false`, so Xcode neither links nor embeds it, and set `SILO_DIRECT_ENGINE: "YES"`, which turns on the `Embed Silo direct engine (not linked)` build phase that copies and signs `VDC.framework`, the Silo direct engine ([Silo direct connections](silo.md#direct-connections)).
Without that setting the phase embeds nothing and the build has no engine.
The [third-party notices](../../THIRD_PARTY_NOTICES.md) list every library, its version, its patches and their licences.

The [Lucid Engine build guide](lucid-engine-build.md) describes the pipeline, which checks every build against the recorded [build facts](lucid-engine-build-facts.md) and [library build facts](lucid-engine-libs-build-facts.md).
Vivid's own engine patches follow the [patch specification](../playback/lucid-engine-patch-spec.md).
The [Lucid Engine build workflow](../../.github/workflows/lucid-engine.yml) runs the pipeline and its host tests when `engine/` or the workflow changes, on pushes to `main` and the engine's `experiment/lucid-engine-*` branches and on pull requests; it starts on every pull request, also builds one that can't be compared with its base commit, and [reuses a push's build](lucid-engine-build.md#reusing-a-build) of the same engine.
It publishes nothing: a package release is prepared by hand from one green run with [`engine/publish_package.py`](../../engine/publish_package.py) (see [Publishing the package](lucid-engine-build.md#publishing-the-package)), and the app then moves its pin in both platform specs and `Package.resolved`.
The [Lucid Engine architecture](lucid-engine-architecture.md) guide shows how the bridge and the engine fit together.

Vivid's AVFoundation audio and video outputs are among those engine patches, so the package as resolved is the engine that device builds ship; no extra step replaces a library before archiving.
An engine without Vivid's audio output rejects Vivid's driver options: the console shows `MPV error: option not found` lines and playback continues without the options' effects.
The previous engine package needed a separately rebuilt libmpv with Vivid's audio patch for those options; that patch, its workflow and the script that installed it have been removed.
Publishing or changing the engine pin requires separate authorisation.

Pull requests that change the app, `scripts/xcode/`, the scripts the [player regression workflow](../../.github/workflows/player-regression.yml) runs or the workflow itself, or that can't be compared with their base commit, build and test it there: the full iOS simulator suite, plus the tvOS suite unless every changed app file is iOS-only (docs and other files outside the app don't count, apart from `scripts/xcode/` and the workflow itself; a pull request that can't be compared always runs it).
After a merge to `main` that changes those files, it runs the iOS suite again on an app built with the Release optimiser.
`PlaybackTrialTrace` records active playback diagnostics; it is not an alternative engine.
Its bounded on-device file recording requires `VIVID_P8_TRIAL`, enabled by the committed tvOS Debug configuration and absent from the default Release configuration.
Custom build flags must be checked on the actual archive.

Source headers are passed as a typed string list.
`PlaybackTrialTrace` retains allowlisted timing and numeric audio/cache diagnostics; raw media-core messages and source URLs are excluded.
The optional tvOS debug diagnostic records to `Library/Caches/MPVTrial.log`.
The trial also records display-switch start/end notifications, numeric audio transport transitions and cache snapshots when buffering changes.
Source-transition commit-lock wait and held durations are measured with a monotonic clock on the mpv event thread, before main-queue delivery.
Switch notifications describe tvOS state, not a direct measurement of the television panel.
Its internal diagnostic names do not select a different engine.

## Verification

On 16 September 2026, with the previous engine package and Vivid's earlier audio patch, both signed device builds passed and were installed on iPhone and Apple TV, and the linked binaries contained that patch's recovery marker.
Twenty-six focused tests passed against the production language-selection logic. blurbery confirmed the installed playback and subtitle changes worked.

Earlier Apple TV checks covered seeking, synchronised playback and Dolby Vision with selected film and episode samples.
These observations do not certify Atmos output, every codec or source, physical iPad behaviour, every PiP/AirPlay route or full external ASS styling.
A successful build is separate from a device playback check.
The physical-device matrix for Lucid Engine on iPhone, iPad and Apple TV (decoders, display switching, AirPlay and HomePod timing, Audio Delay and ASS styling) has no automated substitute and is still outstanding.

On Apple TV, detail-screen subtitle discovery starts when the subtitle selector receives focus for that file, rather than whenever a detail screen appears.
If the file changes while that selector retains focus, its subtitle list refreshes.
Ordinary Play therefore avoids opening a second server session and demuxer just to populate an unused subtitle menu.
Actual playback records its embedded tracks in the existing inventory cache only when it plays the stored file (a download, Emby or Jellyfin direct play, or a Silo `original_http` plan).
Device test builds can enable `VIVID_P8_TRIAL` to record bounded startup, buffering and skip-activation traces.
The 256 KiB rolling trace retains recent events across title changes within the app run, including native Select receipt, skip actions and seek completion.
