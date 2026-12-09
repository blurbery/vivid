package main

import (
	"errors"
	"regexp"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

// Diagnostics: a bounded ring of redacted events, the last error, and the
// redactor every text passes through before it is stored or returned.

const (
	eventCapacity = 200
	// A failure that repeats is one event with a count, so a player retrying
	// against a dead path, or the engine redialling a server that is down,
	// cannot push the events that explain it out of the ring. A repeat joins
	// the last event of the same type, code, HTTP status and op when that one
	// is among the newest coalesceDepth events, was last seen within
	// coalesceWindow and began within coalesceRun; a failure that goes on
	// therefore makes a new event every coalesceRun, which a reader that
	// polls by sequence number sees.
	coalesceWindow = 2 * time.Second
	coalesceRun    = 30 * time.Second
	coalesceDepth  = 16
	maxDetail      = 240
	redacted       = "[redacted]"
)

// Event types. They are part of the C API (vdc.h): add, never rename.
const (
	evStart            = "start"
	evStartFailed      = "start_failed"
	evStop             = "stop"
	evReady            = "ready"
	evReadyTimeout     = "ready_timeout"
	evPathChange       = "path_change"
	evEndpointChange   = "endpoint_change"
	evCoordinationOK   = "coordination_ok"
	evCoordinationErr  = "coordination_error"
	evSignalOpen       = "signal_open"
	evSignalClose      = "signal_close"
	evSignalError      = "signal_error"
	evTicketUpdated    = "ticket_updated"
	evTicketRejected   = "ticket_rejected"
	evNetworkChanged   = "network_changed"
	evGateway421       = "gateway_421"
	evGatewayAborted   = "gateway_stream_aborted"
	evGatewayForbidden = "gateway_forbidden"
	evGatewayRetry     = "gateway_retry"
	evGatewayClosed    = "gateway_closed"
	evEngineLog        = "engine_log"
	evPanic            = "panic_recovered"
)

type event struct {
	Seq        uint64 `json:"seq"`
	TimeMS     int64  `json:"time_ms"`
	Type       string `json:"type"`
	Session    int64  `json:"session,omitempty"`
	Code       int    `json:"code,omitempty"`
	Error      string `json:"error,omitempty"`
	HTTPStatus int    `json:"http_status,omitempty"`
	Op         string `json:"op,omitempty"`
	Path       string `json:"path,omitempty"`
	Via        string `json:"via,omitempty"`
	Endpoint   string `json:"endpoint,omitempty"`
	ElapsedMS  int64  `json:"elapsed_ms,omitempty"`
	Bytes      int64  `json:"bytes,omitempty"`
	Detail     string `json:"detail,omitempty"`
	Cause      string `json:"cause,omitempty"`
	CauseCode  int    `json:"cause_code,omitempty"`
	Count      int    `json:"count,omitempty"`
	LastTimeMS int64  `json:"last_time_ms,omitempty"`
}

type eventPage struct {
	Events   []event `json:"events"`
	LastSeq  uint64  `json:"last_seq"`
	Dropped  uint64  `json:"dropped"`
	Capacity int     `json:"capacity"`
}

// ring keeps the newest eventCapacity events. Sequence numbers start at 1 and
// never repeat within one ring.
type ring struct {
	mu   sync.Mutex
	buf  []event
	last uint64 // sequence number of the newest event
	now  func() time.Time
}

func newRing() *ring { return &ring{now: time.Now} }

func (r *ring) add(e event) {
	r.mu.Lock()
	defer r.mu.Unlock()
	now := r.now()
	e.TimeMS = now.UnixMilli()
	e.Op = opToken(e.Op)
	if coalesces(e.Type) {
		for i := len(r.buf) - 1; i >= 0 && i >= len(r.buf)-coalesceDepth; i-- {
			p := &r.buf[i]
			if p.Type != e.Type || p.Code != e.Code || p.HTTPStatus != e.HTTPStatus || p.Op != e.Op {
				continue
			}
			newest := p.TimeMS
			if p.LastTimeMS != 0 {
				newest = p.LastTimeMS
			}
			if e.TimeMS-newest < coalesceWindow.Milliseconds() && e.TimeMS-p.TimeMS < coalesceRun.Milliseconds() {
				if p.Count == 0 {
					p.Count = 1
				}
				p.Count++
				p.LastTimeMS = e.TimeMS
				return
			}
			break // the same failure, but too long ago: a new event
		}
	}
	r.push(e)
}

// addCopy keeps an event that happened in another ring, such as a failed
// session's, with the time it happened. It gets a new sequence number in this
// ring and is never merged with another event, so its count and times stay
// its own.
func (r *ring) addCopy(e event) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if e.TimeMS == 0 {
		e.TimeMS = r.now().UnixMilli()
	}
	e.Op = opToken(e.Op)
	r.push(e)
}

