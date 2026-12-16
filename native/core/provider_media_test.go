package core

import (
	"context"
	"errors"
	"io"
	"net/http"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

type providerMirrorBody struct {
	ctx     context.Context
	payload *strings.Reader
	closed  chan struct{}
	once    sync.Once
}

func (body *providerMirrorBody) Read(buffer []byte) (int, error) {
	if body.payload != nil {
		return body.payload.Read(buffer)
	}
	<-body.ctx.Done()
	return 0, body.ctx.Err()
}

func (body *providerMirrorBody) Close() error {
	body.once.Do(func() { close(body.closed) })
	return nil
}

func TestFetchProviderRequestRacesMirrorsAndClosesLosers(t *testing.T) {
	const source = "provider-mirror-race-test"
	const first = "mirror-one.provider-race.invalid"
	const second = "mirror-two.provider-race.invalid"
	const third = "mirror-three.provider-race.invalid"
	descriptor := SourceDescriptor{
		ID: source, Name: "镜像竞速测试", BaseURL: "https://" + first,
		Aliases: []string{first, second, third},
	}
	Register(descriptor, func(Host) Provider { return &registryTestProvider{descriptor: descriptor} })
	t.Cleanup(func() { Unregister(source) })

	var firstStarted, secondStarted atomic.Bool
	var badCookies atomic.Int32
	var firstBody, secondBody, winnerBody atomic.Pointer[providerMirrorBody]
	transport := roundTripFunc(func(request *http.Request) (*http.Response, error) {
		if request.Header.Get("Cookie") != "sid=authenticated" {
			badCookies.Add(1)
		}
		var body *providerMirrorBody
		switch request.URL.Hostname() {
		case first:
			body = &providerMirrorBody{ctx: request.Context(), closed: make(chan struct{})}
			firstBody.Store(body)
			firstStarted.Store(true)
		case second:
			body = &providerMirrorBody{ctx: request.Context(), closed: make(chan struct{})}
			secondBody.Store(body)
			secondStarted.Store(true)
		case third:
			if !firstStarted.Load() || !secondStarted.Load() {
				t.Errorf("third mirror started before the first two candidates")
			}
			body = &providerMirrorBody{ctx: request.Context(), payload: strings.NewReader("winner"), closed: make(chan struct{})}
			winnerBody.Store(body)
		default:
			return nil, errors.New("unexpected mirror: " + request.URL.Host)
		}
		return &http.Response{
			StatusCode:    http.StatusOK,
			Status:        "200 OK",
			Header:        make(http.Header),
			Body:          body,
			ContentLength: -1,
			Request:       request,
		}, nil
	})
	downloader := &Downloader{
		cfg:           Config{Retries: 1},
		client:        &http.Client{Transport: transport},
		limiter:       newRequestLimiter(3, 0),
		providerHosts: map[string]string{},
	}
	rawURL := "https://" + first + "/api/text"
	mirrors := []string{"https://" + first, "https://" + second, "https://" + third}
	ctx := context.WithValue(t.Context(), providerTextMirrorsKey{}, mirrors)
	ctx = context.WithValue(ctx, providerTextCookieKey{}, "sid=authenticated")
	started := time.Now()
	body, err := downloader.fetchProviderRequest(ctx, rawURL, rawURL, nil)
	elapsed := time.Since(started)
	if err != nil || body != "winner" {
		t.Fatalf("fetchProviderRequest = %q, %v", body, err)
	}
	if elapsed >= 2*time.Second {
		t.Fatalf("third mirror won after %v", elapsed)
	}
	if badCookies.Load() != 0 {
		t.Fatalf("mirror requests lost the source login cookie: %d", badCookies.Load())
	}
	if got := downloader.PreferredSite(source); got != "https://"+third {
		t.Fatalf("preferred mirror = %q, want %q", got, "https://"+third)
	}
	candidates := downloader.providerURLCandidates(ctx, rawURL)
	if len(candidates) == 0 || !strings.HasPrefix(candidates[0], "https://"+third+"/") {
		t.Fatalf("successful mirror was not tried first next time: %v", candidates)
	}
	for _, candidate := range []struct {
		name string
		body *providerMirrorBody
	}{
		{name: "first", body: firstBody.Load()},
		{name: "second", body: secondBody.Load()},
		{name: "winner", body: winnerBody.Load()},
	} {
		if candidate.body == nil {
			t.Fatalf("%s mirror response was never received", candidate.name)
		}
		select {
		case <-candidate.body.closed:
		case <-time.After(time.Second):
			t.Fatalf("%s mirror response body remained open", candidate.name)
		}
	}
	if !firstStarted.Load() || !secondStarted.Load() {
		t.Fatal("the initial mirror candidates did not start")
	}
}

func TestFetchProviderPostRequestsAreSequential(t *testing.T) {
	const source = "provider-post-sequential-test"
	const first = "mirror-one.provider-post.invalid"
	const second = "mirror-two.provider-post.invalid"
	const third = "mirror-three.provider-post.invalid"
	descriptor := SourceDescriptor{ID: source, Name: "POST 顺序测试", BaseURL: "https://" + first,
		Aliases: []string{first, second, third}}
	Register(descriptor, func(Host) Provider { return &registryTestProvider{descriptor: descriptor} })
	t.Cleanup(func() { Unregister(source) })

	var active, maxActive atomic.Int32
	var requestsMu sync.Mutex
	var requests []string
	transport := roundTripFunc(func(request *http.Request) (*http.Response, error) {
		if request.Method != http.MethodPost {
			t.Errorf("请求方法 = %s, want POST", request.Method)
		}
		current := active.Add(1)
		defer active.Add(-1)
		for maximum := maxActive.Load(); current > maximum && !maxActive.CompareAndSwap(maximum, current); maximum = maxActive.Load() {
		}
		requestsMu.Lock()
		requests = append(requests, request.URL.Hostname())
		requestsMu.Unlock()
		status, body := http.StatusOK, "ok"
		if request.URL.Hostname() == first {
			time.Sleep(750 * time.Millisecond)
			status, body = http.StatusBadGateway, "temporary failure"
		}
		return &http.Response{StatusCode: status, Status: http.StatusText(status), Header: make(http.Header),
			Body: io.NopCloser(strings.NewReader(body)), ContentLength: int64(len(body)), Request: request}, nil
	})
	downloader := &Downloader{cfg: Config{Retries: 1}, client: &http.Client{Transport: transport},
		limiter: newRequestLimiter(3, 0), providerHosts: map[string]string{}}
	rawURL := "https://" + first + "/api/text"
	ctx := context.WithValue(t.Context(), providerTextMirrorsKey{}, []string{
		rawURL, "https://" + second + "/api/text", "https://" + third + "/api/text",
	})
	body, err := downloader.fetchProviderRequest(ctx, rawURL, rawURL, []byte(`{"commit":true}`))
	if err != nil || body != "ok" {
		t.Fatalf("POST fetch = %q, %v", body, err)
	}
	requestsMu.Lock()
	got := append([]string(nil), requests...)
	requestsMu.Unlock()
	if maxActive.Load() != 1 || len(got) != 2 || got[0] != first || got[1] != second {
		t.Fatalf("POST 候选请求并发或顺序错误：maxActive=%d requests=%v", maxActive.Load(), got)
	}
}

func TestFetchProviderRaceStopsOnNonRetryableErrors(t *testing.T) {
	for _, test := range []struct {
		name      string
		status    int
		challenge bool
		backoff   bool
	}{
		{name: "forbidden", status: http.StatusForbidden},
		{name: "waf", status: http.StatusForbidden, challenge: true},
		{name: "request-backoff", backoff: true},
	} {
		t.Run(test.name, func(t *testing.T) {
			source := "provider-stop-" + test.name
			first := "first." + test.name + ".provider-stop.invalid"
			second := "second." + test.name + ".provider-stop.invalid"
			descriptor := SourceDescriptor{ID: source, Name: "停止竞速测试", BaseURL: "https://" + first,
				Aliases: []string{first, second}}
			Register(descriptor, func(Host) Provider { return &registryTestProvider{descriptor: descriptor} })
			t.Cleanup(func() { Unregister(source) })
			var requests atomic.Int32
			transport := roundTripFunc(func(request *http.Request) (*http.Response, error) {
				requests.Add(1)
				response := &http.Response{StatusCode: test.status, Status: http.StatusText(test.status),
					Header: make(http.Header), Body: io.NopCloser(strings.NewReader("blocked")),
					ContentLength: 7, Request: request}
				if test.challenge {
					response.Header.Set("Cf-Mitigated", "challenge")
				}
				return response, nil
			})
			limiter := newRequestLimiter(3, 0)
			if test.backoff {
				limiter.backoffs[first] = &RequestBackoff{host: first, until: time.Now().Add(time.Minute), status: http.StatusTooManyRequests}
			}
			downloader := &Downloader{cfg: Config{Retries: 1}, client: &http.Client{Transport: transport},
				limiter: limiter, providerHosts: map[string]string{}}
			rawURL := "https://" + first + "/api/text"
			ctx := context.WithValue(t.Context(), providerTextMirrorsKey{}, []string{rawURL, "https://" + second + "/api/text"})
			_, err := downloader.fetchProviderRequest(ctx, rawURL, rawURL, nil)
			if err == nil || !strings.Contains(err.Error(), "已尝试 1 个地址") {
				t.Fatalf("不可重试错误或尝试次数有误：%v", err)
			}
			var backoff *RequestBackoff
			if test.backoff && !errors.As(err, &backoff) {
				t.Fatalf("回退错误类型丢失：%v", err)
			}
			wantRequests := int32(1)
			if test.backoff {
				wantRequests = 0
			}
			if got := requests.Load(); got != wantRequests {
				t.Fatalf("不可重试错误后请求数 = %d, want %d", got, wantRequests)
			}
		})
	}
}

func TestFetchProviderRaceTriesSameHostFallbackAfterRetryableFailures(t *testing.T) {
	const source, first, second = "provider-same-host-test", "first.provider-fallback.invalid", "second.provider-fallback.invalid"
	descriptor := SourceDescriptor{ID: source, BaseURL: "https://" + first, Aliases: []string{first, second}}
	Register(descriptor, func(Host) Provider { return &registryTestProvider{descriptor: descriptor} })
	t.Cleanup(func() { Unregister(source) })
	rawURL := "https://" + first + "/api/text"
	alternate := "https://" + first + ":8443/api/text"
	var attempts atomic.Int32
	d := &Downloader{limiter: newRequestLimiter(3, 0), client: &http.Client{Transport: roundTripFunc(func(request *http.Request) (*http.Response, error) {
		n := attempts.Add(1)
		status, body := http.StatusBadGateway, "retryable"
		if request.URL.String() == alternate {
			if n != 3 {
				t.Errorf("同域备选地址未在不同域名失败后尝试：attempt=%d", n)
			}
			status, body = http.StatusOK, "alternate"
		}
		return &http.Response{StatusCode: status, Header: make(http.Header), Body: io.NopCloser(strings.NewReader(body)), Request: request}, nil
	})}}
	ctx := context.WithValue(t.Context(), providerTextMirrorsKey{}, []string{rawURL, alternate, "https://" + second + "/api/text"})
	if got, err := d.fetchProviderRequest(ctx, rawURL, rawURL, nil); err != nil || got != "alternate" || attempts.Load() != 3 {
		t.Fatalf("同域备选地址未使用：%q, %v, attempts=%d", got, err, attempts.Load())
	}
}

func TestRaceCandidatesCancelsActiveLoserOnStopError(t *testing.T) {
	started, cancelled := make(chan struct{}), make(chan struct{})
	ctx, cancel := context.WithTimeout(t.Context(), time.Second)
	defer cancel()
	failure := errors.New("non-retryable")
	_, err := raceCandidates(ctx, 3, 2, 0, func(ctx context.Context, index int) (int, error) {
		switch index {
		case 0:
			select {
			case <-started:
				return 0, providerStopRaceError{err: failure}
			case <-ctx.Done():
				return 0, ctx.Err()
			}
		case 1:
			close(started)
			<-ctx.Done()
			close(cancelled)
			return 0, ctx.Err()
		default:
			t.Error("不可重试错误后仍启动了额外候选")
			return 0, errors.New("unexpected candidate")
		}
	}, nil)
	if !errors.Is(err, failure) {
		t.Fatalf("竞速未返回不可重试错误：%v", err)
	}
	select {
	case <-cancelled:
	case <-ctx.Done():
		t.Fatal("竞速停止后在途候选未取消")
	}
}

func TestRaceCandidatesRejectsInvalidBounds(t *testing.T) {
	attempt := func(context.Context, int) (int, error) { return 1, nil }
	for _, tc := range []struct {
		count int
		limit int
	}{{count: 0, limit: 1}, {count: -1, limit: 1}, {count: 1, limit: 0}, {count: 1, limit: -1}} {
		if _, err := raceCandidates(t.Context(), tc.count, tc.limit, time.Millisecond, attempt, nil); err == nil {
			t.Fatalf("raceCandidates(%d, %d) unexpectedly succeeded", tc.count, tc.limit)
		}
	}
}
