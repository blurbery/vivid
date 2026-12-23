//go:build vdctest

package main

import (
	"crypto/tls"
	"crypto/x509"
	"errors"
)

// buildKind is "test" for builds that accept test_ca_pem. They are never
// packaged: the pipeline refuses a framework that says "test".
const buildKind = "test"

// testTLS trusts the CA in test_ca_pem, for the end-to-end test's local
// coordination server. Release builds never compile this file.
func testTLS(c config) (*tls.Config, error) {
	if c.TestCAPEM == "" {
		return &tls.Config{MinVersion: tls.VersionTLS12}, nil
	}
	pool := x509.NewCertPool()
	if !pool.AppendCertsFromPEM([]byte(c.TestCAPEM)) {
		return nil, errors.New("test_ca_pem holds no certificate")
	}
	return &tls.Config{RootCAs: pool, MinVersion: tls.VersionTLS12}, nil
}
