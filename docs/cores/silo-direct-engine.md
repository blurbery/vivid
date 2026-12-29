<p align="center"><img src="../branding/vivid-mark-silver.png" width="96" height="96" alt="Vivid silver logo"></p>
<p align="center"><strong>Vivid</strong></p>
<h1 align="center">Silo direct engine (VDC)</h1>
<p align="center"><a href="../README.md">Documentation</a> · <a href="silo.md">Silo server core</a> · <a href="lucid-engine-build.md#silo-direct-engine-vdc">Build</a> · <a href="lucid-engine-architecture.md">Lucid Engine architecture</a></p>

---

VDC is the engine for a Silo server's direct connections: a small C API around the [shunpike](https://github.com/darthShadow/shunpike) module, the Go engine the Silo server itself uses.
Its source is [`engine/silodirect`](../../engine/silodirect), and the pipeline builds it as the dynamic `VDC.xcframework` ([build guide](lucid-engine-build.md#silo-direct-engine-vdc)).
This guide is the reference for the app side: how the framework is loaded, the C API, the status and event JSON, and the error codes.
[`vdc.h`](../../engine/silodirect/vdc.h) is the authority; this guide explains it.

> [!IMPORTANT]
> Both apps embed VDC without linking it, from release `0.5.3` of `blurbery/lucid-engine` ([how it is turned on](silo.md#direct-connections)).
> Release `0.2.0` introduced the `SiloDirect` product and `0.4.0` updates shunpike to `v0.2.1`.
> Publishing a new package release and moving the app's pin each need blurbery's authorisation.
> It has been tested on a Mac, and Vivid with Lucid Engine `0.2.0`'s VDC, before the shunpike update, streamed from a real Silo server over the direct path on the iPhone and Apple TV simulators ([what is verified](silo.md#what-is-and-isnt-verified)).
> That test hasn't been repeated with `0.4.0`'s, `0.4.1`'s, `0.5.0`'s or `0.5.1`'s VDC.
> Releases `0.5.2` and `0.5.3` carry `0.5.1`'s VDC unchanged.
> TestFlight builds for iPhone, iPad and Apple TV have carried it since December 2026, and App Store Connect accepted those uploads.
> No result is recorded yet from a device, through another NAT than that server's, or against another Silo server.

## What it does

A Silo server can serve media to a signed-in device straight over UDP, without its reverse proxy.
The server's client contract (its Direct Connections API document) asks a native client to run an engine that registers with the server's coordination service, finds a direct UDP path to the API host, and carries media requests over it as HTTP/3.
VDC is that engine, with one addition: a loopback HTTP/1.1 gateway, so the player can read from an ordinary `http://127.0.0.1:<port>/...` address.

```text
player (URLSession or Lucid)  --HTTP/1.1, loopback-->  VDC gateway  --HTTP/3 over the direct UDP path-->  Silo API host
app (Swift)  --C API-->  VDC  --HTTPS, system trust-->  Silo coordination service (registration, netmap, signaling)
```

Vivid’s managed reader uses URLSession for original files.
Lucid reads other streams and handles files when the managed reader is disabled.

The app keeps everything the contract leaves to the client: reading the capability document, enrolling the device, renewing the ticket, choosing `media_transport`, and replanning on a `421`.
VDC never holds an access token or a cookie.

## Why it is a separate product

VDC is not part of the `LucidEngine` product.
The Swift package serves it as the separate, dynamic `SiloDirect` product, and the app must not link it.

- A Go library starts the Go runtime and installs signal handlers the moment it is loaded.
  Linked into the app, that would happen at every launch, whether or not the user has a Silo server with direct connections.
- Loaded with `dlopen` on first use, it costs nothing until then, and a build without the framework simply leaves the feature off.
- The Go runtime cannot be unloaded.
  Never call `dlclose` on it.

The package's [components page](https://github.com/blurbery/lucid-engine/blob/main/docs/components.md#silo-direct-engine-silodirect) gives the steps: add the `SiloDirect` product without linking or embedding it (in XcodeGen, `link: false` and `embed: false`), copy `VDC.framework` into the app's `Frameworks` folder in a build script without its `Headers` and `Modules`, sign it with the app's identity, and load it with `dlopen`.
A test app built this way linked no VDC symbol, and the image was absent from the process until `dlopen` ([results](lucid-engine-build.md#silo-direct-engine-results)).

## Rules for the caller

- Strings returned as `char *` are allocated with `malloc`.
  Release each with `vdc_free`.
- Every call is thread-safe.
  `vdc_start`, `vdc_ready` and `vdc_stop` block, so call them off the main thread.
- The API only grows.
  Functions, config keys, JSON members, event types and error codes are added, never removed, renamed or given another meaning.
  Ignore members, event types and error codes you do not know.
- Compare the server's `protocol_revision` with each entry of `vdc_version`'s `protocol_revisions` for exact equality, and use direct only on a match.
- Pass `static_network: true` and call `vdc_network_changed` from `NWPathMonitor`.
  The engine then runs no interface monitor of its own.
- No function returns, stores or logs a ticket, a private key, or a URL's path or query, and the gateway token appears only in the `vdc_start` result.
  Status and event texts are redacted before they are stored.
  They do carry IP addresses and ports, so redact those before a report leaves the device.

## Functions

| Function | What it does |
| --- | --- |
| `vdc_version()` | JSON with the wrapper version, the API level, the status schema, `protocol_revisions`, the module versions, the Go version and `build` (`release`). |
| `vdc_public_key(private_key)` | The node key to enrol with (`nodekey:<64 hex>`), from the app's 32-byte private key. `NULL` when the key is `NULL`. |
| `vdc_start(config_json, &out)` | Starts the engine, its coordination client and the gateway. Returns a handle above 0 and the result JSON, or 0 and an error message. Do not parse the message: read `vdc_last_start_error`. |
| `vdc_last_start_error()` | The last failed `vdc_start` as `{code, name, message, http_status, time_ms}`, or `null`. Use this, not the text `vdc_start` returned. |
| `vdc_set_ticket(handle, ticket)` | Replaces the ticket after a renewal. Returns 1, or 0 for an unknown handle or a `NULL` ticket. |
| `vdc_ready(handle, timeout_ms)` | Waits for direct evidence in both directions. Returns 1 when ready, and 0 at once when the gateway has closed. |
| `vdc_path(handle)` | `none`, `direct`, `direct_mapped_port` or `relayed`: the contract's path labels. It is `none` once the gateway has closed, and an empty string for an unknown handle. |
| `vdc_status(handle)` | The status JSON below. Handle 0 gives the process's status (`schema`, `engine`, `sessions`, `last_start_error` and `last_event_seq`), and an unknown handle gives `{}`. |
| `vdc_events(handle, since_seq)` | The events after a sequence number. Handle 0 reads the process's own ring. |
| `vdc_network_changed(handle)` | Closes idle connections, rebinds the UDP sockets and probes again. |
| `vdc_stop(handle)` | Closes the gateway, the coordination client and the engine, and releases the UDP sockets. The handle is invalid afterwards. |
| `vdc_free(text)` | Releases a returned string. |

### Start

The config keys, all in [`vdc.h`](../../engine/silodirect/vdc.h); unknown keys are ignored:

| Key | Meaning |
| --- | --- |
| `coordination_url` | Absolute `https` URL of the coordination base, already resolved against the saved base URL (contract rule 3). |
| `ticket` | The `Silo-Signaling-Ticket` value from enrolment. |
| `private_key` | The node's 32-byte private key, base64. The app makes and stores it, one per account and server. |
| `api_node_key`, `tls_pin` | The API host's node key and the SPKI pin of the direct listener, from the capability document. |
| `stun_servers` | The capability document's `stun_servers`. |
| `upstream_host` | Optional. The authority sent over the direct path: a host name or IP address with an optional port, and nothing else. |
| `base_path` | Optional. The saved base URL's path, removed from a request that still carries it (rule 4). |
| `ack_decimation`, `receive_window_mib` | The capability document's advice for new connections. A `receive_window_mib` of 0 keeps the module's default; it must be 0 or from 4 to 128, or `vdc_start` fails with `invalid_config`. |
| `start_timeout_ms` | Optional, default 15000: the first registration and netmap. |
| `static_network` | Optional. `true` means the app reports network changes. |
| `debug_log` | Optional. Writes the engine's log, redacted, to standard error. |
| `path_wait_ms`, `path_loss_grace_ms`, `response_header_timeout_ms`, `body_stall_timeout_ms` | Optional gateway limits, described below. 0 keeps the default and a negative value turns the limit off. |

Every millisecond setting, `start_timeout_ms` included, may be at most 86,400,000 (a day); a larger value fails `vdc_start` with `invalid_config`.


The result on success is `{"port", "token", "base_url", "node_key"}`.
Play media from `base_url` followed by the request path with the saved base URL's path removed.

Coordination and signaling use the system trust store, never `tls_pin`.
They keep to HTTP/1.1: over HTTP/2 Go would go on using one connection after a network change had killed it, and coordination would recover only once TCP gave up on it.
The engine never asks a router for a port mapping (no UPnP, NAT-PMP or PCP) and sends no multicast or broadcast discovery; no config key turns either on.
It does send UDP probes to every endpoint the server's netmap lists for the API host, and a server lists its LAN addresses too.
When one of those is on the device's own network, iOS and tvOS treat the probe as local-network traffic and may ask for the local-network permission, or drop the probe if it was refused.
This has not been checked on a device.

## The gateway

- It listens on `127.0.0.1` only, on a port the system chooses.
- Every request must carry `Host: 127.0.0.1:<port>` and the session's 128-bit random token, as the first path segment or in the `X-Vdc-Token` header.
  Anything else is answered `403`.
  The Host check refuses DNS-rebinding pages and the token refuses other apps on the device.
  The token is the first path segment so that relative URLs in HLS manifests keep it.
- Ranges, request bodies and streamed responses pass through unbuffered.
- A request that cannot reach the API host is answered `421` with an `X-Vdc-Error` header naming the error code.
  `421` is the contract's "the path is not ready" (rule 9), so a transport failure reads the same to the app as the server's own `421`, which also passes through.
- A response that fails after its headers were sent is cut off: the connection closes before `Content-Length` is reached.
- A bodyless `GET` or `HEAD` that fails before any response is sent once more, if the path is still direct and less than half of `response_header_timeout_ms` has passed since the path was ready and the request was first sent to the server.
  Time spent waiting for a direct path isn't counted.
  With that limit turned off, it is not retried.

### How fast a dead path fails

Nothing in the gateway waits on a dead UDP path for long.

| Limit | Default | What it bounds |
| --- | --- | --- |
| `path_wait_ms` | 3000 | How long a request waits for a direct path before it is answered `421` (`path_not_ready`). A rebind drops the path for about a second, so this keeps a network change from turning into a `421`. |
| `path_loss_grace_ms` | 2000 | A request waiting on the API host ends (`path_lost`) once the path has been gone, and the wait has lasted, this long. |
| `response_header_timeout_ms` | 30000 | The wait for response headers on a live path (`upstream_header_timeout`). It is long because a server may hold a request while a transcode starts. |
| `body_stall_timeout_ms` | 30000 | One wait for the next body bytes on a live path (`upstream_stall`), so a stream that stops mid-body ends instead of blocking the player forever. |

The limits measure only time spent waiting on the API host.
The gateway reads the next block from the host only after the player has taken the last one, so a response the player is not reading, because it is paused or its cache is full, waits on nothing and is never cut for it, however long the pause and whatever the path does meanwhile.
When the player reads again, the limits apply to that read.

The engine drops the path 1.5 seconds after the peer's last pong.
With the defaults a dead peer therefore ends a stream within about 3.5 seconds, and the next request is answered `421` within 3 seconds.
Runs of the end-to-end test measured 3.1 to 3.5 seconds for the stream and 3.0 seconds for the request ([results](lucid-engine-build.md#silo-direct-engine-results)).
Below these sit the module's own QUIC limits: a 20 second handshake timeout, a 10 second idle timeout and a keep-alive every 3 seconds.

## Status

`vdc_status(handle)` returns one JSON object, schema 1.
Times are in milliseconds and `*_time_ms` members are Unix time, 0 until the first occurrence.
`time_to_first_ready_ms` and `time_to_direct_ms` are `-1` until the thing has happened; they are times at the top level of the status, not counters, so keep them out of any counter set.

| Member | Meaning |
| --- | --- |
| `schema`, `engine` | The schema version and what `vdc_version` returns. |
| `state`, `session`, `uptime_ms` | `running`, `stopped` or `gateway_closed`, the handle, and the session's age. |
| `ready` | `vdc_ready` succeeded and the path is still direct. |
| `time_to_first_ready_ms` | From `vdc_start` to the first successful `vdc_ready`. |
| `time_to_direct_ms` | The engine's own time from discovery to the first direct evidence. |
| `path`, `via` | The path class (`none`, `direct`, `relayed`) and how it was reached, as `vdc_path`. |
| `endpoint`, `endpoint_scope` | The peer's address and its kind: `loopback`, `link_local`, `private`, `cgnat` or `public`. Both are absent without a direct path. |
| `path_changes`, `path_since_ms` | Changes of path or via, and the time since the last one. |
| `reconnects`, `network_changes` | Times the direct path came back after being lost, and `vdc_network_changed` calls. |
| `local_port`, `static_network`, `port_mapping` | The engine's UDP port, the config's value, and always `false`. |
| `requests` | Gateway requests, the same number as `gateway.requests`. |
| `gateway.port`, `.listening` | The gateway's loopback port, and whether it still accepts connections. |
| `gateway.requests`, `.active`, `.bytes` | Requests, requests in flight, and response body bytes relayed. |
| `gateway.status_2xx`, `_3xx`, `_4xx`, `_421`, `_5xx` | Answers by status class. `status_4xx` leaves out the 421s. |
| `gateway.gateway_421`, `.upstream_421`, `.forbidden` | 421s the gateway made, 421s the server sent, and 403s. |
| `gateway.path_not_ready`, `.path_lost`, `.header_timeouts`, `.stall_timeouts`, `.timeouts` | Each limit's count, and their sum. |
| `gateway.transport_errors`, `.retries`, `.streams_aborted`, `.client_aborts` | Other transport failures, second attempts, responses cut off, and requests the player gave up. |
| `coordination.registration`, `.netmap` | `attempts`, `ok`, `failed`, `last_status`, `last_ok_time_ms`, `last_failed_time_ms`; see [Coordination counts](#coordination-counts). |
| `coordination.signal` | `opens`, `closes`, `failed`, `last_status`, `connected`. These are exact: the wrapper dials the stream itself. |
| `coordination.ticket_rejections`, `.ticket_updates` | 401 or 403 answers, and `vdc_set_ticket` calls. |
| `udp` | The engine's packet counters. |
| `panics_recovered` | Go panics the wrapper recovered. |
| `last_error` | The last error's redacted text, absent when there was none. |
| `error` | The same error as `{code, name, message, http_status, time_ms}`, or `null`. |
| `cause` | Why there is no path, as the members of `error` and the `op` that failed, or `null`; see [The cause of a missing path](#the-cause-of-a-missing-path). |
| `last_event_seq` | The newest event's sequence number. |

### A closed gateway

If the gateway stops listening while the session runs, as can happen when the system reclaims the sockets of a suspended app, the `base_url` is dead.
The session then reports `state` `gateway_closed`, `ready` false, `path` and `via` `none`, `gateway.listening` false and the error `gateway_closed`, records a `gateway_closed` event, and `vdc_ready` returns 0 at once.
Check the status when the app returns to the foreground, and on this state call `vdc_stop` and start again.
The system doesn't tell the engine that it reclaimed the listener, so `vdc_status`, `vdc_ready` and `vdc_network_changed` each open and close one loopback connection to the gateway, and a refused one reports it.
That connection is not counted as a request.
This is tested on a Mac with the kernel call that reclaims a process's sockets, not yet on a device.

### The cause of a missing path

`error` is the last error of any kind.
A `vdc_ready` that ran out of time sets it to `ready_timeout`, and a player request answered 421 sets it to `path_not_ready`, so either replaces the failure that led to it.
`cause` keeps that failure.
It is the last error of something a direct path depends on, with the operation that failed as `op`:

| `op` | Errors |
| --- | --- |
| `registration`, `netmap` | `coordination_timeout`, `coordination_unreachable`, `coordination_status`, `coordination_invalid`, `ticket_rejected`, `ticket_missing` |
| `signal` | `signal_failed`, `ticket_rejected`, `ticket_missing` |
| `gateway` | `gateway_closed` |

Only such a failure sets `cause`; no `vdc_ready` result and no gateway request does.
It is `null` again when the same operation next succeeds, which is a registration or netmap request or the signaling stream opening, and when `vdc_ready` succeeds.
A `ready_timeout` event carries the cause it had as `cause` (the name) and `cause_code`, and carries neither when the cause was `null`.
A `null` cause with no path means that coordination and signaling work as far as the engine knows, and that the path itself was not found.
Read `cause`, not `error`, to tell a coordination, signaling or ticket failure from a path that could not be made.

### Coordination counts

The wrapper uses shunpike's coordination client unchanged, and that client reports only its failures.
So `attempts` and `failed` are exact, and the rest is derived:

- `attempts` counts the requests the client started; it asks the wrapper for the ticket once per request.
- `failed` counts the failures the client reported, each with the HTTP status it named.
- `ok` and `last_ok_time_ms`: a request that ended with no failure reported for it is counted as a success, at the next request of its kind or 200 milliseconds after it ended.
- `last_status` after a failure is the HTTP status the client named, or 0 when there was no answer or the answer's body was refused.
  After a success it is 204 for a registration and 200 for a netmap, which is what the client accepts from a Silo server, not a status that was read.
- The `coordination_ok` event and the `elapsed_ms` of coordination events are derived the same way.

A 401 or 403 from registration, netmap or the signaling stream is always `ticket_rejected` (code 24) in the status's `error`, in a `ticket_rejected` event and in `coordination.ticket_rejections`.
A Silo server keeps an open signaling stream until the ticket expires, so registration and netmap are the timely signal.
The client does not pass on a `Retry-After` header, so no status or event carries one.

`via` is `direct_mapped_port` when the engine registered a router-mapped address of its own.
This build never maps a port and never carries data over a relay, so it reports `none` or `direct`.

## Events

`vdc_events(handle, since_seq)` returns `{"events": [...], "last_seq", "dropped", "capacity"}` from a ring of the last 200 events, oldest first.
Pass `last_seq` as `since_seq` next time; `dropped` counts events the ring no longer holds.
Handle 0 reads the process's own ring, which outlives sessions: starts, failed starts with the failed session's own events before them, stops and recovered panics.

Every event has `seq`, `time_ms` and `type`.
The other members appear when they apply: `session`, `code` and `error` (an error code and its name), `http_status`, `op`, `path`, `via`, `endpoint`, `elapsed_ms`, `bytes`, `detail` (redacted text of at most 240 bytes), and `cause` with `cause_code`.
`op` is always one token of at most 48 bytes: letters, digits, `_`, `-` and `.`.
Any other byte of an HTTP method or a log level is given as `_`.
A failure that repeats within two seconds of its last occurrence is one event with `count` and `last_time_ms`, and a failure that goes on makes a new event every 30 seconds, so a reader that polls by sequence number keeps seeing it and a server that is down cannot push the events that explain it out of the ring.

| Type | When |
| --- | --- |
| `start`, `start_failed`, `stop` | A session started, failed to start, or was stopped. |
| `ready`, `ready_timeout` | `vdc_ready` succeeded or ran out of time. A `ready_timeout` names the status's `cause` in `cause` and `cause_code` when there is one. |
| `path_change`, `endpoint_change` | The path class or via changed, or the peer's address did. |
| `coordination_ok` | The first success of `registration` or `netmap`, and the first after a failure. |
| `coordination_error` | A coordination request failed, with its `op`, code and HTTP status. |
| `signal_open`, `signal_close`, `signal_error` | The signaling stream opened, closed, or did not open. |
| `ticket_updated`, `ticket_rejected` | `vdc_set_ticket`, and a 401 or 403 from the server: enrol again. |
| `network_changed` | `vdc_network_changed`. |
| `gateway_421` | A request was answered 421; `code` says why, and `op` is the HTTP method or `upstream`. |
| `gateway_stream_aborted` | A response was cut off after its headers, with its `code` and `bytes`. |
| `gateway_forbidden`, `gateway_retry` | A request was answered 403, or sent a second time. |
| `gateway_closed` | The gateway stopped listening while the session ran. |
| `engine_log` | A warning or error the engine logged. |
| `panic_recovered` | A Go panic was recovered; `op` says where: the exported function's name, or `gateway`, `gateway_serve`, `gateway_watch`, `path_watch`, `coordination_watch` or `coordination_start`. |

## Error codes

The codes are `vdc_error_code` in the header.
Each has a stable name, given as `error` in events, `name` in the status's `error`, the `X-Vdc-Error` header of a gateway answer, and the first word of a `vdc_start` error message.

| Code | Name | Meaning |
| --- | --- | --- |
| 0 | `ok` | No error. |
| 1 | `invalid_config` | `vdc_start` refused the config. |
| 2 | `unknown_handle` | No such session. |
| 3 | `internal` | An unexpected failure. |
| 4 | `panic` | A Go panic was recovered. |
| 5 | `stopped` | The session was stopped meanwhile. |
| 10 | `engine_start` | The UDP engine did not start. |
| 11 | `gateway_listen` | No loopback port. |
| 12 | `gateway_closed` | The gateway stopped listening while the session ran: stop and start again. |
| 20 | `coordination_timeout` | No answer from the coordination service in time. |
| 21 | `coordination_unreachable` | DNS, TCP or TLS failed. |
| 22 | `coordination_status` | An unexpected HTTP status, in `http_status`. |
| 23 | `coordination_invalid` | An answer the engine refused. |
| 24 | `ticket_rejected` | 401 or 403: enrol again and call `vdc_set_ticket`. |
| 25 | `ticket_missing` | No ticket is set. |
| 26 | `signal_failed` | The signaling stream did not open. |
| 30 | `ready_timeout` | `vdc_ready` ran out of time. |
| 31 | `path_not_ready` | No direct path within `path_wait_ms`. |
| 32 | `path_lost` | The direct path went away during a request. |
| 40 | `upstream_transport` | A QUIC or HTTP/3 failure. |
| 41 | `upstream_header_timeout` | No response headers in time. |
| 42 | `upstream_stall` | The response body stopped. |
| 50 | `client_forbidden` | Wrong Host or token (HTTP 403). |
| 51 | `client_aborted` | The player closed its connection. |

## Panics

A Go panic on the calling thread, inside any exported function, is recovered: the function returns its failure value and a `panic_recovered` event is recorded.
So is a panic in a goroutine the wrapper starts (the gateway, its request watches, the path watch and the coordination start).
A panic on a goroutine that the module or the Go runtime started cannot be recovered by anyone.
For that case the wrapper sets Go's traceback mode to `crash`, so the process raises `SIGABRT` and the system's crash report shows it, instead of exiting with status 2 and no report.

## Keeping up with Silo

The engine must use exactly the shunpike, quic-go fork and Tailscale fork versions the Silo server pins.
The Silo server publishes no releases, so its `go.mod` on `main` is the only record of what servers run.
The weekly [Silo direct upstream](../release/versioning.md) workflow compares it with `engine/pins.ini` and keeps an issue open while they differ.

Falling behind breaks nothing.
The contract for an app that uses the engine is to compare the server's `protocol_revision` with the revisions `vdc_version` reports and not use the direct path when they differ, so a server on a revision the engine doesn't speak plays over the regular path.
When the revision is unchanged, direct connections keep working on the older versions.

### Updating to a new shunpike

1. Set the `require` line for shunpike and the two `replace` lines in `engine/silodirect/go.mod` to the Silo server's versions, then run `go mod tidy` in `engine/silodirect` to update `go.sum`.
2. In the `[silodirect]` section of `engine/pins.ini`, set `shunpike`, `quic_go` and `tailscale` to the same versions and `go_mod_sha256` and `go_sum_sha256` to the SHA-256 of the two files.
3. Read shunpike's changes for renamed packages or APIs the wrapper uses, and fix the wrapper.
4. Run `python3 engine/lucid.py check-allowlist`, `fetch`, `test-silodirect` and `build-silodirect` (see the [build guide](lucid-engine-build.md#silo-direct-engine-vdc)).
   `publish_package.py` refuses a build whose linked modules differ from its licence table, and `build-silodirect` refuses an import that isn't recorded; update `GO_MODULES`, `THIRD_PARTY_NOTICES.md` and `engine/config/expected-vdc-imports.txt` when they name a change.
5. Merge, publish a lucid-engine release, and move the app's LucidEngine pin to it.
   The app needs no code change for a new protocol revision, because it reads the revisions from the engine.

## Tests

`lucid.py test-silodirect` runs everything on the build host ([build guide](lucid-engine-build.md#silo-direct-engine-vdc)):

- unit tests under the race detector for the token and Host checks, the path rewriting, ranges, streaming, the 421 mapping and its timing, the stall and path-loss limits, panic recovery, the status and event JSON against the header, the cause of a missing path, event `op` values being tokens, and redaction (no ticket, token, private key or URL path in anything the API returns);
- the module's real coordination client against a service that answers 401, 429 and 503, each of which must be classified, and a first registration it refuses;
- a player that stops reading for longer than the stall limit and then gets every byte, and a gateway closed underneath a session;
- an end-to-end test through the C API against a local stand-in for a Silo server, which is killed mid-stream.
