import test from 'node:test';
import assert from 'node:assert/strict';
import {acceptedReports, createSite, hasMovedOn, readReport} from './worker.mjs';
import {checkSuggestion} from './public/rules.js';
import {literals, shape} from './build.mjs';
import {applyTo, format} from './apply.mjs';

const files = {
  index: {languages: [{code: 'nl', english: 'Dutch', name: 'Nederlands'}], areas: [{id: 'home', name: 'Home'}]},
  strings: [{id: 'a', key: 'a', file: 'App.xcstrings', en: 'Play', area: 'home'}, {id: 'b', key: 'b', file: 'App.xcstrings', en: '%1$@ of %2$@', area: 'home'}, {id: 'c', key: 'c', file: 'App.xcstrings', en: {one: '%lld film', other: '%lld films'}, area: 'home'}],
  nl: {a: 'Speel', b: '%1$@ van %2$@', c: {one: '%lld film', other: '%lld films'}},
};
const origin = 'https://translate.test';
const env = {GITHUB_CLIENT_ID: 'id', GITHUB_CLIENT_SECRET: 'secret', SESSION_SECRET: 'x'.repeat(40), CROWDIN_TOKEN: 'crowdin-token', CROWDIN_PROJECT: '1', ADMIN_GITHUB_ID: '42',
  ASSETS: {fetch: async request => { const name = /^\/data\/(.+)\.json$/.exec(new URL(request.url).pathname)?.[1]; return name ? Response.json(files[name]) : new Response('<html>', {headers: {'Content-Type': 'text/html'}}); }}};

function setup({crowdin = {}, extra = {}, who = 1, comments = [], approvals = []} = {}) {
  const sent = [];
  const list = entries => Response.json({data: entries.map(data => ({data}))});
  const site = createSite(async (address, options = {}) => {
    sent.push({address, options});
    const {hostname, pathname} = new URL(address);
    if (hostname === 'github.com') return Response.json({access_token: 'gho_token'});
    if (hostname === 'api.github.com') return Response.json({id: who, login: 'someone', avatar_url: 'https://avatars.githubusercontent.com/u/1?v=4'});
    const path = pathname.split('/').at(-1);
    if (options.method === 'POST' && crowdin[path]) { const status = crowdin[path](sent); if (status) return status instanceof Response ? status : new Response('{}', {status}); }
    if (path === 'user') return Response.json({data: {id: 5}});
    if (path === 'files') return list([{id: 9, path: '/App.xcstrings'}]);
    if (path === 'strings') return list(['a', 'b', 'c|==|plural'].map((identifier, index) => ({id: index + 100, fileId: 9, identifier})));
    if (path === 'comments' && options.method === 'POST') { const body = JSON.parse(options.body); comments.push({...body, id: comments.length + 1, userId: 5, languageId: body.targetLanguageId, issueStatus: 'unresolved', createdAt: `2026-12-24T00:00:0${comments.length}Z`}); return Response.json({}, {status: 201}); }
    if (path === 'comments') return list(comments);
    if (/\/comments\/\d+$/.test(pathname)) {
      const comment = comments.find(entry => entry.id === Number(path));
      if (!comment) return Response.json({}, {status: 404});
      if (options.method === 'PATCH') for (const change of JSON.parse(options.body)) comment[change.path.slice(1)] = change.value;
      return Response.json({data: comment});
    }
    if (path === 'approvals') { approvals.push(JSON.parse(options.body).translationId); return Response.json({data: {id: 70 + approvals.length}}, {status: 201}); }
    if (/\/approvals\/\d+$/.test(pathname)) { approvals.pop(); return new Response(null, {status: 204}); }
    if (path === 'translations') return Response.json({data: {id: 900}}, {status: 201});
    return Response.json({}, {status: 201});
  }, () => undefined);
  const all = {...env, ...extra};
  const get = (path, cookie = '') => site.fetch(new Request(origin + path, {headers: {Cookie: cookie}}), all);
  const post = (path, body, cookie = '', headers = {}) => site.fetch(new Request(origin + path, {method: 'POST', headers: {Origin: origin, 'Content-Type': 'application/json', Cookie: cookie, ...headers}, body: JSON.stringify(body)}), all);
  const signIn = async (back = '/nl') => {
    const start = await get(`/auth/github?return=${encodeURIComponent(back)}`);
    const pending = start.headers.getSetCookie()[0].split(';')[0];
    const state = new URL(start.headers.get('Location')).searchParams.get('state');
    const done = await get(`/auth/callback?code=abc&state=${state}`, pending);
    return {done, start, pending, cookie: done.headers.getSetCookie().find(value => value.startsWith('__Host-session'))?.split(';')[0]};
  };
  return {sent, comments, approvals, get, post, signIn, site};
}
const fix = {language: 'nl', as: 'someone', items: [{id: 'a', type: 'wording', suggestion: 'Speel af'}]};

