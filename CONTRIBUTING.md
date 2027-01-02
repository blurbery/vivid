# Contributing

Thanks for wanting to help with Vivid.
Bug reports, ideas, translations, testing and code are all welcome, and you don't need to be a Swift developer for most of them.

<table width="100%">
  <thead>
    <tr><th align="left">I want to</th><th align="left" width="10000">Start here</th></tr>
  </thead>
  <tbody>
    <tr><td nowrap>Report a bug</td><td><a href="https://github.com/blurbery/vivid/issues/new/choose">Open a bug report</a> with your device, server and steps</td></tr>
    <tr><td nowrap>Suggest a feature</td><td><a href="https://github.com/blurbery/vivid/issues/new/choose">Open a feature request</a>, or talk it over in the <a href="https://discord.gg/3jcxk3vJ4X">Discord</a> first</td></tr>
    <tr><td nowrap>Fix a translation</td><td>Use <a href="https://translate.vividapp.co">translate.vividapp.co</a>; no code needed</td></tr>
    <tr><td nowrap>Fix the docs</td><td>Edit the page on GitHub and <a href="#open-a-pull-request">open a pull request</a>; there's nothing to build</td></tr>
    <tr><td nowrap>Change the code</td><td>Read <a href="#before-you-start">Before you start</a>, then <a href="#local-setup">set up the project</a></td></tr>
    <tr><td nowrap>Report a security problem</td><td>Follow the <a href="SECURITY.md">security policy</a>; never use a public issue</td></tr>
    <tr><td nowrap>Ask a question</td><td>Ask in the <a href="https://discord.gg/3jcxk3vJ4X">Vivid Discord</a></td></tr>
  </tbody>
</table>

## Before you start

