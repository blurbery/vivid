#!/usr/bin/env python3
"""Exercise scripts/ci/check-translations.py on the shapes a String Catalog entry takes."""
from contextlib import redirect_stdout
from importlib.util import module_from_spec, spec_from_file_location
import io
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest import mock

root = Path(__file__).resolve().parents[2]
spec = spec_from_file_location("check_translations", root / "scripts/ci/check-translations.py")
check_translations = module_from_spec(spec)
spec.loader.exec_module(check_translations)

LANGUAGES = ["en", "fr", "ja"]


def unit(value, state="translated"):
    return {"stringUnit": {"state": state, "value": value}}


def plural(**forms):
    return {"variations": {"plural": {form: unit(value) for form, value in forms.items()}}}


def catalog(**strings):
    return {"sourceLanguage": "en", "strings": strings, "version": "1.0"}


def entry(state="manual", **localisations):
    return {"extractionState": state, "localizations": localisations}


def problems(strings, languages=LANGUAGES):
    return [message for _, message in check_translations.problems_in(catalog(**strings), languages)]


class LanguageTests(unittest.TestCase):
    def test_languages_come_from_the_enum_cases_with_a_code(self):
        swift = ('enum Other: String {\n    case one = "xx"\n}\n'
                 'enum VividAppLanguage: String, CaseIterable {\n    case system\n    case english = "en"\n'
                 '    case simplifiedChinese = "zh-Hans"\n    var id: String { rawValue }\n'
                 '    static var tmdbLanguage: String? {\n        switch code {\n        case "fr": "fr-FR"\n'
                 '        case other = "no": nil\n        }\n    }\n    case late = "yy"\n}\n'
                 'enum After: String {\n    case two = "zz"\n}\n')
        self.assertEqual(check_translations.languages(swift), ["en", "zh-Hans", "yy"])
        self.assertEqual(check_translations.languages("struct NoEnum {}"), [])

    def test_comments_and_several_cases_on_a_line_are_read(self):
        swift = ('enum VividAppLanguage: String {\n    case system // follows the device\n'
                 '    // case welsh = "cy"\n    case korean = "ko" // Korean\n\n'
                 '    /* A block comment between cases,\n       case dutch = "nl" */\n    /// Doc comment.\n'
                 '    @available(iOS 27, *)\n    case portuguese = "pt-BR", italian = "it"\n}\n')
        self.assertEqual(check_translations.languages(swift), ["ko", "pt-BR", "it"])

    def test_the_app_offers_at_least_its_six_languages(self):
        swift = (root / check_translations.LANGUAGES_FILE).read_text(encoding="utf-8")
        self.assertLessEqual({"de", "en", "es", "fr", "ja", "zh-Hans"}, set(check_translations.languages(swift)))


class ArgumentTests(unittest.TestCase):
    def test_unnumbered_arguments_count_up(self):
        self.assertEqual(check_translations.arguments("%@ of %lld at %.1f"), {1: "@", 2: "lld", 3: "f"})

    def test_numbered_arguments_keep_their_position(self):
        self.assertEqual(check_translations.arguments("%2$@の%1$lld"), {1: "lld", 2: "@"})

    def test_percent_signs_are_not_arguments(self):
        self.assertEqual(check_translations.arguments("%lld%% watched"), {1: "lld"})
        self.assertEqual(check_translations.arguments("50 % der Folgen, 100 %"), {})

    def test_plural_substitutions_are_the_argument_they_format(self):
        self.assertEqual(check_translations.arguments("%#@count@ in %@"), {1: "#@count@", 2: "@"})
        substitutions = {"count": {"argNum": 2, "formatSpecifier": "lld"}}
        self.assertEqual(check_translations.arguments("%@: %#@count@", substitutions), {1: "@", 2: "lld"})

    def test_flags_width_and_precision_are_ignored(self):
        self.assertEqual(check_translations.arguments("%05.2f %-3d %'lld %+.1f"), {1: "f", 2: "d", 3: "lld", 4: "f"})

    def test_a_star_width_or_precision_reads_an_argument(self):
        self.assertEqual(check_translations.conversions("%*lld and %.*f"), [(1, "*"), (2, "lld"), (3, "*"), (4, "f")])

    def test_every_conversion_at_a_position_is_kept(self):
        self.assertEqual(check_translations.conversions("%1$lld %1$@"), [(1, "lld"), (1, "@")])