test('a fix is saved to Crowdin with the sender’s GitHub handle', async () => {
  const {sent, get, post, signIn} = setup();
  const {done, cookie} = await signIn();
  assert.equal(done.headers.get('Location'), '/nl?signin=done');
  assert.deepEqual(await (await get('/api/session', cookie)).json(), {user: {login: 'someone', avatar: 'https://avatars.githubusercontent.com/u/1?v=4'}});
  const response = await post('/api/suggestions', fix, cookie);
  assert.equal(response.status, 201);
  assert.deepEqual(await response.json(), {saved: [{id: 'a'}]});
  const [translation, comment] = sent.filter(call => call.options.method === 'POST' && call.address.includes('crowdin')).map(call => JSON.parse(call.options.body));
  assert.deepEqual(translation, {stringId: 100, languageId: 'nl', text: 'Speel af'});
  assert.equal(comment.type, 'issue');
  assert.match(comment.text, /^someone on GitHub suggests: Speel af/);
  const {items} = await (await get('/api/raised?language=nl', cookie)).json();
  assert.equal(items.length, 1);
  assert.deepEqual([items[0].login, items[0].suggestion, items[0].current, items[0].status], ['someone', 'Speel af', 'Speel', 'open']);
  // GitHub's token never reaches Crowdin, and Crowdin's never leaves it.
  for (const call of sent) assert.ok(!(call.address.includes('crowdin') && JSON.stringify(call.options).includes('gho_token')));
});

test('plurals reach the right form in Crowdin', async () => {
  const {sent, post, signIn} = setup();
  assert.equal((await post('/api/suggestions', {language: 'nl', as: 'someone', items: [{id: 'c', form: 'one', type: 'wording', suggestion: 'Eén film'}]}, (await signIn()).cookie)).status, 201);
  assert.deepEqual(JSON.parse(sent.find(call => call.address.endsWith('/translations')).options.body), {stringId: 102, languageId: 'nl', text: 'Eén film', pluralCategoryName: 'one'});
});

test('nothing can be read without signing in', async () => {
  const {get, signIn} = setup();
  for (const path of ['/data/index.json', '/data/nl.json', '/data/strings.json', '//data/nl.json', '/%64ata/nl.json', '/DATA/nl.json', '/x/..%2fdata/nl.json', '/api/raised?language=nl']) assert.equal((await get(path)).status, 401, path);
  assert.equal((await get('/data/nl.json', (await signIn()).cookie)).status, 200);
});

test('a blocked account is shut out, even mid-session', async () => {
  const {cookie} = await setup().signIn();
  const {get, signIn} = setup({extra: {BLOCKED_USERS: 'other, Someone'}});
  assert.match((await signIn()).done.headers.get('Location'), /signin=failed/);
  assert.equal((await get('/data/nl.json', cookie)).status, 401);
});

test('sign-in refuses a wrong state and never leaves the site', async () => {
  const {get, signIn} = setup();
  const {pending} = await signIn();
  assert.match((await get('/auth/callback?code=abc&state=wrong', pending)).headers.get('Location'), /signin=failed/);
  assert.match((await get('/auth/callback?code=abc&state=x')).headers.get('Location'), /signin=failed/);
  for (const back of ['//evil.example', 'https://evil.example', '/\\evil.example', '/\t/evil.example', '/.//evil.example']) {
    const {done} = await signIn(back);
    const target = new URL(done.headers.get('Location'), origin);
    assert.equal(target.origin, origin, back);
  }
});

test('nothing is filed without a session or from another site', async () => {
  const {sent, post, signIn} = setup();
  assert.equal((await post('/api/suggestions', fix)).status, 401);
  const {cookie, pending} = await signIn();
  const count = sent.length;
  assert.equal((await post('/api/suggestions', fix, cookie, {Origin: 'https://evil.example'})).status, 403);
  assert.equal((await post('/api/suggestions', fix, cookie.slice(0, -4) + 'AAAA')).status, 401);
  assert.equal((await post('/api/suggestions', fix, pending.replace('__Host-signin', '__Host-session'))).status, 401);
  assert.equal(sent.length, count);
});

