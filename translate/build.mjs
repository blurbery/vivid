// Turns Vivid's String Catalogs into the data the translation site reads, and
// copies the site next to it. Nothing here is written back to the app.
//
// VIVID_SOURCE points at another checkout, to preview a language that isn't
// on this branch yet.
import {cp, mkdir, readFile, readdir, rm, writeFile} from 'node:fs/promises';
import {createHash} from 'node:crypto';
import {join, relative, resolve} from 'node:path';
import {fileURLToPath} from 'node:url';

const root = fileURLToPath(new URL('.', import.meta.url));
const source = resolve(process.env.VIVID_SOURCE || join(root, '..'));
const output = join(root, '.build', 'assets');
const app = join(source, 'iosApp');

const skipped = new Set(['build', 'DerivedData', 'SourcePackages', 'node_modules', 'Tests']);
async function files(directory, extension) {
  const found = [];
  for (const entry of await readdir(directory, {withFileTypes: true})) {
    if (entry.name.startsWith('.') || skipped.has(entry.name)) continue;
    const path = join(directory, entry.name);
    if (entry.isDirectory()) found.push(...await files(path, extension));
    else if (entry.name.endsWith(extension)) found.push(path);
  }
  return found.sort();
}

// Where a string is shown, from the folder of the code that uses it. The
// first match wins, so narrower paths come first.
export const areas = [
  ['home', 'Home', /Screens\/Home\/|tvOS\/Screens\/Home/],
  ['title', 'Films and series', /Screens\/(?:tvOS\/)?Detail\/|Screens\/People\/|Trailers?\//],
  ['player', 'Player', /Screens\/Player\/|\/Playback\/|Prism/],
  ['settings', 'Settings', /Screens\/Settings\//],
  ['calendar', 'Calendar', /Calendar/],
  ['search', 'Search and requests', /Screens\/(?:Search|Requests)\/|Seerr/],
  ['library', 'Library', /Screens\/(?:Browse|Collections|Personal|Recommendations|Libraries)\//],
  ['downloads', 'Downloads', /Downloads?\/|DownloadsActivity/],
  ['account', 'Sign-in and profiles', /Screens\/(?:Auth|Profiles|Servers|Setup|Onboarding)\/|SignIn|Login/],
  ['system', 'Widgets, Siri and Top Shelf', /TopShelf|AppIntents|Widget|Notifications?/],
  ['services', 'Plugins and syncing', /MDBList|Simkl|Trakt|OpenSubtitles/],
  ['reports', 'Diagnostics', /Diagnostics|AppHealth|MetricKit/],
  ['messages', 'Messages and errors', /./],
];

// Swift string literals in a file, with each \(…) as one gap.
export function literals(text) {
  const found = [];
  const read = start => {
    let value = '', index = start;
    while (index < text.length) {
      const character = text[index];
      if (character === '"') return {value, end: index + 1};
      if (character === '\n') return null;
      if (character !== '\\') { value += character; index++; continue; }
      const next = text[index + 1];
      if (next === '(') {
        let depth = 1;
        index += 2;
        while (index < text.length && depth) {
          if (text[index] === '"') { const inner = read(index + 1); if (!inner) return null; index = inner.end; continue; }
          if (text[index] === '(') depth++;
          if (text[index] === ')') depth--;
          index++;
        }
        value += '\0';
        continue;
      }
      const unicode = next === 'u' ? /^\\u\{([0-9a-f]+)\}/i.exec(text.slice(index, index + 14)) : null;
      if (unicode) { value += String.fromCodePoint(parseInt(unicode[1], 16)); index += unicode[0].length; continue; }
      value += {n: '\n', t: '\t', r: '\r'}[next] ?? next;
      index += 2;
    }
    return null;
  };
  for (let index = 0; index < text.length; index++) {
    if (text.startsWith('//', index)) { index = text.indexOf('\n', index); if (index < 0) break; continue; }
    if (text[index] !== '"') continue;
    if (text.startsWith('"""', index)) { const end = text.indexOf('"""', index + 3); if (end < 0) break; index = end + 2; continue; }
    const literal = read(index + 1);
    if (!literal) continue;
    if (literal.value) found.push(literal.value);
    index = literal.end - 1;
  }
  return found;
}
export const shape = key => key.replace(/%(?:%|(?:\d+\$)?(?:\.\d+)?(?:ll|l)?[@dfus])/g, match => match === '%%' ? '%' : '\0');

const plain = unit => unit?.stringUnit?.value;
function forms(localization) {
  const plural = localization?.variations?.plural;
  return plural ? Object.fromEntries(Object.entries(plural).map(([form, unit]) => [form, plain(unit)])) : undefined;
}

export async function build({log = console.log} = {}) {
  const swift = await readFile(join(app, 'iosApp', 'Theme', 'VividAppLanguage.swift'), 'utf8');
  const cases = new Map([...swift.matchAll(/^    case (\w+) = "([^"]+)"/gm)].map(match => [match[1], match[2]]));
  const native = new Map([...swift.matchAll(/case \.(\w+): "([^"]+)"/g)].map(match => [match[1], match[2]]));
  const languages = [...cases].filter(([, code]) => code !== 'en').map(([name, code]) => ({
    code, name: native.get(name), english: new Intl.DisplayNames('en', {type: 'language'}).of(code),
  }));
  if (!languages.length || languages.some(language => !language.name)) throw new Error('The languages in VividAppLanguage.swift could not be read.');

  const uses = new Map();
  let order = 0;
  for (const path of await files(app, '.swift')) {
    const name = relative(source, path);
    for (const value of literals(await readFile(path, 'utf8'))) {
      if (!uses.has(value)) uses.set(value, []);
      uses.get(value).push({name, order: order++});
    }
  }

  const strings = [];
  const translations = Object.fromEntries(languages.map(({code}) => [code, {}]));
  for (const path of await files(app, '.xcstrings')) {
    const file = relative(source, path);
    for (const [key, entry] of Object.entries(JSON.parse(await readFile(path, 'utf8')).strings)) {
      if (!key || entry.extractionState === 'stale' || entry.shouldTranslate === false) continue;
      const english = entry.localizations?.en;
      const en = forms(english) ?? plain(english) ?? key;
      const used = uses.get(shape(key)) ?? [];
      const places = [file.includes('Resources/Localizable') ? null : file, ...used.map(use => use.name)].filter(Boolean);
      // The first specific area, so a string shared by a screen and a
      // helper is listed under the screen.
      const area = areas.find(([id, , pattern]) => id !== 'messages' && places.some(place => pattern.test(place)))?.[0] ?? 'messages';
      const place = used.find(use => areas.find(([id]) => id === area)[2].test(use.name)) ?? used[0];
      const id = createHash('sha256').update(`${file}\0${key}`).digest('hex').slice(0, 10);
      strings.push({id, key, file, area, en, order: place?.order ?? Number.MAX_SAFE_INTEGER,
        ...(entry.comment ? {note: entry.comment} : {})});
      for (const {code} of languages) {
        const value = forms(entry.localizations?.[code]) ?? plain(entry.localizations?.[code]);
        if (value !== undefined) translations[code][id] = value;
      }
    }
  }
  if (new Set(strings.map(string => string.id)).size !== strings.length) throw new Error('Two strings share an id.');
  const rank = new Map(areas.map(([id], index) => [id, index]));
  strings.sort((a, b) => rank.get(a.area) - rank.get(b.area) || a.order - b.order || a.key.localeCompare(b.key));
  for (const string of strings) delete string.order;

  await rm(output, {recursive: true, force: true});
  await mkdir(join(output, 'data'), {recursive: true});
  await cp(join(root, 'public'), output, {recursive: true});
  const write = (name, value) => writeFile(join(output, 'data', name), JSON.stringify(value));
  await write('index.json', {
    total: strings.length,
    languages: languages.map(language => ({...language, translated: Object.keys(translations[language.code]).length})),
    areas: areas.map(([id, name]) => ({id, name, count: strings.filter(string => string.area === id).length})).filter(area => area.count),
  });
  await write('strings.json', strings);
  for (const {code} of languages) await write(`${code}.json`, translations[code]);
  log(`Built ${strings.length} strings in ${languages.length} languages.`);
  return {strings, languages, translations};
}

if (process.argv[1] === fileURLToPath(import.meta.url)) await build();
