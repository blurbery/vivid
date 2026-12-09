#!/usr/bin/env python3
"""Compare the Silo direct engine's pins with what the Silo server runs.

Vivid's Silo direct engine (`engine/silodirect/`) wraps Silo's shunpike module
and must use exactly the shunpike, quic-go fork and Tailscale fork versions the
Silo server pins in its `go.mod`. The Silo server publishes no releases, so its
`go.mod` on `main` is the only record of what servers run.

This script reads that `go.mod` and the `[silodirect]` section of
`engine/pins.ini`, and when shunpike moved it also reads the protocol revision
each shunpike version declares. It writes a Markdown report and, for GitHub
Actions, `differs=true|false`. It exits 0 whether or not the pins differ, and 2
when it can't fetch or parse what it needs, so a broken check fails loudly.
"""

from __future__ import annotations

import argparse
import configparser
import json
import os
import re
import sys
import urllib.request
from dataclasses import dataclass
from pathlib import Path
from typing import Callable

SILO_GO_MOD_URL = "https://raw.githubusercontent.com/Silo-Server/silo-server/main/go.mod"
QUIC_GO = "github.com/quic-go/quic-go"
TAILSCALE = "tailscale.com"
REVISION_RE = re.compile(r'\b(?:Protocol)?Revision\s*(?:string\s*)?=\s*"([^"\n]+)"')

Fetch = Callable[[str], str]


class CheckError(Exception):
    """Something the check needs could not be fetched or parsed."""


@dataclass(frozen=True)
class EnginePins:
    """The versions that matter, as `module version` pairs."""

    shunpike_module: str
    shunpike: str
    quic_go: str  # "<fork module> <version>"
    tailscale: str  # "<fork module> <version>"


def fetch_url(url: str, timeout: float = 30) -> str:
    """Fetches a URL as text; GitHub API calls carry GITHUB_TOKEN if set."""
    headers = {"User-Agent": "vivid-ci"}
    token = os.environ.get("GITHUB_TOKEN")
    if token and url.startswith("https://api.github.com/"):
        headers["Authorization"] = f"Bearer {token}"
        headers["Accept"] = "application/vnd.github+json"
    request = urllib.request.Request(url, headers=headers)
    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            return response.read().decode("utf-8")
    except Exception as error:  # noqa: BLE001 - every failure is reported the same way
        raise CheckError(f"could not fetch {url}: {error}") from error


def parse_go_mod(text: str) -> EnginePins:
    """Reads the shunpike requirement and the two fork replacements."""
    shunpike = re.search(r"^\s*(?:require\s+)?(\S+/shunpike)\s+(v\S+)", text, re.M)
    if not shunpike:
        raise CheckError("the Silo go.mod requires no shunpike module")
    forks = {}
    for module in (QUIC_GO, TAILSCALE):
        # A trailing `// comment` is allowed, as Go allows it.
        match = re.search(rf"^\s*(?:replace\s+)?{re.escape(module)}\s+=>\s+(\S+)\s+(v\S+)\s*(?://.*)?$", text, re.M)
        if not match:
            raise CheckError(f"the Silo go.mod has no replace line for {module}")
        forks[module] = f"{match.group(1)} {match.group(2)}"
    return EnginePins(shunpike.group(1), shunpike.group(2), forks[QUIC_GO], forks[TAILSCALE])


def parse_pins(text: str, shunpike_module: str) -> EnginePins:
    """Reads `[silodirect]` from engine/pins.ini.

    pins.ini records shunpike's version but not its module path, which the
    engine's go.mod holds; the caller passes it in.
    """
    parser = configparser.ConfigParser(interpolation=None)
    parser.read_string(text)
    if not parser.has_section("silodirect"):
        raise CheckError("engine/pins.ini has no [silodirect] section")
    section = parser["silodirect"]
    try:
        return EnginePins(shunpike_module, section["shunpike"].strip(), section["quic_go"].strip(), section["tailscale"].strip())
    except KeyError as error:
        raise CheckError(f"engine/pins.ini [silodirect] has no {error.args[0]}") from error


def engine_shunpike_module(go_mod: str) -> str:
    """The shunpike module path the engine's own go.mod requires."""
    match = re.search(r"^\s*(?:require\s+)?(\S+/shunpike)\s+v\S+", go_mod, re.M)
    if not match:
        raise CheckError("engine/silodirect/go.mod requires no shunpike module")
    return match.group(1)