- **Small bug fixes** can go straight to a pull request.
- **New features and bigger changes** need an issue or a chat first, so you don't spend time on something that doesn't fit.
- **Anything that changes how Vivid looks or moves** needs approval before you build it; see [Design ownership](#design-ownership).
- Check the open issues and pull requests in case someone is already on it.
- Keep each pull request to one change.

## Local setup

You need:

- an Apple Silicon Mac
- Xcode 26.3 or later, with an iOS or tvOS simulator installed
- [XcodeGen](https://github.com/yonaskolb/XcodeGen), for example `brew install xcodegen`
- a Silo, Emby or Jellyfin server you can sign in to, for anything past the sign-in screen

You don't need a paid Apple Developer account to run Vivid in the simulator.

### Build and run

1. Fork the repository, then clone your fork:

   ```sh
   git clone https://github.com/<your-username>/vivid.git
   cd vivid
   ```

2. Generate the Xcode project for the device you want.
   For iPhone and iPad:

   ```sh
   cd iosApp
   xcodegen generate --spec project-ios.yml
   open Vivid.xcodeproj
   ```

   For Apple TV, use `project.yml` instead of `project-ios.yml`.

3. In Xcode, choose the `Vivid` scheme for iPhone and iPad or `VividTV` for Apple TV, pick a simulator and press Run.

The first build downloads Lucid Engine, Vivid's player, from GitHub.
It needs no account or key.

Things that catch people out:

- Both specs write the same `Vivid.xcodeproj`, so generate it again when you switch between iOS and tvOS, or when you add, move or remove a file.
- Change the specs, not the generated project.
- Leave Xcode's default simulator signing on.
  A build made with `CODE_SIGNING_ALLOWED=NO` can crash at launch, because it has no iCloud entitlements.
- The included VS Code tasks generate and build the project.
  Run tests with the script under [Test your change](#test-your-change) instead.

### Run on your own device

Copy [`iosApp/Signing/Local.xcconfig.sample`](iosApp/Signing/Local.xcconfig.sample) to `iosApp/Signing/Local.xcconfig`, follow its notes to use your own team and bundle identifiers, then generate the project again.
Git ignores that file, so your signing details stay on your Mac.

The same file can hold the client ID of your own Trakt API app.
Without one, the Trakt plugin stays hidden and everything else works.

## Find your way around

| Folder | What's in it |
| --- | --- |
| `iosApp/iosApp/` | The app: screens, components, networking, downloads and playback |
| `iosApp/iosApp/tvOS/` | Apple TV's own screens and navigation |
| `iosApp/Tests/` | App tests |
| `iosApp/Resources/` | Interface text and its translations, and licences |
| `engine/` | Lucid Engine's build pipeline and patches |
| `docs/` | Guides for each part of the app |
| `website/`, `translate/`, `tmdb-relay/`, `diagnostics-relay/` | The website, the translation site and the two relays |

Read the guide for the area before you change it:

- **Apple TV navigation:** [Apple TV focus](docs/apple-tv-focus.md). It's easy to break, so read this one first.
- **Layout and shared components:** [App design](docs/app-design.md)
- **Servers, accounts and sync:** [Server connections](docs/server-connections.md) and the guide for [Silo](docs/cores/silo.md), [Emby](docs/cores/emby.md) or [Jellyfin](docs/cores/jellyfin.md)
- **Playback:** [Playback](docs/playback/README.md) and [Player engine](docs/cores/player-engine.md)
- **Lucid Engine:** the [build guide](docs/cores/lucid-engine-build.md), the [architecture](docs/cores/lucid-engine-architecture.md) and the [patch specification](docs/playback/lucid-engine-patch-spec.md)
- **Everything else:** the [documentation index](docs/README.md)

## Make your change

- Follow the style of the code around it: Swift 5, SwiftUI, `PascalCase` types and `camelCase` names.
- Don't add concurrency warnings.
  The app builds with complete checking, so most data-race problems show as warnings.
- Keep Silo, Emby and Jellyfin behaviour separate, and check that a change for one doesn't alter the others.
- Translate any new interface text into each of Vivid's languages in the same pull request, then run `python3 scripts/ci/check-translations.py`; the [localisation guide](docs/localisation.md#the-translation-check) shows how.
- Update the docs your change affects; see [Documentation](#documentation).
- Never commit passwords, tokens, signing details or private server addresses.

## Test your change

Run Vivid and try the thing you changed, on a device or a simulator.
A successful build doesn't show that a screen or a video works.

To run the tests for your area, generate the project for that platform, go back to the repository's root folder and name the tests and a simulator you have:

```sh
scripts/dev/simulator-test.py --simulator 'iPhone 17 Pro' --only-testing VividTests/SleepTimerTests
```

The script waits its turn if another test run is using the simulator, and won't start while your Mac is low on memory; `--help` lists its options.
Leave the full test suites to the checks on your pull request.

Add tests when you change shared logic that would be risky to get wrong.
Small fixes and interface changes don't need them.

## Open a pull request

1. Push your branch to your fork and open a pull request into `main`.
2. Write the title as a [Conventional Commit](https://www.conventionalcommits.org) in plain language, for example `fix: keep focus on the last row`.
   Add `[skip release]` to the title if nothing in the app changes, such as a docs fix.
3. Fill in every section of the [template](.github/PULL_REQUEST_TEMPLATE.md), including [AI disclosure](#ai-assisted-contributions).
   A short, honest answer is fine.

A good description says:

- what was wrong and how to see it
- what you changed and why
- which devices and servers it affects
- what you tested, on which device or simulator and which iOS or tvOS version, and what you didn't test

Include before and after images for an interface change, and a short video when motion matters.
If you claim something is faster, include your measurements.
Leave personal names, server addresses and account details out of text, logs and images.

### What happens next

- The checks on a pull request from a fork wait until blurbery approves them, so don't worry if nothing runs at first.
- [CodeRabbit](https://coderabbit.link/blurbery) reviews a pull request once, when it's opened or marked ready, and reports any docs that need updating.
  Its summary starts with a merge risk and a security risk out of 5, where 1 is the safest and 5 the most serious.
  Codex reviews it when it's opened and after every push, and opens a thread only when it finds a real problem.
  Check their comments against the code: fix the real ones and reply to the rest with a reason.
  Please put your fixes in one push.
- Missing or simulator-only testing doesn't stop a review.
  Say what you couldn't test.
- blurbery reviews every pull request and decides what gets merged.
  Vivid is maintained by one person, so it can take a while.

## Design ownership

> [!IMPORTANT]
> **Vivid’s design is controlled exclusively by blurbery.
> No design changes without blurbery’s prior, explicit approval.**
> Contributors, reviewers and AI tools cannot approve design changes on the owner’s behalf.

This covers layout, navigation and interaction design, focus behaviour, colours, typography, spacing, icons, artwork, branding, animations and transitions across every Apple platform.
Documentation branding and the README’s visual layout are also controlled by blurbery.

- Discuss the proposed change and obtain approval from blurbery before implementing it.
  Approval for one change does not authorise a broader redesign.
- Include a link or reference to that approval in the PR and keep the implementation within the approved scope.
- Bug fixes and refactors must preserve the approved design.
  If a fix would alter it, request approval first; do not introduce a redesign under the label of cleanup, accessibility, performance or consistency work.
- PRs containing unapproved design changes are not ready for review and must not be merged, even if tests pass or another reviewer approves.

## Documentation

Documentation changes do not require separate approval from blurbery.
Keep relevant existing docs accurate when behaviour, setup or release processes change, and describe documentation impact in the PR.

> [!IMPORTANT]
> **Every pull request must keep the docs up to date.**
> Update each doc the change affects in the same PR: the README, guides under `docs/`, release docs, `THIRD_PARTY_NOTICES.md` and the in-app licences when dependencies change, and the privacy policy (`website/public/privacy.html`) with the in-app privacy text when what the app sends or stores changes.
> List the docs you updated under **Documentation impact**, or write “No documentation changes” with the reason.
> A PR that leaves docs saying something the code no longer does is not ready to merge.

- Review factual claims, validation evidence, links, Australian English and the existing document structure.
- In Markdown docs, put each sentence on its own line.
  GitHub renders them the same, and it lets several PRs edit the same paragraph without conflicting.
- The `Docs` job in [PR checks](docs/release/versioning.md#validation) fails a PR that breaks a relative link or anchor, leaves a doc naming in inline code a path it removed or renamed, names a missing path in inline code on a line it adds (only paths inside a top-level folder are checked), adds an em dash to a Markdown or HTML file or an issue template, changes a mapped area without its doc, adds a feature (`feat`) without changing a guide, or leaves a guide out of `docs/README.md`.
  If a mapped change or a feature needs no doc update, say why under **Documentation impact** and ask blurbery to add the `docs-not-needed` label.
- Keep updates within the task scope and preserve applicable copyright and licence notices.
- Design and publishing permissions still apply to their respective operations.

### Covering a change in the docs

Do this for every feature and fix, before you open the pull request:

1. List what the change adds, alters or removes: features, settings, menu names, defaults, limits, and what differs by device or server.
2. Search the README, this file, `docs/`, `website/public/` and the in-app privacy text for each one, by its old name as well as its new one.
   Correct every statement that is no longer true, including in files you hadn't planned to touch.
3. Describe anything new in the guide for its area: what it does, where to find it, its default, and which devices and servers have it.
   Add a separate guide only when it needs its own setup, runs its own service or has rules other work must follow, and link it from `docs/README.md`.
   Git ignores new files directly in `docs/` and `docs/playback/`, so add the guide to `.gitignore`'s exceptions there and check that it's in your commit.
   Update the README when it's a reason to try Vivid, and the support page when people will need help with it.
4. Under **Documentation impact**, list each item with the doc that covers it, or say why it needs none.

Before the merge, deal with everything CodeRabbit's "Docs up to date" check reports: fix it, or say on the pull request why it's wrong.
That check is only a warning, so nothing else stops a merge that ignores it, and it keeps showing its first result until CodeRabbit reviews again.
If CodeRabbit didn't review the pull request, or you changed how something behaves after the review, repeat these steps on the final version.

## AI-assisted contributions

AI tools are welcome, and Vivid itself is built with them.
You're still responsible for what you submit: read it, understand it and check that it works.
AI agents must follow [AGENTS.md](AGENTS.md).

> [!IMPORTANT]
> **Every pull request needs an AI disclosure.**
> Complete the template's **AI disclosure** section.
> A pull request without one isn't ready for review and won't be merged.

- **If you used AI**, name each tool, and the model if you know it, and say what it helped with and what you checked yourself.
  If you don't know the model, say so rather than guessing.
- **If you didn't**, write “No AI assistance was used for this pull request.”
- Never describe AI-generated work or testing nobody did as your own.
- Say so in issues and review reports too when AI did much of the work.

## Licensing of contributions

Vivid’s own source code is licensed under [GPL-3.0-only](LICENSE) with the [Apple distribution permission](LICENSE-APPLE-EXCEPTION).

Unless you explicitly state otherwise, a contribution intentionally submitted for inclusion in Vivid is licensed under GPL-3.0-only with that additional permission.
Submit only material you have the right to license on those terms, and identify any exceptions before submission.
Third-party code must retain its applicable licence and attribution; identify any such code in the contribution so its terms can be reviewed.

Preserve the [Vivid attribution and origin terms](ATTRIBUTION.md) when reusing material covered by that notice.
They apply only where blurbery holds copyright or has express authority; they do not claim ownership of independently authored contributions or third-party code.

You retain copyright in your contribution; no assignment is requested.

## Notices

Retain existing copyright, licence and dependency notices.
Update [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) when dependencies change; PR checks fail a `Package.resolved` change that doesn't also update it and the in-app licences, unless blurbery adds the `docs-not-needed` label.
Read [Apple TV focus guidance](docs/apple-tv-focus.md) before changing TV navigation.

## Maintainer reference

You don't need this part to contribute.
It covers how blurbery, and agents acting for blurbery, work in this repository.

> [!IMPORTANT]
> **Only blurbery controls merges, direct updates to `main`, and branch creation in `blurbery/vivid`.**
> A contribution or review does not grant permission to perform those actions.

- **Branches:** name them `<type>/<short-description>`, where `<type>` is a Conventional Commit type, `release` for an App Store hotfix branch or `experiment` for long-running engine work, for example `fix/row-focus`.
  GitHub's own `revert-<number>-...` branches are accepted too.
  Branches in forks aren't checked, and bot pull requests skip the branch and description checks but not the title check.
- **Rounds:** `ci/round/` branches are for [PR rounds](docs/release/versioning.md#pr-rounds), where only the combined pull request gets the required player result and lands the round.
- **Merging:** pull requests are squash-merged, and the title becomes the commit subject on `main`.
  Merge with the title as it stands, because a subject changed in the merge dialog skips the check.
  The squash body starts blank, so add the `Release-Notes:` block for an app change, following the [release notes format](docs/release/versioning.md#github-release-note-format).
  GitHub deletes the head branch after the merge.
- **Releases:** any commit without `[skip release]`, including `docs:` and `chore:`, makes at least a patch release.
  Documentation-only and housekeeping changes must have it in the title; it doesn't skip required checks.
- **Required checks:** branch protection on `main` requires `PR checks result`, `PR title, branch and description`, `Docs`, `No previous player code, engine pin`, `Player regression result` and `Lucid Engine result` to pass and every conversation to be resolved.
  The branch doesn't have to be up to date with `main`; see [Validation](docs/release/versioning.md#validation).
- **Release tags:** the release workflow creates the `v*` tags, and the `Release tags` ruleset stops them being moved or deleted.
- **Codex:** it follows [Code Review Rules](AGENTS.md#code-review-rules) in `AGENTS.md`, which say which defects are serious enough to post, and the app's own checks in [`iosApp/AGENTS.md`](iosApp/AGENTS.md).
  It follows changes through several files and checks every push, while CodeRabbit does the broad first review.
  CodeRabbit posts the risk scores and the custom checks, so a pull request it skips or is rate limited on gets neither.
  When it reviews is set in blurbery's ChatGPT settings, not in this repository.
  Its review is not a required check.
- **CodeRabbit:** its settings are in `.coderabbit.yaml`.
  It skips Dependabot's pull requests and titles containing `[WIP]`, `WIP:` or `[skip review]`.
  It doesn't review later pushes on its own, and its free plan gives Vivid one review an hour: comment `@coderabbitai rate limit` to see when the next one is free, and `@coderabbitai review` only when blurbery asks for another look.
- **Workflows:** pin every action and reusable workflow from another repository to a full commit SHA with its version in a trailing comment (`uses: actions/checkout@<sha> # v4`).
  Local `./` actions and `docker://` images are exempt.
  The check for this, `scripts/ci/check-action-pins.py`, needs `ruby` on your `PATH` to run locally.
- **Tools:** the release tooling in `package.json` needs Node.js 26.13 or later.
  CI builds the app with Xcode 26.3 and XcodeGen 2.43.0; recent signed releases use Xcode 27.3.
- **Lucid Engine:** iOS and tvOS use the same pinned package, but their package graphs stay in separate specs.
  Keep the package pin and the third-party notices together.
  The engine workflow builds and checks every pull request that changes `engine/` or the workflow, or that can't be compared with its base commit, unless a push already passed with the same engine; a package release and the app's pin change are separate steps.
  Building the app needs no Go: only the Silo direct engine in `engine/silodirect` uses it, and the pipeline fetches its own pinned toolchain.
- **Commits and disclosure:** use `blurbery` and its GitHub noreply address, and follow the wording rules for the owner's own pull requests in [AGENTS.md](AGENTS.md#ai-assisted-contributions).
- **History:** editing a file doesn't remove something disclosed in Git history; history changes need separate approval from blurbery.
