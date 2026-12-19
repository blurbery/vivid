<p align="center">
  <img src="branding/vivid-mark-silver.png" width="96" height="96" alt="Vivid silver logo">
</p>
<p align="center"><strong>Vivid</strong></p>
<h1 align="center">TMDb Relay</h1>
<p align="center">How Vivid shows TMDb trailers, ratings, Studios & Networks and Calendar air times without a key of your own.</p>
<p align="center"><a href="../README.md">Home</a> · <a href="README.md">Documentation</a> · <a href="../CONTRIBUTING.md">Contributing</a> · <a href="https://github.com/blurbery/vivid/releases">Releases</a></p>

---

Vivid uses TMDb for trailers, the TMDb rating, movie collection rows, Studios & Networks and IMDb-to-TMDb lookups on Emby and Jellyfin.
A TMDb key can't be kept secret inside an app, so Vivid doesn't ship one.
Instead, the app sends every TMDb request to a small Cloudflare Worker at `tmdb.vividapp.co`.
The Worker adds Vivid's TMDb read access token, forwards the request to `api.themoviedb.org` and caches the answer at the edge for a day.
The app never holds a TMDb key.
A personal key an earlier version of Vivid saved for any saved profile is deleted from Keychain, and the encrypted iCloud vault records the deletion so the person's other devices delete theirs too.
A key arriving from the vault is never restored.

The same Worker answers the Calendar's TVmaze air-time lookups under `/tvmaze/`, described [below](#tvmaze).
TVmaze needs no key; going through the relay keeps the person's address from TVmaze and shares one cache.

The source is in [`tmdb-relay/`](../tmdb-relay).
It is separate from the website and the [diagnostics relay](diagnostics-relay.md).

## What it accepts

Only `GET /3/<path>` for the paths the app uses, each with only the query the app sends:

| Path | Query | Used for |
| --- | --- | --- |
| `movie/{id}`, `tv/{id}` | `language` (optional) | Ratings, collection membership, a series' seasons, and the Calendar's next air date when TVmaze has none |
| `tv/{id}/external_ids` | none | A series' TVDB or IMDb ID, when the server only has its TMDb ID, for its TVmaze air times |
| `movie/{id}/videos`, `tv/{id}/videos`, `tv/{id}/season/{n}/videos` | none | Trailers |
| `collection/{id}` | `language` (optional) | Collection rows |
| `company/{id}`, `network/{id}` | none | Studios & Networks logos |
| `movie/{id}/images`, `tv/{id}/images` | `include_image_language` (optional: up to three of a two-letter language or `null`, comma-separated) | The title logo on the page of a title that isn't in the library |
| `find/tt…` | `external_source=imdb_id` | TMDb IDs for Emby and Jellyfin titles that only have an IMDb ID |
| `discover/movie`, `discover/tv` | `sort_by=popularity.desc`, `include_adult=false`, `page` (1 to 10), the studio, network, streaming provider, region and date filters Studios & Networks sends, the `primary_release_date` and `first_air_date` windows the Calendar sends, the Trending filter's `with_genres` (up to 20 genre IDs separated by `\|`) and `with_origin_country` (one upper-case country code), and an optional `language` | Studios & Networks lists, and the Calendar's Trending movies and series: the ones coming in the next 60 days and the popular ones from the past year. With no filter that's two pages of each, so up to eight requests a refresh, and up to eight more in English when a translated page is missing an overview. A [Trending filter](#the-trending-filter) reads more |
| `trending/movie/week`, `trending/tv/week` | `block` (1 to 20) | This week's worldwide trending titles, which lead Studios & Networks' Popular rows. The relay answers a block itself: it reads 25 of TMDb's pages (500 titles), keeps only each title's ID, title, date, genres, original language and countries of origin, and caches the block for six hours, because TMDb updates the list daily. A block with a failed page isn't cached, and an empty page ends the list. The whole list is 20 blocks of each, so a device reads it in 40 requests instead of 1,000 |

`language` is the app's language with its region, such as `fr-FR` or `zh-CN`, so TMDb answers with titles and overviews in that language.
It's optional, so app versions that don't send it work unchanged, and it's refused on the video, logo and ID paths.

Anything else gets `404`, including TMDb's account and authentication endpoints, so the relay can't be used as a general TMDb gateway.
An unknown or repeated query parameter, or a value in the wrong format, gets `400`.
Other methods get `405`.
The query is sorted before it's used, so the same lookup always shares one cache entry.

Nothing from the client's request reaches TMDb except the path and the checked query: no headers, cookies, `api_key` or address.
Answers go back with only a content type and cache header, never TMDb's own headers, and the token is never part of an answer or a cache key.

