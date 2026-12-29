// The translation site's page: choose a language, read it on Vivid's own
// screens or as a list, fix what sounds wrong and send the fixes. Everything
// typed stays in this browser until it's sent.
import {checkSuggestion, limits, placeholders} from '/rules.js';
import {icons, pages} from '/screens.js';

// Every sentence about where fixes go, in one place.
const sending = {
  gate: 'Read Vivid’s translations as they look in the app, and fix whatever sounds wrong.',
  gatePromise: 'Vivid only sees your public GitHub profile. It can’t read or change anything in your account.',
  before: 'Your GitHub name and picture are saved with your fixes and shown publicly, and each one is checked before it goes into Vivid.',
  progress: (done, total) => done ? `Sending ${done} of ${total}…` : 'Sending… this can take a few seconds.',
  waiting: number => `${count(number, 'fix', 'fixes')} not sent yet`,
  onlyHere: number => `${number === 1 ? 'It’s' : 'They’re'} only on this device until you send ${number === 1 ? 'it' : 'them'}. You can add more first.`,
  thanks: number => number === 1
    ? 'Your fix is saved with your GitHub name. It’ll be checked before it goes into Vivid.'
    : `Your ${number} fixes are saved with your GitHub name. Each one is checked before it goes into Vivid.`,
  partly: number => `${number === 1 ? 'One was' : `${number} were`} sent. `,
  seeRaised: 'See what’s been raised',
  requestLanguage: 'https://github.com/blurbery/vivid/issues/new?template=feature_request.yml',
};

const mainFile = 'iosApp/Resources/Localizable.xcstrings';
const reasons = [
  ['meaning', 'Wrong meaning'],
  ['unnatural', 'Sounds unnatural'],
  ['grammar', 'Spelling or grammar'],
  ['length', 'Too long or cut off'],
  ['english', 'Should stay in English'],
  ['other', 'Something else'],
];
const reasonNames = new Map(reasons);
const formNames = {zero: 'None', one: 'One', two: 'Two', few: 'A few', many: 'Many', other: 'More than one'};
const wide = matchMedia('(min-width: 1100px)');
const touch = matchMedia('(pointer: coarse)');

const $ = id => document.getElementById(id);

// e('button.pill', {type: 'button', on: {click}}, 'Send'). Text always goes
// in as text nodes, never as markup.
function e(spec, ...children) {
  const [tag, ...classes] = spec.split('.');
  const node = document.createElement(tag || 'div');
  if (classes.length) node.className = classes.join(' ');
  const first = children[0];
  if (first && typeof first === 'object' && !(first instanceof Node) && !Array.isArray(first)) {
    children.shift();
    for (const [name, value] of Object.entries(first)) {
      if (value === undefined || value === null || value === false) continue;
      if (name === 'on') for (const [event, handler] of Object.entries(value)) node.addEventListener(event, handler);
      else if (name === 'data') Object.assign(node.dataset, value);
      else if (name in node && !name.startsWith('aria')) node[name] = value;
      else node.setAttribute(name, value === true ? '' : value);
    }
  }
  append(node, children);
  return node;
}
function append(node, children) {
  for (const child of children) {
    if (child === null || child === undefined || child === false) continue;
    if (Array.isArray(child)) append(node, child);
    else node.append(child);
  }
}
function icon(name, label) {
  const shape = icons[name];
  const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
  svg.setAttribute('viewBox', '0 0 24 24');
  svg.setAttribute('class', `ic ic-${name}`);
  if (label) { svg.setAttribute('role', 'img'); svg.setAttribute('aria-label', label); } else svg.setAttribute('aria-hidden', 'true');
  if (!shape) return svg;
  const path = document.createElementNS('http://www.w3.org/2000/svg', 'path');
  path.setAttribute('d', shape.fill ?? shape.d);
  if (shape.fill) path.setAttribute('fill', 'currentColor');
  else for (const [name, value] of [['fill', 'none'], ['stroke', 'currentColor'], ['stroke-width', '1.8'], ['stroke-linecap', 'round'], ['stroke-linejoin', 'round']]) path.setAttribute(name, value);
  svg.append(path);
  return svg;
}

// Saved in this browser. Private windows and full disks throw, and then the
// page still works until it's closed.
const saved = {
  read(name, fallback) { try { return JSON.parse(localStorage.getItem(`vivid-translate:${name}`)) ?? fallback; } catch { return fallback; } },
  write(name, value) { try { localStorage.setItem(`vivid-translate:${name}`, JSON.stringify(value)); } catch { /* kept in memory only */ } },
  remove(name) { try { localStorage.removeItem(`vivid-translate:${name}`); } catch { /* nothing to remove */ } },
};

const state = {
  index: null, strings: null, byId: new Map(), byKey: new Map(), areaNames: new Map(),
  user: null, language: null, translations: null,
  view: 'app', screen: 'home', device: 'phone', area: 'all', query: '',
  fixes: new Map(), note: '',
  open: null, drafts: new Map(), origin: null, backToReview: false,
  raised: [], raisedById: new Map(), raisedShow: 'all',
  undo: null, undoTimer: 0, listFor: null, rows: new Map(), visit: 0, learned: false,
};
const cache = new Map();
function getJSON(path) {
  if (!cache.has(path)) {
    cache.set(path, fetch(path).then(response => {
      if (!response.ok) throw Object.assign(new Error(path), {status: response.status});
      return response.json();
    }).catch(error => { cache.delete(path); throw error; }));
  }
  return cache.get(path);
}
async function post(path, body) {
  try {
    const response = await fetch(path, {method: 'POST', headers: {'Content-Type': 'application/json'}, body: JSON.stringify(body)});
    let data = {};
    try { data = await response.json(); } catch { data = response.ok ? {} : {error: 'unexpected'}; }
    return {ok: response.ok, status: response.status, data};
  } catch { return {ok: false, status: 0, data: {error: 'offline'}}; }
}
async function loadStrings() {
  if (state.strings) return;
  const strings = await getJSON('/data/strings.json');
  state.strings = strings;
  for (const string of strings) {
    state.byId.set(string.id, string);
    state.byKey.set(`${string.file}\0${string.key}`, string);
  }
}

// ---------------------------------------------------------------- text

const slotOf = (id, form) => form ? `${id}/${form}` : id;
const isForms = value => value !== null && typeof value === 'object';
const englishOf = (string, form) => isForms(string.en) ? string.en[form] ?? string.en.other ?? Object.values(string.en)[0] : string.en;
const currentOf = (id, form) => { const value = state.translations?.[id]; return isForms(value) ? value[form] ?? '' : value ?? ''; };
const formsOf = id => { const value = state.translations?.[id]; return isForms(value) ? Object.keys(value) : [undefined]; };
// What a piece of text reads as right now: what's being typed, then a kept
// fix, then the translation.
function shownOf(id, form) {
  const slot = slotOf(id, form);
  const draft = state.open?.id === id ? state.drafts.get(slot) : null;
  if (draft?.type === 'wording' && draft.text.trim()) return draft.text;
  const fix = state.fixes.get(slot);
  return fix?.type === 'wording' ? fix.suggestion : currentOf(id, form);
}

// Text split around what the app fills in: ['Nog ', {…}, ' min'].
function pieces(text) {
  const found = [];
  let rest = text;
  for (const item of placeholders(text)) {
    const at = rest.indexOf(item.text);
    if (at < 0) continue;
    if (at) found.push(rest.slice(0, at).replaceAll('%%', '%'));
    found.push(item);
    rest = rest.slice(at + item.text.length);
  }
  if (rest) found.push(rest.replaceAll('%%', '%'));
  return found;
}
function fill(text, args = []) {
  return pieces(text).map(piece => typeof piece === 'string' ? piece : piece.position ? String(args[piece.position - 1] ?? (piece.integer ? 3 : '…')) : piece.text).join('');
}
// "number", or "text 1" and "text 2" when there are several.
function fillNames(text) {
  const all = placeholders(text);
  const kind = item => !item.position ? item.text.slice(2, -1) : item.integer || /[fFeEgG]$/.test(item.id) ? 'number' : 'text';
  const names = new Map();
  for (const item of all) {
    const same = all.filter(other => kind(other) === kind(item));
    names.set(item.id, same.length > 1 && item.position ? `${kind(item)} ${[...same].sort((a, b) => a.position - b.position).indexOf(item) + 1}` : kind(item));
  }
  return names;
}
// Text with each filled-in part as a small named chip. `names` comes from
// the English so both sides use the same words.
function chipped(text, names) {
  return pieces(text).map(piece => typeof piece === 'string' ? piece : e('span.fill', names.get(piece.id) ?? fillNames(text).get(piece.id)));
}
const plain = text => text.normalize('NFD').replace(/\p{M}/gu, '').toLowerCase();
const count = (number, one, many) => `${number.toLocaleString('en-AU')} ${number === 1 ? one : many}`;

// ---------------------------------------------------------------- fixes

function loadFixes() {
  const stored = saved.read(`fixes:${state.language.code}`, {});
  state.fixes = new Map((Array.isArray(stored.items) ? stored.items : []).filter(item => item && typeof item.id === 'string').map(item => [slotOf(item.id, item.form), item]));
  state.note = typeof stored.note === 'string' ? stored.note : '';
}
function saveFixes() {
  if (!state.language) return;
  if (!state.fixes.size && !state.note) saved.remove(`fixes:${state.language.code}`);
  else saved.write(`fixes:${state.language.code}`, {items: [...state.fixes.values()], note: state.note});
}
// Changes the kept fixes and remembers how to put them back.
function changeFixes(change) {
  const before = new Map(state.fixes);
  change();
  saveFixes();
  state.undo = before;
  clearTimeout(state.undoTimer);
  state.undoTimer = setTimeout(() => { state.undo = null; renderTray(); }, 8000);
  repaintAll(before);
  renderTray();
}
function undo() {
  if (!state.undo) return;
  const before = state.fixes;
  state.fixes = state.undo;
  state.undo = null;
  saveFixes();
  repaintAll(before);
  renderTray();
  if (state.open) renderEditor();
  if ($('review').open) renderReview();
}
function renderTray() {
  const tray = $('tray');
  const number = state.fixes.size;
  tray.hidden = !state.language || (!number && !state.undo);
  $('tray-text').textContent = number ? sending.waiting(number) : 'No fixes';
  $('tray-undo').hidden = !state.undo;
  $('tray-review').hidden = !number;
  // Only when the number changed, so a focused button isn't replaced.
  if (state.language && !state.open && $('editor').dataset.waiting !== String(number)) renderEditor();
}

