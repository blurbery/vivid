#!/usr/bin/env python3
"""Run focused tests on one existing simulator, taking turns with other runs.

Two xcodebuild test runs on one simulator kill each other's test host, so
every checkout on this Mac shares one lock per simulator, and at most two
runs go at once. Generate iosApp/Vivid.xcodeproj for the platform first, then:

  scripts/dev/simulator-test.py --platform ios \\
    --only-testing VividTests/SleepTimerTests
  scripts/dev/simulator-test.py --simulator 'iPad Pro 13-inch (M5)' \\
    --only-testing VividTests/SleepTimerTests -- -derivedDataPath DIR

--platform takes whichever of the usual test simulators is free. Name one or
more with --simulator to choose from those instead. Everything after -- goes
to xcodebuild. To hold the simulator for less time, run
xcodebuild build-for-testing first and add --without-building here.

It never creates, clones, erases or deletes a simulator, never uninstalls an
app and never stops anyone else's process. It shuts the simulator down again
only if it booted it. If the simulator was already running, restart it before
opening Vivid there.
"""
import argparse
import contextlib
import fcntl
import json
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[2]
MAX_RUNS = 2
# The simulators --platform may use, in order. Never "any installed one":
# the rest may be kept for something else.
USUAL = {
    "ios": ["iPhone 18 Pro", "iPhone Duo", "iPad Pro 13-inch (M5)"],
    "tvos": ["Apple TV 4K (4th generation)"],
}
SCHEMES = {"ios": "Vivid", "tvos": "VividTV"}

USAGE, NO_SIMULATOR, MEMORY, WAIT_LIMIT, NO_TESTS, ENDED_EARLY = 2, 10, 11, 12, 13, 14
EXIT_CODES = """exit codes:
  0    the selected tests passed; the last line counts any that were skipped
  1    a test failed, though xcodebuild reported success
  2    wrong arguments, such as no test filter
  10   the simulator is missing, can't be booted or can't be checked
  11   too much memory in use to start
  12   still waiting for a simulator at the time limit
  13   no tests ran, or a filter matched none
  14   the run ended early or its result can't be read, so run it again
  128+ stopped by a signal
  Any other code is xcodebuild's own, such as 65 for a failed build or test."""

# These would undo the choices above, or start a second kind of run.
BLOCKED = {"-destination", "-only-testing", "-enumerate-tests", "-parallel-testing-enabled",
           "-parallel-testing-worker-count", "-maximum-parallel-testing-workers",
           "-maximum-concurrent-test-simulator-destinations",
           "-maximum-concurrent-test-device-destinations",
           "test", "test-without-building", "build", "build-for-testing", "clean", "analyze",
           "archive", "install"}
# A tool that drives a simulator for someone keeps one xcodebuild test open for
# as long as they look at it, and sits idle. It needs its simulator to itself,
# but it isn't one of the MAX_RUNS.
DRIVER = re.compile(r"\s-only-testing[: ]AgentDeviceRunner\w*/")
# What a result says when something outside the run killed its test host. A
# crash in the app (signal abrt, trap or segv) is an ordinary test failure.
KILLED = re.compile(r"signal (?:kill|term)\b", re.IGNORECASE)


class Refused(Exception):
    def __init__(self, code, message):
        super().__init__(message)
        self.code = code


class Stopped(Exception):
    def __init__(self, signum):
        super().__init__(signal.Signals(signum).name)
        self.code = 128 + signum


class Signals:
    """Turns the first stop signal into Stopped, but not halfway through a held block."""

    def __init__(self):
        self.pending = None
        self.holding = False

    def install(self):
        for signum in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
            if signum != signal.SIGHUP or signal.getsignal(signum) != signal.SIG_IGN:  # nohup
                signal.signal(signum, self.receive)

    def receive(self, signum, _frame):
        if self.pending is None:
            self.pending = signum
            if not self.holding:
                raise Stopped(signum)

    @contextlib.contextmanager
    def held(self):
        self.holding = True
        try:
            yield
        finally:
            self.holding = False
        if self.pending is not None:
            raise Stopped(self.pending)


