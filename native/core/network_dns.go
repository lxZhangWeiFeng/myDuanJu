package core

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"sync"
	"time"
)

const dnsAlternateSubnet = "8.8.8.0/24"
const dnsLookupTimeout = 2500 * time.Millisecond

type dnsCacheEntry struct {
	addresses []string
	expires   time.Time
}

type dnsResolver struct {
	client     *http.Client
	mu         sync.Mutex
	cache      map[string]dnsCacheEntry
	inFlight   map[string]chan struct{}
	generation uint64
	endpoints  []string
}

func newDNSResolver(transport *http.Transport) *dnsResolver {
	lookupTransport := transport.Clone()
	lookupTransport.TLSClientConfig = nil
	lookupTransport.ResponseHeaderTimeout = dnsLookupTimeout
	return &dnsResolver{
		client: &http.Client{Transport: lookupTransport, Timeout: dnsLookupTimeout},
		cache:  map[string]dnsCacheEntry{}, inFlight: map[string]chan struct{}{},
		endpoints: []string{
			"https://dns.alidns.com/resolve",
			"https://223.5.5.5/resolve",
			"https://dns.google/resolve",
			"https://8.8.8.8/resolve",
		},
	}
}

func (resolver *dnsResolver) reset() {
	if resolver == nil {
		return
	}
	if resolver.client != nil {
		resolver.client.CloseIdleConnections()
	}
	resolver.mu.Lock()
	resolver.generation++
	resolver.cache = map[string]dnsCacheEntry{}
	for _, pending := range resolver.inFlight {
		close(pending)
	}
	resolver.inFlight = map[string]chan struct{}{}
	resolver.mu.Unlock()
}

func (resolver *dnsResolver) lookupEntry(ctx context.Context, host, subnet string) (dnsCacheEntry, error) {
	cacheKey := host + "|" + subnet
	for {
		if err := ctx.Err(); err != nil {
			return dnsCacheEntry{}, err
		}
		resolver.mu.Lock()
		if entry, found := resolver.cache[cacheKey]; found && time.Now().Before(entry.expires) {
			resolver.mu.Unlock()
			return entry, nil
		}
		if pending := resolver.inFlight[cacheKey]; pending != nil {
			resolver.mu.Unlock()
			select {
			case <-pending:
				continue
			case <-ctx.Done():
				return dnsCacheEntry{}, ctx.Err()
			}
		}
		generation := resolver.generation
		pending := make(chan struct{})
		resolver.inFlight[cacheKey] = pending
		resolver.mu.Unlock()

		entry, err := resolver.query(ctx, host, subnet)
		resolver.mu.Lock()
		if generation != resolver.generation {
			resolver.mu.Unlock()
			continue
		}
		if err == nil {
			resolver.cache[cacheKey] = entry
		}
		close(pending)
		delete(resolver.inFlight, cacheKey)
		resolver.mu.Unlock()
		return entry, err
	}
}

func (resolver *dnsResolver) query(ctx context.Context, host, subnet string) (dnsCacheEntry, error) {
	if len(resolver.endpoints) == 0 {
		return dnsCacheEntry{}, errors.New("DoH 未返回公网 IPv4 地址")
	}
	return raceCandidates(ctx, len(resolver.endpoints), 4, 150*time.Millisecond, func(ctx context.Context, index int) (dnsCacheEntry, error) {
		return resolver.queryEndpoint(ctx, resolver.endpoints[index], host, subnet)
	}, nil)
}

func (resolver *dnsResolver) queryEndpoint(ctx context.Context, endpoint, host, subnet string) (dnsCacheEntry, error) {
	lookupURL, err := url.Parse(endpoint)
	if err != nil {
		return dnsCacheEntry{}, err
	}
	query := lookupURL.Query()
	query.Set("name", host)
	query.Set("type", "A")
	if subnet != "" {
		query.Set("edns_client_subnet", subnet)
	}
	lookupURL.RawQuery = query.Encode()
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, lookupURL.String(), nil)
	if err != nil {
		return dnsCacheEntry{}, err
	}
	request.Header.Set("Accept", "application/dns-json")
	response, err := resolver.client.Do(request)
	if err != nil {
		closeIdleOnTimeout(ctx, resolver.client, err)
		return dnsCacheEntry{}, PublicError(err)
	}
	var payload struct {
		Status int `json:"Status"`
		Answer []struct {
			Type int    `json:"type"`
			TTL  int    `json:"TTL"`
			Data string `json:"data"`
		} `json:"Answer"`
	}
	err = json.NewDecoder(io.LimitReader(response.Body, 65536)).Decode(&payload)
	closeErr := response.Body.Close()
	if err != nil {
		closeIdleOnTimeout(ctx, resolver.client, err)
	}
	if response.StatusCode != http.StatusOK || err != nil || closeErr != nil || payload.Status != 0 {
		return dnsCacheEntry{}, errors.New("DoH 服务没有返回有效 DNS 记录")
	}
	entry := dnsCacheEntry{}
	ttl := 300
	var addressErr error
	for _, answer := range payload.Answer {
		if answer.Type != 1 {
			continue
		}
		address := net.ParseIP(answer.Data)
		if address == nil || address.To4() == nil {
			addressErr = errors.New("DoH 返回无效 IPv4 地址")
			break
		}
		entry.addresses = append(entry.addresses, address.String())
		if answer.TTL < ttl {
			ttl = answer.TTL
		}
	}
	if addressErr == nil {
		addressErr = validateCDNAddresses(entry.addresses)
	}
	if addressErr != nil {
		return dnsCacheEntry{}, fmt.Errorf("DoH 未返回可用公网 IPv4 地址：%w", addressErr)
	}
	if ttl < 1 {
		ttl = 1
	}
	entry.expires = time.Now().Add(time.Duration(ttl) * time.Second)
	return entry, nil
}
