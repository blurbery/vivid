#!/usr/bin/env python3
"""Exercise scripts/ci/check-silo-direct-upstream.py without the network."""
from importlib.util import module_from_spec, spec_from_file_location
from pathlib import Path
import json
import os
import sys
import tempfile
import unittest

root = Path(__file__).resolve().parents[2]
spec = spec_from_file_location("check_silo_direct_upstream", root / "scripts/ci/check-silo-direct-upstream.py")
upstream = module_from_spec(spec)
sys.modules[spec.name] = upstream  # dataclasses look their module up here
spec.loader.exec_module(upstream)

SILO_GO_MOD = """module github.com/example/silo

go 1.27.4

require (
\tgithub.com/coder/websocket v1.8.15
\tgithub.com/darthShadow/shunpike {shunpike}
\ttailscale.com v1.106.1
)

replace github.com/quic-go/quic-go => github.com/darthShadow/quic-go {quic}

replace tailscale.com => github.com/darthShadow/tailscale {tailscale}
"""

PINS = """[toolchain]
xcode = 26.6

[silodirect]
version = 1.0.0
shunpike = v0.2.0
quic_go = github.com/darthShadow/quic-go v0.66.0-shunpike.1
tailscale = github.com/darthShadow/tailscale v1.106.1-shunpike.1
"""

ENGINE_GO_MOD = "module github.com/blurbery/vivid/engine/silodirect\n\nrequire (\n\tgithub.com/darthShadow/shunpike v0.2.0\n)\n"


def silo_go_mod(shunpike="v0.2.0", quic="v0.66.0-shunpike.1", tailscale="v1.106.1-shunpike.1"):
    return SILO_GO_MOD.format(shunpike=shunpike, quic=quic, tailscale=tailscale)


class FakeGitHub:
    """Serves shunpike's coordination/protocol folder per tag."""

    def __init__(self, revisions):
        self.revisions = revisions  # tag -> source text of revision.go
        self.urls = []

    def __call__(self, url):
        self.urls.append(url)
        if url.startswith("https://api.github.com/repos/darthShadow/shunpike/contents/coordination/protocol?ref="):
            tag = url.rsplit("=", 1)[1]
            if tag not in self.revisions:
                raise upstream.CheckError(f"no tag {tag}")
            return json.dumps([
                {"name": "revision.go", "type": "file", "download_url": f"raw://{tag}/revision.go"},
                {"name": "revision_test.go", "type": "file", "download_url": f"raw://{tag}/revision_test.go"},
                {"name": "README.md", "type": "file", "download_url": f"raw://{tag}/README.md"},
                {"name": "vectors", "type": "dir", "download_url": None},
            ])
        if url.startswith("raw://"):
            tag, name = url[len("raw://"):].split("/", 1)
            if name == "revision.go":
                return self.revisions[tag]
            return 'const Revision = "test-only"\n'
        raise AssertionError(f"unexpected fetch {url}")


def ours():
    return upstream.parse_pins(PINS, upstream.engine_shunpike_module(ENGINE_GO_MOD))


class ParseTests(unittest.TestCase):
    def test_reads_the_silo_go_mod(self):
        pins = upstream.parse_go_mod(silo_go_mod())
        self.assertEqual(pins, upstream.EnginePins(
            "github.com/darthShadow/shunpike", "v0.2.0",
            "github.com/darthShadow/quic-go v0.66.0-shunpike.1",
            "github.com/darthShadow/tailscale v1.106.1-shunpike.1"))

    def test_reads_a_single_line_require(self):
        text = silo_go_mod().replace("\tgithub.com/darthShadow/shunpike v0.2.0\n", "") + "require github.com/darthShadow/shunpike v0.3.0\n"
        self.assertEqual(upstream.parse_go_mod(text).shunpike, "v0.3.0")

    def test_replace_lines_may_end_in_a_comment(self):
        plain = upstream.parse_go_mod(silo_go_mod())
        commented = silo_go_mod().replace(
            f"github.com/darthShadow/quic-go {plain.quic_go.split()[1]}\n",
            f"github.com/darthShadow/quic-go {plain.quic_go.split()[1]} // required fork\n",
        ).replace(
            f"github.com/darthShadow/tailscale {plain.tailscale.split()[1]}\n",
            f"github.com/darthShadow/tailscale {plain.tailscale.split()[1]}  // required fork\n",
        )
        self.assertNotEqual(commented, silo_go_mod())
        self.assertEqual(upstream.parse_go_mod(commented), plain)

    def test_a_missing_requirement_or_replacement_is_an_error(self):
        with self.assertRaises(upstream.CheckError):
            upstream.parse_go_mod(silo_go_mod().replace("darthShadow/shunpike", "example/other"))
        with self.assertRaises(upstream.CheckError):
            upstream.parse_go_mod(silo_go_mod().replace("replace tailscale.com", "// replace tailscale.com"))
        with self.assertRaises(upstream.CheckError):
            upstream.parse_pins("[toolchain]\nxcode = 26.6\n", "github.com/darthShadow/shunpike")

    def test_pins_match_the_engine_format(self):
        self.assertEqual(ours(), upstream.parse_go_mod(silo_go_mod()))

    def test_the_real_pins_parse(self):
        module = upstream.engine_shunpike_module((root / "engine/silodirect/go.mod").read_text())
        pins = upstream.parse_pins((root / "engine/pins.ini").read_text(), module)
        self.assertTrue(pins.shunpike.startswith("v"))
        self.assertIn("quic-go", pins.quic_go)
        self.assertIn("tailscale", pins.tailscale)


