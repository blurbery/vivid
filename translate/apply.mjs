// Puts the wording accepted under Review into the String Catalogs.
//
//   CROWDIN_TOKEN=… node apply.mjs          lists what would change
//   CROWDIN_TOKEN=… node apply.mjs --write  changes the catalogs
//
// It changes only the accepted text, and stops if a catalog can't be written
// back exactly as Xcode formats it.
import {readFile, writeFile} from 'node:fs/promises';
import {join} from 'node:path';
import {fileURLToPath} from 'node:url';
import {build} from './build.mjs';
import {checkSuggestion} from './public/rules.js';
import {acceptedReports, hasMovedOn} from './worker.mjs';

export const format = value => JSON.stringify(value, null, 2).replace(/^(\s*"(?:[^"\\]|\\.)*"):/gm, '$1 :');

// Changes one catalog's text and returns it, or null when nothing differs.
export function applyTo(text, changes) {
  const catalog = JSON.parse(text);
  const ending = text.endsWith('\n') ? '\n' : '';
  if (format(catalog) + ending !== text) throw new Error('This catalog isn’t in the format Xcode writes, so it was left alone.');
  let changed = false;
  for (const {key, language, form, wording} of changes) {
    const localization = catalog.strings[key]?.localizations?.[language];
    const unit = form ? localization?.variations?.plural?.[form]?.stringUnit : localization?.stringUnit;
    if (!unit) throw new Error(`“${key}” has no ${language} text to change.`);
    if (unit.value === wording) continue;
    Object.assign(unit, {state: 'translated', value: wording});
    changed = true;
  }
  return changed ? format(catalog) + ending : null;
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const write = process.argv.includes('--write');
  const root = process.env.VIVID_SOURCE || fileURLToPath(new URL('..', import.meta.url));
  const {strings, translations} = await build({log() {}});
  const known = new Map(strings.map(string => [string.id, string]));
  const files = new Map();
  for (const report of await acceptedReports({CROWDIN_TOKEN: process.env.CROWDIN_TOKEN, CROWDIN_PROJECT: process.env.CROWDIN_PROJECT || '965003'})) {
    const string = known.get(report.id);
    const value = translations[report.language]?.[report.id];
    const now = report.form ? value?.[report.form] : value;
    const {wording} = report.decision;
    if (now === wording) continue;
    if (!string || now === undefined || checkSuggestion(string.en, wording, {form: report.form})) {
      console.log(`Skipped, because the English has changed: ${report.language} “${wording}”`);
      continue;
    }
    if (hasMovedOn(report, now)) {
      console.log(`Skipped, because the text has changed since: ${report.language} “${wording}”`);
      continue;
    }
    if (!files.has(string.file)) files.set(string.file, []);
    files.get(string.file).push({key: string.key, language: report.language, form: report.form, wording});
    console.log(`${report.language}  ${JSON.stringify(now)}  to  ${JSON.stringify(wording)}  (${report.login})`);
  }
  if (!files.size) console.log('Nothing to change.');
  for (const [file, changes] of files) {
    const path = join(root, file);
    const text = applyTo(await readFile(path, 'utf8'), changes);
    if (write && text) await writeFile(path, text);
  }
  if (files.size) console.log(write ? 'The catalogs are changed. Run scripts/ci/check-translations.py next.' : 'Nothing was written. Add --write to change the catalogs.');
}
