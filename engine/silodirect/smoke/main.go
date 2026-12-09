// Command smoke stands in for a Silo server on the build host, so the
// end-to-end test (lucid.py test-silodirect) can drive the framework's C API
// against something real. It is Vivid's own test program, built on the
// shunpike module's public packages:
//
//   - an HTTPS coordination service with the three operations a Silo server
//     offers (registration, netmap and the signaling WebSocket), which reads
//     the device's ticket from the Silo-Signaling-Ticket header;
//   - a STUN responder on the loopback interface;
//   - an API host: a shunpike engine with a direct HTTP/3 listener that serves
//     test media.
//
// It enrols one device, writes the vdc_start config for it to a JSON file and
// prints "ready". Lines on standard input then change its behaviour, each
// answered with "ok": "reject on" makes the coordination service refuse every
// ticket with 401, and "reject off" accepts them again. Killing the process
// is the test's dead peer.
package main

import (
	"bufio"
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"encoding/pem"
	"errors"
	"flag"
	"fmt"
	"io"
	"log"
	"log/slog"
	"math/big"
	"net"
	"net/http"
	"os"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/coder/websocket"
	"tailscale.com/net/stun"
	"tailscale.com/net/wsconn"

	"github.com/darthShadow/shunpike/coordination/protocol"
	"github.com/darthShadow/shunpike/coordination/server"
	"github.com/darthShadow/shunpike/coordination/signaling"
	"github.com/darthShadow/shunpike/engine"
	"github.com/darthShadow/shunpike/engine/peerhttp3"
)

const (
	ticketHeader = "Silo-Signaling-Ticket"
	hostLabel    = "api"
)

func check(err error) {
	if err != nil {
		log.Fatal(err)
	}
}

// desk is the coordination service's front desk: it knows which ticket
// belongs to which enrolled device, and can be told to refuse them all.
type desk struct {
	mu      sync.Mutex
	tickets map[string]server.Principal
	refuse  atomic.Bool
}

// issue makes a ticket for an enrolled device: an opaque random value, as a
// client must treat a real one.
func (d *desk) issue(p server.Principal) string {
	raw := make([]byte, 32)
	_, err := rand.Read(raw)
	check(err)
	ticket := hex.EncodeToString(raw)
	d.mu.Lock()
	defer d.mu.Unlock()
	d.tickets[ticket] = p
	return ticket
}

// admit returns the device a request's ticket names, or answers 401, the
// one answer a Silo server gives to every ticket it refuses.
func (d *desk) admit(w http.ResponseWriter, r *http.Request) (server.Principal, bool) {
	d.mu.Lock()
	p, known := d.tickets[r.Header.Get(ticketHeader)]
	d.mu.Unlock()
	if !known || d.refuse.Load() || !time.Now().Before(p.Expires) {
		http.Error(w, "invalid_token", http.StatusUnauthorized)
		return server.Principal{}, false
	}
	return p, true
}

// answer writes the status a failed operation maps to.
func answer(w http.ResponseWriter, op string, err error) {
	log.Printf("%s refused: %v", op, err)
	status := http.StatusServiceUnavailable
	if errors.Is(err, server.ErrUnauthorized) {
		status = http.StatusUnauthorized
	} else if errors.Is(err, protocol.ErrInvalid) {
		status = http.StatusUnprocessableEntity
	}
	if status == http.StatusServiceUnavailable {
		w.Header().Set("Retry-After", "5")
	}
	http.Error(w, http.StatusText(status), status)
}

// signalStream is a signaling WebSocket seen as a net.Conn. Closing it drops
// the socket at once rather than waiting for a closing handshake.
type signalStream struct {
	net.Conn
	ws *websocket.Conn
}

func (s signalStream) Close() error { return s.ws.CloseNow() }

