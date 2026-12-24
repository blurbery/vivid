// Checks shared by the page and the Worker, so a suggestion that would break
// the app is caught while someone types and refused again on the server.

// A literal percent, or one argument with its position when numbered. This
// follows scripts/ci/check-translations.py, which has the final say.
const specifier = /%(?:(%)|(?:(\d+)\$)?[-+#0']*\d*(?:\.\d+)?((?:hh|h|ll|l|q|L|z|t|j)?[@dDiuUxXoOfFeEgGcCsSpaA]))/g;
const token = /\$\{\w+\}/g;

export const limits = Object.freeze({items: 20, suggestion: 1500, note: 500});

// The arguments a string reads, as "position:kind", plus each ${token}.
export function placeholders(text) {
  const found = [];
  let position = 0;
  for (const match of text.matchAll(specifier)) {
    if (match[1]) continue;
    position = match[2] ? Number(match[2]) : position + 1;
    found.push({id: `${position}:${match[3]}`, text: match[0], position, integer: /[dDiuU]$/.test(match[3])});
  }
  for (const match of text.matchAll(token)) found.push({id: match[0], text: match[0], position: 0, integer: false});
  return found;
}

// Null when a suggestion keeps what the app fills in, otherwise a problem:
// {code, missing: [...], extra: [...]}. `english` is a string, or every form
// of a plural: "Download" beside "%lld downloads" still has a number to show.
// A plural form may leave out the number it counts, as "One episode" does.
export function checkSuggestion(english, suggestion, {form} = {}) {
  if (!suggestion.trim()) return {code: 'empty', missing: [], extra: []};
  if ([...suggestion].length > limits.suggestion) return {code: 'too_long', missing: [], extra: []};
  if (/[^\P{Cc}\n]/u.test(suggestion) || /[\u202A-\u202E\u2066-\u2069]/u.test(suggestion)) return {code: 'characters', missing: [], extra: []};
  const wanted = [];
  for (const text of typeof english === 'string' ? [english] : Object.values(english)) {
    for (const item of placeholders(text)) if (!wanted.some(other => other.id === item.id)) wanted.push(item);
  }
  const given = placeholders(suggestion);
  const numbered = given.filter(item => item.position && /^%\d+\$/.test(item.text)).length;
  if (numbered && numbered !== given.filter(item => item.position).length) return {code: 'mixed', missing: [], extra: []};
  const count = form ? wanted.find(item => item.integer) : undefined;
  const missing = wanted.filter(item => item !== count && !given.some(other => other.id === item.id)).map(item => item.text);
  const extra = given.filter(item => !wanted.some(other => other.id === item.id)).map(item => item.text);
  if (missing.length || extra.length) return {code: 'placeholders', missing, extra};
  if (wanted.length && /%(?!%|(?:\d+\$)?[-+#0']*\d*(?:\.\d+)?(?:hh|h|ll|l|q|L|z|t|j)?[@dDiuUxXoOfFeEgGcCsSpaA])/.test(suggestion.replaceAll('%%', ''))) return {code: 'percent', missing: [], extra: []};
  return null;
}
