package main

import (
	"context"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"runtime"
	"runtime/debug"
	"sync"
	"time"

	"github.com/darthShadow/shunpike/coordination/protocol"
	"github.com/darthShadow/shunpike/engine"
)

// The C API's behaviour in plain Go, so `go test` covers it: the exported
// functions in vdc.go only convert arguments and results.

const (
	// wrapperVersion is the version of this wrapper and its C API. It follows
	// semantic versioning: the C API only ever grows within a major version.
	wrapperVersion = "1.0.0"
	// apiLevel counts additive revisions of the C API (vdc.h).
	apiLevel = 1
	// statusSchema is the version of the vdc_status and vdc_events JSON.
	statusSchema = 1
)

// protocolRevisions lists every direct protocol revision this engine speaks.
// The app compares the server's protocol_revision with each entry for exact
// equality and uses direct only on a match.
func protocolRevisions() []string { return []string{protocol.Revision} }

var (
	mu       sync.Mutex
	sessions = map[int64]*session{}
	nextID   int64
	// lastStart is the outcome of the most recent failed vdc_start.
	lastStart *lastError
)

func lookup(h int64) *session {
	mu.Lock()
	defer mu.Unlock()
	return sessions[h]
}

func panicText(v any) string {
	if err, ok := v.(error); ok {
		return err.Error()
	}
	return fmt.Sprint(v)
}

// redactors holds the redactor of every session that is starting or running,
// so a text that belongs to no one session, such as a panic's, loses every
// secret the process knows.
var (
	redactorsMu sync.Mutex
	redactors   = map[*redactor]struct{}{}
)

func track(r *redactor) {
	redactorsMu.Lock()
	defer redactorsMu.Unlock()
	redactors[r] = struct{}{}
}

func untrack(r *redactor) {
	redactorsMu.Lock()
	defer redactorsMu.Unlock()
	delete(redactors, r)
}

func cleanEverywhere(s string) string {
	redactorsMu.Lock()
	all := make([]*redactor, 0, len(redactors))
	for r := range redactors {
		all = append(all, r)
	}
	redactorsMu.Unlock()
	for _, r := range all {
		s = r.scrub(s, 0)
	}
	return (*redactor)(nil).clean(s)
}

// recovered turns a panic at an exported boundary into a lifecycle event, so
// a Go panic on the caller's thread returns an error instead of ending the
// app. A panic on a goroutine a library started cannot be caught here.
func recovered(where string, v any) {
	lifecycle.add(event{Type: evPanic, Code: int(codePanic), Error: codePanic.String(), Op: where, Detail: cleanEverywhere(panicText(v))})
}

type versionInfo struct {
	VDC               string   `json:"vdc"`
	API               int      `json:"api"`
	StatusSchema      int      `json:"status_schema"`
	ProtocolRevisions []string `json:"protocol_revisions"`
	Shunpike          string   `json:"shunpike"`
	QUICGo            string   `json:"quic_go"`
	Tailscale         string   `json:"tailscale"`
	Go                string   `json:"go"`
	Build             string   `json:"build"`
}

var versionOnce = sync.OnceValue(func() versionInfo {
	v := versionInfo{VDC: wrapperVersion, API: apiLevel, StatusSchema: statusSchema, ProtocolRevisions: protocolRevisions(),
		Go: runtime.Version(), Build: buildKind}
	if info, ok := debug.ReadBuildInfo(); ok {
		for _, m := range info.Deps {
			version := m.Version
			if m.Replace != nil {
				version = m.Replace.Version
			}
			switch m.Path {
			case "github.com/darthShadow/shunpike":
				v.Shunpike = version
			case "github.com/quic-go/quic-go":
				v.QUICGo = version
			case "tailscale.com":
				v.Tailscale = version
			}
		}
	}
	return v
})

func apiVersion() string {
	b, _ := json.Marshal(versionOnce())
	return string(b)
}

