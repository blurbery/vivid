package main

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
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
	"github.com/darthShadow/shunpike/engine/coordclient"
)

// coordinationService is a coordination service for the module's real client:
// it accepts every registration and serves one netmap, until answer is set to
// a status, which it then gives to every request.
type coordinationService struct {
	*httptest.Server
	answer     atomic.Int64 // 0 accepts
	retryAfter atomic.Int64 // seconds; 0 sends no Retry-After
	mu         sync.Mutex
	seen       map[string]int // requests by "op status"
}

func newCoordinationService(t *testing.T) *coordinationService {
	t.Helper()
	c := &coordinationService{seen: map[string]int{}}
	var host protocol.NodeKey
	if err := host.UnmarshalText([]byte(testAPIKey)); err != nil {
		t.Fatal(err)
	}
	netmap := protocol.Netmap{LeaseSeconds: 10, RefreshSeconds: 1, Hosts: []protocol.Host{{
		Label: "api", NodeKey: host, DiscoKey: protocol.DiscoKey{1}, Endpoints: []netip.AddrPort{netip.MustParseAddrPort("127.0.0.1:9")},
	}}}
	netmap.Version = protocol.NetmapVersion(netmap)
	refuse := func(w http.ResponseWriter, r *http.Request, op string) bool {
		status := int(c.answer.Load())
		c.mu.Lock()
		c.seen[fmt.Sprintf("%s %d", op, status)]++
		c.mu.Unlock()
		if r.Header.Get(ticketHeader) != testTicket {
			t.Errorf("%s arrived with ticket %q", op, r.Header.Get(ticketHeader))
		}
		if status == 0 {
			return false
		}
		if s := c.retryAfter.Load(); s != 0 {
			w.Header().Set("Retry-After", fmt.Sprint(s))
		}
		http.Error(w, "refused", status)
		return true
	}
	mux := http.NewServeMux()
	mux.HandleFunc("POST /registration", func(w http.ResponseWriter, r *http.Request) {
		if !refuse(w, r, opRegistration) {
			w.WriteHeader(http.StatusNoContent)
		}
	})
	mux.HandleFunc("GET /netmap", func(w http.ResponseWriter, r *http.Request) {
		if refuse(w, r, opNetmap) {
			return
		}
		if r.URL.Query().Get("version") == netmap.Version {
			// The client holds the current netmap: keep it waiting a little, as
			// a server's long poll does.
			select {
			case <-time.After(100 * time.Millisecond):
			case <-r.Context().Done():
				return
			}
		}
		_ = json.NewEncoder(w).Encode(netmap)
	})
	c.Server = httptest.NewTLSServer(mux)
	t.Cleanup(c.Close)
	return c
}

func (c *coordinationService) trust() *tls.Config {
	pool := x509.NewCertPool()
	pool.AddCert(c.Certificate())
	return &tls.Config{RootCAs: pool, MinVersion: tls.VersionTLS12}
}

func (c *coordinationService) count(key string) int {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.seen[key]
}

// realClientSession is a session wired to the module's real coordination
// client and a real engine whose signaling never connects.
func realClientSession(t *testing.T, service *coordinationService) (*session, error) {
	t.Helper()
	return coordinationSession(t, service.URL, service.trust())
}

func coordinationSession(t *testing.T, url string, tlsConfig *tls.Config) (*session, error) {
	t.Helper()
	ctx, cancel := context.WithCancel(context.Background())
	s := &session{id: 1, started: time.Now(), cancel: cancel, d: newDiag(), n: &counters{}}
	ticket := testTicket
	s.ticket.Store(&ticket)
	s.d.red.addTicket(ticket)
	logger := slog.New(engineLog{s: s})
	eng, err := engine.New(ctx, engineConfig(config{StaticNetwork: true}, engine.NodePrivateFromBytes([32]byte{7}), logger,
		func(context.Context, string) (net.Conn, error) { return nil, errors.New("no signaling in this test") }))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		s.stopped.Store(true)
		cancel()
		_ = eng.Close()
	})
	return s, coordclient.Run(ctx, coordclient.Options{BaseURL: url, TLSConfig: tlsConfig, Headers: s.coordinationHeaders, Logger: logger}, eng)
}

func eventually(t *testing.T, what string, within time.Duration, ok func() bool) {
	t.Helper()
	for deadline := time.Now().Add(within); !ok(); time.Sleep(10 * time.Millisecond) {
		if time.Now().After(deadline) {
			t.Fatalf("%s did not happen within %s", what, within)
		}
	}
}