func (d *desk) routes(coord *server.Server, region *signaling.Region) http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("POST /coord/registration", func(w http.ResponseWriter, r *http.Request) {
		device, ok := d.admit(w, r)
		if !ok {
			return
		}
		registration, err := protocol.DecodeRegistration(r.Body)
		if err == nil {
			err = coord.Register(r.Context(), device, registration)
		}
		if err != nil {
			answer(w, "registration", err)
			return
		}
		log.Printf("registration of %s with %d endpoints", registration.NodeKey, len(registration.Endpoints))
		w.WriteHeader(http.StatusNoContent)
	})
	mux.HandleFunc("GET /coord/netmap", func(w http.ResponseWriter, r *http.Request) {
		device, ok := d.admit(w, r)
		if !ok {
			return
		}
		netmap, err := coord.Netmap(r.Context(), device, r.URL.Query().Get("version"))
		if err != nil {
			answer(w, "netmap", err)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		w.Header().Set("Cache-Control", "no-store")
		check(json.NewEncoder(w).Encode(netmap))
	})
	mux.HandleFunc("GET /coord/signal", func(w http.ResponseWriter, r *http.Request) {
		device, ok := d.admit(w, r)
		if !ok {
			return
		}
		if _, err := coord.Authorize(r.Context(), device); err != nil {
			answer(w, "signal", err)
			return
		}
		ws, err := websocket.Accept(w, r, &websocket.AcceptOptions{Subprotocols: []string{"derp"}})
		if err != nil {
			return // Accept has answered
		}
		log.Printf("signaling stream of %s open", device.NodeKey)
		stream := signalStream{Conn: wsconn.NetConn(r.Context(), ws, websocket.MessageBinary, r.RemoteAddr), ws: ws}
		err = region.Serve(r.Context(), stream, device)
		_ = stream.Close()
		log.Printf("signaling stream of %s closed: %v", device.NodeKey, err)
	})
	return mux
}

// certificate makes a self-signed certificate for the loopback address.
func certificate() (tls.Certificate, *x509.Certificate) {
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	check(err)
	now := time.Now()
	template := &x509.Certificate{
		SerialNumber:          big.NewInt(now.UnixNano()),
		NotBefore:             now.Add(-time.Hour),
		NotAfter:              now.Add(24 * time.Hour),
		IPAddresses:           []net.IP{net.IPv4(127, 0, 0, 1)},
		DNSNames:              []string{"localhost"},
		KeyUsage:              x509.KeyUsageDigitalSignature | x509.KeyUsageCertSign,
		ExtKeyUsage:           []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
		IsCA:                  true,
		BasicConstraintsValid: true,
	}
	der, err := x509.CreateCertificate(rand.Reader, template, template, key.Public(), key)
	check(err)
	parsed, err := x509.ParseCertificate(der)
	check(err)
	return tls.Certificate{Certificate: [][]byte{der}, PrivateKey: key}, parsed
}

// answerSTUN tells each binding request the address it came from.
func answerSTUN(socket *net.UDPConn) {
	packet := make([]byte, 2048)
	for {
		n, from, err := socket.ReadFromUDPAddrPort(packet)
		if err != nil {
			return
		}
		if id, err := stun.ParseBindingRequest(packet[:n]); err == nil {
			_, _ = socket.WriteToUDPAddrPort(stun.Response(id, from), from)
		}
	}
}

// apiHost is the server's own engine and what the coordination service knows
// of it.
type apiHost struct {
	engine    *engine.Engine
	coord     *server.Server
	directory *server.Directory
	confirmed map[protocol.NodeKey]bool // devices whose confirmation is published
}

// announce publishes the host's current endpoints and the devices it has
// confirmed a direct path to, and withdraws confirmations that have lapsed.
func (h *apiHost) announce(ctx context.Context) {
	registration, err := h.engine.Registration()
	if err != nil {
		return // the engine is closing
	}
	entry := server.HostEntry{Label: hostLabel, NodeKey: h.engine.PublicKey(), DiscoKey: h.engine.DiscoKey(), Endpoints: registration.Endpoints}
	if err := h.coord.PutHost(ctx, entry); err != nil {
		log.Printf("announce: %v", err)
		return
	}
	now := map[protocol.NodeKey]bool{}
	for _, confirmation := range registration.Confirmations {
		if err := h.coord.SetConfirmation(ctx, hostLabel, confirmation); err == nil {
			now[confirmation.Peer] = true
		}
	}
	for device := range h.confirmed {
		if !now[device] {
			_ = h.coord.ClearConfirmation(ctx, hostLabel, device)
		}
	}
	h.confirmed = now
}

