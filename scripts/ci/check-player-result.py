#!/usr/bin/env python3
"""Decide whether a player regression run really tested what it should have.

  check-player-result.py suite SUMMARY.json SPEC.yml TARGET
      In a Mac job, after its suite: the result bundle's summary must be a
      pass whose counts add up, and most tests written for the target must
      have passed. That catches a large part of a suite going missing, not
      one test.
  check-player-result.py gate
      In the result job: every job this event needs must have succeeded, and
      a job may be skipped only when this event doesn't need it. Reads NEEDS
      (toJSON(needs)), EVENT, IOS_ONLY, OPTIMISED and DEVICE_BUILDS from the
      environment.
"""
import json
import os
from pathlib import Path
import re
import sys

TEST = re.compile(rb"^\s*(?:@\w+\s+)*(?:final |override )*func test\w*\(", re.MULTILINE)
# Some tests are compiled for one platform only, so not every one runs: about
# 95% on iPhone and 97% on Apple TV in January 2027.
LEAST = 0.85


def suite(summary, spec, target):
    """Returns what is wrong with one suite's result, or []."""
    spec = Path(spec)
    lines = spec.read_text().split(f"\n  {target}:\n", 1)
    if len(lines) != 2:
        return [f"{spec.name} has no target {target}"]
    block = re.split(r"\n  \w+:\n", lines[1], maxsplit=1)[0]
    files = set()
    for path in re.findall(r"- path: (Tests\S*)", block):
        path = spec.parent / path
        files |= set(path.rglob("*.swift")) if path.is_dir() else {path} if path.suffix == ".swift" else set()
    written = sum(len(TEST.findall(file.read_bytes())) for file in files)
    counts = [summary.get(key) for key in ("totalTestCount", "passedTests", "skippedTests", "expectedFailures", "failedTests")]
    if any(type(count) is not int for count in counts):
        return ["The result bundle's summary has no test counts"]
    total, passed, skipped, expected, failed = counts
    print(f"{target}: {passed} of {total} tests passed; {written} are written in its files")
    wrong = []
    if summary.get("result") != "Passed" or failed:
        wrong.append(f"The result bundle says {summary.get('result')} with {failed} failures")
    if passed + skipped + expected + failed != total:
        wrong.append(f"{total} tests started but only {passed + skipped + expected + failed} finished")
    if not written or passed < written * LEAST:
        wrong.append(f"Only {passed} tests passed, of {written} written for {target}")
    return wrong


def gate(needs, event, ios_only=False, optimised=False, device_builds=False):
    """Returns what is wrong with a whole run, or []."""
    changes = needs["changes"]
    if changes["result"] != "success":
        return [f"changes: {changes['result']}"]
    out = changes["outputs"]
    flags = {}
    for name in ("app", "tvos", "device_builds"):
        if out.get(name) not in ("true", "false"):
            return [f"changes gave no answer for {name}: {out.get(name)!r}"]
        flags[name] = out[name] == "true"
    member = out.get("round") == "true"
    if member and event != "pull_request":
        return [f"Only a pull request can be a round member, not a {event} run"]
    builds = ["normal"]
    if event == "pull_request":
        if not flags["app"] and (flags["tvos"] or flags["device_builds"]):
            return ["changes found Apple TV or project changes but no app change"]
        ios, tvos, devices = (wanted and not member for wanted in (flags["app"], flags["tvos"], flags["device_builds"]))
    elif event == "push":
        ios, tvos, devices = True, False, flags["device_builds"]
        builds = ["optimised"]
    elif event == "workflow_dispatch":
        ios, tvos, devices = True, not ios_only, device_builds
        builds += ["optimised"] if optimised else []
    else:
        return [f"No rule for the event {event!r}"]
    wrong = []
    chosen = [entry.get("build", "normal") for entry in json.loads(out.get("ios") or "[]")]
    if chosen != builds:
        wrong.append(f"The iOS builds were {chosen}, but this run needs {builds}")
    for job, needed in (("validate", ios), ("tvos-tests", tvos), ("device-builds", devices)):
        want = "success" if needed else "skipped"
        if needs[job]["result"] != want:
            wrong.append(f"{job}: {needs[job]['result']}, but this run needs {want}")
    return wrong


def main(arguments):
    if arguments[:1] == ["suite"] and len(arguments) == 4:
        wrong = suite(json.loads(Path(arguments[1]).read_text()), *arguments[2:])
    elif arguments == ["gate"]:
        needs = json.loads(os.environ["NEEDS"])
        for name, job in needs.items():
            print(f"{name}: {job['result']}")
        on = {name.lower(): os.environ.get(name) == "true" for name in ("IOS_ONLY", "OPTIMISED", "DEVICE_BUILDS")}
        wrong = gate(needs, os.environ["EVENT"], **on)
    else:
        print(__doc__)
        return 2
    for line in wrong:
        print(f"::error::{line}")
    return 1 if wrong else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