func coordinationEvents(s *session) []string {
	var out []string
	for _, e := range s.d.events.since(0).Events {
		if e.Type == evEngineLog && strings.Contains(e.Detail, "signaling") {
			continue // the engine's own complaints about the absent signaling
		}
		out = append(out, fmt.Sprintf("%s/%s/%s/%d", e.Type, e.Op, e.Error, e.HTTPStatus))
	}
	return out
}

func has(events []string, want string) bool {
	for _, e := range events {
		if e == want {
			return true
		}
	}
	return false
}

// TestCoordinationDiagnosticsFromTheRealClient runs shunpike's own
// coordination client, as go.mod pins it, against a service that answers
// 503, 429 and 401, and requires the wrapper to classify each from what the
// client logs. A module update that changes the client's warnings, its error
// texts or its request timeouts fails here.
func TestCoordinationDiagnosticsFromTheRealClient(t *testing.T) {
	service := newCoordinationService(t)
	s, err := realClientSession(t, service)
	if err != nil {
		t.Fatalf("Run: %v", err)
	}
	// The first registration and netmap succeeded; nothing reports that, so
	// they are counted once they have ended without a warning.
	eventually(t, "the first successes being counted", 3*time.Second, func() bool {
		return s.registration.ok.Load() >= 1 && s.netmap.ok.Load() >= 1
	})
	if s.registration.failed.Load() != 0 || s.netmap.failed.Load() != 0 || s.d.last.Load() != nil {
		t.Fatalf("failures on a healthy service: %v, last error %+v", coordinationEvents(s), s.d.last.Load())
	}
	if got := s.registration.lastStatus.Load(); got != 204 {
		t.Errorf("registration last_status %d", got)
	}
	if got := s.netmap.lastStatus.Load(); got != 200 {
		t.Errorf("netmap last_status %d", got)
	}
	// Every request was told apart by its deadline: what the service saw is
	// what the wrapper counted, per kind.
	eventually(t, "attempts matching the service's requests", 3*time.Second, func() bool {
		return int(s.registration.attempts.Load()) == service.count("registration 0") &&
			int(s.netmap.attempts.Load()) == service.count("netmap 0") && service.count("netmap 0") >= 2
	})

	for _, c := range []struct {
		status     int
		retryAfter int64
		event      string
		code       errCode
	}{
		{503, 1, "coordination_error/%s/coordination_status/503", codeCoordinationStatus},
		{429, 1, "coordination_error/%s/coordination_status/429", codeCoordinationStatus},
		{401, 0, "ticket_rejected/%s/ticket_rejected/401", codeTicketRejected},
	} {
		rejectionsBefore := s.ticketRejections.Load()
		service.retryAfter.Store(c.retryAfter)
		service.answer.Store(int64(c.status))
		// The netmap loop fails at once; the registration loop at its next
		// refresh, a second later.
		for _, op := range []string{opNetmap, opRegistration} {
			want := fmt.Sprintf(c.event, op)
			eventually(t, want, 8*time.Second, func() bool { return has(coordinationEvents(s), want) })
			if got := s.counts(op).lastStatus.Load(); got != int64(c.status) {
				t.Errorf("%s last_status %d after %d", op, got, c.status)
			}
		}
		last := s.d.last.Load()
		if last == nil || last.Code != int(c.code) || last.HTTPStatus != c.status || !strings.Contains(last.Message, fmt.Sprintf("HTTP %d", c.status)) {
			t.Errorf("after %d: last error %+v", c.status, last)
		}
		if rejected := s.ticketRejections.Load() > rejectionsBefore; rejected != (c.status == 401) {
			t.Errorf("after %d: ticket rejections went from %d to %d", c.status, rejectionsBefore, s.ticketRejections.Load())
		}
	}
	if s.netmap.failed.Load() < 3 || s.registration.failed.Load() < 3 {
		t.Errorf("failures: netmap %d, registration %d", s.netmap.failed.Load(), s.registration.failed.Load())
	}

	// The service accepts again: the first success of each kind after the
	// failures is an event.
	okBefore := s.netmap.ok.Load()
	service.answer.Store(0)
	eventually(t, "recovery", 12*time.Second, func() bool {
		events := coordinationEvents(s)
		n := 0
		for _, e := range events {
			if e == "coordination_ok/netmap//200" {
				n++
			}
		}
		return n >= 2 && s.netmap.ok.Load() > okBefore && !s.netmap.failing.Load()
	})

	// Nothing the client logged went unrecognised, and no failure was counted
	// that the service did not cause: failures equal the refusals it sent.
	for _, e := range coordinationEvents(s) {
		if strings.HasPrefix(e, evEngineLog) {
			t.Errorf("a record of the client was not recognised: %v", coordinationEvents(s))
			break
		}
	}
	refused := func(op string) int {
		return service.count(op+" 503") + service.count(op+" 429") + service.count(op+" 401")
	}
	eventually(t, "failure counts matching the refusals", 3*time.Second, func() bool {
		return int(s.netmap.failed.Load()) == refused(opNetmap) && int(s.registration.failed.Load()) == refused(opRegistration)
	})
	eventually(t, "every request counted as a success or a failure", 3*time.Second, func() bool {
		n := &s.netmap
		return n.attempts.Load()-n.ok.Load()-n.failed.Load() <= 1 // at most the one in flight
	})
	for _, text := range []string{eventsOf(s), fmt.Sprint(s.d.last.Load())} {
		if strings.Contains(text, testTicket) {
			t.Errorf("the ticket is in %s", text)
		}
	}
}

