#!/usr/bin/env python3
"""Exercise the actual player filter and combine synthetic PRs without contacting GitHub."""
from contextlib import ExitStack, redirect_stdout
from importlib.util import module_from_spec, spec_from_file_location
from io import StringIO
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
SPEC = spec_from_file_location("prepare_round", ROOT / "scripts/ci/prepare-round.py")
rounds = module_from_spec(SPEC)
SPEC.loader.exec_module(rounds)


def member(sha, title="fix: sample"):
    return dict(state="OPEN", isDraft=False, baseRefName="main", headRefName="ci/round/sample",
                headRefOid=sha, title=title, headRepository={"nameWithOwner": rounds.REPO},
                author={"login": "blurbery"}, reviewDecision=None,
                reviewThreads={"nodes": [], "pageInfo": {"hasNextPage": False}})


class RoundTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.addCleanup(os.chdir, os.getcwd())
        os.chdir(folder.name)
        rounds.git("init", "-q", "-b", "main")
        self.base = self.change("base", "base")
        rounds.git("branch", "main", self.base)
        self.members = {n: member(self.change(str(n), "new", self.base)) for n in range(1, 13)}
        stack = ExitStack()
        self.addCleanup(stack.close)
        stack.enter_context(patch.object(rounds, "snapshot", return_value=(self.base, self.members)))
        stack.enter_context(patch.object(rounds, "URL", folder.name))
        stack.enter_context(redirect_stdout(StringIO()))

    def change(self, path, text, parent=None):
        if parent:
            rounds.git("read-tree", parent)
        Path(path).write_text(text)
        rounds.git("add", path)
        return rounds.commit(rounds.git("write-tree"), [parent] if parent else [], "test")

    def test_one_two_and_twelve(self):
        for size in (1, 2, 12):
            selected = dict(list(self.members.items())[:size])
            with patch.object(rounds, "snapshot", return_value=(self.base, selected)):
                before = rounds.git("status", "--porcelain")
                branches = set(rounds.git("branch", "--format=%(refname)").splitlines())
                with patch.dict(os.environ, GIT_AUTHOR_NAME="other", GIT_COMMITTER_NAME="other"):
                    rounds.prepare(list(selected))
                added = set(rounds.git("branch", "--format=%(refname)").splitlines()) - branches
                self.assertEqual(len(added), 1)
                head = rounds.git("rev-parse", added.pop())
                self.assertEqual(rounds.git("log", "-1", "--format=%an %cn", head), "blurbery blurbery")
                self.assertEqual(rounds.git("log", "-1", "--format=%P", head), self.base)
                self.assertEqual(set(rounds.git("ls-tree", "--name-only", head).splitlines()),
                                 {"base"} | {str(n) for n in selected})
                self.assertEqual(rounds.git("status", "--porcelain"), before)
                self.assertEqual(rounds.git("rev-parse", "HEAD"), self.base)
                rounds.prepare(list(selected), head)
                with self.assertRaisesRegex(ValueError, "no longer matches"):
                    rounds.prepare(list(selected), self.base)

    def test_verify_rejects_new_base_or_updated_member(self):
        rounds.prepare(list(self.members))
        head = rounds.git("branch", "--format=%(objectname)", "--list", "ci/combined-*")
        moved = self.change("another", "new", self.base)
        for base, members in [(moved, self.members), (self.base, {**self.members, 1: member(moved)})]:
            rounds.snapshot.return_value = (base, members)
            with self.assertRaisesRegex(ValueError, "no longer matches"):
                rounds.prepare(list(members), head)

    def test_conflict_or_empty_member_stops(self):
        for sha in (self.change("1", "conflict", self.base), self.base):
            self.members[2] = member(sha)
            with self.assertRaisesRegex(ValueError, "#2"):
                rounds.prepare(list(self.members))
            self.assertEqual(rounds.git("branch", "--list", "ci/*"), "")

    def test_changed_inputs_stop_before_branch_creation(self):
        rounds.snapshot.side_effect = [(self.base, self.members), (self.base, {})]
        with self.assertRaisesRegex(ValueError, "changed"):
            rounds.prepare(list(self.members))
        self.assertEqual(rounds.git("branch", "--list", "ci/*"), "")

    def test_invalid_selection(self):
        for numbers in ([], [0], [1, 1]):
            with self.assertRaises(ValueError):
                rounds.prepare(numbers)
        for change in (dict(state="CLOSED"), dict(isDraft=True), dict(headRepository=None),
                       dict(headRepository={"nameWithOwner": "fork/vivid"}), dict(author=None),
                       dict(headRefName="ci/combined-abc"), dict(baseRefName="other"),
                       dict(reviewDecision="CHANGES_REQUESTED"),
                       dict(reviewThreads={"nodes": [{"isResolved": False}],
                                           "pageInfo": {"hasNextPage": False}})):
            with self.assertRaises(ValueError):
                rounds.check_member(1, {**self.members[1], **change})

    def test_largest_release_and_skipped_work(self):
        members = {1: member(self.base, "docs: guide [skip release]")}
        self.assertIn("[skip release]", rounds.message_for(members))
        for prefix in ("fix", "feat(player)", "fix!"):
            members[len(members) + 1] = member(self.base, prefix + ": sample")
            message = rounds.message_for(members)
            self.assertNotIn("[skip release]", message)
            self.assertTrue(message.startswith({"fix": "fix:", "feat(player)": "feat:",
                                                "fix!": "feat!:"}[prefix]))