// ---------------------------------------------------------------- screens

function kit(translations, interactive) {
  const lookup = (key, file = mainFile) => state.byKey.get(`${file}\0${key}`);
  const t = (key, {args = [], count: amount, file} = {}) => {
    const string = lookup(key, file);
    const value = string && translations[string.id];
    if (value === undefined || value === null) return null;
    const form = isForms(value) ? (amount === 1 && 'one' in value ? 'one' : 'other' in value ? 'other' : Object.keys(value)[0]) : undefined;
    const filled = (amount === undefined ? args : [amount, ...args]).map(arg => {
      if (!isForms(arg)) return arg;
      const other = lookup(arg.key, arg.file);
      const text = other && translations[other.id];
      return isForms(text) ? text.other : text ?? arg.key;
    });
    const span = e('span.tx', {data: {slot: slotOf(string.id, form)}});
    span.fillWith = filled;
    if (interactive) {
      span.setAttribute('role', 'button');
      span.tabIndex = 0;
      paint(span);
    } else span.textContent = fill(isForms(value) ? value[form] : value, filled);
    return span;
  };
  const img = (name, className) => e(`img${className ? `.${className}` : ''}`, {src: `/media/${name}.webp`, alt: '', decoding: 'async', draggable: false});
  return {e, t, img, icon};
}
function paint(span) {
  const [id, form] = span.dataset.slot.split('/');
  span.textContent = fill(shownOf(id, form), span.fillWith);
  const fix = state.fixes.get(span.dataset.slot);
  span.classList.toggle('is-fixed', fix?.type === 'wording');
  span.classList.toggle('is-flagged', fix?.type === 'issue');
  span.classList.toggle('is-open', state.open?.id === id && (state.open.form ?? '') === (form ?? ''));
}
function drawScreen(device, build, translations, code, interactive) {
  const app = build(kit(translations, interactive));
  app.lang = code;
  const glass = e('div.screen', app);
  const size = device === 'tv' ? 960 : 393;
  new ResizeObserver(([entry]) => { app.style.zoom = String(entry.contentRect.width / size); }).observe(glass);
  return e(`div.${device}`, glass);
}
// The page being shown, or the nearest one this device has.
function currentPage() {
  const has = page => Boolean(page?.[state.device]);
  let page = pages.find(item => item.id === state.screen);
  if (!has(page)) page = pages.find(item => item.id === page?.near && has(item)) ?? pages.find(has);
  state.screen = page.id;
  return page;
}
function renderScreen() {
  const page = currentPage();
  renderScreenTabs();
  const device = drawScreen(state.device, page[state.device], state.translations, state.language.code, true);
  if (!state.learned) device.classList.add('is-hinting');
  const slot = $('device');
  slot.className = `device-slot device-slot-${state.device}`;
  slot.replaceChildren(device);
  $('view-app').classList.toggle('is-tv', state.device === 'tv');
  if (state.open) repaint(state.open.id);
}
function renderScreenTabs() {
  for (const button of $('device-switch').children) button.setAttribute('aria-pressed', String(button.dataset.device === state.device));
  $('screen-tabs').replaceChildren(...pages.filter(page => page[state.device]).map(page =>
    e('button', {type: 'button', data: {screen: page.id}, 'aria-pressed': String(page.id === state.screen)}, page.name)));
  if (!wide.matches) $('screen-tabs').querySelector('[aria-pressed=true]')?.scrollIntoView({block: 'nearest', inline: 'center'});
}

// ---------------------------------------------------------------- list

function lines(value, render) {
  return isForms(value) ? Object.entries(value).map(([form, text]) => e('span.line', e('span.line-form', formNames[form] ?? form), e('span', render(text, form)))) : [e('span.line', render(value))];
}
function paintRow(id) {
  const row = state.rows.get(id);
  if (!row) return;
  const string = state.byId.get(id);
  const names = form => fillNames(englishOf(string, form));
  const value = state.translations[id];
  const fixes = formsOf(id).map(form => state.fixes.get(slotOf(id, form))).filter(Boolean);
  const shown = isForms(value) ? Object.fromEntries(Object.keys(value).map(form => [form, shownOf(id, form)])) : shownOf(id);
  const flagged = fixes.find(fix => fix.type === 'issue');
  row.node.lastChild.replaceChildren(...lines(shown, (text, form) => text ? chipped(text, names(form)) : e('span.missing', 'Not translated')), flagged ? e('span.row-flag', {lang: 'en'}, reasonNames.get(flagged.reason) ?? 'Flagged') : '');
  row.node.classList.toggle('is-fixed', fixes.length > 0);
  row.node.classList.toggle('is-open', state.open?.id === id);
  row.node.classList.toggle('is-raised', state.raisedById.has(id));
  if (state.raisedById.has(id)) row.node.lastChild.append(e('span.visually-hidden', {lang: 'en'}, 'Already raised'));
}
function buildList() {
  const code = state.language.code;
  state.rows = new Map();
  const sections = state.index.areas.map(area => e('section.area', {data: {area: area.id}}, e('h2', area.name, e('span', area.count.toLocaleString('en-AU')))));
  const byArea = new Map(sections.map(section => [section.dataset.area, section]));
  for (const string of state.strings) {
    const names = form => fillNames(englishOf(string, form));
    const node = e('button.row', {type: 'button', data: {id: string.id}},
      e('span.row-en', lines(string.en, (text, form) => chipped(text, names(form)))),
      e('span.row-tr', {lang: code}));
    const value = state.translations[string.id];
    const haystack = plain([...(isForms(string.en) ? Object.values(string.en) : [string.en]), ...(isForms(value) ? Object.values(value) : [value ?? ''])].join('\n'));
    state.rows.set(string.id, {node, haystack, area: string.area});
    paintRow(string.id);
    byArea.get(string.area)?.append(node);
  }
  $('list').replaceChildren(...sections);
  $('area-tabs').replaceChildren(
    e('button', {type: 'button', data: {area: 'all'}}, 'Everything', e('span', state.index.total.toLocaleString('en-AU'))),
    ...state.index.areas.map(area => e('button', {type: 'button', data: {area: area.id}}, area.name, e('span', area.count.toLocaleString('en-AU')))));
  state.listFor = code;
}
function filterList() {
  const words = plain(state.query.trim()).split(/\s+/).filter(Boolean);
  let shown = 0;
  const perArea = new Map();
  for (const row of state.rows.values()) {
    const visible = (state.area === 'all' || row.area === state.area) && words.every(word => row.haystack.includes(word));
    if (row.node.hidden === visible) row.node.hidden = !visible;
    if (visible) { shown++; perArea.set(row.area, (perArea.get(row.area) ?? 0) + 1); }
  }
  for (const section of $('list').children) section.hidden = !perArea.has(section.dataset.area);
  for (const tab of $('area-tabs').children) tab.setAttribute('aria-pressed', String(tab.dataset.area === state.area));
  $('search-count').textContent = words.length ? count(shown, 'line', 'lines') : '';
  $('list-empty').hidden = shown > 0;
  if (!shown) $('list-empty').textContent = `Nothing matches “${state.query.trim()}”${state.area === 'all' ? '' : ` in ${state.areaNames.get(state.area)}`}.`;
}

// ---------------------------------------------------------------- place

function savePlace(extra = {}) {
  if (!state.language) return;
  const place = {...saved.read(`place:${state.language.code}`, {}), view: state.view, screen: state.screen, device: state.device, area: state.area, query: state.query, ...extra};
  saved.write(`place:${state.language.code}`, place);
}
// On wide screens the lines scroll in their own column, otherwise the page does.
const listScrolls = () => getComputedStyle($('list-main')).overflowY === 'auto';
const listToTop = () => { if (listScrolls()) $('list-main').scrollTop = 0; else scrollTo(0, 0); };
let scrollTimer = 0;
function rememberRow() {
  if (state.view !== 'list' || !state.language || $('view-list').hidden) return;
  clearTimeout(scrollTimer);
  scrollTimer = setTimeout(() => {
    if (state.view !== 'list' || !state.language) return;
    const box = $('list').getBoundingClientRect();
    const inside = listScrolls();
    const top = inside ? $('list-main').getBoundingClientRect().top : 56;
    const row = [134, 184, 244].map(y => document.elementFromPoint(box.left + 24, top + y)?.closest?.('.row')).find(Boolean);
    savePlace({row: (inside ? $('list-main').scrollTop : scrollY) > 200 ? row?.dataset.id ?? null : null});
  }, 250);
}
addEventListener('scroll', rememberRow, {passive: true});
$('list-main').addEventListener('scroll', rememberRow, {passive: true});

function renderView({restore = false} = {}) {
  const list = state.view === 'list';
  $('view-app').hidden = state.view !== 'app';
  $('view-list').hidden = !list;
  $('view-raised').hidden = state.view !== 'raised';
  for (const button of document.querySelectorAll('[data-view]')) button.setAttribute('aria-pressed', String(button.dataset.view === state.view));
  if (list) {
    if (state.listFor !== state.language.code) buildList();
    $('search').value = state.query;
    filterList();
    const row = restore && state.rows.get(saved.read(`place:${state.language.code}`, {}).row);
    if (row && !row.node.hidden) requestAnimationFrame(() => row.node.scrollIntoView({block: 'start'}));
    else if (!restore) listToTop();
  } else {
    if (state.view === 'raised') renderRaised(); else renderScreen();
    if (!restore) scrollTo(0, 0);
  }
  renderEditor();
}