| Response | Meaning | What the app does |
| --- | --- | --- |
| `200` | TMDb's answer, possibly from the cache | Uses it |
| `400`, `404`, `405` | Not a request the app makes, or no such title on TMDb | Treats it as unavailable |
| `429` | More than 1,200 requests a minute from one address, or TMDb's own rate limit | Treats it as unavailable; Studios & Networks retries once after a second |
| `502` | TMDb couldn't be reached, answered with an error or sent something too large | Treats it as unavailable |
| `503` | The token is missing or TMDb rejected it | Treats it as unavailable. It never reports a key problem, because there's no key in the app |

Studios & Networks is the busiest caller: a full refresh reads up to five pages of four lists for each of 24 brands, ten of each network's film list and the 20 blocks of each weekly trending list, about 600 requests, once a day per device and profile.
If a trending list doesn't load whole, only the trending blocks are read again, when Home or a brand page next loads an hour or more later and at most once an hour after that: about 40 requests, or up to four when the relay can't answer.
Studios & Networks keeps at most 12 TMDb requests and four trending blocks in flight, and the per-address limit leaves room for two devices refreshing at once.
The Calendar's filtered Trending reads have their own limit, described [below](#the-trending-filter).
A trending block the relay hasn't cached makes 25 TMDb requests from the relay, which is why only four go at a time; once cached, every device in that region shares it.

### The Trending filter

The Calendar's Trending filter sends its "Only show" choices to TMDb, so the rails fill with matching titles: `with_genres` for genres, and one request per country with `with_origin_country`, because TMDb takes one country at a time.
Its "Hide" choices are matched on the device, and each list reads on, up to five pages, until 40 titles are left.
TMDb’s movie lists omit the country of origin, so Vivid checks film IDs against each hidden country’s list for the same dates and Japan’s list for Hide anime.
The relay caches each query separately, so the same film can rank lower on a country’s list than on the worldwide list.
Vivid reads each separate lookup to the end or the five-page limit before counting the films left to show.
Each "Only show" country reads its first page, and the lists are merged by popularity.
After that a country reads on while the merged list is short of 40 checked titles or the last title it read is more popular than the 40th.
It reads on at a tie too if the next page could tag a co-production at that popularity.
So a title from a country's second page isn't missed, and co-productions that several countries share don't leave the list short.
The count leaves out titles the filter hides, including co-productions identified as anime so far.
When Japan is one of several "Only show" countries, its own read stands in for the Hide anime lookup.
Each country lookup stops after five pages.
If a later page could still identify a film on the rail that the filter would hide, the exclusion counts as unchecked and the app reads the lists again on the next visit.
This applies even if the film ranks higher than the last title on page five.
When Japan is among several “Only show” countries, Hide anime keeps reading Japan’s list while a displayed animated film could still be a Japanese co-production, up to the same limit.
A filtered refresh can read up to five pages for each of the four lists, plus up to five per hidden country in each of the two movie lists.
For "Only show", each list reads between one and five pages per selected country.
Each list reads three countries at a time, so the four lists keep at most 12 country requests in flight however many countries are ticked.
If a separate country lookup fails, the app keeps paging within the same limit instead of stopping at 40 unchecked titles.
A list where a request that decides its titles failed, a page of the list or a hidden country's lookup, still shows what it read, and is read again on the next visit rather than kept for 6 hours.
When the app's language isn't English, a page with an overview TMDb hasn't translated is asked for again in English to fill it in; that second request is best effort, so if it fails the page is used as translated and the list still counts as read.
When a hidden country's lookup, or Japan's for Hide anime, fails, the films it would have tagged can't be told apart from the rest, so they stay in the list unless their original language marks the country.
Trending then shows films from a country the viewer chose to hide, without saying the check failed, until the next visit reads the lists again.
The store records that the exclusion went unchecked (`CalendarStore.trendingExclusionsUnchecked`), but nothing shows it yet.
TMDb has no way to exclude a country or language, so the relay accepts no `without_` parameters.

## TVmaze

Only `GET /tvmaze/<path>` for these TVmaze paths, each with only this query:

| Path | Query | Used for | Cached for |
| --- | --- | --- | --- |
| `lookup/shows` | exactly one of `thetvdb={id}` or `imdb=tt…` | The TVmaze show for a series | 7 days |
| `shows/{id}/seasons` | none | The show's seasons with their dates, so the app reads only the ones that overlap the Calendar | 6 hours |
| `seasons/{id}/episodes` | none | A season's episodes with UTC air times. A long daily show's whole episode list runs to several megabytes, so the app never asks for it | 6 hours |

TVmaze answers a lookup with a redirect to the show.
The relay never follows it: it answers `{"id": N}` from the redirect's `Location`, and only when that points at `api.tvmaze.com/shows/{id}`.
Anything else under `/tvmaze/` gets `404`, and the same `400`, `405`, `429` and `502` rules apply as for TMDb.
Requests carry Vivid's own `User-Agent` and no token.
TVmaze allows about 20 calls every 10 seconds per address, and every device shares the relay's, so the app reads three series at a time, keeps each show's TVmaze ID on the device and uses TMDb's date when TVmaze is busy.
The relay doesn't cache a `404`, so the app also remembers each show TVmaze has no match for, for 3 days, rather than asking again on every refresh.
TVmaze's data is CC BY-SA 4.0; the app credits it under the Calendar and in Acknowledgements.

