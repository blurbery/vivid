package main

import (
	"bytes"
	"crypto/tls"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"runtime"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"testing"
	"time"

	"github.com/darthShadow/shunpike/engine"
)

func echo(w http.ResponseWriter, r *http.Request) {
	_ = json.NewEncoder(w).Encode(map[string]string{"path": r.URL.Path, "raw": r.URL.EscapedPath(), "query": r.URL.RawQuery, "host": r.Host,
		"token": r.Header.Get(tokenHeader), "forwarded": r.Header.Get("X-Forwarded-For")})
}

func TestGatewayRefusesWithoutTokenOrHost(t *testing.T) {
	f := newFixture(t, http.HandlerFunc(echo), nil, nil)
	port := strings.TrimPrefix(f.root, "http"+"://127.0.0.1:")
	wrong := strings.Repeat("0", 32)
	cases := []struct {
		name   string
		url    string
		header map[string]string
		want   int
	}{
		{"token in the path", f.base + "/api/v2/x", nil, 200},
		{"token in the header", f.root + "/api/v2/x", map[string]string{tokenHeader: f.token}, 200},
		{"no token", f.root + "/api/v2/x", nil, 403},
		{"wrong token in the path", f.root + "/" + wrong + "/api/v2/x", nil, 403},
		{"wrong token in the header", f.root + "/api/v2/x", map[string]string{tokenHeader: wrong}, 403},
		{"token as a prefix of the segment", f.base + "0/api/v2/x", nil, 403},
		{"token cut short", f.base[:len(f.base)-1] + "/api/v2/x", nil, 403},
		{"token later in the path", f.root + "/api/" + f.token + "/x", nil, 403},
		{"token in the query", f.root + "/api/v2/x?token=" + f.token, nil, 403},
		{"wrong Host", f.base + "/api/v2/x", map[string]string{"Host": "localhost:" + port}, 403},
		{"another name for loopback", f.base + "/api/v2/x", map[string]string{"Host": "attacker.invalid"}, 403},
		{"Host without the port", f.base + "/api/v2/x", map[string]string{"Host": "127.0.0.1"}, 403},
	}
	served := 0
	for _, c := range cases {
		res, _, err := f.get(c.url, c.header)
		if err != nil {
			t.Fatalf("%s: %v", c.name, err)
		}
		if res.StatusCode != c.want {
			t.Errorf("%s: status %d, want %d", c.name, res.StatusCode, c.want)
		}
		if c.want == 403 && res.Header.Get(errorHeader) != codeClientForbidden.String() {
			t.Errorf("%s: %s header %q", c.name, errorHeader, res.Header.Get(errorHeader))
		}
		if c.want == 200 {
			served++
		}
	}
	if got := len(f.requests); got != served {
		t.Errorf("the upstream saw %d requests, want %d: a refused request reached it", got, served)
	}
	st := f.status()
	if number(t, st, "gateway", "forbidden") != float64(len(cases)-served) || number(t, st, "gateway", "status_4xx") != float64(len(cases)-served) {
		t.Errorf("status counts %v", st["gateway"])
	}
	if !f.hasEvent(evGatewayForbidden, codeClientForbidden) {
		t.Error("no gateway_forbidden event")
	}
}

func TestGatewayRewritesTheRequest(t *testing.T) {
	f := newFixture(t, http.HandlerFunc(echo), nil, nil)
	cases := []struct{ sent, path, raw, query string }{
		{"/api/v2/stream/a", "/api/v2/stream/a", "/api/v2/stream/a", ""},
		{"/silo/api/v2/stream/a", "/api/v2/stream/a", "/api/v2/stream/a", ""}, // base path removed
		{"/silo", "/", "/", ""},                                                      // base path alone
		{"/silox/a", "/silox/a", "/silox/a", ""},                                     // only a whole segment is the base path
		{"/api/silo/a", "/api/silo/a", "/api/silo/a", ""},                            // and only at the front
		{"", "/", "/", ""},                                                           // the token alone
		{"/", "/", "/", ""},                                                          //
		{"/silo/a%2Fb/c%20d", "/a/b/c d", "/a%2Fb/c%20d", ""},                        // escapes survive
		{"/silo/a?x=1&y=%2F", "/a", "/a", "x=1&y=%2F"},                               // the query is untouched
		{"/silo/a?api_key=" + testAccessKey, "/a", "/a", "api_key=" + testAccessKey}, //
		{"/" + f.token + "/a", "/" + f.token + "/a", "/" + f.token + "/a", ""},       // only the first token is removed
	}
	for _, c := range cases {
		res, body, err := f.get(f.base+c.sent, map[string]string{tokenHeader: f.token})
		if err != nil || res.StatusCode != 200 {
			t.Fatalf("%q: %v %v", c.sent, res, err)
		}
		var got map[string]string
		if err := json.Unmarshal(body, &got); err != nil {
			t.Fatal(err)
		}
		if got["path"] != c.path || got["raw"] != c.raw || got["query"] != c.query {
			t.Errorf("%q arrived as path %q raw %q query %q, want %q %q %q", c.sent, got["path"], got["raw"], got["query"], c.path, c.raw, c.query)
		}
		if got["host"] != "media.invalid" {
			t.Errorf("%q: upstream Host %q", c.sent, got["host"])
		}
		if got["token"] != "" || got["forwarded"] != "" {
			t.Errorf("%q: the upstream received the token header %q or a forwarding header %q", c.sent, got["token"], got["forwarded"])
		}
	}
}

