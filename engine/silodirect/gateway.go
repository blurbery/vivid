package main

import (
	"context"
	"crypto/subtle"
	"errors"
	"io"
	"log"
	"net/http"
	"net/http/httputil"
	"net/url"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

// The gateway is the loopback HTTP/1.1 server FFmpeg and libmpv read from. It
// checks every request (Host and token), removes the token and the saved base
// path, and sends the rest to the API host over the direct path. A transport
// failure becomes HTTP 421, the contract's "path is not ready" (rule 9), and
// it becomes one quickly: nothing here waits on a dead UDP path for long.

// Default limits. Each has a key in the vdc_start config; vdc.h documents them.
const (
	// defaultPathWait is how long a request waits for a direct path before it
	// is refused. A rebind drops the path for about a second, so a short wait
	// keeps a network change from turning into a 421.
	defaultPathWait = 3 * time.Second
	// defaultPathLossGrace is how long a request in flight survives without a
	// direct path while it waits on the API host for its headers or its next
	// bytes. A response the player is not reading (paused, cache full) waits on
	// nothing and is left alone. The engine drops the path 1.5 s
	// after the peer's last pong, so a dead peer fails a request within about
	// 3.5 s.
	defaultPathLossGrace = 2 * time.Second
	// defaultHeaderTimeout bounds the wait for response headers on a live
	// path. It is long because a server may hold a request while a transcode
	// starts; a dead path is caught by the path watch above, not by this.
	defaultHeaderTimeout = 30 * time.Second
	// defaultStallTimeout bounds one wait for the next body bytes on a live
	// path, so a stream that stops mid-body ends instead of blocking the
	// player forever. The time a player spends not reading does not count.
	defaultStallTimeout = 30 * time.Second

	tokenHeader = "X-Vdc-Token"
	errorHeader = "X-Vdc-Error"
)

type gatewayConfig struct {
	secret        string // hex token
	authority     string // "127.0.0.1:<port>"
	upstreamHost  string
	basePath      string
	pathWait      time.Duration
	pathLossGrace time.Duration
	headerTimeout time.Duration
	stallTimeout  time.Duration
}

// counters are the gateway's cumulative counts.
type counters struct {
	requests, active                                 atomic.Int64
	bytes                                            atomic.Int64
	status2xx, status3xx, status4xx, status5xx       atomic.Int64
	status421                                        atomic.Int64
	gateway421, upstream421                          atomic.Int64
	forbidden                                        atomic.Int64
	headerTimeouts, stallTimeouts, pathTimeouts      atomic.Int64
	pathNotReady                                     atomic.Int64
	retries, streamsAborted, clientAborts, transport atomic.Int64
	panics                                           atomic.Int64
}

type gateway struct {
	cfg      gatewayConfig
	upstream http.RoundTripper
	// pathState reports whether the path is direct now and, when it is not,
	// since when.
	pathState func() (direct bool, since time.Time)
	d         *diag
	n         *counters
	proxy     *httputil.ReverseProxy
}

func newGateway(cfg gatewayConfig, upstream http.RoundTripper, pathState func() (bool, time.Time), d *diag, n *counters) *gateway {
	g := &gateway{cfg: cfg, upstream: upstream, pathState: pathState, d: d, n: n}
	g.proxy = &httputil.ReverseProxy{
		Transport:     http.RoundTripper(roundTripFunc(g.roundTrip)),
		FlushInterval: -1, // write each read through: media and live manifests stream
		// The proxy's own log lines would name request URLs; the events carry
		// what matters, redacted.
		ErrorLog: log.New(io.Discard, "", 0),
		Rewrite: func(r *httputil.ProxyRequest) {
			r.Out.URL.Scheme, r.Out.URL.Host, r.Out.Host = "https", cfg.upstreamHost, cfg.upstreamHost
			r.Out.Header.Del(tokenHeader)
		},
		ModifyResponse: func(res *http.Response) error {
			g.countStatus(res.StatusCode)
			if res.StatusCode == http.StatusMisdirectedRequest {
				// The server's own "path is not ready" (rule 9) passes through.
				g.n.upstream421.Add(1)
				g.d.emit(event{Type: evGateway421, Op: "upstream", HTTPStatus: res.StatusCode, Detail: "the server answered 421"})
			}
			return nil
		},
		ErrorHandler: g.fail,
	}
	return g
}

type roundTripFunc func(*http.Request) (*http.Response, error)

func (f roundTripFunc) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

func (g *gateway) countStatus(code int) {
	switch {
	case code == http.StatusMisdirectedRequest:
		g.n.status421.Add(1)
	case code >= 500:
		g.n.status5xx.Add(1)
	case code >= 400:
		g.n.status4xx.Add(1)
	case code >= 300:
		g.n.status3xx.Add(1)
	case code >= 200:
		g.n.status2xx.Add(1)
	}
}

func (g *gateway) forbid(w http.ResponseWriter, reason string) {
	g.n.forbidden.Add(1)
	g.countStatus(http.StatusForbidden)
	g.d.emit(event{Type: evGatewayForbidden, Code: int(codeClientForbidden), Error: codeClientForbidden.String(), HTTPStatus: http.StatusForbidden, Detail: reason})
	w.Header().Set(errorHeader, codeClientForbidden.String())
	http.Error(w, "forbidden", http.StatusForbidden)
}

// ServeHTTP refuses a request without the right Host and token, then proxies.
// The Host check refuses DNS-rebinding pages; the token refuses other apps on
// the device. The token is the first path segment, so relative URLs in HLS
// manifests keep it, or the X-Vdc-Token header.
func (g *gateway) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	g.n.requests.Add(1)
	g.n.active.Add(1)
	defer g.n.active.Add(-1)
	defer func() {
		if v := recover(); v != nil {
			if v == http.ErrAbortHandler {
				panic(v) // the proxy's way of cutting a response short
			}
			g.n.panics.Add(1)
			g.d.emit(event{Type: evPanic, Code: int(codePanic), Error: codePanic.String(), Op: "gateway", Detail: panicText(v)})
			panic(http.ErrAbortHandler)
		}
	}()
	if r.Host != g.cfg.authority {
		g.forbid(w, "wrong Host")
		return
	}
	path, rawPath := r.URL.Path, r.URL.RawPath
	segment, rest := "", ""
	if strings.HasPrefix(path, "/") {
		segment, rest, _ = strings.Cut(path[1:], "/")
		if len(path) > 1+len(segment) {
			rest = "/" + rest
		}
	}
	switch {
	case subtle.ConstantTimeCompare([]byte(segment), []byte(g.cfg.secret)) == 1:
		path = rest
		rawPath = stripEscapedPrefix(rawPath, "/"+g.cfg.secret)
	case subtle.ConstantTimeCompare([]byte(r.Header.Get(tokenHeader)), []byte(g.cfg.secret)) == 1:
	default:
		g.forbid(w, "missing or wrong token")
		return
	}
	// The caller sends paths with the saved base URL's path already removed
	// (rule 4). A request that still carries it, such as an absolute path a
	// manifest names, loses it here.
	if g.cfg.basePath != "" {
		if rest, found := strings.CutPrefix(path, g.cfg.basePath); found && (rest == "" || rest[0] == '/') {
			path = rest
			rawPath = stripEscapedPrefix(rawPath, g.cfg.basePath)
		}
	}
	if path == "" {
		path, rawPath = "/", ""
	}
	r.URL.Path, r.URL.RawPath = path, rawPath
	g.proxy.ServeHTTP(w, r)
}

