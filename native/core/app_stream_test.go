package core

import (
	"context"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

type streamBlockingBody struct {
	ctx    context.Context
	sent   bool
	once   sync.Once
	closed chan struct{}
}

func (body *streamBlockingBody) Read(buffer []byte) (int, error) {
	if !body.sent {
		body.sent = true
		buffer[0] = 'f'
		return 1, nil
	}
	<-body.ctx.Done()
	return 0, body.ctx.Err()
}

func (body *streamBlockingBody) Close() error {
	body.once.Do(func() { close(body.closed) })
	return nil
}

type streamSignalWriter struct {
	recorder *httptest.ResponseRecorder
	written  chan struct{}
	once     sync.Once
}

func (writer *streamSignalWriter) Header() http.Header { return writer.recorder.Header() }

func (writer *streamSignalWriter) WriteHeader(status int) { writer.recorder.WriteHeader(status) }

func (writer *streamSignalWriter) Write(data []byte) (int, error) {
	count, err := writer.recorder.Write(data)
	writer.once.Do(func() { close(writer.written) })
	return count, err
}

func TestNativeStreamForwardsVideoBeforeReadingFullProbe(t *testing.T) {
	var hits atomic.Int32
	var body *streamBlockingBody
	client := &http.Client{Transport: roundTripFunc(func(request *http.Request) (*http.Response, error) {
		hits.Add(1)
		body = &streamBlockingBody{ctx: request.Context(), closed: make(chan struct{})}
		return &http.Response{
			StatusCode: http.StatusOK, Status: "200 OK",
			Header: http.Header{"Content-Type": {"video/mp4"}}, Body: body,
			ContentLength: -1, Request: request,
		}, nil
	})}
	token := "stream-first-byte"
	assetID := "movie.mp4"
	session := &nativeStreamSession{
		origin: "http://127.0.0.1", assets: map[string]nativeStreamAsset{
			assetID: {kind: "media", address: "https://media.example/movie.mp4"},
		}, ctx: context.Background(),
	}
	stream := &nativeStreamServer{downloader: &Downloader{client: client}, sessions: map[string]*nativeStreamSession{token: session}}
	requestContext, cancel := context.WithCancel(context.Background())
	defer cancel()
	request, err := http.NewRequestWithContext(requestContext, http.MethodGet, session.origin+"/"+token+"/"+assetID, nil)
	if err != nil {
		t.Fatal(err)
	}
	recorder := httptest.NewRecorder()
	writer := &streamSignalWriter{recorder: recorder, written: make(chan struct{})}
	done := make(chan struct{})
	go func() {
		stream.nativeServe(writer, request)
		close(done)
	}()
	select {
	case <-writer.written:
	case <-time.After(500 * time.Millisecond):
		cancel()
		<-done
		t.Fatal("media response waited for the complete 512-byte playlist probe")
	}
	cancel()
	<-done
	if got := hits.Load(); got != 1 {
		t.Fatalf("upstream media requests = %d, want 1", got)
	}
	if recorder.Code != http.StatusOK || recorder.Header().Get("Content-Type") != "video/mp4" || recorder.Body.String() != "f" {
		t.Fatalf("stream response = %d %v %q", recorder.Code, recorder.Header(), recorder.Body.String())
	}
	if body == nil {
		t.Fatal("upstream body was not received")
	}
	select {
	case <-body.closed:
	case <-time.After(time.Second):
		t.Fatal("upstream media body remained open after cancellation")
	}
}

func TestNativeStreamFlushesFirstVideoByteToHTTPClient(t *testing.T) {
	const token, assetID = "first-byte", "movie.mp4"
	upstream := &http.Client{Transport: roundTripFunc(func(request *http.Request) (*http.Response, error) {
		return &http.Response{StatusCode: http.StatusOK, Header: http.Header{"Content-Type": {"video/mp4"}},
			Body: &streamBlockingBody{ctx: request.Context(), closed: make(chan struct{})}, Request: request}, nil
	})}
	session := &nativeStreamSession{assets: map[string]nativeStreamAsset{
		assetID: {kind: "media", address: "https://media.test/movie.mp4"},
	}, ctx: t.Context()}
	stream := &nativeStreamServer{downloader: &Downloader{client: upstream}, sessions: map[string]*nativeStreamSession{token: session}}
	server := httptest.NewServer(http.HandlerFunc(stream.nativeServe))
	defer server.Close()
	ctx, cancel := context.WithTimeout(t.Context(), 500*time.Millisecond)
	defer cancel()
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, server.URL+"/"+token+"/"+assetID, nil)
	if err != nil {
		t.Fatal(err)
	}
	response, err := server.Client().Do(request)
	if err != nil {
		t.Fatal(err)
	}
	defer response.Body.Close()
	var first [1]byte
	if _, err := io.ReadFull(response.Body, first[:]); err != nil || first[0] != 'f' {
		t.Fatalf("播放器未立即收到首字节：%q, %v", first[:], err)
	}
}

