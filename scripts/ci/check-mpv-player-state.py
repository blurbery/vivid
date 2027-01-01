#!/usr/bin/env python3
"""Check that only the adapter writes VividMPVPlayer's state.

VividMPVPlayer is split across Playback/MPV/VividMPVPlayer*.swift. Swift's
`private(set)` only reaches one file, so the properties below lost it when the
adapter was split, and the compiler no longer stops other app code from
writing them. This check covers the usual ways of writing them: it fails if any Swift file
outside VividMPVPlayer*.swift writes one of them through a VividMPVPlayer
(or VividEngine) reference. That covers assigning it (`engine.state = x`,
`+=` and the like), assigning into it (`engine.errorInfo?.message = x`,
`engine.subtitleCues[0] = x`) with `=` or any compound assignment
operator, calling one of the mutating methods in MUTATING on it
(`engine.audioTracks.append(x)`, `popLast()`, `replaceSubrange`, ...),
passing it inout (`&engine.duration`), and writing it through a key path:
`assign(to: \.state, on: engine)` (or `\VividEngine.state`), a declared
`ReferenceWritableKeyPath<VividEngine, ...>`, or a `[keyPath:]` assignment on
the player. Reading them, their `$` publishers and read-only key paths such as
`.map(\VividEngine.state)` stays allowed everywhere.

The members and helper types that were fully `private` (PRIVATE_MEMBERS and
PRIVATE_TYPES) were unreachable outside the adapter, so any use of them fails,
reads included: instance members through the player, and its static ones
(such as `audioSessionOwner` and `dynamicRangeToken`) through the
`VividMPVPlayer` or `VividEngine` type name. So does an `extension VividMPVPlayer` in any
other file, which could reach all of it.

It reads source text, not types, so it is not a full replacement for the
compiler. It looks for writes through the names the player goes by:
`vividEngine` and `boundEngine` anywhere, `engine` in files that mention the
player, and any property, local or parameter typed or created as a
VividMPVPlayer or VividEngine. It joins a line that starts with `.` onto the
one before it (skipping blank and comment-only lines), and ignores `//` and
`/* */` comments and string contents, multi-line strings included. A write through
another name, an alias, a helper that returns the player, or a subscript
nested more than one level deep can still get past it. Run with --self-test
to check the matcher.
"""
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SOURCES = ROOT / "iosApp"
ADAPTER = re.compile(r"(^|/)Playback/MPV/(?:VividMPVPlayer[^/]*|VividMPVSurface)\.swift$")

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
    "sourceDVProfile", "sourceVideoFormat", "videoFormat", "isSilenced", "deinterlaces",
]
# Members and types that were fully `private` before the split. No code outside
# the adapter could read or write them, so any use of them through the player
# fails, reads included. `stop(resetDisplayCriteria:endsSessionRecording:)` is
# matched by its label, because the other `stop` overload was always internal.
PRIVATE_MEMBERS = [
    "activeAudioPassesThrough", "appleRenderingMode", "appliedAudioEnhancement", "appliedRate",
    "applyInitialAudioSelection",
    "audioCapabilities", "audioChangesHeld", "audioOutputChanged", "audioDecoder", "audioDelayMs", "audioEnhancement",
    "audioEnhancementWritesIncomplete", "audioSessionOwner",
    "audioSessionToken", "audioTeardown", "audioTraceTask",
    "avSyncPublishInterval", "avSyncPublishTask", "cacheSnapshot", "cancelEndConfirmation",
    "companyChanged", "core", "delegateProxy", "dynamicRangeToken", "endConfirmationTask", "event",
    "externalCues", "externalTracks", "fail", "failure", "generation", "holdsVolumeDown", "initialAudioApplied",
    "keyframeResumePending", "lastAvSyncPublishUptime", "managedSource", "managedSourceURL",
    "nativeExternalFiles", "nextExternalID", "openedBesideOthers", "outputAudioFormat", "outputChannels",
    "ownAudioSession", "ownTeardown",
    "pendingAvSyncGapMs", "pictureInPictureCopying", "pictureInPictureFiles",
    "pictureInPictureTexts", "primaryCuePublication", "property", "rateTask", "rawTracks",
    "readTracks", "recordSourceVideo", "refreshSubtitleGeometry", "requestedRate",
    "secondaryCuePublication", "secondarySubtitleDelaySeconds", "secondarySubtitleID",
    "seekGeneration", "sessionSampler", "source", "sourceDisplaySize", "sourceTrackID",
    "startAudioTrace", "startSessionSampler", "subtitleAppearance", "subtitleDelaySeconds",
    "subtitleGeometry", "subtitleStyleOptions", "subtitleTasks", "trace",
    "updateExternalCues", "updatePhase", "videoDecoder", "videoTrack", "volumeForEngine", "wantsPlay",
]
PRIVATE_TYPES = ["CuePublication", "LoadedSource", "VividMPVCore", "VividMPVDelegate"]
TYPES = r"(?:VividMPVPlayer|VividEngine)"
ALWAYS = ["vividEngine", "boundEngine"]
MUTATING = (r"(?:append|insert|remove|removeAll|removeFirst|removeLast|removeSubrange|popFirst|popLast"
            r"|replaceSubrange|sort|reverse|shuffle|swapAt|merge|formUnion|formIntersection"
            r"|formSymmetricDifference|subtract|update|updateValue|removeValue|toggle|negate)")