func TestGatewayPassesRangesThrough(t *testing.T) {
	content := media(1 << 20)
	f := newFixture(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.ServeContent(w, r, "media.bin", time.Time{}, bytes.NewReader(content))
	}), nil, nil)
	for _, c := range []struct {
		header string
		status int
		from   int
		to     int // exclusive
	}{
		{"bytes=1000-1999", 206, 1000, 2000},
		{"bytes=1048000-", 206, 1048000, 1 << 20},
		{"bytes=-10", 206, 1<<20 - 10, 1 << 20},
		{"", 200, 0, 1 << 20},
	} {
		header := map[string]string{}
		if c.header != "" {
			header["Range"] = c.header
		}
		res, body, err := f.get(f.base+"/api/v2/stream/media.bin", header)
		if err != nil {
			t.Fatal(err)
		}
		if res.StatusCode != c.status || !bytes.Equal(body, content[c.from:c.to]) {
			t.Errorf("Range %q: status %d, %d bytes", c.header, res.StatusCode, len(body))
		}
		if c.status == 206 {
			if want := fmt.Sprintf("bytes %d-%d/%d", c.from, c.to-1, len(content)); res.Header.Get("Content-Range") != want {
				t.Errorf("Range %q: Content-Range %q, want %q", c.header, res.Header.Get("Content-Range"), want)
			}
		}
		if res.Header.Get("Accept-Ranges") != "bytes" {
			t.Errorf("Range %q: Accept-Ranges %q", c.header, res.Header.Get("Accept-Ranges"))
		}
	}
	res, _, err := f.get(f.base+"/api/v2/stream/media.bin", map[string]string{"Range": "bytes=2000000-"})
	if err != nil || res.StatusCode != http.StatusRequestedRangeNotSatisfiable {
		t.Errorf("a range past the end: %v %v", res, err)
	}
	st := f.status()
	if got, want := number(t, st, "gateway", "bytes"), float64(1000+576+10+1<<20); got < want {
		t.Errorf("gateway.bytes %v, want at least %v", got, want)
	}
}

func TestGatewayStreamsWithoutBuffering(t *testing.T) {
	release := make(chan struct{})
	var releaseOnce sync.Once
	unblock := func() { releaseOnce.Do(func() { close(release) }) }
	// Deferred in the test body, which runs before any t.Cleanup, so the
	// handler is released before the fixture's cleanup waits for it: a
	// failed assertion doesn't hang the suite.
	defer unblock()
	f := newFixture(t, http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		fmt.Fprint(w, "first\n")
		w.(http.Flusher).Flush()
		<-release
		fmt.Fprint(w, "second\n")
	}), nil, nil)
	req, _ := http.NewRequest(http.MethodGet, f.base+"/live.m3u8", nil)
	res, err := client().Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer res.Body.Close()
	line := make([]byte, 6)
	if _, err := io.ReadFull(res.Body, line); err != nil || string(line) != "first\n" {
		t.Fatalf("first chunk %q %v: the gateway buffered the body", line, err)
	}
	unblock()
	rest, err := io.ReadAll(res.Body)
	if err != nil || string(rest) != "second\n" {
		t.Fatalf("rest %q %v", rest, err)
	}
}

