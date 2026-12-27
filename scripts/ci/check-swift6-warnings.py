#!/usr/bin/env python3
"""Fail when a build log has a warning in the app that Swift 6 would refuse.

The app builds in Swift 5 language mode with complete concurrency checking, so
the compiler reports what Swift 6 would refuse, mostly data races, as warnings
ending "this is an error in the Swift 6 language mode". This reads the log of
a finished xcodebuild build and lists those in the app and its extensions.

A warning in one of this repository's files counts by its path. One anywhere
else, such as in generated code or with no file at all, counts by the target
being compiled when it was printed. Tests and packages are left out, and so
are concurrency warnings without that ending.

  python3 scripts/ci/check-swift6-warnings.py /tmp/player-build.log
"""
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[2]
MARKER = "this is an error in the Swift 6 language mode"
WARNING = re.compile(r"^(?P<file>\S.*?):(?P<line>\d+)(:\d+)?: warning: (?P<message>.+)$")
TARGET = re.compile(r"\(in target '([^']+)' from project '[^']+'\)")
FINISHED = re.compile(r"^\*\* (TEST )?BUILD SUCCEEDED \*\*")
APPS = {"Vivid", "VividTV"}
EXTENSIONS = {"VividDownloadsActivity", "VividTVTopShelf"}


def warnings_in(lines, root=ROOT):
    """Returns ([(file, line, message)], whether the build finished and
    compiled an app). A warning repeated in the log is listed once. One in
    no file of this repository is listed under its target, at line 0."""
    app = Path(root) / "iosApp"
    found, finished, compiled, target = set(), False, False, None
    for line in lines:
        line = line.rstrip()
        if FINISHED.match(line):
            finished = True
        named = TARGET.search(line)
        if named:
            target = named[1]
            if line.startswith("SwiftCompile ") and target in APPS:
                compiled = True
        match = WARNING.match(line) if MARKER in line else None
        if not match:
            continue
        file, message = Path(match["file"]), match["message"].split(f"; {MARKER}")[0]
        if file.is_relative_to(app):
            if not file.is_relative_to(app / "Tests"):
                found.add((str(file.relative_to(root)), int(match["line"]), message))
        elif target in APPS | EXTENSIONS and "SourcePackages" not in file.parts:
            found.add((target, 0, f"{message} ({file.name})"))
    return sorted(found), finished and compiled


def main(arguments):
    if len(arguments) != 1:
        print(__doc__)
        return 2
    with open(arguments[0], errors="replace") as log:
        found, complete = warnings_in(log)
    # A log that stopped early, or that compiled no app, proves nothing.
    if not complete:
        print("::error::The build log doesn't show a finished build that compiled the app")
        return 1
    for file, line, message in found:
        if line:
            print(f"::error file={file},line={line}::Swift 6 would refuse this: {message}")
        else:
            print(f"::error::Swift 6 would refuse this in {file}, outside its source files: {message}")
    if found:
        print(f"{len(found)} warning(s) that Swift 6 would treat as errors. Fix the cause rather than silencing them.")
        return 1
    print("The app has no warnings that Swift 6 would treat as errors.")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
