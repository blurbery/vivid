//go:build vdctest

package main

// #include <stdint.h>
import "C"

// vdc_test_panic panics inside an exported function, to show that a Go panic
// on the caller's thread comes back as an error. Returns 1 when the panic was
// recovered.
//
//export vdc_test_panic
func vdc_test_panic() (ok C.int32_t) {
	defer func() {
		if v := recover(); v != nil {
			recovered("vdc_test_panic", v)
			ok = 1
		}
	}()
	panic("vdc test panic")
}

// vdc_test_close_gateway closes a session's gateway listener underneath it,
// as the system can do to a suspended app, to show what the session reports
// then. Returns 1, or 0 for an unknown handle.
//
//export vdc_test_close_gateway
func vdc_test_close_gateway(h C.int64_t) C.int32_t {
	s := lookup(int64(h))
	if s == nil || s.listener == nil {
		return 0
	}
	_ = s.listener.Close()
	return 1
}