// ---------------------------------------------------------------- editor

function draftFor(id, form) {
  const slot = slotOf(id, form);
  if (!state.drafts.has(slot)) {
    const fix = state.fixes.get(slot);
    state.drafts.set(slot, {type: fix?.type ?? 'wording', text: fix?.suggestion ?? currentOf(id, form), reason: fix?.reason ?? '', why: fix?.type === 'wording' ? fix.note ?? '' : '', note: fix?.type === 'issue' ? fix.note ?? '' : ''});
  }
  return state.drafts.get(slot);
}
function problemText(problem, english) {
  if (!problem) return '';
  const names = fillNames(english);
  const name = text => names.get(placeholders(text)[0]?.id) ?? '';
  if (problem.code === 'empty') return 'Write your wording here.';
  if (problem.code === 'too_long') return `That’s too long. Keep it under ${limits.suggestion.toLocaleString('en-AU')} characters.`;
  if (problem.code === 'characters') return 'That has characters Vivid can’t show. Try typing it again.';
  if (problem.code === 'mixed') return 'Number every mark like %1$@, or none of them.';
  if (problem.code === 'percent') return 'A % on its own breaks this text. Write %% for a percent sign.';
  const parts = [];
  if (problem.missing.length) parts.push(`${problem.missing.join(' and ')} is missing. Vivid puts ${problem.missing.length > 1 ? 'details' : /number/.test(name(problem.missing[0])) ? 'a number' : 'a name or other text'} there, so keep it in your wording.`);
  if (problem.extra.length) parts.push(`Take out ${problem.extra.join(' and ')}. The English doesn’t have it.`);
  return parts.join(' ');
}
// Null when the draft can be kept.
function draftProblem(id, form, draft) {
  if (draft.type === 'issue') return draft.reason && (draft.reason !== 'other' || draft.note.trim()) ? null : {quiet: true};
  const text = draft.text.replace(/\r\n?/g, '\n').trim();
  if (text === currentOf(id, form)) return {quiet: true};
  const problem = checkSuggestion(state.byId.get(id).en, text, {form});
  return problem ? {text: problemText(problem, englishOf(state.byId.get(id), form))} : null;
}

function openEditor(id, form, origin, drafts) {
  if (!state.byId.has(id) || !state.translations) return;
  const forms = formsOf(id);
  if (!forms.includes(form)) form = forms.includes('other') ? 'other' : forms[0];
  const previous = state.open?.id;
  if (previous !== id) state.drafts = new Map(drafts ?? []);
  state.open = {id, form};
  if (origin) state.origin = origin;
  state.learned = true;
  renderEditor();
  if (previous !== id) repaint(previous);
  repaint(id);
  const editor = $('editor');
  if (!wide.matches && origin) requestAnimationFrame(() => revealAboveSheet(origin));
  (touch.matches ? editor : editor.querySelector('.route:not([hidden]) textarea, .route:not([hidden]) input') ?? editor).focus({preventScroll: true});
}
function closeEditor({focus = true} = {}) {
  if (!state.open) return;
  const {id, form} = state.open;
  state.open = null;
  state.drafts = new Map();
  renderEditor();
  repaint(id);
  if (state.backToReview) { state.backToReview = false; openReview(); return; }
  const origin = state.origin?.isConnected ? state.origin : document.querySelector(`#device .tx[data-slot="${CSS.escape(slotOf(id, form))}"]`) ?? state.rows.get(id)?.node;
  state.origin = null;
  if (focus && origin && !origin.hidden && !origin.closest('[hidden]')) origin.focus({preventScroll: true});
}
// On phones the sheet covers the lower half, so bring what's being fixed
// into the part that's still showing.
function revealAboveSheet(origin) {
  if (!origin?.isConnected) return;
  const scroller = origin.closest('.scroll, .popover-list, .tvs-pane');
  if (scroller) {
    const box = scroller.getBoundingClientRect();
    scroller.scrollTop += (origin.getBoundingClientRect().top - box.top - box.height * 0.2) / (Number(scroller.closest('.app')?.style.zoom) || 1);
  }
  // The sheet may still be sliding up, so its resting place is worked out.
  const room = Math.max(160, innerHeight - $('editor').offsetHeight);
  const rect = origin.getBoundingClientRect();
  if (rect.bottom > room - 16 || rect.top < 70) scrollBy({top: rect.top - Math.max(76, room * 0.4), behavior: matchMedia('(prefers-reduced-motion: reduce)').matches ? 'auto' : 'smooth'});
}
function repaint(id) {
  if (!id) return;
  for (const span of document.querySelectorAll('#device .tx')) if (span.dataset.slot.split('/')[0] === id) paint(span);
  paintRow(id);
}
function repaintAll(before) {
  for (const span of document.querySelectorAll('#device .tx')) paint(span);
  for (const fix of [...state.fixes.values(), ...(before?.values() ?? [])]) paintRow(fix.id);
}

function keepDrafts() {
  if (!state.open) return;
  const {id, form} = state.open;
  if (draftProblem(id, form, draftFor(id, form))) return;
  const drafts = [...state.drafts];
  changeFixes(() => {
    for (const [slot, draft] of drafts) {
      const draftForm = slot.split('/')[1];
      if (draftProblem(id, draftForm, draft)) continue;
      const fix = draft.type === 'wording'
        ? {id, form: draftForm, type: 'wording', suggestion: draft.text.replace(/\r\n?/g, '\n').trim(), note: draft.why.trim()}
        : {id, form: draftForm, type: 'issue', reason: draft.reason, note: draft.note.trim()};
      state.fixes.delete(slot);
      state.fixes.set(slot, fix);
    }
  });
  closeEditor();
}
function removeFix(id, form) {
  state.drafts.delete(slotOf(id, form));
  changeFixes(() => state.fixes.delete(slotOf(id, form)));
  if (state.open) renderEditor();
}

function grow(field) {
  field.style.height = 'auto';
  field.style.height = `${field.scrollHeight + 2}px`;
}
function renderEditor() {
  const editor = $('editor');
  document.body.classList.toggle('is-editing', Boolean(state.open));
  if (!state.open) {
    editor.removeAttribute('tabindex');
    const number = state.fixes.size;
    editor.dataset.waiting = number;
    editor.replaceChildren(number
      ? e('div.editor-empty', e('h2', sending.waiting(number)), e('p', sending.onlyHere(number)), e('button.pill', {type: 'button', on: {click: () => openReview()}}, 'Send'))
      : e('div.editor-empty', e('h2', 'Nothing chosen'), e('p', state.view === 'app' ? 'Choose any words on the screen to fix them.' : 'Choose a line to fix it.')));
    return;
  }
  delete editor.dataset.waiting;
  const {id, form} = state.open;
  const string = state.byId.get(id);
  const draft = draftFor(id, form);
  const english = englishOf(string, form);
  const names = fillNames(english);
  const current = currentOf(id, form);
  const code = state.language.code;
  const fix = state.fixes.get(slotOf(id, form));
  const fills = placeholders(english);
  editor.tabIndex = -1;

  const problem = e('p.problem', {id: 'fix-problem', role: 'status', 'aria-live': 'polite'});
  const keep = e('button.pill', {type: 'button', on: {click: keepDrafts}}, fix ? 'Update fix' : 'Add fix');
  const reset = e('button.text-button', {type: 'button', on: {click() { draft.text = current; field.value = current; grow(field); changed(); field.focus(); }}}, 'Reset');
  const changed = () => {
    const trouble = draftProblem(id, form, draft);
    keep.disabled = Boolean(trouble);
    problem.textContent = trouble?.text ?? '';
    reset.hidden = draft.type !== 'wording' || draft.text === current;
    repaint(id);
  };
  const field = e('textarea', {id: 'fix-text', lang: code, rows: 1, value: draft.text, spellcheck: true, autocapitalize: 'off', maxLength: limits.suggestion + 200, 'aria-describedby': 'fix-problem',
    on: {input() { draft.text = field.value; grow(field); changed(); }}});
  const insert = text => {
    const start = field.selectionStart ?? field.value.length;
    field.setRangeText(text, start, field.selectionEnd ?? start, 'end');
    draft.text = field.value;
    grow(field);
    changed();
    field.focus();
  };
  const noteField = e('textarea', {id: 'fix-note', rows: 2, value: draft.note, maxLength: limits.note, on: {input() { draft.note = noteField.value; changed(); }}});
  const noteHint = () => { noteField.placeholder = draft.reason === 'other' ? 'What’s wrong with it?' : 'Anything to add (optional)'; noteField.setAttribute('aria-label', noteField.placeholder); };
  const whyField = e('input', {type: 'text', value: draft.why, maxLength: limits.note, placeholder: 'Why it’s better (optional)', 'aria-label': 'Why it’s better (optional)', on: {input() { draft.why = whyField.value; }}});

  const wording = e('div.route', {hidden: draft.type !== 'wording'},
    e('label.label', {for: 'fix-text'}, 'Your wording'),
    field,
    fills.length ? e('div.fills', e('span', 'Vivid fills these in. Keep them in your wording.'),
      e('div', fills.map(item => e('button.fill-button', {type: 'button', title: `Add ${item.text}`, on: {click: () => insert(item.text)}}, e('code', item.text), names.get(item.id))))) : null,
    problem,
    whyField);
  const issue = e('fieldset.route', {hidden: draft.type !== 'issue'},
    e('legend.label', 'What’s wrong'),
    e('div.reasons', reasons.map(([value, label]) => e('label', e('input', {type: 'radio', name: 'reason', value, checked: draft.reason === value, on: {change() { draft.reason = value; noteHint(); changed(); }}}), e('span', label)))),
    noteField);
  const routes = e('div.segmented.segmented-wide', {role: 'group', 'aria-label': 'What to send'},
    ...[['wording', 'Suggest wording'], ['issue', 'Something’s off']].map(([type, label]) => e('button', {type: 'button', 'aria-pressed': String(draft.type === type), on: {click(event) {
      draft.type = type;
      wording.hidden = type !== 'wording';
      issue.hidden = type !== 'issue';
      for (const button of routes.children) button.setAttribute('aria-pressed', String(button === event.currentTarget));
      changed();
      if (type === 'wording') grow(field);
    }}}, label)));

  const forms = formsOf(id);
  editor.replaceChildren(
    e('div.editor-head', e('span', state.areaNames.get(string.area) ?? ''), e('button.icon-button', {type: 'button', 'aria-label': 'Close', on: {click: () => closeEditor()}}, icon('xmark'))),
    e('div.editor-body',
      forms.length > 1 ? e('div.forms', {role: 'group', 'aria-label': 'For how many'}, forms.map(item => e('button', {type: 'button', 'aria-pressed': String(item === form), on: {click: () => openEditor(id, item)}},
        e('span', formNames[item] ?? item), e('span', {lang: code}, chipped(shownOf(id, item), fillNames(englishOf(string, item))))))) : null,
      e('p.label', 'English'),
      e('p.english', {lang: 'en'}, chipped(english, names)),
      string.note ? [e('p.label', 'Where it’s used'), e('p.where', string.note)] : null,
      e('p.label', 'In Vivid now'),
      e('p.now', {lang: code}, current ? chipped(current, names) : e('span.missing', 'Not translated')),
      e('div.raised-slot', raisedFor(id)),
      routes, wording, issue),
    e('div.editor-foot',
      fix ? e('button.text-button.danger', {type: 'button', on: {click: () => removeFix(id, form)}}, 'Remove fix') : null,
      reset, keep));
  noteHint();
  changed();
  requestAnimationFrame(() => grow(field));
}

