#!/usr/bin/env python3
"""Find a push that already built and passed exactly this engine.

The Lucid Engine workflow runs this for a pull request that changes the
engine, on the checked-out merge commit. It looks for a push run from the last
14 days, on main or an experiment/lucid-engine-* branch of this repository,
whose commit has the same engine/ folder and the same workflow file, and whose
jobs all succeeded, none skipped. It writes run=<link> to GITHUB_OUTPUT, or an
empty value when there is none. Any error makes the caller build as usual.

This file is in engine/, so a change to it is a different engine too.
"""
import datetime
import json
import os
from pathlib import Path
import subprocess
import sys

REPO = "blurbery/vivid"
WORKFLOW = ".github/workflows/lucid-engine.yml"
DAYS = 14
SLICES = ("ios-arm64", "ios-arm64-simulator", "tvos-arm64", "tvos-arm64-simulator")
# As in publish_package.py, which a test keeps the same.
REQUIRED_JOBS = tuple(f"Build {name}" for name in SLICES) + (
    "libdovi C API test", "libass host tests", "Silo direct engine", "Package xcframeworks")


def gh(*arguments):
    done = subprocess.run(["gh", "api", *arguments], check=True, capture_output=True, text=True, timeout=20)
    return json.loads(done.stdout)


def this_engine():
    """The Git hashes of engine/ and the workflow in the checkout."""
    root = Path(__file__).resolve().parents[1]
    return tuple(subprocess.check_output(["git", "-C", str(root), "rev-parse", "--verify", f"HEAD:{path}"],
                                         text=True).strip() for path in ("engine", WORKFLOW))


def eligible(run):
    branch = run["head_branch"] or ""
    return (run["event"] == "push" and run["status"] == "completed" and run["conclusion"] == "success"
            and (run["head_repository"] or {}).get("full_name") == REPO
            and (branch == "main" or branch.startswith("experiment/lucid-engine-")))


def engines(shas):
    """The same two hashes for each commit, in one request."""
    fields = " ".join(f'e{i}: object(expression: "{sha}:engine") {{ oid }} '
                      f'w{i}: object(expression: "{sha}:{WORKFLOW}") {{ oid }}' for i, sha in enumerate(shas))
    owner, name = REPO.split("/")
    found = gh("graphql", "-f", f'query=query {{ repository(owner: "{owner}", name: "{name}") {{ {fields} }} }}')
    found = found["data"]["repository"]
    return [tuple((found[f"{kind}{i}"] or {}).get("oid") for kind in "ew") for i in range(len(shas))]


def complete(run):
    jobs = gh(f"repos/{REPO}/actions/runs/{run['id']}/jobs?per_page=100")["jobs"]
    ended = {job["name"]: job["conclusion"] for job in jobs}
    return all(ended.get(name) == "success" for name in REQUIRED_JOBS)


def find(wanted, now=None):
    now = now or datetime.datetime.now(datetime.timezone.utc)
    since = (now - datetime.timedelta(days=DAYS)).strftime("%Y-%m-%dT%H:%M:%SZ")
    runs = gh(f"repos/{REPO}/actions/workflows/lucid-engine.yml/runs"
              f"?event=push&status=success&per_page=50&created=%3E%3D{since}")["workflow_runs"]
    runs = [run for run in runs if eligible(run) and run["created_at"] >= since]
    for run, engine in zip(runs, engines([run["head_sha"] for run in runs]) if runs else []):
        if engine == wanted and complete(run):
            return run
    return None


def main():
    run = find(this_engine())
    with open(os.environ["GITHUB_OUTPUT"], "a") as output:
        output.write(f"run={run['html_url'] if run else ''}\n")
    message = (f"This engine already passed in {run['html_url']} ({run['head_branch']}), so it isn't built again."
               if run else "No push in the last 14 days passed with this engine, so it is built.")
    print(message)
    if os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as summary:
            summary.write(message + "\n")


if __name__ == "__main__":
    sys.exit(main())