func TestGatewayPostsBodies(t *testing.T) {
	f := newFixture(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		body, _ := io.ReadAll(r.Body)
		fmt.Fprintf(w, "%s %d", r.Method, len(body))
	}), nil, nil)
	res, err := client().Post(f.base+"/api/v2/report", "application/octet-stream", bytes.NewReader(media(70000)))
	if err != nil {
		t.Fatal(err)
	}
	defer res.Body.Close()
	if body, _ := io.ReadAll(res.Body); string(body) != "POST 70000" {
		t.Errorf("got %q", body)
	}
}

// within fails when a request took longer than limit: the gateway must never
// hang on a path that is gone.
// within checks how long something took. Taking longer than limit is the one
// failure here that a busy machine can cause, so its message starts with
// "[timing]": `lucid.py test-silodirect` runs a test once more when every
// line it printed starts with that or with "[time]", and never otherwise.
// Ending before atLeast means a limit was not applied, which no machine
// causes.
func within(t *testing.T, what string, began time.Time, atLeast, limit time.Duration) {
	t.Helper()
	took := time.Since(began)
	if took > limit {
		t.Errorf("[timing] %s took %s, more than %s", what, took.Round(time.Millisecond), limit)
	}
	if took < atLeast {
		t.Errorf("%s took %s, less than its timeout of %s", what, took.Round(time.Millisecond), atLeast)
	}
	t.Logf("[time] %s: %s", what, took.Round(time.Millisecond))
}

func expect421(t *testing.T, f *fixture, res *http.Response, err error, code errCode) {
	t.Helper()
	if err != nil {
		t.Fatalf("request failed instead of answering 421: %v", err)
	}
	if res.StatusCode != http.StatusMisdirectedRequest || res.Header.Get(errorHeader) != code.String() {
		t.Fatalf("status %d with %s %q, want 421 %s", res.StatusCode, errorHeader, res.Header.Get(errorHeader), code)
	}
	if !f.hasEvent(evGateway421, code) {
		t.Errorf("no gateway_421 event with code %s", code)
	}
	st := f.status()
	last, _ := st["error"].(map[string]any)
	text, _ := st["last_error"].(string)
	if last == nil || last["name"] != code.String() || last["code"] != float64(code) || !strings.HasPrefix(text, code.String()+": ") {
		t.Errorf("error %v, last_error %q, want %s", st["error"], text, code)
	}
}

func TestGatewayAnswers421WithoutAPath(t *testing.T) {
	var reached atomic.Int64
	f := newFixture(t, nil, roundTripFunc(func(*http.Request) (*http.Response, error) {
		reached.Add(1)
		return nil, errUpstreamDown
	}), map[string]any{"path_wait_ms": 300})
	f.engine.set(engine.PathNone)
	f.s.samplePath()
	began := time.Now()
	res, _, err := f.get(f.base+"/api/v2/stream/a", nil)
	within(t, "421 with no path", began, 300*time.Millisecond, 1500*time.Millisecond)
	expect421(t, f, res, err, codePathNotReady)
	if reached.Load() != 0 {
		t.Error("a request was sent without a direct path")
	}
	if res.Header.Get("Cache-Control") != "no-store" {
		t.Errorf("Cache-Control %q", res.Header.Get("Cache-Control"))
	}
	st := f.status()
	if number(t, st, "gateway", "gateway_421") != 1 || number(t, st, "gateway", "status_421") != 1 || number(t, st, "gateway", "path_not_ready") != 1 || number(t, st, "gateway", "timeouts") != 1 {
		t.Errorf("status counts %v", st["gateway"])
	}
}

func TestGatewayWaitsOutAShortPathLoss(t *testing.T) {
	f := newFixture(t, http.HandlerFunc(echo), nil, map[string]any{"path_wait_ms": 2000})
	f.engine.set(engine.PathNone)
	f.s.samplePath()
	go func() {
		time.Sleep(300 * time.Millisecond)
		f.engine.set(engine.PathDirect)
	}()
	began := time.Now()
	res, _, err := f.get(f.base+"/a", nil)
	if err != nil || res.StatusCode != 200 {
		t.Fatalf("%v %v", res, err)
	}
	within(t, "request across a rebind", began, 250*time.Millisecond, 1500*time.Millisecond)
	if st := f.status(); number(t, st, "reconnects") != 1 {
		t.Errorf("reconnects %v, want 1", st["reconnects"])
	}
}

// hang is an upstream that never answers until its request is cancelled.
func hang(r *http.Request) (*http.Response, error) {
	<-r.Context().Done()
	return nil, r.Context().Err()
}