// push numbers e and appends it, dropping the oldest event when full. The
// caller holds r.mu.
func (r *ring) push(e event) {
	r.last++
	e.Seq = r.last
	if len(r.buf) == eventCapacity {
		copy(r.buf, r.buf[1:])
		r.buf[len(r.buf)-1] = e
		return
	}
	r.buf = append(r.buf, e)
}

// maxOp bounds an event's "op".
const maxOp = 48

// opToken makes an event's "op" one token: letters, digits, "_", "-" and "."
// only, at most maxOp bytes. A reader can then take it as a name without
// quoting or scrubbing it. The wrapper's own values already are tokens; an
// HTTP method the player sent or a log level of the module might not be.
func opToken(op string) string {
	clean := func(r rune) rune {
		switch {
		case r >= 'a' && r <= 'z', r >= 'A' && r <= 'Z', r >= '0' && r <= '9', r == '_', r == '-', r == '.':
			return r
		}
		return '_'
	}
	if len(op) > maxOp {
		op = op[:maxOp]
	}
	return strings.Map(clean, op)
}

// coalesces reports whether repeats of an event type are joined. State
// changes never are: each one matters.
func coalesces(t string) bool {
	switch t {
	case evGateway421, evGatewayAborted, evGatewayForbidden, evGatewayRetry, evCoordinationErr, evSignalError, evEngineLog, evTicketRejected:
		return true
	}
	return false
}

// since returns the events after sequence number seq, and how many of those
// the ring has already dropped.
func (r *ring) since(seq uint64) eventPage {
	r.mu.Lock()
	defer r.mu.Unlock()
	page := eventPage{Events: []event{}, LastSeq: r.last, Capacity: eventCapacity}
	if seq > r.last {
		seq = 0 // a sequence number from another ring or session: send everything
	}
	first := r.last - uint64(len(r.buf)) + 1
	if len(r.buf) == 0 {
		return page
	}
	if seq+1 < first {
		page.Dropped = first - (seq + 1)
	}
	for _, e := range r.buf {
		if e.Seq > seq {
			page.Events = append(page.Events, e)
		}
	}
	return page
}

func (r *ring) lastSeq() uint64 {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.last
}

// lifecycle holds the events that outlive a session or have none: start,
// failed starts, stop and recovered panics. vdc_events(0, ...) reads it.
var lifecycle = newRing()

// redactor removes secrets from every text the wrapper stores or returns.
type redactor struct {
	mu      sync.RWMutex
	fixed   []string // the gateway token and the private key
	tickets []string // the newest tickets, oldest first
}

// maxTickets bounds the remembered tickets; a renewal pushes the oldest out.
const maxTickets = 8

// usable refuses a value so short that it would match ordinary text; no real
// secret here is that short.
func usable(secret string) bool { return len(secret) >= 8 }

