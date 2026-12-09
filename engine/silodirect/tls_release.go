//go:build !vdctest

package main

import "crypto/tls"

// buildKind is "release" for the framework the app ships.
const buildKind = "release"

// testTLS returns nil, which selects the platform's system trust.
func testTLS(config) (*tls.Config, error) { return nil, nil }
