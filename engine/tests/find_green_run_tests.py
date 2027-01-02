#!/usr/bin/env python3
"""Exercise engine/find_green_run.py and the engine workflow's own decisions, without contacting GitHub."""
import contextlib
import datetime
from importlib.util import module_from_spec, spec_from_file_location
import io
import itertools
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
SPEC = spec_from_file_location("find_green_run", ROOT / "engine/find_green_run.py")
finder = module_from_spec(SPEC)
SPEC.loader.exec_module(finder)

JOBS = json.loads(subprocess.check_output([
    "ruby", "-ryaml", "-rjson", "-e", "puts YAML.load_file(ARGV[0])['jobs'].to_json", ROOT / finder.WORKFLOW]))
MAC = [name for name, job in JOBS.items() if job["runs-on"].startswith("macos-")]
NOW = datetime.datetime(2027, 1, 2, tzinfo=datetime.timezone.utc)
WANTED = ("engine", "workflow")


def run(**change):
    return {**dict(id=1, head_sha="a" * 40, head_branch="experiment/lucid-engine-x", event="push", status="completed",
                   conclusion="success", created_at="2027-01-01T00:00:00Z", html_url="https://github.com/run/1",
                   head_repository={"full_name": finder.REPO}), **change}


class FinderTests(unittest.TestCase):
    def find(self, runs, hashes=None, jobs=None):
        jobs = {name: "success" for name in finder.REQUIRED_JOBS} if jobs is None else jobs

        def gh(*arguments):
            if arguments[0] == "graphql":
                shas = re.findall(r'e\d+: object\(expression: "(\w+):engine"\)', arguments[-1])
                found = [(hashes or {}).get(sha, WANTED) for sha in shas]
                return {"data": {"repository": {f"{kind}{i}": {"oid": value} if value else None
                                                for i, pair in enumerate(found) for kind, value in zip("ew", pair)}}}
            if "/jobs" in arguments[0]:
                return {"jobs": [dict(name=name, conclusion=ended) for name, ended in jobs.items()]}
            return {"workflow_runs": runs}

        with patch.object(finder, "gh", gh):
            return finder.find(WANTED, NOW)

    def test_the_same_engine_that_passed_is_found(self):
        self.assertEqual(self.find([run()])["id"], 1)
        self.assertEqual(self.find([run(head_branch="main")])["id"], 1)
        other = run(id=2, head_sha="b" * 40)
        self.assertEqual(self.find([other, run()], {"b" * 40: ("other", "workflow")})["id"], 1)

    def test_anything_else_is_not(self):
        for change in (dict(event="pull_request"), dict(event="workflow_dispatch"), dict(conclusion="failure"),
                       dict(status="in_progress"), dict(head_branch="feat/engine"), dict(head_branch=None),
                       dict(head_branch="experiment/other"), dict(head_repository={"full_name": "fork/vivid"}),
                       dict(head_repository=None), dict(created_at="2026-12-18T00:00:00Z")):
            self.assertIsNone(self.find([run(**change)]), change)
        for pair in (("other", "workflow"), ("engine", "other"), (None, None)):
            self.assertIsNone(self.find([run()], {"a" * 40: pair}), pair)
        for name, ended in itertools.product(finder.REQUIRED_JOBS, ("skipped", "failure", None)):
            jobs = {job: "success" for job in finder.REQUIRED_JOBS}
            self.assertIsNone(self.find([run()], jobs={**jobs, name: ended}))
        self.assertIsNone(self.find([run()], jobs={}))
        self.assertIsNone(self.find([]))

    def test_an_error_is_not_an_answer(self):
        with tempfile.TemporaryDirectory() as temp:
            output = Path(temp) / "output"
            with patch.dict(os.environ, GITHUB_OUTPUT=str(output)), \
                    patch.object(finder, "gh", side_effect=subprocess.TimeoutExpired("gh", 20)):
                with self.assertRaises(subprocess.TimeoutExpired):
                    finder.main()
            self.assertFalse(output.exists())

    def test_it_writes_the_link(self):
        with tempfile.TemporaryDirectory() as temp:
            output = Path(temp) / "output"
            environment = dict(GITHUB_OUTPUT=str(output), GITHUB_STEP_SUMMARY=str(Path(temp) / "summary"))
            for found, line in ((run(), "run=https://github.com/run/1\n"), (None, "run=\n")):
                output.write_text("")
                with patch.dict(os.environ, environment), patch.object(finder, "find", return_value=found), \
                        contextlib.redirect_stdout(io.StringIO()):
                    finder.main()
                self.assertEqual(output.read_text(), line)

    def test_it_reads_this_checkout_and_asks_for_the_jobs_a_release_needs(self):
        here = subprocess.check_output(["git", "rev-parse", "HEAD:engine", f"HEAD:{finder.WORKFLOW}"], cwd=ROOT, text=True)
        self.assertEqual(finder.this_engine(), tuple(here.split()))
        publish = (ROOT / "engine/publish_package.py").read_text()
        for name in finder.REQUIRED_JOBS[4:]:
            self.assertIn(f'"{name}"', publish)
        self.assertEqual(re.search(r"^SLICES = (\(.*\))$", publish, re.M)[1].replace('"', "'"), repr(finder.SLICES))
        names = {job.get("name", key) for key, job in JOBS.items() if key in MAC and key != "build"}
        self.assertEqual(names, set(finder.REQUIRED_JOBS[4:]))
        self.assertEqual(tuple(JOBS["build"]["strategy"]["matrix"]["slice"]), finder.SLICES)


