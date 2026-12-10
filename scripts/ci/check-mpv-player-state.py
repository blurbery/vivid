#!/usr/bin/env python3
"""Check that only the adapter writes VividMPVPlayer's state.

VividMPVPlayer is split across Playback/MPV/VividMPVPlayer*.swift. Swift's
`private(set)` only reaches one file, so the properties below lost it when the
adapter was split, and the compiler no longer stops other app code from
writing them. This check puts that rule back: it fails if any Swift file
outside VividMPVPlayer*.swift writes one of them through a VividMPVPlayer
(or VividEngine) reference, mutates it in place, or forms a key path to it.
Reading them, and their `$` publishers, stays allowed everywhere.

It reads source text, not types, so it looks for writes through the names the
player goes by: `vividEngine` and `boundEngine` anywhere, `engine` in files
that mention the player, and any name a file declares or creates as a
VividMPVPlayer or VividEngine. Run with --self-test to check the matcher.
"""
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SOURCES = ROOT / "iosApp"
ADAPTER = re.compile(r"(^|/)Playback/MPV/VividMPVPlayer[^/]*\.swift$")

# The properties that were `private(set)` before the split. Keep this list in
# step with VividMPVPlayer.swift; currentAVPlayer and currentAVPlayerItem are
# still `private(set)`, so the compiler guards those.
PROTECTED = [
    "state", "playbackPhase", "duration", "isBuffering", "isLoadingSubtitles",
    "hasFirstFrameReadyForDisplay", "errorInfo", "startupProgress",
    "audioTracks", "subtitleTracks", "mediaChapters", "subtitleCues",
    "secondarySubtitleCues", "videoRoute", "softwarePiPSource",
    "activeSubtitleTrackIndex", "activeAudioTrackIndex", "isSeeking",
    "isSessionReady", "sourceVideoWidth", "sourceVideoHeight",
    "sourceVideoPixelAspectRatio", "sourceVideoFrameRate", "sourceVideoBitrate",
    "sourceDVProfile", "sourceVideoFormat", "videoFormat",
]
TYPES = r"(?:VividMPVPlayer|VividEngine)"
ALWAYS = ["vividEngine", "boundEngine"]
MUTATING = r"(?:append|append\(contentsOf|removeAll|removeFirst|removeLast|insert|remove|sort|reverse|swapAt|merge|toggle)"
PROPS = "|".join(PROTECTED)


def receivers(text):
    names = set(ALWAYS)
    if re.search(rf"\b{TYPES}\b|\bvividPlaybackController\b|\bVividPlaybackController\b", text):
        names.add("engine")
    for match in re.finditer(rf"\b(?:let|var)\s+(\w+)\s*:\s*{TYPES}\b", text):
        names.add(match.group(1))
    for match in re.finditer(rf"\b(?:let|var)\s+(\w+)\s*=\s*(?:try[?!]?\s+)?{TYPES}\s*\(", text):
        names.add(match.group(1))
    return names


def strip_comment(line):
    # Drop a trailing // comment that isn't inside a string literal.
    quoted = False
    for index, char in enumerate(line):
        if char == '"':
            quoted = not quoted
        elif not quoted and line.startswith("//", index):
            return line[:index]
    return line


def violations(text):
    names = receivers(text)
    recv = "|".join(sorted(re.escape(name) for name in names))
    access = rf"\b(?:{recv})[?!]?\.({PROPS})\b"
    patterns = [
        re.compile(access + r"\s*(?:[-+*/]?=)(?!=)"),
        re.compile(access + rf"[?!]?\.{MUTATING}\("),
        re.compile(access + r"\[[^\]]*\]\s*=(?!=)"),
        re.compile(rf"\\{TYPES}\.({PROPS})\b"),
    ]
    found = []
    for number, raw in enumerate(text.splitlines(), 1):
        line = strip_comment(raw)
        if line.lstrip().startswith(("*", "///")):
            continue
        for pattern in patterns:
            match = pattern.search(line)
            if match:
                found.append((number, match.group(1), raw.strip()))
                break
    return found


def self_test():
    flagged = {
        "engine.state = .idle": "let engine: VividEngine\n",
        "vividEngine.audioTracks.append(track)": "",
        "boundEngine?.isBuffering = true": "",
        "player.duration += 1": "let player = VividMPVPlayer()\n",
        "engine.subtitleCues[0] = cue": "let engine = try VividEngine()\n",
        "let path = \\VividEngine.isSeeking": "",
        "controller.engine.errorInfo = nil": "// VividPlaybackController\n",
    }
    clean = {
        "if engine.state == .idle {}": "let engine: VividEngine\n",
        "let phase = vividEngine.playbackPhase": "",
        "engine.$state.sink { _ in }": "let engine: VividEngine\n",
        "diagnostics.state = .ready": "let engine: VividEngine\n",
        "engine.state = .idle": "",  # no player in this file: another engine
        "// engine.state = .idle": "let engine: VividEngine\n",
        "engine.currentAVPlayer = nil": "let engine: VividEngine\n",  # still private(set)
    }
    failures = []
    for line, header in flagged.items():
        if not violations(header + line + "\n"):
            failures.append(f"not flagged: {line}")
    for line, header in clean.items():
        if violations(header + line + "\n"):
            failures.append(f"flagged by mistake: {line}")
    if failures:
        sys.exit("self-test failed:\n" + "\n".join(failures))
    print(f"Self-test passed: {len(flagged)} writes caught, {len(clean)} reads left alone.")


def main():
    if "--self-test" in sys.argv:
        self_test()
        return
    failures = []
    for path in sorted(SOURCES.rglob("*.swift")):
        relative = path.relative_to(ROOT).as_posix()
        if ADAPTER.search(relative):
            continue
        for number, prop, line in violations(path.read_text(encoding="utf-8")):
            failures.append(f"{relative}:{number}: writes VividMPVPlayer.{prop} outside the adapter: {line[:160]}")
    if failures:
        print("\n".join(failures))
        sys.exit(f"{len(failures)} write(s) to VividMPVPlayer state outside Playback/MPV/VividMPVPlayer*.swift. "
                 "Change it through a VividMPVPlayer method instead.")
    print(f"Only the adapter writes VividMPVPlayer state ({len(PROTECTED)} properties checked).")


if __name__ == "__main__":
    main()