def say(message):
    # A closed pipe must not stop the clean-up.
    try:
        print(f"simulator-test: {message}", flush=True)
    except OSError:
        # Nor may the text still buffered change the exit code at the end.
        with open(os.devnull, "w") as nowhere:
            os.dup2(nowhere.fileno(), sys.stdout.fileno())


def tool(*command, timeout=60, allowed=(0,)):
    env = dict(os.environ, LC_ALL="C", PATH=os.environ.get("PATH", "") + ":/usr/bin:/bin:/usr/sbin:/sbin")
    try:
        # Its own session, so Ctrl-C can't cut a boot or a shutdown short.
        done = subprocess.run(command, capture_output=True, encoding="utf-8", errors="replace",
                              stdin=subprocess.DEVNULL, timeout=timeout, env=env, start_new_session=True)
    except (OSError, subprocess.TimeoutExpired) as error:
        raise Refused(NO_SIMULATOR, f"{command[0]} didn't work: {error}")
    if done.returncode not in allowed:
        raise Refused(NO_SIMULATOR, f"{' '.join(command[:3])} failed: {done.stderr.strip() or done.returncode}")
    return done.stdout


def duration(seconds):
    minutes, seconds = divmod(max(0, int(seconds)), 60)
    return f"{minutes}m {seconds:02d}s" if minutes else f"{seconds}s"


# Simulators

def simulators():
    """Every available iOS and tvOS simulator by UDID."""
    found = {}
    for runtime, devices in json.loads(tool("xcrun", "simctl", "list", "devices", "available", "--json"))["devices"].items():
        # A device can have a runtime of its own, such as iOS-27-2-iPhone19-4.
        match = re.search(r"\.(iOS|tvOS)-(\d+(?:-\d+)*)(?:-|$)", runtime)
        for device in devices if match else []:
            found[device["udid"]] = dict(udid=device["udid"], name=device["name"], state=device["state"],
                                         platform=match[1].lower(),
                                         version=tuple(int(part) for part in match[2].split("-")))
    return found


def choose(devices, platform, wanted):
    """The simulators the caller accepts, in order; the newest runtime when a name has several."""
    chosen = []
    for name in wanted or USUAL[platform]:
        matches = [device for device in devices.values()
                   if (name == device["name"] or name.upper() == device["udid"]) and platform in (None, device["platform"])]
        if matches:
            chosen.append(max(matches, key=lambda device: device["version"]))
        elif wanted:
            raise Refused(NO_SIMULATOR, f"no available simulator is called {name}")
    if not chosen:
        names = sorted({device["name"] for device in devices.values() if device["platform"] == platform})
        raise Refused(NO_SIMULATOR, "none of the usual test simulators is installed; pick one with --simulator: "
                      + (", ".join(names) or "none available"))
    if len({device["platform"] for device in chosen}) > 1:
        raise Refused(USAGE, "the simulators must all be iOS or all be tvOS")
    return chosen


# Runs already going

def destinations(arguments, devices):
    """The simulators an xcodebuild command line names, or None if it names no simulator.

    When it doesn't say which one, that is every simulator of its platform.
    An empty set means it names no destination at all.
    """
    found, simulator = set(), False
    values = re.findall(r"\s-destination\s+(.*?)(?=\s-[A-Za-z]|$)", arguments)
    for value in values:
        fields = dict(field.strip().split("=", 1) for field in value.split(",") if "=" in field)
        udid = fields.get("id", " ").split(" ")[0].upper()
        # ps joins arguments with spaces, so more may follow the name.
        name = max((device["name"] for device in devices.values()
                    if (fields.get("name", "") + " ").startswith(device["name"] + " ")), key=len, default=None)
        if udid in devices:
            found.add(udid)
        elif (platform := fields.get("platform", "iOS Simulator" if name else "")).startswith(("iOS Simulator", "tvOS Simulator")):
            simulator = True
            system = platform.split()[0].lower()
            found.update(key for key, device in devices.items()
                         if (device["name"] == name if name else device["platform"] == system))
    return found if found or simulator or not values else None


