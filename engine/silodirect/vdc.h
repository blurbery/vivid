// vdc: Vivid's Silo direct-connection engine (the shunpike module) behind a
// small C API.
//
// Nothing here is linked into the app. The app embeds VDC.framework, loads it
// with dlopen() the first time the feature is used, and resolves these symbols
// with dlsym(). The Go runtime starts inside dlopen(), not at app launch, and
// cannot be unloaded afterwards (never dlclose it).
//
// The API only grows: functions, config keys, JSON members, event types and
// error codes are added, never removed, renamed or given another meaning.
// Ignore JSON members, event types and error codes you do not know.
// vdc_version() says what this build has.
//
// Strings returned as char* are malloc'd; release each with vdc_free().
// All calls are thread-safe. vdc_start, vdc_ready and vdc_stop block: call
// them off the main thread. A Go panic on the calling thread is recovered and
// comes back as the function's failure value, with a "panic_recovered" event.
//
// No function returns, stores or logs a ticket, the gateway token (other than
// in the vdc_start result), a private key, or a URL's path or query. Status
// and event texts are redacted before they are stored. They do carry IP
// addresses and ports: redact those before sending a report anywhere.
#ifndef VDC_H
#define VDC_H
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Error codes, as the "code" of an event and of the status's "error". Each
// has a stable name, given as "error" in events, "name" in the status, the
// X-Vdc-Error header of a gateway answer, and the first word of a vdc_start
// error message.
typedef enum vdc_error_code {
  VDC_OK = 0,                          // "ok"
  VDC_ERR_INVALID_CONFIG = 1,          // "invalid_config": vdc_start config refused
  VDC_ERR_UNKNOWN_HANDLE = 2,          // "unknown_handle"
  VDC_ERR_INTERNAL = 3,                // "internal": unexpected failure
  VDC_ERR_PANIC = 4,                   // "panic": a Go panic was recovered
  VDC_ERR_STOPPED = 5,                 // "stopped": the session was stopped meanwhile
  VDC_ERR_ENGINE_START = 10,           // "engine_start": the UDP engine did not start
  VDC_ERR_GATEWAY_LISTEN = 11,         // "gateway_listen": no loopback port
  VDC_ERR_GATEWAY_CLOSED = 12,         // "gateway_closed": the gateway stopped listening; stop and start again
  VDC_ERR_COORDINATION_TIMEOUT = 20,   // "coordination_timeout": no answer in time
  VDC_ERR_COORDINATION_UNREACHABLE = 21, // "coordination_unreachable": DNS, TCP or TLS failed
  VDC_ERR_COORDINATION_STATUS = 22,    // "coordination_status": unexpected HTTP status (http_status)
  VDC_ERR_COORDINATION_INVALID = 23,   // "coordination_invalid": answer the engine refused
  VDC_ERR_TICKET_REJECTED = 24,        // "ticket_rejected": 401 or 403; enrol again
  VDC_ERR_TICKET_MISSING = 25,         // "ticket_missing": no ticket set
  VDC_ERR_SIGNAL_FAILED = 26,          // "signal_failed": signaling stream did not open
  VDC_ERR_READY_TIMEOUT = 30,          // "ready_timeout": vdc_ready ran out of time
  VDC_ERR_PATH_NOT_READY = 31,         // "path_not_ready": no direct path within path_wait_ms
  VDC_ERR_PATH_LOST = 32,              // "path_lost": the direct path went away mid-request
  VDC_ERR_UPSTREAM_TRANSPORT = 40,     // "upstream_transport": QUIC or HTTP/3 failure
  VDC_ERR_UPSTREAM_HEADER_TIMEOUT = 41, // "upstream_header_timeout": no response headers in time
  VDC_ERR_UPSTREAM_STALL = 42,         // "upstream_stall": response body stopped
  VDC_ERR_CLIENT_FORBIDDEN = 50,       // "client_forbidden": wrong Host or token (HTTP 403)
  VDC_ERR_CLIENT_ABORTED = 51          // "client_aborted": the player closed its connection
} vdc_error_code;