// admitDevices gives the engine every enrolled device as a peer.
func (h *apiHost) admitDevices() {
	devices := h.directory.Devices()
	peers := make([]engine.Peer, len(devices))
	for i, d := range devices {
		peers[i] = engine.Peer{NodeKey: d.NodeKey, DiscoKey: d.DiscoKey, Endpoints: d.Endpoints, Expires: d.Expires}
	}
	if err := h.engine.SetPeers(peers); err != nil {
		log.Printf("peers: %v", err)
	}
}

// keepCurrent announces once, reports that through announced, and then
// follows every change of the host's registration and of the device list.
func (h *apiHost) keepCurrent(ctx context.Context, announced chan<- struct{}) {
	h.announce(ctx)
	close(announced)
	every := time.NewTicker(time.Second)
	defer every.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-h.engine.RegistrationChanged():
			h.announce(ctx)
		case <-h.directory.Changed():
			h.admitDevices()
		case <-every.C:
			h.announce(ctx)
			h.admitDevices()
		}
	}
}

// mediaRoutes is what the API host serves over the direct listener. Byte i of
// the test media is i%251, so a client can check any range it reads.
func mediaRoutes(size, rate int) http.Handler {
	content := make([]byte, size)
	for i := range content {
		content[i] = byte(i % 251)
	}
	mux := http.NewServeMux()
	mux.HandleFunc("/api/v2/stream/media.bin", func(w http.ResponseWriter, r *http.Request) {
		log.Printf("direct %s %s host %s range %q", r.Method, r.URL.Path, r.Host, r.Header.Get("Range"))
		http.ServeContent(w, r, "media.bin", time.Time{}, strings.NewReader(string(content)))
	})
	// The same bytes at a fixed rate, so a test can end the path mid-body.
	mux.HandleFunc("/api/v2/stream/paced.bin", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Length", fmt.Sprint(size))
		step := max(rate/20, 1)
		for sent := 0; sent < size; sent += step {
			if _, err := w.Write(content[sent:min(sent+step, size)]); err != nil {
				return
			}
			w.(http.Flusher).Flush()
			select {
			case <-r.Context().Done():
				return
			case <-time.After(50 * time.Millisecond):
			}
		}
	})
	// Headers and a first block, then nothing: a body that stalls on a live path.
	mux.HandleFunc("/api/v2/stream/stall.bin", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Length", fmt.Sprint(size))
		_, _ = w.Write(content[:min(65536, size)])
		w.(http.Flusher).Flush()
		<-r.Context().Done()
	})
	// The server's own "path is not ready" (contract rule 9).
	mux.HandleFunc("/api/v2/stream/notready", func(w http.ResponseWriter, _ *http.Request) {
		http.Error(w, "direct path not ready", http.StatusMisdirectedRequest)
	})
	// What arrived, so a test can check the request the gateway rewrote.
	mux.HandleFunc("/api/v2/echo", func(w http.ResponseWriter, r *http.Request) {
		body, _ := io.ReadAll(r.Body)
		w.Header().Set("Content-Type", "application/json")
		check(json.NewEncoder(w).Encode(map[string]any{
			"method": r.Method, "path": r.URL.Path, "query": r.URL.RawQuery, "host": r.Host,
			"token_header": r.Header.Get("X-Vdc-Token"), "forwarded": r.Header.Get("X-Forwarded-For"), "body_bytes": len(body),
		}))
	})
	// Three chunks, slowly: a manifest that must not be buffered.
	mux.HandleFunc("/api/v2/stream/live.m3u8", func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Type", "application/vnd.apple.mpegurl")
		for chunk := 0; chunk < 3; chunk++ {
			fmt.Fprintf(w, "#chunk %d\n", chunk)
			w.(http.Flusher).Flush()
			time.Sleep(400 * time.Millisecond)
		}
	})
	return mux
}

func randomKey() [32]byte {
	var key [32]byte
	_, err := rand.Read(key[:])
	check(err)
	return key
}

