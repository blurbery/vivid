package main

import (
	"context"
	"crypto/rand"
	"crypto/tls"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"io"
	"log"
	"log/slog"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"os"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"time"

	"github.com/darthShadow/shunpike/coordination/protocol"
	"github.com/darthShadow/shunpike/engine"
	"github.com/darthShadow/shunpike/engine/coordclient"
	"github.com/darthShadow/shunpike/engine/peerhttp3"
)

const ticketHeader = "Silo-Signaling-Ticket"

// gatewayProbeTimeout bounds checkGateway's loopback connection, which a live
// or a dead listener answers at once.
const gatewayProbeTimeout = 250 * time.Millisecond

// gatewayDial is net.DialTimeout, replaced in tests.
var gatewayDial = net.DialTimeout

// config is the vdc_start JSON. vdc.h documents every key; unknown keys are
// ignored, so an older framework accepts a newer app's config.
type config struct {
	CoordinationURL  string   `json:"coordination_url"`
	Ticket           string   `json:"ticket"`
	PrivateKey       string   `json:"private_key"`
	APINodeKey       string   `json:"api_node_key"`
	TLSPin           string   `json:"tls_pin"`
	STUNServers      []string `json:"stun_servers"`
	UpstreamHost     string   `json:"upstream_host"`
	BasePath         string   `json:"base_path"`
	ACKDecimation    bool     `json:"ack_decimation"`
	ReceiveWindowMiB uint64   `json:"receive_window_mib"`
	StartTimeoutMS   int      `json:"start_timeout_ms"`
	StaticNetwork    bool     `json:"static_network"`
	DebugLog         bool     `json:"debug_log"`

	PathWaitMS              int `json:"path_wait_ms"`
	PathLossGraceMS         int `json:"path_loss_grace_ms"`
	ResponseHeaderTimeoutMS int `json:"response_header_timeout_ms"`
	BodyStallTimeoutMS      int `json:"body_stall_timeout_ms"`

	// TestCAPEM is read only by builds with the vdctest tag.
	TestCAPEM string `json:"test_ca_pem"`
}

// directEngine is what the wrapper uses of the shunpike engine.
type directEngine interface {
	Path(protocol.NodeKey) engine.PathStatus
	Ready(context.Context, protocol.NodeKey) error
	LocalPort() uint16
	Counters() engine.Counters
	Endpoints() ([]engine.Endpoint, error)
	PublicKey() protocol.NodeKey
	Rebind()
	Close() error
}

// backend is the engine and the transport to the API host over it.
type backend struct {
	engine    directEngine
	upstream  http.RoundTripper
	closeIdle func()
	close     func() error
}

// connect builds a session's backend. The real one starts a shunpike engine
// and its coordination client; tests supply their own.
type connect func(ctx context.Context, s *session, c config, api protocol.NodeKey, policy peerhttp3.Policy) (backend, error)

type session struct {
	id      int64
	started time.Time
	cancel  context.CancelFunc
	d       *diag
	n       *counters
	b       backend
	api     protocol.NodeKey
	static  bool

	listener net.Listener
	server   *http.Server
	port     int

	ticket atomic.Pointer[string]

	registration, netmap opCounts
	signalOpens          atomic.Int64
	signalCloses         atomic.Int64
	signalFailed         atomic.Int64
	signalLastStatus     atomic.Int64
	signalConnected      atomic.Int64
	ticketRejections     atomic.Int64
	ticketUpdates        atomic.Int64
	networkChanges       atomic.Int64

	// Path watch.
	pathMu        sync.Mutex
	path          engine.PathStatus
	via           string
	notDirectAt   time.Time // since when the path has not been direct
	pathChanges   int64
	reconnects    int64
	everDirect    bool
	lastChange    time.Time
	firstReady    atomic.Int64 // ms from start to the first successful vdc_ready; -1 before
	ready         atomic.Bool
	closeOnce     sync.Once
	stopped       atomic.Bool
	gatewayDown   atomic.Bool // the gateway stopped listening while running
	pathWatchDone chan struct{}
}

