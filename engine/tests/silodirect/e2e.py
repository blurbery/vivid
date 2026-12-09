"""End-to-end test of the Silo direct engine (VDC) through its C API.

`lucid.py test-silodirect` builds three things and hands them to run():

- the wrapper as a host library with the vdctest tag, through the same build
  function as the shipped slices;
- harness.c, which loads that library with dlopen() and calls the C API;
- engine/silodirect/smoke, a local stand-in for a Silo server: an HTTPS
  coordination service, a STUN server and an API-host engine that serves
  test media over the direct HTTP/3 listener.

The test then plays a client: it starts a session, waits for the direct path,
reads media through the loopback gateway (ranges, a whole file, a live
manifest), has the server refuse and accept the ticket again, and kills the
server mid-stream to time how fast the gateway reports a dead peer. Nothing
here uses the network beyond this machine's loopback interface.

Standard library only, Python 3.9 or later.
"""

from __future__ import annotations

import hashlib
import http.client
import json
import os
import queue
import signal
import subprocess
import threading
import time
from pathlib import Path

MEDIA_SIZE = 8 << 20
# Timing. The engine drops the path 1.5 s after the last pong and the
# gateway's default grace is 2 s, so a stream is cut off about 3.5 s after its
# peer dies; a request without a path waits path_wait_ms (3 s) for one.
#
# Each of those has two numbers here. EXPECTED_* is what the design gives on
# an idle machine, with a little room; a run that takes longer still passes,
# and says so in a note in the report. *_LIMIT is where the check fails. The
# limits are wide because the test runs on shared CI runners, where a busy
# host can hold a process for a second or two, and every Lucid Engine package
# waits on this test. They are still below what a broken limit would give:
# a stream nobody cuts off runs into the stall limit, a request nobody
# answers into the client's 20 s timeout.
#
# The stall limit is set above DEAD_STREAM_LIMIT, so a dead peer is seen as a
# lost path and a stalled body on a live path as a stall.
EXPECTED_DEAD_STREAM = 4.5
EXPECTED_DEAD_REQUEST = 3.5
DEAD_STREAM_LIMIT = 7.5
DEAD_REQUEST_LIMIT = 6.5
STALL_TIMEOUT_MS = 8000
STALL_SLACK = 4.0           # how late the cut of a stalled body may come
EXPECTED_STALL_SLACK = 1.0
FAILED_START_TIMEOUT_MS = 4000
FAILED_START_LIMIT = 9.0
EXPECTED_FAILED_START = 5.0


def drain(res) -> tuple[int, bool]:
    """Read a response body to its end. Returns the bytes read and whether
    the body ended early: the gateway cuts a failed response off by closing
    the connection, which a client sees as fewer bytes than Content-Length
    (or an exception, depending on how it reads)."""
    got = 0
    try:
        while True:
            block = res.read(65536)
            if not block:
                break
            got += len(block)
    except (http.client.HTTPException, OSError):
        return got, True
    return got, got < int(res.getheader("Content-Length", "0"))


def media(start: int, end: int) -> bytes:
    """The test media's bytes [start, end): byte i is i % 251."""
    return bytes(i % 251 for i in range(start, end))


# How long a child process has to answer one line. The longest harness
# command waits up to 30 s for a path; a reply that takes longer than this
# means the child hangs, and the run stops rather than waiting for ever.
REPLY_TIMEOUT = 120.0


class LineReader:
    """Reads a child's output lines on a thread of its own, so a reply can be
    waited for with a deadline."""

    def __init__(self, stream):
        self.lines: queue.Queue = queue.Queue()
        threading.Thread(target=self._pump, args=(stream,), daemon=True).start()

    def _pump(self, stream) -> None:
        for line in stream:
            self.lines.put(line)
        self.lines.put(None)  # end of output

    def readline(self, timeout: float = REPLY_TIMEOUT) -> str:
        try:
            line = self.lines.get(timeout=timeout)
        except queue.Empty:
            raise RuntimeError(f"no answer within {timeout:g} s") from None
        if line is None:
            raise RuntimeError("the process ended without answering")
        return line


