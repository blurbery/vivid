// The translation site. People sign in with GitHub to read Vivid's
// translations and suggest fixes, which are saved to Vivid's Crowdin project.
// There is no database here.
//
// GET  /api/session                {user: {login, avatar} | null}
// GET  /auth/github?return=/       starts GitHub sign-in
// GET  /auth/callback              finishes it
// POST /api/sign-out
// POST /api/suggestions            {language, as, items}  201 or 207 {saved}
// GET  /api/raised?language=nl     {items}
//
// GitHub is asked only who someone is. Its token is dropped straight after,
// and the encrypted, HttpOnly session cookie holds a handle and a picture
// address. Crowdin is reached with the project's own CROWDIN_TOKEN, which
// never leaves the Worker, so each fix is saved with the handle of whoever
// sent it.
import {checkSuggestion, limits} from './public/rules.js';

const crowdin = 'https://api.crowdin.com/api/v2';
const sessionSeconds = 7 * 24 * 60 * 60;
const signInSeconds = 10 * 60;
const bodyBytes = 256 * 1024;
export const reasons = Object.freeze({
  meaning: 'Wrong meaning',
  unnatural: 'Sounds unnatural',
  grammar: 'Spelling or grammar',
  length: 'Too long or cut off',
  english: 'Should stay in English',
  other: 'Something else',
});

const security = Object.freeze({
  'Content-Security-Policy': "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self' https://avatars.githubusercontent.com; font-src 'self'; connect-src 'self'; base-uri 'none'; object-src 'none'; frame-ancestors 'none'; form-action 'none'",
  'Strict-Transport-Security': 'max-age=31536000',
  'X-Content-Type-Options': 'nosniff',
  'X-Frame-Options': 'DENY',
  'Referrer-Policy': 'strict-origin-when-cross-origin',
  'Permissions-Policy': 'camera=(), microphone=(), geolocation=(), payment=(), usb=()',
});

class Refused extends Error {
  constructor(status, code, detail = {}) { super(code); Object.assign(this, {status, code, detail}); }
}

const encoder = new TextEncoder();
const decoder = new TextDecoder();
const toBase64 = bytes => btoa(String.fromCharCode(...bytes)).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
const fromBase64 = text => Uint8Array.from(atob(text.replace(/-/g, '+').replace(/_/g, '/')), character => character.charCodeAt(0));
const randomText = () => toBase64(crypto.getRandomValues(new Uint8Array(24)));

async function cookieKey(env) {
  if (!env.SESSION_SECRET || env.SESSION_SECRET.length < 32) throw new Refused(503, 'sign_in_unavailable');
  return crypto.subtle.importKey('raw', await crypto.subtle.digest('SHA-256', encoder.encode(env.SESSION_SECRET)), 'AES-GCM', false, ['encrypt', 'decrypt']);
}
// The cookie's name is authenticated with it, so one can't stand in for the other.
async function seal(env, name, value, seconds) {
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const body = encoder.encode(JSON.stringify({...value, expires: Date.now() + seconds * 1000}));
  const sealed = new Uint8Array(await crypto.subtle.encrypt({name: 'AES-GCM', iv, additionalData: encoder.encode(name)}, await cookieKey(env), body));
  return `${toBase64(iv)}.${toBase64(sealed)}`;
}
async function unseal(env, name, request) {
  const text = request.headers.get('Cookie')?.split(/;\s*/).find(pair => pair.startsWith(`${name}=`))?.slice(name.length + 1);
  if (!text) return null;
  const key = await cookieKey(env);
  try {
    const [iv, sealed] = text.split('.').map(fromBase64);
    const value = JSON.parse(decoder.decode(await crypto.subtle.decrypt({name: 'AES-GCM', iv, additionalData: encoder.encode(name)}, key, sealed)));
    return value.expires > Date.now() ? value : null;
  } catch { return null; }
}
const sessionCookie = '__Host-session';
const signInCookie = '__Host-signin';
const setCookie = (name, value, seconds) => `${name}=${value}; Path=/; Max-Age=${seconds}; HttpOnly; Secure; SameSite=Lax`;

const json = (status, body, cookies = []) => {
  const headers = new Headers({...security, 'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': 'no-store'});
  for (const cookie of cookies) headers.append('Set-Cookie', cookie);
  return new Response(JSON.stringify(body), {status, headers});
};
const redirect = (location, cookies = []) => {
  const headers = new Headers({...security, Location: location, 'Cache-Control': 'no-store'});
  for (const cookie of cookies) headers.append('Set-Cookie', cookie);
  return new Response(null, {status: 302, headers});
};

