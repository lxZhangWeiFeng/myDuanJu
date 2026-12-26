package core

import (
	"context"
	"encoding/json"
	"testing"
	"time"
)

type seekPreviewHost struct {
	Host
	requests   []HTTPRequest
	background bool
}

func (host *seekPreviewHost) Fetch(ctx context.Context, request HTTPRequest) (HTTPResponse, error) {
	host.requests = append(host.requests, request)
	host.background = ctx.Value(BackgroundCatalogKey{}) == true
	return HTTPResponse{Status: 200, Body: []byte{255, 216, 255, 217}}, nil
}

func TestSeekPreviewAllowedSourceOnly(t *testing.T) {
	const source = "seekpreviewtest"
	host := &seekPreviewHost{}
	module := &jsModule{manifest: ModuleManifest{ID: source, Hosts: []string{"images.example"}}}
	Register(SourceDescriptor{ID: source, Name: "预览测试"}, func(Host) Provider { return module.provider(host) })
	t.Cleanup(func() { Unregister(source) })
	choice := nativePlaybackChoice{source: source, created: time.Now(), media: []ProviderMedia{{Preview: []byte(`{"url":"https://other.example/p.jpg","columns":2,"rows":1}`)}}}
	engine := &nativeEngine{downloader: &Downloader{}, playbacks: map[string]nativePlaybackChoice{"session": choice}}
	input := nativeInput{PlaybackSession: "session"}
	if _, err := engine.nativeSeekPreview(t.Context(), input); err == nil || len(host.requests) != 0 {
		t.Fatal("未声明的图片域名不应发送请求")
	}
	choice.media[0].Preview = []byte(`{"url":"https://images.example/p.jpg","columns":2,"rows":1}`)
	private := context.WithValue(t.Context(), nativeIncognitoKey{}, "all")
	if _, err := engine.nativeSeekPreview(private, input); err == nil || len(host.requests) != 0 {
		t.Fatal("无痕模式不应请求预览图")
	}
	engine.downloader.incognito.Store("all")
	if _, err := engine.nativeSeekPreview(t.Context(), input); err == nil || len(host.requests) != 0 {
		t.Fatal("已切换到无痕模式时应忽略较早的预览请求")
	}
	engine.downloader.incognito.Store("off")
	result, err := engine.nativeSeekPreview(t.Context(), input)
	if err != nil || result["columns"] != 2 || len(host.requests) != 1 {
		t.Fatalf("预览请求结果异常 %v %v", result, err)
	}
	request := host.requests[0]
	if !host.background || !request.PublicNetworkOnly || !request.NoRedirect || request.Limit != 128<<10 {
		t.Fatalf("请求缺少资源限制 %+v", request)
	}
}

func TestSeekPreviewMetadata(t *testing.T) {
	var media jsMedia
	if err := json.Unmarshal([]byte(`{"url":"https://media.example/1.mp4","preview":{"url":"https://images.example/thumb.jpg","columns":8,"rows":8,"intervalMs":1500},"variants":[{"url":"https://media.example/2.mp4"}]}`), &media); err != nil {
		t.Fatal(err)
	}
	choice := nativePlaybackChoices(media.providerMedia(), 0)
	if len(choice.media) != 2 {
		t.Fatal("缺少主线路或备用线路")
	}
	for _, option := range choice.media {
		preview, ok := parseSeekPreview(option.Preview)
		if !ok || preview.Columns != 8 || preview.Rows != 8 || preview.IntervalMS != 1500 {
			t.Fatalf("预览信息异常 %+v", preview)
		}
	}
	for _, raw := range []string{
		`{"url":"http://images.example/thumb.jpg","columns":8,"rows":8}`,
		`{"url":"https://images.example/thumb.jpg","columns":16,"rows":16}`,
		`{"url":"https://images.example/thumb.jpg","columns":0,"rows":4}`,
		`{"url":"https://images.example/thumb.jpg","columns":8,"rows":8,"intervalMs":-1}`,
		`null`,
	} {
		if _, ok := parseSeekPreview([]byte(raw)); ok {
			t.Fatalf("接受了无效的预览信息 %s", raw)
		}
		invalid := nativePlaybackChoices(ProviderMedia{URL: media.URL, Preview: []byte(raw)}, 0)
		if len(invalid.media) != 1 || len(invalid.media[0].Preview) != 0 {
			t.Fatal("无效分镜不应影响播放，也不应标记为可用")
		}
	}
}

func TestSeekPreviewUnknownSession(t *testing.T) {
	engine := &nativeEngine{}
	if _, err := engine.nativeSeekPreview(t.Context(), nativeInput{PlaybackSession: "unknown"}); err == nil {
		t.Fatal("应拒绝失效的播放会话")
	}
}

func TestSeekPreviewStaleRequestsKeepIncognito(t *testing.T) {
	engine := &nativeEngine{downloader: &Downloader{}}
	engine.downloader.incognito.Store("all")
	previous := nativeState.engine
	nativeState.engine = engine
	t.Cleanup(func() { nativeState.engine = previous })
	input := nativeInput{Action: "seekPreview", PlaybackSession: "expired", Session: "owner:seekPreview:expired", Sequence: 1, Incognito: "off"}
	if _, err := nativeDispatch(input); err == nil || engine.downloader.incognitoMode() != "all" {
		t.Fatal("迟到的预览请求不应关闭无痕模式")
	}
	input.Action = "cancelRead"
	if _, err := nativeDispatch(input); err != nil || engine.downloader.incognitoMode() != "all" {
		t.Fatal("取消预览请求不应关闭无痕模式")
	}
}