class PlayerFilterTests(unittest.TestCase):
    def test_only_in_repo_round_pr_defers_mac_jobs_and_withholds_required_name(self):
        workflow = ROOT / ".github/workflows/player-regression.yml"
        jobs = json.loads(subprocess.check_output([
            "ruby", "-ryaml", "-rjson", "-e", "puts YAML.load_file(ARGV[0])['jobs'].to_json", workflow]))
        changes = jobs["changes"]
        step = next(s for s in changes["steps"] if s.get("id") == "app")
        with tempfile.TemporaryDirectory() as temp:
            output = Path(temp) / "output"
            (Path(temp) / "changed-files").write_bytes(b"iosApp/project.yml\0")
            for event, branch, repo, deferred in [
                ("pull_request", "ci/round/one", rounds.REPO, True),
                ("pull_request", "ci/round/one", "fork/vivid", False),
                ("pull_request", "ci/combined-abc", rounds.REPO, False),
                ("pull_request", "ci/round-merge-safety", rounds.REPO, False),
                ("workflow_dispatch", "ci/round/one", rounds.REPO, False),
                ("push", "", "", False),
            ]:
                output.write_text("")
                env = dict(os.environ, EVENT=event, HEAD_REF=branch, HEAD_REPO=repo,
                           GITHUB_REPOSITORY=rounds.REPO, RUNNER_TEMP=temp,
                           GITHUB_OUTPUT=str(output), GITHUB_STEP_SUMMARY=str(Path(temp) / "summary"))
                subprocess.run(["bash", "-c", step["run"]], env=env, check=True, stdout=subprocess.PIPE)
                self.assertEqual("round=true" in output.read_text(), deferred)
                self.assertIn("app=true", output.read_text())
        self.assertEqual(changes["outputs"]["round"], "${{ steps.app.outputs.round }}")
        for job in jobs.values():
            if job["runs-on"].startswith("macos-"):
                self.assertTrue(job["if"].startswith("needs.changes.outputs.round != 'true' && "))
        self.assertEqual(jobs["result"]["name"],
                         "${{ needs.changes.outputs.round == 'true' && 'Waiting for combined PR' || "
                         "github.event_name == 'pull_request' && 'Player regression result' || "
                         "inputs.baseline_ref && 'Comparison run result' || 'Player run result' }}")

    def test_apple_tv_test_list_runs_its_suite_without_device_builds(self):
        jobs = json.loads(subprocess.check_output([
            "ruby", "-ryaml", "-rjson", "-e", "puts YAML.load_file(ARGV[0])['jobs'].to_json",
            ROOT / ".github/workflows/player-regression.yml"]))
        steps = {s.get("id"): s for s in jobs["changes"]["steps"]}

        def detect(files, root=ROOT, unknown=False):
            """The tvOS and device-build outputs for a pull request that changes these files."""
            with tempfile.TemporaryDirectory() as temp:
                output = Path(temp) / "output"
                (Path(temp) / "changed-files").write_bytes(b"".join(f.encode() + b"\0" for f in files))
                if unknown:
                    (Path(temp) / "changed-files-unknown").touch()
                env = dict(os.environ, EVENT="pull_request", RUNNER_TEMP=temp, GITHUB_OUTPUT=str(output))
                for name in ("filter", "devices"):
                    subprocess.run(["bash", "-c", steps[name]["run"]], env=env, cwd=root, check=True,
                                   stdout=subprocess.PIPE)
                found = dict(line.split("=") for line in output.read_text().splitlines())
                return found["tvos"] == "true", found["device_builds"] == "true"

        tests = "iosApp/project-tv-tests.yml"
        for files, expected in [
            ([tests], (True, False)),
            ([tests, "iosApp/iosApp/App.swift", "iosApp/Tests/TraktClientTests.swift"], (True, False)),
            (["iosApp/Tests/TraktClientTests.swift"], (True, False)),
            (["iosApp/Tests/NotOnAppleTV.swift"], (False, False)),
            ([tests, "iosApp/project.yml"], (True, True)),
            (["iosApp/project.yml"], (True, True)),
            (["iosApp/project-common.yml"], (True, True)),
            (["iosApp/project-ios.yml"], (False, True)),
            (["iosApp/Vivid.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"], (True, True)),
            (["docs/README.md"], (False, False)),
        ]:
            self.assertEqual(detect(files), expected, files)
        self.assertEqual(detect([], unknown=True), (True, True))

        # Anything but the test target in that file fails the job, because no
        # device build would check it.
        for extra in ("targets: {VividTVTests: {}, VividTV: {}}", "targets: {VividTVTests: {}}\nsettings: {}"):
            with tempfile.TemporaryDirectory() as temp:
                (Path(temp) / "iosApp").mkdir()
                (Path(temp) / tests).write_text(f"{extra}\n# path: Tests/A.swift\n")
                with self.assertRaises(subprocess.CalledProcessError):
                    detect([tests], root=temp)


if __name__ == "__main__":
    unittest.main()