# Assignment and every compound assignment Swift has (`??=` included for custom operators).
ASSIGN = r"\s*(?:[-+*/%&|^]|<<|>>|&<<|&>>|&[-+*]|\?\?)?=(?!=)"
PROPS = "|".join(PROTECTED)
# Every pattern in violations() needs one of these names in the file: a
# receiver is one of ALWAYS or comes from a file that names the player or its
# controller. A file without any of them can't match, so it isn't scanned.
# Add to it when a new pattern can match a file that has none of them.
MENTIONS = re.compile("|".join(ALWAYS + ["VividMPVPlayer", "VividEngine", "[vV]ividPlaybackController"] + PRIVATE_TYPES))
# Runs of ordinary characters in code, "..." literals, block strings and
# block comments, which blank_blocks takes in one step.
CODE_RUN = re.compile(r'[^"/]+')
STRING_RUN = re.compile(r'[^"\\\n]+')
BLOCK_STRING_RUN = re.compile(r'[^"\n]+')
COMMENT_RUN = re.compile(r'[^/*\n]+')


def receivers(text):
    names = set(ALWAYS)
    if re.search(rf"\b{TYPES}\b|\bvividPlaybackController\b|\bVividPlaybackController\b", text):
        names.add("engine")
    # Typed properties, locals and parameters: `let engine: VividEngine`,
    # `weak var player: VividMPVPlayer?`, `func reset(player: VividMPVPlayer)`.
    for match in re.finditer(rf"\b(\w+)\s*:\s*(?:inout\s+)?{TYPES}\b", text):
        names.add(match.group(1))
    for match in re.finditer(rf"\b(?:let|var)\s+(\w+)\s*=\s*(?:try[?!]?\s+)?{TYPES}\s*\(", text):
        names.add(match.group(1))
    return names


def strip_comment(line):
    """Drops a trailing // comment and blanks the inside of string literals,
    so text in quotes is never read as code. Escaped quotes stay inside."""
    if '"' not in line:
        return line.partition("//")[0]
    out = []
    quoted = False
    escaped = False
    for index, char in enumerate(line):
        if escaped:
            escaped = False
            out.append(" ")
        elif quoted and char == "\\":
            escaped = True
            out.append(" ")
        elif char == '"':
            quoted = not quoted
            out.append(char)
        elif not quoted and line.startswith("//", index):
            break
        else:
            out.append(" " if quoted else char)
    return "".join(out)