// apiStart starts a session. It returns the handle and the result JSON, or 0
// and an error message that begins with the error code's name.
func apiStart(configJSON string, dial connect) (id int64, out string) {
	began := time.Now()
	fail := func(s *session, err error) (int64, string) {
		code, status := classify(err)
		msg := noteStartFailure(err)
		if s != nil {
			// The failed session's own events explain the failure; keep them,
			// with the times they happened.
			for _, e := range s.d.events.since(0).Events {
				lifecycle.addCopy(e)
			}
		}
		lifecycle.add(event{Type: evStartFailed, Code: int(code), Error: code.String(), HTTPStatus: status, ElapsedMS: time.Since(began).Milliseconds(), Detail: cleanEverywhere(detail(err))})
		return 0, msg
	}
	// The config's secrets reach the redactors before anything can fail with
	// them in its text, and stay there until the failure has been reported.
	red := &redactor{}
	track(red)
	started := false
	defer func() {
		if !started {
			untrack(red)
		}
	}()
	var s *session
	defer func() {
		if v := recover(); v != nil {
			recovered("vdc_start", v)
			if s != nil {
				s.close()
			}
			id, out = fail(nil, codedf(codePanic, "vdc_start: %s", panicText(v)))
		}
	}()
	var c config
	if err := json.Unmarshal([]byte(configJSON), &c); err != nil {
		// The decoder's message can quote the input, which holds the ticket
		// and the private key.
		return fail(nil, codedf(codeInvalidConfig, "config is not valid JSON"))
	}
	red.add(c.PrivateKey)
	if raw, err := base64.StdEncoding.DecodeString(c.PrivateKey); err == nil {
		red.add(hex.EncodeToString(raw))
	}
	red.addTicket(c.Ticket)
	mu.Lock()
	nextID++
	id = nextID
	mu.Unlock()
	var info map[string]any
	var err error
	s, info, err = start(id, c, red, dial)
	if err != nil {
		return fail(s, err)
	}
	started = true
	mu.Lock()
	sessions[id] = s
	mu.Unlock()
	e := event{Type: evStart, ElapsedMS: time.Since(began).Milliseconds(), Detail: fmt.Sprintf("gateway on port %d, engine on UDP port %d", s.port, s.b.engine.LocalPort())}
	s.d.emit(e)
	e.Session = id
	lifecycle.add(e)
	b, _ := json.Marshal(info)
	return id, string(b)
}

// noteStartFailure makes err the failed start vdc_last_start_error returns,
// and returns its redacted message.
func noteStartFailure(err error) string {
	code, status := classify(err)
	msg := cleanEverywhere(err.Error())
	mu.Lock()
	lastStart = &lastError{Code: int(code), Name: code.String(), Message: msg, HTTPStatus: status, TimeMS: time.Now().UnixMilli()}
	mu.Unlock()
	return msg
}

func apiLastStartError() string {
	mu.Lock()
	defer mu.Unlock()
	if lastStart == nil {
		return "null"
	}
	b, _ := json.Marshal(lastStart)
	return string(b)
}

func apiSetTicket(h int64, ticket string) (ok int32) {
	defer func() {
		if v := recover(); v != nil {
			recovered("vdc_set_ticket", v)
			ok = 0
		}
	}()
	s := lookup(h)
	if s == nil {
		return 0
	}
	s.d.red.addTicket(ticket)
	s.ticket.Store(&ticket)
	s.ticketUpdates.Add(1)
	s.d.emit(event{Type: evTicketUpdated})
	return 1
}

