#!/usr/bin/env python3
"""Run scripts/dev/simulator-test.py against fake Apple tools, with no simulator or Xcode."""
from concurrent.futures import ThreadPoolExecutor
import contextlib
from importlib.util import module_from_spec, spec_from_file_location
import json
import os
from pathlib import Path
import plistlib
import signal
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts/dev/simulator-test.py"
SPEC = spec_from_file_location("simulator_test", SCRIPT)
runner = module_from_spec(SPEC)
SPEC.loader.exec_module(runner)

PHONE, DUO, PAD, TV = "PHONE-ID", "DUO-ID", "PAD-ID", "TV-ID"
DEVICES = {
    "com.apple.CoreSimulator.SimRuntime.iOS-27-2":
        [("iPhone 18 Pro", PHONE), ("iPad Pro 13-inch (M5)", PAD), ("Something else", "OTHER-ID")],
    # iPhone Duo has a runtime of its own.
    "com.apple.CoreSimulator.SimRuntime.iOS-27-2-iPhone19-4": [("iPhone Duo", DUO)],
    "com.apple.CoreSimulator.SimRuntime.tvOS-27-2": [("Apple TV 4K (4th generation)", TV)],
}
CHOSEN = "VividTests/SleepTimerTests"

# One program stands in for every tool, going by the name it was run as. The
# fake ps is the real one with the real xcodebuild processes swapped for the
# fake ones, so tests running on this Mac don't count.
FAKE = r'''
import json, os, signal, subprocess, sys, time
from pathlib import Path
folder, name, args = Path(os.environ["FAKE_FOLDER"]), Path(sys.argv[0]).name, sys.argv[1:]

def log(*words):
    with open(folder / "calls", "a") as calls:
        calls.write(" ".join(words) + "\n")

if name == "xcrun" and args[0] == "simctl":
    log(*args)
    if args[1] == "list":
        devices = json.loads((folder / "devices").read_text())
        print(json.dumps({"devices": {runtime: [
            dict(name=n, udid=u, state=(folder / u).read_text() if (folder / u).exists() else "Shutdown")
            for n, u in found] for runtime, found in devices.items()}}))
    elif args[1] in ("boot", "shutdown"):
        (folder / args[2]).write_text("Booted" if args[1] == "boot" else "Shutdown")
elif name == "xcrun":
    print((Path(args[args.index("--path") + 1]) / args[3]).read_text())
elif name == "xcodebuild" and "build-for-testing" in args:
    me = folder / "building" / str(os.getpid())
    me.touch()
    log("build", *args)
    def stop(*_):
        time.sleep(float(os.environ.get("FAKE_STOP_SECONDS", "0")))
        me.unlink(missing_ok=True)
        log("build-end")
        sys.exit(int(os.environ.get("FAKE_BUILD_CODE", "0")))
    signal.signal(signal.SIGINT, stop)
    while (folder / "hold-builds").exists():
        time.sleep(0.02)
    stop()
elif name == "xcodebuild":
    udid = args[args.index("-destination") + 1].split("id=")[1]
    me = folder / "running" / str(os.getpid())
    me.write_text("/fake/xcodebuild " + " ".join(args))
    log("start", udid, *args)
    def end(*_):
        log("end", udid)
        me.unlink()
        sys.exit(int(os.environ.get("FAKE_CODE", "0")))
    signal.signal(signal.SIGINT, end)
    while not (folder / ("finish-" + udid)).exists():
        if not me.exists():
            sys.exit(1)  # the test is over
        time.sleep(0.02)
    bundle = Path(args[args.index("-resultBundlePath") + 1])
    bundle.mkdir()
    started = sum(line.startswith("start ") for line in (folder / "calls").read_text().splitlines())
    lost = started <= int(os.environ.get("FAKE_LOST", "0"))
    for part in ("summary", "tests"):
        if (folder / part).exists():
            (bundle / part).write_text((folder / (f"lost-{part}" if lost else part)).read_text())
    if lost:
        os.environ["FAKE_CODE"] = "65"
    end()
elif name == "ps":
    fakes = {}
    for entry in (folder / "running").iterdir():
        try:
            os.kill(int(entry.name), 0)
            fakes[entry.name] = entry.read_text()
        except (OSError, ValueError):
            pass
    if "pid=,etime=,comm=" in args:
        real = subprocess.run(["/bin/ps", *args], capture_output=True, text=True, check=True).stdout
        print("\n".join(line for line in real.splitlines() if not line.endswith("xcodebuild")))
        print("\n".join(f"{pid} 01:00 /fake/xcodebuild" for pid in fakes))
    elif "pid=,args=" in args:
        print("\n".join(f"{pid} {fakes[pid]}" for pid in args[-1].split(",") if pid in fakes))
    else:
        os.execv("/bin/ps", ["ps", *args])
elif name == "vm_stat":
    print("Mach Virtual Memory Statistics: (page size of 1 bytes)\nAnonymous pages: 40.\nPages purgeable: 5.\n"
          "Pages wired down: 10.\nPages occupied by compressor: 5.")
elif name == "sysctl":
    print(100)
'''