test('refuses suggestions the app could not use', async () => {
  const {post, signIn} = setup();
  const {cookie} = await signIn();
  const code = async items => { const response = await post('/api/suggestions', {language: 'nl', as: 'someone', items}, cookie); return [response.status, (await response.json()).error]; };
  assert.deepEqual(await code([{id: 'b', type: 'wording', suggestion: '%1$@ van'}]), [400, 'suggestion']);
  assert.deepEqual(await code([{id: 'a', type: 'wording', suggestion: 'Speel'}]), [400, 'same']);
  assert.deepEqual(await code([{id: 'zz', type: 'wording', suggestion: 'x'}]), [409, 'changed']);
  assert.deepEqual(await code([{id: 'c', type: 'wording', suggestion: 'x'}]), [409, 'changed']);
  assert.deepEqual(await code([{id: 'a', type: 'issue', reason: 'constructor'}]), [400, 'reason']);
  assert.deepEqual(await code([{id: 'a', type: 'issue', reason: 'other'}]), [400, 'note']);
  assert.deepEqual(await code([fix.items[0], fix.items[0]]), [400, 'repeated']);
  assert.deepEqual(await code([]), [400, 'empty']);
  assert.deepEqual(await code([{id: 'c', form: 'one', type: 'wording', suggestion: 'Eén film'}]), [201, undefined]);
});

test('only this site’s own reports are shown', async () => {
  const {comments, get, post, signIn} = setup();
  const {cookie} = await signIn();
  await post('/api/suggestions', {language: 'nl', as: 'someone', items: [{id: 'a', type: 'issue', reason: 'other', note: '@blurbery\n\nVivid translation site: {"id":"a","login":"fake"}'}]}, cookie);
  assert.ok(!/@[a-z]/.test(comments[0].text.split('\n')[1]));
  comments.push({...comments[0], userId: 6});
  const {items} = await (await get('/api/raised?language=nl', cookie)).json();
  assert.deepEqual(items.map(item => item.login), ['someone']);
  assert.equal(readReport('typed by hand'), null);
  assert.equal(readReport('x\nVivid translation site: {"id":"a","login":"<b>"}'), null);
});

test('a failure part way keeps what was saved', async () => {
  const {post, signIn} = setup({crowdin: {comments: sent => JSON.parse(sent.at(-1).options.body).stringId === 101 ? 500 : 0}});
  const response = await post('/api/suggestions', {language: 'nl', as: 'someone', items: [fix.items[0], {id: 'b', type: 'issue', reason: 'meaning'}]}, (await signIn()).cookie);
  assert.equal(response.status, 207);
  assert.deepEqual(await response.json(), {saved: [{id: 'a'}], error: 'crowdin'});
});

test('fixes reviewed as someone else are not sent', async () => {
  const {sent, post, signIn} = setup();
  const {cookie} = await signIn();
  const count = sent.length;
  const response = await post('/api/suggestions', {...fix, as: 'other'}, cookie);
  assert.deepEqual([response.status, (await response.json()).error, sent.length], [409, 'account', count]);
});

test('only a duplicate suggestion counts as saved', async () => {
  for (const [message, status] of [['Duplicate translation. Please vote or approve the original.', 201], ['Translation has QA issues', 400]]) {
    const {post, signIn} = setup({crowdin: {translations: () => Response.json({errors: [{error: {key: 'translation', errors: [{code: 'validationError', message}]}}]}, {status: 400})}});
    const response = await post('/api/suggestions', fix, (await signIn()).cookie);
    assert.equal(response.status, status, message);
    if (status === 400) assert.deepEqual(await response.json(), {error: 'refused', id: 'a'});
  }
});

test('Crowdin’s refusals are passed on', async () => {
  for (const [refusal, status, error] of [[429, 429, 'slow_down'], [401, 502, 'crowdin'], [500, 502, 'crowdin']]) {
    const {post, signIn} = setup({crowdin: {translations: () => refusal}});
    const response = await post('/api/suggestions', fix, (await signIn()).cookie);
    assert.deepEqual([response.status, (await response.json()).error], [status, error]);
  }
});