// ---------------------------------------------------------------- raised

const isLogin = value => typeof value === 'string' && /^[A-Za-z0-9](?:[A-Za-z0-9-]{0,38})$/.test(value);
function avatar(person, size) {
  const blank = e('span.avatar.avatar-blank', {'aria-hidden': 'true'}, (person.login ?? '?').slice(0, 1).toUpperCase());
  if (typeof person.avatar !== 'string' || !person.avatar.startsWith('https://avatars.githubusercontent.com/')) return blank;
  const picture = e('img.avatar', {src: person.avatar, alt: '', width: size, height: size, loading: 'lazy', decoding: 'async', referrerPolicy: 'no-referrer'});
  picture.addEventListener('error', () => picture.replaceWith(blank));
  return picture;
}
const handle = login => e('a.handle', {href: `https://github.com/${login}`, target: '_blank', rel: 'noopener'}, `@${login}`);
function when(at) {
  const date = new Date(at);
  if (Number.isNaN(date.getTime())) return null;
  const seconds = Math.round((date - Date.now()) / 1000);
  const steps = [['minute', 60], ['hour', 3600], ['day', 86400], ['month', 2629800], ['year', 31557600]];
  let text = 'just now';
  if (Math.abs(seconds) >= 60) {
    const [unit, size] = steps.findLast(([, size]) => Math.abs(seconds) >= size);
    text = new Intl.RelativeTimeFormat('en-AU', {numeric: 'auto'}).format(Math.round(seconds / size), unit);
  }
  return e('time', {dateTime: date.toISOString(), title: date.toLocaleString('en-AU')}, text);
}
const statusNames = {open: 'Open', accepted: 'Accepted', fixed: 'Fixed', declined: 'Declined', checked: 'Checked'};
const statusMeaning = {accepted: 'Coming in an update', fixed: 'In Vivid now', declined: 'Not changed', checked: 'Looked at'};
const statusOf = report => Object.hasOwn(statusNames, report.status) ? report.status : 'open';
const stateChip = report => e(`span.state.state-${statusOf(report)}`, statusNames[statusOf(report)]);
// What was decided, in a line: the wording used when it isn't theirs, or why not.
function outcome(report, names, code) {
  const status = statusOf(report);
  if (status === 'open') return null;
  if (report.superseded) return [e('span.outcome', 'Changed again since')];
  const wording = report.decision?.wording;
  const different = typeof wording === 'string' && wording && wording !== report.suggestion;
  return [
    e('span.outcome', statusMeaning[status], different ? ' as' : report.decision?.reason ? ':' : ''),
    different ? e('span.item-new', {lang: code}, chipped(wording, names)) : null,
    status === 'declined' && report.decision?.reason ? e('span.item-note', String(report.decision.reason)) : null,
  ];
}
async function loadRaised() {
  const language = state.language;
  if (!language) return;
  let items = null;
  try {
    const response = await fetch(`/api/raised?language=${encodeURIComponent(language.code)}`);
    if (response.status === 401) return sessionEnded();
    if (response.ok) items = (await response.json()).items;
  } catch { /* shown as not loaded */ }
  if (state.language !== language) return;
  const before = state.raisedById;
  state.raisedFailed = !Array.isArray(items);
  state.raised = (items ?? []).filter(item => item && typeof item.id === 'string' && isLogin(item.login) && state.byId.has(item.id));
  state.raisedById = new Map();
  for (const item of state.raised) state.raisedById.set(item.id, [...(state.raisedById.get(item.id) ?? []), item]);
  for (const id of new Set([...before.keys(), ...state.raisedById.keys()])) paintRow(id);
  if (state.view === 'raised') renderRaised();
  const slot = document.querySelector('#editor .raised-slot');
  if (slot && state.open) slot.replaceChildren(...raisedFor(state.open.id));
}
// What a report says, the same in Raised, the editor and the review.
function reportBody(report, names, code) {
  const current = typeof report.current === 'string' ? report.current : currentOf(report.id, report.form);
  return [
    report.type === 'wording'
      ? [e('p.item-was', {lang: code}, chipped(current, names)), e('p.item-new', {lang: code}, chipped(String(report.suggestion ?? ''), names))]
      : [e('p.item-now', {lang: code}, chipped(current, names)), e('p.item-reason', reasonNames.get(report.reason) ?? 'Something’s off')],
    report.note ? e('p.item-note', String(report.note)) : null,
  ];
}
function raisedFor(id) {
  const reports = state.raisedById.get(id) ?? [];
  if (!reports.length) return [];
  const string = state.byId.get(id);
  return [e('p.label', 'Already raised'), e('ul.raised-mini', reports.slice(0, 4).map(report => e('li',
    e('p.report-by', avatar(report, 18), handle(report.login), when(report.at), stateChip(report)),
    report.type === 'wording' ? e('p.item-new', {lang: state.language.code}, chipped(String(report.suggestion ?? ''), fillNames(englishOf(string, report.form)))) : e('p.item-reason', reasonNames.get(report.reason) ?? 'Something’s off'),
    report.note ? e('p.item-note', String(report.note)) : null,
    outcome(report, fillNames(englishOf(string, report.form)), state.language.code)))),
  reports.length > 4 ? e('p.where', `And ${reports.length - 4} more in Raised.`) : null];
}
function renderRaised() {
  const code = state.language.code;
  const shelfOf = item => item.status === 'checked' ? 'fixed' : statusOf(item);
  const filters = [['all', 'Everything'], ...['open', 'accepted', 'fixed', 'declined'].map(status => [status, statusNames[status]])]
    .map(([value, label]) => [value, label, value === 'all' ? state.raised.length : state.raised.filter(item => shelfOf(item) === value).length])
    .filter(([value, , number]) => value === 'all' || number);
  if (!filters.some(([value]) => value === state.raisedShow)) state.raisedShow = 'all';
  $('raised-tabs').replaceChildren(...filters.map(([value, label, number]) =>
    e('button', {type: 'button', data: {show: value}, 'aria-pressed': String(state.raisedShow === value)}, label, e('span', number.toLocaleString('en-AU')))));
  const shown = state.raised.filter(item => state.raisedShow === 'all' || shelfOf(item) === state.raisedShow);
  if (!shown.length) {
    $('raised').replaceChildren(e('p.list-empty', state.raisedFailed ? 'What’s been raised didn’t load. ' : state.raised.length ? 'Nothing here.' : `Nothing has been raised for ${state.language.name} yet.`,
      state.raisedFailed ? e('button.text-button', {type: 'button', on: {click: loadRaised}}, 'Try again') : null));
    return;
  }
  $('raised').replaceChildren(...shown.map(report => {
    const string = state.byId.get(report.id);
    const names = fillNames(englishOf(string, report.form));
    return e('article.report',
      avatar(report, 32),
      e('div.report-main',
        e('p.report-by', handle(report.login), when(report.at), stateChip(report)),
        e('button.report-en', {type: 'button', title: 'Fix this text', on: {click: event => openEditor(report.id, report.form, event.currentTarget)}}, chipped(englishOf(string, report.form), names)),
        reportBody(report, names, code),
        outcome(report, names, code)));
  }));
}

// ---------------------------------------------------------------- sending