// stripEscapedPrefix removes from rawPath, the escaped form of a path, the
// segments that decode to prefix, keeping the rest exactly as it was escaped
// (`/%73ilo/a%2Fb` less `/silo` is `/a%2Fb`). An empty rawPath means the path
// needs no escaping and stays empty. When the segments don't match, the
// escaped form is dropped, so Go escapes the decoded path afresh.
func stripEscapedPrefix(rawPath, prefix string) string {
	if rawPath == "" {
		return ""
	}
	want := strings.Split(strings.TrimPrefix(prefix, "/"), "/")
	have := strings.Split(strings.TrimPrefix(rawPath, "/"), "/")
	if !strings.HasPrefix(rawPath, "/") || len(have) < len(want) {
		return ""
	}
	for i, segment := range want {
		decoded, err := url.PathUnescape(have[i])
		if err != nil || decoded != segment {
			return ""
		}
	}
	rest := have[len(want):]
	if len(rest) == 0 {
		return ""
	}
	return "/" + strings.Join(rest, "/")
}

// fail answers a request whose round trip failed. Every transport failure is
// 421, so it reads the same to the player as the server's own.
func (g *gateway) fail(w http.ResponseWriter, r *http.Request, err error) {
	code, _ := classify(err)
	if code == codeInternal {
		code = codeUpstreamTransport
	}
	if code == codeClientAborted {
		g.n.clientAborts.Add(1)
		return // nobody is left to answer
	}
	switch code {
	case codeUpstreamHeaderTimeout:
		g.n.headerTimeouts.Add(1)
	case codePathLost:
		g.n.pathTimeouts.Add(1)
	case codePathNotReady:
		g.n.pathNotReady.Add(1)
	case codeUpstreamTransport:
		g.n.transport.Add(1)
	}
	g.n.gateway421.Add(1)
	g.countStatus(http.StatusMisdirectedRequest)
	g.d.fail(err)
	g.d.emit(event{Type: evGateway421, Code: int(code), Error: code.String(), Op: r.Method, HTTPStatus: http.StatusMisdirectedRequest, Detail: detail(err)})
	w.Header().Set(errorHeader, code.String())
	w.Header().Set("Cache-Control", "no-store")
	http.Error(w, "direct path unavailable", http.StatusMisdirectedRequest)
}