def test_processes(devices):
    """Every xcodebuild test on a simulator, whoever started it: the simulators
    it uses, what to call it, and whether it counts as a run.

    The executable has to be xcodebuild itself: matching command lines alone
    also finds shells that only mention it, such as ones waiting for it. comm
    is asked for last because macOS cuts it short in any other column.
    """
    ages = {}
    for line in tool("ps", "-axwwo", "pid=,etime=,comm=").splitlines():
        fields = line.split(None, 2)
        if len(fields) == 3 and os.path.basename(fields[2].strip()) == "xcodebuild":
            ages[fields[0]] = fields[1]
    runs = []
    if ages:
        for line in tool("ps", "-wwo", "pid=,args=", "-p", ",".join(ages), allowed=(0, 1)).splitlines():
            pid, _, arguments = line.strip().partition(" ")
            if {"test", "test-without-building"} & set(arguments.split()):
                on = destinations(arguments, devices)
                if on is not None:
                    where = ", ".join(sorted(devices[udid]["name"] for udid in on)) or "no simulator named"
                    runs.append((on, f"{where}: xcodebuild pid {pid}, started outside this script, running for {ages[pid]}",
                                 not DRIVER.search(arguments)))
    return runs


class Locks:
    """One file per simulator, held with flock for as long as the run lasts.

    The kernel drops an flock when its process ends, however it ends, and
    gives it to one waiter only. So a lock left by a dead process, or one
    whose pid now belongs to something else, is simply free, and the record
    inside is there to tell people who has it. Files are never deleted, since
    two runs could then lock two different files of the same name.
    """

    def __init__(self):
        # Outside the repository, so every worktree shares it. The override is
        # for the tests; runs using different folders don't see each other.
        self.folder = Path(os.environ.get("VIVID_SIMULATOR_LOCK_DIR")
                           or Path.home() / "Library/Caches/vivid-simulator-tests")
        self.fd = None

    def open(self, name):
        try:
            self.folder.mkdir(parents=True, exist_ok=True)
            return os.open(self.folder / name, os.O_RDWR | os.O_CREAT, 0o644)
        except OSError as error:
            raise Refused(NO_SIMULATOR, f"can't open the shared simulator lock: {error}")

    @staticmethod
    def lock(fd):
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            return True
        except BlockingIOError:
            return False

    @staticmethod
    def record(fd):
        try:
            record = json.loads(os.pread(fd, 65536, 0))
            return record if isinstance(record, dict) else {}
        except ValueError:
            return {}

    def held(self):
        """The record of every lock some live run holds. Call with the guard held."""
        found = {}
        for path in self.folder.glob("*.lock"):
            fd = self.open(path.name)
            try:
                if not self.lock(fd):
                    found[path.stem] = self.record(fd)
            finally:
                os.close(fd)
        return found

    def take(self, device):
        fd = self.open(device["udid"] + ".lock")
        if not self.lock(fd):
            os.close(fd)
            return False
        self.fd = fd
        old = self.record(fd)
        if old.get("pid"):
            say(f"taking over the lock on {device['name']} left by pid {old['pid']}, which has ended")
        os.ftruncate(fd, 0)
        os.pwrite(fd, json.dumps(dict(pid=os.getpid(), worktree=str(ROOT), started=time.time(),
                                      simulator=device["name"])).encode(), 0)
        return True

    def release(self):
        if self.fd is not None:
            fd, self.fd = self.fd, None
            os.ftruncate(fd, 0)
            os.close(fd)

    def attempt(self, candidates, devices, patience):
        """Take a free candidate, or say what is in the way."""
        # One caller at a time looks and takes, so two can't both be the second run.
        guard = self.open("guard")
        try:
            deadline = time.monotonic() + min(5, patience)
            while not self.lock(guard):
                if time.monotonic() > deadline:
                    return None, ["another run is checking the simulators"]
                time.sleep(0.05)
            held = self.held()
            runs = [({udid}, "{}: pid {} in {}, for {}".format(
                        record.get("simulator", udid), record.get("pid", "unknown"),
                        record.get("worktree", "an unknown checkout"),
                        duration(time.time() - record.get("started", time.time()))), True)
                    for udid, record in held.items()]
            # A locked simulator's own xcodebuild is already counted.
            runs += [run for run in test_processes(devices) if not run[0] or run[0] - set(held)]
            counted = [text for _, text, counts in runs if counts]
            if len(counted) >= MAX_RUNS:
                return None, [f"{len(counted)} test runs are going, and the limit is {MAX_RUNS}"] + counted
            for device in candidates:
                if not any(device["udid"] in on for on, *_ in runs) and self.take(device):
                    return device, []
            return None, [text for on, text, _ in runs if on & {device["udid"] for device in candidates}]
        finally:
            os.close(guard)

    def wait(self, candidates, devices, limit):
        started = time.monotonic()
        poll = float(os.environ.get("VIVID_SIMULATOR_POLL_SECONDS") or 5)
        last_people, last_said = None, 0
        while True:
            device, blockers = self.attempt(candidates, devices, max(0, limit - (time.monotonic() - started)))
            waited = time.monotonic() - started
            if device:
                say(f"using {device['name']}" + (f" after waiting {duration(waited)}" if waited >= 1 else ""))
                return device
            # The ages change every time; only a different holder is news.
            people = [re.sub(r", (?:running )?for .*", "", text) for text in blockers]
            if waited >= limit or people != last_people or time.monotonic() - last_said >= 60:
                say(f"waiting for a simulator, {duration(waited)} of {duration(limit)}:")
                for text in blockers:
                    say(f"  {text}")
                last_people, last_said = people, time.monotonic()
            if waited >= limit:
                raise Refused(WAIT_LIMIT, f"gave up after {duration(waited)}; nothing was run")
            time.sleep(min(poll, max(0, limit - waited)))