func (s *session) headers(context.Context) (http.Header, error) {
	t := s.ticket.Load()
	if t == nil || *t == "" {
		return nil, engine.ErrNoCredential
	}
	return http.Header{ticketHeader: {*t}}, nil
}

// guard keeps a panic in a goroutine the wrapper started from ending the app.
func (s *session) guard(where string) {
	if v := recover(); v != nil {
		s.n.panics.Add(1)
		e := event{Type: evPanic, Code: int(codePanic), Error: codePanic.String(), Op: where, Detail: panicText(v)}
		s.d.emit(e)
		e.Session, e.Detail = s.id, cleanEverywhere(e.Detail)
		lifecycle.add(e)
	}
}

// engineConfig is the shunpike configuration of a session. PortMapping is
// never set: UPnP, NAT-PMP and PCP probes talk to the local gateway, which
// needs the iOS local-network permission, and no config key turns it on.
func engineConfig(c config, key engine.NodePrivate, logger *slog.Logger, dial func(context.Context, string) (net.Conn, error)) engine.Config {
	return engine.Config{
		PrivateKey:    key,
		STUNServers:   c.STUNServers,
		PortMapping:   false,
		StaticNetwork: c.StaticNetwork,
		Logger:        logger,
		Signaling:     &engine.Signaling{RegionID: 0, Dial: dial},
	}
}

// maxLimitMS is the largest millisecond limit a config may set: a day, far
// past any wait that makes sense and far inside time.Duration.
const maxLimitMS = 24 * 60 * 60 * 1000

// maxReceiveWindowMiB is the largest receive window Silo advises.
const maxReceiveWindowMiB = 128

func durationOr(ms int, fallback time.Duration) time.Duration {
	switch {
	case ms > 0:
		return time.Duration(ms) * time.Millisecond
	case ms < 0:
		return 0 // off
	}
	return fallback
}

// plainHTTPSURL reports whether raw is an absolute https URL with a host and
// nothing that could carry a credential or change the request: no user
// information, query or fragment.
func plainHTTPSURL(raw string) bool {
	u, err := url.Parse(raw)
	switch {
	case err != nil, u.Scheme != "https", u.Hostname() == "":
		return false
	case u.User != nil, u.RawQuery != "", u.ForceQuery, u.Fragment != "":
		return false
	}
	return true
}

