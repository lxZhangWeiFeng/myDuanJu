package core

import (
	"context"
	"encoding/base64"
	"net/http"
	"net/http/httptest"
	"reflect"
	"strings"
	"testing"
	"time"
)

func TestWebDavRequestValidatesMethodsURLsHeadersAndResponseLimit(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		writer.Header().Set("ETag", `"v2"`)
		_, _ = writer.Write([]byte("12345"))
	}))
	defer server.Close()
	engine := &nativeEngine{downloader: &Downloader{client: server.Client()}}
	if _, err := engine.webDavRequest(context.Background(), nativeInput{Method: "TRACE", URL: server.URL}); err == nil {
		t.Fatal("unsupported method accepted")
	}
	if _, err := engine.webDavRequest(context.Background(), nativeInput{Method: "GET", URL: "file:///private"}); err == nil {
		t.Fatal("non-http URL accepted")
	}
	if _, err := engine.webDavRequest(context.Background(), nativeInput{Method: "GET", URL: server.URL, Headers: map[string]string{"Host": "evil.example"}}); err == nil {
		t.Fatal("unapproved request header accepted")
	}
	if _, err := engine.webDavRequest(context.Background(), nativeInput{Method: "GET", URL: server.URL, MaxBytes: 4}); err == nil {
		t.Fatal("oversized response accepted")
	}
	deleted, err := engine.webDavRequest(context.Background(), nativeInput{Method: http.MethodDelete, URL: server.URL})
	if err != nil || deleted["status"] != http.StatusOK {
		t.Fatalf("DELETE request failed: %+v err=%v", deleted, err)
	}
}

func TestWebDavRequestReturnsBoundedBodyAndConditionalHeaders(t *testing.T) {
	var received string
	server := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		received = request.Header.Get("If-Match") + ":" + request.Header.Get("Content-Type")
		writer.Header().Set("ETag", `"next"`)
		_, _ = writer.Write([]byte("ok"))
	}))
	defer server.Close()
	engine := &nativeEngine{downloader: &Downloader{client: server.Client()}}
	body := []byte("manifest")
	result, err := engine.webDavRequest(context.Background(), nativeInput{Method: http.MethodPut, URL: server.URL, Headers: map[string]string{"If-Match": `"old"`, "Content-Type": "application/json"}, Body: base64.StdEncoding.EncodeToString(body), MaxBytes: 2})
	if err != nil {
		t.Fatal(err)
	}
	if received != `"old":application/json` || result["status"] != http.StatusOK || result["body"] != base64.StdEncoding.EncodeToString([]byte("ok")) {
		t.Fatalf("request/result = %q %+v", received, result)
	}
	if strings.Contains(result["body"].(string), "manifest") {
		t.Fatal("response unexpectedly contains request body")
	}
}

func TestDownloadRetryDelaysAreBoundedAndIncreasing(t *testing.T) {
	manager := &nativeDownloads{}
	var delays []time.Duration
	manager.retryWait = func(_ context.Context, delay time.Duration) error { delays = append(delays, delay); return nil }
	for index := 0; index < 3; index++ {
		if err := manager.retryDelay(context.Background(), index); err != nil {
			t.Fatal(err)
		}
	}
	if !reflect.DeepEqual(delays, []time.Duration{time.Second, 3 * time.Second, 7 * time.Second}) {
		t.Fatalf("retry delays = %v", delays)
	}
}
