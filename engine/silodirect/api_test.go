package main

import (
	"context"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/darthShadow/shunpike/coordination/protocol"
	"github.com/darthShadow/shunpike/engine"
	"github.com/darthShadow/shunpike/engine/peerhttp3"
)

func TestErrorCodesMatchHeader(t *testing.T) {
	header, err := os.ReadFile("vdc.h")
	if err != nil {
		t.Fatal(err)
	}
	line := regexp.MustCompile(`(?m)^\s*VDC_(?:ERR_)?([A-Z_]+) = (\d+),?\s*// "([a-z_]+)"`)
	inHeader := map[errCode]string{}
	for _, m := range line.FindAllStringSubmatch(string(header), -1) {
		n, _ := strconv.Atoi(m[2])
		if _, twice := inHeader[errCode(n)]; twice {
			t.Errorf("vdc.h gives code %d twice", n)
		}
		inHeader[errCode(n)] = m[3]
		if want := strings.ToLower(m[1]); want != m[3] {
			t.Errorf("vdc.h names code %d VDC_..._%s but %q", n, m[1], m[3])
		}
	}
	if len(inHeader) != len(codeNames) {
		t.Errorf("vdc.h has %d codes, errors.go %d", len(inHeader), len(codeNames))
	}
	for code, name := range codeNames {
		if inHeader[code] != name {
			t.Errorf("code %d is %q in errors.go and %q in vdc.h", code, name, inHeader[code])
		}
	}
	// Every event type is documented too.
	for _, typ := range []string{evStart, evStartFailed, evStop, evReady, evReadyTimeout, evPathChange, evEndpointChange, evCoordinationOK,
		evCoordinationErr, evSignalOpen, evSignalClose, evSignalError, evTicketUpdated, evTicketRejected, evNetworkChanged, evGateway421,
		evGatewayAborted, evGatewayForbidden, evGatewayRetry, evGatewayClosed, evEngineLog, evPanic} {
		if !regexp.MustCompile(`(?m)^//   ` + typ + `\s`).Match(header) {
			t.Errorf("vdc.h does not document event type %q", typ)
		}
	}
}

func TestVersionListsProtocolRevisions(t *testing.T) {
	var v map[string]any
	if err := json.Unmarshal([]byte(apiVersion()), &v); err != nil {
		t.Fatal(err)
	}
	revisions, _ := v["protocol_revisions"].([]any)
	if len(revisions) != 1 || revisions[0] != protocol.Revision || protocol.Revision != "1" {
		t.Errorf("protocol_revisions %v, module revision %q", v["protocol_revisions"], protocol.Revision)
	}
	for _, key := range []string{"vdc", "api", "status_schema", "shunpike", "quic_go", "tailscale", "go", "build"} {
		if _, ok := v[key]; !ok {
			t.Errorf("version has no %q: %s", key, apiVersion())
		}
	}
	if v["build"] != buildKind || v["vdc"] != wrapperVersion {
		t.Errorf("version %s", apiVersion())
	}
}

func TestEngineNeverMapsPorts(t *testing.T) {
	var c config
	// No key turns port mapping on, whatever a config says.
	if err := json.Unmarshal([]byte(`{"port_mapping":true,"PortMapping":true,"static_network":true,"stun_servers":["stun.invalid:3478"]}`), &c); err != nil {
		t.Fatal(err)
	}
	ec := engineConfig(c, engine.NodePrivate{}, nil, nil)
	if ec.PortMapping {
		t.Fatal("PortMapping is on")
	}
	if !ec.StaticNetwork || len(ec.STUNServers) != 1 || ec.RelayedDataAllowed != nil || ec.Port != 0 {
		t.Errorf("engine config %+v", ec)
	}
	f := newFixture(t, http.NotFoundHandler(), nil, nil)
	if st := f.status(); st["port_mapping"] != false || st["static_network"] != true {
		t.Errorf("status port_mapping %v static_network %v", st["port_mapping"], st["static_network"])
	}
}

func TestStartRefusesBadConfig(t *testing.T) {
	never := func(context.Context, *session, config, protocol.NodeKey, peerhttp3.Policy) (backend, error) {
		t.Error("a refused config reached the engine")
		return backend{}, errors.New("unreachable")
	}
	bad := map[string]map[string]any{
		"plain http coordination":    {"coordination_url": "http" + "://coordination.invalid/x"},
		"relative coordination":      {"coordination_url": "/api/v2/direct-connections"},
		"coordination with query":    {"coordination_url": "https" + "://coordination.invalid/x?token=1"},
		"coordination with user":     {"coordination_url": "https" + "://user@coordination.invalid/x"},
		"short private key":          {"private_key": "c2hvcnQ="},
		"bad api key":                {"api_node_key": "nodekey:zz"},
		"zero api key":               {"api_node_key": "nodekey:" + strings.Repeat("00", 32)},
		"bad pin":                    {"tls_pin": "bm90IGEgcGlu"},
		"huge window":                {"receive_window_mib": 4096},
		"window that wraps":          {"receive_window_mib": 17592186044544},
		"negative window":            {"receive_window_mib": -1},
		"stall limit that wraps":     {"body_stall_timeout_ms": 9223372036855},
		"path wait past a day":       {"path_wait_ms": 86400001},
		"upstream host with path":    {"upstream_host": "media.invalid/x"},
		"upstream host with space":   {"upstream_host": "media.invalid evil"},
		"upstream host with newline": {"upstream_host": "media.invalid\r\nX-Injected: 1"},
		"upstream host with tab":     {"upstream_host": "media\t.invalid"},
		"upstream host with user":    {"upstream_host": "user@media.invalid"},
		"upstream host with NUL":     {"upstream_host": "media.invalid\x00"},
		"relative base path":         {"base_path": "silo"},
	}
	for name, over := range bad {
		c := baseConfig()
		for k, v := range over {
			c[k] = v
		}
		b, _ := json.Marshal(c)
		id, out := apiStart(string(b), never)
		if id != 0 || !strings.HasPrefix(out, "invalid_config: ") {
			t.Errorf("%s: handle %d, %q", name, id, out)
		}
		if strings.Contains(out, testTicket) || strings.Contains(out, testPrivateKey) {
			t.Errorf("%s: the message holds a secret: %q", name, out)
		}
	}
	// Broken JSON must not be quoted back: it holds the ticket and the key.
	id, out := apiStart(`{"ticket":"`+testTicket+`","private_key":"`+testPrivateKey+`",`, never)
	if id != 0 || out != "invalid_config: config is not valid JSON" {
		t.Errorf("broken JSON: %d %q", id, out)
	}
	var last lastError
	if err := json.Unmarshal([]byte(apiLastStartError()), &last); err != nil || last.Code != int(codeInvalidConfig) || last.Name != "invalid_config" {
		t.Errorf("last start error %s", apiLastStartError())
	}
}