const errorText = {
  signed_out: 'Your sign-in ended. Sign in again to send. Everything is still here.',
  slow_down: 'That’s a lot in a short time. Wait a few minutes, then send again.',
  crowdin: 'That didn’t go through just now. Try again in a moment.',
  unavailable: 'Sending isn’t available just now. Try again in a moment.',
  sign_in_unavailable: 'Sign-in isn’t available right now. Try again later.',
  too_large: 'That’s too much to send in one go. Shorten a note or remove a few, then send again.',
  too_many: 'That was too many at once. Send again.',
  empty: 'There’s nothing to send yet.',
  language: 'This language can’t be sent just now. Reload the page and try again.',
  note: 'A note is too long or has characters that can’t be sent. Keep notes under 500 characters.',
  changed: 'Some text has changed in Vivid since you opened this page. Reload and try again.',
  repeated: 'The same text is in your list twice. Remove one and send again.',
  suggestion: 'One fix can’t be used as it is. Edit it and send again.',
  same: 'One fix is the same as what Vivid already says. Remove it and send again.',
  reason: 'One problem needs a reason. Edit it and send again.',
  account: 'This browser is signed in to GitHub as someone else now. Check the name at the top, then send again.',
  offline: 'That didn’t reach us. Check your connection and send again. Everything is still here.',
};
const fallbackError = 'Something went wrong on our side. Everything is still here, so try again.';
const quoted = id => { const string = state.byId.get(id); const text = string ? englishOf(string, 'other') : ''; return text ? `“${text.length > 60 ? `${text.slice(0, 57)}…` : text}”` : 'One line'; };
function sendError(data = {}) {
  const own = data.id && [...state.fixes.values()].some(fix => fix.id === data.id);
  if (!own) return {text: errorText[data.error] ?? fallbackError};
  const name = quoted(data.id);
  const text = {
    changed: `${name} has changed in Vivid since you wrote this. Remove it and send the rest.`,
    suggestion: `${name} can’t be used as it is. ${data.problem ? problemText(data.problem, englishOf(state.byId.get(data.id), 'other')) : 'Edit it and send again.'}`,
    refused: `${name} was turned down by our translation service. Edit it, or remove it and send the rest.`,
    same: `${name} is the same as what Vivid already says. Remove it and send the rest.`,
    reason: `${name} needs a reason. Edit it and send again.`,
    note: `${name} needs a note that says what’s wrong, in under 500 characters.`,
    repeated: `${name} is in your list twice. Remove one and send again.`,
  }[data.error] ?? errorText[data.error] ?? fallbackError;
  return {text, id: data.id, removable: ['changed', 'same', 'refused', 'repeated'].includes(data.error)};
}
// What's open and half-typed, so a trip to GitHub and back loses nothing.
const stash = what => ({what, editor: state.open ? {...state.open, drafts: [...state.drafts]} : null});
function signIn(what) {
  saved.write('pending', state.stashed ?? stash(what));
  location.assign(`/auth/github?return=${encodeURIComponent(location.pathname)}`);
}
const closeButton = dialog => e('button.icon-button', {type: 'button', 'aria-label': 'Close', on: {click: () => dialog.close()}}, icon('xmark'));

function openReview(message) {
  if (state.open) closeEditor({focus: false});
  renderReview(message);
  if (!$('review').open) $('review').showModal();
}
// Clears what was sent from what's stored and what's open, unless it has been
// rewritten since, here or in another tab.
const sameFix = (one, other) => ['type', 'suggestion', 'reason', 'note'].every(name => (one[name] ?? '') === (other[name] ?? ''));
function clearSent(code, sent) {
  const wasSent = item => { const fix = sent.get(slotOf(item.id, item.form)); return Boolean(fix) && sameFix(fix, item); };
  const stored = saved.read(`fixes:${code}`, {});
  const items = (Array.isArray(stored.items) ? stored.items : []).filter(item => !wasSent(item));
  if (items.length || stored.note) saved.write(`fixes:${code}`, {...stored, items});
  else saved.remove(`fixes:${code}`);
  if (state.language?.code !== code) return;
  const before = new Map(state.fixes);
  for (const [slot, item] of before) if (wasSent(item)) state.fixes.delete(slot);
  state.undo = null;
  repaintAll(before);
  renderTray();
}
function takeStoredFixes() {
  const before = state.fixes;
  state.changedElsewhere = false;
  loadFixes();
  state.undo = null;
  repaintAll(before);
  renderTray();
}
async function sendAll() {
  const total = state.fixes.size;
  const {code} = state.language;
  const sent = state.fixes;
  // Back can lead to another language, or to this one loaded afresh, while
  // an answer is on its way. What was saved is still cleared from this
  // language, and nothing else is sent.
  const isHere = () => state.language?.code === code && state.fixes === sent;
  const status = $('review').querySelector('.dialog-status');
  const bar = e('progress', {max: total, value: 0, 'aria-label': 'Sending'});
  for (const control of $('review').querySelectorAll('button, textarea')) control.disabled = true;
  status.className = 'dialog-status is-good';
  status.setAttribute('role', 'status');
  status.replaceChildren(e('span', sending.progress(0, total)), bar);
  state.sendingNow = true;
  state.changedElsewhere = false;
  let done = 0;
  let failure = null;
  while (state.fixes.size) {
    const batch = [...state.fixes.values()].slice(0, limits.items);
    const result = await post('/api/suggestions', {language: code, as: state.user?.login,
      items: batch.map(fix => ({id: fix.id, form: fix.form, type: fix.type, ...(fix.type === 'wording' ? {suggestion: fix.suggestion} : {reason: fix.reason}), ...(fix.note ? {note: fix.note} : {})}))});
    const kept = result.status === 201 || result.status === 207 ? (Array.isArray(result.data.saved) ? result.data.saved : []) : [];
    const slots = new Set(kept.map(item => slotOf(item.id, item.form ?? undefined)));
    if (slots.size) clearSent(code, new Map(batch.map(fix => [slotOf(fix.id, fix.form), fix]).filter(([slot]) => slots.has(slot))));
    done += slots.size;
    if (!isHere()) break;
    status.firstChild.textContent = sending.progress(done, total);
    bar.value = done;
    if (result.status !== 201 || !kept.length) { failure = result; break; }
  }
  state.sendingNow = false;
  if (!isHere()) return;
  if (state.changedElsewhere) takeStoredFixes();
  if (done) loadRaised();
  if (!failure) return renderReview(null, {count: done});
  if (failure.status === 401) { state.user = null; renderAccount(); }
  if (failure.data.error === 'account') { state.user = (await getJSON('/api/session').catch(() => null))?.user ?? state.user; renderAccount(); }
  const message = sendError(failure.data);
  renderReview({...message, text: (done ? sending.partly(done) : '') + message.text, signIn: failure.status === 401});
}
function renderReview(message, sent) {
  const dialog = $('review');
  const code = state.language.code;
  if (sent) {
    dialog.replaceChildren(e('div.thanks',
      e('h2', {id: 'review-title', tabIndex: -1}, 'Thank you'),
      e('p', {role: 'status'}, sending.thanks(sent.count)),
      e('div.dialog-actions',
        e('button.pill.pill-quiet', {type: 'button', on: {click() { dialog.close(); state.view = 'raised'; savePlace(); renderView(); }}}, sending.seeRaised),
        e('button.pill', {type: 'button', on: {click: () => dialog.close()}}, 'Done'))));
    dialog.querySelector('h2').focus();
    return;
  }
  const fixes = [...state.fixes.values()];
  const status = e('p.dialog-status', {role: 'alert'}, message?.text ?? '');
  if (message?.good) status.classList.add('is-good');
  const needsSignIn = message?.signIn || !state.user;
  const send = e('button.pill', {type: 'button', disabled: !fixes.length, on: {click: () => needsSignIn ? signIn('review') : sendAll()}}, needsSignIn ? 'Sign in with GitHub' : 'Send');
  const item = fix => {
    const string = state.byId.get(fix.id);
    const slot = slotOf(fix.id, fix.form);
    const remove = e('button.text-button', {type: 'button', on: {click() { changeFixes(() => state.fixes.delete(slot)); renderReview(); $('review').querySelector('h2').focus(); }}}, 'Remove');
    if (!string) return e('li', e('p.item-en', 'This text is no longer in Vivid.'), e('div.item-actions', remove));
    const names = fillNames(englishOf(string, fix.form));
    return e(`li${message?.id === fix.id ? '.is-trouble' : ''}`,
      e('p.item-en', chipped(englishOf(string, fix.form), names), fix.form && formsOf(fix.id).length > 1 ? e('span.item-form', formNames[fix.form] ?? fix.form) : null),
      reportBody({...fix, current: currentOf(fix.id, fix.form)}, names, code),
      e('div.item-actions', e('button.text-button', {type: 'button', on: {click() { state.backToReview = true; dialog.close(); openEditor(fix.id, fix.form); }}}, 'Edit'), remove));
  };
  dialog.replaceChildren(
    e('div.dialog-head', e('h2', {id: 'review-title', tabIndex: -1}, fixes.length ? `${count(fixes.length, 'fix', 'fixes')} for ${state.language.name}` : 'Nothing to send'), closeButton(dialog)),
    e('div.dialog-body', fixes.length ? e('ul.items', fixes.map(item)) : e('p.dialog-empty', 'Fixes you add will collect here.')),
    e('div.dialog-foot',
      status,
      fixes.length ? e('p.public', sending.before) : null,
      e('div.dialog-actions', message?.removable ? e('button.pill.pill-quiet', {type: 'button', on: {click() { changeFixes(() => { for (const [slot, fix] of [...state.fixes]) if (fix.id === message.id) state.fixes.delete(slot); }); renderReview(); }}}, 'Remove it') : null, send)));
}

// ---------------------------------------------------------------- review