// Only a path on this site, never another one.
function returnPath(value) {
  if (!value || !value.startsWith('/') || value.length > 200) return '/';
  try {
    const url = new URL(value, 'https://here.invalid');
    return url.origin === 'https://here.invalid' && !url.pathname.startsWith('//') ? url.pathname + url.search + url.hash : '/';
  } catch { return '/'; }
}
const withQuery = (path, name, value) => {
  const url = new URL(path, 'https://here.invalid');
  url.searchParams.set(name, value);
  return url.pathname + url.search + url.hash;
};

const isObject = value => value !== null && typeof value === 'object' && !Array.isArray(value);
const hasForbidden = text => /[^\P{Cc}\n]/u.test(text) || /[\u202A-\u202E\u2066-\u2069]/u.test(text);
function optionalText(value, max, code) {
  if (value === undefined || value === null) return '';
  if (typeof value !== 'string') throw new Refused(400, code);
  const text = value.replace(/\r\n?/g, '\n').trim();
  if ([...text].length > max || hasForbidden(text)) throw new Refused(400, code);
  return text;
}

async function data(env, request, name) {
  const response = await env.ASSETS.fetch(new Request(new URL(`/data/${name}.json`, request.url)));
  if (!response.ok) throw new Refused(503, 'unavailable');
  return response.json();
}

async function readBody(request) {
  // Browsers send Origin with every POST, so a page elsewhere can't submit
  // with someone's cookie.
  if (request.headers.get('Origin') !== new URL(request.url).origin) throw new Refused(403, 'origin');
  if (!request.headers.get('Content-Type')?.startsWith('application/json')) throw new Refused(415, 'type');
  if (Number(request.headers.get('Content-Length')) > bodyBytes) throw new Refused(413, 'too_large');
  const bytes = await request.arrayBuffer();
  if (bytes.byteLength > bodyBytes) throw new Refused(413, 'too_large');
  try {
    const body = JSON.parse(decoder.decode(bytes));
    if (isObject(body)) return body;
  } catch { /* refused below */ }
  throw new Refused(400, 'invalid');
}

// What is saved beside each fix in Crowdin, and read back for Raised. The
// first line is for whoever checks it; the second holds the details.
const marker = 'Vivid translation site: ';
export function report(session, item) {
  const {id, form, type, current, suggestion, reason, note} = item;
  const summary = type === 'wording' ? `suggests: ${suggestion}` : `says: ${reasons[reason]}`;
  // An @ here would notify whoever has that name on Crowdin.
  const readable = `${session.login} on GitHub ${summary}${note ? `\n${note}` : ''}`.replaceAll('@', '@\u200B');
  return `${readable}\n\n${marker}${JSON.stringify({id, form, type, current, suggestion, reason, note: note || undefined, login: session.login, avatar: session.avatar})}`;
}
export function readReport(text) {
  const start = typeof text === 'string' ? text.lastIndexOf(`\n${marker}`) : -1;
  if (start < 0) return null;
  try {
    const value = JSON.parse(text.slice(start + marker.length + 1));
    return isObject(value) && typeof value.id === 'string' && isLogin(value.login) ? {...value, avatar: avatarAddress(value.avatar)} : null;
  } catch { return null; }
}
const isLogin = value => typeof value === 'string' && /^[A-Za-z0-9](?:[A-Za-z0-9-]{0,38})$/.test(value);
const avatarAddress = value => typeof value === 'string' && /^https:\/\/avatars\.githubusercontent\.com\/[\w/?=&.-]{1,120}$/.test(value) ? value : null;

