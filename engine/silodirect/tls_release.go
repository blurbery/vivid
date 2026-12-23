//go:build !vdctest

package main

import "crypto/tls"

// buildKind is "release" for the framework the app ships.
const buildKind = "release"

// testTLS trusts the platform's system roots. The configuration is not nil on
// purpose: with none, Go's client negotiates HTTP/2 and sends every request
// over one connection, which it goes on using after the network under it has
// gone. HTTP/1.1 drops a connection whose request timed out, so coordination
// recovers after a network change.
func testTLS(config) (*tls.Config, error) {
	return &tls.Config{MinVersion: tls.VersionTLS12}, nil
}