func TestStartFailureKeepsItsEvents(t *testing.T) {
	before := lifecycle.lastSeq()
	b, _ := json.Marshal(baseConfig())
	id, out := apiStart(string(b), func(_ context.Context, s *session, _ config, _ protocol.NodeKey, _ peerhttp3.Policy) (backend, error) {
		// What a refused first registration looks like to the session.
		s.observeCoordination(coordObservation{Op: "registration", Status: 401, Err: errors.New("registration: HTTP 401"), Elapsed: time.Millisecond})
		return backend{}, &codedError{code: codeTicketRejected, status: 401, err: errors.New("registration: HTTP 401")}
	})
	if id != 0 || !strings.HasPrefix(out, "ticket_rejected: ") {
		t.Fatalf("handle %d, %q", id, out)
	}
	var page eventPage
	if err := json.Unmarshal([]byte(apiEvents(0, before)), &page); err != nil {
		t.Fatal(err)
	}
	var types []string
	for _, e := range page.Events {
		types = append(types, e.Type)
	}
	if got := strings.Join(types, " "); got != "ticket_rejected start_failed" {
		t.Fatalf("lifecycle events %q", got)
	}
	failed := page.Events[1]
	if failed.Code != int(codeTicketRejected) || failed.HTTPStatus != 401 || failed.Error != "ticket_rejected" {
		t.Errorf("start_failed event %+v", failed)
	}
	var global map[string]any
	_ = json.Unmarshal([]byte(apiStatus(0)), &global)
	last, _ := global["last_start_error"].(map[string]any)
	if last == nil || last["name"] != "ticket_rejected" || last["http_status"] != float64(401) {
		t.Errorf("process status %s", apiStatus(0))
	}
}

func TestPanicsAreRecovered(t *testing.T) {
	// In the upstream transport, on the gateway's own goroutine.
	f := newFixture(t, nil, roundTripFunc(func(r *http.Request) (*http.Response, error) {
		if strings.HasSuffix(r.URL.Path, "/panic") {
			panic("upstream panic with " + testTicket)
		}
		return &http.Response{StatusCode: 204, Header: http.Header{}, Body: http.NoBody, Request: r}, nil
	}), nil)
	if res, _, err := f.get(f.base+"/panic", nil); err == nil {
		t.Errorf("a panicking request was answered %d", res.StatusCode)
	}
	if res, _, err := f.get(f.base+"/fine", nil); err != nil || res.StatusCode != 204 {
		t.Fatalf("the gateway did not survive a panic: %v %v", res, err)
	}
	if st := f.status(); number(t, st, "panics_recovered") != 1 {
		t.Errorf("panics_recovered %v", st["panics_recovered"])
	}
	if !f.hasEvent(evPanic, codePanic) {
		t.Error("no panic_recovered event")
	}

	// At every exported boundary that reaches the engine.
	before := lifecycle.lastSeq()
	name := "Path"
	f.engine.panicOn.Store(&name)
	if got := apiStatus(f.id); got != "{}" {
		t.Errorf("vdc_status during a panic returned %s", got)
	}
	if got := apiPath(f.id); got != "" {
		t.Errorf("vdc_path during a panic returned %q", got)
	}
	f.engine.panicOn.Store(nil)
	var page eventPage
	_ = json.Unmarshal([]byte(apiEvents(0, before)), &page)
	where := map[string]bool{}
	for _, e := range page.Events {
		if e.Type == evPanic {
			where[e.Op] = true
		}
	}
	if !where["vdc_status"] || !where["vdc_path"] {
		t.Errorf("recovered panics recorded for %v", where)
	}
	if st := f.status(); st["state"] != "running" {
		t.Errorf("after the panics: %v", st["state"])
	}

	// In vdc_start itself.
	b, _ := json.Marshal(baseConfig())
	id, out := apiStart(string(b), func(context.Context, *session, config, protocol.NodeKey, peerhttp3.Policy) (backend, error) {
		panic("start panic")
	})
	if id != 0 || !strings.HasPrefix(out, "panic: ") {
		t.Errorf("vdc_start during a panic: %d %q", id, out)
	}
}

