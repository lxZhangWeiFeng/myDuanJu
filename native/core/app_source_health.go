package core

import (
	"context"
	"io"
	"net"
	"net/http"
	"net/url"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

const sourceHealthConcurrency = 6

var sourceHealthSlots = make(chan struct{}, sourceHealthConcurrency)
var sourceHealthClient = &http.Client{
	Transport: &http.Transport{
		DialContext:        dialPublicSafeContext((&net.Dialer{}).DialContext),
		DisableKeepAlives:  true,
		DisableCompression: true,
	},
	CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
}

type sourceHealthResult struct {
	ID        string `json:"id"`
	Status    string `json:"status"`
	LatencyMS int64  `json:"latencyMs"`
	CheckedAt int64  `json:"checkedAt"`
}

type sourceHealthTarget struct {
	id, address string
}

func sourceHealthOrigin(raw string) string {
	raw = strings.TrimSpace(raw)
	if raw == "" || strings.Contains(raw, "*") {
		return ""
	}
	if !strings.Contains(raw, "://") {
		raw = "https://" + raw
	}
	u, err := url.Parse(raw)
	if err != nil || u.Hostname() == "" || u.User != nil || (u.Scheme != "https" && u.Scheme != "http") {
		return ""
	}
	return (&url.URL{Scheme: u.Scheme, Host: u.Host, Path: "/"}).String()
}

func (engine *nativeEngine) checkSourceHealth(ctx context.Context, ids []string) ([]sourceHealthResult, error) {
	requested := make(map[string]bool, len(ids))
	for _, id := range ids {
		requested[id] = true
	}
	var switches map[string]any
	if engine.store != nil {
		stored, err := engine.store.read("settings.json")
		if err != nil {
			return nil, err
		}
		settings, _ := stored.(map[string]any)
		switches, _ = settings["sourceSwitches"].(map[string]any)
	}
	targets := []sourceHealthTarget{}
	for _, descriptor := range registeredDescriptors() {
		id := descriptor.ID
		if len(requested) > 0 && !requested[id] || switches[id] == false {
			continue
		}
		address := sourceHealthOrigin(descriptor.BaseURL)
		if address == "" {
			hosts := descriptor.StaticHosts
			if moduleIDPattern.MatchString(id) {
				module, err := readModuleDefinition(filepath.Join(engine.downloader.moduleRoot(), id))
				if err == nil && module.manifest.ID == id {
					hosts = append(engine.downloader.readStoredDynamicHosts(module), module.manifest.Hosts...)
				}
			}
			for _, host := range hosts {
				if address = sourceHealthOrigin(host); address != "" {
					break
				}
			}
		}
		targets = append(targets, sourceHealthTarget{id, address})
	}
	client, cleanup := engine.sourceHealthHTTPClient()
	defer cleanup()
	return checkSourceHealthTargets(ctx, client, targets), nil
}

func (engine *nativeEngine) sourceHealthHTTPClient() (*http.Client, func()) {
	if engine == nil || engine.downloader == nil || engine.downloader.proxyRouter == nil {
		return sourceHealthClient, func() {}
	}
	transport := newCoreTransport(engine.downloader.proxyRouter.proxy, false)
	transport.DisableKeepAlives = true
	transport.DisableCompression = true
	return &http.Client{
		Transport:     transport,
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
	}, transport.CloseIdleConnections
}

func checkSourceHealthTargets(ctx context.Context, client *http.Client, targets []sourceHealthTarget) []sourceHealthResult {
	results := make([]sourceHealthResult, len(targets))
	var workers sync.WaitGroup
	count := min(sourceHealthConcurrency, len(targets))
	for worker := range count {
		workers.Go(func() {
			for i := worker; i < len(targets); i += count {
				select {
				case sourceHealthSlots <- struct{}{}:
					results[i] = probeSourceHealth(ctx, client, targets[i])
					<-sourceHealthSlots
				case <-ctx.Done():
					results[i] = sourceHealthResult{ID: targets[i].id, Status: "unreachable", CheckedAt: time.Now().UnixMilli()}
				}
			}
		})
	}
	workers.Wait()
	return results
}

func probeSourceHealth(ctx context.Context, client *http.Client, target sourceHealthTarget) (result sourceHealthResult) {
	result = sourceHealthResult{ID: target.id, Status: "unreachable"}
	started := time.Now()
	defer func() {
		result.LatencyMS = time.Since(started).Milliseconds()
		result.CheckedAt = time.Now().UnixMilli()
	}()
	if target.address == "" {
		return result
	}
	ctx, cancel := context.WithTimeout(withPublicNetworkOnly(withProxySource(ctx, target.id)), 5*time.Second)
	defer cancel()
	request := func(method string) (*http.Response, error) {
		req, err := http.NewRequestWithContext(ctx, method, target.address, nil)
		if err != nil {
			return nil, err
		}
		if method == http.MethodGet {
			req.Header.Set("Range", "bytes=0-0")
		}
		return client.Do(req)
	}
	response, err := request(http.MethodHead)
	if err != nil {
		return result
	}
	fallback := response.StatusCode == http.StatusMethodNotAllowed
	if fallback {
		response.Body.Close()
		response, err = request(http.MethodGet)
		if err != nil {
			return result
		}
	}
	defer response.Body.Close()
	if response.StatusCode == http.StatusForbidden || response.StatusCode == http.StatusTooManyRequests ||
		strings.EqualFold(response.Header.Get("Cf-Mitigated"), "challenge") {
		result.Status = "blocked"
		return result
	}
	if response.StatusCode >= 500 {
		return result
	}
	if fallback {
		var first [1]byte
		if _, err := io.ReadFull(response.Body, first[:]); err != nil && err != io.EOF {
			return result
		}
	}
	result.Status = "healthy"
	if time.Since(started) >= 1500*time.Millisecond {
		result.Status = "slow"
	}
	return result
}
