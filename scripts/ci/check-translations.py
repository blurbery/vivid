#!/usr/bin/env python3
"""Fail when a string the app uses has no translation in one of its languages.

Vivid falls back to English for anything a String Catalog hasn't translated,
so a missed string ships as English in the middle of a French or Japanese
screen and nothing else notices. This reads every String Catalog under
iosApp/ (`*.xcstrings`), apart from any in a build, DerivedData,
SourcePackages or hidden folder a local build leaves there, and, for each
language the app offers, checks each string the app still uses:

- it has a translation in that language, with every part of it (each plural
  form too) marked translated and not empty, and every plural has an `other`
  form;
- the translation's format specifiers match English's: `%@` stays `%@` and
  `%lld` stays `%lld`, numbered (`%2$@`) when they change order, with nothing
  added, a `*` width or precision included. A wrong specifier reads the wrong
  argument and can crash;
- a translation keeps every argument English has. Only a plural form may
  leave out the count it varies by, as "One episode" does;
- in a string with arguments, a percent sign is written `%%`;
- it keeps each `${token}`, such as the `${applicationName}` every App
  Shortcut phrase needs.

The languages are the cases of `VividAppLanguage`, so adding one there makes
the check ask for it. English is the source and needs no entry. A catalog
with translations in a language the enum doesn't list fails too, so a
language the check couldn't read from the enum isn't quietly left out. That
looks at every entry, stale ones included.

The per-string checks skip two kinds of entry: stale ones, which the code no longer uses and
scripts/l10n/sync-string-catalog.sh keeps only for their translations, and
ones marked Don't Translate (`"shouldTranslate" : false`). A string that reads
the same in every language, such as a product name or `%@ · %@`, still needs
an entry in each language with the same text, which tells "the same on
purpose" from "forgotten".

The check reads the catalogs only, so it runs on Ubuntu without building. It
can't see a string written in Swift that was never synced into a catalog:
run scripts/l10n/sync-string-catalog.sh after changing interface text.
Run with no arguments. docs/localisation.md describes the catalogs.
"""
import json
import os
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[2]
LANGUAGES_FILE = "iosApp/iosApp/Theme/VividAppLanguage.swift"
LANGUAGES_ENUM = re.compile(r"\benum\s+VividAppLanguage\b[^{]*\{")
COMMENT = re.compile(r"/\*.*?\*/|//[^\n]*", re.DOTALL)
# `french = "fr"` in a case line. `case system` has no code.
LANGUAGE_CODE = re.compile(r'\b\w+\s*=\s*"([^"]+)"')
# Folders a local build or package checkout can leave under iosApp/.
SKIPPED_FOLDERS = {"build", "DerivedData", "SourcePackages"}
# A literal percent, a plural substitution (%#@count@) or one argument, with
# its position (%2$@) when numbered. Flags, width and precision don't change
# which argument is read, so only the length and conversion are compared,
# except a * width or precision, which reads an integer argument of its own. The
# space flag is left out, so "50 % der" is a percent sign, not an argument:
# percent_problems() then asks for %% where the string is a format string.
SPECIFIER = re.compile(
    r"%(?:(?P<percent>%)"
    r"|(?:(?P<position>\d+)\$)?"
    r"(?:#@(?P<substitution>\w+)@"
    r"|[-+#0']*(?P<width>\d+|\*)?(?:\.(?P<precision>\d+|\*))?(?P<kind>(?:hh|h|ll|l|q|L|z|t|j)?[@dDiuUxXoOfFeEgGcCsSpaA])))")
INTEGER = re.compile(r"^(?:hh|h|ll|l|q|z|t|j)?[dDiuU]$")
# What Xcode writes for the count inside a form of a plural substitution.
SUBSTITUTION_ARGUMENT = "%arg"
TOKEN = re.compile(r"\$\{\w+\}")


def languages(swift):
    """The language codes VividAppLanguage offers, in the order it lists them.

    Reads the `case` lines directly inside the enum, so a `case "fr":` in a
    switch in one of its members isn't taken for a language.
    """
    swift = COMMENT.sub("", swift)
    start = LANGUAGES_ENUM.search(swift)
    if not start:
        return []
    codes, depth = [], 1
    for line in swift[start.end():].splitlines():
        if depth == 1 and line.strip().startswith("case "):
            codes += LANGUAGE_CODE.findall(line)
        depth += line.count("{") - line.count("}")
        if depth <= 0:
            break
    return codes


def catalog_paths(root):
    """Every String Catalog under iosApp/, leaving out build and package folders."""
    return sorted(path for path in (root / "iosApp").rglob("*.xcstrings")
                  if not any(part in SKIPPED_FOLDERS or part.startswith(".")
                             for part in path.relative_to(root).parts))