class Harness:
    def __init__(self, binary: Path, library: Path, stderr):
        self.proc = subprocess.Popen([str(binary), str(library)], stdin=subprocess.PIPE,
                                     stdout=subprocess.PIPE, stderr=stderr, text=True, bufsize=1)
        self.reader = LineReader(self.proc.stdout)

    def command(self, line: str) -> str:
        name = line.split()[0]
        self.proc.stdin.write(line + "\n")
        self.proc.stdin.flush()
        answer = self.reader.readline().rstrip("\n")
        if not answer.startswith(name):
            raise RuntimeError(f"harness answered {answer!r} to {line!r} "
                               f"(exit status {self.proc.poll()})")
        return answer[len(name):].strip()

    def json(self, line: str):
        return json.loads(self.command(line))

    def alive(self) -> bool:
        return self.proc.poll() is None

    def close(self) -> None:
        if self.alive():
            try:
                self.proc.stdin.write("quit\n")
                self.proc.stdin.flush()
                self.proc.wait(timeout=10)
            except (OSError, subprocess.TimeoutExpired):
                self.proc.kill()


class Smoke:
    def __init__(self, binary: Path, config: Path, log):
        self.proc = subprocess.Popen([str(binary), "-config", str(config), "-size", str(MEDIA_SIZE)],
                                     stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=log,
                                     text=True, bufsize=1)
        self.reader = LineReader(self.proc.stdout)
        try:
            line = self.reader.readline(timeout=60).strip()
            if line != "ready":
                raise RuntimeError(f"the stand-in server did not start: {line!r}")
        except Exception:
            self.kill()  # nothing else owns the process yet
            raise

    def command(self, line: str) -> None:
        self.proc.stdin.write(line + "\n")
        self.proc.stdin.flush()
        if self.reader.readline().strip() != "ok":
            raise RuntimeError(f"the stand-in server did not accept {line!r}")

    def kill(self) -> None:
        """End the process at once, with no goodbye to its peers: a dead peer."""
        if self.proc.poll() is None:
            os.kill(self.proc.pid, signal.SIGKILL)
            self.proc.wait()


class Gateway:
    def __init__(self, port: int, token: str):
        self.port, self.token = port, token

    def open(self, path: str, headers: dict | None = None, token: str | None = "", host: str | None = None,
             timeout: float = 30.0, method: str = "GET", body: bytes | None = None):
        """Send one request and return the connection and response; the
        caller reads the body. token "" uses the session's."""
        conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=timeout)
        prefix = "" if token is None else "/" + (token or self.token)
        conn.putrequest(method, prefix + path, skip_host=True, skip_accept_encoding=True)
        conn.putheader("Host", host or f"127.0.0.1:{self.port}")
        for k, v in (headers or {}).items():
            conn.putheader(k, v)
        if body is not None:
            conn.putheader("Content-Length", str(len(body)))
        conn.endheaders(body)
        return conn, conn.getresponse()

    def get(self, path: str, **kw):
        began = time.monotonic()
        conn, res = self.open(path, **kw)
        try:
            data = res.read()
        finally:
            conn.close()
        return res, data, time.monotonic() - began


FIXTURES_MARKER = ".vdc-fixtures"

FIXTURES_README = """\
Fixtures from the Silo direct engine (VDC)
=========================================

The exact JSON the engine returned in each state of its end-to-end test
(`python3 engine/lucid.py test-silodirect --fixtures <folder>`): the vdctest
build of engine/silodirect, driven through its C API against the local
stand-in server, all on the loopback interface. Addresses are loopback, and
the ticket, private key and gateway token are the test's own; the test fails
if any of them, or any URL path, appears in a file here.

Each state has the outputs that matter for it:

  <state>.status.json        vdc_status(handle)
  <state>.events.json        vdc_events(handle, 0)
  <state>.status0.json       vdc_status(0), the process's status
  <state>.events0.json       vdc_events(0, 0), the process's ring
  <state>.last_start_error.json   vdc_last_start_error()
  <state>.start.txt          the text vdc_start returned (do not parse it)

States, in the order the test reaches them:

"""


