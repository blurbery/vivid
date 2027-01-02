#!/usr/bin/env python3
"""Exercise scripts/ci/check-player-result.py with what the real workflow decides for each event."""
from importlib.util import module_from_spec, spec_from_file_location
import itertools
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
SPEC = spec_from_file_location("check_player_result", ROOT / "scripts/ci/check-player-result.py")
check = module_from_spec(SPEC)
SPEC.loader.exec_module(check)

JOBS = json.loads(subprocess.check_output([
    "ruby", "-ryaml", "-rjson", "-e", "puts YAML.load_file(ARGV[0])['jobs'].to_json",
    ROOT / ".github/workflows/player-regression.yml"]))
MAC = ("validate", "tvos-tests", "device-builds")
REPO = "blurbery/vivid"
SHARED, IOS_ONLY = "iosApp/iosApp/App.swift", "iosApp/project-ios.yml"
PROJECT, DOCS = "iosApp/project.yml", "docs/README.md"


def decide(event, files=(), branch="fix/one", repo=REPO, unknown=False, **inputs):
    """What the changes job outputs, from its own steps."""
    with tempfile.TemporaryDirectory() as temp:
        output = Path(temp) / "output"
        output.touch()
        (Path(temp) / "changed-files").write_bytes(b"".join(name.encode() + b"\0" for name in files))
        if unknown:
            (Path(temp) / "changed-files-unknown").touch()
        env = dict(os.environ, EVENT=event, HEAD_REPO=repo, GITHUB_REPOSITORY=REPO, RUNNER_TEMP=temp,
                   HEAD_REF=branch if event == "pull_request" else "", GITHUB_OUTPUT=str(output),
                   GITHUB_STEP_SUMMARY=str(Path(temp) / "summary"),
                   OPTIMISED=str(inputs.get("optimised", False)).lower(),
                   REQUESTED=str(inputs.get("device_builds", False)).lower())
        for step in JOBS["changes"]["steps"]:
            if step.get("id"):
                subprocess.run(["bash", "-c", step["run"]], env=env, cwd=ROOT, check=True, stdout=subprocess.PIPE)
        return dict(line.split("=", 1) for line in output.read_text().splitlines())


def starts(job, out, ios_only):
    """Whether the job's own condition lets it run."""
    condition = JOBS[job]["if"].replace("!inputs.ios_only", str(not ios_only)).replace("&&", "and")
    condition = re.sub(r"needs\.changes\.outputs\.(\w+)", lambda match: repr(out.get(match[1], "")), condition)
    return eval(condition, {})


def needs(out, results, changes="success"):
    return {"changes": {"result": changes, "outputs": out}, **{job: {"result": result} for job, result in zip(MAC, results)}}