// TestCoordinationStartFailureFromTheRealClient checks the error Run returns
// when the service refuses the first registration.
func TestCoordinationStartFailureFromTheRealClient(t *testing.T) {
	for status, want := range map[int]errCode{401: codeTicketRejected, 403: codeTicketRejected, 503: codeCoordinationStatus} {
		service := newCoordinationService(t)
		service.answer.Store(int64(status))
		s, err := realClientSession(t, service)
		if err == nil {
			t.Fatalf("%d: Run accepted a refused registration", status)
		}
		ce := s.coordinationStartFailure(err)
		if ce.code != want || ce.status != status {
			t.Errorf("%d: classified as %s with status %d from %q", status, ce.code, ce.status, err)
		}
		if s.registration.failed.Load() != 1 || s.registration.attempts.Load() != 1 || s.netmap.attempts.Load() != 0 {
			t.Errorf("%d: registration %d failed of %d, netmap attempts %d", status, s.registration.failed.Load(), s.registration.attempts.Load(), s.netmap.attempts.Load())
		}
		time.Sleep(settleDelay + 100*time.Millisecond) // the refused request must not turn into a success
		if s.registration.ok.Load() != 0 {
			t.Errorf("%d: a refused registration was counted as a success", status)
		}
		wantEvent := fmt.Sprintf("coordination_error/registration/%s/%d", want, status)
		if want == codeTicketRejected {
			wantEvent = fmt.Sprintf("ticket_rejected/registration/%s/%d", want, status)
		}
		if events := coordinationEvents(s); !has(events, wantEvent) {
			t.Errorf("%d: events %v", status, events)
		}
	}
}

func TestCoordinationFailureTexts(t *testing.T) {
	for text, want := range map[string]string{
		"registration: HTTP 401":                              "registration 401",
		"netmap: HTTP 503":                                    "netmap 503",
		"netmap: Get \"x\": context deadline exceeded":        "netmap 0",
		"registration: Post \"x\": EOF":                       "registration 0",
		"read registration: use of closed network connection": "registration 0",
		"apply netmap peers: duplicate":                       "netmap 0",
		"netmap: HTTP 503 and more":                           "netmap 0", // not the exact text: no status is read from it
		"something else":                                      " 0",
	} {
		op, status := coordinationFailure(errors.New(text))
		if got := fmt.Sprintf("%s %d", op, status); got != want {
			t.Errorf("%q read as %q, want %q", text, got, want)
		}
	}
	if coordinationError(opNetmap, 0, fmt.Errorf("netmap: %w", protocol.ErrInvalid)).code != codeCoordinationInvalid ||
		coordinationError(opNetmap, 0, errors.New("apply netmap peers: x")).code != codeCoordinationInvalid ||
		coordinationError(opRegistration, 0, fmt.Errorf("registration: request headers: %w", engine.ErrNoCredential)).code != codeTicketMissing ||
		coordinationError(opNetmap, 0, fmt.Errorf("netmap: %w", context.DeadlineExceeded)).code != codeCoordinationTimeout {
		t.Error("a failure without a status got the wrong code")
	}
}