// vdc_start starts one engine, its coordination client and a loopback HTTP/1.1
// gateway. config_json (unknown keys are ignored):
//   {
//     "coordination_url": "https://example.com/silo/api/v2/direct-connections",
//                                         // absolute https, already resolved (contract rule 3)
//     "ticket": "...",                    // Silo-Signaling-Ticket value
//     "private_key": "<base64, 32 bytes>",// node private key, made and stored by the app
//     "api_node_key": "nodekey:<64 hex>", // API host's node key
//     "tls_pin": "<base64 SPKI SHA-256>", // pin of the direct listener
//     "stun_servers": ["host:port"],
//     "upstream_host": "example.com",     // optional; authority sent over the direct path: a host
//                                         // name or IP address with an optional port, nothing else
//     "base_path": "/silo",               // optional; saved base URL path, removed if a request still carries it
//     "ack_decimation": true,
//     "receive_window_mib": 128,          // 0 keeps the module default; 0 or 4 to 128, else invalid_config
//     "start_timeout_ms": 15000,          // optional; first registration + netmap
//     "static_network": false,            // optional; true = no interface monitor: the app
//                                         // calls vdc_network_changed (from NWPathMonitor)
//     "debug_log": false,                 // optional; redacted engine log to stderr
//     // Gateway limits, optional. 0 or absent keeps the default; a negative value turns the limit off.
//     // Any millisecond limit here or above may be at most 86400000 (a day), else invalid_config.
//     "path_wait_ms": 3000,               // how long a request waits for a direct path before 421
//     "path_loss_grace_ms": 2000,         // a request waiting on the API host ends once the path
//                                         // has been gone, and the wait has lasted, this long
//     "response_header_timeout_ms": 30000,// wait for response headers on a live path
//     "body_stall_timeout_ms": 30000      // one wait for the next body bytes on a live path
//   }
// Coordination and signaling use the system trust store. The engine never
// asks a router for a port mapping (no UPnP, NAT-PMP or PCP) and sends no
// multicast or broadcast discovery. It does send UDP probes to every endpoint
// the server's netmap lists for the API host, and a server lists its LAN
// addresses too; when one of those is on the device's own network the system
// treats the probe as local-network traffic, and may ask for the
// local-network permission or drop the probe. Not checked on a device.
// On success returns a handle > 0 and *out is
//   {"port":49152,"token":"<32 hex>","base_url":"http://127.0.0.1:49152/<32 hex>","node_key":"nodekey:..."}
// On failure returns 0 and *out is a redacted message that starts with the
// error code's name, such as "coordination_timeout: ...". Do not parse that
// text: call vdc_last_start_error, which gives every failed start as JSON,
// and vdc_events(0, ...), whose ring holds the failed session's own events.
//
// The gateway listens on 127.0.0.1 only, on a port the system chose. A request
// must carry Host "127.0.0.1:<port>" and the token, as the first path segment
// (so relative URLs in HLS manifests keep it) or in the X-Vdc-Token header;
// anything else is answered 403. A request that cannot reach the API host is
// answered 421 with an X-Vdc-Error header naming the error code; a response
// already under way is cut off instead. A dead peer fails a request within
// about 3.5 s with the default limits: the engine drops the path 1.5 s after
// the last pong, then path_loss_grace_ms applies. The limits measure only
// time spent waiting on the API host: a response the player is not reading
// (paused, or its cache is full) waits on nothing and is never cut for it.
int64_t vdc_start(const char *config_json, char **out);

// vdc_last_start_error returns the most recent failed vdc_start of the process
// as {"code":20,"name":"coordination_timeout","message":"...","http_status":0,"time_ms":...},
// or "null" when none has failed. Every failure of vdc_start sets it, a
// refused config and a recovered panic included. "code" is a vdc_error_code,
// "name" its name, and "http_status" (absent when 0) the status of the
// coordination answer that caused it: a "ticket_rejected" start carries 401.
char *vdc_last_start_error(void);

// vdc_set_ticket replaces the ticket after a renewal. Returns 1, or 0 for an
// unknown handle or a NULL ticket.
int32_t vdc_set_ticket(int64_t handle, const char *ticket);

// vdc_ready waits up to timeout_ms for direct evidence in both directions with
// the API host. Returns 1 when ready, 0 otherwise, and 0 at once when the
// gateway has closed. A call that runs out of time becomes the status's
// "error" (ready_timeout) and a "ready_timeout" event; why there was no path
// is the status's "cause", which that event names.
int32_t vdc_ready(int64_t handle, int32_t timeout_ms);

// vdc_path returns how the API host is reached now: "none", "direct",
// "direct_mapped_port" or "relayed"; "" for an unknown handle. They are the
// contract's path labels (rule 7). This build never maps a port and never
// carries data over a relay, so it reports "none" or "direct". It is "none"
// once the gateway has closed, whatever the engine's own path.
char *vdc_path(int64_t handle);

