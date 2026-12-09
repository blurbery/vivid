package main

import (
	"log/slog"
	"net/netip"
	"time"
)

type netipAddrPort = netip.AddrPort

func parseAddrPort(s string) netip.AddrPort { return netip.MustParseAddrPort(s) }

func warnRecord(msg string, attrs ...any) slog.Record {
	r := slog.NewRecord(time.Now(), slog.LevelWarn, msg, 0)
	r.Add(attrs...)
	return r
}