def protocol_revision(module: str, version: str, fetch: Fetch) -> str:
    """The protocol revision shunpike declares at a version.

    Reads the Go files of `coordination/protocol` at that tag through the
    GitHub API and finds the one string constant named `Revision` (v0.2.0 and
    later) or `ProtocolRevision` (earlier).
    """
    match = re.fullmatch(r"github\.com/([^/]+)/([^/]+)", module)
    if not match:
        raise CheckError(f"can't read the protocol revision of {module}: not a GitHub module")
    owner, repo = match.groups()
    listing_url = f"https://api.github.com/repos/{owner}/{repo}/contents/coordination/protocol?ref={version}"
    try:
        listing = json.loads(fetch(listing_url))
    except json.JSONDecodeError as error:
        raise CheckError(f"{listing_url} did not return JSON") from error
    found = set()
    for entry in listing if isinstance(listing, list) else []:
        name = entry.get("name", "")
        if entry.get("type") != "file" or not name.endswith(".go") or name.endswith("_test.go"):
            continue
        found.update(REVISION_RE.findall(fetch(entry["download_url"])))
    if len(found) != 1:
        raise CheckError(f"expected one protocol revision in {module} {version}, found {sorted(found) or 'none'}")
    return found.pop()


def compare(ours: EnginePins, silo: EnginePins, fetch: Fetch) -> list[str]:
    """Lines describing each difference; empty when the pins match."""
    lines = []
    if ours.shunpike_module != silo.shunpike_module or ours.shunpike != silo.shunpike:
        lines.append(f"- shunpike: Vivid pins `{ours.shunpike_module} {ours.shunpike}`, Silo runs `{silo.shunpike_module} {silo.shunpike}`.")
        before = protocol_revision(ours.shunpike_module, ours.shunpike, fetch)
        after = protocol_revision(silo.shunpike_module, silo.shunpike, fetch)
        if before != after:
            lines.append(
                f"- Protocol revision: Vivid's engine speaks `{before}`, Silo's shunpike declares `{after}`. "
                "An app following the engine's contract plays servers on the new revision over the regular path until it ships an engine built on it."
            )
        else:
            lines.append(f"- Protocol revision: unchanged (`{before}`), so direct connections keep working meanwhile.")
    if ours.quic_go != silo.quic_go:
        lines.append(f"- quic-go fork: Vivid pins `{ours.quic_go}`, Silo runs `{silo.quic_go}`.")
    if ours.tailscale != silo.tailscale:
        lines.append(f"- Tailscale fork: Vivid pins `{ours.tailscale}`, Silo runs `{silo.tailscale}`.")
    return lines


def report(differences: list[str], source: str) -> str:
    """The Markdown the workflow puts in its issue and job summary."""
    if not differences:
        return f"The Silo direct engine's pins match the Silo server's [`go.mod`]({source}).\n"
    return "\n".join(
        [
            f"The Silo server's [`go.mod`]({source}) has moved past the Silo direct engine's pins in `engine/pins.ini`.",
            "",
            *differences,
            "",
            "To update, follow \"Updating to a new shunpike\" in `docs/cores/silo-direct-engine.md`: change the pins and the engine's `go.mod` and `go.sum` to Silo's versions, run the engine checks, publish a lucid-engine release, then move the app to it.",
            "",
            "This issue is updated by the weekly `Silo direct upstream` workflow and closed by it once the pins match again.",
            "",
        ]
    )


def main(argv: list[str] | None = None, fetch: Fetch = fetch_url) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parents[2], help="repository root")
    parser.add_argument("--silo-go-mod", default=SILO_GO_MOD_URL, help="URL or file path of the Silo server's go.mod")
    parser.add_argument("--report", type=Path, help="write the Markdown report here")
    args = parser.parse_args(argv)
    try:
        source = args.silo_go_mod
        silo_text = Path(source).read_text() if Path(source).is_file() else fetch(source)
        silo = parse_go_mod(silo_text)
        module = engine_shunpike_module((args.root / "engine/silodirect/go.mod").read_text())
        ours = parse_pins((args.root / "engine/pins.ini").read_text(), module)
        differences = compare(ours, silo, fetch)
    except (CheckError, OSError) as error:
        print(f"error: {error}", file=sys.stderr)
        return 2
    text = report(differences, source if source.startswith("https://") else SILO_GO_MOD_URL)
    print(text)
    if args.report:
        args.report.write_text(text)
    output = os.environ.get("GITHUB_OUTPUT")
    if output:
        with open(output, "a") as handle:
            handle.write(f"differs={'true' if differences else 'false'}\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