// The owner's view: everything people raised, in every language, settled here.
const review = {items: [], failed: false, loaded: false, status: 'open', language: 'all', selected: null, choice: null, wording: '', reason: '', last: null, message: '', busy: false, order: [], used: null, visit: 0};
const reviewText = {
  suggestion: 'That wording can’t be used as it is.',
  same: 'Vivid already says exactly that. Change the wording, or decline this one.',
  conflict: 'Different wording is already accepted for this text. Reopen that one first, or decline this one.',
  decided: 'This was settled in another window. The list has been refreshed.',
  gone: 'This report isn’t there any more. The list has been refreshed.',
  changed: 'This text isn’t in Vivid any more, so there’s nothing to change. Decline it.',
  refused: 'That wording was refused when it was saved. Try different wording.',
  note: 'That reason is too long or has characters that can’t be saved. Keep it under 500 characters.',
  slow_down: 'That’s a lot in a short time. Wait a moment, then try again.',
  crowdin: 'That didn’t go through just now. Try again in a moment.',
  unavailable: 'Deciding isn’t available just now. Try again in a moment.',
  offline: 'That didn’t reach us. Check your connection and try again.',
};
const groupKey = item => `${item.language}\n${item.id}\n${item.form ?? ''}`;
const isOpen = item => item.status === 'open';
const shelf = item => item.status === 'checked' ? 'fixed' : statusOf(item);
const languageOf = code => state.index.languages.find(language => language.code === code);
function reviewGroups() {
  const groups = new Map();
  for (const item of review.items) {
    if (!groups.has(groupKey(item))) groups.set(groupKey(item), []);
    groups.get(groupKey(item)).push(item);
  }
  return groups;
}
const chosenReport = () => review.items.find(item => item.report === review.choice) ?? null;
function chooseReport(item) {
  review.choice = item?.report ?? null;
  review.selected = item ? groupKey(item) : null;
  review.wording = item ? item.decision?.wording ?? (item.type === 'wording' ? String(item.suggestion ?? '') : String(item.current ?? '')) : '';
  review.reason = '';
}
function selectGroup(key, {keep = false} = {}) {
  const items = reviewGroups().get(key);
  if (!items) { chooseReport(null); return; }
  if (keep && items.some(item => item.report === review.choice)) return;
  chooseReport(items.find(isOpen) ?? items[0]);
}
// Which screen shows a piece of text, worked out once by drawing each screen
// with stand-in text and artwork.
function screensUsing(id) {
  if (!review.used) {
    review.used = new Map();
    for (const device of ['phone', 'tv']) {
      for (const page of pages) {
        if (!page[device]) continue;
        const stand = {e, icon, img: () => e('span'), t: (key, {file = mainFile} = {}) => {
          const string = state.byKey.get(`${file}\0${key}`);
          if (string && !review.used.has(string.id)) review.used.set(string.id, {page, device});
          return e('span');
        }};
        try { page[device](stand); } catch { /* a screen that can't be drawn this way is left out */ }
      }
    }
  }
  return review.used.get(id);
}
async function loadReview() {
  let items = null;
  try {
    const response = await fetch('/api/review');
    if (response.status === 401) { sessionEnded(); return false; }
    if (response.status === 403) { state.user.admin = false; renderAccount(); return false; }
    if (response.ok) items = (await response.json()).items;
  } catch { /* shown as not loaded */ }
  review.failed = !Array.isArray(items);
  review.loaded = true;
  if (!review.failed) review.items = items.filter(item => item && Number.isSafeInteger(item.report) && typeof item.id === 'string' && isLogin(item.login) && state.byId.has(item.id) && languageOf(item.language));
  renderAccount();
  return !review.failed;
}
function reviewRow(key, items) {
  const first = items[0];
  const string = state.byId.get(first.id);
  const names = fillNames(englishOf(string, first.form));
  const open = items.filter(isOpen);
  const shown = (open.length ? open : items);
  const one = shown.length === 1 ? shown[0] : null;
  return e('button.review-row', {type: 'button', data: {key}, 'aria-current': String(review.selected === key)},
    e('span.review-en', chipped(englishOf(string, first.form), names), first.form && isForms(string.en) ? e('span.item-form', formNames[first.form] ?? first.form) : null),
    one
      ? one.type === 'wording'
        ? [e('span.item-was', {lang: first.language}, chipped(String(one.current ?? ''), names)), e('span.item-new', {lang: first.language}, chipped(String(one.decision?.wording ?? one.suggestion ?? ''), names))]
        : [e('span.item-now', {lang: first.language}, chipped(String(one.current ?? ''), names)), e('span.item-reason', reasonNames.get(one.reason) ?? 'Something’s off')]
      : [e('span.item-now', {lang: first.language}, chipped(String(first.current ?? ''), names)), e('span.review-many', `${shown.length} people raised this`)],
    e('span.review-meta', e('span', languageOf(first.language).english), e('span', [...new Set(items.map(item => `@${item.login}`))].join(', ')), when(first.at),
      [...new Set(items.map(shelf))].map(status => e(`span.state.state-${status}`, statusNames[status]))));
}
function renderReviewPage() {
  renderAccount();
  const groups = reviewGroups();
  const inLanguage = items => review.language === 'all' || items[0].language === review.language;
  const tab = (group, value, label, number) => e('button', {type: 'button', data: {[group]: value}, 'aria-pressed': String(review[group] === value)}, label, e('span', number.toLocaleString('en-AU')));
  const counted = status => [...groups.values()].filter(items => inLanguage(items) && items.some(item => shelf(item) === status)).length;
  const languages = [...new Set(review.items.map(item => item.language))].map(languageOf);
  $('review-tabs').replaceChildren(
    ...['open', 'accepted', 'fixed', 'declined'].map(status => tab('status', status, statusNames[status], counted(status))),
    e('span.rail-group', 'Language'),
    tab('language', 'all', 'All languages', [...groups.values()].filter(items => items.some(item => shelf(item) === review.status)).length),
    ...languages.map(language => tab('language', language.code, language.english, [...groups.values()].filter(items => items[0].language === language.code && items.some(item => shelf(item) === review.status)).length)));
  const shown = [...groups].filter(([, items]) => inLanguage(items) && items.some(item => shelf(item) === review.status));
  review.order = shown.map(([key]) => key);
  if (review.selected && !groups.has(review.selected)) chooseReport(null);
  if (!review.selected && shown.length && wide.matches) selectGroup(shown[0][0]);
  const accepted = review.items.filter(item => item.status === 'accepted').length;
  $('review-next').textContent = accepted ? `${count(accepted, 'accepted fix', 'accepted fixes')} will go into the next update.` : '';
  const undoBar = $('review-undo');
  undoBar.hidden = !review.last;
  undoBar.replaceChildren(...(review.last ? [e('span', review.last.text), e('button.text-button', {type: 'button', disabled: review.busy, on: {click: undoDecision}}, 'Undo')] : []));
  const empty = review.failed ? 'The reports didn’t load.' : !review.loaded ? 'Loading…'
    : review.status === 'open' ? review.items.some(isOpen) ? 'Nothing open in this language.' : 'Nothing is open. You’re all caught up.' : 'Nothing here.';
  $('review-list').replaceChildren(...(shown.length ? shown.map(([key, items]) => reviewRow(key, items))
    : [e('p.list-empty', empty, ' ', review.failed ? e('button.text-button', {type: 'button', on: {async click() { await loadReview(); renderReviewPage(); }}}, 'Try again') : null)]));
  renderDecide();
}
function renderDecide() {
  const panel = $('decide');
  const item = chosenReport();
  document.body.classList.toggle('is-editing', Boolean(item));
  if (!item) {
    panel.removeAttribute('tabindex');
    panel.replaceChildren(e('div.editor-empty', e('h2', 'Nothing chosen'), e('p', review.items.some(isOpen) ? 'Choose a report to settle it.' : 'Nothing is open. You’re all caught up.')));
    return;
  }
  panel.tabIndex = -1;
  const items = reviewGroups().get(review.selected) ?? [item];
  const string = state.byId.get(item.id);
  const english = englishOf(string, item.form);
  const names = fillNames(english);
  const code = item.language;
  const fills = placeholders(english);
  const open = isOpen(item);
  const taken = items.find(other => other.report !== item.report && other.status === 'accepted');
  const problem = e('p.problem', {id: 'decide-problem', role: 'status', 'aria-live': 'polite'});
  const accept = e('button.pill', {type: 'button', on: {click: () => decide('accept')}}, 'Accept');
  const decline = e('button.pill.pill-quiet', {type: 'button', disabled: review.busy, on: {click: () => decide('decline')}}, 'Decline');
  const field = e('textarea', {id: 'decide-text', lang: code, rows: 1, value: review.wording, spellcheck: true, autocapitalize: 'off', maxLength: limits.suggestion + 200, 'aria-describedby': 'decide-problem',
    on: {input() { review.wording = field.value; grow(field); changed(); }}});
  const look = e('div.decide-look');
  const changed = () => {
    const text = review.wording.replace(/\r\n?/g, '\n').trim();
    const trouble = checkSuggestion(english, text, {form: item.form});
    const clash = taken && taken.decision?.wording !== text;
    problem.textContent = trouble ? problemText(trouble, english) : clash ? reviewText.conflict : '';
    accept.disabled = review.busy || Boolean(trouble) || Boolean(clash);
    for (const span of look.querySelectorAll('.tx.is-open')) span.textContent = fill(text || String(item.current ?? ''), span.fillWith);
  };
  const reasonField = e('input', {type: 'text', value: review.reason, maxLength: limits.note, placeholder: 'Reason for declining (optional, anyone can read it)', 'aria-label': 'Reason for declining (optional, anyone can read it)', on: {input() { review.reason = reasonField.value; }}});
  const choice = other => e('button.choice', {type: 'button', 'aria-pressed': String(other.report === item.report), disabled: review.busy, on: {click() { chooseReport(other); review.message = ''; renderDecide(); }}},
    e('span.report-by', avatar(other, 20), e('span.handle', `@${other.login}`), when(other.at), stateChip(other)),
    other.type === 'wording' ? e('span.item-new', {lang: code}, chipped(String(other.suggestion ?? ''), names)) : e('span.item-reason', reasonNames.get(other.reason) ?? 'Something’s off'),
    other.note ? e('span.item-note', String(other.note)) : null,
    outcome(other, names, code));
  const others = items.filter(other => other.report !== item.report && isOpen(other)).length;
  panel.replaceChildren(
    e('div.editor-head', e('span', `${languageOf(code).english} · ${state.areaNames.get(string.area) ?? ''}`), e('button.icon-button', {type: 'button', 'aria-label': 'Close', on: {click() { chooseReport(null); review.message = ''; renderReviewPage(); }}}, icon('xmark'))),
    e('div.editor-body',
      review.message ? e('p.dialog-status', {role: 'alert'}, review.message) : null,
      e('p.label', 'English'),
      e('p.english', {lang: 'en'}, chipped(english, names)),
      string.note ? [e('p.label', 'Where it’s used'), e('p.where', string.note)] : null,
      e('p.label', 'In Vivid now'),
      e('p.now', {lang: code}, chipped(String(item.current ?? ''), names)),
      e('p.label', items.length > 1 ? `${items.length} people raised this. Choose one.` : 'Raised by'),
      e('div.choices', items.map(choice)),
      open ? [
        e('label.label', {for: 'decide-text'}, 'Wording to use'),
        field,
        fills.length ? e('div.fills', e('span', 'Vivid fills these in. Keep them in the wording.'), e('div', fills.map(fillItem => e('span.fill-button', e('code', fillItem.text), names.get(fillItem.id))))) : null,
        problem,
        reasonField,
        taken && others >= 0 ? e('p.where', `“${taken.decision?.wording ?? ''}” is already accepted for this text.`) : null,
      ] : null,
      look),
    e('div.editor-foot', open ? [decline, accept] : e('button.pill.pill-quiet', {type: 'button', disabled: review.busy, on: {click: () => decide('reopen')}}, 'Reopen')));
  if (open) { changed(); requestAnimationFrame(() => grow(field)); }
  showLook(item, look, changed);
}
// A small live look at the text on a screen that uses it.
async function showLook(item, slot, refresh) {
  const used = screensUsing(item.id);
  if (!used) return;
  let translations;
  try { translations = await getJSON(`/data/${item.language}.json`); } catch { return; }
  if (!slot.isConnected) return;
  const device = drawScreen(used.device, used.page[used.device], translations, item.language, false);
  device.setAttribute('aria-hidden', 'true');
  slot.classList.add(`decide-look-${used.device}`);
  slot.replaceChildren(e('p.label', `On ${used.device === 'tv' ? 'Apple TV' : 'iPhone'}, ${used.page.name}`), device);
  const spans = [...device.querySelectorAll('.tx')].filter(span => span.dataset.slot.split('/')[0] === item.id && (span.dataset.slot.split('/')[1] ?? item.form ?? '') === (item.form ?? ''));
  for (const span of spans) span.classList.add('is-open');
  if (isOpen(item)) refresh();
  else for (const span of spans) span.textContent = fill(item.decision?.wording ?? String(item.current ?? ''), span.fillWith);
  setTimeout(() => {
    const span = spans[0];
    const scroller = span?.closest('.scroll, .popover-list, .tvs-pane');
    if (scroller) scroller.scrollTop += (span.getBoundingClientRect().top - scroller.getBoundingClientRect().top - scroller.getBoundingClientRect().height * 0.4) / (Number(span.closest('.app')?.style.zoom) || 1);
  }, 120);
}
async function decide(action) {
  const item = chosenReport();
  if (!item || review.busy || (action === 'reopen') === isOpen(item)) return;
  const wording = review.wording.replace(/\r\n?/g, '\n').trim();
  review.busy = true;
  review.message = '';
  for (const control of $('decide').querySelectorAll('button, textarea, input')) control.disabled = true;
  const result = await post('/api/review', {report: item.report, action, ...(action === 'accept' ? {wording} : {}), ...(action === 'decline' && review.reason.trim() ? {reason: review.reason.trim()} : {})});
  review.busy = false;
  if ($('review-page').hidden) return;
  if (result.status === 401) return sessionEnded();
  if (result.status === 403) { state.user.admin = false; renderAccount(); history.replaceState(null, '', '/'); return route(); }
  if (!result.ok || !result.data?.item) {
    const code = result.data?.error;
    review.message = code === 'suggestion' && result.data.problem ? problemText(result.data.problem, englishOf(state.byId.get(item.id), item.form))
      : code === 'conflict' && result.data.wording ? `“${result.data.wording}” is already accepted for this text. Reopen that one first, or decline this one.` : reviewText[code] ?? fallbackError.replace('Everything is still here, so try', 'Try');
    if (code === 'decided' || code === 'gone') { await loadReview(); selectGroup(review.selected); }
    return renderReviewPage();
  }
  const order = review.order;
  const at = order.indexOf(review.selected);
  review.items = review.items.map(other => other.report === item.report ? {...other, ...result.data.item} : other);
  if (action === 'reopen') {
    if (review.last?.report === item.report) review.last = null;
    chooseReport(review.items.find(other => other.report === item.report));
    return renderReviewPage();
  }
  review.last = {report: item.report, text: action === 'accept' ? `Accepted “${wording}”.` : 'Declined.'};
  const groups = reviewGroups();
  const left = (groups.get(review.selected) ?? []).filter(isOpen);
  if (left.length) {
    chooseReport(left[0]);
    if (action === 'accept') review.message = `${left.length === 1 ? 'One other report' : `${left.length} other reports`} for this text ${left.length === 1 ? 'is' : 'are'} still open. Decline ${left.length === 1 ? 'it' : 'them'} if this settles it.`;
  } else {
    const next = [...order.slice(at + 1), ...order.slice(0, Math.max(at, 0))].find(key => groups.get(key)?.some(isOpen));
    if (next) selectGroup(next); else chooseReport(null);
  }
  renderReviewPage();
  if (review.choice) (wide.matches ? document.querySelector('#review-list [aria-current=true]') : $('decide'))?.focus({preventScroll: !wide.matches});
}
async function undoDecision() {
  const last = review.last;
  const item = last && review.items.find(other => other.report === last.report);
  if (!item || review.busy) return;
  chooseReport(item);
  await decide('reopen');
  if (!review.message) review.last = null;
  renderReviewPage();
}
function moveReview(step) {
  if (!review.order.length) return;
  const at = review.order.indexOf(review.selected);
  const key = review.order[Math.min(review.order.length - 1, Math.max(0, at < 0 ? 0 : at + step))];
  review.message = '';
  selectGroup(key, {keep: true});
  renderReviewPage();
  const row = document.querySelector('#review-list [aria-current=true]');
  row?.focus();
  row?.scrollIntoView({block: 'nearest'});
}
async function showReviewPage() {
  const visit = ++state.visit;
  if (state.open) closeEditor({focus: false});
  for (const dialog of document.querySelectorAll('dialog[open]')) dialog.close();
  state.language = null;
  state.translations = null;
  notice('');
  document.title = 'Review · Vivid translations';
  $('gate').hidden = true;
  $('choose').hidden = true;
  $('language').hidden = true;
  $('review-page').hidden = false;
  document.body.classList.add('is-language');
  document.body.classList.remove('is-editing');
  renderTray();
  renderReviewPage();
  try { await loadStrings(); } catch (error) { if (error.status === 401) sessionEnded(); else notice('The translations didn’t load. Check your connection and reload.'); return false; }
  const ok = await loadReview();
  if (visit !== state.visit) return false;
  if (!state.user?.admin) { history.replaceState(null, '', '/'); route(); return false; }
  if (ok) selectGroup(review.selected, {keep: true});
  renderReviewPage();
  scrollTo(0, 0);
  return false;
}