// start validates c, builds the backend and opens the gateway.
func start(id int64, c config, red *redactor, dial connect) (rs *session, _ map[string]any, retErr error) {
	if !plainHTTPSURL(c.CoordinationURL) {
		return nil, nil, codedf(codeInvalidConfig, "coordination_url must be an absolute https URL without user information, query or fragment")
	}
	rawKey, err := base64.StdEncoding.DecodeString(c.PrivateKey)
	if err != nil || len(rawKey) != 32 {
		return nil, nil, codedf(codeInvalidConfig, "private_key must be 32 bytes of base64")
	}
	var api protocol.NodeKey
	if err := api.UnmarshalText([]byte(c.APINodeKey)); err != nil || api.IsZero() {
		return nil, nil, codedf(codeInvalidConfig, "api_node_key must be nodekey:<64 hex>")
	}
	if pin, err := base64.StdEncoding.DecodeString(c.TLSPin); err != nil || len(pin) != 32 {
		return nil, nil, codedf(codeInvalidConfig, "tls_pin must be a base64 SHA-256 digest")
	}
	// Limits are checked before they become durations or byte counts, so a
	// number too large for either can't wrap into a different value.
	for name, ms := range map[string]int{
		"start_timeout_ms": c.StartTimeoutMS, "path_wait_ms": c.PathWaitMS, "path_loss_grace_ms": c.PathLossGraceMS,
		"response_header_timeout_ms": c.ResponseHeaderTimeoutMS, "body_stall_timeout_ms": c.BodyStallTimeoutMS,
	} {
		if ms > maxLimitMS {
			return nil, nil, codedf(codeInvalidConfig, "%s must be at most %d", name, maxLimitMS)
		}
	}
	if c.ReceiveWindowMiB < 0 || c.ReceiveWindowMiB > maxReceiveWindowMiB {
		return nil, nil, codedf(codeInvalidConfig, "receive_window_mib must be from 0 to %d", maxReceiveWindowMiB)
	}
	policy := peerhttp3.DefaultClientPolicy()
	policy.ACKDecimation = c.ACKDecimation
	if c.ReceiveWindowMiB != 0 {
		policy.MaxStreamReceiveWindow = c.ReceiveWindowMiB << 20
	}
	if err := policy.Validate(); err != nil {
		return nil, nil, coded(codeInvalidConfig, err)
	}
	if c.UpstreamHost == "" {
		c.UpstreamHost = "peer.invalid"
	}
	if !plainHost.MatchString(c.UpstreamHost) {
		return nil, nil, codedf(codeInvalidConfig, "upstream_host must be a host name or an IP address, with an optional port")
	}
	basePath := strings.TrimRight(c.BasePath, "/")
	if basePath != "" && !strings.HasPrefix(basePath, "/") {
		return nil, nil, codedf(codeInvalidConfig, "base_path must start with /")
	}
	var token [16]byte
	if _, err := rand.Read(token[:]); err != nil {
		return nil, nil, coded(codeInternal, err)
	}
	secret := hex.EncodeToString(token[:])

	ctx, cancel := context.WithCancel(context.Background())
	s := &session{started: time.Now(), cancel: cancel, d: newDiag(), n: &counters{}, api: api, static: c.StaticNetwork,
		via: viaNone, path: engine.PathStatus{Class: engine.PathNone}, pathWatchDone: make(chan struct{})}
	s.notDirectAt = s.started
	s.firstReady.Store(-1)
	s.d.red = red
	s.d.red.add(secret)
	s.ticket.Store(&c.Ticket)
	s.id, s.d.id = id, id
	// Anything but a completed start, a panic included, closes what was
	// opened so far.
	completed := false
	defer func() {
		if !completed {
			s.close()
			if retErr != nil {
				rs = s // closed, but its events say why
			}
		}
	}()

	s.b, err = dial(ctx, s, c, api, policy)
	if err != nil {
		return nil, nil, err
	}

	s.listener, err = net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return nil, nil, coded(codeGatewayListen, err)
	}
	s.port = s.listener.Addr().(*net.TCPAddr).Port
	authority := "127.0.0.1:" + strconv.Itoa(s.port)
	g := newGateway(gatewayConfig{
		secret: secret, authority: authority, upstreamHost: c.UpstreamHost, basePath: basePath,
		pathWait:      durationOr(c.PathWaitMS, defaultPathWait),
		pathLossGrace: durationOr(c.PathLossGraceMS, defaultPathLossGrace),
		headerTimeout: durationOr(c.ResponseHeaderTimeoutMS, defaultHeaderTimeout),
		stallTimeout:  durationOr(c.BodyStallTimeoutMS, defaultStallTimeout),
	}, s.b.upstream, s.pathState, s.d, s.n)
	s.server = &http.Server{
		Handler:           g,
		ReadHeaderTimeout: 10 * time.Second,
		IdleTimeout:       60 * time.Second,
		// The server's own log lines would name client addresses and panics
		// the handler has already recorded.
		ErrorLog: log.New(io.Discard, "", 0),
	}
	s.samplePath()
	go func() {
		defer s.guard("gateway_serve")
		err := s.server.Serve(s.listener)
		if !s.stopped.Load() {
			s.gatewayClosed(err)
		}
	}()
	go func() {
		defer close(s.pathWatchDone)
		defer s.guard("path_watch")
		s.watchPath(ctx)
	}()
	completed = true
	return s, map[string]any{
		"port":     s.port,
		"token":    secret,
		"base_url": "http://" + authority + "/" + secret,
		"node_key": s.b.engine.PublicKey().String(),
	}, nil
}

func (s *session) close() {
	s.closeOnce.Do(func() {
		s.stopped.Store(true)
		s.cancel()
		// The server closes the listeners it serves; one it hasn't taken
		// yet is closed directly.
		if s.server != nil {
			_ = s.server.Close()
		}
		if s.listener != nil {
			_ = s.listener.Close()
		}
		if s.b.close != nil {
			_ = s.b.close()
		}
	})
}