// waitPath waits up to pathWait for a direct path.
func (g *gateway) waitPath(ctx context.Context) error {
	if direct, _ := g.pathState(); direct {
		return nil
	}
	// A limit turned off (0 here) waits for as long as the request lasts.
	var expired <-chan time.Time
	if g.cfg.pathWait > 0 {
		deadline := time.NewTimer(g.cfg.pathWait)
		defer deadline.Stop()
		expired = deadline.C
	}
	tick := time.NewTicker(20 * time.Millisecond)
	defer tick.Stop()
	for {
		select {
		case <-ctx.Done():
			return coded(codeClientAborted, ctx.Err())
		case <-expired:
			return codedf(codePathNotReady, "no direct path after %s", g.cfg.pathWait)
		case <-tick.C:
			if direct, _ := g.pathState(); direct {
				return nil
			}
		}
	}
}

// roundTrip sends one request over the direct path under a watch that ends it
// when the response headers are late, the body stalls, or the path is gone.
// A bodyless GET or HEAD that fails before any response is sent once more.
func (g *gateway) roundTrip(req *http.Request) (*http.Response, error) {
	if err := g.waitPath(req.Context()); err != nil {
		return nil, err
	}
	start := time.Now()
	retryable := (req.Method == http.MethodGet || req.Method == http.MethodHead) && (req.Body == nil || req.Body == http.NoBody)
	for attempt := 0; ; attempt++ {
		ctx, cancel := context.WithCancelCause(req.Context())
		w := g.watch(cancel)
		res, err := g.sendWatched(req.WithContext(ctx), w, cancel)
		if err == nil {
			w.headersArrived()
			res.Body = &watchedBody{rc: res.Body, w: w, g: g, ctx: ctx, cancel: cancel, method: req.Method}
			return res, nil
		}
		w.stop()
		cause := context.Cause(ctx)
		cancel(nil)
		var c *codedError
		switch {
		case errors.As(cause, &c):
			return nil, c
		case req.Context().Err() != nil:
			return nil, coded(codeClientAborted, req.Context().Err())
		}
		// One more try while the path is still direct and time remains: the
		// usual cause is a cached connection that died with the last network.
		if direct, _ := g.pathState(); retryable && attempt == 0 && direct && time.Since(start) < g.cfg.headerTimeout/2 {
			g.n.retries.Add(1)
			g.d.emit(event{Type: evGatewayRetry, Code: int(codeUpstreamTransport), Error: codeUpstreamTransport.String(), Op: req.Method, Detail: err.Error()})
			continue
		}
		return nil, coded(codeUpstreamTransport, err)
	}
}

// sendWatched sends req and, if the transport panics, stops its watcher and
// cancels its context before the panic goes on to ServeHTTP's recovery, so
// no watcher outlives a request that never got a response body.
func (g *gateway) sendWatched(req *http.Request, w *watcher, cancel context.CancelCauseFunc) (res *http.Response, err error) {
	defer func() {
		if v := recover(); v != nil {
			w.stop()
			cancel(nil)
			panic(v)
		}
	}()
	return g.upstream.RoundTrip(req)
}

// watcher ends one round trip by cancelling its context with a coded cause.
type watcher struct {
	g        *gateway
	cancel   context.CancelCauseFunc
	done     chan struct{}
	once     sync.Once
	body     atomic.Bool  // headers have arrived
	progress atomic.Int64 // UnixNano of the request's start or its last body bytes
	// reading is the UnixNano at which the read of the body now waiting on the
	// API host began, or 0 when none is: the proxy reads the next block only
	// after the player has taken the last one, so while the player is paused,
	// or its cache is full, nothing is being asked of the API host and
	// nothing can be late.
	reading atomic.Int64
}

func (g *gateway) watch(cancel context.CancelCauseFunc) *watcher {
	w := &watcher{g: g, cancel: cancel, done: make(chan struct{})}
	w.progress.Store(time.Now().UnixNano())
	go w.run()
	return w
}