# The run

def check_memory(limit):
    """Refuse at or above the limit, using Activity Monitor's Memory Used."""
    if limit >= 100:
        return
    stats = tool("vm_stat")
    pages = {name: int(count) for name, count in re.findall(r"^(.+?):\s+(\d+)\.", stats, re.MULTILINE)}
    try:
        used = (pages["Anonymous pages"] - pages["Pages purgeable"] + pages["Pages wired down"]
                + pages["Pages occupied by compressor"]) * int(re.search(r"page size of (\d+)", stats)[1])
        percent = used * 100 // int(tool("sysctl", "-n", "hw.memsize"))
    except (KeyError, TypeError, ValueError, ZeroDivisionError):
        raise Refused(MEMORY, "can't work out how much memory is in use; --memory-limit 100 skips this check")
    if percent >= limit:
        raise Refused(MEMORY, f"{percent}% of memory is in use and the limit is {limit}%; "
                      "close something, or change it with --memory-limit")
    say(f"{percent}% of memory in use")


def boot(udid):
    """Boot the simulator if it is off. True when this run booted it."""
    deadline = time.monotonic() + 60
    while (state := simulators().get(udid, {}).get("state")) == "Shutting Down" and time.monotonic() < deadline:
        time.sleep(1)
    if state in ("Booted", "Booting"):
        return False
    try:
        tool("xcrun", "simctl", "boot", udid, timeout=180)
        return True
    except Refused:
        if simulators().get(udid, {}).get("state") in ("Booted", "Booting"):
            return False  # someone else booted it first
        raise


def shut_down(device, devices):
    try:
        if any(device["udid"] in on for on, *_ in test_processes(devices)):
            say(f"left {device['name']} running, because another xcodebuild test is using it")
            return
        tool("xcrun", "simctl", "shutdown", device["udid"], timeout=120)
        say(f"shut down {device['name']}")
    except Refused as error:
        say(f"couldn't shut down {device['name']}: {error}")


def stop(child):
    """Stop this run's own xcodebuild, politely first."""
    for signum, patience in ((signal.SIGINT, 15), (signal.SIGTERM, 5), (signal.SIGKILL, 5)):
        # macOS answers EPERM for a group that has only just ended.
        with contextlib.suppress(ProcessLookupError, PermissionError):
            os.killpg(child.pid, signum)
        with contextlib.suppress(subprocess.TimeoutExpired):
            child.wait(patience)
            return