def blank_blocks(text):
    """Blanks `/* ... */` comments (nested ones included) and the body of
    multi-line `\"\"\"` strings, keeping newlines so line numbers stay right."""
    out = []
    index = 0
    depth = 0
    in_block_string = False
    in_string = False  # an ordinary "..." literal, which ends at its line
    while index < len(text):
        char = text[index]
        run = (STRING_RUN if in_string else BLOCK_STRING_RUN if in_block_string
               else COMMENT_RUN if depth else CODE_RUN).match(text, index)
        if run:
            out.append(" " * len(run[0]) if in_block_string or depth else run[0])
            index = run.end()
        elif in_string:
            # Copied as is: strip_comment blanks single-line string contents later.
            if char == "\\" and index + 1 < len(text) and text[index + 1] != "\n":
                out.append(text[index:index + 2])
                index += 2
                continue
            if char in '"\n':
                in_string = False
            out.append(char)
            index += 1
        elif in_block_string:
            if text.startswith('\"\"\"', index):
                in_block_string = False
                out.append("   ")  # the delimiters too, so strip_comment sees no quotes
                index += 3
            else:
                out.append("\n" if text[index] == "\n" else " ")
                index += 1
        elif depth:
            if text.startswith("/*", index):
                depth += 1
                out.append("  ")
                index += 2
            elif text.startswith("*/", index):
                depth -= 1
                out.append("  ")
                index += 2
            else:
                out.append("\n" if text[index] == "\n" else " ")
                index += 1
        elif text.startswith("//", index):
            end = text.find("\n", index)
            end = len(text) if end < 0 else end
            out.append(text[index:end])  # strip_comment drops it later
            index = end
        elif text.startswith("/*", index):
            depth = 1
            out.append("  ")
            index += 2
        elif text.startswith('\"\"\"', index):
            in_block_string = True
            out.append("   ")  # the delimiters too, so strip_comment sees no quotes
            index += 3
        elif char == '"':
            in_string = True
            out.append(char)
            index += 1
        else:
            out.append(char)
            index += 1
    return "".join(out)


def logical_lines(text):
    """Joins a line that starts with `.` or `?.` onto the one before it, so
    `vividEngine` followed by `    .state = x` reads as one expression. Each
    joined line keeps the number of its first physical line."""
    joined = []
    raws = text.splitlines()
    for number, blanked in enumerate(blank_blocks(text).splitlines(), 1):
        raw = raws[number - 1] if number <= len(raws) else blanked
        line = strip_comment(blanked)
        stripped = line.strip()
        # Blank and comment-only lines are whitespace to Swift: skip them so a
        # `.member` line still joins the expression above them.
        if not stripped:
            continue
        if joined and re.match(r"[?!]?\.(?!\.)", stripped):
            start, text_so_far, first_raw = joined[-1]
            joined[-1] = (start, text_so_far.rstrip() + stripped, first_raw)
        else:
            joined.append((number, line, raw.strip()))
    return joined


def violations(text):
    if not MENTIONS.search(text):
        return []
    names = receivers(text)
    recv = "|".join(sorted(re.escape(name) for name in names))
    access = rf"\b(?:{recv})[?!]?\.({PROPS})\b"
    # Members and subscripts after the property, as in `?.message` or `[0]`.
    subscript = r"\[(?:[^\[\]]|\[[^\[\]]*\])*\]"  # one level of nesting, as in `[indexes[0]]`
    chain = rf"(?:[?!]?\.\w+|[?!]?{subscript})*"
    members = "|".join(PRIVATE_MEMBERS)
    # Each pattern's first group names what was touched; the message says how.
    patterns = [
        # Assigning it or into it: `engine.state = x`, `engine.errorInfo?.message = x`.
        (re.compile(access + chain + ASSIGN), "writes VividMPVPlayer.{}"),
        # A mutating method on it or on a member of it.
        (re.compile(access + chain + rf"[?!]?\.{MUTATING}\("), "mutates VividMPVPlayer.{}"),
        # Passing it, or a member of it, inout.
        # Swift's inout `&` sits right against its operand; `&&` and a spaced `&` are operators.
        (re.compile(r"(?<!&)&(?![&\s])" + access), "passes VividMPVPlayer.{} inout"),
        # assign(to:on:) onto the player, with an inferred or explicit root.
        (re.compile(rf"\bassign\(\s*to:\s*\\(?:{TYPES})?\.({PROPS})\s*,\s*on:\s*(?:(?:self|\w+)[?!]?\.)*(?:{recv})\b"),
         "assigns to VividMPVPlayer.{} with assign(to:on:)"),
        # A writable key path into the player, and [keyPath:] writes on it.
        (re.compile(rf"\b((?:Reference)?WritableKeyPath)\s*<\s*{TYPES}\s*,"), "declares a {} into VividMPVPlayer"),
        (re.compile(rf"\b(?:{recv})[?!]?(\[keyPath:)[^\]]*\]" + ASSIGN), "writes VividMPVPlayer through a {}] subscript"),
        # Anything that was fully private: members through the player, and the helper types.
        # Instance members through the player, and static ones through its type name.
        (re.compile(rf"\b(?:{recv}|VividMPVPlayer|VividEngine)[?!]?\.({members})\b"), "uses VividMPVPlayer.{}, which was private"),
        (re.compile(rf"\b(?:{recv})[?!]?\.(stop)\([^)]*\bendsSessionRecording:"), "calls the private VividMPVPlayer.{}(resetDisplayCriteria:endsSessionRecording:)"),
        (re.compile(rf"\b({'|'.join(PRIVATE_TYPES)})\b"), "uses {}, which was private to the adapter"),
        # Another file extending the player can reach everything, `self.state` included.
        (re.compile(rf"\bextension\s+({TYPES})\b"), "extends {} outside the adapter files"),
    ]
    found = []
    for number, line, raw in logical_lines(text):
        for pattern, message in patterns:
            match = pattern.search(line)
            if match:
                found.append((number, message.format(match.group(1)), raw))
                break
    return found


