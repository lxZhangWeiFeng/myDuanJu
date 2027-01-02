package core

import (
	"context"
	"crypto/tls"
	"errors"
	"net"
	"net/http"
	"net/url"
	"time"
)

const (
	coreDialTimeout           = 10 * time.Second
	coreDialKeepAlive         = 15 * time.Second
	coreTLSHandshakeTimeout   = 10 * time.Second
	coreResponseHeaderTimeout = 20 * time.Second
	coreIdleConnTimeout       = 30 * time.Second
	coreHTTP2ReadIdleTimeout  = 15 * time.Second
	coreHTTP2PingTimeout      = 5 * time.Second
	coreHTTP2WriteByteTimeout = 10 * time.Second
)

func newCoreTransport(proxy func(*http.Request) (*url.URL, error), insecureTLS bool) *http.Transport {
	transport := http.DefaultTransport.(*http.Transport).Clone()
	dialer := &net.Dialer{
		Timeout:   coreDialTimeout,
		KeepAlive: coreDialKeepAlive,
	}
	transport.DialContext = dialPublicSafeContext(dialer.DialContext)
	transport.TLSClientConfig = &tls.Config{
		MinVersion:         tls.VersionTLS12,
		InsecureSkipVerify: insecureTLS,
	}
	transport.TLSHandshakeTimeout = coreTLSHandshakeTimeout
	transport.ResponseHeaderTimeout = coreResponseHeaderTimeout
	transport.IdleConnTimeout = coreIdleConnTimeout
	transport.MaxIdleConnsPerHost = 8
	transport.ForceAttemptHTTP2 = true
	transport.HTTP2 = &http.HTTP2Config{
		SendPingTimeout:  coreHTTP2ReadIdleTimeout,
		PingTimeout:      coreHTTP2PingTimeout,
		WriteByteTimeout: coreHTTP2WriteByteTimeout,
	}
	transport.Proxy = wrapPublicSafeProxy(proxy)
	return transport
}

func (d *Downloader) clientForContext(ctx context.Context) *http.Client {
	if ctx.Value(nativeCoverNetworkKey{}) == true && d.coverClient != nil {
		return d.coverClient
	}
	if ctx.Value(BackgroundCatalogKey{}) == true && d.backgroundClient != nil {
		return d.backgroundClient
	}
	return d.client
}

func shouldInvalidateRoute(ctx context.Context, err error) bool {
	return err != nil && ctx.Err() != context.Canceled && !errors.Is(err, context.Canceled)
}

func closeIdleOnTimeout(ctx context.Context, client *http.Client, err error) {
	var timeout net.Error
	if shouldInvalidateRoute(ctx, err) && errors.As(err, &timeout) && timeout.Timeout() {
		client.CloseIdleConnections()
	}
}

func resetTransport(transport http.RoundTripper) {
	if resetter, ok := transport.(interface{ reset() }); ok {
		resetter.reset()
	} else if closer, ok := transport.(interface{ CloseIdleConnections() }); ok {
		closer.CloseIdleConnections()
	}
}

func (engine *nativeEngine) resetNetwork() {
	engine.resetNetworkTransports()
	if engine != nil && engine.telegram != nil {
		engine.telegram.resetNetwork()
	}
}

func (engine *nativeEngine) resetNetworkTransports() {
	if engine == nil || engine.downloader == nil {
		return
	}
	engine.mu.Lock()
	stream := engine.stream
	engine.mu.Unlock()
	if stream != nil {
		stream.invalidateLoopbackHealth()
	}
	engine.cast.mu.Lock()
	active := engine.cast.active
	engine.cast.mu.Unlock()
	engine.downloader.resetNetworkState(active)
}

func (d *Downloader) resetNetwork() {
	d.resetNetworkState(false)
}

func (d *Downloader) resetNetworkState(preserveActive bool) {
	if d == nil {
		return
	}
	if !preserveActive {
		d.browserCookies.reset()
		if d.proxyRouter != nil {
			d.proxyRouter.resetCache()
		}
	}
	for _, client := range []*http.Client{d.client, d.coverClient, d.backgroundClient} {
		if client != nil {
			if preserveActive {
				client.CloseIdleConnections()
			} else {
				resetTransport(client.Transport)
			}
		}
	}
	d.directMu.Lock()
	direct := d.direct
	d.directMu.Unlock()
	if direct != nil {
		direct.CloseIdleConnections()
	}
	castClient.CloseIdleConnections()
}