func TestPathWatchPanicIsRecovered(t *testing.T) {
	f := newFixture(t, http.NotFoundHandler(), nil, nil)
	name := "Path"
	f.engine.panicOn.Store(&name)
	select {
	case <-f.s.pathWatchDone: // the goroutine ended without taking the process down
	case <-time.After(3 * time.Second):
		t.Fatal("the path watch did not hit the panic")
	}
	f.engine.panicOn.Store(nil)
	if !f.hasEvent(evPanic, codePanic) {
		t.Error("no panic_recovered event from the path watch")
	}
	// The event says where, as one token, in the session's ring and the
	// process's.
	var page eventPage
	_ = json.Unmarshal([]byte(apiEvents(0, 0)), &page)
	for name, list := range map[string][]event{"session": f.events(), "process": page.Events} {
		found := false
		for _, e := range list {
			found = found || (e.Type == evPanic && e.Session == f.id && e.Op == "path_watch")
		}
		if !found {
			t.Errorf("no panic_recovered event with op path_watch in the %s ring", name)
		}
	}
}

// An event's "op" is one token, so a reader can take it as a name: the app
// refuses a value with a space, which is how the place of a recovered panic
// was once lost.
func TestEventOpsAreTokens(t *testing.T) {
	token := regexp.MustCompile(`^[A-Za-z0-9_.-]{1,48}$`)
	// Every literal the wrapper passes as an op or as the place of a panic.
	literal := regexp.MustCompile(`(?:Op:\s*|\bguard\(|\brecoverGoroutine\(|\brecovered\(|\bop[A-Z][A-Za-z]*\s*=\s*)"([^"]*)"`)
	files, _ := filepath.Glob("*.go")
	seen := 0
	for _, name := range files {
		if strings.HasSuffix(name, "_test.go") {
			continue
		}
		src, err := os.ReadFile(name)
		if err != nil {
			t.Fatal(err)
		}
		for _, m := range literal.FindAllStringSubmatch(string(src), -1) {
			seen++
			if !token.MatchString(m[1]) {
				t.Errorf("%s: op %q is not a token", name, m[1])
			}
		}
	}
	if seen < 12 {
		t.Errorf("found only %d op literals; the pattern no longer matches the source", seen)
	}
	// A value that comes from outside (an HTTP method, a log level) is made one.
	for in, want := range map[string]string{"GET": "GET", "path_watch": "path_watch", "gateway watch": "gateway_watch",
		"warn+4": "warn_4", "M-SEARCH": "M-SEARCH", "a\tb\nc": "a_b_c", "é": "_", "": "", strings.Repeat("x", 80): strings.Repeat("x", 48)} {
		if got := opToken(in); got != want {
			t.Errorf("opToken(%q) = %q, want %q", in, got, want)
		}
	}
	r := newRing()
	r.add(event{Type: evPanic, Op: "some place"})
	r.add(event{Type: evGateway421, Op: "BAD METHOD"})
	r.add(event{Type: evGateway421, Op: "BAD_METHOD"}) // the same op once cleaned: joins the last
	page := r.since(0)
	if len(page.Events) != 2 || page.Events[0].Op != "some_place" || page.Events[1].Op != "BAD_METHOD" || page.Events[1].Count != 2 {
		t.Errorf("events %+v", page.Events)
	}
}