func TestGatewayAnswers421WhenThePeerDies(t *testing.T) {
	f := newFixture(t, nil, roundTripFunc(hang), map[string]any{"path_loss_grace_ms": 400})
	go func() {
		time.Sleep(200 * time.Millisecond)
		f.engine.set(engine.PathNone) // the engine noticed: no pong for 1.5 s
	}()
	began := time.Now()
	res, _, err := f.get(f.base+"/api/v2/stream/a", nil)
	// Path lost at 200 ms (seen within one 250 ms sample), then the 400 ms grace.
	within(t, "421 after the peer died", began, 600*time.Millisecond, 2*time.Second)
	expect421(t, f, res, err, codePathLost)
	if st := f.status(); number(t, st, "gateway", "path_lost") != 1 {
		t.Errorf("status counts %v", st["gateway"])
	}
}

func TestGatewayHeaderTimeout(t *testing.T) {
	f := newFixture(t, nil, roundTripFunc(hang), map[string]any{"response_header_timeout_ms": 300})
	began := time.Now()
	res, _, err := f.get(f.base+"/api/v2/stream/a", nil)
	within(t, "421 after the header timeout", began, 300*time.Millisecond, 1500*time.Millisecond)
	expect421(t, f, res, err, codeUpstreamHeaderTimeout)
	if st := f.status(); number(t, st, "gateway", "header_timeouts") != 1 {
		t.Errorf("status counts %v", st["gateway"])
	}
}

func TestGatewayRetriesOnceThenAnswers421(t *testing.T) {
	var calls atomic.Int64
	f := newFixture(t, nil, roundTripFunc(func(*http.Request) (*http.Response, error) {
		calls.Add(1)
		return nil, fmt.Errorf("Get %q: %w", "https"+"://media.invalid/api/v2/stream/a?api_key="+testAccessKey, errUpstreamDown)
	}), nil)
	began := time.Now()
	res, _, err := f.get(f.base+"/api/v2/stream/a?api_key="+testAccessKey, nil)
	within(t, "421 after a transport error", began, 0, time.Second)
	expect421(t, f, res, err, codeUpstreamTransport)
	if calls.Load() != 2 {
		t.Errorf("the upstream was tried %d times, want 2", calls.Load())
	}
	st := f.status()
	if number(t, st, "gateway", "retries") != 1 || number(t, st, "gateway", "transport_errors") != 1 {
		t.Errorf("status counts %v", st["gateway"])
	}
	// A request with a body is never sent twice.
	calls.Store(0)
	post, err := client().Post(f.base+"/api/v2/report", "text/plain", strings.NewReader("x"))
	if err != nil {
		t.Fatal(err)
	}
	post.Body.Close()
	if post.StatusCode != http.StatusMisdirectedRequest || calls.Load() != 1 {
		t.Errorf("POST: status %d after %d tries, want 421 after 1", post.StatusCode, calls.Load())
	}
}

func TestGatewayRetryRecovers(t *testing.T) {
	var calls atomic.Int64
	f := newFixture(t, http.HandlerFunc(echo), nil, nil)
	g := f.s.server.Handler.(*gateway)
	real := g.upstream
	g.upstream = roundTripFunc(func(r *http.Request) (*http.Response, error) {
		if calls.Add(1) == 1 {
			return nil, errUpstreamDown // a cached connection that died
		}
		return real.RoundTrip(r)
	})
	res, _, err := f.get(f.base+"/a", nil)
	if err != nil || res.StatusCode != 200 {
		t.Fatalf("%v %v", res, err)
	}
	if !f.hasEvent(evGatewayRetry, codeUpstreamTransport) {
		t.Error("no gateway_retry event")
	}
}

// stalls writes the headers and 64 KiB, then nothing, like a peer that
// stopped mid-stream on a path that is still up.
func stalls(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Content-Length", "1048576")
	_, _ = w.Write(media(65536))
	w.(http.Flusher).Flush()
	<-r.Context().Done()
}

func readStalled(t *testing.T, f *fixture) (int, error, time.Time) {
	t.Helper()
	req, _ := http.NewRequest(http.MethodGet, f.base+"/api/v2/stream/media.bin", nil)
	began := time.Now()
	res, err := client().Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer res.Body.Close()
	if res.StatusCode != 200 {
		t.Fatalf("status %d", res.StatusCode)
	}
	body, err := io.ReadAll(res.Body)
	return len(body), err, began
}