def summary(total=1, passed=None, failed=0, skipped=0, result="Passed", failures=()):
    return dict(totalTestCount=total, passedTests=total - failed - skipped if passed is None else passed, failedTests=failed,
                skippedTests=skipped, expectedFailures=0, result=result, testFailures=[{"failureText": text} for text in failures])


def listing(*names, ended="Passed"):
    return {"testNodes": [{"nodeType": "Test Plan", "name": "Vivid", "children": [
        {"nodeType": "Unit test bundle", "name": "VividTests", "children": [
            {"nodeType": "Test Case", "nodeIdentifier": name, "result": ended} for name in names]}]}]}


class SimulatorTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name)
        (self.folder / "bin").mkdir()
        (self.folder / "running").mkdir()
        (self.folder / "building").mkdir()
        (self.folder / "calls").touch()
        (self.folder / "devices").write_text(json.dumps(DEVICES))
        self.results(summary(), listing("SleepTimerTests/testA()"))
        for name in ("xcrun", "xcodebuild", "ps", "vm_stat", "sysctl"):
            tool = self.folder / "bin" / name
            tool.write_text(f"#!{sys.executable}\n{FAKE}")
            tool.chmod(0o755)
        self.env = dict(os.environ, PATH=f"{self.folder / 'bin'}:{os.environ['PATH']}", FAKE_FOLDER=str(self.folder),
                        VIVID_SIMULATOR_LOCK_DIR=str(self.folder / "locks"), VIVID_SIMULATOR_POLL_SECONDS="0.05",
                        TMPDIR=str(self.folder))

    def results(self, *parts):
        for name, part in zip(("summary", "tests"), parts):
            (self.folder / name).write_text(json.dumps(part))

    def start(self, *arguments, filters=("--only-testing", CHOSEN), extra=(), project=None, **env):
        # Each has a build folder of its own unless it names a project.
        self.started_so_far = getattr(self, "started_so_far", 0) + 1
        project = project or f"Fake{self.started_so_far}.xcodeproj"
        process = subprocess.Popen([sys.executable, SCRIPT, *arguments, *filters, "--", "-project", project, *extra],
                                   stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, env=dict(self.env, **env))
        self.addCleanup(process.stdout.close)
        self.addCleanup(process.wait)
        self.addCleanup(process.kill)
        return process

    def calls(self, first=""):
        return [line for line in (self.folder / "calls").read_text().splitlines() if line.startswith(first)]

    def until(self, check, what):
        deadline = time.monotonic() + 20
        while not check():
            self.assertLess(time.monotonic(), deadline, f"never saw {what}: {self.calls()}")
            time.sleep(0.02)

    def started(self, count):
        self.until(lambda: len(self.calls("start")) >= count, f"{count} runs")

    def finish(self, *udids):
        for udid in udids:
            (self.folder / f"finish-{udid}").touch()

    def says(self, process, text):
        """Read what a waiting run prints until it says this."""
        seen = ""

        def give_up():
            process.kill()
            # The fake tools would keep its output open.
            for entry in [*(self.folder / "running").iterdir(), *(self.folder / "building").iterdir()]:
                with contextlib.suppress(OSError):
                    os.kill(int(entry.name), signal.SIGKILL)

        late = threading.Timer(20, give_up)
        late.start()
        try:
            while text not in seen:
                line = process.stdout.readline()
                self.assertTrue(line, f"ended or timed out without saying {text!r}: {seen}")
                seen += line
        finally:
            late.cancel()
        return seen

    def ends(self, process, code):
        output = process.communicate(timeout=30)[0]
        self.assertEqual(process.returncode, code, output)
        return output

    def leave_lock(self, udid, **record):
        (self.folder / "locks").mkdir(exist_ok=True)
        (self.folder / "locks" / f"{udid}.lock").write_text(json.dumps(record))

    # Taking turns

    def test_two_callers_take_turns_on_one_simulator(self):
        first = self.start("--simulator", "iPhone Duo")
        self.started(1)
        second = self.start("--simulator", "iPhone Duo")
        self.says(second, f"iPhone Duo: pid {first.pid} in {ROOT}, for ")
        self.assertEqual(len(self.calls("start")), 1)
        self.finish(DUO)
        self.assertIn("PASSED", self.ends(first, 0))
        self.assertIn("PASSED", self.ends(second, 0))
        self.assertEqual([line.split()[0] for line in self.calls() if line.split()[0] in ("start", "end")],
                         ["start", "end", "start", "end"])

    def test_any_ios_simulator_uses_a_free_one(self):
        first = self.start("--platform", "ios")
        self.started(1)
        second = self.start("--platform", "ios")
        self.started(2)
        self.finish(PHONE, DUO)
        self.assertIn("using iPhone 18 Pro\n", self.ends(first, 0))
        self.assertIn("using iPhone Duo\n", self.ends(second, 0))

    def test_only_two_runs_at_once(self):
        first, second = self.start("--simulator", "iPhone Duo"), self.start("--platform", "tvos")
        self.started(2)
        third = self.start("--simulator", "iPad Pro 13-inch (M5)")
        self.says(third, "2 builds or test runs are going, and the limit is 2")
        self.assertEqual(len(self.calls("start")), 2)
        self.finish(DUO, PAD)
        self.ends(first, 0)
        self.ends(third, 0)
        self.assertIsNone(second.poll())
        self.finish(TV)
        self.ends(second, 0)

    def test_callers_starting_together_keep_to_the_limit(self):
        udids = {"iPhone 18 Pro": PHONE, "iPhone Duo": DUO, "iPad Pro 13-inch (M5)": PAD,
                 "Apple TV 4K (4th generation)": TV}
        callers = [self.start("--simulator", name) for name in udids]
        self.started(2)
        time.sleep(0.5)
        self.assertEqual(len(self.calls("start")), 2)
        self.finish(*udids.values())
        for caller in callers:
            self.ends(caller, 0)

    def test_the_time_limit(self):
        first = self.start("--simulator", "iPhone Duo")
        self.started(1)
        second = self.start("--simulator", "iPhone Duo", "--wait", "0.3")
        output = self.ends(second, runner.WAIT_LIMIT)
        self.assertIn(f"pid {first.pid}", output)
        self.assertIn("no tests were run", output)
        self.assertEqual(len(self.calls("start")), 1)
        self.finish(DUO)
        self.ends(first, 0)

    # Building first

    def hold_builds(self):
        (self.folder / "hold-builds").touch()

    def let_builds_finish(self):
        (self.folder / "hold-builds").unlink()

    def building(self, count):
        self.until(lambda: len(self.calls("build ")) >= count, f"{count} builds")

    def test_a_build_does_not_hold_a_simulator(self):
        self.hold_builds()
        builder = self.start("--simulator", "iPhone Duo")
        self.building(1)
        self.finish(DUO)
        self.ends(self.start("--simulator", "iPhone Duo", "--without-building", "--wait", "0"), 0)
        self.assertEqual(len(self.calls("build ")), 1)
        self.let_builds_finish()
        self.assertIn("PASSED", self.ends(builder, 0))
        self.assertIn("-destination generic/platform=iOS Simulator -project Fake1.xcodeproj", self.calls("build ")[0])
        self.assertNotIn("-only-testing", self.calls("build ")[0])
        self.assertIn(f"start {DUO} test-without-building ", self.calls("start")[-1])

    def test_a_failed_build_touches_no_simulator(self):
        output = self.ends(self.start("--simulator", "iPhone Duo", FAKE_BUILD_CODE="65"), 65)
        self.assertIn("the build failed, so no simulator was used", output)
        self.assertEqual(self.calls("start") + self.calls("simctl boot"), [])
        self.assertEqual(list(self.folder.glob("vivid-simulator-test-*")), [])

    def test_builds_and_runs_share_the_limit(self):
        running = self.start("--simulator", "iPhone Duo")
        self.started(1)
        self.hold_builds()
        builder = self.start("--platform", "tvos")
        self.building(2)
        third, fourth = self.start("--simulator", "iPad Pro 13-inch (M5)"), self.start("--simulator", "iPhone 18 Pro", "--without-building")
        for waiting in (third, fourth):
            self.says(waiting, "2 builds or test runs are going, and the limit is 2")
        self.assertEqual((len(self.calls("build ")), len(self.calls("start"))), (2, 1))
        # Copies from before builds were counted look only at *.lock.
        self.assertTrue((self.folder / "locks/build-0.lock").read_text())
        self.finish(DUO, TV, PAD, PHONE)
        self.let_builds_finish()
        for caller in (running, builder, third, fourth):
            self.ends(caller, 0)

    def test_nobody_builds_over_a_build_that_is_being_tested(self):
        first = self.start("--simulator", "iPhone Duo", project="Same.xcodeproj")
        self.started(1)
        again = self.start("--simulator", "iPhone 18 Pro", project="./Same.xcodeproj")
        self.says(again, f"pid {first.pid} in {ROOT}")
        self.assertEqual(len(self.calls("build ")), 1)
        # But another run can test the same finished build.
        self.finish(PAD)
        self.ends(self.start("--simulator", "iPad Pro 13-inch (M5)", "--without-building", project="Same.xcodeproj"), 0)
        self.finish(DUO, PHONE)
        self.ends(first, 0)
        self.ends(again, 0)
        self.assertEqual(len(self.calls("build ")), 2)

    def test_stopping_a_build_ends_it_before_the_next_gets_its_turn(self):
        self.hold_builds()
        first = self.start("--simulator", "iPhone Duo", project="Same.xcodeproj", FAKE_STOP_SECONDS="0.5")
        self.building(1)
        second = self.start("--simulator", "iPhone Duo", project="Same.xcodeproj")
        self.says(second, "waiting for the build folder")
        self.finish(DUO)
        first.send_signal(signal.SIGTERM)
        self.ends(first, 128 + signal.SIGTERM)
        self.building(2)
        self.let_builds_finish()
        self.ends(second, 0)
        self.assertEqual([line.split()[0] for line in self.calls("build")], ["build", "build-end"] * 2)

    def test_a_build_outliving_its_killed_script_keeps_its_folder_and_turn(self):
        self.hold_builds()
        first = self.start("--simulator", "iPhone Duo", project="Same.xcodeproj")
        self.building(1)
        first.kill()
        first.wait()
        build = next((self.folder / "building").iterdir())
        self.addCleanup(lambda: build.exists() and os.kill(int(build.name), signal.SIGKILL))
        self.assertIn("gave up", self.ends(
            self.start("--simulator", "iPhone Duo", "--wait", "0.3", project="Same.xcodeproj"), runner.WAIT_LIMIT))
        self.assertTrue(runner.Locks.record(os.open(self.folder / "locks/build-0.lock", os.O_RDONLY)))
        self.finish(DUO)
        second = self.start("--simulator", "iPhone Duo", project="Same.xcodeproj")
        self.says(second, "waiting for the build folder")
        self.let_builds_finish()
        self.ends(second, 0)
        self.assertEqual([line.split()[0] for line in self.calls("build")], ["build", "build-end"] * 2)

    def test_the_limit_counts_only_waiting(self):
        first = self.start("--simulator", "iPhone Duo", "--without-building")
        self.started(1)
        self.hold_builds()
        builder = self.start("--simulator", "iPhone Duo", "--wait", "3")
        self.building(1)
        time.sleep(3.5)
        self.let_builds_finish()
        self.says(builder, "waiting for a simulator, 0s of 3s")
        self.finish(DUO)
        self.ends(first, 0)
        self.ends(builder, 0)

    def test_the_build_goes_without_the_tests_options(self):
        extra = ["-resultBundlePath", str(self.folder / "mine"), "-quiet", "-collect-test-diagnostics", "on-failure",
                 "-skip-testing:VividTests/A", "-retry-tests-on-failure", "-derivedDataPath", "Products"]
        self.finish(DUO)
        self.ends(self.start("--simulator", "iPhone Duo", extra=extra), 0)
        self.assertTrue(self.calls("build ")[0].endswith("-project Fake1.xcodeproj -quiet -derivedDataPath Products"))
        run = self.calls("start")[0]
        self.assertTrue(run.endswith(" ".join(extra)))
        self.assertEqual(run.count("-collect-test-diagnostics"), 1)

    def test_what_a_build_and_its_tests_share(self):
        here = Path.cwd().resolve()
        for extra, expected in (
                (["-derivedDataPath", "a/../b", "-project", "P"], here / "b"), (["-project", "P"], here / "P"),
                (["-xctestrun", "b/Build/Products/V.xctestrun"], here / "b"), (["-xctestrun", "V.xctestrun"], here / "V.xctestrun"),
                ([], ROOT / "iosApp/Vivid.xcodeproj")):
            self.assertEqual(runner.products_of(extra), str(expected))
        # Xcode's own folder is locked by the project it belongs to, as a build of that project locks it.
        builds = self.folder / "DerivedData"
        products = builds / "Vivid-abc/Build/Products"
        products.mkdir(parents=True)
        with patch.object(runner, "XCODE_BUILDS", builds):
            run = ["-xctestrun", str(products / "V.xctestrun")]
            self.assertEqual(runner.products_of(run), str((builds / "Vivid-abc").resolve()))
            (builds / "Vivid-abc/info.plist").write_bytes(plistlib.dumps({"WorkspacePath": str(here / "P")}))
            self.assertEqual(runner.products_of(run), runner.products_of(["-project", "P"]))

    def test_a_given_test_run_file_needs_no_build(self):
        self.finish(DUO)
        self.ends(self.start("--simulator", "iPhone Duo", extra=["-xctestrun", "Vivid.xctestrun"]), 0)
        self.assertEqual(self.calls("build "), [])

    # Locks left behind

    def test_racing_waiters_take_a_stale_lock_once(self):
        gone = subprocess.Popen(["true"])
        gone.wait()
        self.leave_lock(DUO, pid=gone.pid, worktree="/elsewhere", started=1)
        racers = [self.start("--simulator", "iPhone Duo") for _ in range(4)]
        self.started(1)
        time.sleep(0.5)
        self.assertEqual(len(self.calls("start")), 1)
        self.finish(DUO)
        with ThreadPoolExecutor() as pool:
            output = "".join(pool.map(lambda racer: self.ends(racer, 0), racers))
        self.assertEqual(output.count(f"left by pid {gone.pid}, which has ended"), 1)
        turns = [line.split()[0] for line in self.calls() if line.split()[0] in ("start", "end")]
        self.assertEqual(turns, ["start", "end"] * 4)

    def test_a_reused_pid_does_not_hold_the_lock(self):
        self.leave_lock(DUO, pid=os.getpid(), worktree="/elsewhere", started=1)
        self.finish(DUO)
        self.assertIn("taking over the lock", self.ends(self.start("--simulator", "iPhone Duo"), 0))

    def test_the_lock_records_its_owner_and_is_emptied(self):
        first = self.start("--simulator", "iPhone Duo")
        self.started(1)
        lock = self.folder / "locks" / f"{DUO}.lock"
        record = json.loads(lock.read_text())
        self.assertEqual((record["pid"], record["worktree"]), (first.pid, str(ROOT)))
        self.assertLess(abs(time.time() - record["started"]), 30)
        self.finish(DUO)
        self.ends(first, 0)
        self.assertEqual(lock.read_text(), "")

    def test_stopping_a_run_frees_the_simulator(self):
        for signum in (signal.SIGTERM, signal.SIGINT):
            with self.subTest(signum):
                before = len(self.calls("start"))
                first = self.start("--simulator", "iPhone Duo")
                self.started(before + 1)
                first.send_signal(signum)
                self.assertIn("stopped by " + signum.name, self.ends(first, 128 + signum))
                self.assertEqual(list((self.folder / "running").iterdir()), [])
                self.assertEqual((self.folder / DUO).read_text(), "Shutdown")
                self.assertEqual((self.folder / "locks" / f"{DUO}.lock").read_text(), "")
        self.finish(DUO)
        self.ends(self.start("--simulator", "iPhone Duo", "--wait", "0"), 0)

    def test_an_orphaned_xcodebuild_still_holds_the_simulator(self):
        first = self.start("--simulator", "iPhone Duo")
        self.started(1)
        first.kill()
        first.wait()
        second = self.start("--simulator", "iPhone Duo")
        self.says(second, "started outside this script")
        self.finish(DUO)
        self.assertIn("which has ended", self.ends(second, 0))

    # Runs started some other way

    def outside(self, arguments):
        process = subprocess.Popen(["sleep", "60"])
        self.addCleanup(process.wait)
        self.addCleanup(process.kill)
        (self.folder / "running" / str(process.pid)).write_text("/fake/xcodebuild " + arguments)
        return process

    def test_notices_a_run_started_outside(self):
        for arguments in (f"test -destination platform=iOS Simulator,id={DUO} -scheme Vivid",
                          "-scheme Vivid -destination name=iPhone Duo,platform=iOS Simulator test",
                          f"test -destination platform=iOS Simulator,id={DUO.lower()} -scheme Vivid",
                          "-scheme Vivid -destination platform=iOS Simulator,name=iPhone Duo test CODE_SIGN_IDENTITY=-"):
            with self.subTest(arguments):
                process = self.outside(arguments)
                output = self.ends(self.start("--simulator", "iPhone Duo", "--wait", "0"), runner.WAIT_LIMIT)
                self.assertIn(f"iPhone Duo: xcodebuild pid {process.pid}, started outside this script", output)
                process.kill()
                process.wait()
        self.assertEqual(self.calls("start"), [])

    def test_a_tool_driving_a_simulator_keeps_it_but_is_not_a_run(self):
        for udid in (TV, PAD):
            self.outside("test-without-building -only-testing AgentDeviceRunnerUITests/RunnerTests/testCommand "
                         f"-destination platform=iOS Simulator,id={udid}")
        self.assertIn("iPad Pro", self.ends(self.start("--simulator", PAD, "--wait", "0"), runner.WAIT_LIMIT))
        self.finish(DUO)
        self.ends(self.start("--simulator", "iPhone Duo", "--wait", "0"), 0)

    def test_a_run_that_does_not_say_which_simulator_reserves_its_platform(self):
        self.outside("test -destination platform=iOS Simulator,OS=latest")
        self.ends(self.start("--platform", "ios", "--wait", "0"), runner.WAIT_LIMIT)
        self.finish(TV)
        self.ends(self.start("--platform", "tvos", "--wait", "0"), 0)

    def test_a_vivid_test_that_mentions_the_driver_still_counts(self):
        for udid in (TV, PAD):
            self.outside(f"test -only-testing:VividTests/AgentDeviceRunnerTests -destination platform=iOS Simulator,id={udid}")
        self.assertIn("the limit is 2", self.ends(self.start("--simulator", DUO, "--wait", "0"), runner.WAIT_LIMIT))

    def test_ignores_builds_and_other_devices(self):
        self.outside(f"build -destination platform=iOS Simulator,id={DUO}")
        self.outside("test -destination platform=macOS")
        self.outside("test -destination platform=visionOS Simulator,name=Apple Vision Pro")
        # Its name isn't among the one simulator this run is about to shut down.
        self.outside("test -destination platform=iOS Simulator,name=iPhone 18 Pro")
        self.outside("test -destination platform=iOS,id=A-PHONE")
        self.finish(DUO)
        self.ends(self.start("--simulator", DUO.lower(), "--wait", "0"), 0)
        self.assertEqual((self.folder / DUO).read_text(), "Shutdown")

    def test_matches_the_real_process_and_not_a_shell_that_mentions_it(self):
        # A link named xcodebuild is what ps reports, as for the real one.
        link = self.folder / "xcodebuild"
        link.symlink_to("/bin/bash")
        arguments = f"test -destination platform=iOS Simulator,id={DUO}"
        real = subprocess.Popen([link, "-c", "sleep 60; :", *arguments.split()], start_new_session=True)
        shell = subprocess.Popen(["/bin/bash", "-c", f"sleep 60; : {link} {arguments}"], start_new_session=True)
        for process in (real, shell):
            self.addCleanup(process.wait)
            self.addCleanup(os.killpg, process.pid, signal.SIGKILL)
        devices = {DUO: dict(udid=DUO, name="iPhone Duo", platform="ios"),
                   PHONE: dict(udid=PHONE, name="iPhone 18 Pro", platform="ios")}
        ours = []
        def found():
            ours[:] = [text for on, text, _ in runner.test_processes(devices) if on == {DUO}]
            return ours
        self.until(found, "the real process")
        self.assertEqual(len(ours), 1)
        self.assertIn(f"pid {real.pid},", ours[0])

    def test_the_time_limit_covers_waiting_for_another_caller_to_look(self):
        locks = runner.Locks()
        with patch.object(locks, "folder", self.folder / "locks"):
            guard, began = locks.open("guard"), time.monotonic()
            self.addCleanup(os.close, guard)
            self.assertTrue(locks.lock(guard))
            with self.assertRaises(runner.Refused):
                locks.wait("a simulator", lambda patience: locks.attempt([], {}, patience), 0.1)
            self.assertLess(time.monotonic() - began, 2)

    def test_a_closed_pipe_keeps_the_exit_code(self):
        reader, writer = os.pipe()
        os.close(reader)
        done = subprocess.run([sys.executable, SCRIPT, "--simulator", "Nothing", "--only-testing", CHOSEN],
                              stdout=writer, stderr=subprocess.DEVNULL, env=self.env)
        os.close(writer)
        self.assertEqual(done.returncode, runner.NO_SIMULATOR)

    def test_a_stop_signal_during_the_clean_up_is_reported(self):
        signals = runner.Signals()
        def finished(*_):
            signals.holding = True
            signals.receive(signal.SIGTERM, None)
            return 0
        with patch.object(runner, "parse"), patch.object(runner, "Signals", lambda: signals), \
                patch.object(signals, "install"), patch.object(runner, "run", finished):
            self.assertEqual(runner.main(), 128 + signal.SIGTERM)

    # What it refuses, and what it does to a simulator

    def test_needs_a_filter(self):
        for filters in ((), ("--only-testing", "VividTests"), ("-only-testing:VividTests",)):
            with self.subTest(filters):
                self.assertIn("CI runs the full suites", self.ends(self.start("--platform", "ios", filters=filters), 2))
        for arguments in (("--full",), ("--full", " ")):
            self.assertIn("--full needs a reason", self.ends(self.start("--platform", "ios", *arguments, filters=()), 2))
        self.assertEqual(self.calls(), [])
        self.finish(PHONE)
        self.assertIn("a whole suite, because: GitHub is down",
                      self.ends(self.start("--platform", "ios", "--full", "GitHub is down", filters=()), 0))

    def test_refuses_arguments_that_undo_its_choices(self):
        for extra in (["-parallel-testing-enabled", "YES"], ["-destination", "x"], ["CODE_SIGNING_ALLOWED=NO"]):
            with self.subTest(extra):
                self.ends(self.start("--platform", "ios", extra=extra), 2)
        self.assertEqual(self.calls(), [])

    def test_refuses_when_memory_is_short(self):
        output = self.ends(self.start("--platform", "ios", "--memory-limit", "50"), runner.MEMORY)
        self.assertIn("50% of memory is in use", output)
        self.assertEqual(self.calls("start") + self.calls("build") + self.calls("simctl boot"), [])

    def test_shuts_down_only_what_it_booted(self):
        self.finish(PHONE, DUO)
        (self.folder / DUO).write_text("Booted")
        self.ends(self.start("--platform", "ios"), 0)
        self.assertIn("restart it before opening Vivid", self.ends(self.start("--simulator", "iPhone Duo"), 0))
        self.assertEqual([line for line in self.calls("simctl") if "list" not in line],
                         [f"simctl boot {PHONE}", f"simctl shutdown {PHONE}"])
        for call in self.calls("start"):
            self.assertIn(f"-only-testing:{CHOSEN} -parallel-testing-enabled NO", call)
            self.assertIn("-collect-test-diagnostics never", call)

    # An app the simulator never opened

    def lose(self, text="No such process. (Underlying Error: Application launch for 'x' did not return a process handle nor launch error."):
        (self.folder / "lost-summary").write_text(json.dumps(summary(1, failed=1, result="Failed", failures=[text])))
        (self.folder / "lost-tests").write_text(json.dumps(listing("Vivid encountered an error", ended="Failed")))

    def test_a_lost_launch_is_tried_once_more(self):
        self.lose()
        self.finish(DUO)
        output = self.ends(self.start("--simulator", "iPhone Duo", FAKE_LOST="1"), 0)
        self.assertIn("trying once more", output)
        self.assertEqual(len(self.calls("start")), 2)
        output = self.ends(self.start("--simulator", "iPhone Duo", FAKE_LOST="9"), 65)
        self.assertEqual(output.count("trying once more"), 1)
        self.assertEqual(len(self.calls("start")), 4)

    def test_no_other_failure_is_tried_again(self):
        self.finish(DUO)
        for text in ("Vivid crashed in main()", "XCTAssertEqual failed", "Test crashed with signal kill."):
            self.lose(text)
            (self.folder / "calls").write_text("")
            self.assertNotIn("trying once more", self.start("--simulator", "iPhone Duo", FAKE_LOST="1").communicate(timeout=30)[0])
            self.assertEqual(len(self.calls("start")), 1)

    def test_a_failure_before_the_lost_launch_is_kept(self):
        self.finish(DUO)
        lost = f"No such process. {runner.LOST}"
        for first in (summary(2, failed=2, result="Failed", failures=["XCTAssertEqual failed", lost]),
                      summary(2, failed=2, result="Failed", failures=[lost]),
                      summary(2, failed=1, skipped=1, result="Failed", failures=[lost]),
                      summary(2, failed=1, result="Failed", failures=[lost])):
            self.lose()
            (self.folder / "lost-summary").write_text(json.dumps(first))
            (self.folder / "calls").write_text("")
            output = self.ends(self.start("--simulator", "iPhone Duo", FAKE_LOST="1"), 65)
            self.assertNotIn("trying once more", output)
            self.assertIn("result bundle:", output)

    def test_an_existing_result_is_left_alone(self):
        mine = self.folder / "mine"
        mine.mkdir()
        output = self.ends(self.start("--simulator", "iPhone Duo", extra=["-resultBundlePath", str(mine)]), 2)
        self.assertIn("already exists", output)
        self.assertEqual(self.calls(), [])

    # Reading the result

    def test_only_a_complete_passing_run_passes(self):
        killed = "Test crashed with signal kill."
        for name, code, parts, expected in (
                ("nothing ran", 0, [summary(0)], runner.NO_TESTS),
                ("everything skipped", 0, [summary(2, skipped=2, result="Skipped")], runner.NO_TESTS),
                ("the filter matched nothing", 0, [summary(), listing("OtherTests/testA()")], runner.NO_TESTS),
                ("a longer class name", 0, [summary(), listing("SleepTimerTestsMore/testA()")], runner.NO_TESTS),
                ("a test missing from the list", 0, [summary(2), listing("SleepTimerTests/testA()")], runner.ENDED_EARLY),
                ("a listed test that failed", 0, [summary(), listing("SleepTimerTests/testA()", ended="Failed")],
                 runner.ENDED_EARLY),
                ("the host was killed", 65, [summary(9, failed=1, result="Failed", failures=[killed])], runner.ENDED_EARLY),
                ("killed, though xcodebuild says fine", 0, [summary(9, failures=[killed])], runner.ENDED_EARLY),
                ("some tests never finished", 0, [summary(9, passed=4)], runner.ENDED_EARLY),
                ("no result", 0, ["unreadable"], runner.ENDED_EARLY),
                ("a failure", 65, [summary(9, failed=1, result="Failed", failures=["XCTAssert"])], 65),
                ("a failure, though xcodebuild says fine", 0, [summary(9, failed=1, result="Failed")], 1),
                ("a failed build", 65, [summary(0, result="unknown")], 65),
                ("xcodebuild unhappy after passing", 70, [summary()], 70)):
            with self.subTest(name), patch.object(runner, "result", lambda _, what, parts=parts: (
                    None if parts == ["unreadable"] else dict(zip(("summary", "tests"), parts)).get(what))):
                self.assertEqual(runner.judge(code, None, [CHOSEN])[0], expected)

    def test_a_failure_keeps_its_result_bundle(self):
        self.results(summary(2, failed=1, result="Failed"))
        self.finish(DUO)
        output = self.ends(self.start("--simulator", "iPhone Duo", FAKE_CODE="65"), 65)
        self.assertTrue(Path(output.split("result bundle: ")[1].splitlines()[0]).is_dir())


if __name__ == "__main__":
    unittest.main()