class CatalogTests(unittest.TestCase):
    def test_a_fully_translated_string_passes(self):
        self.assertEqual(problems({"Add Address": entry(fr=unit("Ajouter une adresse"), ja=unit("アドレスを追加"))}), [])

    def test_the_same_text_as_english_passes(self):
        self.assertEqual(problems({"Vivid": entry(fr=unit("Vivid"), ja=unit("Vivid"))}), [])

    def test_a_missing_language_fails_once_per_string(self):
        found = problems({"Add Address": entry(fr=unit("Ajouter une adresse")), "Addresses": {"extractionState": "manual"}})
        self.assertEqual(found, ['"Add Address" has no translation in ja.', '"Addresses" has no translation in fr, ja.'])

    def test_english_needs_no_entry(self):
        self.assertEqual(problems({"Add": entry(fr=unit("Ajouter"), ja=unit("追加"))}, ["en", "fr", "ja"]), [])

    def test_stale_and_dont_translate_entries_are_skipped(self):
        strings = {"Old": entry("stale", fr=unit("Ancien")),
                   "": {"extractionState": "manual", "shouldTranslate": False}}
        self.assertEqual(problems(strings), [])

    def test_an_untranslated_or_empty_value_fails(self):
        found = problems({"Add": entry(fr=unit("Add", "new"), ja=unit(" "))})
        self.assertEqual(len(found), 2)
        self.assertIn("in fr is marked new, not translated", found[0])
        self.assertIn("in ja is empty", found[1])
        self.assertIn("needs_review", problems({"Add": entry(fr=unit("Ajouter", "needs_review"), ja=unit("追加"))})[0])

    def test_every_plural_form_is_checked(self):
        strings = {"%lld items": entry(
            en=plural(one="%lld item", other="%lld items"),
            fr={"variations": {"plural": {"one": unit("%lld élément"), "other": unit("%lld items", "new")}}},
            ja=unit("%lld項目"))}
        found = problems(strings)
        self.assertEqual(len(found), 1)
        self.assertIn("in fr is marked new", found[0])

    def test_specifiers_must_match_english(self):
        strings = {"%@: HTTP %lld": entry(fr=unit("%1$@ : HTTP %2$@"), ja=unit("%1$@：HTTP %2$lld %3$@"))}
        found = problems(strings)
        self.assertEqual(len(found), 2)
        self.assertIn("in fr has %2$@ where English has %2$lld", found[0])
        self.assertIn("in ja has %3$@, which English doesn't have", found[1])

    def test_a_position_read_two_ways_fails(self):
        found = problems({"Hello %@": entry(fr=unit("%1$lld %1$@"), ja=unit("%1$@、%1$@"))})
        self.assertEqual(len(found), 1)
        self.assertIn("in fr has %1$lld where English has %1$@", found[0])

    def test_a_star_width_the_english_lacks_fails(self):
        found = problems({"%lld": entry(fr=unit("%*lld"), ja=unit("%.*lld"))})
        self.assertEqual(len(found), 4)
        self.assertIn("in fr has %1$* where English has %1$lld", found[0])
        self.assertIn("in fr has %2$lld, which English doesn't have", found[1])

    def test_reordered_arguments_pass_when_numbered(self):
        strings = {"Search in %@ on %lld": entry(fr=unit("%1$@ sur %2$lld"), ja=unit("%2$lldの%1$@で検索"))}
        self.assertEqual(problems(strings), [])
        swapped = problems({"Search in %@ on %lld": entry(fr=unit("%lld sur %@"), ja=unit("%2$lldの%1$@"))})
        self.assertEqual(len(swapped), 2)

    def test_a_plain_translation_keeps_every_argument(self):
        found = problems({"%@ (%@)": entry(fr=unit("%1$@"), ja=unit("%1$@（%2$@）"))})
        self.assertEqual(len(found), 1)
        self.assertIn("in fr leaves out English's %2$@", found[0])

    def test_a_plural_form_may_leave_only_the_count_out(self):
        english = plural(one="%1$lld episode of %2$@", other="%1$lld episodes of %2$@")
        strings = {"%lld episodes of %@": entry(
            en=english, fr=plural(one="Un épisode de %2$@", other="%1$lld épisodes de %2$@"),
            ja=unit("%2$@の%1$lldエピソード"))}
        self.assertEqual(problems(strings), [])
        strings = {"%lld episodes of %@": entry(
            en=english, fr=plural(one="Un épisode", other="%1$lld épisodes de %2$@"), ja=unit("%2$@の%1$lldエピソード"))}
        found = problems(strings)
        self.assertEqual(len(found), 1)
        self.assertIn("in fr leaves out English's %2$@", found[0])

    def test_a_plural_form_keeps_a_second_number(self):
        strings = {"%lld episodes released in %lld": entry(
            en=plural(one="%1$lld episode released in %2$lld", other="%1$lld episodes released in %2$lld"),
            fr=plural(one="Un épisode", other="%1$lld épisodes sortis en %2$lld"),
            ja=unit("%2$lld年公開の%1$lldエピソード"))}
        found = problems(strings)
        self.assertEqual(len(found), 1)
        self.assertIn("in fr leaves out English's %2$lld", found[0])

    def test_a_plural_needs_an_other_form(self):
        strings = {"%lld items": entry(en=plural(one="%lld item", other="%lld items"),
                                       fr=plural(one="%lld élément"), ja=plural(other="%lld項目"))}
        self.assertEqual(problems(strings), ['"%lld items" in fr has a plural with no other form.'])

    def test_a_plural_form_needs_text(self):
        french = {"variations": {"plural": {"one": unit("%lld élément"), "other": {}}}}
        strings = {"%lld items": entry(en=plural(one="%lld item", other="%lld items"), fr=french, ja=unit("%lld項目"))}
        self.assertEqual(problems(strings), ['"%lld items" in fr has no text in its other form.'])

    def test_device_variations_keep_every_argument(self):
        device = {"variations": {"device": {"appletv": unit("Appuyez pour ouvrir"), "other": unit("Touchez %@")}}}
        found = problems({"Tap %@": entry(fr=device, ja=unit("%@をタップ"))})
        self.assertEqual(len(found), 1)
        self.assertIn("in fr leaves out English's %1$@", found[0])

    def test_plural_substitutions_pass(self):
        def localisation(text, one, other):
            return {"stringUnit": {"state": "translated", "value": text},
                    "substitutions": {"count": {"argNum": 1, "formatSpecifier": "lld",
                                                "variations": {"plural": {"one": unit(one), "other": unit(other)}}}}}
        strings = {"%lld items in %@": entry(
            en=localisation("%#@count@ in %@", "%arg item", "%arg items"),
            fr=localisation("%1$#@count@ dans %2$@", "%arg élément", "%arg éléments"),
            ja=unit("%2$@に%1$lld項目"))}
        self.assertEqual(problems(strings), [])
        strings = {"%lld items in %@": entry(
            fr=localisation("%1$#@count@ dans %2$@", "%arg élément", "%arg éléments"), ja=unit("%2$@に%1$lld項目"))}
        self.assertEqual(problems(strings), [])
        forms = strings["%lld items in %@"]["localizations"]["fr"]["substitutions"]["count"]["variations"]["plural"]
        forms["one"] = unit("")
        self.assertIn("in fr is empty", problems(strings)[0])
        forms["one"] = unit("%lld élément dans %2$@")
        self.assertEqual(problems(strings), [])

    def test_the_forms_of_a_plural_substitution_are_checked(self):
        def french(other):
            return {"stringUnit": {"state": "translated", "value": "%1$#@count@ dans %2$@"},
                    "substitutions": {"count": {"argNum": 1, "formatSpecifier": "lld", "variations": {"plural": {
                        "one": unit("%arg élément"), "other": unit(other)}}}}}
        def found(other):
            return problems({"%lld items in %@": entry(fr=french(other), ja=unit("%2$@に%1$lld項目"))})
        self.assertEqual(found("%arg éléments"), [])
        extra = found("%arg éléments %@ %@")
        self.assertEqual(len(extra), 2)
        self.assertIn("in fr has %@, which must be %arg or a numbered argument", extra[0])
        self.assertIn("which English doesn't have", found("%arg éléments %3$@")[0])
        self.assertIn("has a % that must be written %%", found("%arg % des éléments")[0])

    def test_mixed_numbered_and_unnumbered_specifiers_fail(self):
        found = problems({"%@ and %@": entry(fr=unit("%2$@ et %@"), ja=unit("%1$@と%2$@"))})
        self.assertTrue(any("mixes numbered and unnumbered" in message for message in found), found)

    def test_english_values_give_the_arguments_of_a_named_key(self):
        strings = {"series.count": entry(en=unit("%lld series"), fr=unit("%lld séries"), ja=unit("%@シリーズ"))}
        found = problems(strings)
        self.assertEqual(len(found), 1)
        self.assertIn("in ja has %1$@ where English has %1$lld", found[0])

    def test_tokens_are_kept(self):
        strings = {"Resume in ${applicationName}": entry(fr=unit("Reprendre dans ${applicationName}"),
                                                         ja=unit("Vividで再開"))}
        found = problems(strings)
        self.assertEqual(len(found), 1)
        self.assertIn("in ja leaves out ${applicationName}", found[0])

    def test_tokens_in_an_english_value_are_kept_too(self):
        strings = {"shortcut.resume": entry(en=unit("Resume in ${applicationName}"),
                                            fr=unit("Reprendre"), ja=unit("${applicationName}で再開"))}
        self.assertIn("in fr leaves out ${applicationName}", problems(strings)[0])

    def test_a_percent_sign_needs_escaping_only_in_a_format_string(self):
        self.assertEqual(problems({"%lld%%": entry(fr=unit("%lld %%"), ja=unit("%lld%%"))}), [])
        self.assertEqual(problems({"Half": entry(fr=unit("50 % du total"), ja=unit("半分"))}), [])
        found = problems({"%lld%% watched": entry(fr=unit("%lld % vus"), ja=unit("%lld%%視聴済み"))})
        self.assertEqual(len(found), 1)
        self.assertIn("in fr has a % that must be written %%", found[0])
        found = problems({"%lld episodes": entry(fr=unit("%lld % des épisodes"), ja=unit("%lldエピソード"))})
        self.assertIn("in fr has a % that must be written %%", found[0])