class CompareTests(unittest.TestCase):
    def test_matching_pins_fetch_nothing(self):
        fake = FakeGitHub({})
        self.assertEqual(upstream.compare(ours(), upstream.parse_go_mod(silo_go_mod()), fake), [])
        self.assertEqual(fake.urls, [])

    def test_a_new_shunpike_with_the_same_revision(self):
        fake = FakeGitHub({"v0.2.0": 'const Revision = "1"\n', "v0.3.0": 'const (\n\tRevision = "1"\n)\n'})
        lines = upstream.compare(ours(), upstream.parse_go_mod(silo_go_mod(shunpike="v0.3.0")), fake)
        self.assertEqual(len(lines), 2)
        self.assertIn("v0.3.0", lines[0])
        self.assertIn("unchanged (`1`)", lines[1])

    def test_a_new_protocol_revision_is_called_out(self):
        fake = FakeGitHub({"v0.2.0": 'const Revision = "1"\n', "v0.3.0": 'const Revision string = "2"\n'})
        lines = upstream.compare(ours(), upstream.parse_go_mod(silo_go_mod(shunpike="v0.3.0")), fake)
        self.assertIn("speaks `1`", lines[1])
        self.assertIn("declares `2`", lines[1])
        self.assertIn("regular path", lines[1])

    def test_the_older_constant_name_is_read(self):
        fake = FakeGitHub({"v0.1.4": 'const ProtocolRevision = "1"\n'})
        self.assertEqual(upstream.protocol_revision("github.com/darthShadow/shunpike", "v0.1.4", fake), "1")

    def test_no_revision_or_two_revisions_is_an_error(self):
        with self.assertRaises(upstream.CheckError):
            upstream.protocol_revision("github.com/darthShadow/shunpike", "v9", FakeGitHub({"v9": "package protocol\n"}))
        fake = FakeGitHub({"v9": 'const Revision = "1"\nconst ProtocolRevision = "2"\n'})
        with self.assertRaises(upstream.CheckError):
            upstream.protocol_revision("github.com/darthShadow/shunpike", "v9", fake)

    def test_fork_moves_are_reported_alone(self):
        silo = upstream.parse_go_mod(silo_go_mod(quic="v0.67.0-shunpike.1", tailscale="v1.108.0-shunpike.1"))
        lines = upstream.compare(ours(), silo, FakeGitHub({}))
        self.assertEqual(len(lines), 2)
        self.assertIn("quic-go fork", lines[0])
        self.assertIn("Tailscale fork", lines[1])


class MainTests(unittest.TestCase):
    def run_main(self, go_mod, revisions):
        with tempfile.TemporaryDirectory() as folder:
            tmp = Path(folder)
            (tmp / "engine/silodirect").mkdir(parents=True)
            (tmp / "engine/silodirect/go.mod").write_text(ENGINE_GO_MOD)
            (tmp / "engine/pins.ini").write_text(PINS)
            (tmp / "silo.mod").write_text(go_mod)
            output = tmp / "github-output"
            os.environ["GITHUB_OUTPUT"] = str(output)
            try:
                code = upstream.main(["--root", str(tmp), "--silo-go-mod", str(tmp / "silo.mod"), "--report", str(tmp / "report.md")], fetch=FakeGitHub(revisions))
            finally:
                del os.environ["GITHUB_OUTPUT"]
            return code, output.read_text() if output.exists() else "", (tmp / "report.md").read_text() if (tmp / "report.md").exists() else ""

    def test_match(self):
        code, output, text = self.run_main(silo_go_mod(), {})
        self.assertEqual((code, output), (0, "differs=false\n"))
        self.assertIn("match", text)

    def test_difference(self):
        code, output, text = self.run_main(silo_go_mod(shunpike="v0.3.0"), {"v0.2.0": 'const Revision = "1"\n', "v0.3.0": 'const Revision = "2"\n'})
        self.assertEqual((code, output), (0, "differs=true\n"))
        self.assertIn("Updating to a new shunpike", text)

    def test_a_broken_check_fails(self):
        code, output, _ = self.run_main("module nothing\n", {})
        self.assertEqual((code, output), (2, ""))


if __name__ == "__main__":
    unittest.main()