class GateTests(unittest.TestCase):
    def test_every_event_passes_only_when_exactly_its_own_jobs_ran(self):
        pull, manual = "pull_request", "workflow_dispatch"
        for event, options, expected in [
            (pull, dict(files=[SHARED]), (1, 1, 0)),
            (pull, dict(files=["iosApp/DownloadsActivity/A.swift"]), (1, 0, 0)),
            (pull, dict(files=[PROJECT]), (1, 1, 1)),
            (pull, dict(files=[IOS_ONLY]), (1, 0, 1)),
            (pull, dict(files=["scripts/ci/check-silo-direct.sh"]), (1, 0, 0)),
            (pull, dict(files=["scripts/ci/check-player-result.py"]), (1, 0, 0)),
            (pull, dict(files=[DOCS]), (0, 0, 0)),
            (pull, dict(unknown=True), (1, 1, 1)),
            (pull, dict(files=[PROJECT], branch="ci/round/one"), (0, 0, 0)),
            (pull, dict(files=[DOCS], branch="ci/round/one"), (0, 0, 0)),
            (pull, dict(unknown=True, branch="ci/round/one"), (0, 0, 0)),
            (pull, dict(files=[PROJECT], branch="ci/round/one", repo="fork/vivid"), (1, 1, 1)),
            (pull, dict(files=[PROJECT], branch="ci/combined-abc"), (1, 1, 1)),
            ("push", dict(files=[SHARED]), (1, 0, 0)),
            ("push", dict(files=[PROJECT]), (1, 0, 1)),
            ("push", dict(unknown=True), (1, 0, 1)),
            (manual, {}, (1, 1, 0)),
            (manual, dict(ios_only=True), (1, 0, 0)),
            (manual, dict(optimised=True), (1, 1, 0)),
            (manual, dict(ios_only=True, optimised=True, device_builds=True), (1, 0, 1)),
        ]:
            with self.subTest(event=event, **options):
                given = {key: options.get(key, False) for key in ("ios_only", "optimised", "device_builds")}
                out = decide(event, **options)
                ran = tuple(starts(job, out, given["ios_only"]) for job in MAC)
                self.assertEqual(ran, tuple(map(bool, expected)))
                right = tuple("success" if on else "skipped" for on in ran)
                for results in itertools.product(("success", "skipped", "failure", "cancelled"), repeat=3):
                    wrong = check.gate(needs(out, results), event, **given)
                    self.assertEqual(not wrong, results == right, (results, wrong))

    def test_missing_or_contradictory_answers_fail(self):
        good = decide("pull_request", [SHARED])
        passed = ("success", "success", "skipped")
        self.assertEqual(check.gate(needs(good, passed), "pull_request"), [])
        for change in (dict(app=""), dict(tvos=""), dict(device_builds=""), dict(app="yes"), dict(ios="[]"), dict(ios=""),
                       dict(ios='[{"build":"optimised"}]'), dict(app="false")):
            for results in (passed, ("skipped",) * 3, ("success", "skipped", "skipped")):
                self.assertTrue(check.gate(needs({**good, **change}, results), "pull_request"), change)
        for ended in ("failure", "cancelled", "skipped"):
            self.assertTrue(check.gate(needs({}, ("skipped",) * 3, ended), "pull_request"))
        self.assertTrue(check.gate(needs({**good, "round": "true"}, ("skipped",) * 3), "workflow_dispatch"))
        self.assertTrue(check.gate(needs(good, passed), "schedule"))

    def test_the_result_job_runs_the_gate(self):
        step = JOBS["result"]["steps"][-1]
        self.assertEqual(JOBS["result"]["if"], "always()")
        self.assertFalse(any("continue-on-error" in part for part in [JOBS["result"], *JOBS["result"]["steps"]]))
        self.assertEqual(set(JOBS["result"]["needs"]), {"changes", *MAC})
        self.assertEqual(step["env"], {
            "NEEDS": "${{ toJSON(needs) }}", "EVENT": "${{ github.event_name }}", "IOS_ONLY": "${{ inputs.ios_only }}",
            "OPTIMISED": "${{ inputs.optimised }}", "DEVICE_BUILDS": "${{ inputs.device_builds }}"})
        out = decide("pull_request", [SHARED])
        for results, code in [(("success", "success", "skipped"), 0), (("skipped",) * 3, 1)]:
            env = dict(os.environ, NEEDS=json.dumps(needs(out, results)), EVENT="pull_request",
                       IOS_ONLY="", OPTIMISED="", DEVICE_BUILDS="")
            done = subprocess.run(["bash", "-e", "-c", step["run"]], env=env, cwd=ROOT, stdout=subprocess.PIPE)
            self.assertEqual(done.returncode, code)


    def test_pull_requests_and_main_build_for_the_same_files(self):
        # Ruby reads the key "on" as true.
        paths = json.loads(subprocess.check_output([
            "ruby", "-ryaml", "-rjson", "-e", "puts YAML.load_file(ARGV[0])[true]['push']['paths'].to_json",
            ROOT / ".github/workflows/player-regression.yml"]))
        step = next(step for step in JOBS["changes"]["steps"] if step.get("id") == "app")
        cases = re.search(r'case "\$file" in\n(.*?)\)\n', step["run"], re.S)[1]
        self.assertEqual({path.replace("**", "*") for path in paths}, set(re.sub(r"[\s\\]", "", cases).split("|")))

    def test_both_suites_are_checked_right_after_they_run(self):
        for job, spec, target, condition in (
                ("validate", "project-ios.yml", "VividTests", "${{ matrix.action == 'test' && !inputs.baseline_ref }}"),
                ("tvos-tests", "project-tv-tests.yml", "VividTVTests", "${{ !inputs.baseline_ref }}")):
            steps = JOBS[job]["steps"]
            at = next(i for i, step in enumerate(steps) if f"-only-testing:{target}" in step.get("run", ""))
            self.assertEqual(steps[at + 1]["if"], condition)
            self.assertIn(f"check-player-result.py suite /tmp/suite.json iosApp/{spec} {target}", steps[at + 1]["run"])


class SuiteTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.spec = Path(folder.name) / "project.yml"
        self.spec.write_text("targets:\n  VividTests:\n    sources:\n      - path: Tests\n  Other:\n    type: app\n")
        (self.spec.parent / "Tests").mkdir()
        (self.spec.parent / "Tests/A.swift").write_text("".join(f"    func test{n}() async throws {{}}\n" for n in range(100)))

    def suite(self, target="VividTests", **change):
        summary = dict(result="Passed", totalTestCount=100, passedTests=97, skippedTests=2, expectedFailures=1, failedTests=0)
        return check.suite({**summary, **change}, self.spec, target)

    def test_a_complete_pass(self):
        self.assertEqual(self.suite(), [])
        self.assertEqual(self.suite(totalTestCount=88, passedTests=85), [])

    def test_anything_less(self):
        for change in (dict(result="Failed"), dict(failedTests=1, passedTests=96), dict(passedTests=90),
                       dict(totalTestCount=87, passedTests=84), dict(totalTestCount=0, passedTests=0, skippedTests=0, expectedFailures=0),
                       dict(passedTests=0, skippedTests=99), dict(passedTests=None), dict(passedTests="97"), dict(target="Missing")):
            self.assertTrue(self.suite(**change), change)

    def test_todays_targets_list_their_tests(self):
        for spec, target in (("project-ios.yml", "VividTests"), ("project-tv-tests.yml", "VividTVTests")):
            enough = dict(result="Passed", totalTestCount=10**6, passedTests=10**6, skippedTests=0, expectedFailures=0, failedTests=0)
            few = dict(enough, totalTestCount=1000, passedTests=1000)
            self.assertEqual(check.suite(enough, ROOT / "iosApp" / spec, target), [])
            self.assertTrue(check.suite(few, ROOT / "iosApp" / spec, target))


if __name__ == "__main__":
    unittest.main()
