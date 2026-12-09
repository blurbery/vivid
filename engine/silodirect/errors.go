package main

import "fmt"

// errCode is a vdc_error_code of vdc.h. The numbers and names are part of the
// C API: add to them, never change or reuse one. TestErrorCodesMatchHeader
// keeps this table and the header's enum the same.
type errCode int

const (
	codeOK                      errCode = 0
	codeInvalidConfig           errCode = 1
	codeUnknownHandle           errCode = 2
	codeInternal                errCode = 3
	codePanic                   errCode = 4
	codeStopped                 errCode = 5
	codeEngineStart             errCode = 10
	codeGatewayListen           errCode = 11
	codeGatewayClosed           errCode = 12
	codeCoordinationTimeout     errCode = 20
	codeCoordinationUnreachable errCode = 21
	codeCoordinationStatus      errCode = 22
	codeCoordinationInvalid     errCode = 23
	codeTicketRejected          errCode = 24
	codeTicketMissing           errCode = 25
	codeSignalFailed            errCode = 26
	codeReadyTimeout            errCode = 30
	codePathNotReady            errCode = 31
	codePathLost                errCode = 32
	codeUpstreamTransport       errCode = 40
	codeUpstreamHeaderTimeout   errCode = 41
	codeUpstreamStall           errCode = 42
	codeClientForbidden         errCode = 50
	codeClientAborted           errCode = 51
)

var codeNames = map[errCode]string{
	codeOK:                      "ok",
	codeInvalidConfig:           "invalid_config",
	codeUnknownHandle:           "unknown_handle",
	codeInternal:                "internal",
	codePanic:                   "panic",
	codeStopped:                 "stopped",
	codeEngineStart:             "engine_start",
	codeGatewayListen:           "gateway_listen",
	codeGatewayClosed:           "gateway_closed",
	codeCoordinationTimeout:     "coordination_timeout",
	codeCoordinationUnreachable: "coordination_unreachable",
	codeCoordinationStatus:      "coordination_status",
	codeCoordinationInvalid:     "coordination_invalid",
	codeTicketRejected:          "ticket_rejected",
	codeTicketMissing:           "ticket_missing",
	codeSignalFailed:            "signal_failed",
	codeReadyTimeout:            "ready_timeout",
	codePathNotReady:            "path_not_ready",
	codePathLost:                "path_lost",
	codeUpstreamTransport:       "upstream_transport",
	codeUpstreamHeaderTimeout:   "upstream_header_timeout",
	codeUpstreamStall:           "upstream_stall",
	codeClientForbidden:         "client_forbidden",
	codeClientAborted:           "client_aborted",
}

func (c errCode) String() string {
	if n, ok := codeNames[c]; ok {
		return n
	}
	return fmt.Sprintf("code_%d", int(c))
}

// codedError is an error with its vdc_error_code and, for coordination and
// signaling failures, the HTTP status that caused it.
type codedError struct {
	code   errCode
	status int
	err    error
}

func (e *codedError) Error() string {
	if e.err == nil {
		return e.code.String()
	}
	return e.code.String() + ": " + e.err.Error()
}

func (e *codedError) Unwrap() error { return e.err }

func coded(code errCode, err error) *codedError { return &codedError{code: code, err: err} }

func codedf(code errCode, format string, a ...any) *codedError {
	return &codedError{code: code, err: fmt.Errorf(format, a...)}
}
