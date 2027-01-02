<p align="center">
  <img src="../branding/vivid-mark-silver.png" width="96" height="96" alt="Vivid silver logo">
</p>
<p align="center"><strong>Vivid</strong></p>
<h1 align="center">Versioning &amp; Releases</h1>
<p align="center">Semantic versions. Clear release notes.</p>
<p align="center"><a href="../../README.md">Home</a> · <a href="../README.md">Documentation</a> · <a href="../../CONTRIBUTING.md">Contributing</a> · <a href="https://github.com/blurbery/vivid/releases">Releases</a></p>

---

Vivid uses `semantic-release` to publish a GitHub source release after updates reach `main`.
Each push to `main` starts a 15-minute wait, and a newer push restarts it, so pull requests merged within 15 minutes of each other share one release.
The release job then checks out the current tip of `main`, so it releases every commit merged so far, whichever run's wait finished.
It uses a standard Ubuntu runner, has a five-minute limit, and runs the release-rule checks before publishing.
Apple signing and distribution are not part of this workflow.

## Version policy

<table width="100%">
  <thead>
    <tr><th align="left">Change</th><th align="left" width="10000">Version increment</th></tr>
  </thead>
  <tbody>
    <tr><td><code>feat:</code></td><td>Minor</td></tr>
    <tr><td><code>fix:</code>, <code>perf:</code></td><td>Patch</td></tr>
    <tr><td>Any other commit without <code>[skip release]</code>, such as <code>docs:</code>, <code>style:</code>, <code>chore:</code>, <code>ci:</code> or a message with no type</td><td>Patch</td></tr>
    <tr><td><code>!</code> after the type/scope, or a <code>BREAKING CHANGE:</code> footer</td><td>Major</td></tr>
    <tr><td>Documentation-only and housekeeping updates with <code>[skip release]</code></td><td>No release</td></tr>
    <tr><td>No new commits</td><td>No release</td></tr>
  </tbody>
</table>

The largest change since the previous version determines the increment.
Tags use `v0.1.0`; the release title is `0.1.0` with no prefix, product name or extra wording.
The release workflow creates each `v*` tag, and the `Release tags` repository ruleset stops it being moved or deleted.

Shipped logo, branding, artwork and small visual polish updates are **patch changes**: increment the last number by one, for example `0.0.1` → `0.0.2`.
Use `fix:` or `style:` as appropriate, not `feat:`.
Documentation-only changes use `docs:` with `[skip release]` and must not increment the version.
Reserve `feat:` for new functionality.
Keep existing published versions; this policy applies to future releases.

GitHub lists Vivid’s source releases from `v0.1.0`.
Tags `v0.1.0` to `v0.12.10` all point at the repository’s initial commit, so they do not identify separate source revisions; `v0.13.0` is the first release tagged on its own commit.
`v1.0.0` marks the App Store 1.0 source (the `main` commit after `v0.56.0` that moved TestFlight to 1.1). blurbery added it by hand, without a release of its own, so GitHub versions start the 1.x line alongside the App Store; the next feature release after it is `1.1.0`.
GitHub releases still continue by the normal rules above and stay independent of the Apple marketing version, so a later GitHub release can be ahead of TestFlight's version.

## Version shown in the app