func (r *redactor) add(secret string) {
	if !usable(secret) {
		return
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	r.fixed = append(r.fixed, secret)
}

func (r *redactor) addTicket(ticket string) {
	if !usable(ticket) {
		return
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	if len(r.tickets) >= maxTickets {
		r.tickets = append(r.tickets[:0], r.tickets[1:]...)
	}
	r.tickets = append(r.tickets, ticket)
}

var (
	// A URL keeps its scheme and authority only: paths and queries of media
	// requests can carry access tokens.
	urlPattern = regexp.MustCompile(`(?i)\b(https?|wss?)://([^/\s"'<>?#]+)[^\s"'<>]*`)
	// A query string outside a URL, as in `GET "/path?api_key=..."`.
	queryPattern = regexp.MustCompile(`\?[^\s"'<>]+`)
	// Long base64, hex or dotted runs: keys, pins and tickets the lists above
	// missed. A host name this long goes too, which is the price of never
	// showing a ticket.
	blobPattern = regexp.MustCompile(`[A-Za-z0-9+/_=.-]{32,}`)
)

// clean returns s without secrets, on one line and at most maxDetail long.
func (r *redactor) clean(s string) string { return r.scrub(s, maxDetail) }

// scrub returns s without secrets, on one line, cut to limit when limit > 0.
func (r *redactor) scrub(s string, limit int) string {
	if r != nil {
		r.mu.RLock()
		for _, list := range [][]string{r.fixed, r.tickets} {
			for _, secret := range list {
				s = strings.ReplaceAll(s, secret, redacted)
			}
		}
		r.mu.RUnlock()
	}
	s = urlPattern.ReplaceAllStringFunc(s, func(u string) string {
		m := urlPattern.FindStringSubmatch(u)
		rest := u[len(m[1])+3+len(m[2]):]
		// Credentials in the authority are dropped with everything before @.
		host := m[2]
		if at := strings.LastIndexByte(host, '@'); at >= 0 {
			host = host[at+1:]
		}
		if rest == "" || rest == "/" {
			return m[1] + "://" + host + rest
		}
		return m[1] + "://" + host + "/..."
	})
	s = queryPattern.ReplaceAllString(s, "?...")
	s = blobPattern.ReplaceAllString(s, redacted)
	s = strings.Join(strings.Fields(s), " ")
	// The marker counts towards the limit, so the result is never longer.
	if limit > 0 && len(s) > limit {
		s = strings.ToValidUTF8(s[:max(limit-3, 0)], "") + "..."
	}
	return s
}

type lastError struct {
	Code       int    `json:"code"`
	Name       string `json:"name"`
	Message    string `json:"message"`
	HTTPStatus int    `json:"http_status,omitempty"`
	TimeMS     int64  `json:"time_ms"`
}

// causeError is the status's "cause": a lastError with the operation that
// failed ("registration", "netmap", "signal" or "gateway").
type causeError struct {
	lastError
	Op string `json:"op,omitempty"`
}

// The "op" of a signaling event or cause, and of a cause that is the
// gateway's own listener. Coordination's are opRegistration and opNetmap.
const (
	opSignal  = "signal"
	opGateway = "gateway"
)

// diag is one session's diagnostics.
type diag struct {
	id     int64
	events *ring
	red    *redactor
	last   atomic.Pointer[lastError]
	// cause is the last failure of something a direct path depends on:
	// coordination, signaling, the ticket or the gateway's listener. Unlike
	// last, a failed vdc_ready and a refused or failed player request never
	// replace it, so it still says why there is no path after they have.
	cause atomic.Pointer[causeError]
}

func newDiag() *diag { return &diag{events: newRing(), red: &redactor{}} }

// emit stores an event with its detail redacted.
func (d *diag) emit(e event) {
	e.Session = d.id
	e.Detail = d.red.clean(e.Detail)
	// Op can come from the player (an HTTP method), so it goes through the
	// redactor too before the ring turns it into a token.
	e.Op = d.red.clean(e.Op)
	d.events.add(e)
}

// fail records err as the session's last error and returns its code and
// HTTP status.
func (d *diag) fail(err error) (errCode, int) {
	record := d.record(err)
	d.last.Store(record)
	return errCode(record.Code), record.HTTPStatus
}

// record is err as an error record.
func (d *diag) record(err error) *lastError {
	code, status := classify(err)
	return &lastError{Code: int(code), Name: code.String(), Message: d.red.clean(err.Error()), HTTPStatus: status, TimeMS: time.Now().UnixMilli()}
}

// failCause records err as fail does, and also as the session's cause: the
// failure of op, which a direct path depends on. Both come from one record of
// this error, so a failure stored meanwhile by another call can't be mixed in.
func (d *diag) failCause(op string, err error) (errCode, int) {
	record := d.record(err)
	d.last.Store(record)
	d.cause.Store(&causeError{lastError: *record, Op: op})
	return errCode(record.Code), record.HTTPStatus
}

// clearCause forgets the cause once op has worked again; op "" forgets any
// cause, which is right when the path is ready.
func (d *diag) clearCause(op string) {
	for {
		c := d.cause.Load()
		if c == nil || (op != "" && c.Op != op) || d.cause.CompareAndSwap(c, nil) {
			return
		}
	}
}

// detail is an error's text without its code's name, which an event carries
// in its own member.
func detail(err error) string {
	var c *codedError
	if errors.As(err, &c) && c.err != nil {
		return c.err.Error()
	}
	return err.Error()
}

// classify returns the code and HTTP status of err; an error without a code
// is internal.
func classify(err error) (errCode, int) {
	var c *codedError
	if errors.As(err, &c) {
		return c.code, c.status
	}
	return codeInternal, 0
}