def run(harness: Path, library: Path, smoke: Path, work: Path, out: Path, expect: dict, log,
        fixtures: Path | None = None) -> dict:
    work.mkdir(parents=True, exist_ok=True)
    checks: list[dict] = []
    measured: dict = {}
    saved: list[tuple[str, str, list[str]]] = []
    if fixtures:
        # Only an earlier export's files are replaced, as its marker lists
        # them; a folder holding anything else is refused untouched.
        fixtures.mkdir(parents=True, exist_ok=True)
        marker = fixtures / FIXTURES_MARKER
        present = [p for p in fixtures.iterdir() if p.name != FIXTURES_MARKER]
        if marker.is_file():
            owned = set(marker.read_text().split())
            strangers = [p.name for p in present if p.name not in owned]
            if strangers:
                raise RuntimeError(f"{fixtures} holds files this export didn't write: {sorted(strangers)[:5]}")
            for p in present:
                p.unlink()
            marker.unlink()
        elif present:
            raise RuntimeError(f"{fixtures} is not empty and wasn't written by this export; choose an empty folder")

    notes: list[str] = []

    def check(name: str, ok, detail="", timing: bool = False) -> bool:
        """Record one check. timing marks a check of nothing but how long
        something took: the caller may run the test once more when only such
        checks failed, and never when any other did."""
        checks.append({"check": name, "ok": bool(ok), "detail": "" if ok else str(detail)[:600],
                       "timing": timing})
        log(f"{'PASS' if ok else 'FAIL'}  end to end: {name}" + (f": {detail}" if not ok else ""))
        return bool(ok)

    def timed(name: str, key: str, expected: float, limit: float, least: float = 0.0) -> bool:
        """A timing check of measured[key], in seconds: it fails outside
        [least, limit], and a pass slower than expected is noted."""
        seconds = measured[key]
        ok = check(f"{name} (limit {limit:g} s)", least <= seconds <= limit,
                   f"{key} = {seconds} s, allowed {least:g} to {limit:g} s", timing=True)
        if ok and seconds > expected:
            notes.append(f"{key} was {seconds} s: within the limit of {limit:g} s, "
                         f"but more than the {expected:g} s expected on an idle machine")
            log(f"NOTE  end to end: {notes[-1]}")
        return ok

    config_path = work / "config.json"
    smoke_log = open(out / "smoke.log", "w")
    harness_log = open(out / "harness.log", "w")
    server = Smoke(smoke, config_path, smoke_log)
    try:
        h = Harness(harness, library, harness_log)
    except Exception:
        server.kill()
        raise
    seen: list[str] = []  # every status and events text, for the secrets scan

    def status(handle: str = "") -> dict:
        text = h.command(f"status {handle}".strip())
        seen.append(text)
        return json.loads(text)

    def events(since: int = 0, handle: str = "") -> dict:
        text = h.command(f"events {since} {handle}".strip())
        seen.append(text)
        return json.loads(text)

    def capture(state: str, what: str, handle: str = "", **texts: str) -> None:
        """Save the engine's outputs in this state as fixtures. texts adds
        outputs already in hand, by file suffix."""
        if not fixtures:
            return
        files = dict(texts)
        if handle is not None:
            files["status.json"] = h.command(f"status {handle}".strip())
            files["events.json"] = h.command(f"events 0 {handle}".strip())
        files["status0.json"] = h.command("status 0")
        files["events0.json"] = h.command("events 0 0")
        files["last_start_error.json"] = h.command("laststart")
        names = []
        for suffix, text in sorted(files.items()):
            name = f"{state}.{suffix.replace('_json', '.json').replace('_txt', '.txt')}"
            seen.append(text)
            # Checked before it is written: a leak must never reach the folder.
            leaked = [what for what, secret in secrets.items() if secret in text]
            if not check(f"fixture {name} holds no secret", not leaked, leaked):
                continue
            (fixtures / name).write_text(text + "\n")
            names.append(name)
        saved.append((state, what, names))

    def event_types(since: int = 0) -> list[str]:
        return [e["type"] for e in events(since)["events"]]

    def wait_for(what, seconds: float, step: float = 0.2):
        deadline = time.monotonic() + seconds
        while True:
            value = what()
            if value or time.monotonic() >= deadline:
                return value
            time.sleep(step)

    try:
        config = json.loads(config_path.read_text())
        config.update({"body_stall_timeout_ms": STALL_TIMEOUT_MS, "start_timeout_ms": 15000})
        config_path.write_text(json.dumps(config))
        secrets = {"the ticket": config["ticket"], "the private key": config["private_key"]}

        # ---- what the library is
        version = h.json("version")
        seen.append(json.dumps(version))
        check("vdc_version names the pinned versions and the test build",
              all(version.get(k) == v for k, v in expect.items()) and version.get("build") == "test",
              version)
        check("vdc_version lists protocol revision 1 exactly",
              version.get("protocol_revisions") == ["1"], version.get("protocol_revisions"))
        key = h.command("key " + "11" * 32)
        check("vdc_public_key derives a node key", key.startswith("nodekey:") and len(key) == 72, key)
        check("status and events of an unknown handle are empty objects",
              status("999") == {} and events(0, "999") == {})
        if fixtures:
            (fixtures / "version.json").write_text(json.dumps(version) + "\n")
            saved.append(("version", "vdc_version()", ["version.json"]))

        # ---- a start the server refuses: a ticket it does not know
        good = config_path.read_text()
        config_path.write_text(json.dumps({**config, "ticket": "0" * 64}))
        refused, _, message = h.command(f"start {config_path}").partition(" ")
        last = h.json("laststart")
        seen.extend([message, json.dumps(last)])
        check("a start with a ticket the server refuses fails as ticket_rejected with status 401",
              refused == "0" and message.startswith("ticket_rejected: ") and last["code"] == 24
              and last["name"] == "ticket_rejected" and last["http_status"] == 401, (refused, message, last))
        rejected0 = [e for e in events(0, "0")["events"] if e["type"] in ("ticket_rejected", "start_failed")]
        check("the process's events keep the refused start: ticket_rejected, then start_failed",
              [e["type"] for e in rejected0][-2:] == ["ticket_rejected", "start_failed"]
              and rejected0[-1]["http_status"] == 401 and rejected0[-1]["code"] == 24, rejected0)
        capture("start-failed-ticket-rejected", "vdc_start with a ticket the server answers 401 to",
                handle=None, start_txt=message)
        config_path.write_text(good)

        # ---- a gateway that stops listening underneath a session
        first, _, result = h.command(f"start {config_path}").partition(" ")
        closed_ready = h.command("ready 20000")
        closed = h.command("closegateway")
        st = wait_for(lambda: (lambda s: s if s.get("state") == "gateway_closed" else None)(status()), 15)
        check("a gateway closed underneath is reported: state, error, not ready, no path",
              first.isdigit() and int(first) > 0 and closed_ready == "1" and closed == "1" and st
              and st["ready"] is False and st["path"] == "none" and st["via"] == "none"
              and st["error"]["name"] == "gateway_closed" and st["error"]["code"] == 12
              and st["gateway"]["listening"] is False and h.command("ready 2000") == "0"
              and h.command("path") == "none" and "gateway_closed" in event_types(), (closed_ready, closed, st))
        capture("gateway-closed", "a running, ready session whose gateway listener was closed underneath it")
        h.command("stop")

        # ---- start and the direct path
        began = time.monotonic()
        handle, _, result = h.command(f"start {config_path}").partition(" ")
        measured["start_seconds"] = round(time.monotonic() - began, 3)
        if not check("vdc_start returns a handle", handle.isdigit() and int(handle) > 0, result):
            raise RuntimeError("no session")
        info = json.loads(result)
        check("vdc_start result has port, token, base_url and node_key",
              sorted(info) == ["base_url", "node_key", "port", "token"]
              and info["base_url"] == f"http://127.0.0.1:{info['port']}/{info['token']}"
              and len(info["token"]) == 32, sorted(info))
        secrets["the gateway token"] = info["token"]
        gw = Gateway(info["port"], info["token"])
        began = time.monotonic()
        ready = h.command("ready 20000")
        measured["ready_seconds"] = round(time.monotonic() - began, 3)
        check("vdc_ready reports two-sided direct evidence", ready == "1", ready)
        st = status()
        measured["time_to_first_ready_ms"] = st.get("time_to_first_ready_ms")
        measured["time_to_direct_ms"] = st.get("time_to_direct_ms")
        check("status: ready on a direct path, with its endpoint and times",
              st["ready"] is True and st["path"] == "direct" and st["via"] == "direct"
              and st["endpoint"] and st["endpoint_scope"] in ("loopback", "private", "link_local", "public", "cgnat")
              and st["time_to_first_ready_ms"] >= 0 and st["time_to_direct_ms"] >= 0 and st["local_port"] > 0,
              {k: st.get(k) for k in ("ready", "path", "via", "endpoint", "time_to_first_ready_ms", "time_to_direct_ms", "local_port")})
        check("status: no port mapping, static network as configured",
              st["port_mapping"] is False and st["static_network"] is True)
        coordination = st["coordination"]
        check("status: registration, netmap and signaling succeeded",
              coordination["registration"]["ok"] >= 1 and coordination["registration"]["last_status"] == 204
              and coordination["registration"]["attempts"] >= 1 and coordination["netmap"]["attempts"] >= 1
              and coordination["registration"]["failed"] == 0 and coordination["netmap"]["failed"] == 0
              and coordination["netmap"]["ok"] >= 1 and coordination["netmap"]["last_status"] == 200
              and coordination["signal"]["opens"] >= 1 and coordination["signal"]["connected"] is True
              and coordination["signal"]["last_status"] == 101, coordination)
        types = event_types()
        check("events: start, coordination, signaling, path and ready were recorded",
              all(t in types for t in ("start", "coordination_ok", "signal_open", "path_change", "ready")), types)
        check("vdc_path says direct", h.command("path") == "direct")
        capture("started-ready", "after vdc_start and a successful vdc_ready: a direct path, nothing wrong")

        # ---- media through the gateway
        res, body, _ = gw.get("/api/v2/stream/media.bin", headers={"Range": "bytes=1000-1999"})
        check("a byte range comes back as 206 with the right bytes",
              res.status == 206 and body == media(1000, 2000)
              and res.getheader("Content-Range") == f"bytes 1000-1999/{MEDIA_SIZE}",
              (res.status, res.getheader("Content-Range"), len(body)))
        res, body, _ = gw.get("/api/v2/stream/media.bin", headers={"Range": f"bytes={MEDIA_SIZE - 100}-"})
        check("an open-ended range at the end of the file", res.status == 206
              and body == media(MEDIA_SIZE - 100, MEDIA_SIZE), (res.status, len(body)))
        res, body, seconds = gw.get("/silo/api/v2/stream/media.bin")
        measured["whole_file_seconds"] = round(seconds, 3)
        measured["whole_file_mbit_per_second"] = round(MEDIA_SIZE * 8 / seconds / 1e6, 1)
        check("the whole file arrives intact, with the saved base path removed",
              res.status == 200 and hashlib.sha256(body).digest() == hashlib.sha256(media(0, MEDIA_SIZE)).digest(),
              (res.status, len(body)))
        res, body, _ = gw.get("/silo/api/v2/echo?x=1&y=%2F", headers={"X-Vdc-Token": info["token"]})
        echo = json.loads(body) if res.status == 200 else {}
        check("the API host receives the rewritten request and no token",
              echo.get("path") == "/api/v2/echo" and echo.get("query") == "x=1&y=%2F"
              and echo.get("host") == config["upstream_host"] and echo.get("token_header") == ""
              and echo.get("forwarded") == "", echo)
        res, body, _ = gw.get("/api/v2/echo", method="POST", body=b"x" * 70000)
        check("a request body reaches the API host",
              res.status == 200 and json.loads(body).get("body_bytes") == 70000, res.status)
        conn, res = gw.open("/api/v2/stream/live.m3u8")
        began = time.monotonic()
        first = res.read(9)
        first_at = time.monotonic() - began
        rest = res.read()
        total = time.monotonic() - began
        conn.close()
        check("a slow manifest streams chunk by chunk",
              first == b"#chunk 0\n" and rest == b"#chunk 1\n#chunk 2\n" and total - first_at > 0.5,
              (first, rest, round(first_at, 3), round(total, 3)))

        # ---- refusals
        res, _, _ = gw.get("/api/v2/echo", token=None)
        no_token = (res.status, res.getheader("X-Vdc-Error"))
        res, _, _ = gw.get("/api/v2/echo", token="0" * 32)
        wrong_token = res.status
        res, _, _ = gw.get("/api/v2/echo", host=f"localhost:{info['port']}")
        check("403 without the token, with a wrong token and with another Host",
              no_token == (403, "client_forbidden") and wrong_token == 403 and res.status == 403,
              (no_token, wrong_token, res.status))
        res, body, _ = gw.get("/api/v2/stream/notready")
        check("the server's own 421 passes through", res.status == 421 and res.getheader("X-Vdc-Error") is None
              and b"not ready" in body, (res.status, body[:40]))

        # ---- a body that stalls on a live path
        conn, res = gw.open("/api/v2/stream/stall.bin")
        began = time.monotonic()
        got, early = drain(res)
        measured["stall_seconds"] = round(time.monotonic() - began, 3)
        conn.close()
        check("a stalled body is cut off, with the bytes that arrived before the stall",
              early and got == 65536, (got, early, measured["stall_seconds"]))
        timed("the stalled body is cut off body_stall_timeout_ms after the stall", "stall_seconds",
              STALL_TIMEOUT_MS / 1000 + EXPECTED_STALL_SLACK, STALL_TIMEOUT_MS / 1000 + STALL_SLACK,
              least=STALL_TIMEOUT_MS / 1000 - 0.2)
        st = status()
        check("status and events record the stall",
              st["gateway"]["stall_timeouts"] == 1 and st["error"]["name"] == "upstream_stall"
              and st["last_error"].startswith("upstream_stall: ")
              and any(e["type"] == "gateway_stream_aborted" and e["error"] == "upstream_stall"
                      for e in events()["events"]), st["gateway"])

        capture("stall", "after a response body stalled on a live path and was cut off (upstream_stall)")

        # ---- a network change
        h.command("netchange")
        back = h.command("ready 30000")
        res, body, _ = gw.get("/api/v2/stream/media.bin", headers={"Range": "bytes=0-99"})
        st = status()
        check("after vdc_network_changed the path comes back and requests succeed",
              back == "1" and res.status == 206 and body == media(0, 100) and st["network_changes"] == 1
              and "network_changed" in event_types(), (back, res.status, st["network_changes"]))

        # ---- the server refuses the ticket, then accepts it again
        mark = events()["last_seq"]
        server.command("reject on")
        began = time.monotonic()
        rejected = wait_for(lambda: [e for e in events(mark)["events"] if e["type"] == "ticket_rejected"], 75, 0.5)
        measured["ticket_rejection_seen_seconds"] = round(time.monotonic() - began, 3)
        check("a refused ticket becomes a ticket_rejected event with its status",
              rejected and rejected[0]["http_status"] == 401 and rejected[0]["code"] == 24
              and rejected[0]["op"] in ("registration", "netmap", "signal"), rejected)
        lost = wait_for(lambda: status()["path"] == "none", 20)
        began = time.monotonic()
        res, _, _ = gw.get("/api/v2/stream/media.bin", headers={"Range": "bytes=0-99"}, timeout=20)
        measured["no_path_421_seconds"] = round(time.monotonic() - began, 3)
        st = status()
        check("the engine drops the peer and the gateway answers 421 path_not_ready",
              lost and res.status == 421 and res.getheader("X-Vdc-Error") == "path_not_ready"
              and st["coordination"]["ticket_rejections"] >= 1 and st["error"]["name"] == "path_not_ready",
              (lost, res.status, res.getheader("X-Vdc-Error"), measured["no_path_421_seconds"], st["error"]))
        timed("a request without a path is answered after path_wait_ms", "no_path_421_seconds",
              EXPECTED_DEAD_REQUEST, DEAD_REQUEST_LIMIT)
        cause = st.get("cause") or {}
        check("status: the cause of the missing path is the refused ticket, whatever the last error is",
              cause.get("name") == "ticket_rejected" and cause.get("code") == 24 and cause.get("http_status") == 401
              and cause.get("op") in ("registration", "netmap", "signal"), st.get("cause"))
        capture("ticket-rejected", "the server answers 401 to the ticket: ticket_rejected, the path gone, a 421")
        timed_out = h.command("ready 300")
        late = [e for e in events(mark)["events"] if e["type"] == "ready_timeout"]
        st = status()
        check("a vdc_ready that times out names that cause in its event and leaves it in the status",
              timed_out == "0" and late and late[-1].get("cause") == "ticket_rejected" and late[-1].get("cause_code") == 24
              and st["error"]["name"] == "ready_timeout" and (st.get("cause") or {}).get("name") == "ticket_rejected",
              (timed_out, late[-1:], st["error"], st.get("cause")))
        capture("ready-timeout-ticket-rejected", "the same session after a vdc_ready that timed out: the error is "
                "ready_timeout, the cause still ticket_rejected, and the ready_timeout event names it")
        server.command("reject off")
        check("vdc_set_ticket accepts the renewed ticket", h.command("ticket " + config["ticket"]) == "1")
        began = time.monotonic()
        back = h.command("ready 60000")
        measured["recovery_after_new_ticket_seconds"] = round(time.monotonic() - began, 3)
        res, body, _ = gw.get("/api/v2/stream/media.bin", headers={"Range": "bytes=0-99"})
        st = status()
        check("with an accepted ticket the direct path returns and requests succeed",
              back == "1" and res.status == 206 and body == media(0, 100) and st["reconnects"] >= 1
              and st["coordination"]["ticket_updates"] == 1 and "ticket_updated" in event_types(mark),
              (back, res.status, st["reconnects"], st["coordination"]))
        check("status: the cause is null again once the path is ready", "cause" in st and st["cause"] is None,
              st.get("cause"))

        # ---- a Go panic at the C boundary
        mark0 = events(0, "0")["last_seq"]
        panicked = h.command("panic")
        panics = [e for e in events(mark0, "0")["events"] if e["type"] == "panic_recovered"]
        check("a Go panic at the C boundary is recovered and recorded, with where it happened as one token",
              panicked == "1" and h.alive() and panics and all(_is_token(e.get("op", "")) for e in panics),
              (panicked, panics))

        # ---- the peer dies mid-stream
        mark = events()["last_seq"]
        conn, res = gw.open("/api/v2/stream/paced.bin")
        got = 0
        while got < 256 * 1024:
            block = res.read(65536)
            if not block:
                raise RuntimeError(f"the paced stream ended after {got} bytes, before the kill point "
                                   f"(HTTP {res.status})")
            got += len(block)
        server.kill()
        killed = time.monotonic()
        more, early = drain(res)
        got += more
        measured["dead_peer_stream_error_seconds"] = round(time.monotonic() - killed, 3)
        conn.close()
        check("a stream is cut off when its peer dies", early and got < MEDIA_SIZE,
              (early, got, measured["dead_peer_stream_error_seconds"]))
        timed("the stream is cut off soon after its peer dies", "dead_peer_stream_error_seconds",
              EXPECTED_DEAD_STREAM, DEAD_STREAM_LIMIT)
        began = time.monotonic()
        res, _, _ = gw.get("/api/v2/stream/media.bin", headers={"Range": "bytes=0-99"}, timeout=20)
        measured["dead_peer_request_421_seconds"] = round(time.monotonic() - began, 3)
        check("the next request is answered 421",
              res.status == 421 and res.getheader("X-Vdc-Error") in ("path_not_ready", "path_lost"),
              (res.status, res.getheader("X-Vdc-Error"), measured["dead_peer_request_421_seconds"]))
        timed("the next request is answered soon", "dead_peer_request_421_seconds",
              EXPECTED_DEAD_REQUEST, DEAD_REQUEST_LIMIT)
        check("vdc_ready fails quickly without a peer", h.command("ready 500") == "0")
        failures = wait_for(lambda: {e["type"] for e in events(mark)["events"]}
                            >= {"path_change", "gateway_stream_aborted", "gateway_421", "ready_timeout",
                                "coordination_error", "signal_close"} and events(mark)["events"], 90, 0.5)
        recorded = failures or events(mark)["events"]
        check("events explain the failure: path lost, stream aborted, 421, coordination and signaling down",
              bool(failures), sorted({e["type"] for e in recorded}))
        aborted = [e for e in recorded if e["type"] == "gateway_stream_aborted"]
        check("the aborted stream's event names path_lost and its bytes",
              aborted and aborted[0]["error"] == "path_lost" and aborted[0]["code"] == 32 and aborted[0]["bytes"] == got,
              aborted)
        st = status()
        measured["final_status"] = st
        gateway = st["gateway"]
        check("status after the failure: no path, counters and last error",
              st["path"] == "none" and st["via"] == "none" and st["ready"] is False and "endpoint" not in st
              and st["requests"] == gateway["requests"]
              and gateway["path_lost"] >= 1 and gateway["streams_aborted"] >= 2 and gateway["gateway_421"] >= 2
              and gateway["upstream_421"] == 1 and gateway["forbidden"] == 3 and gateway["bytes"] > MEDIA_SIZE
              and gateway["active"] == 0 and st["last_error"] and st["error"]
              and st["coordination"]["signal"]["connected"] is False,
              {"path": st["path"], "gateway": gateway, "error": st["error"]})
        measured["events"] = events()["events"]
        capture("server-killed", "the server was killed mid-stream: path_lost, the stream cut off, 421s, "
                "coordination and signaling failing")

        # ---- stop, and a start that cannot reach the server
        mark0 = events(0, "0")["last_seq"]
        h.command("stop")
        check("after vdc_stop the handle is unknown and the gateway is closed", status(handle) == {} and _refused(info["port"]))
        check("the process's events record the stop",
              [e["type"] for e in events(mark0, "0")["events"]] == ["stop"], events(mark0, "0")["events"])
        capture("after-stop", "after vdc_stop: the handle is unknown ({}), the process's ring has the stop",
                handle=handle)
        config["start_timeout_ms"] = FAILED_START_TIMEOUT_MS
        config_path.write_text(json.dumps(config))
        began = time.monotonic()
        handle2, _, message = h.command(f"start {config_path}").partition(" ")
        measured["failed_start_seconds"] = round(time.monotonic() - began, 3)
        seen.append(message)
        last = h.json("laststart")
        seen.append(json.dumps(last))
        check("a start without a server fails with a coded message",
              handle2 == "0" and message.split(":")[0] in ("coordination_unreachable", "coordination_timeout")
              and last and last["name"] == message.split(":")[0] and last["code"] in (20, 21),
              (handle2, message, last))
        timed("the start without a server fails within start_timeout_ms", "failed_start_seconds",
              EXPECTED_FAILED_START, FAILED_START_LIMIT)
        capture("start-failed-unreachable", "vdc_start with no coordination service listening",
                handle=None, start_txt=message)
        process = status("0")
        check("the process status counts no session and keeps the failed start",
              process.get("sessions") == 0 and process.get("last_start_error", {}).get("name") == last["name"]
              and "start_failed" in [e["type"] for e in events(mark0, "0")["events"]], process)

        # ---- nothing returned may hold a secret
        leaks = sorted({what for what, secret in secrets.items() for text in seen if secret in text})
        check("no status, event or message holds the ticket, the private key or the token", not leaks, leaks)
        paths = [text for text in seen if "/api/v2/" in text or "/coord" in text]
        check("no status, event or message holds a URL path", not paths, paths[:1])
    except Exception as e:  # a broken step fails the run with what was learnt so far
        check("the end-to-end test ran to its end", False, repr(e))
    finally:
        if fixtures and saved:
            lines = [FIXTURES_README]
            for state, what, names in saved:
                lines.append(f"{state}\n    {what}\n" + "".join(f"      {n}\n" for n in names))
            (fixtures / "README.txt").write_text("\n".join(lines))
        if fixtures:
            written = sorted(p.name for p in fixtures.iterdir() if p.name != FIXTURES_MARKER)
            (fixtures / FIXTURES_MARKER).write_text("\n".join(written) + "\n")
        h.close()
        server.kill()
        smoke_log.close()
        harness_log.close()
    return {"checks": checks, "notes": notes,
            "measured": {k: v for k, v in measured.items() if k not in ("final_status", "events")},
            "final_status": measured.get("final_status"), "events": measured.get("events")}