async function readSuggestions(env, request, body) {
  const [index, strings] = await Promise.all([data(env, request, 'index'), data(env, request, 'strings')]);
  const language = index.languages.find(language => language.code === body.language);
  if (!language) throw new Refused(400, 'language');
  if (!Array.isArray(body.items) || !body.items.length) throw new Refused(400, 'empty');
  if (body.items.length > limits.items) throw new Refused(400, 'too_many');
  const translations = await data(env, request, language.code);
  const known = new Map(strings.map(string => [string.id, string]));
  const seen = new Set();
  const items = body.items.map(raw => {
    const string = isObject(raw) && typeof raw.id === 'string' ? known.get(raw.id) : undefined;
    // The text may have changed since the page was opened.
    if (!string) throw new Refused(409, 'changed', {id: isObject(raw) ? raw.id : undefined});
    const current = translations[string.id];
    const plural = isObject(current);
    const form = plural ? raw.form : undefined;
    if (plural ? typeof form !== 'string' || !Object.hasOwn(current, form) : raw.form !== undefined && raw.form !== null) throw new Refused(409, 'changed', {id: string.id});
    const slot = `${string.id}/${form ?? ''}`;
    if (seen.has(slot)) throw new Refused(400, 'repeated', {id: string.id});
    seen.add(slot);
    const english = isObject(string.en) ? string.en[form] ?? string.en.other : string.en;
    const item = {id: string.id, form, english, current: plural ? current[form] : current, type: raw.type, note: optionalText(raw.note, limits.note, 'note')};
    if (raw.type === 'wording') {
      if (typeof raw.suggestion !== 'string') throw new Refused(400, 'suggestion', {id: string.id});
      item.suggestion = raw.suggestion.replace(/\r\n?/g, '\n').trim();
      const problem = checkSuggestion(string.en, item.suggestion, {form});
      if (problem) throw new Refused(400, 'suggestion', {id: string.id, problem});
      if (item.suggestion === item.current) throw new Refused(400, 'same', {id: string.id});
    } else if (raw.type === 'issue') {
      if (!Object.hasOwn(reasons, raw.reason)) throw new Refused(400, 'reason', {id: string.id});
      if (raw.reason === 'other' && !item.note) throw new Refused(400, 'note', {id: string.id});
      item.reason = raw.reason;
    } else throw new Refused(400, 'invalid', {id: string.id});
    return item;
  });
  return {language, items: items.map(item => ({...item, source: known.get(item.id)}))};
}

// Crowdin's own codes, where they differ from the app's.
const crowdinLanguages = {es: 'es-ES', 'zh-Hans': 'zh-CN'};