def conversions(text, substitutions=None):
    """Every argument a format string reads, in order, as (position, specifier).

    Unnumbered specifiers take the next position, as String(format:) does. A
    plural substitution (%#@count@) counts as the argument it formats, read
    from the entry's `substitutions` when given. A * width or precision reads
    an integer argument of its own, shown as "*".
    """
    found, position = [], 0
    for match in SPECIFIER.finditer(text):
        if match["percent"]:
            continue
        for star in (match["width"], match["precision"]):
            if star == "*":
                position += 1
                found.append((position, "*"))
        position = int(match["position"]) if match["position"] else position + 1
        kind = match["kind"]
        if match["substitution"]:
            substitution = (substitutions or {}).get(match["substitution"]) or {}
            kind = substitution.get("formatSpecifier") or f"#@{match['substitution']}@"
            if not match["position"] and isinstance(substitution.get("argNum"), int):
                position = substitution["argNum"]
        found.append((position, kind))
    return found


def arguments(text, substitutions=None):
    """The arguments a format string reads, as {position: specifier}."""
    return dict(conversions(text, substitutions))


def units(localisation):
    """(string unit, kind, substitution) for every part of one language's entry.

    The kind is "plain", "plural" for a plural form, or "substitution" for a
    form of a plural substitution, which comes with that substitution.
    """
    if "stringUnit" in localisation:
        yield localisation["stringUnit"], "plain", None
    for dimension, forms in (localisation.get("variations") or {}).items():
        for form in forms.values():
            for unit, kind, substitution in units(form):
                yield unit, "plural" if dimension == "plural" and kind == "plain" else kind, substitution
    for substitution in (localisation.get("substitutions") or {}).values():
        for unit, _, _ in units(substitution):
            yield unit, "substitution", substitution


def plural_problems(localisation):
    """Plural variations with no `other` form, which every language needs, or a form with no text."""
    problems = []
    for dimension, forms in (localisation.get("variations") or {}).items():
        if dimension == "plural" and "other" not in forms:
            problems.append("has a plural with no other form")
        for name, form in forms.items():
            if not any(True for _ in units(form)):
                problems.append(f"has no text in its {name} form")
            problems += plural_problems(form)
    for substitution in (localisation.get("substitutions") or {}).values():
        problems += plural_problems(substitution)
    return problems


def source(key, entry, language):
    """What English shows for an entry: (its texts, the arguments they read).

    English is the entry's own values when it has them, or the key.
    """
    english = (entry.get("localizations") or {}).get(language) or {}
    texts = [unit.get("value") or "" for unit, kind, _ in units(english) if kind != "substitution"]
    texts = [text for text in texts if text] or [key]
    expected = {}
    for text in texts:
        expected.update(arguments(text, english.get("substitutions")))
    return texts, expected


def percent_problems(value):
    """A percent sign that is neither %% nor part of a specifier."""
    return ["has a % that must be written %%"] if "%" in SPECIFIER.sub("", value) else []


def substitution_problems(value, substitution, expected):
    """What is wrong with the specifiers in one form of a plural substitution.

    The count is %arg, or the substitution's own specifier. Anything else must
    be a numbered argument English has.
    """
    own = substitution.get("formatSpecifier")
    problems = []
    for match in SPECIFIER.finditer(value.replace(SUBSTITUTION_ARGUMENT, "")):
        if match["percent"]:
            continue
        kind = match["kind"] or f"#@{match['substitution']}@"
        if "*" in (match["width"], match["precision"]):
            problems.append("has a * width or precision, which a plural substitution can't take")
        elif not match["position"]:
            if kind != own:
                problems.append(f"has %{kind}, which must be {SUBSTITUTION_ARGUMENT} or a numbered argument")
        elif expected.get(int(match["position"])) != kind:
            problems.append(f"has %{match['position']}${kind}, which English doesn't have")
    return problems


def unit_problems(unit, kind, expected, formatted, tokens, substitutions=None, substitution=None):
    """What is wrong with one translated string unit, as short phrases."""
    value = unit.get("value") or ""
    if unit.get("state") != "translated":
        return [f"is marked {unit.get('state') or 'untranslated'}, not translated"]
    if not value.strip():
        return ["is empty"]
    if kind == "substitution":
        rest = value.replace(SUBSTITUTION_ARGUMENT, "")
        return substitution_problems(value, substitution or {}, expected) + percent_problems(rest)
    problems = []
    numbered = [bool(match["position"]) for match in SPECIFIER.finditer(value)
                if not match["percent"] and not match["substitution"]]
    if any(numbered) and not all(numbered):
        problems.append("mixes numbered and unnumbered specifiers")
    found = conversions(value, substitutions)
    for position, specifier in sorted(set(found)):
        if position not in expected:
            problems.append(f"has %{position}${specifier}, which English doesn't have")
        elif expected[position] != specifier:
            problems.append(f"has %{position}${specifier} where English has %{position}${expected[position]}")
    # A plural form may leave out the count it varies by: the first integer argument.
    counts = [position for position, specifier in sorted(expected.items()) if INTEGER.match(specifier)]
    optional = set(counts[:1]) if kind == "plural" else set()
    for position in sorted(set(expected) - {position for position, _ in found} - optional):
        problems.append(f"leaves out English's %{position}${expected[position]}")
    if formatted:
        problems += percent_problems(value)
    for token in sorted(tokens - set(TOKEN.findall(value))):
        problems.append(f"leaves out {token}")
    return problems