// ---------------------------------------------------------------- pages

function notice(text) {
  $('notice').textContent = text;
  $('notice').hidden = !text;
}
function renderAccount() {
  const slot = $('account');
  if (!state.user) { slot.replaceChildren(); return; }
  slot.replaceChildren(...(state.user.admin ? [e('a.nav-link.review-link', {href: '/review', data: {link: ''}}, 'Review', review.items.some(isOpen) ? e('span', String(new Set(review.items.filter(isOpen).map(groupKey)).size)) : null)] : []), avatar(state.user, 26), isLogin(state.user.login) ? handle(state.user.login) : e('span.handle', state.user.login),
    e('button.nav-link', {type: 'button', on: {async click() { if (!(await post('/api/sign-out', {})).ok) return notice('You’re still signed in, because that didn’t reach us. Try again.'); state.user = null; state.stashed = null; renderAccount(); showGate(); }}}, 'Sign out'));
}
// The only page someone signed out sees. Nothing typed is thrown away.
function showGate(message) {
  state.stashed = state.language ? stash($('review').open ? 'review' : null) : state.stashed ?? null;
  for (const dialog of document.querySelectorAll('dialog[open]')) dialog.close();
  state.visit++;
  if (state.open) { state.backToReview = false; closeEditor({focus: false}); }
  state.language = null;
  document.title = 'Vivid translations';
  $('choose').hidden = true;
  $('language').hidden = true;
  $('review-page').hidden = true;
  document.body.classList.remove('is-editing');
  $('gate').hidden = false;
  document.body.classList.remove('is-language');
  $('gate-copy').textContent = sending.gate;
  $('gate-promise').textContent = sending.gatePromise;
  $('gate-status').textContent = message ?? '';
  renderTray();
  notice('');
  if (!$('gate-device').firstChild) $('gate-device').replaceChildren(drawScreen('phone', pages[0].phone, {}, 'en', false));
  scrollTo(0, 0);
}
function sessionEnded() {
  if (!state.user && !$('gate').hidden) return;
  state.user = null;
  renderAccount();
  showGate('Your sign-in ended. Sign in again to carry on. Everything you wrote is saved on this device.');
}
let previewTimer = 0;
async function previewLanguage(code) {
  if (!wide.matches) return;
  try {
    const [translations] = await Promise.all([getJSON(`/data/${code}.json`), loadStrings()]);
    if (state.language || $('choose').hidden || $('choose-device').dataset.code === code) return;
    $('choose-device').dataset.code = code;
    $('choose-device').replaceChildren(drawScreen('phone', pages.find(page => page.id === 'settings').phone, translations, code, false));
  } catch (error) { if (error.status === 401) sessionEnded(); }
}
function showChoose() {
  state.visit++;
  if (state.open) closeEditor({focus: false});
  state.language = null;
  state.translations = null;
  document.title = 'Vivid translations';
  $('gate').hidden = true;
  $('language').hidden = true;
  $('choose').hidden = false;
  document.body.classList.remove('is-language');
  renderTray();
  const preferred = navigator.languages?.map(tag => tag.toLowerCase()) ?? [];
  const rank = language => { const at = preferred.findIndex(tag => tag === language.code.toLowerCase() || tag.split('-')[0] === language.code.split('-')[0].toLowerCase()); return at < 0 ? 99 : at; };
  const languages = [...state.index.languages].sort((a, b) => rank(a) - rank(b));
  const show = code => { clearTimeout(previewTimer); previewTimer = setTimeout(() => previewLanguage(code), 90); };
  $('languages').replaceChildren(...languages.map(language => e('a', {href: `/${language.code}`, data: {link: ''}, on: {pointerenter: () => show(language.code), focus: () => show(language.code)}},
    e('span.language-native', {lang: language.code}, language.name), e('span.language-english', language.english), icon('chevron'))));
  if (languages[0] && !$('choose-device').firstChild) previewLanguage(languages[0].code);
  scrollTo(0, 0);
}
async function showLanguage(language, {restore = true} = {}) {
  const visit = ++state.visit;
  clearTimeout(previewTimer);
  if (state.open) closeEditor({focus: false});
  notice('');
  $('gate').hidden = true;
  $('choose').hidden = true;
  $('language').hidden = false;
  document.body.classList.add('is-language');
  $('language').classList.add('is-loading');
  $('language-name').textContent = language.name;
  $('language-name').lang = language.code;
  document.title = `${language.name} · Vivid translations`;
  try {
    const [translations] = await Promise.all([getJSON(`/data/${language.code}.json`), loadStrings()]);
    if (visit !== state.visit) return false;
    state.language = language;
    state.translations = translations;
  } catch (error) {
    if (visit !== state.visit) return false;
    if (error.status === 401) sessionEnded();
    else notice('The translations didn’t load. Check your connection and reload.');
    return false;
  }
  $('language').classList.remove('is-loading');
  loadFixes();
  const place = saved.read(`place:${language.code}`, {});
  state.view = ['list', 'raised'].includes(place.view) ? place.view : 'app';
  state.screen = pages.some(page => page.id === place.screen) ? place.screen : pages[0].id;
  state.device = place.device === 'tv' ? 'tv' : 'phone';
  state.area = state.areaNames.has(place.area) ? place.area : 'all';
  state.query = typeof place.query === 'string' ? place.query : '';
  state.listFor = null;
  state.undo = null;
  state.raised = [];
  state.raisedById = new Map();
  state.raisedFailed = false;
  renderView({restore});
  renderTray();
  loadRaised();
  return true;
}
async function route(options) {
  const code = decodeURIComponent(location.pathname.replace(/^\/|\/$/g, ''));
  if (code === 'review' && state.user?.admin) return showReviewPage();
  $('review-page').hidden = true;
  const language = state.index.languages.find(item => item.code === code);
  if (code && !language) history.replaceState(null, '', '/');
  if (language) return showLanguage(language, options);
  showChoose();
  return false;
}