// `fetcher` reaches GitHub and Crowdin, and `store` is a Workers cache.
// Tests and the local preview pass their own.
export function createSite(fetcher = (...input) => fetch(...input), store = () => globalThis.caches?.default) {
  async function askCrowdin(env, path, options = {}) {
    if (!env.CROWDIN_TOKEN || !env.CROWDIN_PROJECT) throw new Refused(503, 'unavailable');
    const response = await fetcher(`${crowdin}${path}`, {
      ...options,
      headers: {Accept: 'application/json', Authorization: `Bearer ${env.CROWDIN_TOKEN}`, ...(options.body ? {'Content-Type': 'application/json'} : {})},
      signal: AbortSignal.timeout(15000),
    });
    if (response.status === 429) throw new Refused(429, 'slow_down');
    return response;
  }
  async function readAll(env, path) {
    const found = [];
    for (let offset = 0; offset < 20000; offset += 500) {
      const response = await askCrowdin(env, `${path}${path.includes('?') ? '&' : '?'}limit=500&offset=${offset}`);
      if (!response.ok) throw new Refused(502, 'crowdin');
      const page = (await response.json()).data.map(entry => entry.data);
      found.push(...page);
      if (page.length < 500) break;
    }
    return found;
  }
  async function remembered(name, seconds, make) {
    const cache = store();
    const address = `https://cache.invalid/${name}`;
    const hit = await cache?.match(address);
    if (hit) return hit.json();
    const value = await make();
    await cache?.put(address, Response.json(value, {headers: {'Cache-Control': `max-age=${seconds}`}}));
    return value;
  }
  // Crowdin's number for each of the app's strings, by catalog and key. It
  // adds a tag to the keys of plurals.
  const stringNumbers = env => remembered(`strings-${env.CROWDIN_PROJECT}`, 3600, async () => {
    const project = `/projects/${env.CROWDIN_PROJECT}`;
    const paths = new Map((await readAll(env, `${project}/files`)).map(file => [file.id, file.path.replace(/^\//, '')]));
    return Object.fromEntries((await readAll(env, `${project}/strings`)).map(string => [`${paths.get(string.fileId)}\n${string.identifier?.replace(/\|==\|plural$/, '')}`, string.id]));
  });

  async function saveSuggestions(env, session, {language, items}) {
    if (env.RATE_LIMITER && !(await env.RATE_LIMITER.limit({key: session.login})).success) throw new Refused(429, 'slow_down');
    const numbers = await stringNumbers(env);
    const project = `/projects/${env.CROWDIN_PROJECT}`;
    const languageId = crowdinLanguages[language.code] ?? language.code;
    const send = (path, body) => askCrowdin(env, `${project}${path}`, {method: 'POST', body: JSON.stringify(body)});
    const save = async item => {
      const stringId = numbers[`${item.source.file}\n${item.source.key}`];
      if (!stringId) throw new Refused(409, 'changed', {id: item.id});
      // Japanese and Chinese have one form for every number.
      const pluralCategoryName = item.form ?? (isObject(item.source.en) ? 'other' : undefined);
      if (item.type === 'wording') {
        const response = await send('/translations', {stringId, languageId, text: item.suggestion, ...(pluralCategoryName ? {pluralCategoryName} : {})});
        // Someone already suggested the same words. The report below still
        // records that this person wants them too.
        const duplicate = response.status === 400 && /"Duplicate translation\b/.test(await response.text());
        if (response.status === 400 && !duplicate) throw new Refused(400, 'refused', {id: item.id});
        if (!response.ok && !duplicate) throw new Refused(502, 'crowdin');
      }
      // An issue, so it stays open in Crowdin until someone resolves it.
      const response = await send('/comments', {stringId, targetLanguageId: languageId, text: report(session, item), type: 'issue', issueType: 'translation_mistake'});
      if (!response.ok) throw new Refused(502, 'crowdin');
      return {id: item.id, ...(item.form ? {form: item.form} : {})};
    };
    // Four at a time, stopping after the first group with a failure.
    const saved = [];
    let failure;
    for (let index = 0; index < items.length && !failure; index += 4) {
      for (const result of await Promise.allSettled(items.slice(index, index + 4).map(save))) {
        if (result.status === 'fulfilled') saved.push(result.value);
        else failure ??= result.reason;
      }
    }
    if (saved.length) await store()?.delete(`https://cache.invalid/raised-${env.CROWDIN_PROJECT}`);
    if (!failure) return json(201, {saved});
    if (!saved.length) throw failure;
    return json(207, {saved, error: failure instanceof Refused ? failure.code : 'crowdin', ...(failure instanceof Refused ? failure.detail : {})});
  }

  async function raised(env, code) {
    const all = await remembered(`raised-${env.CROWDIN_PROJECT}`, 30, async () => {
      // Only reports from the token's own Crowdin account, so nobody else's
      // comment can pretend to come from someone's GitHub account.
      const [me, comments] = await Promise.all([askCrowdin(env, '/user').then(response => response.json()), readAll(env, `/projects/${env.CROWDIN_PROJECT}/comments?type=issue`)]);
      return comments.filter(comment => comment.userId === me.data?.id).map(comment => ({report: readReport(comment.text), language: comment.languageId, at: comment.createdAt, status: comment.issueStatus === 'resolved' ? 'checked' : 'open'})).filter(entry => entry.report);
    });
    const languageId = crowdinLanguages[code] ?? code;
    return json(200, {items: all.filter(entry => entry.language === languageId).map(({report, at, status}) => ({...report, at, status})).sort((a, b) => b.at.localeCompare(a.at))});
  }

  async function startSignIn(env, url) {
    if (!env.GITHUB_CLIENT_ID || !env.GITHUB_CLIENT_SECRET) throw new Refused(503, 'sign_in_unavailable');
    const state = randomText(), verifier = randomText() + randomText();
    const challenge = toBase64(new Uint8Array(await crypto.subtle.digest('SHA-256', encoder.encode(verifier))));
    const to = new URL('https://github.com/login/oauth/authorize');
    to.search = new URLSearchParams({client_id: env.GITHUB_CLIENT_ID, redirect_uri: `${url.origin}/auth/callback`, state, code_challenge: challenge, code_challenge_method: 'S256'});
    const cookie = await seal(env, signInCookie, {state, verifier, back: returnPath(url.searchParams.get('return'))}, signInSeconds);
    return redirect(to.href, [setCookie(signInCookie, cookie, signInSeconds)]);
  }

  async function finishSignIn(env, request, url) {
    const clear = setCookie(signInCookie, '', 0);
    const started = await unseal(env, signInCookie, request);
    const code = url.searchParams.get('code');
    if (!started) return redirect('/?signin=failed', [clear]);
    if (!code || url.searchParams.get('state') !== started.state) return redirect(withQuery(started.back, 'signin', url.searchParams.get('error') === 'access_denied' ? 'cancelled' : 'failed'), [clear]);
    try {
      const response = await fetcher('https://github.com/login/oauth/access_token', {
        method: 'POST',
        headers: {Accept: 'application/json', 'Content-Type': 'application/json'},
        body: JSON.stringify({client_id: env.GITHUB_CLIENT_ID, client_secret: env.GITHUB_CLIENT_SECRET, code, redirect_uri: `${url.origin}/auth/callback`, code_verifier: started.verifier}),
        signal: AbortSignal.timeout(15000),
      });
      const token = (await response.json()).access_token;
      const person = token ? await fetcher('https://api.github.com/user', {headers: {Accept: 'application/vnd.github+json', Authorization: `Bearer ${token}`, 'User-Agent': 'vivid-translate'}, signal: AbortSignal.timeout(15000)}) : null;
      if (!person?.ok) throw new Error('refused');
      const {login, avatar_url: picture} = await person.json();
      if (!isLogin(login) || blocked(env, login)) throw new Error('refused');
      return redirect(withQuery(started.back, 'signin', 'done'), [clear, setCookie(sessionCookie, await seal(env, sessionCookie, {login, avatar: avatarAddress(picture)}, sessionSeconds), sessionSeconds)]);
    } catch { return redirect(withQuery(started.back, 'signin', 'failed'), [clear]); }
  }

  const blocked = (env, login) => (env.BLOCKED_USERS ?? '').toLowerCase().split(/[\s,]+/).includes(login.toLowerCase());
  async function signedIn(env, request) {
    const session = env.SESSION_SECRET ? await unseal(env, sessionCookie, request) : null;
    return session && !blocked(env, session.login) ? session : null;
  }

  async function route(request, env, url) {
    const {pathname} = url;
    if (pathname.startsWith('/api/') || pathname.startsWith('/auth/')) {
      const method = request.method;
      if (method === 'GET' && pathname === '/api/session') {
        const session = await signedIn(env, request);
        return json(200, {user: session ? {login: session.login, avatar: session.avatar} : null});
      }
      if (method === 'GET' && pathname === '/api/raised') {
        if (!await signedIn(env, request)) throw new Refused(401, 'signed_out');
        const code = url.searchParams.get('language');
        if (!(await data(env, request, 'index')).languages.some(language => language.code === code)) throw new Refused(400, 'language');
        return raised(env, code);
      }
      if (method === 'GET' && pathname === '/auth/github') return startSignIn(env, url);
      if (method === 'GET' && pathname === '/auth/callback') return finishSignIn(env, request, url);
      if (method === 'POST') {
        const body = await readBody(request);
        if (pathname === '/api/sign-out') return json(200, {user: null}, [setCookie(sessionCookie, '', 0)]);
        if (pathname === '/api/suggestions') {
          const session = await signedIn(env, request);
          if (!session) throw new Refused(401, 'signed_out');
          // Another tab may have signed in as someone else since this person
          // reviewed their fixes, which are saved publicly under their name.
          if (body.as !== session.login) throw new Refused(409, 'account');
          return saveSuggestions(env, session, await readSuggestions(env, request, body));
        }
      }
      throw new Refused(404, 'not_found');
    }
    if (request.method !== 'GET' && request.method !== 'HEAD') throw new Refused(405, 'method');
    // Decoded and lowercased first, so another spelling of the path can't
    // reach the translations without signing in.
    let plainPath;
    try { plainPath = decodeURIComponent(pathname).replace(/\/+/g, '/').toLowerCase(); } catch { throw new Refused(404, 'not_found'); }
    const isPrivate = plainPath.startsWith('/data') || plainPath.endsWith('.json');
    if (isPrivate && !await signedIn(env, request)) throw new Refused(401, 'signed_out');
    // /nl and /zh-Hans are the same page as /, which reads the path.
    const page = /^\/(?:[a-z]{2,3}(?:-[A-Za-z]{2,4})?\/?)?$/.test(pathname);
    const found = await env.ASSETS.fetch(page ? new Request(new URL('/', url), {method: request.method, headers: request.headers}) : request);
    const response = new Response(found.body, found);
    for (const [name, value] of Object.entries(security)) response.headers.set(name, value);
    response.headers.set('Cache-Control', ![200, 304].includes(found.status) ? 'no-store' : isPrivate ? 'private, max-age=0, must-revalidate' : 'public, max-age=0, must-revalidate');
    return response;
  }

  return {
    async fetch(request, env) {
      const url = new URL(request.url);
      try { return await route(request, env, url); } catch (error) {
        if (error instanceof Refused) {
          if (url.pathname.startsWith('/auth/')) return redirect('/?signin=unavailable');
          return json(error.status, {error: error.code, ...error.detail});
        }
        // Never the message, which could hold what someone wrote.
        return json(500, {error: 'unexpected'});
      }
    },
  };
}

export default createSite();