func TestGatewayEndsAStalledBody(t *testing.T) {
	f := newFixture(t, http.HandlerFunc(stalls), nil, map[string]any{"body_stall_timeout_ms": 400})
	n, err, began := readStalled(t, f)
	within(t, "stalled body ended", began, 400*time.Millisecond, 2*time.Second)
	if err == nil || n != 65536 {
		t.Fatalf("read %d bytes with error %v: a stalled stream must end with an error, not a short success", n, err)
	}
	if !f.hasEvent(evGatewayAborted, codeUpstreamStall) {
		t.Errorf("no gateway_stream_aborted event; events %+v", f.events())
	}
	st := f.status()
	if number(t, st, "gateway", "stall_timeouts") != 1 || number(t, st, "gateway", "streams_aborted") != 1 || number(t, st, "gateway", "bytes") != 65536 {
		t.Errorf("status counts %v", st["gateway"])
	}
	if last, _ := st["error"].(map[string]any); last == nil || last["name"] != codeUpstreamStall.String() {
		t.Errorf("error %v", st["error"])
	}
	// The gateway still serves.
	g := f.s.server.Handler.(*gateway)
	g.upstream = roundTripFunc(func(r *http.Request) (*http.Response, error) {
		return &http.Response{StatusCode: 204, Header: http.Header{}, Body: http.NoBody, Request: r}, nil
	})
	if res, _, err := f.get(f.base+"/a", nil); err != nil || res.StatusCode != 204 {
		t.Errorf("after a stall: %v %v", res, err)
	}
}

func TestGatewayEndsABodyWhenThePathIsLost(t *testing.T) {
	f := newFixture(t, http.HandlerFunc(stalls), nil, map[string]any{"path_loss_grace_ms": 400})
	go func() {
		time.Sleep(200 * time.Millisecond)
		f.engine.set(engine.PathNone)
	}()
	n, err, began := readStalled(t, f)
	within(t, "body ended after the path was lost", began, 600*time.Millisecond, 2*time.Second)
	if err == nil || n != 65536 {
		t.Fatalf("read %d bytes with error %v", n, err)
	}
	if !f.hasEvent(evGatewayAborted, codePathLost) || !f.hasEvent(evPathChange, codeOK) {
		t.Errorf("events %+v", f.events())
	}
}

func TestGatewayKeepsASlowBodyOnALivePath(t *testing.T) {
	// Slower than the path-loss grace, but the path is up and bytes arrive
	// within the stall timeout: the body must complete.
	f := newFixture(t, http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		for i := 0; i < 4; i++ {
			fmt.Fprint(w, "chunk\n")
			w.(http.Flusher).Flush()
			time.Sleep(250 * time.Millisecond)
		}
	}), nil, map[string]any{"path_loss_grace_ms": 100, "body_stall_timeout_ms": 2000})
	res, body, err := f.get(f.base+"/slow", nil)
	if err != nil || res.StatusCode != 200 || string(body) != strings.Repeat("chunk\n", 4) {
		t.Fatalf("%v %q %v", res, body, err)
	}
}

func TestGatewayPassesTheServers421Through(t *testing.T) {
	f := newFixture(t, http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		http.Error(w, "direct path not ready", http.StatusMisdirectedRequest)
	}), nil, nil)
	res, body, err := f.get(f.base+"/a", nil)
	if err != nil || res.StatusCode != 421 || !strings.Contains(string(body), "not ready") || res.Header.Get(errorHeader) != "" {
		t.Fatalf("%v %q %v", res, body, err)
	}
	st := f.status()
	if number(t, st, "gateway", "upstream_421") != 1 || number(t, st, "gateway", "gateway_421") != 0 || number(t, st, "gateway", "status_421") != 1 {
		t.Errorf("status counts %v", st["gateway"])
	}
}

func TestGatewayCountsStatusClasses(t *testing.T) {
	f := newFixture(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var code int
		fmt.Sscanf(r.URL.Path, "/%d", &code)
		w.WriteHeader(code)
	}), nil, nil)
	for _, code := range []int{200, 206, 304, 404, 416, 500, 503} {
		if res, _, err := f.get(fmt.Sprintf("%s/%d", f.base, code), nil); err != nil || res.StatusCode != code {
			t.Fatalf("%d: %v %v", code, res, err)
		}
	}
	// A handler counts itself out after the client has read its whole
	// response, so the last request can still be in flight for a moment.
	eventually(t, "the last request leaving the gateway", 2*time.Second, func() bool {
		return number(t, f.status(), "gateway", "active") == 0
	})
	st := f.status()
	for key, want := range map[string]float64{"requests": 7, "status_2xx": 2, "status_3xx": 1, "status_4xx": 2, "status_5xx": 2, "status_421": 0, "active": 0} {
		if number(t, st, "gateway", key) != want {
			t.Errorf("gateway.%s = %v, want %v", key, number(t, st, "gateway", key), want)
		}
	}
}

