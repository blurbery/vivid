#!/usr/bin/env python3
"""Checks that player regression's shared-out tests each run exactly once."""

import importlib.util
import json
import re
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("test_parts", ROOT / "scripts/ci/test-parts.py")
parts = importlib.util.module_from_spec(spec)
spec.loader.exec_module(parts)
SUITES = {"ios-tests": "VividTests", "tvos-tests": "VividTVTests"}


class TestPartsTests(unittest.TestCase):
    def test_the_last_part_runs_whatever_the_others_leave(self):
        for bundle in SUITES.values():
            for count in (1, 2, 3, 4):
                lists = [parts.arguments(bundle, part, count, ROOT) for part in range(1, count + 1)]
                named = [a.removeprefix("-only-testing:") for args in lists[:-1] for a in args]
                self.assertEqual(len(named), len(set(named)))
                self.assertEqual(lists[-1][0], f"-only-testing:{bundle}")
                self.assertEqual(sorted(a.removeprefix("-skip-testing:") for a in lists[-1][1:]), sorted(named))

    def test_the_parts_are_even(self):
        for job, bundle in SUITES.items():
            _, totals = parts.split(parts.classes(bundle, ROOT), {"ios-tests": 3, "tvos-tests": 2}[job])
            self.assertLess(max(totals) - min(totals), 30)

    def test_the_workflow_runs_every_part(self):
        jobs = json.loads(subprocess.check_output([
            "ruby", "-ryaml", "-rjson", "-e", "puts YAML.load_file(ARGV[0])['jobs'].to_json",
            ROOT / ".github/workflows/player-regression.yml"]))
        for job, bundle in SUITES.items():
            count = jobs[job]["env"]["PARTS"]
            self.assertEqual(jobs[job]["strategy"]["matrix"]["part"], list(range(1, count + 1)))
            self.assertIn(f"part ${{{{ matrix.part }}}} of {count})", jobs[job]["name"])
            run = next(s["run"] for s in jobs[job]["steps"] if s.get("id") == "suite")
            self.assertIn(f'"$SPLITTER" {bundle} "$PART" "$PARTS"', run)
        self.assertEqual(set(jobs["result"]["needs"]), set(jobs) - {"result"})

    def test_a_build_without_its_tests_fails_the_result(self):
        jobs = json.loads(subprocess.check_output([
            "ruby", "-ryaml", "-rjson", "-e", "puts YAML.load_file(ARGV[0])['jobs'].to_json",
            ROOT / ".github/workflows/player-regression.yml"]))
        run = jobs["result"]["steps"][0]["run"]
        names = [name for name in jobs if name != "result"]
        everything = dict.fromkeys(names, "success")
        for change, passes in [
            ({}, True),
            (dict.fromkeys(names[1:], "skipped"), True),
            ({"tvos-build": "skipped", "tvos-tests": "skipped"}, True),
            ({"ios-tests": "skipped"}, False),
            ({"tvos-tests": "skipped"}, False),
            ({"ios-tests": "failure"}, False),
            ({"validate": "failure", "ios-tests": "skipped"}, False),
            ({"checks": "cancelled"}, False),
        ]:
            needs = {name: {"result": result} for name, result in {**everything, **change}.items()}
            result = subprocess.run(["bash", "-eo", "pipefail", "-c", run], env={"NEEDS": json.dumps(needs), "PATH": "/usr/local/bin:/usr/bin:/bin:/opt/homebrew/bin"},
                                    stdout=subprocess.DEVNULL)
            self.assertEqual(result.returncode == 0, passes, change)

    def test_classes_are_read_from_the_sources(self):
        with tempfile.TemporaryDirectory() as temp:
            tests = Path(temp) / "iosApp/Tests/Inner"
            tests.mkdir(parents=True)
            (tests / "A.swift").write_text(
                "final class Plain: XCTestCase {\n func testA() {}\n func testB() {}\n}\n"
                "@MainActor\n@available(iOS 18, *)\npublic final class Marked: XCTestCase, Sendable {\n func testC() {}\n}\n"
                "// class Gone: XCTestCase\nclass Helper: NSObject {}\n")
            found = parts.classes("VividTests", Path(temp))
        self.assertEqual(found, {"Plain": 2 * parts.SECONDS_PER_TEST, "Marked": parts.SECONDS_PER_TEST})

    def test_an_older_baseline_lists_its_apple_tv_tests_in_the_app_spec(self):
        with tempfile.TemporaryDirectory() as temp:
            app = Path(temp) / "iosApp"
            (app / "Tests").mkdir(parents=True)
            (app / "Tests/A.swift").write_text("final class Listed: XCTestCase {\n func testA() {}\n}\n")
            (app / "project.yml").write_text("targets:\n  VividTVTests:\n    sources:\n      - path: Tests/A.swift\n")
            self.assertEqual(list(parts.classes("VividTVTests", Path(temp))), ["Listed"])


if __name__ == "__main__":
    unittest.main()