class LineTests(unittest.TestCase):
    def test_keys_are_found_on_their_lines(self):
        text = ('{\n  "sourceLanguage" : "en",\n  "strings" : {\n    "" : {\n\n    },\n'
                '    "Say \\"hi\\"" : {\n      "localizations" : {\n        "fr" : {\n\n        }\n      }\n    }\n  }\n}')
        self.assertEqual(check_translations.key_lines(text), {"": 4, 'Say "hi"': 7})

    def test_unusual_line_separators_in_a_value_do_not_move_later_lines(self):
        text = '{\n  "strings" : {\n    "a" : {\n      "comment" : "one\u2028two"\n    },\n    "b" : {\n\n    }\n  }\n}'
        self.assertEqual(check_translations.key_lines(text), {"a": 3, "b": 6})


class MainTests(unittest.TestCase):
    def run_main(self, strings, annotate=False):
        with tempfile.TemporaryDirectory() as folder:
            repo = Path(folder)
            (repo / "iosApp/iosApp/Theme").mkdir(parents=True)
            (repo / "iosApp/Resources").mkdir()
            (repo / "iosApp/build").mkdir()
            (repo / check_translations.LANGUAGES_FILE).write_text(
                'enum VividAppLanguage: String {\n    case system\n    case english = "en"\n    case french = "fr"\n}\n')
            text = json.dumps(catalog(**strings), ensure_ascii=False, indent=2).replace('": ', '" : ')
            (repo / "iosApp/Resources/Localizable.xcstrings").write_text(text, encoding="utf-8")
            (repo / "iosApp/build/Left.xcstrings").write_text("not a catalog")
            output = io.StringIO()
            environment = {"GITHUB_ACTIONS": "true"} if annotate else {}
            with mock.patch.object(check_translations, "ROOT", repo), redirect_stdout(output), \
                    mock.patch.dict(os.environ, environment, clear=True):
                return check_translations.main(), output.getvalue().splitlines()

    def test_a_translated_catalog_passes(self):
        code, lines = self.run_main({"Add": entry(fr=unit("Ajouter"))})
        self.assertEqual((code, lines), (0, ["Every string in 1 String Catalogs is translated into fr."]))

    def test_a_language_the_enum_does_not_list_fails(self):
        code, lines = self.run_main({"Add": entry(fr=unit("Ajouter"), ja=unit("追加"))})
        self.assertEqual(code, 1)
        self.assertIn("has translations in ja, which VividAppLanguage doesn't list", lines[0])

    def test_a_problem_is_reported_on_its_line_and_fails(self):
        code, lines = self.run_main({"Add": entry(fr=unit("Ajouter")), "%lld%% done": {"extractionState": "manual"}})
        self.assertEqual(code, 1)
        self.assertEqual(lines[0], 'iosApp/Resources/Localizable.xcstrings:15: "%lld%% done" has no translation in fr.')
        self.assertTrue(lines[1].startswith("1 translation problem(s)."))

    def test_annotations_are_escaped(self):
        code, lines = self.run_main({"%lld%% done": {"extractionState": "manual"}}, annotate=True)
        self.assertEqual(code, 1)
        self.assertEqual(lines[0], '::error file=iosApp/Resources/Localizable.xcstrings,line=4,title=Translations::'
                                   '"%25lld%25%25 done" has no translation in fr.')


class RepositoryTests(unittest.TestCase):
    def test_every_catalog_is_translated(self):
        swift = (root / check_translations.LANGUAGES_FILE).read_text(encoding="utf-8")
        wanted = check_translations.languages(swift)
        catalogs = check_translations.catalog_paths(root)
        self.assertGreaterEqual(len(catalogs), 5)
        for path in catalogs:
            with self.subTest(catalog=path.relative_to(root).as_posix()):
                found = check_translations.problems_in(json.loads(path.read_text(encoding="utf-8")), wanted)
                self.assertEqual([message for _, message in found], [])


if __name__ == "__main__":
    unittest.main()