func TestGatewayBindsLoopbackOnly(t *testing.T) {
	f := newFixture(t, http.HandlerFunc(echo), nil, nil)
	addr := f.s.listener.Addr().String()
	if !strings.HasPrefix(addr, "127.0.0.1:") {
		t.Fatalf("the gateway listens on %s", addr)
	}
	other := newFixture(t, http.HandlerFunc(echo), nil, nil)
	if other.token == f.token || other.s.port == f.s.port {
		t.Error("two sessions share a token or a port")
	}
	if len(f.token) != 32 {
		t.Errorf("token of %d hex digits, want 32 (128 bits)", len(f.token))
	}
	// One session's token does not open another's gateway.
	if res, _, err := other.get(other.root+"/"+f.token+"/a", nil); err != nil || res.StatusCode != 403 {
		t.Errorf("another session's token: %v %v", res, err)
	}
}

// big serves n bytes of test media in one response.
func big(n int) http.Handler {
	content := media(n)
	return http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Length", fmt.Sprint(n))
		_, _ = w.Write(content)
	})
}

// readPaused reads the first megabyte of a response, stops reading for pause,
// then reads the rest: a paused player, or one whose cache is full.
func readPaused(t *testing.T, f *fixture, pause time.Duration, during func()) ([]byte, error) {
	t.Helper()
	req, _ := http.NewRequest(http.MethodGet, f.base+"/api/v2/stream/media.bin", nil)
	res, err := client().Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer res.Body.Close()
	head := make([]byte, 1<<20)
	if _, err := io.ReadFull(res.Body, head); err != nil {
		t.Fatal(err)
	}
	if during != nil {
		go during()
	}
	time.Sleep(pause)
	rest, err := io.ReadAll(res.Body)
	return append(head, rest...), err
}

func TestGatewayLeavesAPausedPlayerAlone(t *testing.T) {
	// Far more than the loopback socket buffers hold, so the proxy's write to
	// the player blocks during the pause and it reads nothing from upstream.
	const size = 64 << 20
	f := newFixture(t, big(size), nil, map[string]any{"body_stall_timeout_ms": 400, "path_loss_grace_ms": 300})
	body, err := readPaused(t, f, 4*400*time.Millisecond, nil)
	if err != nil || !bytes.Equal(body, media(size)) {
		t.Fatalf("after a pause of four stall timeouts: %d of %d bytes, error %v", len(body), size, err)
	}
	st := f.status()
	if number(t, st, "gateway", "stall_timeouts") != 0 || number(t, st, "gateway", "streams_aborted") != 0 || st["error"] != nil {
		t.Errorf("a pause was taken for a stall: %v, error %v", st["gateway"], st["error"])
	}
}

func TestGatewayLeavesAPausedPlayerAloneAcrossAPathLoss(t *testing.T) {
	const size = 64 << 20
	f := newFixture(t, big(size), nil, map[string]any{"body_stall_timeout_ms": 400, "path_loss_grace_ms": 300})
	// The path goes away during the pause, for longer than the grace, and is
	// back before the player reads again: nothing was waiting on it.
	body, err := readPaused(t, f, 1600*time.Millisecond, func() {
		time.Sleep(100 * time.Millisecond)
		f.engine.set(engine.PathNone)
		time.Sleep(900 * time.Millisecond)
		f.engine.set(engine.PathDirect)
	})
	if err != nil || len(body) != size {
		t.Fatalf("%d of %d bytes, error %v", len(body), size, err)
	}
	if st := f.status(); number(t, st, "gateway", "path_lost") != 0 || number(t, st, "reconnects") != 1 {
		t.Errorf("status %v, reconnects %v", st["gateway"], st["reconnects"])
	}
}