## Privacy

The client's address is used only as the rate-limit key.
It isn't stored, logged or sent to TMDb.
Workers observability is off, so request details aren't retained.
TMDb answers are cached by Cloudflare for up to a day (the weekly trending blocks for six hours) and TVmaze answers for the times in the [TVmaze](#tvmaze) table, keyed only by the path and query.
TMDb's terms allow caching for up to six months.

The relay sees which TMDb, TVDB or IMDb IDs are looked up, which Studios & Networks lists are read, which TVmaze shows the Calendar asks for, the genre IDs and country codes a Trending filter asks for, and Vivid's language when it isn't English (for example `fr-FR`).
TVmaze never receives the client's address.
Libraries, watch history, account details and media-server addresses never reach it: Studios & Networks matches TMDb's lists with the library on the device.
The in-app Privacy Policy and the [website privacy policy](../website/public/privacy.html) describe this for users.

> [!IMPORTANT]
> The relay must be deployed, with the token set, and the privacy policy must be live, before an app build that uses the relay ships.
> Without the relay, TMDb features in that build show nothing.
> The same goes for a change to what the relay accepts: deploy the new `worker.mjs` before a build that sends the new requests ships.
> The Trending filter's `with_genres` and `with_origin_country` are such a change: a relay deployed before them answers those requests `400`, and filtered Trending lists fail to load.

## Setup

Run these from `tmdb-relay/` with Wrangler logged in to the account that holds vividapp.co.

1. Store Vivid's TMDb **API Read Access Token** (from the Vivid TMDb account's [API settings](https://www.themoviedb.org/settings/api)) as a secret.
   Wrangler asks for the value; paste it there, never into a file or chat:
   ```sh
   npx wrangler secret put TMDB_READ_TOKEN
   ```
2. Deploy.
   This also creates the `tmdb.vividapp.co` custom domain.
   The Cache API only works on a custom domain, so `workers_dev` stays off:
   ```sh
   npx wrangler deploy
   ```
3. Check a lookup, a cache hit and a refusal.
   The second request should be quicker, and none of the output should contain the token:
   ```sh
   curl -sS -o /dev/null -w '%{http_code} %{time_total}\n' https://tmdb.vividapp.co/3/movie/603
   curl -sS -o /dev/null -w '%{http_code} %{time_total}\n' https://tmdb.vividapp.co/3/movie/603
   curl -sS -o /dev/null -w '%{http_code}\n' https://tmdb.vividapp.co/3/search/movie?query=matrix
   ```
   Expect `200`, `200` and `404`.

To change the token, run `npx wrangler secret put TMDB_READ_TOKEN` again with the new value.
The app needs no update.

### Plan limits

The Workers free plan allows 100,000 requests a day, resetting at midnight UTC.
Past that, Cloudflare answers `1027` errors until the reset, and TMDb features show nothing.
Each device's Studios & Networks refresh uses about 600 requests a day, plus a few for each movie or series page opened, so the free plan suits about 160 active devices a day.
Workers Paid includes 10 million requests a month.

## Tests

Run the tests from the repository root.
They use Node's built-in test runner and need no installed packages; the repository's `engines` field asks for Node 26.13 or later:

```sh
npm run test:relay
```

That runs the diagnostics relay's tests too.
The PR checks workflow runs them on every pull request that changes `tmdb-relay/`, and its Docs check fails one that changes the relay, apart from its tests, unless it also updates this guide (and, when `worker.mjs` changes, the privacy policy and the in-app privacy text that follows it), or blurbery adds the `docs-not-needed` label.
No workflow deploys the relay, so run them by hand again before each `npx wrangler deploy`.
They cover every accepted path, refused paths and methods, the TVmaze routes (including the lookup redirect and its one-ID rule), query checks (including the date filters, the Trending filter's genre and country checks and page limits), query order sharing one cache entry, rate limiting, that nothing from the client is forwarded and the token never comes back, TMDb's error answers, an unreachable TMDb, a missing token and oversized answers.
`npx wrangler deploy --dry-run` checks the configuration without deploying.

The app side is covered by `TMDbRelayTests` in `iosApp/Tests/`: every request goes to the relay with no credential, and every failure is reported as temporary.
`scripts/ci/check-tmdb-client.sh` runs the app's TMDb store, the collection row and library similarity on macOS against a simulated relay: no credential on any request, old personal keys deleted at sign-in, `language` only on the paths above, trailers, ratings, collections, the Studios & Networks reads, and a trailer lookup dropped when the profile changes while it runs.
No workflow runs it, so run it by hand after changing `TVTMDbStore.swift`.
