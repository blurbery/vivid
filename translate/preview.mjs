// Runs the site on this computer with a pretend GitHub and Crowdin, so the
// whole flow can be tried without signing in or sending anything:
// `node preview.mjs`, then open http://localhost:4173. It starts with made-up
// reports, signs you in as the admin (PREVIEW_ADMIN=no signs you in as anyone
// else), and forgets everything when it stops. This file is never deployed.
import {createServer} from 'node:http';
import {readFile, stat, watch} from 'node:fs/promises';
import {extname, join, normalize} from 'node:path';
import {fileURLToPath} from 'node:url';
import {build} from './build.mjs';
import {createSite, report} from './worker.mjs';

const port = Number(process.env.PORT || 4173);
const origin = `http://localhost:${port}`;
const directory = fileURLToPath(new URL('.build/assets', import.meta.url));
const publicDirectory = fileURLToPath(new URL('public', import.meta.url));
const types = {'.html': 'text/html; charset=utf-8', '.css': 'text/css; charset=utf-8', '.js': 'text/javascript; charset=utf-8', '.json': 'application/json', '.svg': 'image/svg+xml', '.png': 'image/png', '.webp': 'image/webp', '.jpg': 'image/jpeg', '.ttf': 'font/ttf', '.txt': 'text/plain; charset=utf-8', '.ico': 'image/x-icon'};
const comments = [];

const reply = (status, body) => new Response(JSON.stringify(body), {status, headers: {'Content-Type': 'application/json'}});
const list = entries => reply(200, {data: entries.map(data => ({data}))});
let strings = [];
const pretend = async (address, options = {}) => {
  const {hostname, pathname, searchParams} = new URL(address);
  if (hostname === 'github.com') return reply(200, {access_token: 'preview'});
  if (hostname === 'api.github.com') return reply(200, {id: 583231, login: 'preview-user', avatar_url: 'https://avatars.githubusercontent.com/u/583231?v=4'});
  if (pathname.endsWith('/user')) return reply(200, {data: {id: 1}});
  const page = entries => list(entries.slice(Number(searchParams.get('offset')), Number(searchParams.get('offset')) + 500));
  const files = [...new Set(strings.map(string => string.file))];
  if (pathname.endsWith('/files')) return page(files.map((path, id) => ({id, path: `/${path}`})));
  if (pathname.endsWith('/strings')) return page(strings.map((string, index) => ({id: index + 1, fileId: files.indexOf(string.file), identifier: string.key})));
  if (pathname.endsWith('/translations')) return reply(201, {data: {id: 1}});
  if (pathname.endsWith('/approvals')) return reply(201, {data: {id: 1}});
  if (/\/approvals\/\d+$/.test(pathname)) return new Response(null, {status: 204});
  const one = /\/comments\/(\d+)$/.exec(pathname);
  if (one) {
    const comment = comments.find(entry => entry.id === Number(one[1]));
    if (!comment) return reply(404, {});
    if (options.method === 'PATCH') for (const change of JSON.parse(options.body)) comment[change.path.slice(1)] = change.value;
    return reply(200, {data: comment});
  }
  if (pathname.endsWith('/comments') && options.method === 'POST') {
    const {text, targetLanguageId, stringId} = JSON.parse(options.body);
    comments.push({id: comments.length + 1, userId: 1, text, stringId, languageId: targetLanguageId, issueStatus: 'unresolved', createdAt: new Date().toISOString()});
    return reply(201, {data: {}});
  }
  if (pathname.endsWith('/comments')) return page(comments);
  return reply(404, {});
};
const env = {
  GITHUB_CLIENT_ID: 'preview', GITHUB_CLIENT_SECRET: 'preview', ADMIN_GITHUB_ID: process.env.PREVIEW_ADMIN === 'no' ? '' : '583231', SESSION_SECRET: 'preview-only-secret-never-deployed-0000', CROWDIN_TOKEN: 'preview', CROWDIN_PROJECT: '1',
  ASSETS: {
    async fetch(request) {
      const path = decodeURIComponent(new URL(request.url).pathname);
      const file = normalize(join(directory, path === '/' ? 'index.html' : path === '/privacy' ? 'privacy.html' : path));
      if (!file.startsWith(directory) || !(await stat(file).catch(() => null))?.isFile()) return new Response('Not found', {status: 404});
      return new Response(await readFile(file), {headers: {'Content-Type': types[extname(file)] ?? 'application/octet-stream'}});
    },
  },
};

