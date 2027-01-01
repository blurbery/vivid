#!/usr/bin/env python3
"""Shares a test bundle's classes between the Macs that run it in player regression.

    test-parts.py VividTests 2 3

prints the xcodebuild arguments for part 2 of 3, one to a line. Every part but
the last names the classes it runs. The last one runs everything the others
don't name, so a class this script can't see or place still runs, once.

The parts are evened out with scripts/ci/test-times.json, each bundle's slower
classes in seconds on a GitHub Mac. A class that isn't there counts by its
number of tests, so the file only needs new figures when one part is much
slower than the rest. A name that no longer exists does no harm.
"""

import json
import re
import sys
from pathlib import Path

ROOT = Path.cwd()
TIMES = Path(__file__).with_name("test-times.json")
# Classes outside the times file average about this long for each test.
SECONDS_PER_TEST = 0.03
CLASS = re.compile(r"^[ \t]*(?:(?:@\w+(?:\([^)\n]*\))?|final|public|open)\s+)*class\s+(\w+)\s*:\s*XCTestCase\b",
                   re.MULTILINE)


def sources(bundle, root):
    if bundle == "VividTVTests":
        spec = root / "iosApp/project-tv-tests.yml"
        if not spec.exists():  # A baseline from before the target had its own file.
            spec = root / "iosApp/project.yml"
        return [root / "iosApp" / path
                for path in re.findall(r"^\s*- path: (Tests/\S+\.swift)\s*$", spec.read_text(), re.MULTILINE)]
    if bundle == "VividTests":
        return sorted((root / "iosApp/Tests").rglob("*.swift"))
    raise ValueError(f"Unknown test bundle {bundle}")


def classes(bundle, root=ROOT):
    """Each test class and its expected seconds."""
    times = json.loads(TIMES.read_text())[bundle]
    found = {}
    for path in sources(bundle, root):
        text = path.read_text()
        starts = list(CLASS.finditer(text))
        for start, following in zip(starts, starts[1:] + [None]):
            body = text[start.end():following.start() if following else len(text)]
            tests = len(re.findall(r"\bfunc\s+test\w*", body))
            found[start[1]] = times.get(start[1], tests * SECONDS_PER_TEST)
    return found


def split(weights, count):
    """Slowest first, each class to the part with the least to do."""
    parts = [[] for _ in range(count)]
    totals = [0.0] * count
    for name in sorted(weights, key=lambda name: (-weights[name], name)):
        least = totals.index(min(totals))
        parts[least].append(name)
        totals[least] += weights[name]
    return [sorted(part) for part in parts], totals


def arguments(bundle, part, count, root=ROOT):
    if not 1 <= part <= count:
        raise ValueError(f"There is no part {part} of {count}")
    parts, totals = split(classes(bundle, root), count)
    if count > 1 and not all(parts):
        raise ValueError(f"{bundle} has too few test classes for {count} parts")
    print(f"{bundle} part {part} of {count}: {len(parts[part - 1])} classes, about {totals[part - 1]:.0f} seconds",
          file=sys.stderr)
    if part < count:
        return [f"-only-testing:{bundle}/{name}" for name in parts[part - 1]]
    return [f"-only-testing:{bundle}"] + [f"-skip-testing:{bundle}/{name}"
                                         for other in parts[:-1] for name in other]


if __name__ == "__main__":
    if len(sys.argv) != 4:
        sys.exit("Usage: test-parts.py BUNDLE PART COUNT")
    print("\n".join(arguments(sys.argv[1], int(sys.argv[2]), int(sys.argv[3]))))