def command_for(options, device, bundle):
    extra = options.xcodebuild
    command = ["xcodebuild", "test-without-building" if options.without_building else "test"]
    if "-xctestrun" not in extra:
        if not {"-project", "-workspace"} & set(extra):
            command += ["-project", str(ROOT / "iosApp/Vivid.xcodeproj")]
        if "-scheme" not in extra:
            command += ["-scheme", SCHEMES[device["platform"]]]
    command += ["-destination", f"platform={'iOS' if device['platform'] == 'ios' else 'tvOS'} Simulator,id={device['udid']}"]
    command += [f"-only-testing:{name}" for name in options.only_testing]
    # Parallel testing clones the simulator.
    command += ["-parallel-testing-enabled", "NO"]
    if "-test-timeouts-enabled" not in extra:
        # As in CI, so a hung test can't keep the simulator.
        command += ["-test-timeouts-enabled", "YES", "-maximum-test-execution-time-allowance", "60"]
    if "-resultBundlePath" not in extra:
        command += ["-resultBundlePath", str(bundle)]
    return command + extra


def result(bundle, what):
    try:
        return json.loads(tool("xcrun", "xcresulttool", "get", "test-results", what, "--path", str(bundle),
                               "--compact", timeout=180))
    except (Refused, ValueError):
        return None


def test_names(nodes, target=""):
    """Every test in a result as Target/Class/test, without the brackets, and how it ended."""
    for node in nodes:
        inside = node.get("name", "") if "test bundle" in node.get("nodeType", "") else target
        if node.get("nodeType") == "Test Case":
            yield f"{inside}/{node.get('nodeIdentifier', '').split('(')[0]}", node.get("result")
        yield from test_names(node.get("children", []), inside)


def judge(code, bundle, filters):
    """The exit code and the reason, from xcodebuild's code and what the result bundle says."""
    summary = result(bundle, "summary")
    if code < 0:
        return ENDED_EARLY, f"xcodebuild was stopped by {signal.Signals(-code).name}"
    if summary is None:
        return (code, "xcodebuild failed without a readable result") if code else (
            ENDED_EARLY, "xcodebuild left no readable result")
    total, passed, failed, skipped, expected = (
        summary.get(key, 0) for key in ("totalTestCount", "passedTests", "failedTests", "skippedTests", "expectedFailures"))
    counts = f"{total} tests: {passed} passed, {failed} failed, {skipped} skipped"
    for failure in summary.get("testFailures", []):
        if KILLED.search(failure.get("failureText", "")):
            return ENDED_EARLY, f"the test host was killed ({failure['failureText'].strip()}); {counts}"
    if total == 0 and code:
        return code, "xcodebuild failed before any test ran"
    if total - skipped <= 0:
        return NO_TESTS, f"no tests ran; {counts}"
    if passed + failed + skipped + expected < total or summary.get("result") not in ("Passed", "Failed", "Expected Failure"):
        return ENDED_EARLY, f"the run stopped before every test finished; {counts}"
    if code or failed or summary["result"] == "Failed":
        return code or 1, counts
    ran = result(bundle, "tests")
    if ran is None:
        return ENDED_EARLY, "the list of tests in the result can't be read"
    tests = list(test_names(ran.get("testNodes", [])))
    if len(tests) != total or any(ended not in ("Passed", "Skipped", "Expected Failure") for _, ended in tests):
        return ENDED_EARLY, f"the result lists {len(tests)} tests and they don't match its summary; {counts}"
    names = {name for name, ended in tests if ended != "Skipped"}
    for wanted in filters:
        plain = wanted.split("(")[0].rstrip("/")
        if not any(name == plain or name.startswith(plain + "/") for name in names):
            return NO_TESTS, f"no test ran for {wanted}; {counts}"
    return 0, counts


