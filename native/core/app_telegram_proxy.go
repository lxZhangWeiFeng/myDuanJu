package core

import (
	"bufio"
	"context"
	"crypto/tls"
	"encoding/base64"
	"fmt"
	"net"
	"net/http"
	"net/url"
	"time"

	"golang.org/x/net/proxy"
)

type telegramBufferedConn struct {
	net.Conn
	reader *bufio.Reader
}

func (conn *telegramBufferedConn) Read(data []byte) (int, error) {
	return conn.reader.Read(data)
}

func telegramDial(router *proxyRouter) func(context.Context, string, string) (net.Conn, error) {
	return func(ctx context.Context, network, address string) (net.Conn, error) {
		request := &http.Request{URL: &url.URL{Scheme: "https", Host: address}}
		request = request.WithContext(withProxySource(ctx, "telegram"))
		route, err := router.proxy(request)
		if err != nil {
			return nil, err
		}
		dialer := &net.Dialer{Timeout: coreDialTimeout, KeepAlive: coreDialKeepAlive}
		if route == nil {
			return dialer.DialContext(ctx, network, address)
		}
		proxyAddress := route.Host
		if route.Port() == "" {
			port := "1080"
			switch route.Scheme {
			case "http":
				port = "80"
			case "https":
				port = "443"
			}
			proxyAddress = net.JoinHostPort(route.Hostname(), port)
		}
		switch route.Scheme {
		case "socks5", "socks5h":
			var auth *proxy.Auth
			if route.User != nil {
				password, _ := route.User.Password()
				auth = &proxy.Auth{User: route.User.Username(), Password: password}
			}
			socks, err := proxy.SOCKS5("tcp", proxyAddress, auth, dialer)
			if err != nil {
				return nil, err
			}
			contextDialer, ok := socks.(proxy.ContextDialer)
			if !ok {
				return nil, fmt.Errorf("Telegram SOCKS5 代理不支持上下文拨号")
			}
			return contextDialer.DialContext(ctx, network, address)
		case "http", "https":
			conn, err := dialer.DialContext(ctx, "tcp", proxyAddress)
			if err != nil {
				return nil, err
			}
			ready := false
			defer func() {
				if !ready {
					_ = conn.Close()
				}
			}()
			if route.Scheme == "https" {
				secure := tls.Client(conn, &tls.Config{ServerName: route.Hostname(), MinVersion: tls.VersionTLS12})
				if err := secure.HandshakeContext(ctx); err != nil {
					return nil, err
				}
				conn = secure
			}
			deadline := time.Now().Add(coreDialTimeout)
			if end, ok := ctx.Deadline(); ok && end.Before(deadline) {
				deadline = end
			}
			if err := conn.SetDeadline(deadline); err != nil {
				return nil, err
			}
			stopped := make(chan struct{})
			stop := context.AfterFunc(ctx, func() {
				_ = conn.Close()
				close(stopped)
			})
			defer func() {
				if stop != nil && !stop() {
					<-stopped
				}
			}()
			connect := &http.Request{Method: http.MethodConnect, URL: &url.URL{Opaque: address}, Host: address, Header: make(http.Header)}
			if route.User != nil {
				password, _ := route.User.Password()
				value := base64.StdEncoding.EncodeToString([]byte(route.User.Username() + ":" + password))
				connect.Header.Set("Proxy-Authorization", "Basic "+value)
			}
			if err := connect.Write(conn); err != nil {
				return nil, err
			}
			reader := bufio.NewReader(conn)
			response, err := http.ReadResponse(reader, connect)
			if err != nil {
				return nil, err
			}
			defer response.Body.Close()
			if response.StatusCode != http.StatusOK {
				return nil, fmt.Errorf("Telegram CONNECT 代理返回 HTTP %d", response.StatusCode)
			}
			if err := ctx.Err(); err != nil {
				return nil, err
			}
			if !stop() {
				<-stopped
				return nil, ctx.Err()
			}
			stop = nil
			if err := conn.SetDeadline(time.Time{}); err != nil {
				return nil, err
			}
			ready = true
			return &telegramBufferedConn{Conn: conn, reader: reader}, nil
		default:
			return nil, fmt.Errorf("Telegram 不支持代理协议 %q", route.Scheme)
		}
	}
}