func main() {
	configPath := flag.String("config", "vdc-config.json", "where to write the vdc_start config")
	size := flag.Int("size", 8<<20, "bytes of test media")
	rate := flag.Int("rate", 0, "bytes per second of /api/v2/stream/paced.bin; 0 sends the media in 20 s")
	verbose := flag.Bool("debug", false, "log the API host's engine")
	flag.Parse()
	if *rate <= 0 {
		*rate = *size / 20
	}
	ctx := context.Background()

	// The coordination service.
	store := server.NewMemoryStore()
	coord, err := server.New(server.Options{Store: store, ReconcileInterval: time.Second})
	check(err)
	directory := server.NewDirectory(store, server.DirectoryOptions{RefreshInterval: time.Second})
	region, err := signaling.NewRegion(signaling.RegionOptions{Server: coord, Directory: directory})
	check(err)
	go func() { _ = coord.Run(ctx) }()
	go func() { _ = directory.Run(ctx) }()
	front := &desk{tickets: map[string]server.Principal{}}
	coordCert, coordX509 := certificate()
	listener, err := tls.Listen("tcp4", "127.0.0.1:0", &tls.Config{Certificates: []tls.Certificate{coordCert}, MinVersion: tls.VersionTLS12})
	check(err)
	go func() { check(http.Serve(listener, front.routes(coord, region))) }()

	stunSocket, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
	check(err)
	go answerSTUN(stunSocket)

	// The API host. Its engine reaches signaling inside this process, once
	// the host has been announced.
	logger := slog.New(slog.DiscardHandler)
	if *verbose {
		logger = slog.New(slog.NewTextHandler(os.Stderr, &slog.HandlerOptions{Level: slog.LevelDebug}))
	}
	announced := make(chan struct{})
	hostEngine, err := engine.New(ctx, engine.Config{
		PrivateKey:    engine.NodePrivateFromBytes(randomKey()),
		StaticNetwork: true,
		STUNServers:   []string{stunSocket.LocalAddr().String()},
		Logger:        logger,
		Signaling: &engine.Signaling{Dial: func(dialing context.Context, _ string) (net.Conn, error) {
			select {
			case <-announced:
				return region.DialLocal(ctx)
			case <-dialing.Done():
				return nil, dialing.Err()
			}
		}},
	})
	check(err)
	host := &apiHost{engine: hostEngine, coord: coord, directory: directory}
	go host.keepCurrent(ctx, announced)
	mediaCert, mediaX509 := certificate()
	pin := sha256.Sum256(mediaX509.RawSubjectPublicKeyInfo)
	direct := peerhttp3.NewServer(hostEngine, &tls.Config{MinVersion: tls.VersionTLS13, Certificates: []tls.Certificate{mediaCert}},
		peerhttp3.DefaultServerPolicy(), mediaRoutes(*size, *rate))
	go func() { check(direct.Serve(hostEngine.PacketConn())) }()

	// One enrolled device, and the config the framework starts with.
	deviceKey := randomKey()
	device := server.Principal{
		Ref:     server.DeviceRef{Account: "account", Device: "device"},
		NodeKey: engine.NodePrivateFromBytes(deviceKey).Public(),
		Expires: time.Now().Add(time.Hour),
	}
	_, err = coord.Enroll(ctx, device.Ref, device.NodeKey, nil, device.Expires)
	check(err)
	config, err := json.MarshalIndent(map[string]any{
		"coordination_url":   "https://" + listener.Addr().String() + "/coord",
		"ticket":             front.issue(device),
		"private_key":        base64.StdEncoding.EncodeToString(deviceKey[:]),
		"api_node_key":       hostEngine.PublicKey().String(),
		"tls_pin":            base64.StdEncoding.EncodeToString(pin[:]),
		"stun_servers":       []string{stunSocket.LocalAddr().String()},
		"upstream_host":      "example.com",
		"base_path":          "/silo",
		"ack_decimation":     true,
		"receive_window_mib": 64,
		"static_network":     true,
		"test_ca_pem":        string(pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: coordX509.Raw})),
	}, "", "  ")
	check(err)
	check(os.WriteFile(*configPath, config, 0o600))
	log.Printf("coordination on %s, API host %s on UDP port %d", listener.Addr(), hostEngine.PublicKey(), hostEngine.LocalPort())
	fmt.Println("ready")

	commands := bufio.NewScanner(os.Stdin)
	for commands.Scan() {
		switch strings.TrimSpace(commands.Text()) {
		case "reject on":
			front.refuse.Store(true)
		case "reject off":
			front.refuse.Store(false)
		}
		fmt.Println("ok")
	}
	select {} // until killed
}