// A timed-out vdc_ready becomes the status's "error", and a refused player
// request after it does too. Neither may hide why there is no path: that
// stays in "cause" until the thing that failed works again.
func TestReadyTimeoutKeepsItsCause(t *testing.T) {
	f := newFixture(t, http.HandlerFunc(echo), nil, map[string]any{"path_wait_ms": 50})
	s := f.s
	cause := func() map[string]any {
		c, _ := f.status()["cause"].(map[string]any)
		return c
	}
	readyTimeout := func() event {
		list := f.events()
		for i := len(list) - 1; i >= 0; i-- {
			if list[i].Type == evReadyTimeout {
				return list[i]
			}
		}
		t.Fatal("no ready_timeout event")
		return event{}
	}
	if apiReady(f.id, 1000) != 1 {
		t.Fatal("not ready")
	}
	if st := f.status(); st["cause"] != nil || st["error"] != nil {
		t.Fatalf("a healthy session has cause %v, error %v", st["cause"], st["error"])
	}
	if _, has := f.status()["cause"]; !has {
		t.Error("the status has no cause member when there is none; it must be null")
	}

	// No path and nothing else wrong: the timeout has no cause.
	f.engine.set(engine.PathNone)
	s.samplePath()
	if apiReady(f.id, 60) != 0 {
		t.Fatal("ready without a path")
	}
	if e := readyTimeout(); e.Cause != "" || e.CauseCode != 0 || cause() != nil {
		t.Errorf("a timeout with nothing else wrong: event %+v, cause %v", e, cause())
	}

	// The server refuses the ticket; then vdc_ready times out and the player
	// is answered 421.
	s.observeCoordination(coordObservation{Op: opNetmap, Status: 401, Err: errors.New("netmap: HTTP 401")})
	if apiReady(f.id, 60) != 0 {
		t.Fatal("ready without a path")
	}
	st := f.status()
	if e, _ := st["error"].(map[string]any); e["name"] != "ready_timeout" || e["code"] != float64(codeReadyTimeout) {
		t.Errorf("error after a timed-out vdc_ready: %v", st["error"])
	}
	want := map[string]any{"code": float64(codeTicketRejected), "name": "ticket_rejected", "http_status": float64(401), "op": "netmap"}
	c := cause()
	for k, v := range want {
		if c[k] != v {
			t.Errorf("cause %s = %v, want %v (cause %v)", k, c[k], v, c)
		}
	}
	if m, _ := c["message"].(string); !strings.HasPrefix(m, "ticket_rejected: ") || c["time_ms"].(float64) <= 0 {
		t.Errorf("cause %v", c)
	}
	if e := readyTimeout(); e.Cause != "ticket_rejected" || e.CauseCode != int(codeTicketRejected) || e.Error != "ready_timeout" || e.Code != int(codeReadyTimeout) {
		t.Errorf("ready_timeout event %+v", e)
	}
	if res, _, _ := f.get(f.base+"/a", nil); res == nil || res.StatusCode != 421 {
		t.Fatalf("request without a path: %v", res)
	}
	st = f.status()
	if e, _ := st["error"].(map[string]any); e["name"] != "path_not_ready" {
		t.Errorf("error after a 421: %v", st["error"])
	}
	if c := cause(); c["name"] != "ticket_rejected" {
		t.Errorf("a 421 replaced the cause: %v", c)
	}

	// Another operation failing replaces it; that one working again does not
	// clear a cause that is not its own, and its own working again does.
	s.observeCoordination(coordObservation{Op: opRegistration, Status: 0, Err: fmt.Errorf("registration: %w", context.DeadlineExceeded)})
	if c := cause(); c["name"] != "coordination_timeout" || c["op"] != "registration" || c["http_status"] != nil {
		t.Errorf("cause after a registration timeout: %v", c)
	}
	s.observeCoordination(coordObservation{Op: opNetmap, Status: 200})
	if c := cause(); c["op"] != "registration" {
		t.Errorf("a netmap success cleared the registration's cause: %v", c)
	}
	s.observeCoordination(coordObservation{Op: opRegistration, Status: 204})
	if c := cause(); c != nil {
		t.Errorf("cause after the registration worked again: %v", c)
	}

	// A ready path clears whatever was left.
	s.observeCoordination(coordObservation{Op: opNetmap, Status: 503, Err: errors.New("netmap: HTTP 503")})
	if c := cause(); c["name"] != "coordination_status" {
		t.Errorf("cause %v", c)
	}
	f.engine.set(engine.PathDirect)
	s.samplePath()
	if apiReady(f.id, 1000) != 1 {
		t.Fatal("not ready again")
	}
	if st := f.status(); st["cause"] != nil || st["error"] == nil {
		t.Errorf("after ready: cause %v, error %v (the error stays)", st["cause"], st["error"])
	}

	// A gateway that stops listening is a cause of its own.
	s.gatewayClosed(nil)
	if c := cause(); c["name"] != "gateway_closed" || c["op"] != "gateway" || c["code"] != float64(codeGatewayClosed) {
		t.Errorf("cause after the gateway closed: %v", c)
	}
}

// keys returns every key path of a JSON value, as in "gateway.requests".
func keys(v any, prefix string, out map[string]bool) {
	m, ok := v.(map[string]any)
	if !ok {
		return
	}
	for k, child := range m {
		out[prefix+k] = true
		keys(child, prefix+k+".", out)
	}
}

func TestStatusShape(t *testing.T) {
	f := newFixture(t, http.HandlerFunc(echo), nil, nil)
	if apiReady(f.id, 1000) != 1 {
		t.Fatal("not ready")
	}
	if _, _, err := f.get(f.base+"/a", nil); err != nil {
		t.Fatal(err)
	}
	st := f.status()
	got := map[string]bool{}
	keys(st, "", got)
	// Every member vdc.h documents, read from the header itself.
	header, _ := os.ReadFile("vdc.h")
	doc := string(header)
	doc = doc[strings.Index(doc, "// vdc_status returns"):strings.Index(doc, "char *vdc_status")]
	documented := map[string]bool{}
	for _, m := range regexp.MustCompile(`"([a-z0-9_]+)":`).FindAllStringSubmatch(doc, -1) {
		documented[m[1]] = true
	}
	for path := range got {
		if strings.HasPrefix(path, "engine.") || strings.HasPrefix(path, "error.") {
			continue
		}
		leaf := path[strings.LastIndexByte(path, '.')+1:]
		if !documented[leaf] {
			t.Errorf("status member %q is not documented in vdc.h", path)
		}
	}
	for name := range documented {
		found := false
		for path := range got {
			if path == name || strings.HasSuffix(path, "."+name) {
				found = true
			}
		}
		if !found && name != "code" && name != "name" && name != "message" && name != "http_status" && name != "time_ms" && name != "sessions" && name != "last_start_error" && name != "last_error" && name != "op" {
			t.Errorf("vdc.h documents %q, which the status lacks", name)
		}
	}
	want := map[string]any{"schema": float64(1), "state": "running", "session": float64(f.id), "ready": true, "reconnects": float64(0), "local_port": float64(41000)}
	for k, v := range want {
		if st[k] != v {
			t.Errorf("status %s = %v, want %v", k, st[k], v)
		}
	}
	if st["path"] != "direct" || st["via"] != "direct" || st["endpoint"] != "203.0.113.7:41641" || st["endpoint_scope"] != "public" {
		t.Errorf("path %v via %v endpoint %v scope %v", st["path"], st["via"], st["endpoint"], st["endpoint_scope"])
	}
	if number(t, st, "time_to_first_ready_ms") < 0 || number(t, st, "time_to_direct_ms") != 120 {
		t.Errorf("ready times %v %v", st["time_to_first_ready_ms"], st["time_to_direct_ms"])
	}
	if number(t, st, "udp", "udp4_packets") != 7 || number(t, st, "gateway", "requests") != 1 || number(t, st, "gateway", "port") != float64(f.s.port) {
		t.Errorf("status %v", st)
	}
	if _, has := st["last_error"]; has || st["error"] != nil {
		t.Errorf("last_error %v, error %v on a healthy session", st["last_error"], st["error"])
	}
	if st["requests"] != float64(1) {
		t.Errorf("requests %v", st["requests"])
	}
	for _, host := range []string{"media.invalid", "media.invalid:8443", "192.0.2.7:443", "[2001:db8::7]:443", "a"} {
		if !plainHost.MatchString(host) {
			t.Errorf("upstream_host %q refused", host)
		}
	}
	if apiPath(f.id) != "direct" || apiPath(f.id+1000) != "" || apiStatus(f.id+1000) != "{}" || apiEvents(f.id+1000, 0) != "{}" {
		t.Error("path, status or events for a handle")
	}
	// A router-mapped address of our own makes a direct path "direct_mapped_port".
	f.engine.mu.Lock()
	f.engine.endpoints = []engine.Endpoint{{Source: engine.SourceLocal}, {Source: engine.SourcePortMapped}}
	f.engine.mu.Unlock()
	if apiPath(f.id) != "direct_mapped_port" {
		t.Errorf("path %q with a mapped port", apiPath(f.id))
	}
	f.engine.set(engine.PathRelayed)
	if apiPath(f.id) != "relayed" {
		t.Errorf("path %q when relayed", apiPath(f.id))
	}
	f.engine.set(engine.PathNone)
	if st := f.status(); apiPath(f.id) != "none" || st["ready"] != false || st["path"] != "none" || st["endpoint"] != nil {
		t.Errorf("path %q, ready %v when lost", apiPath(f.id), st["ready"])
	}
	for addr, want := range map[string]string{"127.0.0.1:1": "loopback", "192.168.1.9:1": "private", "100.64.0.1:1": "cgnat", "169.254.1.1:1": "link_local",
		"[fd00::1]:1": "private", "[fe80::1]:1": "link_local", "8.8.8.8:1": "public", "[::ffff:10.0.0.1]:1": "private"} {
		if got := scope(mustAddr(addr)); got != want {
			t.Errorf("scope(%s) = %q, want %q", addr, got, want)
		}
	}
}

