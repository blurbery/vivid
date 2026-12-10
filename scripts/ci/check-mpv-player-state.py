#!/usr/bin/env python3
"""Check that only the adapter writes VividMPVPlayer's state.

VividMPVPlayer is split across Playback/MPV/VividMPVPlayer*.swift. Swift's
`private(set)` only reaches one file, so the properties below lost it when the
adapter was split, and the compiler no longer stops other app code from
writing them. This check puts that rule back: it fails if any Swift file
outside VividMPVPlayer*.swift writes one of them through a VividMPVPlayer
(or VividEngine) reference. That covers assigning it (`engine.state = x`,
`+=` and the like), assigning into it (`engine.errorInfo?.message = x`,
`engine.subtitleCues[0] = x`) with `=` or any compound assignment
operator, calling one of the mutating methods in MUTATING on it
(`engine.audioTracks.append(x)`, `popLast()`, `replaceSubrange`, ...),
passing it inout (`&engine.duration`), and
writing it through a key path: one rooted at the player
(`\VividEngine.state`), `assign(to: \.state, on: engine)`, or a
`[keyPath:]` assignment on the player. Reading them, and their `$`
publishers, stays allowed everywhere.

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
MUTATING = (r"(?:append|insert|remove|removeAll|removeFirst|removeLast|removeSubrange|popFirst|popLast"
            r"|replaceSubrange|sort|reverse|shuffle|swapAt|merge|formUnion|formIntersection"
            r"|formSymmetricDifference|subtract|update|updateValue|removeValue|toggle|negate)")
# Assignment and every compound assignment Swift has (`??=` included for custom operators).
ASSIGN = r"\s*(?:[-+*/%&|^]|<<|>>|&<<|&>>|&[-+*]|\?\?)?=(?!=)"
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
    # Members and subscripts after the property, as in `?.message` or `[0]`.
    chain = r"(?:[?!]?\.\w+|[?!]?\[[^\]]*\])*"
    patterns = [
        # Assigning it or into it: `engine.state = x`, `engine.errorInfo?.message = x`.
        re.compile(access + chain + ASSIGN),
        # A mutating method on it or on a member of it.
        re.compile(access + chain + rf"[?!]?\.{MUTATING}\("),
        # Passing it, or a member of it, inout.
        # Swift's inout `&` sits right against its operand; `&&` and a spaced `&` are operators.
        re.compile(r"(?<!&)&(?![&\s])" + access),
        # A key path rooted at the player.
        re.compile(rf"\\{TYPES}\.({PROPS})\b"),
        # assign(to:on:) with an inferred root, and [keyPath:] writes on the player.
        re.compile(rf"\bassign\(\s*to:\s*\\\.({PROPS})\s*,\s*on:\s*(?:(?:self|\w+)[?!]?\.)*(?:{recv})\b"),
        re.compile(rf"\b(?:{recv})[?!]?\[keyPath:[^\]]*\]" + ASSIGN + "()"),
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
        "engine.errorInfo?.message = text": "let engine: VividEngine\n",
        "vividEngine.startupProgress?.checkpoint = 2": "",
        "engine.subtitleCues[0].text += \"!\"": "let engine: VividEngine\n",
        "swap(&vividEngine.isSeeking, &flag)": "",
        "publisher.assign(to: \\.state, on: engine)": "let engine: VividEngine\n",
        "vividEngine[keyPath: path] = value": "",
        "engine.isSeeking |= other": "let engine: VividEngine\n",
        "engine.duration %= 60": "let engine: VividEngine\n",
        "engine.sourceVideoWidth &<<= 1": "let engine: VividEngine\n",
        "publisher.assign(to: \\.state, on: controller.engine)": "// VividPlaybackController\n",
        "publisher.assign(to: \\.isBuffering, on: self.vividEngine)": "",
        "_ = vividEngine.subtitleCues.popLast()": "",
        "vividEngine.mediaChapters.replaceSubrange(0..<1, with: [])": "",
    }
    clean = {
        "if engine.state == .idle {}": "let engine: VividEngine\n",
        "let phase = vividEngine.playbackPhase": "",
        "engine.$state.sink { _ in }": "let engine: VividEngine\n",
        "diagnostics.state = .ready": "let engine: VividEngine\n",
        "engine.state = .idle": "",  # no player in this file: another engine
        "// engine.state = .idle": "let engine: VividEngine\n",
        "engine.currentAVPlayer = nil": "let engine: VividEngine\n",  # still private(set)
        "if engine.audioTracks.first?.id == id {}": "let engine: VividEngine\n",
        "let names = engine.mediaChapters.map(\\.title)": "let engine: VividEngine\n",
        "let value = vividEngine[keyPath: path]": "",
        "publisher.assign(to: \\.state, on: viewModel)": "let engine: VividEngine\n",
        "if engine.duration >= 5 && engine.state != .idle {}": "let engine: VividEngine\n",
        "label.text = engine.errorInfo?.message ?? \"\"": "let engine: VividEngine\n",
        "if ready && engine.videoRoute == .sampleBuffer {}": "let engine: VividEngine\n",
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