// checkGateway finds a listener the system has reclaimed. Serve does not
// return then: the socket is dead, but Go's poller is never told. A refused
// connection to it is the proof; closing the listener makes Serve return,
// and gatewayClosed reports it. Any other outcome says nothing about the
// listener, so it changes nothing.
func (s *session) checkGateway() {
	if s.listener == nil || s.stopped.Load() || s.gatewayDown.Load() {
		return
	}
	c, err := gatewayDial("tcp4", s.listener.Addr().String(), gatewayProbeTimeout)
	if err == nil {
		_ = c.Close()
		return
	}
	if !errors.Is(err, syscall.ECONNREFUSED) || s.stopped.Load() {
		return
	}
	s.gatewayClosed(errors.New("the system closed the listener"))
	_ = s.listener.Close()
}

// gatewayClosed records that the gateway stopped listening while the session
// was running, as when the system reclaims the sockets of a suspended app.
// The base URL is dead from then on: the session reports that it is not
// ready, so the app stops handing the gateway out, stops it and starts anew.
func (s *session) gatewayClosed(err error) {
	if err == nil {
		err = errors.New("the listener closed")
	}
	if s.gatewayDown.Swap(true) {
		return // reported already
	}
	s.ready.Store(false)
	ce := coded(codeGatewayClosed, err)
	s.d.failCause(opGateway, ce)
	s.d.emit(event{Type: evGatewayClosed, Code: int(codeGatewayClosed), Error: codeGatewayClosed.String(), ElapsedMS: time.Since(s.started).Milliseconds(), Detail: detail(ce)})
}

// Path classes as vdc_path and the status report them.
const (
	viaNone       = "none"
	viaDirect     = "direct"
	viaMappedPort = "direct_mapped_port"
	viaRelayed    = "relayed"
)

// via says how the path was reached. A direct path counts as reached through a
// mapped port when the engine registered a router-mapped address of its own.
// This build never asks a router for one (PortMapping is off), so it reports
// "direct"; the value exists so the status keeps its meaning if that changes.
func via(p engine.PathStatus, e directEngine) string {
	switch p.Class {
	case engine.PathRelayed:
		return viaRelayed
	case engine.PathDirect:
		if endpoints, err := e.Endpoints(); err == nil {
			for _, ep := range endpoints {
				if ep.Source == engine.SourcePortMapped {
					return viaMappedPort
				}
			}
		}
		return viaDirect
	}
	return viaNone
}

// scope names the kind of address the peer was reached at.
func scope(a netip.AddrPort) string {
	if !a.IsValid() {
		return ""
	}
	ip := a.Addr().Unmap()
	switch {
	case ip.IsLoopback():
		return "loopback"
	case ip.IsLinkLocalUnicast():
		return "link_local"
	case ip.IsPrivate():
		return "private"
	case netip.MustParsePrefix("100.64.0.0/10").Contains(ip):
		return "cgnat"
	}
	return "public"
}

const pathWatchPeriod = 250 * time.Millisecond

func (s *session) watchPath(ctx context.Context) {
	tick := time.NewTicker(pathWatchPeriod)
	defer tick.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-tick.C:
			s.samplePath()
		}
	}
}

// samplePath reads the engine's path and records a change.
//
// The engine is read under pathMu, so samples are applied in the order they
// were taken: an older sample can't overwrite a newer one.
func (s *session) samplePath() engine.PathStatus {
	s.pathMu.Lock()
	defer s.pathMu.Unlock()
	p := s.b.engine.Path(s.api)
	v := via(p, s.b.engine)
	now := time.Now()
	old, oldVia := s.path, s.via
	s.path, s.via = p, v
	if p.Class != old.Class || v != oldVia {
		s.pathChanges++
		s.lastChange = now
		if p.Class == engine.PathDirect {
			if s.everDirect {
				s.reconnects++
			}
			s.everDirect = true
		} else {
			s.ready.Store(false)
			if old.Class == engine.PathDirect || s.notDirectAt.IsZero() {
				s.notDirectAt = now
			}
		}
		s.d.emit(event{Type: evPathChange, Path: string(p.Class), Via: v, Endpoint: endpointText(p.Endpoint), ElapsedMS: now.Sub(s.started).Milliseconds()})
	} else if p.Endpoint != old.Endpoint {
		s.d.emit(event{Type: evEndpointChange, Path: string(p.Class), Via: v, Endpoint: endpointText(p.Endpoint)})
	}
	return p
}