func TestGatewayCutsAResumedPlayerWhenThePathIsStillGone(t *testing.T) {
	const size = 64 << 20
	var stop atomic.Bool
	content := media(size)
	// The upstream sends 8 MiB and then nothing, as a dead peer would.
	f := newFixture(t, http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Length", fmt.Sprint(size))
		_, _ = w.Write(content[:8<<20])
		w.(http.Flusher).Flush()
		stop.Store(true)
		<-r.Context().Done()
	}), nil, map[string]any{"path_loss_grace_ms": 300})
	began := time.Now()
	body, err := readPaused(t, f, 1200*time.Millisecond, func() {
		time.Sleep(100 * time.Millisecond)
		f.engine.set(engine.PathNone)
	})
	// Resumed at 1.2 s with the path long gone: the pending read is given the
	// grace and no more.
	within(t, "a resumed stream on a dead path", began, 1200*time.Millisecond, 3*time.Second)
	if err == nil || len(body) != 8<<20 || !stop.Load() {
		t.Fatalf("%d bytes, error %v", len(body), err)
	}
	if !f.hasEvent(evGatewayAborted, codePathLost) {
		t.Errorf("events %+v", f.events())
	}
}

func TestGatewayClosedUnderneathIsReported(t *testing.T) {
	f := newFixture(t, http.HandlerFunc(echo), nil, nil)
	if apiReady(f.id, 1000) != 1 || apiPath(f.id) != "direct" {
		t.Fatal("not ready")
	}
	_ = f.s.listener.Close()
	deadline := time.Now().Add(3 * time.Second)
	// The flag is set before the error and the event are recorded, so wait
	// for all three.
	for f.status()["state"] != "gateway_closed" || !f.hasEvent(evGatewayClosed, codeGatewayClosed) ||
		f.status()["error"] == nil {
		if time.Now().After(deadline) {
			t.Fatalf("a dead listener went unreported: %v", f.status())
		}
		time.Sleep(10 * time.Millisecond)
	}
	st := f.status()
	last, _ := st["error"].(map[string]any)
	if st["ready"] != false || st["path"] != "none" || st["via"] != "none" || st["endpoint"] != nil ||
		last == nil || last["name"] != "gateway_closed" || last["code"] != float64(codeGatewayClosed) ||
		st["gateway"].(map[string]any)["listening"] != false {
		t.Errorf("status %v", st)
	}
	if apiReady(f.id, 1000) != 0 || apiPath(f.id) != "none" {
		t.Errorf("vdc_ready %d, vdc_path %q with a dead gateway", apiReady(f.id, 10), apiPath(f.id))
	}
	if !f.hasEvent(evGatewayClosed, codeGatewayClosed) {
		t.Errorf("events %+v", f.events())
	}
	// A stop is not a closed gateway.
	other := newFixture(t, http.HandlerFunc(echo), nil, nil)
	s := other.s
	apiStop(other.id)
	time.Sleep(100 * time.Millisecond)
	if s.gatewayDown.Load() {
		t.Error("vdc_stop was reported as a closed gateway")
	}
}

// The system reclaims a suspended app's sockets without waking Go's poller,
// so Serve goes on waiting on a listener that refuses every connection. The
// system call takes every socket of its process, so the test runs in a child.
func TestReclaimedGatewayIsReported(t *testing.T) {
	const child = "VDC_TEST_RECLAIMED_GATEWAY"
	call := os.Getenv(child)
	if call == "" {
		if runtime.GOOS != "darwin" {
			t.Skip("pid_shutdown_sockets is Apple's")
		}
		for _, call := range []string{"status", "ready", "network_changed"} {
			t.Run(call, func(t *testing.T) {
				t.Parallel()
				cmd := exec.Command(os.Args[0], "-test.run=^TestReclaimedGatewayIsReported$", "-test.v")
				cmd.Env = append(os.Environ(), child+"="+call)
				if out, err := cmd.CombinedOutput(); err != nil {
					t.Fatalf("%v\n%s", err, out)
				}
			})
		}
		return
	}
	f := newFixture(t, http.HandlerFunc(echo), nil, nil)
	if apiReady(f.id, 1000) != 1 {
		t.Fatal("not ready")
	}
	for range 3 {
		if st := f.status(); st["state"] != "running" || st["requests"] != float64(0) {
			t.Fatalf("a live gateway: %v", st)
		}
	}
	const pidShutdownSockets, allSockets = 436, 2
	if _, _, errno := syscall.Syscall(pidShutdownSockets, uintptr(os.Getpid()), allSockets, 0); errno != 0 {
		t.Fatal(errno)
	}
	switch call {
	case "ready":
		if apiReady(f.id, 1000) != 0 {
			t.Error("vdc_ready passed with a dead gateway")
		}
	case "network_changed":
		apiNetworkChanged(f.id)
	}
	// Each call must notice by itself: vdc_status, below, looks too.
	if call != "status" && !f.hasEvent(evGatewayClosed, codeGatewayClosed) {
		t.Errorf("vdc_%s did not notice", call)
	}
	st := f.status()
	if st["state"] != "gateway_closed" || st["ready"] != false || st["gateway"].(map[string]any)["listening"] != false {
		t.Errorf("status %v", st)
	}
	time.Sleep(100 * time.Millisecond) // Serve returns too
	if err := f.s.listener.Close(); !errors.Is(err, net.ErrClosed) {
		t.Errorf("the dead listener was left open: %v", err)
	}
	n := 0
	for _, e := range f.events() {
		if e.Type == evGatewayClosed {
			n++
		}
	}
	if n != 1 {
		t.Errorf("%d gateway_closed events", n)
	}
}

