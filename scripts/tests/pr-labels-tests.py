#!/usr/bin/env python3
"""Run the PR labels workflow's own script against a stand-in for GitHub."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
JOB = json.loads(subprocess.check_output([
    "ruby", "-ryaml", "-rjson", "-e", "puts YAML.load_file(ARGV[0])['jobs']['label'].to_json",
    ROOT / ".github/workflows/pr-labels.yml"]))
GH = """#!/usr/bin/env python3
import json, os, sys
from pathlib import Path
from urllib.parse import unquote
state = Path(os.environ["STATE"])
pull = json.loads(state.read_text())
names = [label["name"] for label in pull["labels"]]
if "DELETE" in sys.argv:
    name = unquote(next(a for a in sys.argv if "/labels/" in a).split("/labels/")[1])
    if name not in names:
        sys.exit(1)
    names.remove(name)
elif "POST" in sys.argv:
    names += json.load(sys.stdin)["labels"]
else:
    print(json.dumps(pull))
pull["labels"] = [{"name": name} for name in names]
state.write_text(json.dumps(pull))
"""


class LabelTests(unittest.TestCase):
    def label(self, title="fix: sample", lines=10, branch="fix/one", has=()):
        with tempfile.TemporaryDirectory() as temp:
            (Path(temp) / "gh").write_text(GH)
            (Path(temp) / "gh").chmod(0o755)
            state = Path(temp) / "state"
            state.write_text(json.dumps(dict(title=title, additions=lines, deletions=0, head={"ref": branch},
                                             labels=[{"name": name} for name in has])))
            env = dict(os.environ, PATH=f"{temp}:{os.environ['PATH']}", STATE=str(state), PR="issues/1/labels", PULL="pulls/1")
            subprocess.run(["bash", "-c", JOB["steps"][0]["run"]], env=env, check=True, stdout=subprocess.PIPE)
            return [label["name"] for label in json.loads(state.read_text())["labels"]]

    def test_kind_comes_from_the_title(self):
        for kind, types in {"bug fix": ("fix", "revert", "Fix"), "feature": ("feat", "feat(player)", "feat!", "feat(a)!"),
                            "improvement": ("refactor", "perf", "style"), "docs": ("docs",),
                            "behind the scenes": ("ci", "chore", "build", "test")}.items():
            for name in types:
                self.assertEqual(self.label(f"{name}: sample"), [kind, "size: XS"], name)
        for title in ("No type here", "", 'fix "quoted" $(touch x): a', "wip: later"):
            self.assertEqual(self.label(title), ["size: XS"], title)

    def test_size_and_round(self):
        for lines, size in ((0, "XS"), (49, "XS"), (50, "S"), (249, "S"), (250, "M"), (999, "M"), (1000, "L"), (4999, "L"), (5000, "XL")):
            self.assertEqual(self.label(lines=lines), ["bug fix", f"size: {size}"])
        for branch, member in (("ci/round/one", True), ("ci/combined-abc", True), ("ci/rounds", False), ("fix/ci/round/one", False)):
            self.assertEqual("round" in self.label(branch=branch), member)

    def test_only_its_own_labels_change(self):
        self.assertEqual(self.label("feat: sample", 300, has=["docs-not-needed", "bug fix", "bug", "size: XS", "round"]),
                         ["docs-not-needed", "bug", "feature", "size: M"])
        settled = ["bug fix", "size: XS", "ai-slop"]
        self.assertEqual(self.label(has=settled), settled)

    def test_a_label_that_cannot_be_removed_fails_the_job(self):
        global GH
        working, GH = GH, GH.replace('if "DELETE" in sys.argv:', 'if "DELETE" in sys.argv:\n    sys.exit(1)\nif False:')
        try:
            with self.assertRaises(subprocess.CalledProcessError):
                self.label("feat: sample", has=["bug fix"])
        finally:
            GH = working

    def test_forks_and_dependabot_are_left_alone(self):
        for part in ("head.repo.full_name == github.repository", "user.login != 'dependabot[bot]'", "github.actor != 'dependabot[bot]'"):
            self.assertIn(part, JOB["if"])
        self.assertEqual(JOB["permissions"], {"pull-requests": "write"})
        self.assertEqual(len(JOB["steps"]), 1)


if __name__ == "__main__":
    unittest.main()
