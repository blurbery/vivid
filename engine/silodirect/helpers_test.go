package main

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/darthShadow/shunpike/coordination/protocol"
	"github.com/darthShadow/shunpike/engine"
	"github.com/darthShadow/shunpike/engine/peerhttp3"
)

// Values no test output may contain. The tickets have spaces and short runs,
// so only the redactor's list of known secrets can catch them, not its
// pattern for long runs.
const (
	testTicket     = "tkt one: eyJhY2NvdW50IjoiYSJ9 c2lnbmF0dXJl"
	testNextTicket = "tkt two: eyJhY2NvdW50IjoiYiJ9 cmVuZXdlZA"
	testAccessKey  = "media-access-key-0123456789"
)

var (
	testPrivateKey = base64.StdEncoding.EncodeToString([]byte("0123456789abcdef0123456789abcdef"))
	testPin        = base64.StdEncoding.EncodeToString(make([]byte, 32))
	testAPIKey     = "nodekey:" + strings.Repeat("ab", 32)
)

// fakeEngine stands in for the shunpike engine.
type fakeEngine struct {
	mu        sync.Mutex
	class     engine.PathClass
	endpoint  netip.AddrPort
	endpoints []engine.Endpoint
	rebinds   atomic.Int64
	closed    atomic.Bool
	panicOn   atomic.Pointer[string]
}

func newFakeEngine() *fakeEngine {
	return &fakeEngine{class: engine.PathDirect, endpoint: netip.MustParseAddrPort("203.0.113.7:41641")}
}

func (f *fakeEngine) set(class engine.PathClass) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.class = class
}

func (f *fakeEngine) maybePanic(name string) {
	if p := f.panicOn.Load(); p != nil && *p == name {
		panic("fake engine panic in " + name)
	}
}

func (f *fakeEngine) Path(protocol.NodeKey) engine.PathStatus {
	f.maybePanic("Path")
	f.mu.Lock()
	defer f.mu.Unlock()
	s := engine.PathStatus{Class: f.class}
	if f.class == engine.PathDirect {
		s.Endpoint, s.TimeToDirect = f.endpoint, 120*time.Millisecond
	}
	return s
}

func (f *fakeEngine) Ready(ctx context.Context, k protocol.NodeKey) error {
	for {
		if f.Path(k).Class == engine.PathDirect {
			return nil
		}
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(5 * time.Millisecond):
		}
	}
}

func (f *fakeEngine) LocalPort() uint16 { return 41000 }

func (f *fakeEngine) Counters() engine.Counters {
	f.maybePanic("Counters")
	return engine.Counters{UDP4: 7}
}

func (f *fakeEngine) Endpoints() ([]engine.Endpoint, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.endpoints, nil
}

func (f *fakeEngine) PublicKey() protocol.NodeKey {
	var k protocol.NodeKey
	_ = k.UnmarshalText([]byte("nodekey:" + strings.Repeat("cd", 32)))
	return k
}

func (f *fakeEngine) Rebind()      { f.rebinds.Add(1) }
func (f *fakeEngine) Close() error { f.closed.Store(true); return nil }

// fixture is one started session over a fake engine and a test upstream.
type fixture struct {
	t        *testing.T
	id       int64
	s        *session
	engine   *fakeEngine
	base     string // gateway base URL with the token
	root     string // gateway root without the token
	token    string
	requests chan *http.Request // what the upstream received
}

func baseConfig() map[string]any {
	return map[string]any{
		"coordination_url": "https" + "://coordination.invalid/silo/api/v2/direct-connections",
		"ticket":           testTicket,
		"private_key":      testPrivateKey,
		"api_node_key":     testAPIKey,
		"tls_pin":          testPin,
		"upstream_host":    "media.invalid",
		"base_path":        "/silo",
		"static_network":   true,
	}
}

