#!/usr/bin/env python3
"""Exercise scripts/ci/check-swift6-warnings.py on the lines xcodebuild prints."""
from importlib.util import module_from_spec, spec_from_file_location
from pathlib import Path
import unittest

root = Path(__file__).resolve().parents[2]
spec = spec_from_file_location("check_swift6_warnings", root / "scripts/ci/check-swift6-warnings.py")
check = module_from_spec(spec)
spec.loader.exec_module(check)

REPO = "/Users/runner/work/vivid/vivid"
SUCCEEDED = "** TEST BUILD SUCCEEDED **"
RACE = "sending 'body' risks causing data races; this is an error in the Swift 6 language mode"
MESSAGE = "sending 'body' risks causing data races"


def compiling(target):
    return f"SwiftCompile normal arm64 Compiling\\ A.swift {REPO}/iosApp/iosApp/A.swift (in target '{target}' from project 'Vivid')"


def read(*lines, target="Vivid", ending=SUCCEEDED):
    return check.warnings_in([f"{line}\n" for line in (compiling(target), *lines, ending)], REPO)


class WarningTests(unittest.TestCase):
    def test_a_warning_in_the_app_is_found_once(self):
        line = f"{REPO}/iosApp/iosApp/Networking/HTTPClient.swift:507:17: warning: {RACE}"
        self.assertEqual(read(line, line), ([("iosApp/iosApp/Networking/HTTPClient.swift", 507, MESSAGE)], True))

    def test_extensions_count(self):
        found, _ = read(compiling("VividTVTopShelf"), f"{REPO}/iosApp/TopShelf/Provider.swift:3:1: warning: {RACE}")
        self.assertEqual(len(found), 1)

    def test_warnings_outside_the_source_files_count_by_target(self):
        for place, name in (("<unknown>:0", "<unknown>"), ("Generated.swift:9:26", "Generated.swift"),
                            ("/var/folders/T/swift-generated-sources/@__swiftmacro_5Vivid.swift:2:14", "@__swiftmacro_5Vivid.swift")):
            with self.subTest(place):
                self.assertEqual(read(f"{place}: warning: {RACE}"), ([("Vivid", 0, f"{MESSAGE} ({name})")], True))
                self.assertEqual(read(compiling("VividTests"), f"{place}: warning: {RACE}"), ([], True))

    def test_a_source_file_counts_whatever_target_was_named_last(self):
        app = f"{REPO}/iosApp/iosApp/Player.swift:3:1: warning: {RACE}"
        tests = f"{REPO}/iosApp/Tests/SomeTests.swift:3:1: warning: {RACE}"
        package = f"/tmp/vivid-derived/SourcePackages/checkouts/Package/File.swift:3:1: warning: {RACE}"
        self.assertEqual(read(compiling("VividTests"), app), ([("iosApp/iosApp/Player.swift", 3, MESSAGE)], True))
        self.assertEqual(read(compiling("Vivid"), tests, package), ([], True))

    def test_other_targets_and_other_warnings_do_not(self):
        self.assertEqual(read(
            f"{REPO}/iosApp/iosApp/Player.swift:3:1: warning: 'flush()' was deprecated in iOS 18.0",
            f"{REPO}/iosApp/iosApp/Player.swift:3:1: note: {RACE}",
            compiling("VividTests"),
            f"{REPO}/iosApp/Tests/SomeTests.swift:3:1: warning: {RACE}",
            f"<unknown>:0: warning: {RACE}",
            compiling("LucidEngine"),
            f"/tmp/vivid-derived/SourcePackages/checkouts/Package/File.swift:3:1: warning: {RACE}",
        ), ([], True))

    def test_a_log_that_proves_nothing_is_not_complete(self):
        self.assertEqual(read(ending="** TEST BUILD FAILED **"), ([], False))
        self.assertEqual(read(target="VividDownloadsActivity"), ([], False))


if __name__ == "__main__":
    unittest.main()
