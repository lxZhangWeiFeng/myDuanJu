package core

import (
	"context"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

func TestSourceHealthOrigin(t *testing.T) {
	for raw, want := range map[string]string{
		"www.example.com":                  "https://www.example.com/",
		"http://api.example.com/login?a=b": "http://api.example.com/",
		"*.example.com":                    "",
		"https://user:pass@example.com":    "",
		"file:///tmp":                      "",
	} {
		if got := sourceHealthOrigin(raw); got != want {
			t.Errorf("origin %q = %q, want %q", raw, got, want)
		}
	}
}

func TestSourceHealthStatuses(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		switch req.URL.Path {
		case "/head-disabled":
			if req.Method == http.MethodHead {
				w.WriteHeader(http.StatusMethodNotAllowed)
				return
			}
			if req.Method != http.MethodGet || req.Header.Get("Range") != "bytes=0-0" {
				t.Error("expected a single-byte GET fallback")
				w.WriteHeader(http.StatusBadRequest)
				return
			}
			w.WriteHeader(http.StatusPartialContent)
			_, _ = io.WriteString(w, "x")
		case "/restricted":
			w.WriteHeader(http.StatusForbidden)
		case "/limited":
			w.WriteHeader(http.StatusTooManyRequests)
		case "/challenge":
			w.Header().Set("Cf-Mitigated", "challenge")
			w.WriteHeader(http.StatusServiceUnavailable)
		case "/slow":
			time.Sleep(1550 * time.Millisecond)
			w.WriteHeader(http.StatusNoContent)
		case "/fetch-error":
			w.WriteHeader(http.StatusBadGateway)
		case "/timeout":
			<-req.Context().Done()
		default:
			w.WriteHeader(http.StatusNoContent)
		}
	}))
	defer server.Close()
	for path, want := range map[string]string{
		"/head-disabled": "healthy", "/restricted": "blocked", "/limited": "blocked",
		"/challenge": "blocked", "/slow": "slow", "/fetch-error": "unreachable", "/": "healthy",
	} {
		got := probeSourceHealth(context.Background(), server.Client(), sourceHealthTarget{path, server.URL + path})
		if got.ID != path || got.Status != want || got.CheckedAt <= 0 || got.LatencyMS < 0 {
			t.Errorf("%s: got %+v, want %s", path, got, want)
		}
	}
	ctx, cancel := context.WithTimeout(context.Background(), 25*time.Millisecond)
	defer cancel()
	if got := probeSourceHealth(ctx, server.Client(), sourceHealthTarget{"timeout", server.URL + "/timeout"}); got.Status != "unreachable" {
		t.Fatalf("timeout = %+v", got)
	}
	if got := probeSourceHealth(context.Background(), sourceHealthClient, sourceHealthTarget{"private", server.URL}); got.Status != "unreachable" {
		t.Fatalf("private destination = %+v", got)
	}
}

type healthRoundTripper func(*http.Request) (*http.Response, error)

func (fn healthRoundTripper) RoundTrip(req *http.Request) (*http.Response, error) { return fn(req) }

func TestSourceHealthConcurrencyAcrossBatches(t *testing.T) {
	var active, peak atomic.Int32
	client := &http.Client{Transport: healthRoundTripper(func(req *http.Request) (*http.Response, error) {
		value := active.Add(1)
		defer active.Add(-1)
		for before := peak.Load(); before < value && !peak.CompareAndSwap(before, value); before = peak.Load() {
		}
		time.Sleep(12 * time.Millisecond)
		return &http.Response{StatusCode: http.StatusOK, Body: io.NopCloser(strings.NewReader("")), Request: req}, nil
	})}
	targets := make([]sourceHealthTarget, 12)
	for i := range targets {
		targets[i] = sourceHealthTarget{"test", "https://example.com/"}
	}
	var workers sync.WaitGroup
	for range 2 {
		workers.Go(func() {
			for _, result := range checkSourceHealthTargets(context.Background(), client, targets) {
				if result.Status != "healthy" {
					t.Errorf("probe result: %+v", result)
				}
			}
		})
	}
	workers.Wait()
	if n := peak.Load(); n < 2 || n > 6 {
		t.Fatalf("peak concurrency = %d", n)
	}
}

func TestSourceHealthUsesConfiguredProxyAndBlocksPrivateTargets(t *testing.T) {
	var seenMu sync.Mutex
	var seen []string
	proxyServer := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		seenMu.Lock()
		seen = append(seen, req.Method+" "+req.URL.String())
		seenMu.Unlock()
		w.WriteHeader(http.StatusNoContent)
	}))
	defer proxyServer.Close()

	settings := defaultResourceSettings()
	settings.ProxyMode = "direct"
	settings.SourceProxies = map[string]nativeSourceProxy{
		"overridden": {Mode: "manual", URL: proxyServer.URL},
	}
	if err := settings.validate(); err != nil {
		t.Fatal(err)
	}
	engine := &nativeEngine{downloader: &Downloader{proxyRouter: &proxyRouter{}, limiter: newRequestLimiter(3, 0)}}
	engine.applyResourceSettings(settings)

	client, cleanup := engine.sourceHealthHTTPClient()
	defer cleanup()

	publicResult := probeSourceHealth(context.Background(), client, sourceHealthTarget{
		id:      "overridden",
		address: "http://alpha.demo-site.xyz/",
	})
	if publicResult.Status != "healthy" {
		t.Fatalf("public proxied probe = %+v, want healthy", publicResult)
	}

	privateResult := probeSourceHealth(context.Background(), client, sourceHealthTarget{
		id:      "overridden",
		address: "http://127.0.0.1/admin",
	})
	if privateResult.Status != "unreachable" {
		t.Fatalf("private probe = %+v, want unreachable", privateResult)
	}

	seenMu.Lock()
	defer seenMu.Unlock()
	if len(seen) != 1 || seen[0] != "HEAD http://alpha.demo-site.xyz/" {
		t.Fatalf("proxy saw requests = %v", seen)
	}
}