def unlisted_languages(catalog, wanted):
    """Languages a catalog has translations in that aren't in `wanted` or its source."""
    known = set(wanted) | {catalog.get("sourceLanguage", "en")}
    found = {language for entry in (catalog.get("strings") or {}).values()
             for language in entry.get("localizations") or {}}
    return sorted(found - known)


def problems_in(catalog, wanted):
    """(key, message) for each string in a catalog that a language in `wanted` lacks or gets wrong."""
    english = catalog.get("sourceLanguage", "en")
    problems = []
    for key, entry in (catalog.get("strings") or {}).items():
        if entry.get("extractionState") == "stale" or entry.get("shouldTranslate") is False:
            continue
        localisations = entry.get("localizations") or {}
        texts, expected = source(key, entry, english)
        formatted = bool(expected) or any("%%" in text for text in texts)
        tokens = set(TOKEN.findall(key)).union(*(TOKEN.findall(text) for text in texts))
        name = json.dumps(key, ensure_ascii=False)
        missing = []
        for language in wanted:
            if language == english:
                continue
            localisation = localisations.get(language) or {}
            parts = list(units(localisation))
            if not parts:
                missing.append(language)
                continue
            for problem in plural_problems(localisation):
                problems.append((key, f"{name} in {language} {problem}."))
            for unit, kind, substitution in parts:
                for problem in unit_problems(unit, kind, expected, formatted, tokens,
                                             localisation.get("substitutions"), substitution):
                    problems.append((key, f"{name} in {language} {problem}: "
                                          f"{json.dumps(unit.get('value') or '', ensure_ascii=False)}"))
        if missing:
            problems.append((key, f"{name} has no translation in {', '.join(missing)}."))
    return problems


def key_lines(text):
    """The line each string's entry starts on, for catalogs written the way Xcode writes them."""
    lines = {}
    for number, line in enumerate(text.split("\n"), 1):
        if line.startswith('    "') and line.endswith(" : {"):
            try:
                lines.setdefault(json.loads(line[4:-4]), number)
            except ValueError:
                pass
    return lines


def escape(value, property=False):
    value = value.replace("%", "%25").replace("\r", "%0D").replace("\n", "%0A")
    return value.replace(":", "%3A").replace(",", "%2C") if property else value


def main():
    annotate = os.environ.get("GITHUB_ACTIONS") == "true"

    def report(path, number, message):
        if annotate:
            print(f"::error file={escape(path, True)},line={number},title=Translations::{escape(message)}")
        else:
            print(f"{path}:{number}: {message}")

    wanted = languages((ROOT / LANGUAGES_FILE).read_text(encoding="utf-8"))
    if not wanted:
        report(LANGUAGES_FILE, 1, "No language cases were found in VividAppLanguage, so nothing could be checked.")
        return 1
    catalogs = catalog_paths(ROOT)
    if not catalogs:
        report("iosApp", 1, "No String Catalogs were found under iosApp/.")
        return 1
    failed, sources = 0, set()
    for catalog in catalogs:
        path = catalog.relative_to(ROOT).as_posix()
        text = catalog.read_text(encoding="utf-8")
        try:
            data = json.loads(text)
            sources.add(data.get("sourceLanguage", "en"))
            found = problems_in(data, wanted)
            unlisted = unlisted_languages(data, wanted)
        except (ValueError, AttributeError) as error:
            report(path, 1, f"The catalog couldn't be read as a String Catalog: {error}")
            failed += 1
            continue
        if unlisted:
            report(path, 1, f"The catalog has translations in {', '.join(unlisted)}, which VividAppLanguage "
                            "doesn't list. Add the language's case there, or remove its translations.")
            failed += 1
        lines = key_lines(text)
        for key, message in found:
            report(path, lines.get(key, 1), message)
        failed += len(found)
    translated = ", ".join(language for language in wanted if language not in sources)
    if failed:
        print(f"{failed} translation problem(s). Translate each string into every language ({translated}), "
              "or mark a string that must never be translated as Don't Translate. See docs/localisation.md.")
        return 1
    print(f"Every string in {len(catalogs)} String Catalogs is translated into {translated}.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