def run(options, signals):
    devices = simulators()
    candidates = choose(devices, options.platform, options.simulator)
    given = options.xcodebuild
    if not {"-project", "-workspace", "-xctestrun"} & set(given) and not (ROOT / "iosApp/Vivid.xcodeproj").exists():
        spec = "project-ios.yml" if candidates[0]["platform"] == "ios" else "project.yml"
        raise Refused(USAGE, f"no iosApp/Vivid.xcodeproj; run xcodegen generate --spec {spec} in iosApp/ first")
    if "-resultBundlePath" in given:
        scratch, bundle = None, Path(given[given.index("-resultBundlePath") + 1])
    else:
        scratch = Path(tempfile.mkdtemp(prefix="vivid-simulator-test-"))
        bundle = scratch / "result.xcresult"
    locks, child, device, booted, code = Locks(), None, None, False, None
    try:
        device = locks.wait(candidates, devices, options.wait)
        check_memory(options.memory_limit)
        with signals.held():
            booted = boot(device["udid"])
        command = command_for(options, device, bundle)
        with signals.held():
            try:
                # Its own process group, so stopping reaches only this run.
                child = subprocess.Popen(command, stdin=subprocess.DEVNULL, start_new_session=True)
            except OSError as error:
                raise Refused(NO_SIMULATOR, f"can't start xcodebuild: {error}")
        code, reason = judge(child.wait(), bundle, options.only_testing)
        say(f"{'PASSED' if code == 0 else f'FAILED, exit {code}'} on {device['name']}: {reason}")
        return code
    finally:
        signals.holding = True  # a stop signal mustn't cut the clean-up short
        if child and child.poll() is None:
            stop(child)
        if booted:
            shut_down(device, devices)
        elif child:
            say(f"{device['name']} was already running; restart it before opening Vivid there")
        locks.release()
        if child and bundle.exists() and (code != 0 or not scratch):
            say(f"result bundle: {bundle}")
        elif scratch:
            shutil.rmtree(scratch, ignore_errors=True)


def parse(arguments):
    own, extra = arguments, []
    if "--" in arguments:
        split = arguments.index("--")
        own, extra = arguments[:split], arguments[split + 1:]
    # xcodebuild's own spelling works too.
    own = [part for argument in own for part in
           (["--only-testing", argument[len("-only-testing:"):]] if argument.startswith("-only-testing:")
            else ["--only-testing"] if argument == "-only-testing" else [argument])]
    parser = argparse.ArgumentParser(description=__doc__, epilog=EXIT_CODES, allow_abbrev=False,
                                     usage="%(prog)s (--platform ios|tvos | --simulator NAME) --only-testing TARGET/CLASS [options] [-- xcodebuild arguments]",
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--platform", choices=sorted(USUAL), help="use whichever usual test simulator is free")
    parser.add_argument("--simulator", action="append", default=[], metavar="NAME",
                        help="an existing simulator's name or UDID; repeat it to accept any of several")
    parser.add_argument("--only-testing", action="append", default=[], metavar="TARGET/CLASS[/TEST]",
                        help="the tests to run; repeat it for more")
    parser.add_argument("--full", action="store_true",
                        help="run a whole suite, which CI does before app changes merge")
    parser.add_argument("--without-building", action="store_true", help="run tests that are already built")
    parser.add_argument("--wait", type=float, default=1800, metavar="SECONDS",
                        help="how long to wait for a simulator (default: %(default)s)")
    parser.add_argument("--memory-limit", type=int, default=75, metavar="PERCENT",
                        help="don't start with this much memory in use; 100 skips the check (default: %(default)s)")
    options = parser.parse_args(own)
    options.xcodebuild = extra
    if not options.platform and not options.simulator:
        parser.error("say which simulator to use with --platform or --simulator")
    wide = [name for name in options.only_testing if not re.fullmatch(r"[^/\s]+/[^/].*", name)]
    if not options.full and (wide or not options.only_testing):
        parser.error((f"{wide[0]} is a whole suite" if wide else "no tests chosen")
                     + "; pass --only-testing TARGET/CLASS for the tests your change needs. CI runs the full suites "
                     "before app changes merge, so use --full only when you need one here")
    for argument in extra:
        if argument in BLOCKED or argument.startswith("-only-testing:"):
            parser.error(f"{argument} can't go after --; this script sets it")
        if re.fullmatch(r"CODE_SIGNING_ALLOWED=NO", argument, re.IGNORECASE):
            parser.error("a test run installs the app, and Vivid can crash at launch without local signing")
    if extra[-1:] == ["-resultBundlePath"]:
        parser.error("-resultBundlePath needs a path")
    return options


def main():
    options = parse(sys.argv[1:])
    signals = Signals()
    signals.install()
    try:
        code = run(options, signals)
        # One that came during the clean-up was held until it was done.
        return 128 + signals.pending if signals.pending else code
    except Refused as error:
        say(str(error))
        return error.code
    except Stopped as error:
        say(f"stopped by {error}")
        return error.code


if __name__ == "__main__":
    sys.exit(main())
