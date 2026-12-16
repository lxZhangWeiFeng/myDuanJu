package core

import (
	"context"
	"fmt"
	"io"
	"net/http"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

func TestDNSResetDiscardsOldInflightAnswer(t *testing.T) {
	started, release := make(chan struct{}), make(chan struct{})
	var requests atomic.Int32
	resolver := newDNSResolver(http.DefaultTransport.(*http.Transport))
	resolver.endpoints = []string{"https://doh.test/resolve"}
	resolver.client = &http.Client{Transport: roundTripFunc(func(request *http.Request) (*http.Response, error) {
		address := "8.8.4.4"
		if requests.Add(1) == 1 {
			close(started)
			select {
			case <-release:
			case <-request.Context().Done():
				return nil, request.Context().Err()
			}
			address = "1.1.1.1"
		}
		body := fmt.Sprintf(`{"Status":0,"Answer":[{"type":1,"TTL":30,"data":%q}]}`, address)
		return &http.Response{StatusCode: http.StatusOK, Header: make(http.Header), Body: io.NopCloser(strings.NewReader(body))}, nil
	})}
	ctx, cancel := context.WithTimeout(t.Context(), 2*time.Second)
	defer cancel()
	lookup := func() (string, error) {
		entry, err := resolver.lookupEntry(ctx, "media.test", "")
		return strings.Join(entry.addresses, ","), err
	}
	first := make(chan error, 1)
	go func() {
		got, err := lookup()
		if err == nil && got != "8.8.4.4" {
			err = fmt.Errorf("重置前开始的查询返回旧地址 %s", got)
		}
		first <- err
	}()
	select {
	case <-started:
	case <-ctx.Done():
		t.Fatal("DoH 请求未启动")
	}
	resolver.reset()
	if got, err := lookup(); err != nil || got != "8.8.4.4" {
		t.Fatalf("重置后的查询未独立发出：%q, %v", got, err)
	}
	close(release)
	if err := <-first; err != nil {
		t.Fatal(err)
	}
	if got, err := lookup(); err != nil || got != "8.8.4.4" || requests.Load() != 2 {
		t.Fatalf("旧 DoH 结果污染新缓存：%q, %v, requests=%d", got, err, requests.Load())
	}
}