def _is_token(text: str) -> bool:
    """Whether text is a name a reader may take as it is: 1 to 48 letters,
    digits, "_", "-" or "."."""
    return 0 < len(text) <= 48 and all(c.isascii() and (c.isalnum() or c in "_-.") for c in text)


def only_timing_failed(verdict: dict) -> bool:
    """Whether the run failed, and failed nothing but timing checks: the one
    case in which running the test once more is fair."""
    failed = [c for c in verdict["checks"] if not c["ok"]]
    return bool(failed) and all(c.get("timing") for c in failed)


def _refused(port: int) -> bool:
    try:
        conn = http.client.HTTPConnection("127.0.0.1", port, timeout=2)
        conn.request("GET", "/")
        conn.getresponse()
        conn.close()
        return False
    except OSError:
        return True


def summary_markdown(verdict: dict) -> list[str]:
    m = verdict["measured"]
    ok = sum(c["ok"] for c in verdict["checks"])
    rows = [
        ("vdc_start (registration and netmap)", "start_seconds"),
        ("vdc_ready (two-sided direct evidence)", "ready_seconds"),
        ("8 MiB through the gateway", "whole_file_seconds"),
        (f"Stalled body cut off (limit set to {STALL_TIMEOUT_MS // 1000} s)", "stall_seconds"),
        ("Refused ticket seen", "ticket_rejection_seen_seconds"),
        ("421 without a path", "no_path_421_seconds"),
        ("Path back after an accepted ticket", "recovery_after_new_ticket_seconds"),
        ("Peer killed mid-stream: stream cut off", "dead_peer_stream_error_seconds"),
        ("Peer killed: next request answered 421", "dead_peer_request_421_seconds"),
        ("Start without a server failed", "failed_start_seconds"),
    ]
    lines = [f"End-to-end test through the C API: {ok} of {len(verdict['checks'])} checks passed.", "",
             "| Measured on this run | Seconds |", "| --- | --- |"]
    lines += [f"| {label} | {m[key]} |" for label, key in rows if key in m]
    if verdict.get("notes"):
        lines += ["", "Slower than expected, within the limits:", ""] + [f"- {n}" for n in verdict["notes"]]
    return lines