func endpointText(a netip.AddrPort) string {
	if !a.IsValid() {
		return ""
	}
	return a.String()
}

// pathState is the gateway's view: whether the path is direct and, when it is
// not, since when.
func (s *session) pathState() (bool, time.Time) {
	s.pathMu.Lock()
	defer s.pathMu.Unlock()
	return s.path.Class == engine.PathDirect, s.notDirectAt
}

// plainHost is a host name, an IPv4 address or a bracketed IPv6 address, with
// an optional port: nothing that could carry a path, credentials, a space or
// a control character into the request sent to the API host.
var plainHost = regexp.MustCompile(`^([A-Za-z0-9]([A-Za-z0-9.-]{0,252}[A-Za-z0-9])?|\[[0-9A-Fa-f:.]{2,45}\])(:[0-9]{1,5})?$`)

var handshakeStatus = regexp.MustCompile(`status code \d+ but got (\d{3})`)

// signalDialer wraps the engine's WebSocket dialer to record every attempt and
// every stream that opens and closes.
func (s *session) signalDialer(tlsConfig *tls.Config) func(context.Context, string) (net.Conn, error) {
	dial := engine.WebSocketDialer(tlsConfig, s.headers)
	return func(ctx context.Context, target string) (net.Conn, error) {
		started := time.Now()
		c, err := dial(ctx, target)
		if err != nil {
			// The engine dials before the first netmap has named the signaling
			// URL, and while the session closes; neither is a failure.
			if target == "" || (ctx.Err() != nil && s.stopped.Load()) {
				return nil, err
			}
			status := 0
			if m := handshakeStatus.FindStringSubmatch(err.Error()); m != nil {
				status, _ = strconv.Atoi(m[1])
			}
			s.signalFailed.Add(1)
			s.signalLastStatus.Store(int64(status))
			code := codeSignalFailed
			switch {
			case status == http.StatusUnauthorized || status == http.StatusForbidden:
				code = codeTicketRejected
				s.ticketRejections.Add(1)
			case errors.Is(err, engine.ErrNoCredential):
				code = codeTicketMissing
			}
			ce := &codedError{code: code, status: status, err: err}
			s.d.failCause(opSignal, ce)
			typ := evSignalError
			if code == codeTicketRejected {
				typ = evTicketRejected
			}
			s.d.emit(event{Type: typ, Code: int(code), Error: code.String(), Op: opSignal, HTTPStatus: status, ElapsedMS: time.Since(started).Milliseconds(), Detail: err.Error()})
			return nil, err
		}
		s.signalOpens.Add(1)
		s.signalConnected.Add(1)
		s.signalLastStatus.Store(http.StatusSwitchingProtocols)
		s.d.clearCause(opSignal)
		s.d.emit(event{Type: evSignalOpen, Op: opSignal, HTTPStatus: http.StatusSwitchingProtocols, ElapsedMS: time.Since(started).Milliseconds()})
		return &signalConn{Conn: c, s: s, opened: time.Now()}, nil
	}
}

type signalConn struct {
	net.Conn
	s      *session
	opened time.Time
	once   sync.Once
}

func (c *signalConn) Close() error {
	c.once.Do(func() {
		c.s.signalCloses.Add(1)
		c.s.signalConnected.Add(-1)
		c.s.d.emit(event{Type: evSignalClose, Op: opSignal, ElapsedMS: time.Since(c.opened).Milliseconds()})
	})
	return c.Conn.Close()
}

// engineLog turns the engine's warnings and errors into events and copies
// every line, redacted, to stderr when debug_log is on.
type engineLog struct {
	s     *session
	debug slog.Handler
}