func apiReady(h int64, timeoutMS int32) (ok int32) {
	defer func() {
		if v := recover(); v != nil {
			recovered("vdc_ready", v)
			ok = 0
		}
	}()
	s := lookup(h)
	if s == nil {
		return 0
	}
	began := time.Now()
	s.checkGateway()
	if s.gatewayDown.Load() {
		return 0 // a direct path is no use without the gateway; gateway_closed is the session's error
	}
	ctx, cancel := context.WithTimeout(context.Background(), time.Duration(max(timeoutMS, 0))*time.Millisecond)
	defer cancel()
	if err := s.b.engine.Ready(ctx, s.api); err != nil {
		code := codeReadyTimeout
		if s.stopped.Load() {
			code = codeStopped
		}
		ce := coded(code, err)
		s.d.fail(ce)
		s.ready.Store(false)
		// The status's "error" is now this timeout. What the path was waiting
		// for stays in "cause", and the event names it.
		e := event{Type: evReadyTimeout, Code: int(code), Error: code.String(), ElapsedMS: time.Since(began).Milliseconds(), Detail: detail(ce)}
		if c := s.d.cause.Load(); c != nil {
			e.Cause, e.CauseCode = c.Name, c.Code
		}
		s.d.emit(e)
		return 0
	}
	if s.gatewayDown.Load() {
		// The gateway closed while this waited: a path is no use without
		// it, and gateway_closed stays the session's error and cause.
		s.ready.Store(false)
		return 0
	}
	s.d.clearCause("")
	p := s.samplePath()
	if s.firstReady.CompareAndSwap(-1, time.Since(s.started).Milliseconds()) || !s.ready.Load() {
		s.d.emit(event{Type: evReady, Path: string(p.Class), Endpoint: endpointText(p.Endpoint), ElapsedMS: time.Since(began).Milliseconds()})
	}
	s.ready.Store(true)
	return 1
}

func apiPath(h int64) (out string) {
	defer func() {
		if v := recover(); v != nil {
			recovered("vdc_path", v)
			out = ""
		}
	}()
	s := lookup(h)
	if s == nil {
		return ""
	}
	p := s.samplePath()
	if s.gatewayDown.Load() {
		return viaNone
	}
	return via(p, s.b.engine)
}

func apiNetworkChanged(h int64) {
	defer func() {
		if v := recover(); v != nil {
			recovered("vdc_network_changed", v)
		}
	}()
	s := lookup(h)
	if s == nil {
		return
	}
	s.checkGateway()
	s.networkChanges.Add(1)
	s.d.emit(event{Type: evNetworkChanged})
	if s.b.closeIdle != nil {
		s.b.closeIdle()
	}
	s.b.engine.Rebind()
}

func apiStop(h int64) {
	defer func() {
		if v := recover(); v != nil {
			recovered("vdc_stop", v)
		}
	}()
	mu.Lock()
	s := sessions[h]
	delete(sessions, h)
	mu.Unlock()
	if s == nil {
		return
	}
	s.close()
	untrack(s.d.red)
	lifecycle.add(event{Type: evStop, Session: h, ElapsedMS: time.Since(s.started).Milliseconds(),
		Bytes: s.n.bytes.Load(), Detail: fmt.Sprintf("%d requests, %d answered 421 by the gateway", s.n.requests.Load(), s.n.gateway421.Load())})
}

func apiEvents(h int64, since uint64) (out string) {
	defer func() {
		if v := recover(); v != nil {
			recovered("vdc_events", v)
			out = "{}"
		}
	}()
	r := lifecycle
	if h != 0 {
		s := lookup(h)
		if s == nil {
			return "{}"
		}
		r = s.d.events
	}
	b, _ := json.Marshal(r.since(since))
	return string(b)
}

type opStatus struct {
	Attempts   int64 `json:"attempts"`
	OK         int64 `json:"ok"`
	Failed     int64 `json:"failed"`
	LastStatus int64 `json:"last_status"`
	LastOKMS   int64 `json:"last_ok_time_ms"`
	LastFailMS int64 `json:"last_failed_time_ms"`
}

func (n *opCounts) status() opStatus {
	return opStatus{Attempts: n.attempts.Load(), OK: n.ok.Load(), Failed: n.failed.Load(), LastStatus: n.lastStatus.Load(), LastOKMS: n.lastOK.Load(), LastFailMS: n.lastFailed.Load()}
}