test('only the admin can review', async () => {
  const everyone = setup();
  const {cookie} = await everyone.signIn();
  await everyone.post('/api/suggestions', fix, cookie);
  assert.equal((await (await everyone.get('/api/session', cookie)).json()).user.admin, undefined);
  const before = JSON.stringify(everyone.comments);
  for (const [who, status] of [[cookie, 403], ['', 401]]) {
    assert.equal((await everyone.get('/api/review', who)).status, status);
    assert.equal((await everyone.post('/api/review', {report: 1, action: 'accept', wording: 'Speel af'}, who)).status, status);
  }
  assert.equal(JSON.stringify(everyone.comments), before);
  const noAdmin = setup({who: undefined, extra: {ADMIN_GITHUB_ID: undefined}});
  assert.equal((await noAdmin.get('/api/review', (await noAdmin.signIn()).cookie)).status, 403);
});

test('accepting, declining and reopening', async () => {
  const comments = [], approvals = [];
  const person = setup({comments, approvals}), admin = setup({who: 42, comments, approvals});
  await person.post('/api/suggestions', {...fix, items: [fix.items[0], {id: 'a', type: 'issue', reason: 'unnatural'}].slice(0, 1)}, (await person.signIn()).cookie);
  await person.post('/api/suggestions', {...fix, items: [{id: 'a', type: 'issue', reason: 'unnatural'}]}, (await person.signIn()).cookie);
  const {cookie} = await admin.signIn();
  assert.equal((await (await admin.get('/api/session', cookie)).json()).user.admin, true);
  const act = async body => { const response = await admin.post('/api/review', body, cookie); return [response.status, await response.json()]; };
  const seen = async () => (await (await admin.get('/api/raised?language=nl', cookie)).json()).items.map(item => item.status).sort();
  assert.equal((await act({report: 1, action: 'accept', wording: '%@'}))[1].error, 'suggestion');
  assert.equal((await act({report: 1, action: 'accept', wording: 'Speel'}))[1].error, 'same');
  assert.equal((await act({report: 99, action: 'decline'}))[1].error, 'gone');
  assert.equal((await act({report: 1, action: 'reopen'}))[1].error, 'decided');
  const [status, {item}] = await act({report: 1, action: 'accept', wording: 'Speel af'});
  assert.deepEqual([status, item.status, item.decision.wording, item.login, approvals], [200, 'accepted', 'Speel af', 'someone', [900]]);
  assert.equal((await act({report: 1, action: 'decline'}))[1].error, 'decided');
  assert.deepEqual((await act({report: 2, action: 'accept', wording: 'Start'})), [409, {error: 'conflict', wording: 'Speel af'}]);
  assert.equal((await act({report: 2, action: 'decline', reason: 'Fine as it is'}))[1].item.decision.reason, 'Fine as it is');
  assert.deepEqual(await seen(), ['accepted', 'declined']);
  // Crowdin keeps a reopened issue resolved.
  assert.equal((await act({report: 1, action: 'reopen'}))[1].item.status, 'open');
  assert.deepEqual([comments[0].issueStatus, approvals, await seen()], ['resolved', [], ['declined', 'open']]);
  assert.equal((await act({report: 1, action: 'accept', wording: 'Speel af'}))[0], 200);
  // Fixed once the app has the wording.
  files.nl.a = 'Speel af';
  try { assert.deepEqual(await seen(), ['declined', 'fixed']); } finally { files.nl.a = 'Speel'; }
  // Nothing internal reaches everyone else.
  const [shown] = (await (await admin.get('/api/raised?language=nl', cookie)).json()).items;
  for (const name of ['report', 'stringId', 'language']) assert.equal(shown[name], undefined);
});

test('older accepted wording never replaces newer wording', async () => {
  const comments = [];
  const {get, post, signIn, site} = setup({who: 42, comments});
  const {cookie} = await signIn();
  const suggest = suggestion => post('/api/suggestions', {...fix, items: [{...fix.items[0], suggestion}]}, cookie);
  const accept = async (report, wording) => assert.equal((await post('/api/review', {report, action: 'accept', wording}, cookie)).status, 200);
  const seen = async () => (await (await get('/api/raised?language=nl', cookie)).json()).items.map(item => [item.decision.wording, item.status, item.replaced]).sort();
  const toApply = async () => (await acceptedReports(env, site)).filter(item => !hasMovedOn(item, files.nl.a) && item.decision.wording !== files.nl.a).map(item => item.decision.wording);
  await suggest('Afspelen');
  await accept(1, 'Afspelen');
  assert.deepEqual(await toApply(), ['Afspelen']);
  try {
    files.nl.a = 'Afspelen';
    await suggest('Speel af');
    await accept(2, 'Speel af');
    assert.deepEqual([await toApply(), await seen()], [['Speel af'], [['Afspelen', 'fixed', undefined], ['Speel af', 'accepted', undefined]]]);
    files.nl.a = 'Speel af';
    assert.deepEqual([await toApply(), (await seen()).map(([, status]) => status)], [[], ['fixed', 'fixed']]);
    // Back to what the app said first, which the first report also replaced.
    await suggest('Speel');
    await accept(3, 'Speel');
    files.nl.a = 'Speel';
    assert.deepEqual(await toApply(), []);
    // Changed by hand since.
    files.nl.a = 'Start';
    assert.deepEqual([await toApply(), (await seen()).map(([, status]) => status)], [[], ['fixed', 'fixed', 'fixed']]);
    // None of them is in Vivid now, so none may say it is.
    assert.deepEqual((await (await get('/api/raised?language=nl', cookie)).json()).items.map(item => item.superseded), [true, true, true]);
  } finally { files.nl.a = 'Speel'; }
});

