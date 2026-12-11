package main

import (
	"context"
	"errors"
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"strings"
	"sync/atomic"
	"testing"
)

type roundTripFunc func(*http.Request) (*http.Response, error)

func (f roundTripFunc) RoundTrip(r *http.Request) (*http.Response, error) {
	return f(r)
}

func TestEndpointFuncUsesConfiguredPublicHostWithoutExternalDetection(t *testing.T) {
	var httpCalled, dnsCalled atomic.Bool

	origTransport := http.DefaultTransport
	http.DefaultTransport = roundTripFunc(func(req *http.Request) (*http.Response, error) {
		httpCalled.Store(true)
		return nil, errors.New("unexpected external HTTP lookup: " + req.URL.String())
	})
	t.Cleanup(func() { http.DefaultTransport = origTransport })

	origResolver := net.DefaultResolver
	net.DefaultResolver = &net.Resolver{
		PreferGo: true,
		Dial: func(ctx context.Context, network, address string) (net.Conn, error) {
			dnsCalled.Store(true)
			return nil, errors.New("unexpected external DNS lookup: " + address)
		},
	}
	t.Cleanup(func() { net.DefaultResolver = origResolver })

	logger := log.New(io.Discard, "", 0)

	cases := []struct {
		host string
		port int
		want string
	}{
		{host: "relay.example.com", port: 46405, want: "relay.example.com:46405"},
		{host: "198.51.100.42", port: 46405, want: "198.51.100.42:46405"},
		{host: "2001:db8::7", port: 46405, want: "[2001:db8::7]:46405"},
		{host: "[2001:db8::7]", port: 46405, want: "[2001:db8::7]:46405"},
	}

	for _, tc := range cases {
		t.Setenv("RELAY_PUBLIC_HOST", "  "+tc.host+"  ")
		fn, err := endpointFunc(strings.TrimSpace(os.Getenv("RELAY_PUBLIC_HOST")), tc.port, logger)
		if err != nil {
			t.Fatalf("endpointFunc(%q): %v", tc.host, err)
		}
		endpoint, how, err := fn()
		if err != nil {
			t.Fatalf("endpointFunc(%q)(): %v", tc.host, err)
		}
		if endpoint != tc.want || how != "from RELAY_PUBLIC_HOST" {
			t.Fatalf("endpointFunc(%q)() = (%q, %q), want (%q, %q)", tc.host, endpoint, how, tc.want, "from RELAY_PUBLIC_HOST")
		}
		if httpCalled.Load() || dnsCalled.Load() {
			t.Fatalf("RELAY_PUBLIC_HOST=%q invoked external IP detection (http=%v, dns=%v)", tc.host, httpCalled.Load(), dnsCalled.Load())
		}
	}

	for _, bad := range []string{"relay.example.com:46405", "bad host", "relay.example.com/path"} {
		if _, err := endpointFunc(bad, 46405, logger); err == nil {
			t.Fatalf("endpointFunc(%q) unexpectedly succeeded", bad)
		}
	}
	if httpCalled.Load() || dnsCalled.Load() {
		t.Fatalf("invalid RELAY_PUBLIC_HOST invoked external IP detection (http=%v, dns=%v)", httpCalled.Load(), dnsCalled.Load())
	}

	// Prove the tripwire fires when RELAY_PUBLIC_HOST is empty so the assertions above are non-vacuous.
	emptyFn, err := endpointFunc("", 46405, logger)
	if err != nil {
		t.Fatalf("endpointFunc(\"\"): %v", err)
	}
	if _, _, err := emptyFn(); err == nil {
		t.Fatal("endpointFunc(\"\")() unexpectedly succeeded with external detection blocked")
	}
	if !httpCalled.Load() {
		t.Fatal("expected empty RELAY_PUBLIC_HOST to invoke external IP detection")
	}
}