type status struct {
	Schema   int         `json:"schema"`
	Engine   versionInfo `json:"engine"`
	State    string      `json:"state"`
	Session  int64       `json:"session"`
	UptimeMS int64       `json:"uptime_ms"`

	Ready              bool  `json:"ready"`
	TimeToFirstReadyMS int64 `json:"time_to_first_ready_ms"`
	TimeToDirectMS     int64 `json:"time_to_direct_ms"`

	// path, endpoint, local_port, requests and last_error keep the names and
	// types they had in the first status this API returned.
	Path           string `json:"path"`
	Via            string `json:"via"`
	Endpoint       string `json:"endpoint,omitempty"`
	EndpointScope  string `json:"endpoint_scope,omitempty"`
	PathChanges    int64  `json:"path_changes"`
	PathSinceMS    int64  `json:"path_since_ms"`
	Reconnects     int64  `json:"reconnects"`
	NetworkChanges int64  `json:"network_changes"`
	LocalPort      int    `json:"local_port"`
	StaticNetwork  bool   `json:"static_network"`
	PortMapping    bool   `json:"port_mapping"`
	Requests       int64  `json:"requests"`

	Gateway struct {
		Port           int   `json:"port"`
		Listening      bool  `json:"listening"`
		Requests       int64 `json:"requests"`
		Active         int64 `json:"active"`
		Bytes          int64 `json:"bytes"`
		Status2xx      int64 `json:"status_2xx"`
		Status3xx      int64 `json:"status_3xx"`
		Status4xx      int64 `json:"status_4xx"`
		Status421      int64 `json:"status_421"`
		Status5xx      int64 `json:"status_5xx"`
		Gateway421     int64 `json:"gateway_421"`
		Upstream421    int64 `json:"upstream_421"`
		Forbidden      int64 `json:"forbidden"`
		PathNotReady   int64 `json:"path_not_ready"`
		PathLost       int64 `json:"path_lost"`
		HeaderTimeouts int64 `json:"header_timeouts"`
		StallTimeouts  int64 `json:"stall_timeouts"`
		Transport      int64 `json:"transport_errors"`
		Timeouts       int64 `json:"timeouts"`
		Retries        int64 `json:"retries"`
		StreamsAborted int64 `json:"streams_aborted"`
		ClientAborts   int64 `json:"client_aborts"`
	} `json:"gateway"`

	Coordination struct {
		Registration opStatus `json:"registration"`
		Netmap       opStatus `json:"netmap"`
		Signal       struct {
			Opens      int64 `json:"opens"`
			Closes     int64 `json:"closes"`
			Failed     int64 `json:"failed"`
			LastStatus int64 `json:"last_status"`
			Connected  bool  `json:"connected"`
		} `json:"signal"`
		TicketRejections int64 `json:"ticket_rejections"`
		TicketUpdates    int64 `json:"ticket_updates"`
	} `json:"coordination"`

	UDP struct {
		UDP4          uint64 `json:"udp4_packets"`
		UDP6          uint64 `json:"udp6_packets"`
		Relayed       uint64 `json:"relayed_packets"`
		SendDatagrams uint64 `json:"send_datagrams"`
	} `json:"udp"`

	PanicsRecovered int64       `json:"panics_recovered"`
	LastError       string      `json:"last_error,omitempty"`
	Error           *lastError  `json:"error"`
	Cause           *causeError `json:"cause"`
	LastEventSeq    uint64      `json:"last_event_seq"`
}

