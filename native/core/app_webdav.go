package core

import (
	"bytes"
	"context"
	"encoding/base64"
	"errors"
	"io"
	"net/http"
	"net/url"
	"strings"
	"time"
)

const nativeWebDavMaxBytes = 8 << 20

func (engine *nativeEngine) webDavRequest(ctx context.Context, input nativeInput) (map[string]any, error) {
	parsed, err := url.Parse(input.URL)
	if err != nil || len(input.URL) > 2048 || parsed.Hostname() == "" || parsed.User != nil || parsed.Fragment != "" ||
		(parsed.Scheme != "http" && parsed.Scheme != "https") || strings.ContainsAny(input.URL, "\r\n\\") {
		return nil, errors.New("WebDAV 地址无效")
	}
	switch input.Method {
	case "GET", "PUT", "DELETE", "PROPFIND", "OPTIONS", "MKCOL":
	default:
		return nil, errors.New("WebDAV 请求方法无效")
	}
	if len(input.Body) > base64.StdEncoding.EncodedLen(nativeWebDavMaxBytes) || len(input.Headers) > 12 {
		return nil, errors.New("WebDAV 请求数据过大")
	}
	body, err := base64.StdEncoding.DecodeString(input.Body)
	if err != nil || len(body) > nativeWebDavMaxBytes {
		return nil, errors.New("WebDAV 请求数据无效")
	}
	ctx, cancel := context.WithTimeout(ctx, 20*time.Second)
	defer cancel()
	request, err := http.NewRequestWithContext(ctx, input.Method, parsed.String(), bytes.NewReader(body))
	if err != nil {
		return nil, err
	}
	request.Header.Set("User-Agent", UserAgent)
	request.Header.Set("Accept-Encoding", "identity")
	for key, value := range input.Headers {
		if len(value) > 4096 || strings.ContainsAny(value, "\r\n") {
			return nil, errors.New("WebDAV 请求头无效")
		}
		switch strings.ToLower(key) {
		case "authorization", "content-type", "if-match", "if-none-match", "depth":
			request.Header.Set(key, value)
		default:
			return nil, errors.New("WebDAV 请求头无效")
		}
	}
	client := *engine.downloader.clientForContext(ctx)
	client.Timeout = 20 * time.Second
	client.CheckRedirect = func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }
	response, err := client.Do(request)
	if err != nil {
		return nil, err
	}
	defer response.Body.Close()
	limit := input.MaxBytes
	if limit <= 0 {
		limit = 64 << 10
	}
	if limit > nativeWebDavMaxBytes {
		return nil, errors.New("WebDAV 响应上限无效")
	}
	data, err := io.ReadAll(io.LimitReader(response.Body, int64(limit)+1))
	if err != nil {
		return nil, err
	}
	if len(data) > limit {
		return nil, errors.New("云端同步文件过大")
	}
	headers := make(map[string]string)
	for _, key := range []string{"ETag", "WWW-Authenticate", "Location"} {
		if value := response.Header.Get(key); value != "" {
			if len(value) > 4096 {
				return nil, errors.New("WebDAV 响应头过大")
			}
			headers[strings.ToLower(key)] = value
		}
	}
	return map[string]any{"status": response.StatusCode, "headers": headers, "body": base64.StdEncoding.EncodeToString(data)}, nil
}
