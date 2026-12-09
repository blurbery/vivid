package main

import (
	"context"
	"errors"
	"fmt"
	"log/slog"
	"net/http"
	"regexp"
	"strconv"
	"strings"
	"sync/atomic"
	"time"

	"github.com/darthShadow/shunpike/coordination/protocol"
	"github.com/darthShadow/shunpike/engine"
)

// Coordination diagnostics.
//
// The wrapper uses shunpike's coordination client (engine/coordclient)
// unchanged. That client reports little: Run returns the error of a failed
// first registration or netmap, and afterwards it logs one warning for each
// failed background request. It says nothing about a request that succeeds.
// Everything the status and the events say about coordination is therefore
// put together here from three things the client does give:
//
//   - its Headers callback, which it calls once for every request, with that
//     request's context. The context's deadline tells a registration from a
//     netmap request, and the context ends when the request does;
//   - the warnings it logs, "coordination registration failed" and
//     "coordination netmap failed", each with the failure as its "error"
//     attribute, whose text is "<op>: HTTP <status>" for a refused request;
//   - the error Run returns.
//
// A request that ends without a failure being reported for it is counted as
// a success. TestCoordinationDiagnosticsFromTheRealClient runs the module's
// own client against a server that answers 401, 429 and 503, so a module
// update that changes any of this fails that test instead of losing the
// diagnostics quietly.

const (
	opRegistration = "registration"
	opNetmap       = "netmap"

	// registrationBudget is the client's timeout for one registration request
	// in shunpike v0.2.0 (its unexported registrationTimeout). A netmap
	// request gets protocol.NetmapRequestTimeout, which is longer, so a
	// request whose deadline lies beyond the midpoint of the two is a netmap.
	registrationBudget = 15 * time.Second
	// settleDelay is how long after a request ends the wrapper waits for the
	// client's warning before it counts the request as a success. The client
	// logs the warning straight after the request returns.
	settleDelay = 200 * time.Millisecond

	// The status the wrapper reports for a request counted as a success: the
	// client accepts only 200 for a netmap, and any 2xx for a registration, of
	// which a Silo server sends 204.
	assumedNetmapStatus       = http.StatusOK
	assumedRegistrationStatus = http.StatusNoContent

	warnRegistrationFailed = "coordination registration failed"
	warnNetmapFailed       = "coordination netmap failed"
)

// refusal matches the text of the client's error for an answer with an
// unacceptable HTTP status.
var refusal = regexp.MustCompile(`^(registration|netmap): HTTP (\d{3})$`)

// coordObservation is one finished coordination request as the wrapper learnt
// of it. Status is 0 when no HTTP status is known. Err is nil for a request
// counted as a success.
type coordObservation struct {
	Op      string
	Status  int
	Err     error
	Elapsed time.Duration
}

// coordRequest is a request the client has started and the wrapper has not
// yet counted.
type coordRequest struct {
	started      time.Time
	failedBefore int64        // the op's failures when the request started
	ended        atomic.Int64 // nanoseconds it took; 0 while it runs
	counted      atomic.Bool
}

type opCounts struct {
	attempts   atomic.Int64
	ok, failed atomic.Int64
	lastStatus atomic.Int64
	lastOK     atomic.Int64 // UnixMilli
	lastFailed atomic.Int64 // UnixMilli
	failing    atomic.Bool  // the last request failed
	pending    atomic.Pointer[coordRequest]
	lastTook   atomic.Int64 // nanoseconds the last finished request took
}

func (s *session) counts(op string) *opCounts {
	if op == opNetmap {
		return &s.netmap
	}
	return &s.registration
}

// coordinationOp tells which request a context of the client belongs to.
func coordinationOp(ctx context.Context) string {
	if deadline, ok := ctx.Deadline(); ok && time.Until(deadline) > (registrationBudget+protocol.NetmapRequestTimeout)/2 {
		return opNetmap
	}
	return opRegistration
}

// coordinationHeaders is the client's Headers callback: it supplies the
// ticket and notes that a request has started.
func (s *session) coordinationHeaders(ctx context.Context) (http.Header, error) {
	op := coordinationOp(ctx)
	n := s.counts(op)
	n.attempts.Add(1)
	r := &coordRequest{started: time.Now(), failedBefore: n.failed.Load()}
	// The client makes the requests of one kind one after another, and logs a
	// failure before it starts the next, so the previous request's outcome is
	// known now, whether or not its own timer has run.
	if prev := n.pending.Swap(r); prev != nil {
		s.settle(op, prev)
	}
	context.AfterFunc(ctx, func() {
		defer s.guard("coordination_watch")
		took := max(time.Since(r.started), 1)
		r.ended.Store(int64(took))
		n.lastTook.Store(int64(took))
		time.AfterFunc(settleDelay, func() {
			defer s.guard("coordination_watch")
			s.settle(op, r)
		})
	})
	return s.headers(ctx)
}

