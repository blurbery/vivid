#!/usr/bin/env python3
"""Tests of the pipeline code for the Silo direct engine (VDC): the Go module
pins and hashes in lucid.py, the framework's privacy manifest, and what
publish_package.py adds to the Swift package.

Run: python3 engine/tests/silodirect/pipeline_tests.py

They need no network, no Go and no Xcode: `lucid.py test-silodirect` and
`build-silodirect` cover the builds themselves.
"""
import base64
import hashlib
import importlib.util
import json
import plistlib
import shutil
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
ENGINE = HERE.parents[1]


def load(name):
    spec = importlib.util.spec_from_file_location(name, ENGINE / f"{name}.py")
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


P = load("publish_package")  # loads lucid.py itself
L = P.L

# github.com/x448/float16 v0.8.4's go.mod and the hash go.sum gives it.
FLOAT16_MOD = b"module github.com/x448/float16\n\ngo 1.11\n"
FLOAT16_MOD_H1 = "h1:14CWIYCyZA/cWjXOioeEpHeN/83MdbZDRQHoFcYsOfg="

SLICES = ("ios-arm64", "ios-arm64-simulator", "tvos-arm64", "tvos-arm64-simulator")


class GoModuleTests(unittest.TestCase):
    def test_escape_spells_capitals_as_the_mirror_does(self):
        self.assertEqual(L.go_escape("github.com/darthShadow/shunpike"), "github.com/darth!shadow/shunpike")
        self.assertEqual(L.go_escape("v0.66.0-shunpike.1"), "v0.66.0-shunpike.1")
        self.assertEqual(L.go_module_url("github.com/BurntSushi/toml", "v1.0.0", "zip"),
                         "https://proxy.golang.org/github.com/!burnt!sushi/toml/@v/v1.0.0.zip")

    def test_h1_of_a_real_go_mod(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "v0.8.4.mod"
            path.write_bytes(FLOAT16_MOD)
            self.assertEqual(L.go_h1_mod(path), FLOAT16_MOD_H1)
            path.write_bytes(FLOAT16_MOD + b"\n")
            self.assertNotEqual(L.go_h1_mod(path), FLOAT16_MOD_H1)

    def test_h1_of_a_zip_is_over_sorted_names_and_file_hashes(self):
        files = {"m@v1.0.0/z.go": b"package m\n", "m@v1.0.0/LICENSE": b"text\n", "m@v1.0.0/a/b.go": b""}
        lines = "".join(f"{hashlib.sha256(files[n]).hexdigest()}  {n}\n" for n in sorted(files))
        want = "h1:" + base64.b64encode(hashlib.sha256(lines.encode()).digest()).decode()
        with tempfile.TemporaryDirectory() as tmp:
            for order in (sorted(files), sorted(files, reverse=True)):  # the zip's own order does not matter
                path = Path(tmp) / "m.zip"
                with zipfile.ZipFile(path, "w") as z:
                    for name in order:
                        z.writestr(name, files[name])
                self.assertEqual(L.go_h1_zip(path), want)
            with zipfile.ZipFile(path, "a") as z:
                z.writestr("m@v1.0.0/extra.go", b"package m\n")
            self.assertNotEqual(L.go_h1_zip(path), want)
            path.write_bytes(b"not a zip")
            self.assertEqual(L.go_h1_zip(path), "not a zip")

    def test_go_sum_lines(self):
        entries = L.go_sum_entries_of(
            "github.com/x448/float16 v0.8.4 h1:qLwI1I70+NjRFUR3zs1JPUCgaCXSh3SW62uAKT1mSBM=\n"
            f"github.com/x448/float16 v0.8.4/go.mod {FLOAT16_MOD_H1}\n")
        self.assertEqual([(e["module"], e["version"], e["kind"]) for e in entries],
                         [("github.com/x448/float16", "v0.8.4", "zip"), ("github.com/x448/float16", "v0.8.4", "mod")])
        for bad in ("github.com/x448/float16 v0.8.4 sha256:abcd\n",
                    "github.com/x448/float16 v0.8.4\n",
                    "../escape v1.0.0 " + FLOAT16_MOD_H1 + "\n",
                    "github.com/x448/float16 0.8.4 " + FLOAT16_MOD_H1 + "\n"):
            with self.assertRaises(L.Failure, msg=bad):
                L.go_sum_entries_of(bad)

    def test_the_committed_go_sum_is_wholly_on_the_mirror(self):
        entries = L.go_sum_entries(L.SILODIRECT / "go.sum")
        self.assertGreater(len(entries), 100)
        for e in entries:
            self.assertTrue(L.go_module_url(e["module"], e["version"], e["kind"]).startswith(L.FETCH_ALLOWED))

    def test_download_accepts_a_verified_module_file_and_no_other_host(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "v0.8.4.mod"
            path.write_bytes(FLOAT16_MOD)
            # Present with the pinned h1: accepted without any network access.
            L.download("https://proxy.golang.org/github.com/x448/float16/@v/v0.8.4.mod", FLOAT16_MOD_H1,
                       path, digest=L.go_h1_mod)
            # A host that is not allowlisted is refused before anything is fetched.
            with self.assertRaisesRegex(L.Failure, "not allowlisted"):
                L.download("https://example.com/float16.mod", FLOAT16_MOD_H1, path, digest=L.go_h1_mod)


class GoModuleHashEntryTests(unittest.TestCase):
    def test_directory_entries_count_as_go_counts_them(self):
        with tempfile.TemporaryDirectory() as folder:
            plain, with_dir = Path(folder) / "plain.zip", Path(folder) / "dir.zip"
            with zipfile.ZipFile(plain, "w") as z:
                z.writestr("m@v1/a.go", "package a\n")
            with zipfile.ZipFile(with_dir, "w") as z:
                z.writestr("m@v1/", "")
                z.writestr("m@v1/a.go", "package a\n")
            file_hash = hashlib.sha256(b"package a\n").digest()
            # A zip without directory entries keeps the digest it always had.
            self.assertEqual(L.go_h1_zip(plain), L.go_h1([("m@v1/a.go", file_hash)]))
            # A directory entry is hashed as empty content, as dirhash.HashZip does.
            self.assertEqual(L.go_h1_zip(with_dir),
                             L.go_h1([("m@v1/", hashlib.sha256(b"").digest()), ("m@v1/a.go", file_hash)]))

    def test_the_module_mirror_is_an_encoded_file_uri(self):
        with tempfile.TemporaryDirectory() as folder:
            downloads = Path(folder) / "downloads#vdc 1"
            env = L.go_env(Path(folder) / "go", Path(folder) / "root", downloads, "0")
            self.assertEqual(env["GOPROXY"], (downloads / "gomod").resolve().as_uri())
            self.assertNotIn("#", env["GOPROXY"])


class PinTests(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.tmp)
        self.copy = self.tmp / "silodirect"
        self.copy.mkdir()
        for name in ("go.mod", "go.sum", "api.go"):
            shutil.copyfile(L.SILODIRECT / name, self.copy / name)
        self.real, L.SILODIRECT = L.SILODIRECT, self.copy
        self.addCleanup(setattr, L, "SILODIRECT", self.real)
        self.pins = L.load_pins()

    def edit(self, name, old, new):
        text = (self.copy / name).read_text()
        self.assertIn(old, text)
        (self.copy / name).write_text(text.replace(old, new, 1))

    def problems(self):
        return "\n".join(L.silodirect_pin_problems(self.pins))

    def test_the_committed_pins_are_consistent(self):
        self.assertEqual(self.problems(), "")

    def test_a_changed_go_sum_is_a_pin_change(self):
        self.edit("go.sum", "h1:", "h1:A")
        self.assertIn("go_sum_sha256", self.problems())

    def test_another_shunpike_or_fork_is_refused(self):
        self.edit("go.mod", "github.com/darthShadow/shunpike v0.2.1", "github.com/darthShadow/shunpike v0.2.2")
        self.assertIn("does not match pins.ini [silodirect]", self.problems())

    def test_a_local_replacement_is_refused(self):
        self.edit("go.mod", "replace tailscale.com => github.com/darthShadow/tailscale v1.106.1-shunpike.1",
                  "replace tailscale.com => ../tailscale")
        self.assertIn("only the two pinned replacements", self.problems())

    def test_go_mod_must_ask_for_the_pinned_toolchain(self):
        self.edit("go.mod", "\ngo " + self.pins["go:toolchain"]["version"] + "\n", "\ngo 1.99.0\n")
        self.assertIn("[go:toolchain] pins", self.problems())
        self.edit("go.mod", "\ngo 1.99.0\n", "\ngo " + self.pins["go:toolchain"]["version"] + "\ntoolchain go1.99.0\n")
        self.assertIn("toolchain line", self.problems())

    def test_the_wrapper_version_is_pinned(self):
        self.edit("api.go", 'wrapperVersion = "' + self.pins["silodirect"]["version"], 'wrapperVersion = "9.9.9')
        self.assertIn("api.go says 9.9.9", self.problems())


class FrameworkTests(unittest.TestCase):
    def test_privacy_manifest_declares_exactly_what_the_imports_need(self):
        imports = set(L.read_sections(L.VDC_EXPECTED_IMPORTS)["ios-arm64"])
        needed = L.required_reason_categories(imports)
        self.assertEqual(needed, {
            "NSPrivacyAccessedAPICategoryFileTimestamp": ["_fstat", "_fstatat", "_lstat", "_stat"],
            "NSPrivacyAccessedAPICategorySystemBootTime": ["_mach_absolute_time"]})
        manifest = L.privacy_manifest()
        self.assertEqual({t["NSPrivacyAccessedAPIType"]: t["NSPrivacyAccessedAPITypeReasons"]
                          for t in manifest["NSPrivacyAccessedAPITypes"]},
                         {"NSPrivacyAccessedAPICategoryFileTimestamp": ["C617.1"],
                          "NSPrivacyAccessedAPICategorySystemBootTime": ["35F9.1"]})
        self.assertIs(manifest["NSPrivacyTracking"], False)
        self.assertEqual((manifest["NSPrivacyTrackingDomains"], manifest["NSPrivacyCollectedDataTypes"]), ([], []))
        # A disk space call would be a category the manifest lacks.
        self.assertIn("NSPrivacyAccessedAPICategoryDiskSpace", L.required_reason_categories(imports | {"_statfs"}))

    def test_recorded_imports_cannot_start_a_process(self):
        sections = L.read_sections(L.VDC_EXPECTED_IMPORTS)
        self.assertEqual(sorted(sections), sorted(SLICES))
        for name, imports in sections.items():
            self.assertFalse(set(imports) & set(L.VDC_PROCESS_SYMBOLS), name)
            self.assertIn("_execve", imports)  # Go's syscall tables; recorded, never called
            self.assertNotIn("dyld_stub_binder", imports)
            self.assertEqual(L.forbidden_vdc_imports(set(imports)), [], name)

    def test_the_recorded_imports_are_an_allowlist(self):
        # A fixed baseline, not the recorded file: a refresh from another
        # Xcode may add the compiler's own calls to the file, which must
        # still pass, and these cases need them absent.
        recorded = (set(L.read_sections(L.VDC_EXPECTED_IMPORTS)["tvos-arm64"]) - set(L.VDC_COMPILER_SYMBOLS)) \
            | {"_fputc", "_usleep"}
        same = L.compare_vdc_imports(set(recorded), recorded)
        self.assertEqual(same, {"new": [], "compiler": [], "gone": []})
        # Another linker or compiler: fewer imports and calls of the compiler's own pass, and are reported.
        other = (recorded - {"_fputc", "_usleep"}) | {"_memcpy", "___stack_chk_fail", "_memset_pattern16"}
        self.assertEqual(L.compare_vdc_imports(other, recorded),
                         {"new": [], "compiler": ["___stack_chk_fail", "_memcpy", "_memset_pattern16"],
                          "gone": ["_fputc", "_usleep"]})
        # Anything else is new, whatever it is: a public call, a private one, a way to start a process.
        for symbol in ("_statfs", "_getifaddrs", "__CFRuntimeCreateInstance", "_posix_spawn", "_ptrace",
                       "_SecItemCopyMatching", "_memcpy_s"):
            self.assertEqual(L.compare_vdc_imports(recorded | {symbol}, recorded)["new"], [symbol])
        # The compiler's own are no required-reason API and nothing forbidden.
        self.assertEqual(L.required_reason_categories(set(L.VDC_COMPILER_SYMBOLS)), {})
        self.assertEqual(L.forbidden_vdc_imports(set(L.VDC_COMPILER_SYMBOLS)), [])

    def test_forbidden_imports_are_refused_even_if_recorded(self):
        for symbol in ("_fork", "_vfork", "_posix_spawn", "_posix_spawnp", "_system", "_popen", "_execv",
                       "_execvp", "_execl", "_execlp", "_execle", "_ptrace", "_task_for_pid", "_dlopen",
                       "_dlsym", "_syscall", "___syscall", "_fork$UNIX2003"):
            self.assertEqual(L.forbidden_vdc_imports({"_open", symbol}), [symbol])
        self.assertEqual(L.forbidden_vdc_imports({"_execve", "_kill", "_sysctl", "_forkpty_like", "_systemx"}), [])
        self.assertTrue(set(L.VDC_PROCESS_SYMBOLS) <= set(L.VDC_FORBIDDEN_IMPORTS))

    def test_a_builds_import_list_can_replace_the_recorded_file(self):
        text = L.VDC_EXPECTED_IMPORTS.read_text()
        sections = L.read_sections(L.VDC_EXPECTED_IMPORTS)
        # Written from what was read, the file is itself: so the file a build writes can replace it.
        self.assertEqual(L.format_vdc_imports(sections), text)
        changed = {**sections, "ios-arm64": set(sections["ios-arm64"]) - {"_usleep"} | {"_memcpy"}}
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "observed.txt"
            path.write_text(L.format_vdc_imports(changed))
            again = L.read_sections(path)
        self.assertEqual({k: sorted(v) for k, v in again.items()}, {k: sorted(v) for k, v in changed.items()})
        self.assertTrue(all(len(line) <= 100 for line in text.splitlines()))


class RetryTests(unittest.TestCase):
    """What may be run a second time: a test that failed nothing but a time
    limit. Every Lucid Engine package waits on the Silo direct engine job."""

    SLOW = ("--- FAIL: TestGatewayHeaderTimeout (1.71s)\n"
            "    gateway_test.go:210: [timing] 421 after the header timeout took 1.702s, more than 1.5s\n"
            "    gateway_test.go:215: [time] 421 after the header timeout: 1.702s\n")
    END = "FAIL\nFAIL\tgithub.com/blurbery/vivid/engine/silodirect\t21.3s\nok  \tgithub.com/blurbery/vivid/engine/silodirect/smoke\t0.4s\nFAIL\n"

    def test_only_time_limit_overruns_are_run_again(self):
        self.assertEqual(L.timing_only_failures(self.SLOW + self.END), ["TestGatewayHeaderTimeout"])
        two = self.SLOW + self.SLOW.replace("TestGatewayHeaderTimeout", "TestGatewayEndsAStalledBody")
        self.assertEqual(L.timing_only_failures(two + self.END),
                         ["TestGatewayEndsAStalledBody", "TestGatewayHeaderTimeout"])

    def test_any_other_failure_is_final(self):
        f = L.timing_only_failures
        self.assertEqual(f(""), [])
        self.assertEqual(f("ok  \tgithub.com/blurbery/vivid/engine/silodirect\t20.1s\n"), [])
        # The same test also failed something else.
        self.assertEqual(f(self.SLOW + "    gateway_test.go:300: status counts map[]\n" + self.END), [])
        # Too fast is a limit that was not applied, not a busy host.
        self.assertEqual(f("--- FAIL: TestGatewayHeaderTimeout (0.01s)\n    gateway_test.go:213: 421 after the header "
                           "timeout took 9ms, less than its timeout of 300ms\n    gateway_test.go:215: [time] "
                           "421 after the header timeout: 9ms\n" + self.END), [])
        # Another test failed for another reason.
        self.assertEqual(f(self.SLOW + "--- FAIL: TestRedactor (0.00s)\n    api_test.go:650: leaked\n" + self.END), [])
        # A duration alone is no reason.
        self.assertEqual(f("--- FAIL: TestX (0.1s)\n    gateway_test.go:215: [time] x: 1ms\n" + self.END), [])
        # A data race, a panic and a build failure are output outside any test.
        self.assertEqual(f(self.SLOW + "    testing.go:1617: race detected during execution of test\n" + self.END), [])
        self.assertEqual(f("==================\nWARNING: DATA RACE\nRead at 0x00c0 by goroutine 7:\n" + self.SLOW + self.END), [])
        self.assertEqual(f(self.SLOW + "panic: runtime error: index out of range\n\ngoroutine 1 [running]:\n" + self.END), [])
        self.assertEqual(f("# github.com/blurbery/vivid/engine/silodirect\n./api.go:1:1: syntax error\n" + self.END), [])
        # A failed subtest: its header is a line of the parent that says nothing about time.
        self.assertEqual(f("--- FAIL: TestX (1.0s)\n    --- FAIL: TestX/sub (1.0s)\n        x_test.go:1: [timing] slow\n" + self.END), [])

    def test_the_gateway_tests_mark_their_time_limit(self):
        source = (L.SILODIRECT / "gateway_test.go").read_text()
        self.assertIn('t.Errorf("[timing] %s took %s, more than %s"', source)
        self.assertIn('t.Logf("[time] %s: %s"', source)
        self.assertNotIn("[timing]", source.split("if took < atLeast {")[1].split("}")[0])

    def test_the_end_to_end_test_is_run_again_only_for_time_limits(self):
        t = L.load_silodirect_test()
        ok = {"check": "a", "ok": True, "detail": "", "timing": False}
        slow = {"check": "b", "ok": False, "detail": "9 s", "timing": True}
        wrong = {"check": "c", "ok": False, "detail": "403", "timing": False}
        self.assertTrue(t.only_timing_failed({"checks": [ok, slow]}))
        self.assertFalse(t.only_timing_failed({"checks": [ok]}))
        self.assertFalse(t.only_timing_failed({"checks": [ok, slow, wrong]}))
        self.assertFalse(t.only_timing_failed({"checks": [{"check": "old", "ok": False, "detail": ""}]}))
        # The limits keep their order: a dead peer is seen as a lost path before the stall limit ends the body.
        self.assertLess(t.DEAD_STREAM_LIMIT, t.STALL_TIMEOUT_MS / 1000)
        self.assertLess(t.EXPECTED_DEAD_STREAM, t.DEAD_STREAM_LIMIT)
        self.assertLess(t.EXPECTED_DEAD_REQUEST, t.DEAD_REQUEST_LIMIT)
        self.assertLess(t.FAILED_START_TIMEOUT_MS / 1000, t.EXPECTED_FAILED_START)

    def test_the_header_declares_exactly_the_exported_api(self):
        import re
        header = (L.SILODIRECT / "vdc.h").read_text()
        declared = set(re.findall(r"^[A-Za-z_][A-Za-z0-9_ \*]*?\b(vdc_[a-z_]+)\(", header, re.M))
        self.assertEqual(declared, set(L.VDC_API))
        exported = set(re.findall(r"^//export (vdc_[a-z_]+)$", (L.SILODIRECT / "vdc.go").read_text(), re.M))
        self.assertEqual(exported, set(L.VDC_API))
        hooks = set(re.findall(r"^//export (vdc_[a-z_]+)$", (L.SILODIRECT / "test_hooks.go").read_text(), re.M))
        self.assertEqual(hooks, set(L.VDC_TEST_API))
        self.assertIn(L.VDC_TEST_MARKER.decode(), (L.SILODIRECT / "tls_test_ca.go").read_text())
        self.assertIn("//go:build vdctest", (L.SILODIRECT / "tls_test_ca.go").read_text())
        self.assertIn("//go:build vdctest", (L.SILODIRECT / "test_hooks.go").read_text())


def fake_artefact(root: Path, commit="c" * 40, binary=b"release library", extra=None) -> dict:
    """An artefact folder with VDC's zip and report, as `lucid.py package`
    leaves them, with stand-in bytes for the libraries."""
    (root / "provenance").mkdir(parents=True)
    report = {"component": "silodirect", "version": "1.0.0", "repository_commit": commit,
              "toolchain": {"go": "go version go1.27.4 darwin/arm64", "minimum_os": "14.0"},
              "checks": [{"check": "x", "ok": True, "detail": ""}], "slices": {}, "modules": []}
    with zipfile.ZipFile(root / "VDC.xcframework.zip", "w") as z:
        z.writestr("VDC.xcframework/Info.plist", plistlib.dumps({"AvailableLibraries": []}))
        for s in SLICES:
            fw = f"VDC.xcframework/{s}/VDC.framework/"
            data = binary + s.encode()
            report["slices"][s] = {"binary_sha256": hashlib.sha256(data).hexdigest(), "minimum_os": "14.0",
                                   "reproduced": True}
            z.writestr(fw + "VDC", data)
            z.writestr(fw + "Headers/vdc.h", "// header\n")
            z.writestr(fw + "Modules/module.modulemap", L.VDC_MODULE_MAP)
            z.writestr(fw + "PrivacyInfo.xcprivacy", plistlib.dumps(L.privacy_manifest()))
            z.writestr(fw + "Info.plist", plistlib.dumps({
                "CFBundleIdentifier": L.PLIST_ID_PREFIX + "VDC", "CFBundleShortVersionString": "1.0.0",
                "MinimumOSVersion": "14.0"}))
        for name, data in (extra or {}).items():
            z.writestr(name, data)
    (root / "provenance" / "silodirect.json").write_text(json.dumps(report))
    (root / "provenance" / "silodirect.md").write_text("report\n")
    return report


class ArtefactTests(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.tmp)

    def rewrite(self, change):
        path = self.tmp / "provenance" / "silodirect.json"
        report = json.loads(path.read_text())
        change(report)
        path.write_text(json.dumps(report))

    def test_a_sound_artefact_passes(self):
        report = fake_artefact(self.tmp)
        self.assertEqual(P.verify_silodirect(self.tmp, "c" * 40)["slices"], report["slices"])
        self.assertEqual(P.verify_silodirect(self.tmp, None)["version"], "1.0.0")

    def test_another_commit_is_refused(self):
        fake_artefact(self.tmp)
        with self.assertRaises(P.Failure):
            P.verify_silodirect(self.tmp, "d" * 40)

    def test_a_library_the_report_does_not_record_is_refused(self):
        fake_artefact(self.tmp)
        self.rewrite(lambda r: r["slices"]["tvos-arm64"].update(binary_sha256="0" * 64))
        with self.assertRaisesRegex(P.Failure, "not the library the report records"):
            P.verify_silodirect(self.tmp, None)

    def test_a_test_build_is_refused(self):
        fake_artefact(self.tmp, binary=b"library with " + L.VDC_TEST_MARKER)
        with self.assertRaisesRegex(P.Failure, "test build"):
            P.verify_silodirect(self.tmp, None)

    def test_failed_or_unreproduced_builds_are_refused(self):
        fake_artefact(self.tmp)
        self.rewrite(lambda r: r["checks"].append({"check": "y", "ok": False, "detail": ""}))
        with self.assertRaisesRegex(P.Failure, "failed checks"):
            P.verify_silodirect(self.tmp, None)
        self.rewrite(lambda r: (r["checks"].pop(), r["slices"]["ios-arm64"].update(reproduced=False)))
        with self.assertRaisesRegex(P.Failure, "not reproduced"):
            P.verify_silodirect(self.tmp, None)

    def test_anything_else_in_the_zip_is_refused(self):
        fake_artefact(self.tmp, extra={"VDC.xcframework/ios-arm64/VDC.framework/Frameworks/Other": b"x"})
        with self.assertRaisesRegex(P.Failure, "beyond or short of"):
            P.verify_silodirect(self.tmp, None)

    def test_a_changed_privacy_manifest_is_refused(self):
        fake_artefact(self.tmp)
        path = self.tmp / "VDC.xcframework.zip"
        with zipfile.ZipFile(path) as z:
            members = {n: z.read(n) for n in z.namelist()}
        members["VDC.xcframework/ios-arm64/VDC.framework/PrivacyInfo.xcprivacy"] = plistlib.dumps({})
        with zipfile.ZipFile(path, "w") as z:
            for n, data in members.items():
                z.writestr(n, data)
        with self.assertRaisesRegex(P.Failure, "privacy manifest"):
            P.verify_silodirect(self.tmp, None)


class PackageTests(unittest.TestCase):
    def test_the_engine_report_in_a_shared_work_folder_is_not_a_slice(self):
        import argparse
        with tempfile.TemporaryDirectory() as folder:
            work = Path(folder) / "out"
            (work / "silodirect").mkdir(parents=True)
            (work / "silodirect" / "provenance.json").write_text(
                json.dumps({"component": "silodirect", "slices": {}, "checks": [{"ok": True}]}))
            args = argparse.Namespace(input=work, silodirect=None, out=Path(folder) / "package")
            # No slice outputs: a clear refusal, not a KeyError on the engine's report.
            with self.assertRaises(L.Failure):
                L.cmd_package(args)

    NAMES = ["Libass", "Libmpv", "Libplacebo"]
    LINK = {"frameworks": ["Foundation", "AVFoundation"], "libraries": ["z", "c++"]}
    RELEASE = "https://github.com/blurbery/lucid-engine/releases/download/v9.8.7"

    def setUp(self):
        self.real = P.expected_names
        P.expected_names = lambda: list(self.NAMES)
        self.addCleanup(setattr, P, "expected_names", self.real)
        self.sums = {n: f"{i:064x}" for i, n in enumerate(self.NAMES, 1)}
        self.sums["VDC"] = "f" * 64

    def manifest(self, local=False):
        return P.package_swift("9.8.7", "c" * 40, self.RELEASE, self.sums, self.LINK, local)

    def test_lucid_engine_is_written_exactly_as_before(self):
        # Package.swift.before-silodirect is what the generator wrote for
        # these inputs before the SiloDirect product existed. Taking the three
        # SiloDirect blocks out of today's manifest must give it back, byte
        # for byte: the LucidEngine product, its wrapper target and its binary
        # targets are untouched.
        text = self.manifest()
        for block in (P.SILO_DIRECT_TARGETS.format(vdc="VDC", checksum=self.sums["VDC"]),
                      P.SILO_DIRECT_PRODUCT, P.SILO_DIRECT_SUFFIX):
            self.assertEqual(text.count(block), 1)
            text = text.replace(block, "")
        self.assertEqual(text, (HERE / "Package.swift.before-silodirect").read_text())

    def test_silo_direct_is_a_separate_dynamic_product(self):
        text = self.manifest()
        self.assertIn('.library(name: "SiloDirect", type: .dynamic, targets: ["SiloDirectShim"]),', text)
        self.assertIn(f'built("VDC", "{"f" * 64}"),', text)
        self.assertIn('.target(name: "SiloDirectShim", dependencies: [.target(name: "VDC")]),', text)
        # VDC is not among the binaries LucidEngine is made of.
        binaries = text[text.index("let binaries"):text.index("let binaryNames")]
        self.assertNotIn("VDC", binaries)
        self.assertEqual(text.count('.library(name: "LucidEngine", targets: ["LucidEngine"] + binaryNames),'), 1)

    def test_a_local_package_names_folders_and_no_release(self):
        text = self.manifest(local=True)
        self.assertNotIn("https://", text)
        self.assertNotIn("let release", text)
        self.assertIn('.binaryTarget(name: name, path: "Artefacts/\\(name).xcframework")', text)
        self.assertIn("LOCAL", text)

    def test_every_linked_module_must_have_its_licence_listed(self):
        linked = [{"module": m[0], "version": "v1.0.0"} for m in P.GO_MODULES]
        linked[1]["replaced_by"] = {"module": "github.com/darthShadow/quic-go", "version": "v0.66.0-shunpike.1"}
        modules = P.go_modules({"modules": linked})
        self.assertEqual(len(modules), len(P.GO_MODULES))
        quic = next(m for m in modules if m["module"] == "github.com/quic-go/quic-go")
        self.assertEqual((quic["source_module"], quic["source_version"], quic["replaced"], quic["licence"]),
                         ("github.com/darthShadow/quic-go", "v0.66.0-shunpike.1", True, "MIT"))
        with self.assertRaisesRegex(P.Failure, "not listed .*example.com/new"):
            P.go_modules({"modules": linked + [{"module": "example.com/new", "version": "v1.0.0"}]})
        with self.assertRaisesRegex(P.Failure, "not linked"):
            P.go_modules({"modules": linked[:-1]})

    def test_notice_and_readme_name_every_module(self):
        vdc = {"version": "1.0.0", "toolchain": {"go": "go version go1.27.4 darwin/arm64", "minimum_os": "14.0"},
               "modules": [{"module": m[0], "version": "v1.2.3"} for m in P.GO_MODULES]}
        notice = "\n".join(P.silo_direct_notice(vdc, None, "c" * 40))
        readme = P.silo_direct_readme(vdc, "TREE", "BLOB")
        for module, licence, texts in P.GO_MODULES:
            self.assertIn(f"{module} v1.2.3", notice)
            self.assertIn(f"`{module}`", readme)
            for text in texts:
                self.assertIn(f"LICENSES/SiloDirect/{module}/{text}", notice)
        self.assertIn("Go standard library and runtime 1.27.4", notice)
        self.assertIn("GPL-3.0-only", notice)
        self.assertNotIn(chr(0x2014), notice + readme)  # no em dash


class PackageVersions(unittest.TestCase):
    def test_every_stated_version_is_the_pinned_one(self):
        pins = P.L.load_pins()
        for lib in P.LIBRARIES:
            pin = pins[f"source:{lib['pin']}"]["version"]
            self.assertIn(pin, lib["version"], lib["name"])


class PackageReadme(unittest.TestCase):
    RUN = {"headSha": "c" * 40}

    def test_only_the_release_block_changes(self):
        before = f"# Title\n\nhand-written\n\n{P.RELEASE_BEGIN}\nold\n{P.RELEASE_END}\n\nmore\n"
        once = P.with_release_block(before, P.release_block("9.8.7", self.RUN))
        self.assertTrue(once.startswith("# Title\n\nhand-written\n\n" + P.RELEASE_BEGIN))
        self.assertTrue(once.endswith(P.RELEASE_END + "\n\nmore\n"))
        self.assertIn('exact: "9.8.7"', once)
        self.assertNotIn("old", once)
        self.assertEqual(P.with_release_block(once, P.release_block("9.8.7", self.RUN)), once)

    def test_refuses_missing_repeated_or_reversed_markers(self):
        b, e = P.RELEASE_BEGIN, P.RELEASE_END
        for text in ("none", b, e, e + b, b + e + b + e):
            with self.assertRaisesRegex(P.Failure, "once each"):
                P.with_release_block(text, "x")


if __name__ == "__main__":
    unittest.main()