func TestEventsShapeAndOrder(t *testing.T) {
	f := newFixture(t, http.HandlerFunc(echo), nil, map[string]any{"path_wait_ms": 50})
	if apiReady(f.id, 1000) != 1 {
		t.Fatal("not ready")
	}
	apiNetworkChanged(f.id)
	if f.engine.rebinds.Load() != 1 {
		t.Error("vdc_network_changed did not rebind")
	}
	if apiSetTicket(f.id, testNextTicket) != 1 || apiSetTicket(f.id+1000, "x") != 0 {
		t.Error("vdc_set_ticket")
	}
	if h, _ := f.s.headers(context.Background()); h.Get(ticketHeader) != testNextTicket {
		t.Error("the new ticket is not sent")
	}
	f.engine.set(engine.PathNone)
	f.s.samplePath()
	if apiReady(f.id, 60) != 0 {
		t.Error("ready without a path")
	}
	if res, _, _ := f.get(f.base+"/a", nil); res == nil || res.StatusCode != 421 {
		t.Errorf("request without a path: %v", res)
	}
	var page eventPage
	raw := apiEvents(f.id, 0)
	if err := json.Unmarshal([]byte(raw), &page); err != nil {
		t.Fatal(err)
	}
	var types []string
	for i, e := range page.Events {
		types = append(types, e.Type)
		if e.Seq != uint64(i+1) || e.TimeMS < time.Now().Add(-time.Minute).UnixMilli() || e.Session != f.id {
			t.Errorf("event %d: %+v", i, e)
		}
	}
	want := "path_change start ready network_changed ticket_updated path_change ready_timeout gateway_421"
	if got := strings.Join(types, " "); got != want {
		t.Fatalf("events %q, want %q", got, want)
	}
	if page.LastSeq != uint64(len(types)) || page.Dropped != 0 || page.Capacity != eventCapacity {
		t.Errorf("page %+v", page)
	}
	first, lost := page.Events[0], page.Events[5]
	if first.Path != "direct" || first.Via != "direct" || first.Endpoint == "" || lost.Path != "none" || lost.Endpoint != "" {
		t.Errorf("path events %+v %+v", first, lost)
	}
	// Only the members vdc.h names appear.
	var loose struct {
		Events []map[string]any `json:"events"`
	}
	_ = json.Unmarshal([]byte(raw), &loose)
	header, _ := os.ReadFile("vdc.h")
	for _, e := range loose.Events {
		for k := range e {
			if !strings.Contains(string(header), `"`+k+`"`) {
				t.Errorf("event member %q is not documented in vdc.h", k)
			}
		}
	}
	// since_seq pages through them.
	_ = json.Unmarshal([]byte(apiEvents(f.id, 6)), &page)
	if len(page.Events) != 2 || page.Events[0].Seq != 7 {
		t.Errorf("events after 6: %+v", page.Events)
	}
	_ = json.Unmarshal([]byte(apiEvents(f.id, page.LastSeq)), &page)
	if len(page.Events) != 0 || page.Events == nil {
		t.Errorf("events after the last: %+v", page.Events)
	}
	// vdc_stop leaves a "stop" in the process's ring.
	before := lifecycle.lastSeq()
	apiStop(f.id)
	_ = json.Unmarshal([]byte(apiEvents(0, before)), &page)
	if len(page.Events) != 1 || page.Events[0].Type != evStop || page.Events[0].Session != f.id {
		t.Errorf("lifecycle after stop: %+v", page.Events)
	}
	if !f.engine.closed.Load() || lookup(f.id) != nil {
		t.Error("vdc_stop left the engine open or the handle valid")
	}
	apiStop(f.id) // a second stop is harmless
}