Settings > About displays `CFBundleShortVersionString` and `CFBundleVersion` as version (build), with the source commit underneath.
`scripts/xcode/stamp-source-revision.sh` runs as the last build phase of both app targets and records the commit as `VividSourceRevision` in the built Info.plist, adding `-modified` when tracked files had uncommitted changes (`Package.resolved` is ignored).
In the Release configuration it also prints an Xcode build warning, never an error, when the build is `-modified`, isn't from a Git checkout, or its commit isn't on any fetched `origin` branch, because a distributed build must map to published source.
Pull request CI builds a merge commit, so its Release build log shows that warning.
The first row of Open Source Licences, "Source for this build", opens a page with the same commit.
On iPhone and iPad, the commit on that page and the commit in About link to its source downloads at `https://vividapp.co/source?commit=<commit>`, as described in [Licence and source delivery](distribution.md#licence-and-source-delivery).
The Apple marketing version and GitHub source-release version are independent.
Record the exact pushed source commit for each TestFlight upload; do not change the Apple marketing version to match a GitHub tag.

The committed Apple marketing version in `iosApp/project-common.yml` is `1.1`, and every new TestFlight build uses it on both iOS/iPadOS and tvOS.
`1.0` was the first App Store version: blurbery approved the move from `0.14.3` on 7 November 2026, Apple approved iOS `1.0` (110) the same day, and tvOS `1.0` (102) was still in review on 8 November.
Apple accepts no more uploads with a version once it approves that version for the App Store, so blurbery moved TestFlight to `1.1` on 8 November 2026, starting again at build 1 on both platforms.
App Store releases keep their own `1.0.x` versions (blurbery's decision, 10 November 2026): iOS and tvOS `1.0.1` (1) went to App Review from the same commit as TestFlight `1.1` (3), so App Store approvals don't close `1.1` for TestFlight.
`1.0.2` and `1.0.3` followed in December 2026.
Any further change needs blurbery's explicit approval before archiving or uploading, and if Apple ever approves `1.1` for the App Store the next upload needs a higher version.
Each authorised update uses that platform's latest uploaded App Store Connect build number for the current version plus exactly 1. iOS/iPadOS and tvOS advance independently, including paired uploads; never skip numbers just to make them match.
App Store Connect is the current upload history.
The [recorded Apple builds](#recorded-apple-builds) below are historical evidence, not a maintained upload ledger.

Apple requires TestFlight App Review for the first build of a version; later builds within that version may not need a full review.
Keeping the version stable avoids introducing a new version for every beta update, but does not guarantee immediate approval.
Returning to a previously reviewed marketing version does not guarantee that a new build will skip review; expiring another build does not provide that guarantee either.
See [Apple’s TestFlight App Review guidance](https://developer.apple.com/help/glossary/testflight-app-review/).

Check the uploaded history before each release, including builds still processing.
Local development and device-test builds do not reserve TestFlight numbers, and GitHub release versions do not control them.
A single-platform update leaves the other platform's uploaded build unchanged.
Every embedded extension must match its containing app.
If the latest uploaded number cannot be verified or the next number is unavailable, stop and report the conflict rather than guessing, reusing or silently skipping a number.
Do not assume the committed baseline has been uploaded.

`iosApp/project-common.yml` is the committed source for the Apple marketing-version and build-number baseline shared by all shippable targets.
TestFlight archives must retain that approved marketing version until Apple approves it for the App Store; after that, they use the next version blurbery approves.
App Store archives override the marketing version at archive time with their own `1.0.x` version, for example `MARKETING_VERSION=1.0.1`, and start again at build 1 for each new version.
Its committed build numbers are an older baseline that archive-time overrides replace, so they do not show the latest upload.
Check both finished archives and their extensions before upload.

The app does not query GitHub APIs at runtime.
A local or simulator build is not an uploaded TestFlight binary, even when its version and counter match.
Identify distribution by the actual uploaded archive and source revision.

## TestFlight-only updates

Build, validate, upload and distribute the authorised source through App Store Connect.
Use archive-time `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` overrides, verifying the app and extensions.
Do not commit counters, create a bookkeeping PR/tag/release, or add an upload record solely for TestFlight.
Preserve signed archives and dSYMs; clean task-created regenerable caches after acceptance.

## Release notes

### TestFlight test groups

Every user-authorised Vivid TestFlight upload includes distribution to the existing internal and external test groups for that platform, unless the user explicitly limits the audience.
After processing, attach the exact uploaded build to those groups, save relevant What to Test notes, and submit for Beta App Review when required.
Verify group assignment and actual availability separately; report processing, review or permission blockers as pending, never as distributed.
Reuse existing groups and testers; do not create groups, invite new testers or change public-link settings without explicit permission.
If the intended groups are ambiguous, ask before assigning.
This standing distribution preference does not independently authorise a new upload.

### TestFlight note format

Use simple plain-text change bullets, with one blank line between them.
State what was fixed or changed and its user-visible effect, using concise Australian English.
Do not add headings, bold markers, testing instructions, em dashes or source links to What to Test.
Describe only changes included in the build; do not invent validation results.

```text
• Fixed slow media information when opening series details.

• Fixed skip buttons appearing while playback was loading or buffering.
```

Keep exact per-platform version/build source mappings and dependency build instructions in the beta description, following [source delivery](distribution.md#licence-and-source-delivery).

This format applies to TestFlight notes only.
GitHub release notes and App Store notes retain their separate writing preferences.

### GitHub release note format

Documentation-only and housekeeping commits must include `[skip release]`.
Put the marker in the PR title: pull requests are squash-merged, and the PR title becomes the squash commit subject.
The release tooling drops every commit containing the marker, in any letter case, so such commits never change the version or the notes of any release.
A push of only marked commits still starts the release workflow and restarts the wait.
It publishes nothing unless an earlier app change is still waiting to be released, in which case that change is released once the restarted window ends.
Don't put the marker on an app change to hold it back for a later one: merge it normally and the release window batches it with anything merged soon after.
Ordinary commits retain the normal versioning rules.

Keep this format for every app release.
Do not publish a release for documentation-only work.
Release bullets describe user-visible changes in plain language; implementation details and testing evidence belong in the contribution report.

> [!IMPORTANT]
> Release titles contain only the version number.
> Bodies contain only flat update bullets, with no headings, dates, author names, commit hashes, comparison links or automated footer.

The default bullet is the commit subject with its Conventional Commit prefix removed.
A squash-merge subject keeps its `(#123)` pull request suffix in that bullet, so app releases normally use curated bullets.

For an update with several user-visible changes, add curated bullets to the commit message.
The squash commit body starts blank, so add the block there when merging:

```text
feat: add a new browsing feature

Release-Notes:
- Add the new browsing feature.
- Improve keyboard navigation in the picker.
- This release will be available on TestFlight soon.
```

Put `Release-Notes:` on its own line.
Directly after it, start each bullet with `- ` at the beginning of the line and keep it to one line.
A blank line or any other line ends the list.
Give every app change its own block when you merge it.
The release workflow waits 15 minutes after each push to `main`, and a newer push restarts the wait, so pull requests merged within 15 minutes of each other become one release.
That release takes the largest version increment among its commits and joins their bullets in merge order, keeping only the first copy of a repeated bullet.
By convention each block ends with “This release will be available on TestFlight soon.”
The release tooling doesn't add that line, but when any commit in the release has it, the notes show it once, at the end.
To release before the wait ends, or when steady merges keep restarting it, run the release workflow manually (`gh workflow run release.yml` or the Actions tab): a manual run skips the wait.
Write specific changes in plain language; do not describe planned integrations as delivered.
Internal commit bodies and AI attribution trailers are not copied into release notes.

## PR rounds

Use an ordinary PR to ship a change on its own.
To share the Apple tests and one release across several changes, blurbery can group any number of reviewed PRs into one squash merge.
The list can include just one PR if the rest need more work.

1. Ask each working chat to “open this PR for the round”.
   Use a new branch named `ci/round/<description>` in Vivid before the first push.
   Open a ready PR against `main` with the normal title, evidence, review and proposed release bullets.
   Each member runs the usual quick checks and any applicable Lucid Engine build.
   Player regression reports `Waiting for combined PR` and leaves the required `Player regression result` outstanding.
   Never merge a member on its own or bypass the missing result.
2. Ask one chat to list the waiting PRs, then name the ones to combine in order.
   Check that each selected head has passed the other required checks and review, including any design approval.
   From a full checkout with Git 2.38 or later and an authenticated GitHub CLI, run the helper with the selected numbers, for example `python3 scripts/ci/prepare-round.py 101 102`.
   The helper accepts only open, ready PRs that blurbery opened from round branches into `main`.
   It stops if a reviewer has requested changes, a review thread is unresolved or a PR has more than 100 review threads to check.
   It combines their exact revisions on the latest `main` and creates a local `ci/combined-<id>` branch without switching branches, pushing or changing any PR.
   A conflict or a member with nothing left to add stops the run.
   Fix the source PR or change the selection and try again.
3. Compare the recorded member revisions with the reviewed ones and check the combined diff.
   When authorised, publish that branch and open one PR into `main` with the usual template.
   Link each original PR and revision and keep its evidence, approvals and AI disclosure.
   Give the combined PR a descriptive title with the largest applicable increment (`!`, then `feat:`, then patch).
   Use `[skip release]` only if the whole round is housekeeping.
   This PR runs the usual checks on the combined changes, including the applicable iOS and Apple TV suites and device builds.
4. Once checks and reviews pass, verify the current combined PR head immediately before an authorised merge with `python3 scripts/ci/prepare-round.py --verify FULL_HEAD_SHA 101 102`, using the same list in order.
   This is a manual check, so keep other merges on hold until the squash finishes.
   If `main`, a member revision or the combined code has changed, rebuild the round, push the new commit to the combined PR's existing branch with `--force-with-lease` and wait for fresh checks.
   The rebuilt local branch has a new name, but the check reads the commit, not the name, so keep the same PR.
   A failing suite may need a smaller round to isolate the cause.
5. Squash only the combined PR, using the verified head and one [release notes block](#github-release-note-format) with the app changes from every member.
   The usual 15-minute wait still applies, giving the round one source release and one Discord post when it contains app changes.
   After it lands, close the unchanged originals as included in the combined PR when authorised.
   GitHub shows the originals as closed and the combined PR as merged.
   Leave an original open if it has newer work.

## Validation

```sh
npm ci --ignore-scripts --no-audit --no-fund
npm run test:release
```

The tests cover major/minor/patch rules, ordinary commit messages, empty ranges, `[skip release]` exclusions, curated bullets, duplicate notes, batched notes in merge order with one TestFlight line at the end, markup escaping and the version-only title.
They validate release tooling, not the Apple app.
For app changes, report relevant builds, tests, device checks and gaps under the contribution policy; blurbery controls publishing and merge decisions.

Dependencies are pinned in `package-lock.json` and need Node.js 26.13 or later (the workflows use 26.14.0); the Node tools do not become app dependencies; Dependabot proposes updates to them once a month.
The `VIVID_GIT_NOREPLY_EMAIL` repository variable must hold `blurbery`'s GitHub noreply address.
The workflow uses its scoped `GITHUB_TOKEN` and does not publish an npm package or comment on issues/PRs.

Each workflow in `.github/workflows/` on main has its own triggers.
The source-release workflow runs on pushes to main, where it waits 15 minutes for further merges before releasing, and on manual request, where it releases straight away.
Player regression runs on every pull request, on manual request and on pushes to main that change anything under `iosApp/` or `scripts/xcode/` (the app targets' build phases), its check scripts or the workflow.
On an ordinary or combined pull request its `changes` job first checks for changes to those same files and skips the build and test jobs when there are none, building everything when it can't compare the pull request with its base commit.
Its `Player regression result` job runs `scripts/ci/check-player-result.py`, which works out which jobs the run needed and passes only when each of those succeeded and every other was skipped, so a job skipped by mistake fails it.
Manual runs and pushes to `main` report `Player run result` instead, and comparison runs with `baseline_ref` report `Comparison run result`, so neither can stand in for a pull request's own result.
Only [round members](#pr-rounds) from this repository skip the player Mac jobs and use a different result name, as skipping a job with the required name would count as passing.
Forks, manual runs and pushes to `main` ignore the round prefix.
Ordinary and combined pull requests that change those files run the complete iOS suite as a normal Debug build, plus the `VividTVTests` suite on a tvOS simulator unless every changed app file is iOS-only (the iOS spec, `iosApp/DownloadsActivity/`, the iOS entitlements and signing files, and tests outside `VividTVTests`; source in `iOS/` folders still counts, because the tvOS target compiles it); docs, the check scripts and other files outside the app don't count towards the tvOS suite, but `scripts/xcode/` and the workflow itself do.
Ordinary and combined pull requests that can't be compared with their base commit run the iOS suite, the tvOS suite and the device builds.
After a merge to main that changes those files, player regression runs the complete iOS suite only against an app compiled with the Release optimiser (`-O`, whole-module), with no Debug or tvOS suite, because some faults only appear in optimised TestFlight and App Store builds.
That build optimises everything that ships (the app, its extension and the Swift packages) and leaves only the `VividTests` bundle on Debug settings, and the job fails if its build log shows any other module compiled without the optimiser, or is missing one of the four that ship.
Manual runs can add the optimised build with the `optimised` input.
The iOS suite step allows 30 minutes and the Apple TV one 25, which includes the simulator installing and launching the tests (several minutes on a fresh runner), and each test is limited to 60 seconds, so a hung test still fails quickly.
After each suite, except in a comparison run, the same script reads the result and fails unless it passed, every test that started finished, and at least 85% of the tests written for that target passed; some are compiled for one platform only, so the rest covers those, and it catches a large part of a suite going missing rather than a single test.
Neither suite collects Xcode's dump of the whole simulator, which took longer to gather and upload than the results; a failed run keeps its result bundle, logs and crash reports for seven days.
The iOS job allows 75 minutes in all, because its optimised build alone took 24 to 40 minutes when it optimised the tests too, and the Apple TV job allows 50.
Each iOS test run also checks the adapter's track ID translation and teardown (`scripts/tests/mpv-track-tests.py`); the tvOS job does not run that check.
Each iOS job, except a `baseline_ref` comparison run, also checks that both apps pin the Lucid Engine package (`scripts/ci/check-engine-package-pin.py`) and that no tracked file names the previous third-party player code or engine package (`scripts/ci/check-no-previous-player-code.py`).
Each iOS and tvOS test job, except in a `baseline_ref` comparison run, also reads its build log with `scripts/ci/check-swift6-warnings.py`, which fails when the app or an extension has a warning that Swift 6 would treat as an error, usually a data race.
It runs after the tests, so a new warning doesn't hide their results, and it leaves out test code, packages, other concurrency warnings and code these Debug simulator builds don't compile (device-only and Release-only code).
Player regression's iOS test runs also run `scripts/ci/check-introdb-client.sh`, `scripts/ci/check-mdblist-sync.sh`, `scripts/ci/check-simkl-sync.sh` (a simulated Simkl and media server that the real Simkl client and sync store sign in to and sync with) and `scripts/ci/check-trakt-sync.sh` (the same for Trakt watchlist drops and clears), and Claude Code Review, which is [turned off for now](#claude-code-review), runs `scripts/ci/claude-review.py`.
No workflow runs `scripts/ci/check-seerr-client.sh`, `scripts/ci/check-tmdb-client.sh` or `scripts/ci/check-tv-remote-wheel.sh`.
Player code checks also runs `scripts/ci/check-silo-direct.sh` on the source: it checks that the project specs never link or auto-embed the Silo direct-connection engine and that both apps carry the build phase that embeds it by hand, that only its loader opens it and nothing unloads it, and that the code which must never use the direct path (downloads, Emby, Jellyfin, the AirPlay receiver, the subtitle probe and the extensions) doesn't mention it.
Player regression runs the same script with `--app` on each app it builds (the iOS and tvOS simulator builds and the unsigned device builds, except in a `baseline_ref` comparison run), which also fails if any binary in the app links the engine's framework, if an app whose spec sets `SILO_DIRECT_ENGINE` lacks `Frameworks/VDC.framework` with its privacy manifest or carries its headers, if any other app carries it, if the package's own `SiloDirect` framework is embedded, or if an extension carries the engine.
Without a built app it also fails a spec whose app target lacks the embed phase, sets `SILO_DIRECT_ENGINE` without depending on the `SiloDirect` product or the other way round, or sets it for only one of Debug and Release, and one where any other target (the tests or an extension) has the product, the setting or the phase.
It reads each target with a YAML parser, resolves the setting per configuration the way XcodeGen layers it (`base` and per-configuration `configs`), and counts it as on only when XcodeGen writes it as `YES` (`"YES"`, `'YES'` or a bare `YES`), the one value the embed phase accepts.
Player code checks also runs `scripts/ci/check-mpv-player-state.py`, which fails if any Swift file outside `Playback/MPV/VividMPVPlayer*.swift` and `VividMPVSurface.swift` writes one of the adapter's state properties (for example `state` or `audioTracks`) through the player: assigning it or into it with `=` or a compound assignment, calling one of the mutating collection methods it lists (such as `append`, `popLast` or `replaceSubrange`) on it, passing it inout, or writing it through `assign(to:on:)` onto the player, a declared writable key path into it or a `[keyPath:]` assignment.
It also fails any use, reads included, of the members and helper types that were fully `private` before the split (such as `core`, `generation` and `VividMPVCore`), whether through the player or, for its static members such as `audioSessionOwner`, through the `VividMPVPlayer` or `VividEngine` type name, and any `extension VividMPVPlayer` outside those files.
Those properties lost `private(set)` when the adapter was split across files, and this check covers the usual ways of writing them, but it is not a full replacement for the compiler's guard.
It matches source text, not types: it recognises the player by the names it goes by (`vividEngine`, `boundEngine`, `engine` in files that mention the player, and any property, local or parameter typed or created as the player), joins a line that starts with `.` onto the expression above it (skipping blank and comment-only lines), and ignores `//` and `/* */` comments and string contents, multi-line strings included.
A write through another name, an alias, a helper that returns the player, or a subscript nested more than one level deep can still get past it.
It runs its own self-test first.
Player code checks (`player-code-checks.yml`) runs the engine pin and previous player code checks again, along with `check-silo-direct.sh` and `check-mpv-player-state.py`, on every pull request and every push to main, whatever it changes, on a standard Ubuntu runner, because player regression only builds for app changes.
When a pull request or push changes a project spec or `Package.resolved` (where the engine pins live), or can't be compared with its base commit, player regression also builds both apps unsigned in the Release configuration for generic iOS and tvOS devices; manual runs add those builds with the `device_builds` input.
The one spec that doesn't start them is `iosApp/project-tv-tests.yml`, which holds only the `VividTVTests` target and its list of test files, so an app change that arrives with a new test gets no device build on its pull request or after its merge unless something else in it starts one; the `changes` job fails a pull request or push it can compare with its base commit if that file holds anything else, or a kind of setting the target doesn't already use.
Before a TestFlight upload, confirm an optimised run passed for the uploaded source: the main run after the last merge that changed the app (a merge that changes none of those files starts no run), or a manual run with `optimised` for a branch build.
Lucid Engine build (`lucid-engine.yml`) builds every engine library from upstream source with Vivid's patches and runs the engine's host tests on GitHub's public `macos-26` runners whenever `engine/` or the workflow changes, on pushes to main and to the engine's `experiment/lucid-engine-*` branches and on pull requests.
It builds only what a player with Vivid's AVFoundation outputs uses, so no encoders, no muxer but `spdif` and no Vulkan; the build guide lists [what it no longer builds](../cores/lucid-engine-build.md#what-the-engine-no-longer-builds).
It starts on every pull request: a `changes` job on a standard Ubuntu runner skips the macOS jobs unless `engine/` or the workflow changed, or it can't compare the pull request with its base commit, and also skips them when a push already passed with the same engine ([Reusing a build](../cores/lucid-engine-build.md#reusing-a-build)); its `Lucid Engine result` job always runs and passes only when every job the run needed succeeded; see the [Lucid Engine build guide](../cores/lucid-engine-build.md).
Its `Silo direct engine` job tests the Silo direct-connection engine (`engine/silodirect`, Go) on the runner, end to end through its C API, and builds it for every slice as `VDC.framework`, which the packaging job turns into `VDC.xcframework` beside the media engine's ([Silo direct engine (VDC)](../cores/lucid-engine-build.md#silo-direct-engine-vdc)).
It publishes nothing.
A Lucid Engine package release (`blurbery/lucid-engine`) is a separate, explicitly authorised step: `engine/publish_package.py` prepares it from one green run, and the app's pin in both project specs and `Package.resolved` then moves in its own change ([Publishing the package](../cores/lucid-engine-build.md#publishing-the-package)).
Engine releases have their own version numbers and do not follow the app's semantic-release versions or TestFlight build numbers.
<a id="claude-code-review"></a>Claude Code Review (`claude-code-review.yml`) has been turned off in the repository's Actions settings since December 2026, so no pull request gets a Claude review at the moment, and it isn't a required check.
When it is on, it comments on pull requests from branches in this repository, skipping drafts and bot pull requests, and does nothing without its API key.
A full review runs two passes, one for bugs in the code and one checking what the description, docs and comments claim against the code.
A review of new commits runs the claims pass only when they touch Markdown or code comments.
When the changes being reviewed touch only Markdown files (the whole pull request, or a push of new commits), the bug pass is skipped and the claims pass gets the whole cost limit; other documentation, such as `website/public/privacy.html`, still gets both passes.
The bug pass can read each changed file as it was before the pull request, to catch behaviour a change drops, and also checks shared code changed for one caller, new code nothing calls, test files missing from the tvOS test target and changed translations.
Of a pull request's review comments, it passes Claude only those from the repository's owner, members and collaborators and from bots, because anyone can comment on a pull request in a public repository.
A review that stops early (at its cost or turn limit, after a refusal or after a Claude API error) doesn't record the commit as reviewed, so the next push covers what it missed.
A manual run is a dry-run benchmark that posts nothing, unless its `post` input is ticked: then it reviews the PR's head in full with the chosen model, effort and cost limit (0 for no limit, with each pass stopping at 300 turns) and posts the result like an automatic review.
With `since` set as well, it reviews only the commits after that one, like a push does, which checks the fixes for earlier findings; it records the head as reviewed only when no unreviewed commits are left before `since`.
CodeRabbit is a GitHub App rather than a workflow: it reviews non-draft pull requests into `main` with the settings in `.coderabbit.yaml`, and posts a `CodeRabbit` commit status that branch protection does not require.
To make its free open-source allowance last, it skips pull requests whose titles contain `[WIP]`, `WIP:` or `[skip review]` (it matches the title, not the changed files) and Dependabot's, large generated and vendored files (`package-lock.json`, the engine's expected library lists, test fixtures and web fonts), and reviews each pull request only once on its own, when it is opened or marked ready; later pushes are reviewed only when someone comments `@coderabbitai review`.
The plan gives Vivid one review an hour, and a pull request that hits that limit isn't reviewed until someone asks again.
It also skips the String Catalogs, which hold real translations but are too large to review, so it doesn't check translations or their format specifiers.
It reviews documentation pull requests, and its `Docs up to date` pre-merge check (a warning, not a required check) looks through the README, `CONTRIBUTING.md`, `AGENTS.md`, `docs/` and the privacy texts for anything a pull request has left describing the old behaviour.
Its summary starts with a merge risk and a security risk out of 5, from 1 (Minimal) to 5 (Critical), as `high_level_summary_instructions` in `.coderabbit.yaml` asks; they describe the version it reviewed, not later pushes.
It never edits pull request descriptions or pushes commits, so the `PR title, branch and description` check and commit attribution are unaffected.
Do not enable paid capacity or change distribution settings as part of an ordinary source release.
See [App Distribution](distribution.md).
Player regression's build jobs retry the XcodeGen download and resolve Swift packages before building, clearing the runner's SwiftPM artifact cache and the job's Swift packages before each try, up to three times, so a brief GitHub download failure or a stale cache is retried rather than failing the job straight away.
A failure that outlasts the retries still fails the job.
Its two simulator test jobs create their simulator first, because the build needs its identifier, but boot it only once the app is built, so the build doesn't share the runner with a simulator that is still settling.

PR checks (`pr-checks.yml`) runs on every pull request, and again whenever its title or description is edited, it moves between draft and ready, or a label is added or removed, on standard Ubuntu runners.
`scripts/ci/check-pr.py` checks that the title is a Conventional Commit; that a PR changing nothing shipped in the app (nothing under `iosApp/` outside `iosApp/Tests/` and the Apple TV test list `iosApp/project-tv-tests.yml`, and nothing under `scripts/xcode/`, which holds the app targets' build phases) has `[skip release]` in its title; that a branch in this repository is named `<type>/<short-description>` (with `release/`, `experiment/` and GitHub's own `revert-<number>-` branches also allowed); and that the description completes every section of the PR template, with the documentation box ticked.
Draft PRs get warnings for the description until they are marked ready, branches in forks are not checked, and bot PRs such as Dependabot's skip the branch and description checks but not the title check.
It has three jobs, `PR checks result`, `PR title, branch and description` and `Docs`, and branch protection requires each of them.
`PR checks result` checks the action pins and translations, and runs the tooling tests when the release tooling, either relay, the translation site, the PR template, the PR, docs, action pin, translation, Silo upstream, Swift 6 warning or player result checker, `scripts/ci/prepare-round.py`, `engine/find_green_run.py`, `engine/publish_package.py`, their tests, or the workflows `release.yml`, `player-regression.yml`, `lucid-engine.yml`, `pr-labels.yml` or `pr-checks.yml` change.
The tooling tests are `npm run test:release`, `npm run test:relay`, `scripts/tests/check-pr-tests.py`, `scripts/tests/check-docs-tests.py`, `scripts/tests/check-action-pins-tests.py`, `scripts/tests/check-translations-tests.py`, `scripts/tests/check-silo-direct-upstream-tests.py`, `scripts/tests/check-swift6-warnings-tests.py`, `scripts/tests/check-player-result-tests.py`, `scripts/tests/prepare-round-tests.py`, `scripts/tests/pr-labels-tests.py` and `engine/tests/find_green_run_tests.py`.
The release workflow runs only the release tests after merge.
The jobs skip closed PRs.
Editing a title or description, or adding or removing a label, doesn't change the commit but starts all three again, so a merge waits until the edit or label change is checked.

PR labels (`pr-labels.yml`) labels each pull request from this repository, other than Dependabot's, when it opens, changes or gets a new title.
The kind comes from the title's type: `bug fix` (`fix`, `revert`), `feature` (`feat`), `improvement` (`refactor`, `perf`, `style`), `docs`, or `behind the scenes` (`ci`, `chore`, `build`, `test`).
The size counts the lines added and removed, tests and translations included: `size: XS` under 50, `size: S` under 250, `size: M` under 1,000, `size: L` under 5,000 and `size: XL` from there.
[Round members and combined PRs](#pr-rounds) also get `round`.
It isn't a required check, runs no code from the pull request, changes no other label and doesn't start PR checks again.
Forks and Dependabot are left out because their runs can't add labels.

Silo direct upstream (`silo-direct-upstream.yml`) runs every Monday, on manual request and on pushes to main that change the engine's pins, its `go.mod`, the checker or the workflow, on a standard Ubuntu runner.
`scripts/ci/check-silo-direct-upstream.py` compares the shunpike, quic-go fork and Tailscale fork versions in `engine/pins.ini` with the ones the Silo server pins in its `go.mod` on `main`, and when shunpike moved, the protocol revision each version declares.
While they differ, the workflow keeps one issue open, titled "Silo direct engine is behind the Silo server", with the differences, and it closes the issue once they match again.
It fails when it can't fetch or read what it needs, so a broken check doesn't pass quietly.
See [keeping up with Silo](../cores/silo-direct-engine.md#keeping-up-with-silo).

Sponsors image (`sponsors.yml`) redraws the sponsors image in the README's Sponsors section every day, on manual request and on pushes to main that change `scripts/sponsors/` or the workflow.
`scripts/sponsors/render-sponsors.mjs` reads blurbery's public GitHub sponsorships with the `SPONSORS_TOKEN` secret (a classic personal access token with the `read:user` and `read:org` scopes; GitHub's own `GITHUB_TOKEN` and fine-grained tokens can't read sponsorship tiers, and `read:org` is needed to read organisation sponsors' names and avatars.
Without `read:user` it still works, but it can't tell a one-time payment made against a monthly tier from a monthly one and warns about it) and draws it in the same layout as sponsorkit's images, with a transparent background and mid-grey text so it reads on GitHub's light and dark themes: active sponsors on a monthly tier of $25 or more are Gold Sponsors (a sponsor with two sponsorships is placed by the higher one), with a large avatar in a gold ring and their name; other active sponsors, including one-time sponsors of any amount, are Silver Sponsors with a smaller avatar in a silver ring and their name; and sponsors whose sponsorship has ended are shown small and faded under Past Sponsors.
Each sponsor links to their GitHub profile.
Private sponsorships are never shown, even though GitHub lists private sponsors to blurbery; a sponsor who wants to appear can make their sponsorship public, and the next run adds them.
Avatars are embedded in the SVG, since GitHub won't load outside images inside one.
The workflow commits `sponsors.svg` to the `sponsors` branch as blurbery (using `VIVID_GIT_NOREPLY_EMAIL`) only when it changes, so it never touches `main`, needs no pull request and never starts a release.
The README shows the image from raw.githubusercontent.com, which refreshes within minutes, and links it to the jsDelivr copy, because raw.githubusercontent.com serves files sandboxed, which stops the sponsor links working; after each run the workflow compares jsDelivr's copy with the new image and asks jsDelivr to refetch it until they match, purging up to five times about 30 seconds apart and checking after each purge, because a refetch straight after the push can pick up the old file.
If it still differs, the run warns and jsDelivr catches up on its own within 12 hours.
The job allows 10 minutes, enough for the refresh's worst case of about 5.25 minutes (15 seconds plus five rounds of up to a minute).
Without the secret it skips with a warning and leaves the last published image in place (before the first publish there is no image, so the README shows a broken one).
To show a different name for a sponsor than their GitHub profile name or login, add them to `DISPLAY_NAMES` in the script, and run it locally with `--fixture <file> --out <file>` to preview a layout without a token.

Dependabot (`.github/dependabot.yml`) proposes updates once a month for the workflow actions and the npm release tooling, each at least a week old: minor and patch updates in one pull request per ecosystem, and major updates in another.
It also opens security fixes, but it can't update the packages npm bundles inside itself, the copy that semantic-release pulls in through `@semantic-release/npm`.
Their alerts stay open until someone refreshes the lockfile by hand with `npm update npm --package-lock-only`, which moves npm to the newest release semantic-release allows; a refresh by hand isn't held to Dependabot's week-old wait.
Swift packages get no version updates: the Lucid Engine pin and the other app packages move by hand with their notices, and Dependabot alerts still cover them.
The Actions and npm pull requests change nothing that ships in the app, so their titles start with `[skip release]` after the type (for example `ci: [skip release] bump the actions group with 2 updates`) and they get the `docs-not-needed` label.
As with any change to those workflows, an Actions update that touches `player-regression.yml` runs its iOS and Apple TV suites, and one that touches `lucid-engine.yml` runs the engine's macOS jobs; most touch both, since both use checkout and upload-artifact.
The `PR checks result` job in PR checks runs `scripts/ci/check-action-pins.py`, which parses each workflow as YAML (with Ruby, which GitHub's runners include) and fails any job or step `uses:` that names a tag or branch rather than a full commit SHA, or whose line has no trailing version comment; local `./` actions and `docker://` images aren't checked.
Dependabot updates the version comment with the SHA.
The same job runs `scripts/ci/check-translations.py` on every pull request, even when an earlier check in it fails.
It fails when a string the app uses has no translation in one of Vivid's languages, or when a translation's format specifiers don't match English's; [the localisation guide](../localisation.md#the-translation-check) describes its rules.

Branch protection on `main` requires a pull request and these checks from GitHub Actions: `PR checks result`, `PR title, branch and description`, `Docs`, `No previous player code, engine pin`, `Player regression result` and `Lucid Engine result`.
Every workflow behind them starts on every pull request, and a job skipped because nothing it covers changed doesn't hold up a merge.
The branch doesn't need to be up to date with `main`.
Linear history is required, conversations must be resolved before merging, new commits dismiss earlier approvals, and no approving review is needed.
These rules apply to administrators too, so blurbery would have to change the protection first to merge past a failing check.
Workflow runs on pull requests from outside contributors' forks wait for blurbery's approval, so their checks stay pending until then.
Changing a pull request's base branch, by hand or when GitHub retargets it after the old base branch is deleted, doesn't run player code checks, player regression or Lucid Engine build again, so push a commit, or close and reopen the pull request, after retargeting it.

The `Docs` job in PR checks runs `scripts/ci/check-docs.py` and `scripts/tests/licence-texts-tests.py` on every pull request.
It fails when a tracked Markdown file has a relative link or image whose file or folder isn't in the repository, or a `#` anchor into a Markdown file with no matching heading or id, unless the base branch already had that broken link, which is only reported (the links are counted, so another copy of an already broken link still fails); when a doc still names, in inline code, a repository path the PR removes or renames, on a line the PR doesn't touch; when a line the PR adds or rewrites names, in inline code, a path that doesn't exist, unless the PR itself removed it, a doc already named that missing path before the PR, or the line reads as history (for example "the previous script, now removed"); when a line the PR adds to a Markdown or HTML file or an issue template has an em dash; when the PR changes an area in the table below without changing its doc; when the PR's title starts with `feat` and it adds or changes no guide in `docs/` (the index, `docs/README.md`, doesn't count); when a guide in `docs/` has no inline link from the index, or the index is missing; when a doc, trigger or exclude in the map matches no tracked file; and when the licence texts no longer rebuild.
Only paths inside a top-level folder are checked, and paths with wildcards or placeholders, and paths Git ignores outside `docs/`, are skipped.
External links aren't fetched.
When a mapped change or a feature really needs no doc update, say why under **Documentation impact**; blurbery can then add the `docs-not-needed` label, which skips the table's rules and the feature rule but not the checks of the index and the map's paths.
Only people with triage access or above can add labels; Dependabot's pull requests get the label from `.github/dependabot.yml`, because a version bump doesn't change what the docs describe.
To run it before opening a pull request, use `python3 scripts/ci/check-docs.py --base origin/main --title "<the PR title>"`.
The job can't tell whether the wording is right, so follow [Covering a change in the docs](../../CONTRIBUTING.md#covering-a-change-in-the-docs) as well.

<table width="100%">
  <thead>
    <tr><th align="left">When a PR changes</th><th align="left" width="10000">It also updates</th></tr>
  </thead>
  <tbody>
    <tr><td>A <code>Package.resolved</code></td><td><code>THIRD_PARTY_NOTICES.md</code> and the in-app licences in <code>iosApp/Resources/OpenSourceLicenses/</code></td></tr>
    <tr><td>The in-app licences</td><td><code>THIRD_PARTY_NOTICES.md</code></td></tr>
    <tr><td>Changes to <code>Shared/Diagnostics/</code>, the MDBList, Simkl, Trakt, OpenSubtitles, TMDb and Seerr clients, <code>TraktSyncStore.swift</code>, the trailer rail (YouTube), the privacy manifests, the app entitlements or the relay's <code>worker.mjs</code></td><td>The <a href="../../website/public/privacy.html">privacy policy</a></td></tr>
    <tr><td>The <a href="../../website/public/privacy.html">privacy policy</a></td><td>The in-app privacy text on both platforms, in <code>IOSSettingsOverview.swift</code> and <code>TVSettingsComponents.swift</code></td></tr>
    <tr><td>Emby sources (<code>Emby*.swift</code>)</td><td><a href="../cores/emby.md">Emby</a></td></tr>
    <tr><td>Jellyfin sources (<code>Jellyfin*.swift</code>)</td><td><a href="../cores/jellyfin.md">Jellyfin</a></td></tr>
    <tr><td>Silo sources (<code>Silo*.swift</code>) or <code>Screens/Player/ProtocolV3/</code></td><td><a href="../cores/silo.md">Silo</a> or <a href="../server-connections.md">Server connections</a></td></tr>
    <tr><td><code>engine/</code></td><td>Any Lucid Engine guide (including <a href="../cores/player-engine.md">Lucid Engine</a>), the patch specification or either build facts file</td></tr>
    <tr><td>A file added to, removed from or renamed in <code>Playback/MPV/</code></td><td>The <a href="../cores/lucid-engine-architecture.md">Lucid Engine architecture</a>, which lists every file there</td></tr>
    <tr><td><code>Plugins/</code></td><td><a href="../plugins.md">Plugins</a></td></tr>
    <tr><td>The release tooling (<code>release.config.mjs</code>, <code>scripts/release/</code> apart from its tests, the release workflow)</td><td>This guide</td></tr>
    <tr><td>Any workflow in <code>.github/workflows/</code></td><td>This guide</td></tr>
    <tr><td>A script added to, removed from or renamed in <code>scripts/ci/</code></td><td>This guide</td></tr>
    <tr><td><code>diagnostics-relay/</code> apart from its tests and fixtures</td><td><a href="../diagnostics-relay.md">Diagnostics relay</a></td></tr>
    <tr><td><code>tmdb-relay/</code> apart from its tests</td><td><a href="../tmdb-relay.md">TMDb relay</a></td></tr>
    <tr><td><code>translate/</code> apart from its tests</td><td><a href="../translation-site.md">Translation site</a></td></tr>
  </tbody>
</table>

The repository and its source releases are public.
The app is free on the [App Store](https://apps.apple.com/app/id6809770754).
TestFlight betas are separate, free and open to everyone through the [public TestFlight link](https://testflight.apple.com/join/Ycb8t685).
Don't offer TestFlight as a sponsor reward: [App Review Guideline 2.2](https://developer.apple.com/app-store/review/guidelines/#beta-testing) doesn't allow beta access in exchange for compensation, including crowd-funding rewards.

Each newly published source release also posts its version and update bullets to the Vivid Discord server's GitHub channel.
The notification uses Vivid's silver-grey embed colour and ends with a direct link to the corresponding GitHub release.
The GitHub release body escapes `&`, `<` and `>` as HTML entities, which Discord doesn't decode, so the notification turns them back into the characters before posting, with a zero-width space after each `<` so it can't start Discord's angle-bracket syntax for timestamps, custom emoji, links or mentions.
Its Discord webhook is stored only in the encrypted `DISCORD_RELEASE_WEBHOOK_URL` repository secret.

## Recorded Apple builds

These dated records preserve earlier source mappings and validation.
Build availability and group membership describe the time of each entry, not current TestFlight status.
Use App Store Connect and its beta description for newer builds; do not add bookkeeping commits merely to record uploads.
Local diagnostic build numbers in other guides are independent of TestFlight counters.

Some earlier records mention source links in testing notes.
Current builds keep What to Test to change bullets and carry the source mapping in the beta description, as described in [App Distribution](distribution.md#licence-and-source-delivery).

On 13 September 2026, iPhone/iPad `0.14.3 (21)` and tvOS `0.14.3 (20)` were archived from merged main commit `a8d6d8099b49a905edf720715a08af1622d0aaf3` using Xcode 26.6 and explicit build-number overrides.
Live App Store Connect history was checked at iOS 20 and tvOS 19 before advancing each platform by one.
These builds include PR #13: removal of retired iOS navigation and unnecessary requests, the iPhone detail poster/shading swipe fix, and cached tvOS Spotlight artwork preparation with first-card startup, timer preservation and reverse wrapping.
The [regression run](https://github.com/blurbery/vivid/actions/runs/34731051388) passed iOS tests and the tvOS build for the identical application tree before squash merge.
Both archives passed app/extension version, signature and existing Keychain identity checks; distribution exports used Production CloudKit, and bundled licences and privacy manifests were checked against the previous uploads.
Apple accepted both uploads.
Both builds completed processing and have Localised testing notes with immutable source and dependency links.
Both are Testing in the existing internal and external groups, with automatic tester notifications enabled.
No new physical-device playback test was performed on these distribution archives.
Release archives and symbols are retained.
The subsequent build-counter and distribution-record commit uses `[skip release]` and does not create a GitHub source release or contribute TestFlight housekeeping to later release notes.

On 12 September 2026, iPhone/iPad `0.14.3 (20)` and tvOS `0.14.3 (19)` were archived from published main commit `96b5f339192c0a87f979717fa15aceb6efdaa4a7` using Xcode 26.6.
Live App Store Connect history was checked at iOS 19 and tvOS 18 before advancing each platform by one.
These builds include PR #12: native tvOS card focus, steadier Home layout, removal of obsolete navigation and prefetch work, iOS-style tvOS Settings and the shared Emby person-date fix.
The full Home cache and current Spotlight remain.
The [regression run](https://github.com/blurbery/vivid/actions/runs/34695468089) passed iOS tests and the tvOS build for the application sources; later changes only update documentation and build counters.
Both Release archives and distribution exports passed app/extension version, signature and existing identity checks, with Production CloudKit verified on each host app.
Bundled licences and privacy manifests were checked.
Apple accepted both uploads.
Both completed processing and have Localised testing notes with immutable source and dependency links; saved line breaks were verified after reloading.
Both builds are Testing in the existing internal and external groups after beta submissions, with automatic tester notifications enabled.
Existing bundled media-framework dSYM warnings did not block either upload; archives and Vivid symbols are retained. blurbery confirmed the native focus and Settings changes on Apple TV before release.
No new physical-device playback or VoiceOver test was performed on these release archives.

On 12 September 2026, iPhone/iPad `0.14.3 (19)` and tvOS `0.14.3 (18)` were archived from published main commit `9dcb3bb43dd778386c5231228685cf86222b39d1` using Xcode 26.6.
App Store Connect upload history was checked first at iOS 18 and tvOS 17; every extension matches its containing app.
These builds include the security fixes from PR #10, the owner-approved Settings/profile refinements and eligible mobile Emby download conversion.
The [regression run](https://github.com/blurbery/vivid/actions/runs/34679676190) completed 961 iOS tests with two optional fixture tests skipped and no failures, and passed the tvOS build.
Both signed Release archives and exported apps/extensions passed version, signature, existing identity and Production iCloud entitlement checks.
The bundled engine source notice now points to the security revision.
Apple accepted both uploads and completed processing.
Localised notes retain blank lines between change/test blocks and immutable source and dependency-rebuild links.
Both builds are attached to the existing internal and external groups, with external Testing confirmed and automatic notifications enabled.
Apple reported non-blocking missing dSYMs for bundled media libraries; signed archives and Vivid’s own symbols are retained.
The owner tested the layout refinements on iPhone and Apple TV before release; full Emby conversion, cleanup and offline playback still require an eligible-account device check.
No new physical-device playback test was performed on these Release archives.

On 12 September 2026, iPhone/iPad `0.14.3 (18)` and tvOS `0.14.3 (17)` were archived from published main commit `e78d272c49ddfb952b60cad89322400e5434fb01`.
This fixes missing local plugin keys being treated as disconnects, tightens matching-account access, preserves confirmed MDBList progress after interruptions and adds bounded OpenSubtitles download reuse.
Relevant connection and in-app privacy docs were updated.
The [regression run](https://github.com/blurbery/vivid/actions/runs/34667062561) passed the complete iOS suite and tvOS build for this exact revision.
Both signed archives and distribution exports passed app/extension version, signature, existing Keychain/iCloud identity and Production iCloud entitlement checks.
Apple accepted both uploads and completed processing; App Store Connect confirmed Testing for both existing internal and external groups.
External notifications are enabled.
Localised notes contain seven plain-text bullets separated by blank lines, verified after reloading, plus immutable source and dependency-rebuild links.
At upload, Production iCloud recovery had not been verified on devices; see the later [Production restore record](#production-icloud-restoration).
Recovery after an in-place update still needs separate verification; keys already removed from every saved copy may need entering again.
Existing MDBList imports/checkpoints remain local, and retries still read fresh remote snapshots.
Apple reported non-blocking missing dSYMs for bundled media libraries, limiting their crash symbolication.
Signed app archives and symbols are retained.

On 12 September 2026, iPhone/iPad `0.14.3 (17)` and tvOS `0.14.3 (16)` were archived from published main commit `416e56d95d56b92fcad38dfebe9291dac3423968`, using explicit `CURRENT_PROJECT_VERSION=17` and `CURRENT_PROJECT_VERSION=16` archive overrides respectively.
Both retain `MARKETING_VERSION=0.14.3`; every extension matches its app.
Apple accepted both uploads.
This includes the player and Emby changes from PR #9, legacy DiceBear removal, GPLv3 with the Apple distribution permission and updated bundled notices.
The [regression run](https://github.com/blurbery/vivid/actions/runs/34660655057) passed the complete iOS suite, tvOS build and synthetic preview checks for identical application sources.
Both signed Release archives and exported apps/extensions passed version, signature, existing identity and production iCloud entitlement checks.
No new physical-device test was performed on these Release archives.
Apple reported missing dSYMs for bundled media libraries, limiting their crash symbolication without blocking upload.
Processing completed for both platforms.
Localised testing notes include immutable source and dependency-rebuild links.
Both builds are available to the existing internal tester group and the existing external group; App Store Connect confirmed Testing for both external builds, with automatic notifications enabled.
The project baseline at that point recorded iOS 17 and tvOS 16; these configuration and documentation updates do not change the archived application sources.

On 11 September 2026, iPhone/iPad `0.14.3 (16)` was uploaded from main commit `1b0f8098908c9b990e56beda9083dc5387897adc`.
It contains the owner-approved iPad layout changes; iPhone layout paths are preserved and tvOS remains on uploaded build `15`.
The signed Release archive and exported app/extensions passed version, signature, identity and production-entitlement checks.
The [regression run](https://github.com/blurbery/vivid/actions/runs/34599633657) passed the complete iOS suite and tvOS build for the identical application sources in `f7c45d5`; the upload commit only changes the build baseline and docs.
Apple processing completed, Localised testing notes were saved and the existing internal tester group is attached.
The upload reported missing dSYMs for bundled media libraries, limiting their crash symbolication without blocking distribution.
External distribution for build `16` was not verified during this upload.
A subsequent App Store Connect check confirmed iOS build `15` was already testing with the external group.

Local Mac builds `0.14.3 (16–19)` refine the iPad layout: full-screen movie/series details, adaptive poster grids, compact Search and For You controls, landscape Search, centred Settings subpages and a soft Home fade at the spotlight dots.
Final build `19` passed signing and build checks, opened on the Mac as Designed for iPad and received owner acceptance.
Launching without the Xcode debugger avoided the earlier startup stall.
Physical iPad rotation remains unverified.
None of these local builds was uploaded to TestFlight.
These local numbers do not reserve TestFlight numbers.
The iPhone/iPad TestFlight upload uses `0.14.3 (16)`, following uploaded build `15`.

On 11 September 2026, iOS/iPadOS and tvOS `0.14.3 (15)` were archived from main commit `7d4ac7f55b8f04c755bb330c8844f2023930b5c9` and accepted by Apple.
This includes MDBList history and watchlist sync, OpenSubtitles, iCloud plugin connections, player fixes and updated in-app privacy text.
Both signed Release archives and exported apps/extensions passed version, signature, existing identity and Production CloudKit entitlement checks.
The [regression run](https://github.com/blurbery/vivid/actions/runs/34590133364) passed the iOS suite and tvOS build for the application logic in `d9f6d52`; subsequent app changes were verified as text-only, followed by the build-counter update.
No new physical-device playback test was performed on these Release archives.
Apple reported missing dSYMs for bundled media libraries, limiting their crash symbolication without blocking either upload.
Processing completed for both platforms, testing notes were saved, and both builds are attached to the existing internal tester group.
Neither build has been submitted to the external group in this upload.

After the build 14 upload, [PR #8](https://github.com/blurbery/vivid/pull/8) added MDBList and OpenSubtitles features to main.
Its local development builds also used `0.14.3 (14)`; no new TestFlight upload was made for that work.
Build `15` uploaded those changes with the same marketing version; see its record above.

These are historical records, not a live App Store Connect status feed.
Pending checks refer to the stated revision and are not automatically satisfied by a later build.
The newest uploads recorded on this page are iPhone/iPad build 21 and tvOS build 20 from 13 September 2026; App Store Connect holds every later upload.

Both iOS/iPadOS and tvOS `0.14.3 (14)` were archived and uploaded from `24f992e24346b17f123c7a80d4360cb91e486869` on `fix/episode-card-resume-labels`.
This includes the episode/resume labels, unused-controller audio-session ownership fix, larger tvOS Next Up picture and removal of tvOS seek thumbnails.
Temporary transport diagnostics were removed before archiving.
Both Release archives and exported apps/extensions passed signature, version, existing keychain and Production CloudKit entitlement checks.
Apple accepted both uploads on 11 September 2026; bundled media-library dSYM warnings limit symbolication without blocking upload.
Processing completed for both platforms, testing notes were saved, and both builds are attached to the existing internal tester group. blurbery subsequently confirmed completing external distribution.
The [regression run](https://github.com/blurbery/vivid/actions/runs/34566248396) passed both the tvOS build and iOS test suite for the uploaded source revision.
The latest pause fix and thumbnail removal still need sustained device verification.

### Production iCloud restoration

On 12 September 2026, a fresh TestFlight restore on Apple TV failed with CloudKit `Invalid Arguments (12/2006): Cannot create new type VividAccountVault in production schema`.
The signed Production entitlements were correct, but the record type had not been deployed.
Archive entitlement checks did not detect this server-side omission.

With blurbery's approval, the `VividAccountVault` schema and its encrypted `payload` field were deployed to Production in `iCloud.com.blurbery.vivid`.
CloudKit Console confirmed deployment and the record type was checked in Production.
This deployed the schema only, without copying Development records or changing the app's private-database access.
No new app binary was needed.

After an existing configured installation had an opportunity to sync, blurbery confirmed that restoration worked on Apple TV.
This confirms that restore scenario on TestFlight tvOS `0.14.3 (17)`, not every iCloud feature.
Fresh iPhone restoration, each plugin's connection state after restore, deletion propagation and isolation between different accounts still need separate confirmation against the selected build.
See [restore troubleshooting](../server-connections.md#restore-and-troubleshooting).
Preserve a configured installation while checking another device.

### Earlier builds

The paired `0.14.3 (5)` archives were uploaded from source commit `450f8aafb4f3e993dc9595cdb548676c784c07eb`, using that previously reviewed version at blurbery’s request.
Both build `5` releases are available to the external tester group.
The earlier `0.15.0 (4)` pair was withdrawn from review after both replacements became available.
The paired `0.14.3 (6)` archives were uploaded from source commit `2ef1fae89ebeb876b7efae05db4a94f6a9af208b` on `fix/icloud-setup-fallback`.
This emergency fix keeps manual setup available after iCloud errors and adds optional restoration with Back on Apple TV. tvOS external testing was verified in App Store Connect; blurbery completed the iOS external submission.
Both signed Release archives passed version and signature checks.
Fresh-install restoration and Back behaviour still need device verification.
The tvOS-only `0.14.3 (7)` archive was uploaded from source commit `4c40c302b4806d5aa82a12845c585e53afe8ed84` on `fix/tvos-pcm-channel-negotiation`.
It adds bounded HDMI PCM channel negotiation and release diagnostics; Dolby Digital output with Auto and real AirPlay route switching still require tester confirmation.
The [player regression run](https://github.com/blurbery/vivid/actions/runs/34459344249) passed, and the signed tvOS app and Top Shelf extension passed version, signature and production-entitlement checks.
Apple processing completed and the build is available internally. blurbery subsequently approved the external submission and confirmed availability.
At that point iOS remained on build `6`; no iOS archive was uploaded for build `7`.
Builds `8` to `11` below were local device builds. tvOS `0.14.3 (8)` from `4d8916ffdec9e088a0c376de1ac0044aa029c261` was built in Release configuration with Xcode 26.6 and installed in place on the paired Apple TV 4K running tvOS 26.6.
The bundle ID, signing team, shared keychain group and user-independent keychain entitlement were verified before installation.
The app was not uninstalled or launched, and nothing was uploaded to TestFlight.
The [regression run](https://github.com/blurbery/vivid/actions/runs/34477369346) passed both the tvOS simulator build and iOS suite; broader device coverage was not established by those checks.

tvOS `0.14.3 (9)` from `d831dfd6ee352b9721bda978fb48ababf4c9cd91` was built in Release configuration with `CURRENT_PROJECT_VERSION=9` and installed in place on the paired Apple TV.
This build adds the AVKit native host, subtitle handoff and episode-frame guards.
The signed bundle, extension versions and existing keychain entitlements passed verification.
The app was not uninstalled or launched, and no TestFlight upload was made.
CI and device playback verification remain pending.

tvOS `0.14.3 (10)` from `eb343ca1fd89a03c999fbe14a11a1a8d33599dfc` was built in Release configuration with `CURRENT_PROJECT_VERSION=10` and installed in place on the paired Apple TV.
It suppresses UIKit activity indicators inside the native playback host while retaining Vivid’s dots.
The signed app, extension versions and existing keychain entitlements passed verification.
The app was not uninstalled or launched, and no TestFlight upload was made.
Visual confirmation of the loading indicator remains pending.

tvOS `0.14.3 (11)` from `fdb75eebfebe96f259fa2a136d3b284d1dc69b79` was built in Release configuration with `CURRENT_PROJECT_VERSION=11` and installed in place on the paired Apple TV.
It adds the lossless-audio toggle to the actual tvOS playback pane and displays measured read-ahead in stats and both timeline bars.
Build, signature, extension-version and existing keychain checks passed.
The app was not uninstalled or launched, and no TestFlight upload was made. blurbery accepted this build after local testing and requested adoption on main.
This does not establish every format or output-route combination.
The local build and package caches are retained at blurbery’s request for incremental updates during this testing loop.

tvOS-only `0.14.3 (12)` was archived from `e6bda8c`, with identical application sources on merged main commit `21893b860db4eb553458d835efae275436283d25`.
It retains build `11` playback code, with documentation and build-counter updates.
The [player regression run](https://github.com/blurbery/vivid/actions/runs/34484833167) passed both the tvOS simulator build and complete iOS suite for `fdb75ee`.
The Release archive and exported distribution app/Top Shelf passed signature, version and identity checks, including production CloudKit and the existing keychain audience.
Apple accepted the tvOS upload on 11 September 2026; Processing completed, testing notes were saved, and App Store Connect confirmed Testing for both the existing internal and external groups after submission.
The uploader reported missing dSYMs for bundled media frameworks, limiting symbolication for those libraries without blocking the upload.
No iOS binary was included.

iOS/iPadOS and tvOS `0.14.3 (13)` were archived from main commit `afc3b738718177db641add93891a7445c3f0d250`, containing merged PR #6 and the shared build-counter update.
The [regression run](https://github.com/blurbery/vivid/actions/runs/34554395313) passed the complete iOS suite and tvOS simulator build for the merged application sources.
Both signed Release archives and exported apps/extensions passed version, signature and configured-entitlement checks, including production CloudKit and the existing keychain audience.
Apple accepted both uploads on 11 September 2026.
Processing completed for both platforms, testing notes were saved, and App Store Connect confirmed Testing for the existing internal and external groups after submission.
This update includes separate one-minute partial progress and 90%/credits/natural-end completion, recap fallback, pause recovery, resume displays and Settings fixes.
At upload, the completion changes had passed automated checks without recorded device verification.
Bundled media-library dSYM warnings remain non-blocking and limit symbolication for those dependencies.
Retained local caches support incremental fixes; the signed archives preserve the shipped app symbols.