func (w *watcher) headersArrived() {
	w.progress.Store(time.Now().UnixNano())
	w.body.Store(true)
}

func (w *watcher) stop() { w.once.Do(func() { close(w.done) }) }

func (w *watcher) run() {
	defer w.g.recoverGoroutine("gateway_watch")
	cfg := w.g.cfg
	period := 100 * time.Millisecond
	for _, d := range []time.Duration{cfg.pathLossGrace, cfg.headerTimeout, cfg.stallTimeout} {
		if d > 0 && d/4 < period {
			period = d / 4
		}
	}
	tick := time.NewTicker(max(period, time.Millisecond))
	defer tick.Stop()
	for {
		select {
		case <-w.done:
			return
		case now := <-tick.C:
			// How long the API host has kept us waiting: since the request
			// began, until its headers arrive, and afterwards since the read
			// that is pending began. Without a pending read the wait is the
			// player's, not the host's, and no limit applies.
			// The phase is read once, so the wait measured and the limit
			// applied to it belong to the same phase.
			body := w.body.Load()
			waitingSince := w.progress.Load()
			if body {
				if waitingSince = w.reading.Load(); waitingSince == 0 {
					continue
				}
			}
			idle := now.Sub(time.Unix(0, waitingSince))
			if direct, since := w.g.pathState(); !direct && cfg.pathLossGrace > 0 && now.Sub(since) >= cfg.pathLossGrace && idle >= cfg.pathLossGrace {
				w.cancel(codedf(codePathLost, "no direct path for %s and no data for %s", now.Sub(since).Round(time.Millisecond), idle.Round(time.Millisecond)))
				return
			}
			if !body && cfg.headerTimeout > 0 && idle >= cfg.headerTimeout {
				w.cancel(codedf(codeUpstreamHeaderTimeout, "no response headers after %s", idle.Round(time.Millisecond)))
				return
			}
			if body && cfg.stallTimeout > 0 && idle >= cfg.stallTimeout {
				w.cancel(codedf(codeUpstreamStall, "no response data for %s", idle.Round(time.Millisecond)))
				return
			}
		}
	}
}

// watchedBody counts the bytes of a response body and reports why it ended
// early.
type watchedBody struct {
	rc      io.ReadCloser
	w       *watcher
	g       *gateway
	ctx     context.Context
	cancel  context.CancelCauseFunc
	method  string
	n       int64
	failed  bool
	closing sync.Once
}

func (b *watchedBody) Read(p []byte) (int, error) {
	b.w.reading.Store(time.Now().UnixNano())
	n, err := b.rc.Read(p)
	b.w.reading.Store(0)
	if n > 0 {
		b.n += int64(n)
		b.g.n.bytes.Add(int64(n))
		b.w.progress.Store(time.Now().UnixNano())
	}
	if err != nil && err != io.EOF && !b.failed {
		b.failed = true
		err = b.aborted(err)
	}
	return n, err
}

// aborted records a body that ended early and returns the error to report.
func (b *watchedBody) aborted(err error) error {
	var c *codedError
	if cause := context.Cause(b.ctx); errors.As(cause, &c) {
		err = c
	} else if b.ctx.Err() != nil {
		// The player closed its connection; nothing went wrong.
		b.g.n.clientAborts.Add(1)
		return coded(codeClientAborted, err)
	} else {
		err = coded(codeUpstreamTransport, err)
	}
	code, _ := b.g.d.fail(err)
	switch code {
	case codeUpstreamStall:
		b.g.n.stallTimeouts.Add(1)
	case codePathLost:
		b.g.n.pathTimeouts.Add(1)
	case codeUpstreamTransport:
		b.g.n.transport.Add(1)
	}
	b.g.n.streamsAborted.Add(1)
	b.g.d.emit(event{Type: evGatewayAborted, Code: int(code), Error: code.String(), Op: b.method, Bytes: b.n, Detail: detail(err)})
	return err
}

func (b *watchedBody) Close() error {
	var err error
	b.closing.Do(func() {
		b.w.stop()
		err = b.rc.Close()
		b.cancel(nil)
	})
	return err
}

// recoverGoroutine keeps a panic in one of the gateway's goroutines from
// ending the app: it is counted and recorded instead.
func (g *gateway) recoverGoroutine(where string) {
	if v := recover(); v != nil {
		g.n.panics.Add(1)
		g.d.emit(event{Type: evPanic, Code: int(codePanic), Error: codePanic.String(), Op: where, Detail: panicText(v)})
	}
}