// settle counts a finished request as a success unless a failure was
// reported for it meanwhile.
func (s *session) settle(op string, r *coordRequest) {
	if !r.counted.CompareAndSwap(false, true) || s.stopped.Load() {
		return
	}
	n := s.counts(op)
	if n.failed.Load() != r.failedBefore {
		return
	}
	status := assumedRegistrationStatus
	if op == opNetmap {
		status = assumedNetmapStatus
	}
	took := time.Duration(r.ended.Load())
	if took == 0 {
		took = time.Since(r.started)
	}
	s.observeCoordination(coordObservation{Op: op, Status: status, Elapsed: took})
}

// coordinationFailure reads a failure of the client: the op it belongs to
// and the HTTP status, when the text names them.
func coordinationFailure(err error) (op string, status int) {
	text := err.Error()
	if m := refusal.FindStringSubmatch(text); m != nil {
		status, _ = strconv.Atoi(m[2])
		return m[1], status
	}
	switch {
	case strings.HasPrefix(text, opRegistration+": "), strings.HasPrefix(text, "read registration: "):
		return opRegistration, 0
	case strings.HasPrefix(text, opNetmap+": "), strings.HasPrefix(text, "apply netmap "):
		return opNetmap, 0
	}
	return "", 0
}

// coordinationWarning turns one of the client's two warnings into a recorded
// failure. It reports false for any other record.
func (s *session) coordinationWarning(r slog.Record) bool {
	op := ""
	switch r.Message {
	case warnRegistrationFailed:
		op = opRegistration
	case warnNetmapFailed:
		op = opNetmap
	default:
		return false
	}
	var failure error
	r.Attrs(func(a slog.Attr) bool {
		if a.Key != "error" {
			return true
		}
		if err, ok := a.Value.Any().(error); ok {
			failure = err
		} else {
			failure = errors.New(a.Value.String())
		}
		return false
	})
	if failure == nil {
		failure = errors.New(r.Message)
	}
	_, status := coordinationFailure(failure)
	n := s.counts(op)
	s.observeCoordination(coordObservation{Op: op, Status: status, Err: failure, Elapsed: time.Duration(n.lastTook.Load())})
	return true
}

// coordinationStartFailure records the error the client's Run returned for
// the first registration or netmap, and gives it its code.
func (s *session) coordinationStartFailure(err error) *codedError {
	op, status := coordinationFailure(err)
	if op == "" {
		return coded(codeCoordinationUnreachable, err)
	}
	n := s.counts(op)
	s.observeCoordination(coordObservation{Op: op, Status: status, Err: err, Elapsed: time.Duration(n.lastTook.Load())})
	ce := coordinationError(op, status, err)
	return ce
}

// observeCoordination records one coordination request.
func (s *session) observeCoordination(o coordObservation) {
	n := s.counts(o.Op)
	now := time.Now().UnixMilli()
	n.lastStatus.Store(int64(o.Status))
	if o.Err == nil {
		// Successes are counted, not listed: a healthy session makes one every
		// few seconds. The first of each kind is an event, and so is the first
		// after a failure.
		first := n.ok.Add(1) == 1
		recovered := n.failing.Swap(false)
		n.lastOK.Store(now)
		s.d.clearCause(o.Op)
		if first || recovered {
			s.d.emit(event{Type: evCoordinationOK, Op: o.Op, HTTPStatus: o.Status, ElapsedMS: o.Elapsed.Milliseconds()})
		}
		return
	}
	if s.stopped.Load() && errors.Is(o.Err, context.Canceled) {
		return // the session is closing
	}
	n.failed.Add(1)
	n.failing.Store(true)
	n.lastFailed.Store(now)
	err := coordinationError(o.Op, o.Status, o.Err)
	code, _ := s.d.failCause(o.Op, err)
	if code == codeTicketRejected {
		s.ticketRejections.Add(1)
		s.d.emit(event{Type: evTicketRejected, Code: int(code), Error: code.String(), Op: o.Op, HTTPStatus: o.Status, Detail: "the server refused the ticket; enrol again and call vdc_set_ticket"})
		return
	}
	s.d.emit(event{Type: evCoordinationErr, Code: int(code), Error: code.String(), Op: o.Op, HTTPStatus: o.Status, ElapsedMS: o.Elapsed.Milliseconds(), Detail: detail(err)})
}

// coordinationError gives a coordination failure its code. 401 and 403 mean
// the ticket was refused (the contract's invalid_token); the engine's peers
// have already been expired.
func coordinationError(op string, status int, err error) *codedError {
	code := codeCoordinationUnreachable
	switch {
	case status == http.StatusUnauthorized || status == http.StatusForbidden:
		code = codeTicketRejected
	case status != 0 && (status < 200 || status > 299):
		code = codeCoordinationStatus
	case status != 0, errors.Is(err, protocol.ErrInvalid), strings.HasPrefix(err.Error(), "apply netmap "):
		code = codeCoordinationInvalid // an answer the engine refused
	case errors.Is(err, engine.ErrNoCredential):
		code = codeTicketMissing
	case errors.Is(err, context.DeadlineExceeded):
		code = codeCoordinationTimeout
	}
	if !strings.HasPrefix(err.Error(), op+": ") {
		err = fmt.Errorf("%s: %w", op, err)
	}
	return &codedError{code: code, status: status, err: err}
}
