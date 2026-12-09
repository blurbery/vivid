// Package main is Vivid's wrapper around the shunpike engine: a C API (vdc.h)
// that starts an engine, keeps it registered with a Silo server's coordination
// service, and exposes the API host's direct HTTP/3 listener as a loopback
// HTTP/1.1 gateway that FFmpeg and libmpv can read.
//
// This file only converts between C and Go; api.go holds the behaviour.
package main

/*
#include <stdint.h>
#include <stdlib.h>
*/
import "C"

import "unsafe"

func cString(s string) *C.char { return C.CString(s) }

//export vdc_start
func vdc_start(configJSON *C.char, out **C.char) (handle C.int64_t) {
	defer func() {
		if v := recover(); v != nil {
			recovered("vdc_start", v)
			noteStartFailure(codedf(codePanic, "vdc_start: %s", panicText(v)))
			handle = 0
		}
	}()
	var id int64
	var text string
	if configJSON == nil {
		id, text = apiStart("", connectEngine)
	} else {
		id, text = apiStart(C.GoString(configJSON), connectEngine)
	}
	if out != nil {
		*out = cString(text)
	}
	return C.int64_t(id)
}

//export vdc_last_start_error
func vdc_last_start_error() *C.char { return cString(apiLastStartError()) }

//export vdc_set_ticket
func vdc_set_ticket(h C.int64_t, ticket *C.char) C.int32_t {
	if ticket == nil {
		return 0
	}
	return C.int32_t(apiSetTicket(int64(h), C.GoString(ticket)))
}

//export vdc_ready
func vdc_ready(h C.int64_t, timeoutMS C.int32_t) C.int32_t {
	return C.int32_t(apiReady(int64(h), int32(timeoutMS)))
}

//export vdc_path
func vdc_path(h C.int64_t) *C.char { return cString(apiPath(int64(h))) }

//export vdc_status
func vdc_status(h C.int64_t) *C.char { return cString(apiStatus(int64(h))) }

//export vdc_events
func vdc_events(h C.int64_t, sinceSeq C.uint64_t) *C.char {
	return cString(apiEvents(int64(h), uint64(sinceSeq)))
}

//export vdc_network_changed
func vdc_network_changed(h C.int64_t) { apiNetworkChanged(int64(h)) }

//export vdc_stop
func vdc_stop(h C.int64_t) { apiStop(int64(h)) }

//export vdc_public_key
func vdc_public_key(privateKey *C.uint8_t) *C.char {
	if privateKey == nil {
		return nil
	}
	var b [32]byte
	copy(b[:], unsafe.Slice((*byte)(unsafe.Pointer(privateKey)), 32))
	return cString(apiPublicKey(b))
}

//export vdc_version
func vdc_version() *C.char { return cString(apiVersion()) }

//export vdc_free
func vdc_free(s *C.char) { C.free(unsafe.Pointer(s)) }

func main() {}