// Only a refused connection proves the listener dead. A process out of file
// descriptors, for one, cannot probe at all.
func TestFailedProbeLeavesTheGatewayAlone(t *testing.T) {
	f := newFixture(t, http.HandlerFunc(echo), nil, nil)
	dial := gatewayDial
	defer func() { gatewayDial = dial }()
	for _, err := range []error{syscall.EMFILE, syscall.ECONNRESET, syscall.EADDRNOTAVAIL, os.ErrDeadlineExceeded} {
		gatewayDial = func(string, string, time.Duration) (net.Conn, error) {
			return nil, &net.OpError{Op: "dial", Err: err}
		}
		if st := f.status(); st["state"] != "running" || apiReady(f.id, 1000) != 1 {
			t.Errorf("%v closed a live gateway: %v", err, st)
		}
	}
	// The probe closes the connection it opens.
	var probe *closeCounter
	gatewayDial = func(network, address string, timeout time.Duration) (net.Conn, error) {
		c, err := dial(network, address, timeout)
		probe = &closeCounter{Conn: c}
		return probe, err
	}
	f.status()
	if probe == nil || probe.closed != 1 {
		t.Errorf("probe %+v", probe)
	}
}

type closeCounter struct {
	net.Conn
	closed int
}

func (c *closeCounter) Close() error {
	c.closed++
	return c.Conn.Close()
}

// The coordination client itself, over a server that offers both.
func TestCoordinationNegotiatesHTTP1(t *testing.T) {
	for _, h2 := range []bool{false, true} {
		service := newCoordinationService(t)
		var mu sync.Mutex
		protos := map[string]bool{}
		srv := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			mu.Lock()
			protos[r.Proto] = true
			mu.Unlock()
			service.Config.Handler.ServeHTTP(w, r)
		}))
		srv.EnableHTTP2 = true
		srv.StartTLS()
		defer srv.Close()
		// The release build's configuration, plus the test server's CA.
		tlsConfig, err := testTLS(config{})
		if err != nil {
			t.Fatal(err)
		}
		tlsConfig.RootCAs = srv.Client().Transport.(*http.Transport).TLSClientConfig.RootCAs
		if h2 { // the server really does offer it
			tlsConfig.NextProtos = []string{"h2"}
			c, err := tls.Dial("tcp", srv.Listener.Addr().String(), tlsConfig)
			if err != nil || c.ConnectionState().NegotiatedProtocol != "h2" {
				t.Fatalf("HTTP/2 not offered: %v", err)
			}
			_ = c.Close()
			continue
		}
		s, err := coordinationSession(t, srv.URL, tlsConfig)
		if err != nil {
			t.Fatal(err, coordinationEvents(s))
		}
		mu.Lock()
		if len(protos) != 1 || !protos["HTTP/1.1"] {
			t.Errorf("protocols %v", protos)
		}
		mu.Unlock()
	}
}

// With no TLS configuration Go's client would choose HTTP/2 and keep using a
// connection whose network has gone.
func TestCoordinationTLSKeepsHTTP1(t *testing.T) {
	c, err := testTLS(config{})
	if err != nil || c == nil || c.RootCAs != nil || c.InsecureSkipVerify || len(c.NextProtos) != 0 || c.MinVersion != tls.VersionTLS12 {
		t.Errorf("testTLS: %+v, %v", c, err)
	}
}