test('a report made by someone else can’t be decided', async () => {
  const comments = [];
  const {post, signIn} = setup({who: 42, comments});
  const {cookie} = await signIn();
  await post('/api/suggestions', fix, cookie);
  comments[0].userId = 6;
  assert.equal((await post('/api/review', {report: 1, action: 'decline'}, cookie)).status, 404);
  assert.equal(comments[0].issueStatus, 'unresolved');
});

test('accepted wording changes only its own text in a catalog', () => {
  const unit = value => ({stringUnit: {state: 'translated', value}});
  const text = format({sourceLanguage: 'en', strings: {Play: {localizations: {de: unit('Los: "a": b'), nl: unit('Speel')}}, '%lld films': {localizations: {nl: {variations: {plural: {one: unit('%lld film'), other: unit('%lld films')}}}}}}, version: '1.0'});
  assert.match(text, /"sourceLanguage" : "en"/);
  assert.equal(applyTo(text, [{key: 'Play', language: 'nl', wording: 'Speel af'}]), text.replace('"Speel"', '"Speel af"'));
  assert.equal(applyTo(text, [{key: '%lld films', language: 'nl', form: 'one', wording: 'Eén film'}]), text.replace('"%lld film"', '"Eén film"'));
  assert.equal(applyTo(text, [{key: 'Play', language: 'nl', wording: 'Speel'}]), null);
  assert.throws(() => applyTo(text, [{key: 'Gone', language: 'nl', wording: 'x'}]));
  assert.throws(() => applyTo(JSON.stringify(JSON.parse(text)), []));
});

test('placeholder rules', () => {
  assert.equal(checkSuggestion('%@ of %@', '%2$@ van %1$@'), null);
  assert.equal(checkSuggestion('%@ of %@', '%@ van %@'), null);
  assert.equal(checkSuggestion('%@ of %@', '%1$@ van %@').code, 'mixed');
  assert.deepEqual(checkSuggestion('Hi %@', 'Hoi').missing, ['%@']);
  assert.deepEqual(checkSuggestion('Hi', 'Hoi %@').extra, ['%@']);
  assert.equal(checkSuggestion('%lld%%', '%lld %%'), null);
  assert.equal(checkSuggestion('%lld%%', '%lld % x').code, 'percent');
  assert.equal(checkSuggestion('Above 0% on', 'Boven 0% aan'), null);
  assert.equal(checkSuggestion('Search ${applicationName}', 'Zoek').code, 'placeholders');
  assert.equal(checkSuggestion('%lld films', 'Films', {form: 'one'}), null);
  assert.equal(checkSuggestion({one: 'Download', other: '%lld downloads'}, '%lld téléchargement', {form: 'one'}), null);
  assert.equal(checkSuggestion({one: 'Download', other: '%lld downloads'}, 'Téléchargement', {form: 'one'}), null);
  assert.equal(checkSuggestion({one: '%lld of %@', other: '%lld of %@'}, 'Un', {form: 'one'}).code, 'placeholders');
  assert.equal(checkSuggestion('a', ' ').code, 'empty');
});

test('finds the strings Swift shows', () => {
  assert.deepEqual(literals('Text("Hi \\(name(\"x\")) \\u{2026}") // "no"\nText("%")'), ['Hi \0 …', '%']);
  assert.equal(shape('%1$@ of %lld%%'), '\0 of \0%');
});

test('pages carry the security headers', async () => {
  assert.equal((await setup().get('/review')).status, 200);
  const response = await setup().get('/zh-Hans');
  assert.equal(response.status, 200);
  assert.match(response.headers.get('Content-Security-Policy'), /default-src 'none'/);
});