func TestRingIsBoundedAndCoalesces(t *testing.T) {
	r := newRing()
	now := time.Unix(1_765_000_000, 0)
	r.now = func() time.Time { return now }
	for i := 0; i < eventCapacity+50; i++ {
		now = now.Add(3 * time.Second) // too far apart to join
		r.add(event{Type: evPathChange, Detail: fmt.Sprint(i)})
	}
	page := r.since(0)
	if len(page.Events) != eventCapacity || page.Dropped != 50 || page.LastSeq != eventCapacity+50 || page.Events[0].Seq != 51 {
		t.Fatalf("%d events, dropped %d, last %d, first seq %d", len(page.Events), page.Dropped, page.LastSeq, page.Events[0].Seq)
	}
	if page := r.since(100); page.Dropped != 0 || len(page.Events) != 150 || page.Events[0].Seq != 101 {
		t.Errorf("since 100: %d events, dropped %d", len(page.Events), page.Dropped)
	}
	if page := r.since(10); page.Dropped != 40 {
		t.Errorf("since 10: dropped %d, want 40", page.Dropped)
	}
	if page := r.since(1 << 40); len(page.Events) != eventCapacity {
		t.Errorf("an unknown sequence number returned %d events, want all", len(page.Events))
	}
	// A burst of the same failure is one event with a count.
	last := r.lastSeq()
	for i := 0; i < 500; i++ {
		now = now.Add(10 * time.Millisecond)
		r.add(event{Type: evGateway421, Code: int(codePathNotReady), HTTPStatus: 421})
	}
	burst := r.since(last).Events
	if len(burst) != 1 || burst[0].Count != 500 || burst[0].LastTimeMS != now.UnixMilli() {
		t.Fatalf("burst became %d events: %+v", len(burst), burst)
	}
	// Another code, or a state change, is its own event.
	r.add(event{Type: evGateway421, Code: int(codePathLost), HTTPStatus: 421})
	r.add(event{Type: evPathChange})
	r.add(event{Type: evPathChange})
	if got := len(r.since(last).Events); got != 4 {
		t.Errorf("%d events after the burst, want 4", got)
	}
	// Two failures taking turns, as coordination and signaling do when a
	// server is down, stay two events.
	last = r.lastSeq()
	for i := 0; i < 20; i++ {
		now = now.Add(400 * time.Millisecond)
		r.add(event{Type: evSignalError, Code: int(codeSignalFailed), Op: "signal"})
		r.add(event{Type: evCoordinationErr, Code: int(codeCoordinationUnreachable), Op: "netmap"})
	}
	if turns := r.since(last).Events; len(turns) != 2 || turns[0].Count != 20 || turns[1].Count != 20 {
		t.Errorf("alternating failures became %d events: %+v", len(turns), turns)
	}
	// A failure that goes on makes a new event every coalesceRun, so a reader
	// polling by sequence number keeps seeing it.
	last = r.lastSeq()
	for i := 0; i < 100; i++ {
		now = now.Add(time.Second)
		r.add(event{Type: evSignalError, Code: int(codeSignalFailed), Op: "signal"})
	}
	if runs := len(r.since(last).Events); runs < 3 || runs > 5 {
		t.Errorf("100 s of one failure became %d events, want one per %s", runs, coalesceRun)
	}
}

func mustAddr(s string) (a netipAddrPort) { return parseAddrPort(s) }

func TestCoordinationOutcomesAreCounted(t *testing.T) {
	f := newFixture(t, http.NotFoundHandler(), nil, nil)
	s := f.s
	ok := func(op string, status int) {
		s.observeCoordination(coordObservation{Op: op, Status: status, Elapsed: 20 * time.Millisecond})
	}
	bad := func(op string, status int, err error) {
		s.observeCoordination(coordObservation{Op: op, Status: status, Err: err, Elapsed: 20 * time.Millisecond})
	}
	ok("registration", 204)
	ok("netmap", 200)
	for i := 0; i < 5; i++ {
		ok("netmap", 200) // a healthy session: counted, not listed
	}
	bad("netmap", 503, errors.New("netmap: HTTP 503"))
	bad("netmap", 0, fmt.Errorf("netmap: %w", context.DeadlineExceeded))
	bad("registration", 0, fmt.Errorf("registration: Post %q: dial tcp: lookup failed", "https"+"://coordination.invalid/silo/api/v2/direct-connections/registration"))
	bad("registration", 0, fmt.Errorf("request headers: %w", engine.ErrNoCredential))
	bad("netmap", 200, fmt.Errorf("netmap: %w", protocol.ErrInvalid))
	bad("netmap", 401, errors.New("netmap: HTTP 401"))
	bad("registration", 403, errors.New("registration: HTTP 403"))
	ok("netmap", 200) // recovered

	st := f.status()
	c := st["coordination"].(map[string]any)
	reg, nm := c["registration"].(map[string]any), c["netmap"].(map[string]any)
	if reg["ok"] != float64(1) || reg["failed"] != float64(3) || reg["last_status"] != float64(403) {
		t.Errorf("registration %v", reg)
	}
	if nm["ok"] != float64(7) || nm["failed"] != float64(4) || nm["last_status"] != float64(200) || nm["last_ok_time_ms"].(float64) < nm["last_failed_time_ms"].(float64) {
		t.Errorf("netmap %v", nm)
	}
	if c["ticket_rejections"] != float64(2) {
		t.Errorf("ticket_rejections %v", c["ticket_rejections"])
	}
	var got []string
	for _, e := range f.events() {
		if strings.HasPrefix(e.Type, "coordination_") || e.Type == evTicketRejected {
			got = append(got, fmt.Sprintf("%s/%s/%s/%d", e.Type, e.Op, e.Error, e.HTTPStatus))
		}
	}
	want := []string{
		"coordination_ok/registration//204",
		"coordination_ok/netmap//200",
		"coordination_error/netmap/coordination_status/503",
		"coordination_error/netmap/coordination_timeout/0",
		"coordination_error/registration/coordination_unreachable/0",
		"coordination_error/registration/ticket_missing/0",
		"coordination_error/netmap/coordination_invalid/200",
		"ticket_rejected/netmap/ticket_rejected/401",
		"ticket_rejected/registration/ticket_rejected/403",
		"coordination_ok/netmap//200",
	}
	if strings.Join(got, "\n") != strings.Join(want, "\n") {
		t.Errorf("coordination events:\n%s\nwant:\n%s", strings.Join(got, "\n"), strings.Join(want, "\n"))
	}
	last := st["error"].(map[string]any)
	if last["name"] != "ticket_rejected" || last["http_status"] != float64(403) || st["last_error"] != last["message"] {
		t.Errorf("error %v, last_error %v", last, st["last_error"])
	}
}