// newFixture starts a session whose upstream is handler, or transport when it
// is not nil. over changes the config.
func newFixture(t *testing.T, handler http.Handler, transport http.RoundTripper, over map[string]any) *fixture {
	t.Helper()
	f := &fixture{t: t, engine: newFakeEngine(), requests: make(chan *http.Request, 64)}
	if transport == nil {
		upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			select {
			case f.requests <- r.Clone(context.Background()):
			default:
			}
			handler.ServeHTTP(w, r)
		}))
		t.Cleanup(upstream.Close)
		target := strings.TrimPrefix(upstream.URL, "http"+"://")
		inner := &http.Transport{}
		t.Cleanup(inner.CloseIdleConnections)
		// The real transport dials the API host's node key whatever the URL
		// says; this one dials the test server and keeps the request as sent.
		transport = roundTripFunc(func(r *http.Request) (*http.Response, error) {
			out := r.Clone(r.Context())
			out.URL.Scheme, out.URL.Host = "http", target
			return inner.RoundTrip(out)
		})
	}
	c := baseConfig()
	for k, v := range over {
		c[k] = v
	}
	b, _ := json.Marshal(c)
	id, out := apiStart(string(b), func(context.Context, *session, config, protocol.NodeKey, peerhttp3.Policy) (backend, error) {
		return backend{engine: f.engine, upstream: transport, closeIdle: func() {}, close: f.engine.Close}, nil
	})
	if id == 0 {
		t.Fatalf("start failed: %s", out)
	}
	t.Cleanup(func() { apiStop(id) })
	var info struct {
		Port    int    `json:"port"`
		Token   string `json:"token"`
		BaseURL string `json:"base_url"`
		NodeKey string `json:"node_key"`
	}
	if err := json.Unmarshal([]byte(out), &info); err != nil {
		t.Fatal(err)
	}
	if info.Port == 0 || len(info.Token) != 32 || !strings.HasSuffix(info.BaseURL, "/"+info.Token) || !strings.HasPrefix(info.NodeKey, "nodekey:") {
		t.Fatalf("start result %s", out)
	}
	f.id, f.s, f.base, f.token = id, lookup(id), info.BaseURL, info.Token
	f.root = strings.TrimSuffix(info.BaseURL, "/"+info.Token)
	return f
}

// client never reuses a connection, so one aborted response cannot disturb
// the next request, and never follows the environment's proxy.
func client() *http.Client {
	return &http.Client{Transport: &http.Transport{DisableKeepAlives: true, Proxy: nil, DialContext: (&net.Dialer{Timeout: 2 * time.Second}).DialContext}, Timeout: 20 * time.Second}
}

func (f *fixture) get(url string, header map[string]string) (*http.Response, []byte, error) {
	f.t.Helper()
	req, err := http.NewRequest(http.MethodGet, url, nil)
	if err != nil {
		f.t.Fatal(err)
	}
	for k, v := range header {
		if k == "Host" {
			req.Host = v
		} else {
			req.Header.Set(k, v)
		}
	}
	res, err := client().Do(req)
	if err != nil {
		return nil, nil, err
	}
	defer res.Body.Close()
	body, err := io.ReadAll(res.Body)
	return res, body, err
}

func (f *fixture) status() map[string]any {
	f.t.Helper()
	var st map[string]any
	if err := json.Unmarshal([]byte(apiStatus(f.id)), &st); err != nil {
		f.t.Fatal(err)
	}
	return st
}

func (f *fixture) events() []event {
	f.t.Helper()
	var page eventPage
	if err := json.Unmarshal([]byte(apiEvents(f.id, 0)), &page); err != nil {
		f.t.Fatal(err)
	}
	return page.Events
}

func (f *fixture) hasEvent(typ string, code errCode) bool {
	for _, e := range f.events() {
		if e.Type == typ && e.Code == int(code) {
			return true
		}
	}
	return false
}

// number reads a nested number of a status, as in number(st, "gateway", "requests").
func number(t *testing.T, st map[string]any, keys ...string) float64 {
	t.Helper()
	var v any = st
	for _, k := range keys {
		m, ok := v.(map[string]any)
		if !ok {
			t.Fatalf("status has no %s", strings.Join(keys, "."))
		}
		v = m[k]
	}
	n, ok := v.(float64)
	if !ok {
		t.Fatalf("status %s is %v, not a number", strings.Join(keys, "."), v)
	}
	return n
}

// media is test content whose byte i is i%251, so any range can be checked.
func media(n int) []byte {
	b := make([]byte, n)
	for i := range b {
		b[i] = byte(i % 251)
	}
	return b
}

var errUpstreamDown = errors.New("upstream is down")