// vdc_status, vdc_ready and vdc_network_changed also check that the gateway
// still listens (gateway_closed); vdc_path and vdc_events do not.
//
// vdc_status returns the session's status as JSON (schema 1; times in
// milliseconds, *_time_ms as Unix time). Two members, time_to_first_ready_ms
// and time_to_direct_ms, are -1 until the thing has happened; they are times,
// not counters, and sit at the top level for that reason. A *_time_ms member
// is 0 until its first occurrence.
//   {
//     "schema": 1,
//     "engine": { ...as vdc_version... },
//     "state": "running",                 // or "stopped", or "gateway_closed" when the gateway stopped
//                                         // listening (the system can reclaim a suspended app's
//                                         // sockets); base_url is dead, ready is false, path and
//                                         // via are "none". Call vdc_stop, then vdc_start.
//     "session": 1,                       // the handle
//     "uptime_ms": 0,
//     "ready": false,                     // vdc_ready succeeded and the path is still direct
//     "time_to_first_ready_ms": -1,       // from vdc_start to the first successful vdc_ready
//     "time_to_direct_ms": -1,            // the engine's own time to the first direct evidence
//     "path": "direct",                   // the path class: "none", "direct" or "relayed"
//     "via": "direct",                    // how it was reached, as vdc_path
//     "endpoint": "203.0.113.7:41641",    // the peer's address; absent without a direct path
//     "endpoint_scope": "public",         // "loopback", "link_local", "private", "cgnat" or "public"; absent likewise
//     "path_changes": 0,                  // changes of path or via
//     "path_since_ms": 0,                 // time since the last change
//     "reconnects": 0,                    // times the direct path came back after being lost
//     "network_changes": 0,               // vdc_network_changed calls
//     "local_port": 0,                    // the engine's UDP port
//     "static_network": true,
//     "port_mapping": false,              // always false
//     "requests": 0,                      // gateway requests, as gateway.requests
//     "gateway": {
//       "port": 0, "listening": true, "requests": 0, "active": 0,
//       "bytes": 0,                       // response body bytes relayed to the player
//       "status_2xx": 0, "status_3xx": 0,
//       "status_4xx": 0,                  // without the 421s
//       "status_421": 0, "status_5xx": 0,
//       "gateway_421": 0,                 // 421s the gateway made: a transport failure
//       "upstream_421": 0,                // 421s the server sent
//       "forbidden": 0,                   // 403: wrong Host or token
//       "path_not_ready": 0, "path_lost": 0, "header_timeouts": 0, "stall_timeouts": 0,
//       "timeouts": 0,                    // the sum of those four
//       "transport_errors": 0,
//       "retries": 0,                     // bodyless GET or HEAD sent a second time
//       "streams_aborted": 0,             // responses cut off after their headers
//       "client_aborts": 0                // requests the player gave up
//     },
//     "coordination": {                   // see "Coordination counts" below
//       "registration": {"attempts":0,"ok":0,"failed":0,"last_status":0,"last_ok_time_ms":0,"last_failed_time_ms":0},
//       "netmap":       {"attempts":0,"ok":0,"failed":0,"last_status":0,"last_ok_time_ms":0,"last_failed_time_ms":0},
//       "signal": {"opens":0,"closes":0,"failed":0,"last_status":0,"connected":false},
//       "ticket_rejections": 0,           // 401 or 403 from any of the three
//       "ticket_updates": 0               // vdc_set_ticket calls
//     },
//     "udp": {"udp4_packets":0,"udp6_packets":0,"relayed_packets":0,"send_datagrams":0},
//     "panics_recovered": 0,
//     "last_error": "path_lost: ...",     // the last error's redacted text; absent when there was none
//     "error": null,                      // the same error with its code, or null:
//                                         // {"code":32,"name":"path_lost","message":"...","http_status":0,"time_ms":0}
//     "cause": null,                      // why there is no path, or null: see "Cause" below
//     "last_event_seq": 0
//   }
// Cause. "error" is the last error of any kind, so a vdc_ready that ran out
// of time (ready_timeout) or a player request answered 421 (path_not_ready)
// replaces the failure that led to it. "cause" keeps that failure: the last
// error of something a direct path depends on, which is one of
//   coordination_timeout, coordination_unreachable, coordination_status,
//   coordination_invalid, ticket_rejected, ticket_missing    op "registration" or "netmap"
//   signal_failed, ticket_rejected, ticket_missing           op "signal"
//   gateway_closed                                           op "gateway"
// as {"code":24,"name":"ticket_rejected","message":"...","http_status":401,"time_ms":0,"op":"netmap"},
// the members of "error" and the operation that failed. Only such a failure
// sets it; no vdc_ready result and no gateway request does. It is null again
// when the same operation next succeeds (a registration or netmap request, or
// the signaling stream opening) and when vdc_ready succeeds. A null cause
// with no path means that coordination and signaling work as far as the
// engine knows and the path itself was not found.
// Coordination counts. The module's coordination client reports only its
// failures, so "attempts" and "failed" are exact and the rest is derived:
//   attempts             requests the client started (it asks for the ticket once per request)
//   failed               failures the client reported, each with the HTTP status it named
//   ok, last_ok_time_ms  a request that ended with no failure reported for it is counted
//                        as a success, at the next request of its kind or 200 ms after it ended
//   last_status          after a failure, the HTTP status the client named, or 0 when there was
//                        no answer or the answer's body was refused; after a success, 204 for a
//                        registration and 200 for a netmap, which is what the client accepts
//                        from a Silo server, not a status that was read
// The "coordination_ok" event and the "elapsed_ms" of coordination events are
// derived the same way; elapsed_ms is the time the client's request took.
// The signal counts are exact. For an unknown handle the result is "{}".
// Handle 0 gives the process's status:
//   {"schema":1,"engine":{...},"sessions":0,"last_start_error":null,"last_event_seq":0}
char *vdc_status(int64_t handle);