// TestNothingLeaksASecret drives every failure that carries text from
// outside and then reads everything the C API can return.
func TestNothingLeaksASecret(t *testing.T) {
	before := lifecycle.lastSeq()
	leaky := fmt.Errorf("Get %q: ticket %s key %s", "https"+"://media.invalid/api/v2/stream/a?api_key="+testAccessKey+"&t="+testTicket, testTicket, testPrivateKey)
	f := newFixture(t, nil, roundTripFunc(func(r *http.Request) (*http.Response, error) {
		if strings.Contains(r.URL.Path, "panic") {
			panic(leaky)
		}
		return nil, leaky
	}), map[string]any{"path_wait_ms": 50})
	token := f.token
	private := []byte("0123456789abcdef0123456789abcdef")
	secrets := map[string]string{
		"the first ticket":      testTicket,
		"the renewed ticket":    testNextTicket,
		"the private key":       testPrivateKey,
		"the private key hex":   hex.EncodeToString(private),
		"the gateway token":     token,
		"a media access key":    testAccessKey,
		"a request path":        "/api/v2/stream/a",
		"the coordination path": "direct-connections",
	}
	apiSetTicket(f.id, testNextTicket)
	_, _, _ = f.get(f.base+"/api/v2/stream/a?api_key="+testAccessKey, nil)
	_, _, _ = f.get(f.base+"/panic", nil)
	_, _, _ = f.get(f.root+"/"+strings.Repeat("9", 32)+"/api/v2/stream/a", nil)
	f.s.observeCoordination(coordObservation{Op: "netmap", Err: fmt.Errorf("netmap: Get %q: remote error: tls: %s", "https"+"://coordination.invalid/silo/api/v2/direct-connections/netmap?version="+testTicket, testNextTicket)})
	engineLog{s: f.s}.Handle(context.Background(), warnRecord("magicsock: derp send failed", "ticket", testNextTicket, "url", "wss"+"://coordination.invalid/silo/api/v2/direct-connections/signal"))
	f.s.signalDialer(nil) // builds without dialling
	f.s.d.fail(&codedError{code: codeSignalFailed, status: 401, err: fmt.Errorf("signaling dial: failed to WebSocket dial %q with header %s: %s", "wss"+"://coordination.invalid/silo/api/v2/direct-connections/signal", ticketHeader, testNextTicket)})
	f.engine.set(engine.PathNone)
	f.s.samplePath()
	_, _, _ = f.get(f.base+"/api/v2/stream/a?api_key="+testAccessKey, nil)

	b, _ := json.Marshal(baseConfig())
	_, failedStart := apiStart(string(b), func(context.Context, *session, config, protocol.NodeKey, peerhttp3.Policy) (backend, error) {
		return backend{}, coded(codeCoordinationUnreachable, leaky)
	})
	_, panickedStart := apiStart(string(b), func(context.Context, *session, config, protocol.NodeKey, peerhttp3.Policy) (backend, error) {
		panic(leaky)
	})
	status := apiStatus(f.id)
	apiStop(f.id)
	outputs := map[string]string{
		"vdc_status":           status,
		"vdc_events":           eventsOf(f.s),
		"vdc_status(0)":        apiStatus(0),
		"vdc_events(0)":        apiEvents(0, before),
		"vdc_last_start_error": apiLastStartError(),
		"vdc_start failure":    failedStart,
		"vdc_start panic":      panickedStart,
		"vdc_version":          apiVersion(),
		"vdc_path":             apiPath(f.id),
	}
	names := make([]string, 0, len(outputs))
	for name := range outputs {
		names = append(names, name)
	}
	sort.Strings(names)
	for _, name := range names {
		for what, secret := range secrets {
			if strings.Contains(outputs[name], secret) {
				t.Errorf("%s contains %s:\n%s", name, what, outputs[name])
			}
		}
	}
	// The failures were recorded, with their hosts, so the check above looked
	// at real text.
	for _, wantText := range []string{"media.invalid", "coordination.invalid", redacted, "gateway_421", "panic_recovered", "engine_log", "gateway_forbidden"} {
		if !strings.Contains(outputs["vdc_events"], wantText) {
			t.Errorf("vdc_events lacks %q:\n%s", wantText, outputs["vdc_events"])
		}
	}
	if !strings.Contains(failedStart, "coordination_unreachable: ") || !strings.Contains(failedStart, "media.invalid") {
		t.Errorf("start failure message %q", failedStart)
	}
}