func (l engineLog) Enabled(_ context.Context, lv slog.Level) bool {
	return lv >= slog.LevelWarn || l.debug != nil
}

func (l engineLog) Handle(ctx context.Context, r slog.Record) error {
	if r.Level >= slog.LevelWarn {
		// The coordination client's two warnings become coordination events,
		// with a code and a status; anything else is listed as it was logged.
		if !l.s.coordinationWarning(r) {
			msg := r.Message
			r.Attrs(func(a slog.Attr) bool { msg += " " + a.String(); return true })
			l.s.d.emit(event{Type: evEngineLog, Op: strings.ToLower(r.Level.String()), Detail: msg})
		}
	}
	if l.debug != nil {
		return l.debug.Handle(ctx, r)
	}
	return nil
}

func (l engineLog) WithAttrs([]slog.Attr) slog.Handler { return l }
func (l engineLog) WithGroup(string) slog.Handler      { return l }

// redactingWriter passes each write through the session's redactor.
type redactingWriter struct {
	w   io.Writer
	red *redactor
}

func (w redactingWriter) Write(p []byte) (int, error) {
	if _, err := io.WriteString(w.w, w.red.scrub(string(p), 0)+"\n"); err != nil {
		return 0, err
	}
	return len(p), nil
}

// connectEngine is the real backend: a shunpike engine registered with the
// server's coordination service, and an HTTP/3 transport to the API host.
func connectEngine(ctx context.Context, s *session, c config, api protocol.NodeKey, policy peerhttp3.Policy) (_ backend, retErr error) {
	// Coordination and signaling use system trust (contract rule 3); testTLS
	// adds another CA only in a build with the vdctest tag.
	tlsConfig, err := testTLS(c)
	if err != nil {
		return backend{}, coded(codeInvalidConfig, err)
	}
	h := engineLog{s: s}
	if c.DebugLog {
		h.debug = slog.NewTextHandler(redactingWriter{os.Stderr, s.d.red}, &slog.HandlerOptions{Level: slog.LevelDebug})
	}
	logger := slog.New(h)

	rawKey, _ := base64.StdEncoding.DecodeString(c.PrivateKey)
	var priv [32]byte
	copy(priv[:], rawKey)
	eng, err := engine.New(ctx, engineConfig(c, engine.NodePrivateFromBytes(priv), logger, s.signalDialer(tlsConfig)))
	if err != nil {
		return backend{}, coded(codeEngineStart, err)
	}
	defer func() {
		if retErr != nil {
			_ = eng.Close()
		}
	}()

	timeout := time.Duration(c.StartTimeoutMS) * time.Millisecond
	if timeout <= 0 {
		timeout = 15 * time.Second
	}
	// Run returns after the first registration and netmap, and its workers
	// live until ctx ends, so the timeout cannot be a child context.
	runErr := make(chan error, 1)
	go func() {
		defer func() {
			if v := recover(); v != nil {
				s.n.panics.Add(1)
				s.d.emit(event{Type: evPanic, Code: int(codePanic), Error: codePanic.String(), Op: "coordination_start", Detail: panicText(v)})
				runErr <- codedf(codePanic, "coordination start: %s", panicText(v))
			}
		}()
		runErr <- coordclient.Run(ctx, coordclient.Options{BaseURL: c.CoordinationURL, TLSConfig: tlsConfig, Headers: s.coordinationHeaders, Logger: logger}, eng)
	}()
	select {
	case err := <-runErr:
		if err != nil {
			var ce *codedError
			if errors.As(err, &ce) {
				return backend{}, ce
			}
			return backend{}, s.coordinationStartFailure(err)
		}
	case <-time.After(timeout):
		return backend{}, codedf(codeCoordinationTimeout, "no registration and netmap after %s", timeout)
	}

	transport := &peerhttp3.Transport{Engine: eng, Policy: policy, Resolve: func(string) (protocol.NodeKey, string, bool) {
		return api, c.TLSPin, true
	}}
	return backend{
		engine:    eng,
		upstream:  transport,
		closeIdle: transport.CloseIdleConnections,
		close: func() error {
			return errors.Join(transport.Close(), eng.Close())
		},
	}, nil
}