func TestNativeStreamRewritesPlaylistServedAsVideo(t *testing.T) {
	for _, prefix := range []string{"", "\ufeff"} {
		t.Run(fmt.Sprintf("bom=%t", prefix != ""), func(t *testing.T) {
			const token, assetID = "hidden-playlist", "entry.ts"
			const origin = "http://127.0.0.1"
			const source = "https://media.test/path/entry.ts"
			playlist := prefix + "#EXTM3U\n#EXT-X-TARGETDURATION:5\n#EXTINF:5,\nsegment.ts\n#EXT-X-ENDLIST\n"
			client := &http.Client{Transport: roundTripFunc(func(request *http.Request) (*http.Response, error) {
				return &http.Response{StatusCode: http.StatusOK, Header: http.Header{"Content-Type": {"video/mp2t"}},
					Body: io.NopCloser(strings.NewReader(playlist)), Request: request}, nil
			})}
			session := &nativeStreamSession{origin: origin, assets: map[string]nativeStreamAsset{
				assetID: {kind: "media", address: source},
			}, ctx: t.Context()}
			stream := &nativeStreamServer{downloader: &Downloader{client: client}, sessions: map[string]*nativeStreamSession{token: session}}
			recorder := httptest.NewRecorder()
			stream.nativeServe(recorder, httptest.NewRequest(http.MethodGet, origin+"/"+token+"/"+assetID, nil))
			if recorder.Code != http.StatusOK || recorder.Header().Get("Content-Type") != "application/vnd.apple.mpegurl" {
				t.Fatalf("未识别伪装的 M3U8：%d, %v", recorder.Code, recorder.Header())
			}
			body := recorder.Body.String()
			for id, asset := range session.assets {
				if asset.address == "https://media.test/path/segment.ts" && strings.Contains(body, origin+"/"+token+"/"+id) {
					return
				}
			}
			t.Fatalf("分片地址未重写：%s", body)
		})
	}
}

func TestNativeServePrefixReturnsAvailableRangeWithoutUpstream(t *testing.T) {
	const token = "prefix-range"
	const assetID = "movie.mp4"
	prefix := []byte("first-half")
	var upstreamCalls atomic.Int32
	client := &http.Client{Transport: roundTripFunc(func(request *http.Request) (*http.Response, error) {
		upstreamCalls.Add(1)
		<-request.Context().Done()
		return nil, request.Context().Err()
	})}
	asset := nativeStreamAsset{
		kind: "media", address: "https://media.example/movie.mp4", data: prefix,
		contentType: "video/mp4", total: 8192, etag: `"stable"`,
	}
	session := &nativeStreamSession{
		origin: "http://127.0.0.1", assets: map[string]nativeStreamAsset{assetID: asset},
		ctx: context.Background(),
	}
	stream := &nativeStreamServer{downloader: &Downloader{client: client}, sessions: map[string]*nativeStreamSession{token: session}}
	for _, test := range []struct {
		rangeHeader string
		start       int
	}{
		{rangeHeader: "bytes=0-", start: 0},
		{rangeHeader: "bytes=3-", start: 3},
		{rangeHeader: "bytes=2-20", start: 2},
	} {
		ctx, cancel := context.WithCancel(t.Context())
		request := httptest.NewRequest(http.MethodGet, session.origin+"/"+token+"/"+assetID, nil).WithContext(ctx)
		request.Header.Set("Range", test.rangeHeader)
		recorder := httptest.NewRecorder()
		done := make(chan struct{})
		go func() {
			stream.nativeServe(recorder, request)
			close(done)
		}()
		select {
		case <-done:
			cancel()
		case <-time.After(300 * time.Millisecond):
			cancel()
			<-done
			t.Fatalf("%s waited for an upstream continuation", test.rangeHeader)
		}
		wantBody := string(prefix[test.start:])
		wantRange := fmt.Sprintf("bytes %d-9/8192", test.start)
		if recorder.Code != http.StatusPartialContent || recorder.Header().Get("Content-Range") != wantRange {
			t.Fatalf("%s response = %d %q, want %s", test.rangeHeader, recorder.Code, recorder.Header().Get("Content-Range"), wantRange)
		}
		if recorder.Header().Get("Content-Length") != fmt.Sprint(len(wantBody)) || recorder.Body.String() != wantBody {
			t.Fatalf("%s body = %q (%s bytes)", test.rangeHeader, recorder.Body.String(), recorder.Header().Get("Content-Length"))
		}
		cancel()
	}
	if got := upstreamCalls.Load(); got != 0 {
		t.Fatalf("preloaded range sent %d upstream requests", got)
	}
}