func eventsOf(s *session) string {
	b, _ := json.Marshal(s.d.events.since(0))
	return string(b)
}

func TestRedactor(t *testing.T) {
	r := &redactor{}
	r.add("token-0123456789abcdef")
	for i := 0; i < maxTickets+3; i++ {
		r.addTicket(fmt.Sprintf("ticket-number-%02d", i))
	}
	r.add("short") // too short to be a secret; must not blank ordinary text
	cases := map[string]string{
		"dial token-0123456789abcdef failed":                                    "dial [redacted] failed",
		"ticket-number-10 refused":                                              "[redacted] refused",
		`Get "` + "https" + `://h.invalid:8443/silo/api/v2/x?api_key=abc": EOF`: `Get "` + "https" + `://h.invalid:8443/...": EOF`,
		"wss" + "://user:pw@h.invalid/signal closed":                            "wss" + "://h.invalid/... closed",
		"https" + "://h.invalid/ is fine":                                       "https" + "://h.invalid/ is fine",
		`GET "/api/v2/stream/a?api_key=abc&x=1" failed`:                         `GET "/api/v2/stream/a?..." failed`,
		"pin 47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU= mismatch":             "pin [redacted] mismatch",
		"nodekey:" + strings.Repeat("ab", 32) + " expired":                      "nodekey:[redacted] expired",
		"a short line\nwith  a\tbreak":                                          "a short line with a break",
		"read udp 192.168.1.20:41641->203.0.113.7:41641: i/o timeout":           "read udp 192.168.1.20:41641->203.0.113.7:41641: i/o timeout",
	}
	for in, want := range cases {
		if got := r.clean(in); got != want {
			t.Errorf("clean(%q)\n got %q\nwant %q", in, got, want)
		}
	}
	if got := r.clean("ticket-number-00 is old"); got != "ticket-number-00 is old" {
		// Only the newest tickets are remembered; an old one this short is
		// not caught by the pattern either. Real tickets are far longer.
		t.Logf("oldest ticket: %q", got)
	}
	long := r.clean(strings.Repeat("word ", 200))
	if len(long) > maxDetail || !strings.HasSuffix(long, "...") {
		t.Errorf("a long text was kept at %d bytes", len(long))
	}
	if got := r.scrub(strings.Repeat("word ", 200), 0); len(got) != 999 {
		t.Errorf("scrub without a limit cut the text to %d bytes", len(got))
	}
	var none *redactor
	if got := none.clean("https" + "://h.invalid/a/b"); got != "https"+"://h.invalid/..." {
		t.Errorf("a nil redactor returned %q", got)
	}
}

func TestCopiedEventsKeepTheirOwnTimes(t *testing.T) {
	now := time.Unix(1_765_000_000, 0)
	session := newRing()
	session.now = func() time.Time { return now }
	for i := 0; i < 3; i++ {
		now = now.Add(10 * time.Millisecond)
		session.add(event{Type: evCoordinationErr, Code: int(codeTicketRejected), HTTPStatus: 401, Op: "registration"})
	}
	src := session.since(0).Events
	if len(src) != 1 || src[0].Count != 3 {
		t.Fatalf("session ring: %+v", src)
	}
	process := newRing()
	process.now = func() time.Time { return now.Add(15 * time.Second) } // the start gave up later
	process.add(event{Type: evCoordinationErr, Code: int(codeTicketRejected), HTTPStatus: 401, Op: "registration"})
	for _, e := range src {
		process.addCopy(e)
	}
	got := process.since(0).Events
	if len(got) != 2 {
		t.Fatalf("a copy was merged into an event of this ring: %+v", got)
	}
	c := got[1]
	if c.TimeMS != src[0].TimeMS || c.LastTimeMS != src[0].LastTimeMS || c.Count != 3 || c.Seq != 2 {
		t.Errorf("copy %+v, want time %d, last %d, count 3, seq 2", c, src[0].TimeMS, src[0].LastTimeMS)
	}
}

func TestStripEscapedPrefixKeepsTheRestAsEscaped(t *testing.T) {
	cases := []struct{ raw, prefix, want string }{
		{"", "/silo", ""},
		{"/%73ilo/a%2Fb", "/silo", "/a%2Fb"},
		{"/silo/a%2Fb", "/silo", "/a%2Fb"},
		{"/0123/a%2Fb", "/0123", "/a%2Fb"},
		{"/silo", "/silo", ""},
		{"/other/a%2Fb", "/silo", ""},
		{"/media/silo/a", "/media/silo", "/a"},
	}
	for _, c := range cases {
		if got := stripEscapedPrefix(c.raw, c.prefix); got != c.want {
			t.Errorf("stripEscapedPrefix(%q, %q) = %q, want %q", c.raw, c.prefix, got, c.want)
		}
	}
}

func TestEventOpIsRedacted(t *testing.T) {
	d := newDiag()
	d.red.add("0123456789abcdef0123456789abcdef")
	d.emit(event{Type: evGateway421, Op: "0123456789abcdef0123456789abcdef"})
	d.emit(event{Type: evGateway421, Op: "GET"})
	page := d.events.since(0)
	if len(page.Events) != 2 {
		t.Fatalf("events %+v", page.Events)
	}
	if strings.Contains(page.Events[0].Op, "0123456789abcdef") {
		t.Errorf("the token survived as an op: %q", page.Events[0].Op)
	}
	if page.Events[1].Op != "GET" {
		t.Errorf("an ordinary method became %q", page.Events[1].Op)
	}
}