class WorkflowTests(unittest.TestCase):
    def result(self, event, engine, reused, results, changes="success"):
        needs = {"changes": {"result": changes, "outputs": {"engine": engine, "reused": reused}},
                 **{job: {"result": ended} for job, ended in zip(MAC, results)}}
        done = subprocess.run(["bash", "-e", "-c", JOBS["result"]["steps"][-1]["run"]], stdout=subprocess.PIPE,
                              env=dict(os.environ, NEEDS=json.dumps(needs), EVENT=event))
        return done.returncode == 0

    def starts(self, engine, reused):
        """Which jobs start, from their own conditions. One with no condition needs all the others."""
        ran = {}
        for job in MAC:
            condition = JOBS[job].get("if")
            if condition:
                condition = condition.replace("&&", "and").replace("needs.changes.outputs.engine", repr(engine))
                ran[job] = eval(condition.replace("needs.changes.outputs.reused", repr(reused)), {})
        return [ran.get(job, all(ran.values())) for job in MAC]

    def test_each_event_passes_only_when_exactly_its_own_jobs_ran(self):
        self.assertEqual(len(MAC), 5)
        for event, engine, reused, builds in [
            ("pull_request", "true", "false", True), ("pull_request", "true", "true", False),
            ("pull_request", "false", "false", False), ("push", "true", "false", True),
        ]:
            self.assertEqual(self.starts(engine, reused), [builds] * 5)
            right = "success" if builds else "skipped"
            self.assertTrue(self.result(event, engine, reused, [right] * 5))
            for at, ended in itertools.product(range(5), {"success", "skipped", "failure", "cancelled"} - {right}):
                results = [right] * 5
                results[at] = ended
                self.assertFalse(self.result(event, engine, reused, results), (event, engine, reused, results))

    def test_missing_or_impossible_answers_fail(self):
        for event, engine, reused in [("pull_request", "", "false"), ("pull_request", "true", ""), ("pull_request", "", ""),
                                      ("push", "true", "true"), ("push", "false", "false"), ("pull_request", "false", "true")]:
            for ended in ("success", "skipped"):
                self.assertFalse(self.result(event, engine, reused, [ended] * 5), (event, engine, reused, ended))
        for changes in ("failure", "cancelled", "skipped"):
            self.assertFalse(self.result("pull_request", "false", "false", ["skipped"] * 5, changes))

    def test_only_pull_requests_reuse(self):
        steps = JOBS["changes"]["steps"]
        reuse = next(step for step in steps if step.get("id") == "reuse")
        self.assertEqual(reuse["if"], "github.event_name == 'pull_request' && steps.filter.outputs.engine == 'true'")
        self.assertTrue(reuse["continue-on-error"])
        # Without this it would find nothing, and nobody would notice.
        self.assertEqual(JOBS["changes"]["permissions"], {"contents": "read", "actions": "read"})
        self.assertEqual(JOBS["changes"]["outputs"]["reused"],
                         "${{ steps.reuse.outcome == 'success' && steps.reuse.outputs.run != '' }}")
        self.assertEqual(JOBS["result"]["if"], "always()")
        self.assertFalse(any("continue-on-error" in part for part in [JOBS["result"], *JOBS["result"]["steps"]]))
        self.assertEqual(set(JOBS["result"]["needs"]), {"changes", *MAC})


if __name__ == "__main__":
    unittest.main()