func (s *session) status() status {
	var st status
	st.Schema, st.Engine, st.State, st.Session = statusSchema, versionOnce(), "running", s.id
	if s.stopped.Load() {
		st.State = "stopped"
	}
	s.samplePath()
	// One snapshot of the path, its route and when it last changed, read
	// under the lock that guards them, with the clock read after it.
	s.pathMu.Lock()
	p := s.path
	now := time.Now()
	st.UptimeMS = now.Sub(s.started).Milliseconds()
	st.Path, st.Via = string(p.Class), s.via
	st.Endpoint, st.EndpointScope = endpointText(p.Endpoint), scope(p.Endpoint)
	if s.gatewayDown.Load() {
		// Without the gateway the API host cannot be reached through this
		// session, whatever the engine's own path is.
		st.State, st.Path, st.Via, st.Endpoint, st.EndpointScope = "gateway_closed", string(engine.PathNone), viaNone, "", ""
	}
	st.PathChanges, st.Reconnects = s.pathChanges, s.reconnects
	if !s.lastChange.IsZero() {
		st.PathSinceMS = now.Sub(s.lastChange).Milliseconds()
	} else {
		st.PathSinceMS = st.UptimeMS
	}
	s.pathMu.Unlock()
	st.Ready = s.ready.Load() && p.Class == engine.PathDirect && !s.gatewayDown.Load()
	st.TimeToFirstReadyMS = s.firstReady.Load()
	st.TimeToDirectMS = -1
	if p.TimeToDirect > 0 {
		st.TimeToDirectMS = p.TimeToDirect.Milliseconds()
	}
	st.NetworkChanges = s.networkChanges.Load()
	st.LocalPort, st.StaticNetwork, st.PortMapping = int(s.b.engine.LocalPort()), s.static, false

	n, g := s.n, &st.Gateway
	g.Listening = !s.gatewayDown.Load() && !s.stopped.Load()
	g.Port, g.Requests, g.Active, g.Bytes = s.port, n.requests.Load(), n.active.Load(), n.bytes.Load()
	st.Requests = g.Requests
	g.Status2xx, g.Status3xx, g.Status4xx, g.Status421, g.Status5xx = n.status2xx.Load(), n.status3xx.Load(), n.status4xx.Load(), n.status421.Load(), n.status5xx.Load()
	g.Gateway421, g.Upstream421, g.Forbidden = n.gateway421.Load(), n.upstream421.Load(), n.forbidden.Load()
	g.PathNotReady, g.PathLost, g.HeaderTimeouts, g.StallTimeouts = n.pathNotReady.Load(), n.pathTimeouts.Load(), n.headerTimeouts.Load(), n.stallTimeouts.Load()
	g.Transport = n.transport.Load()
	g.Timeouts = g.PathNotReady + g.PathLost + g.HeaderTimeouts + g.StallTimeouts
	g.Retries, g.StreamsAborted, g.ClientAborts = n.retries.Load(), n.streamsAborted.Load(), n.clientAborts.Load()

	c := &st.Coordination
	c.Registration, c.Netmap = s.registration.status(), s.netmap.status()
	c.Signal.Opens, c.Signal.Closes, c.Signal.Failed = s.signalOpens.Load(), s.signalCloses.Load(), s.signalFailed.Load()
	c.Signal.LastStatus, c.Signal.Connected = s.signalLastStatus.Load(), s.signalConnected.Load() > 0
	c.TicketRejections, c.TicketUpdates = s.ticketRejections.Load(), s.ticketUpdates.Load()

	u := s.b.engine.Counters()
	st.UDP.UDP4, st.UDP.UDP6, st.UDP.Relayed, st.UDP.SendDatagrams = u.UDP4, u.UDP6, u.Relayed, u.SendDatagrams
	st.PanicsRecovered = n.panics.Load()
	if st.Error = s.d.last.Load(); st.Error != nil {
		st.LastError = st.Error.Message
	}
	st.Cause = s.d.cause.Load()
	st.LastEventSeq = s.d.events.lastSeq()
	return st
}

// apiStatus returns a session's status, or for handle 0 the process's: the
// versions, the number of sessions and the last failed start.
func apiStatus(h int64) (out string) {
	defer func() {
		if v := recover(); v != nil {
			recovered("vdc_status", v)
			out = "{}"
		}
	}()
	if h == 0 {
		mu.Lock()
		n, last := len(sessions), lastStart
		mu.Unlock()
		b, _ := json.Marshal(map[string]any{"schema": statusSchema, "engine": versionOnce(), "sessions": n, "last_start_error": last,
			"last_event_seq": lifecycle.lastSeq()})
		return string(b)
	}
	s := lookup(h)
	if s == nil {
		return "{}"
	}
	s.checkGateway()
	b, err := json.Marshal(s.status())
	if err != nil {
		panic(errors.New("status: " + err.Error()))
	}
	return string(b)
}

func apiPublicKey(private [32]byte) string {
	return engine.NodePrivateFromBytes(private).Public().String()
}

// A fatal Go error (an unrecovered panic on a goroutine a library started, a
// runtime throw) normally ends the process with exit(2), which leaves the app
// no crash report. "crash" makes it raise SIGABRT instead, so the host's crash
// capture and the system's crash report see it.
func init() { debug.SetTraceback("crash") }