def self_test():
    flagged = {
        "engine.state = .idle": "let engine: VividEngine\n",
        "vividEngine.audioTracks.append(track)": "",
        "boundEngine?.isBuffering = true": "",
        "player.duration += 1": "let player = VividMPVPlayer()\n",
        "engine.subtitleCues[0] = cue": "let engine = try VividEngine()\n",
        "let path: ReferenceWritableKeyPath<VividEngine, Bool> = \\.isSeeking": "",
        "publisher.assign(to: \\VividEngine.state, on: engine)": "let engine: VividEngine\n",
        "engine.core?.command(\"stop\")": "let engine: VividEngine\n",
        "let owner = VividMPVPlayer.audioSessionOwner": "",
        "VividEngine.audioTeardown.enter()": "",
        "let mode = VividMPVPlayer.dynamicRangeToken(format)": "",
        "engine.stop(resetDisplayCriteria: true, endsSessionRecording: false)": "let engine: VividEngine\n",
        "let core = VividMPVCore()": "",
        "extension VividMPVPlayer { func reset() { state = .idle } }": "",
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
        "func reset(player: VividMPVPlayer) { player.state = .idle }": "",
        "let text = \"\\\"//\"; vividEngine.state = .idle": "",
        "vividEngine\n    .state = .idle": "",
        "vividEngine\n    // Update the state.\n\n    .state = .idle": "",
        "vividEngine\n    /* note */\n    .isSeeking = true": "",
        "let note = \"\"\"\n    text\n    \"\"\"; vividEngine.state = .idle": "",
        "let a = \"*/*\"; vividEngine.state = .idle": "",
        "route.capture(\"library/*/sections\")\nvividEngine.isBuffering = false": "",
        "let quote = \"\\\"/*\"\nvividEngine.isSeeking = true": "",
        "engine.subtitleCues[indexes[0]] = cue": "let engine: VividEngine\n",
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
        "let states = players.map(\\VividEngine.state)": "",
        "engine.stop()": "let engine: VividEngine\n",
        "engine.stop(finalTeardown: true)": "let engine: VividEngine\n",
        "let source = item.source": "let engine: VividEngine\n",
        "publisher.assign(to: \\.state, on: viewModel)": "let engine: VividEngine\n",
        "if engine.duration >= 5 && engine.state != .idle {}": "let engine: VividEngine\n",
        "func show(player: VividMPVPlayer) { let state = player.state }": "",
        "let phase = vividEngine\n    .playbackPhase": "",
        "/* vividEngine.state = .idle */": "",
        "/*\n vividEngine.state = .idle\n */": "",
        "let note = \"\"\"\n    vividEngine.state = .idle\n    \"\"\"": "",
        "let text = \"// vividEngine.state = .idle\"": "",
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
    print(f"Self-test passed: {len(flagged)} violations caught, {len(clean)} reads left alone.")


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
            failures.append(f"{relative}:{number}: {prop}: {line[:160]}")
    if failures:
        print("\n".join(failures))
        sys.exit(f"{len(failures)} write(s) to VividMPVPlayer state outside Playback/MPV/VividMPVPlayer*.swift. "
                 "Change it through a VividMPVPlayer method instead.")
    print(f"Only the adapter writes VividMPVPlayer state or uses its private members "
          f"({len(PROTECTED)} state properties, {len(PRIVATE_MEMBERS)} members and {len(PRIVATE_TYPES)} types checked).")


if __name__ == "__main__":
    main()