let translations;
({strings, translations} = await build());
// Made-up reports, so Raised and Review have something to show.
const sample = (login, language, key, hoursAgo, details) => {
  const index = strings.findIndex(string => string.key === key && string.file.includes('Resources/Localizable'));
  const value = translations[language]?.[strings[index]?.id];
  if (value === undefined) return;
  const current = details.form ? value[details.form] : value;
  const item = {id: strings[index].id, type: 'issue', ...details, current};
  comments.push({id: comments.length + 1, userId: 1, stringId: index + 1, languageId: {es: 'es-ES', 'zh-Hans': 'zh-CN'}[language] ?? language, issueStatus: details.decision ? 'resolved' : 'unresolved',
    text: report({login, avatar: null}, item), createdAt: new Date(Date.now() - hoursAgo * 3600000).toISOString()});
};
const said = (suggestion, note) => ({type: 'wording', suggestion, note});
sample('sample-sanne', 'nl', 'Enhanced Dialogue', 1, said('Dialoog versterken', 'Korter en duidelijker.'));
sample('sample-joost', 'nl', 'Continue Watching', 3, said('Kijk verder'));
sample('sample-sanne', 'nl', 'Continue Watching', 5, said('Verder met kijken'));
sample('sample-joost', 'nl', '%lld downloads', 8, {form: 'other', reason: 'unnatural', note: 'Klinkt vertaald.'});
sample('sample-lena', 'de', 'Sleep Timer', 11, said('Einschlaftimer'));
sample('sample-lena', 'de', 'Skip Intro', 26, {reason: 'length', note: 'Der Knopf ist auf dem Fernseher abgeschnitten.'});
sample('sample-hugo', 'fr', 'Watchlist', 30, said('À voir'));
sample('sample-hugo', 'fr', 'Night Mode', 52, {...said('Mode nocturne'), decision: {status: 'accepted', wording: 'Mode nocturne', at: new Date().toISOString()}});
sample('sample-mei', 'zh-Hans', 'Shuffle', 75, {...said('随机'), decision: {status: 'declined', reason: 'I’d like to keep this the same as Apple’s wording.', at: new Date().toISOString()}});
(async () => { for await (const change of watch(publicDirectory, {recursive: true})) if (change) await build({log() {}}).catch(error => console.error(error.message)); })();
const site = createSite(pretend, () => undefined);
createServer(async (incoming, outgoing) => {
  const url = new URL(incoming.url, origin);
  const chunks = [];
  // Someone who leaves part way through a send shouldn't stop the preview.
  try { for await (const chunk of incoming) chunks.push(chunk); } catch { outgoing.destroy(); return; }
  const response = await site.fetch(new Request(url, {method: incoming.method, headers: incoming.headers, body: chunks.length ? Buffer.concat(chunks) : undefined}), env);
  const location = response.headers.get('Location');
  // The pretend GitHub approves straight away.
  if (location?.startsWith('https://github.com/login/oauth/authorize')) response.headers.set('Location', `/auth/callback?code=preview&state=${encodeURIComponent(new URL(location).searchParams.get('state'))}`);
  const headers = {};
  for (const [name, value] of response.headers) if (name !== 'set-cookie' && name !== 'strict-transport-security') headers[name] = value;
  const cookies = response.headers.getSetCookie();
  if (cookies.length) headers['set-cookie'] = cookies;
  outgoing.writeHead(response.status, headers);
  outgoing.end(incoming.method === 'HEAD' ? undefined : Buffer.from(await response.arrayBuffer()));
}).listen(port, '127.0.0.1', () => console.log(`Preview at ${origin}`));