// vdc_events returns the session's events after sequence number since_seq (0
// for all), oldest first, from a ring of the last 200:
//   {"events":[{"seq":1,"time_ms":1765250000000,"type":"start", ...}],
//    "last_seq":1,      // pass as since_seq next time
//    "dropped":0,       // events after since_seq that the ring no longer holds
//    "capacity":200}
// Handle 0 reads the process's own ring instead, which outlives sessions: it
// holds "start", "start_failed" (after the failed session's own events),
// "stop" and "panic_recovered". Sequence numbers belong to one ring.
//
// Every event has "seq", "time_ms" (Unix time) and "type". The other members
// appear when they apply: "session", "code" and "error" (a vdc_error_code and
// its name), "http_status", "op", "path", "via", "endpoint", "elapsed_ms",
// "bytes", "detail" (redacted text, at most 240 bytes), "cause" with
// "cause_code", and "count" with "last_time_ms" when the same event repeated
// within two seconds of the last time; a failure that keeps repeating starts a
// new event every 30 seconds. "op" is always one token of at most 48 bytes: letters,
// digits, "_", "-" and "."; any other byte of an HTTP method or a log level
// is given as "_".
//
//   type                     meaning (members)
//   start                    session started (elapsed_ms, detail)
//   start_failed             vdc_start failed (code, http_status, elapsed_ms, detail)
//   stop                     vdc_stop (elapsed_ms = session lifetime, bytes, detail)
//   ready                    vdc_ready succeeded (path, endpoint, elapsed_ms)
//   ready_timeout            vdc_ready failed (code, elapsed_ms; cause and cause_code = the name and
//                            code of the status's "cause" at that moment, absent when it is null)
//   path_change              path class or via changed (path, via, endpoint, elapsed_ms since start)
//   endpoint_change          the peer's address changed (path, via, endpoint)
//   coordination_ok          first success of op "registration" or "netmap", and the first after a failure
//   coordination_error       a coordination request failed (op, code, http_status, elapsed_ms, detail)
//   signal_open              signaling stream opened (elapsed_ms)
//   signal_close             signaling stream closed (elapsed_ms = how long it was open)
//   signal_error             signaling stream did not open (code, http_status, detail)
//   ticket_updated           vdc_set_ticket
//   ticket_rejected          the server refused the ticket (op, http_status): enrol again
//   network_changed          vdc_network_changed
//   gateway_421              a request was answered 421 (code = why, op = HTTP method or "upstream")
//   gateway_stream_aborted   a response was cut off after its headers (code, bytes, detail)
//   gateway_forbidden        a request was answered 403 (detail)
//   gateway_retry            a request was sent a second time (detail)
//   gateway_closed           the gateway stopped listening while the session ran (code, detail)
//   engine_log               a warning or error the engine logged (op = level, detail)
//   panic_recovered          a Go panic was recovered (op = where: the exported function's name, or
//                            "gateway", "gateway_serve", "gateway_watch", "path_watch",
//                            "coordination_watch" or "coordination_start"; detail)
char *vdc_events(int64_t handle, uint64_t since_seq);

// vdc_network_changed tells the engine the device's network changed (Wi-Fi to
// cellular, foregrounding): it closes idle connections, rebinds its UDP
// sockets and probes again.
void vdc_network_changed(int64_t handle);

// vdc_stop closes the gateway, the coordination client and the engine, and
// releases the UDP sockets. The handle is invalid afterwards.
void vdc_stop(int64_t handle);

// vdc_public_key derives the node key to enrol with ("nodekey:<64 hex>") from
// a 32-byte private key. Returns NULL when private_key is NULL.
char *vdc_public_key(const uint8_t *private_key);

// vdc_version returns what this build is and speaks, as JSON:
//   {"vdc":"1.0.0","api":1,"status_schema":1,"protocol_revisions":["1"],
//    "shunpike":"v0.2.1","quic_go":"v0.66.0-shunpike.1","tailscale":"v1.106.1-shunpike.1",
//    "go":"go1.27.4","build":"release"}
// Use direct only when the server's protocol_revision equals one entry of
// protocol_revisions exactly (contract: Protocol Revision). "api" counts
// additions to this header.
char *vdc_version(void);

void vdc_free(char *s);

#ifdef __cplusplus
}
#endif
#endif