// ---------------------------------------------------------------- events

document.addEventListener('click', event => {
  const link = event.target.closest?.('a[data-link]');
  if (link && !event.metaKey && !event.ctrlKey && !event.shiftKey && event.button === 0) {
    event.preventDefault();
    if (!state.index || !state.user) return;
    if (link.pathname !== location.pathname) history.pushState(null, '', link.pathname);
    route({restore: true});
    return;
  }
  const text = event.target.closest?.('#device .tx');
  if (text) { const [id, form] = text.dataset.slot.split('/'); openEditor(id, form, text); return; }
  const row = event.target.closest?.('#list .row');
  if (row) { openEditor(row.dataset.id, undefined, row); return; }
  const view = event.target.closest?.('[data-view]');
  if (view) {
    if (view.dataset.view === state.view || !state.language) return;
    if (state.open) closeEditor({focus: false});
    state.view = view.dataset.view;
    savePlace();
    renderView({restore: state.view === 'list'});
    if (state.view === 'raised') loadRaised();
    return;
  }
  const device = event.target.closest?.('#device-switch button');
  if (device) {
    if (device.dataset.device === state.device) return;
    state.device = device.dataset.device;
    renderScreen();
    savePlace();
    return;
  }
  const screen = event.target.closest?.('#screen-tabs button');
  if (screen) {
    if (state.open) closeEditor({focus: false});
    state.screen = screen.dataset.screen;
    savePlace();
    renderScreen();
    return;
  }
  const reviewTab = event.target.closest?.('#review-tabs button');
  if (reviewTab) {
    if (reviewTab.dataset.status) review.status = reviewTab.dataset.status; else review.language = reviewTab.dataset.language;
    review.message = '';
    chooseReport(null);
    renderReviewPage();
    return;
  }
  const reviewRowHit = event.target.closest?.('#review-list .review-row');
  if (reviewRowHit) { review.message = ''; selectGroup(reviewRowHit.dataset.key, {keep: true}); renderReviewPage(); if (!wide.matches) $('decide').focus({preventScroll: true}); return; }
  const show = event.target.closest?.('#raised-tabs button');
  if (show) { state.raisedShow = show.dataset.show; renderRaised(); return; }
  const area = event.target.closest?.('#area-tabs button');
  if (area) {
    state.area = area.dataset.area;
    savePlace({row: null});
    filterList();
    if (listScrolls()) { listToTop(); return; }
    const top = $('view-list').getBoundingClientRect().top + scrollY - 70;
    if (scrollY > top) scrollTo(0, top);
  }
});
document.addEventListener('keydown', event => {
  if (!$('review-page').hidden) {
    const typing = event.target.matches?.('textarea, input');
    if (event.key === 'Enter' && (event.metaKey || event.ctrlKey) && $('decide').contains(event.target)) { event.preventDefault(); if (!$('decide').querySelector('.editor-foot .pill:not(.pill-quiet)')?.disabled) decide('accept'); return; }
    if ((event.key === 'ArrowDown' || event.key === 'ArrowUp') && !typing && !event.metaKey && !event.ctrlKey && !event.altKey) { event.preventDefault(); moveReview(event.key === 'ArrowDown' ? 1 : -1); return; }
    if (event.key === 'Escape' && review.choice && !wide.matches) { chooseReport(null); renderReviewPage(); }
    return;
  }
  if (event.key === 'Escape' && state.open && !document.querySelector('dialog[open]')) { event.preventDefault(); closeEditor(); return; }
  if (event.key === 'Enter' && (event.metaKey || event.ctrlKey) && state.open && $('editor').contains(event.target)) { event.preventDefault(); keepDrafts(); return; }
  if ((event.key === 'Enter' || event.key === ' ') && event.target.matches?.('#device .tx')) { event.preventDefault(); event.target.click(); }
});
$('search').addEventListener('input', () => { state.query = $('search').value; savePlace({row: null}); filterList(); });
$('tray-review').addEventListener('click', () => openReview());
$('tray-undo').addEventListener('click', undo);
$('gate-sign-in').addEventListener('click', () => signIn(null));
$('request-language').href = sending.requestLanguage;
$('review').addEventListener('cancel', event => { if (state.sendingNow) event.preventDefault(); });
$('review').addEventListener('close', () => { if (!state.backToReview && !$('tray').hidden && !$('tray-review').hidden) $('tray-review').focus(); });
$('review').addEventListener('click', event => { if (event.target === $('review') && !state.sendingNow) $('review').close(); });
addEventListener('popstate', () => { if (!state.index || !state.user) return; for (const dialog of document.querySelectorAll('dialog[open]')) dialog.close(); route({restore: true}); });
// Another tab changed this language's fixes.
addEventListener('storage', event => {
  if (!state.language || event.key !== `vivid-translate:fixes:${state.language.code}`) return;
  // A send works through the fixes it started with, then takes these.
  if (state.sendingNow) { state.changedElsewhere = true; return; }
  takeStoredFixes();
  if ($('review').open) renderReview();
});
wide.addEventListener('change', () => { if (state.index && state.user && !$('choose').hidden) previewLanguage(state.index.languages[0].code); });

// ---------------------------------------------------------------- start

const signInText = {
  failed: 'Sign-in didn’t work. Try again. Anything you wrote is still here.',
  cancelled: 'Sign-in was cancelled. Anything you wrote is still here.',
  unavailable: 'Sign-in isn’t available right now. Try again later. Anything you wrote is saved on this device.',
};
async function start() {
  const url = new URL(location.href);
  const signedIn = url.searchParams.get('signin');
  if (signedIn) {
    url.searchParams.delete('signin');
    history.replaceState(null, '', url.pathname + url.search + url.hash);
  }
  let session = null;
  try { session = await (await fetch('/api/session')).json(); } catch { /* treated as signed out */ }
  state.user = session?.user && typeof session.user.login === 'string' ? session.user : null;
  renderAccount();
  if (!state.user) {
    state.stashed = saved.read('pending', null);
    showGate(signedIn ? signInText[signedIn] ?? signInText.failed : session ? '' : 'This didn’t load. Check your connection and reload.');
    return;
  }
  try {
    state.index = await getJSON('/data/index.json');
    state.areaNames = new Map(state.index.areas.map(area => [area.id, area.name]));
  } catch (error) {
    if (error.status === 401) return sessionEnded();
    $('choose').hidden = true;
    notice('The translations didn’t load. Check your connection and reload.');
    return;
  }
  if (state.user.admin && location.pathname !== '/review') loadStrings().then(loadReview).catch(() => {});
  const ready = await route({restore: true});
  const pending = saved.read('pending', null);
  if (!ready) return;
  saved.remove('pending');
  if (!pending) return;
  const editing = pending.editor;
  if (editing && state.byId.has(editing.id)) openEditor(editing.id, editing.form, null, Array.isArray(editing.drafts) ? editing.drafts : []);
  else if (pending.what === 'review' && state.fixes.size) openReview({text: 'You’re signed in. Have a last look, then send.', good: true});
}
start();
