# Reviewing the app

The [root instructions](../AGENTS.md) apply here too.

## Code Review Rules

- **Playback.** Follow seek, resume, track changes, episode changes and teardown through the player and the progress sent to the server.
  A late event must not change the next title's position, tracks or watched state.
- **Profiles and servers.** Note the profile and server when an action starts and check them again before saving or sending.
  Follow shared changes through Silo, Emby and Jellyfin, which differ in sign-in, IDs and progress reporting.
- **Downloads.** Follow interruption, retry, deletion, restart and offline playback.
  Saved records must match the files on disk.
- **Lists and pages.** Check what a reload, cancelled task or return to the page does to the selection, focus and place.
  On Apple TV, check focus and Back against [Apple TV focus](../docs/apple-tv-focus.md).
- **Platforms.** Check the iPhone, iPad and Apple TV paths, including `#if` branches and the Apple TV test list, `project-tv-tests.yml`.
  Some differences are intentional; the guides in `docs/` say which.
- **Cost.** Look for network calls repeated by view updates, blocking work on the main actor and work that carries on after a screen closes.
