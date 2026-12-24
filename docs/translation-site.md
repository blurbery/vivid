<p align="center">
  <img src="branding/vivid-mark-silver.png" width="96" height="96" alt="Vivid silver logo">
</p>
<p align="center"><strong>Vivid</strong></p>
<h1 align="center">Translation Site</h1>
<p align="center">How people read Vivid's translations, suggest fixes and see what others have raised.</p>
<p align="center"><a href="../README.md">Home</a> · <a href="README.md">Documentation</a> · <a href="../CONTRIBUTING.md">Contributing</a> · <a href="https://github.com/blurbery/vivid/releases">Releases</a></p>

---

[translate.vividapp.co](https://translate.vividapp.co) lets anyone with a GitHub account read Vivid in their language and fix what sounds wrong.
It is a small Cloudflare Worker in [`translate/`](../translate), separate from the website and the relays.
Fixes are saved to Vivid's [Crowdin project](https://crowdin.com/project/vivid-app), and nothing reaches the app until blurbery approves it and brings it into the String Catalogs.

## Helping with a translation

1. Sign in with GitHub and choose a language.
2. Look through **In the app**, which shows Vivid's screens on an iPhone or Apple TV with the real translations, or search **All text**.
3. Choose any words that sound wrong.
   Suggest better wording, or say what's off if you don't have a better version.
4. Keep as many fixes as you like, then review and send them together.
   Unsent fixes stay in your browser.

**Raised** lists what people have sent for that language with their GitHub name, and whether it's still open.
iPhone, iPad and Apple TV share the same translations, so one fix covers every device that shows those words.

## How it works

<table width="100%">
  <thead>
    <tr><th align="left">Part</th><th align="left" width="10000">What it does</th></tr>
  </thead>
  <tbody>
    <tr><td><code>translate/build.mjs</code></td><td>Reads the String Catalogs and <code>VividAppLanguage</code>, leaves out strings the app no longer uses, and groups the rest by the Swift files that show them</td></tr>
    <tr><td><code>translate/worker.mjs</code></td><td>Serves the pages, signs people in and saves fixes to Crowdin</td></tr>
    <tr><td><code>translate/public/rules.js</code></td><td>Checks that a suggestion keeps what the app fills in, such as <code>%@</code>, in the page and again in the Worker</td></tr>
    <tr><td><code>translate/public/screens.js</code></td><td>The iPhone and Apple TV screens under In the app, which name strings by their catalog key; a key that no longer exists is skipped</td></tr>
    <tr><td><code>translate/preview.mjs</code></td><td>Runs the site locally with a pretend GitHub and Crowdin</td></tr>
  </tbody>
</table>

A fix with new wording becomes an unapproved Crowdin suggestion.
Every fix or problem also becomes a Crowdin issue on that string, which carries the person's GitHub name and stays Open under Raised until the issue is resolved in Crowdin.
The site saves both with its own Crowdin token, so they appear in Crowdin under blurbery's account.
Raised shows only issues from the Crowdin account that owns the token, so nobody else's comment can pass for someone's GitHub account.
A token from a different account would hide earlier reports.

### Sign-in and limits

- The pages load for anyone, but the translations and Raised need a GitHub sign-in.
  This keeps out anonymous visitors; it isn't an invitation list, and the translations are public in this repository.
- Sign-in asks GitHub for no permissions beyond the public profile.
  GitHub's token is used once to read the username and picture, then dropped.
- The session is an encrypted, `HttpOnly` cookie that lasts seven days.
- One account can send 20 fixes at a time, ten times a minute.
- `BLOCKED_USERS` shuts out accounts by GitHub username, including anyone already signed in.
- The site has [its own privacy page](https://translate.vividapp.co/privacy) (`translate/public/privacy.html`).
  Update it when what the site keeps or sends changes.

## Bringing fixes into the app

1. In Crowdin, approve the right suggestion for each string and resolve its issue.
2. Copy the approved wording into the catalogs by key.
   Don't replace a catalog with Crowdin's export: Crowdin leaves out text that is the same as English, and the project doesn't hold strings the app no longer uses.
3. Run [the translation check](localisation.md#the-translation-check) and open a pull request.
4. Deploy the site again so it shows the new wording.

New or changed app strings also have to be uploaded to the Crowdin project before anyone can send fixes for them.
Until then the site refuses fixes for a new string.
It can't tell when only the English behind an existing key has changed, so upload those too.
In Crowdin's String Catalog settings, keep **Import translations** on.

## Setup

Run these from `translate/` with Wrangler logged in to the account that holds vividapp.co.
Wrangler asks for each secret; paste it there, never into a file or chat.

1. Register a [GitHub OAuth app](https://github.com/settings/developers) with the callback `https://translate.vividapp.co/auth/callback`, wildcard matching off, and store its details:
   ```sh
   npx wrangler secret put GITHUB_CLIENT_ID
   npx wrangler secret put GITHUB_CLIENT_SECRET
   ```
2. Create a Crowdin personal access token limited to the Vivid project, with Users, Source files & strings and File management read only, and String management and Translations read and write.
   Crowdin needs write access to strings to save an issue.
   ```sh
   npx wrangler secret put CROWDIN_TOKEN
   ```
3. Store a random value of 32 characters or more.
   Changing it signs everyone out.
   ```sh
   openssl rand -base64 48 | npx wrangler secret put SESSION_SECRET
   ```
4. Deploy.
   This also creates the `translate.vividapp.co` custom domain.
   ```sh
   npx wrangler deploy
   ```
5. Check that nothing can be read without signing in.
   Expect `200` and `401`:
   ```sh
   curl -sS -o /dev/null -w '%{http_code}\n' https://translate.vividapp.co/
   curl -sS -o /dev/null -w '%{http_code}\n' https://translate.vividapp.co/data/index.json
   ```

No workflow deploys the site.
The build reads the catalogs from this checkout, so deploy from an up-to-date `main`.
To show a language that isn't on `main` yet, set `VIVID_SOURCE` to a checkout that has it.

## Trying it locally

From `translate/`:

```sh
node preview.mjs
```

Then open `http://localhost:4173`.
Sign-in is pretend, fixes are kept in memory until it stops, and nothing is sent anywhere.

## Tests

`npm run test:relay` from the repository root runs the site's tests with the relays'.
The PR checks workflow runs them on every pull request that changes `translate/`, and its Docs check fails one that changes the site, apart from its tests, without updating this guide.
They cover sign-in, reading without a session, requests from other sites, blocked accounts, placeholders and plurals, partly saved batches, Crowdin's refusals and forged reports.
