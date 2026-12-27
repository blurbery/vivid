// Run after `node build.mjs`: node --test worker.test.mjs
import test from 'node:test';
import assert from 'node:assert/strict';
import worker from './.build/worker.mjs';

const dune = {title: 'Dune: Part Two', release_date: '2024-02-27', adult: false, backdrop_path: '/plain.jpg'};
const art = {backdrops: [
  {iso_639_1: 'en', width: 1920, vote_average: 3, vote_count: 1, file_path: '/low.jpg'},
  {iso_639_1: 'en', width: 1920, vote_average: 5, vote_count: 1, file_path: '/art.jpg'},
  {iso_639_1: 'fr', width: 1920, vote_average: 9, vote_count: 1, file_path: '/fr.jpg'},
]};
const relay = answers => {
  const asked = [];
  return {asked, TMDB: {fetch: async url => {
    const path = String(url).split('/3/')[1];
    asked.push(path);
    const answer = answers[path];
    return answer ? Response.json(answer) : new Response('', {status: 502});
  }}};
};
const get = (path, env = relay({}), init) => worker.fetch(new Request(`https://vividapp.co${path}`, init), env);
const images = id => `${id}/images?include_image_language=en`;

test('the association file names the app and only shared titles', async () => {
  const response = await get('/.well-known/apple-app-site-association');
  assert.equal(response.status, 200);
  assert.equal(response.headers.get('content-type'), 'application/json');
  assert.deepEqual((await response.json()).applinks.details, [
    {appIDs: ['A365T88Z9Q.com.blurbery.vivid'], components: [{'/': '/title/*'}]},
  ]);
});

test('a shared title carries its name, artwork and link', async () => {
  const response = await get('/title/movie/tmdb-693134', relay({'movie/693134': dune, [images('movie/693134')]: art}));
  const html = await response.text();
  assert.equal(response.status, 200);
  assert.match(html, /og:title" content="Dune: Part Two \(2024\)"/);
  assert.match(html, /og:image" content="https:\/\/image\.tmdb\.org\/t\/p\/w1280\/art\.jpg"/);
  assert.match(html, /href="vivid:\/\/title\/movie\/tmdb-693134"/);
  assert.match(html, /not endorsed, certified/);
  assert.match(response.headers.get('content-security-policy'), /img-src 'self' https:\/\/image\.tmdb\.org;/);
  assert.doesNotMatch(html, /\{\{|<!--\/?art-->/);
});

test('an IMDb link and a series without titled artwork', async () => {
  const env = relay({
    'find/tt0903747?external_source=imdb_id': {movie_results: [{id: 1}], tv_results: [{id: 1396}]},
    'tv/1396': {name: 'Breaking Bad', first_air_date: '2008-01-20', adult: false, backdrop_path: '/plain.jpg'},
  });
  const html = await (await get('/title/series/imdb-tt0903747', env)).text();
  assert.match(html, /og:title" content="Breaking Bad \(2008\)"/);
  assert.match(html, /w1280\/plain\.jpg/);
});

test('without an answer, or for an adult title, the page names nothing', async () => {
  for (const env of [relay({}), relay({'movie/5': {...dune, adult: true}}), relay({'movie/5': {title: 'No flag'}})]) {
    const response = await get('/title/movie/tmdb-5', env);
    const html = await response.text();
    assert.equal(response.status, 200);
    assert.equal(response.headers.get('cache-control'), 'no-store');
    assert.match(html, /<h1>Shared from Vivid<\/h1>/);
    assert.match(html, /href="vivid:\/\/title\/movie\/tmdb-5"/);
    assert.doesNotMatch(html, /image\.tmdb\.org|TMDB APIs|\{\{/);
  }
});

test('what TMDb sends is only text', async () => {
  const nasty = {...dune, title: '"><script>alert(1)</script>$&{{title}}', backdrop_path: '/x.jpg"><script>'};
  const html = await (await get('/title/movie/tmdb-5', relay({'movie/5': nasty}))).text();
  // The page has no script of its own, in any case or shape.
  assert.ok(!html.toLowerCase().includes('<script'));
  assert.ok(html.includes('&lt;script&gt;alert(1)&lt;/script&gt;$&amp;{{title}}'));
  assert.doesNotMatch(html, /image\.tmdb\.org/);
});

test('anything but a well-formed title is not found, and never looked up', async () => {
  const env = relay({});
  for (const path of ['/title', '/title.html', '/title/movie/603', '/title/person/tmdb-3', '/title/movie/tmdb-603/x',
    '/title/movie/tmdb-0', '/title/movie/tmdb-6%22', '/title/movie/imdb-603']) {
    assert.equal((await get(path, env)).status, 404, path);
  }
  assert.deepEqual(env.asked, []);
});

test('the other pages are as they were', async () => {
  for (const path of ['/', '/support', '/privacy', '/source?commit=x']) {
    const response = await get(path);
    assert.equal(response.status, 200, path);
    assert.match(response.headers.get('content-security-policy'), /img-src 'self';/);
  }
});
