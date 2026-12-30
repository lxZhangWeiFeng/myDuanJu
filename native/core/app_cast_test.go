package core

import (
	"context"
	"encoding/json"
	"encoding/xml"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"golang.org/x/text/encoding/simplifiedchinese"
)

const castTestDescription = `<?xml version="1.0"?>
<root xmlns="urn:schemas-upnp-org:device-1-0">
  <device>
    <friendlyName>客厅电视</friendlyName>
    <deviceList>
      <device>
        <serviceList>
          <service>
            <serviceType>urn:schemas-upnp-org:service:RenderingControl:1</serviceType>
            <controlURL>/rendering</controlURL>
          </service>
          <service>
            <serviceType>urn:schemas-upnp-org:service:AVTransport:1</serviceType>
            <controlURL>/transport</controlURL>
          </service>
        </serviceList>
      </device>
    </deviceList>
  </device>
</root>`

func castTestRenderer(t *testing.T, calls *[]string) *httptest.Server {
	var callsMu sync.Mutex
	return httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		if request.URL.Path == "/description.xml" {
			_, _ = io.WriteString(writer, castTestDescription)
			return
		}
		if request.URL.Path != "/transport" && request.URL.Path != "/rendering" {
			t.Errorf("控制请求发到了 %s", request.URL.Path)
		}
		body, _ := io.ReadAll(request.Body)
		action := strings.Trim(request.Header.Get("SOAPACTION"), `"`)
		callsMu.Lock()
		*calls = append(*calls, action+"\n"+string(body))
		callsMu.Unlock()
		switch {
		case strings.HasSuffix(action, "#GetVolume"):
			_, _ = io.WriteString(writer, `<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/"><s:Body><u:GetVolumeResponse xmlns:u="urn:schemas-upnp-org:service:RenderingControl:1"><CurrentVolume>42</CurrentVolume></u:GetVolumeResponse></s:Body></s:Envelope>`)
		case strings.HasSuffix(action, "#GetMute"):
			_, _ = io.WriteString(writer, `<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/"><s:Body><u:GetMuteResponse xmlns:u="urn:schemas-upnp-org:service:RenderingControl:1"><CurrentMute>1</CurrentMute></u:GetMuteResponse></s:Body></s:Envelope>`)
		case strings.HasSuffix(action, "#GetTransportInfo"):
			_, _ = io.WriteString(writer, `<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/"><s:Body><u:GetTransportInfoResponse xmlns:u="urn:schemas-upnp-org:service:AVTransport:1"><CurrentTransportState>PAUSED_PLAYBACK</CurrentTransportState></u:GetTransportInfoResponse></s:Body></s:Envelope>`)
		case strings.HasSuffix(action, "#GetPositionInfo"):
			_, _ = io.WriteString(writer, `<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/"><s:Body><u:GetPositionInfoResponse xmlns:u="urn:schemas-upnp-org:service:AVTransport:1"><TrackDuration>0:02:05</TrackDuration><RelTime>00:01:03.500</RelTime></u:GetPositionInfoResponse></s:Body></s:Envelope>`)
		case strings.HasSuffix(action, "#Pause"):
			writer.WriteHeader(http.StatusInternalServerError)
			_, _ = io.WriteString(writer, `<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/"><s:Body><s:Fault><detail><UPnPError xmlns="urn:schemas-upnp-org:control-1-0"><errorCode>701</errorCode><errorDescription>Transition not available</errorDescription></UPnPError></detail></s:Fault></s:Body></s:Envelope>`)
		default:
			_, _ = io.WriteString(writer, `<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/"><s:Body/></s:Envelope>`)
		}
	}))
}

func TestCastControlsRenderer(t *testing.T) {
	var calls []string
	renderer := castTestRenderer(t, &calls)
	defer renderer.Close()
	ctx := context.Background()
	device, err := castDescribe(ctx, renderer.URL+"/description.xml")
	if err != nil {
		t.Fatal(err)
	}
	if device.Name != "客厅电视" || device.control != renderer.URL+"/transport" || !device.HasVolume || device.renderingControl != renderer.URL+"/rendering" {
		t.Fatalf("设备描述解析成了 %+v", device)
	}
	engine := &nativeEngine{}
	engine.cast.device, engine.cast.active = device, true
	status, err := engine.nativeCast(ctx, nativeInput{Command: "status"})
	if err != nil {
		t.Fatal(err)
	}
	values := status.(map[string]any)
	if values["state"] != "paused" || values["positionMs"] != int64(63500) || values["durationMs"] != int64(125000) || values["canVolume"] != true || values["volume"] != 42 || values["volumeKnown"] != true || values["muted"] != true || values["mutedKnown"] != true {
		t.Fatalf("状态解析成了 %v", values)
	}
	if _, err := engine.nativeCast(ctx, nativeInput{Command: "volume", Volume: 67}); err != nil {
		t.Fatal(err)
	}
	if _, err := engine.nativeCast(ctx, nativeInput{Command: "mute", Muted: false}); err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(calls[len(calls)-2], "#SetVolume") || !strings.Contains(calls[len(calls)-2], "<DesiredVolume>67</DesiredVolume>") || !strings.Contains(calls[len(calls)-1], "<DesiredMute>0</DesiredMute>") {
		t.Fatalf("音量控制请求不正确：%v", calls[len(calls)-2:])
	}
	if _, err := engine.nativeCast(ctx, nativeInput{Command: "seek", StartMS: 3725000}); err != nil {
		t.Fatal(err)
	}
	seek := calls[len(calls)-1]
	if !strings.Contains(seek, "#Seek") || !strings.Contains(seek, "<Unit>REL_TIME</Unit><Target>01:02:05</Target>") {
		t.Fatalf("拖动进度发出的请求是 %s", seek)
	}
	if _, err := engine.nativeCast(ctx, nativeInput{Command: "pause"}); err == nil || !strings.Contains(err.Error(), "701") {
		t.Fatalf("设备拒绝暂停时返回了 %v", err)
	}
	if _, err := engine.nativeCast(ctx, nativeInput{Command: "stop"}); err != nil {
		t.Fatal(err)
	}
	if engine.cast.active {
		t.Fatal("停止后仍标记为投屏中")
	}
	if _, err := engine.nativeCast(ctx, nativeInput{Command: "status"}); err == nil {
		t.Fatal("停止后还能查询状态")
	}
}

func TestCastStatusToleratesRenderingFailures(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		if request.URL.Path == "/description.xml" {
			_, _ = io.WriteString(writer, castTestDescription)
			return
		}
		switch request.URL.Path {
		case "/transport":
			if strings.HasSuffix(request.Header.Get("SOAPACTION"), "#GetTransportInfo\"") {
				_, _ = io.WriteString(writer, `<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/"><s:Body><u:GetTransportInfoResponse xmlns:u="urn:schemas-upnp-org:service:AVTransport:1"><CurrentTransportState>PLAYING</CurrentTransportState></u:GetTransportInfoResponse></s:Body></s:Envelope>`)
			} else {
				_, _ = io.WriteString(writer, `<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/"><s:Body><u:GetPositionInfoResponse xmlns:u="urn:schemas-upnp-org:service:AVTransport:1"><TrackDuration>0:01:00</TrackDuration><RelTime>0:00:03</RelTime></u:GetPositionInfoResponse></s:Body></s:Envelope>`)
			}
		case "/rendering":
			writer.WriteHeader(http.StatusInternalServerError)
			_, _ = io.WriteString(writer, `<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/"><s:Body><s:Fault><detail><UPnPError xmlns="urn:schemas-upnp-org:control-1-0"><errorCode>701</errorCode><errorDescription>Unsupported</errorDescription></UPnPError></detail></s:Fault></s:Body></s:Envelope>`)
		}
	}))
	defer server.Close()
	device, err := castDescribe(context.Background(), server.URL+"/description.xml")
	if err != nil {
		t.Fatal(err)
	}
	engine := &nativeEngine{}
	status, err := engine.castStatus(context.Background(), device)
	if err != nil {
		t.Fatal(err)
	}
	if status["state"] != "playing" || status["positionMs"] != int64(3000) || status["canVolume"] != true || status["volume"] != 0 || status["volumeKnown"] != false || status["muted"] != false || status["mutedKnown"] != false {
		t.Fatalf("RenderingControl 失败时状态不完整：%v", status)
	}
}

func TestCastDiscoverStartPollCanCancel(t *testing.T) {
	engine := &nativeEngine{}
	engine.castDiscoverStart(context.Background())
	engine.cast.mu.Lock()
	searching := engine.cast.searching
	cancel := engine.cast.discoverCancel
	engine.cast.mu.Unlock()
	if !searching || cancel == nil {
		t.Fatal("discoverStart 没有启动异步搜索")
	}
	cancel()
	deadline := time.Now().Add(time.Second)
	for time.Now().Before(deadline) {
		if !engine.castDiscoverPoll()["searching"].(bool) {
			return
		}
		time.Sleep(10 * time.Millisecond)
	}
	t.Fatal("discoverStart 取消后仍在搜索")
}

func TestCastDiscoveryPollSortsAndDeduplicatesDevices(t *testing.T) {
	engine := &nativeEngine{}
	engine.castRemember(castDevice{ID: "z", Name: "Living room"})
	engine.castRemember(castDevice{ID: "a", Name: "Bedroom"})
	engine.castRemember(castDevice{ID: "a", Name: "Bedroom (updated)"})
	result := engine.castDiscoverPoll()
	items := result["items"].([]castDevice)
	if result["searching"] != false || len(items) != 2 || items[0].ID != "a" || items[1].ID != "z" {
		t.Fatalf("发现列表没有排序去重：%v", result)
	}
}

func TestCastMetadataEscapesAddress(t *testing.T) {
	metadata := castMetadata("剧 <1> & 2", "http://192.168.1.2:8000/a/b.m3u8?x=1&y=2", "application/vnd.apple.mpegurl")
	if !strings.Contains(metadata, "剧 &lt;1&gt; &amp; 2") || !strings.Contains(metadata, "?x=1&amp;y=2</res>") || !strings.Contains(metadata, "object.item.videoItem") {
		t.Fatalf("元数据是 %s", metadata)
	}
	for address, mime := range map[string]string{
		"http://192.168.1.2/track.m4a":  "audio/mp4",
		"http://192.168.1.2/track.mp3":  "audio/mpeg",
		"http://192.168.1.2/track.aac":  "audio/aac",
		"http://192.168.1.2/track.flac": "audio/flac",
		"http://192.168.1.2/track.ogg":  "audio/ogg",
	} {
		value := castMetadata("音频", address, "")
		if !strings.Contains(value, "object.item.audioItem.musicTrack") || !strings.Contains(value, mime) {
			t.Fatalf("音频元数据 %s = %s", address, value)
		}
	}
	defaultVideo := castMetadata("视频", "http://192.168.1.2/track.unknown", "video/webm")
	if !strings.Contains(defaultVideo, "protocolInfo=\"http-get:*:video/mp4:*") || !strings.Contains(defaultVideo, "object.item.videoItem") {
		t.Fatalf("未知媒体类型没有回退到 MP4：%s", defaultVideo)
	}
}

func TestCastManualDeviceAndAddressValidation(t *testing.T) {
	renderer := castTestRenderer(t, new([]string))
	defer renderer.Close()
	engine := &nativeEngine{cast: nativeCast{devices: map[string]castDevice{}}}
	device, err := engine.castAddDevice(context.Background(), renderer.URL+"/description.xml")
	if err != nil || device.Name != "客厅电视" {
		t.Fatalf("手动添加设备失败：%v %+v", err, device)
	}
	if len(engine.cast.devices) != 1 {
		t.Fatalf("手动设备没有写入缓存：%v", engine.cast.devices)
	}
	for _, address := range []string{"ftp://192.168.1.2/description.xml", "http://8.8.8.8/description.xml", "192.168.1.2:bad"} {
		if _, err := castManualCandidates(address); err == nil {
			t.Fatalf("非法设备地址被接受：%s", address)
		}
	}
}

func TestCastStreamServesLanAddresses(t *testing.T) {
	stream, err := newNativeStreamServer(&Downloader{})
	if err != nil {
		t.Fatal(err)
	}
	defer stream.server.Close()
	stream.lanListen = "127.0.0.1:0"
	origin, err := stream.lanOrigin("127.0.0.1:9")
	if err != nil {
		t.Fatal(err)
	}
	defer stream.lanClose()
	if origin == stream.address {
		t.Fatal("局域网服务和本机播放服务用了同一个地址")
	}
	local, token := stream.nativeOpen("", ProviderMedia{URL: "https://media.example/video/index.m3u8", Playlist: "#EXTM3U\n#EXTINF:4,\nsegment-1.ts\n#EXT-X-ENDLIST"})
	defer stream.nativeRelease(token)
	for address, prefix := range map[string]string{local: stream.address, origin + strings.TrimPrefix(local, stream.address): origin} {
		response, err := http.Get(address)
		if err != nil {
			t.Fatal(err)
		}
		body, _ := io.ReadAll(response.Body)
		_ = response.Body.Close()
		lines := strings.Split(string(body), "\n")
		if response.StatusCode != http.StatusOK || !strings.HasPrefix(lines[2], prefix+"/"+token+"/") {
			t.Fatalf("从 %s 取到的播放列表是 %d %s", address, response.StatusCode, body)
		}
	}
}

func TestCastLocalFileServesRangeAndProtectedSession(t *testing.T) {
	stream, err := newNativeStreamServer(&Downloader{})
	if err != nil {
		t.Fatal(err)
	}
	defer stream.server.Close()

	file := filepath.Join(t.TempDir(), "Episode.MP4")
	if err := os.WriteFile(file, []byte("abcdefgh"), 0600); err != nil {
		t.Fatal(err)
	}
	local, token := stream.nativeOpenLocalFile("hongguo", file)
	request, err := http.NewRequest(http.MethodGet, local, nil)
	if err != nil {
		t.Fatal(err)
	}
	request.Header.Set("Range", "bytes=2-5")
	response, err := http.DefaultClient.Do(request)
	if err != nil {
		t.Fatal(err)
	}
	body, _ := io.ReadAll(response.Body)
	_ = response.Body.Close()
	if response.StatusCode != http.StatusPartialContent || string(body) != "cdef" {
		t.Fatalf("本地投屏 Range 响应是 %d %q", response.StatusCode, body)
	}

	stream.mu.Lock()
	session := stream.sessions[token]
	if session != nil {
		session.lastUsed = time.Now().Add(-11 * time.Minute)
	}
	stream.mu.Unlock()
	if session == nil {
		t.Fatal("本地投屏没有创建流会话")
	}
	_, otherToken := stream.nativeOpen("online", ProviderMedia{URL: "https://media.example/other.mp4"})
	defer stream.nativeRelease(otherToken)
	stream.mu.Lock()
	_, found := stream.sessions[token]
	stream.mu.Unlock()
	if !found {
		t.Fatal("受保护的本地投屏会话被空闲驱逐")
	}

	stream.nativeRelease(token)
	select {
	case <-session.ctx.Done():
	default:
		t.Fatal("nativeRelease 没有取消本地投屏会话")
	}
	stream.mu.Lock()
	_, found = stream.sessions[token]
	stream.mu.Unlock()
	if found {
		t.Fatal("nativeRelease 后本地投屏会话仍然存在")
	}
}

func TestCastLocationToleratesLooseResponses(t *testing.T) {
	for packet, want := range map[string]string{
		"HTTP/1.1 200 OK\r\nST: upnp:rootdevice\r\nLOCATION: http://192.168.1.5:49152/description.xml\r\n\r\n": "http://192.168.1.5:49152/description.xml",
		"HTTP/1.1 200 OK\r\nlocation:http://192.168.1.6:1234/dmr.xml":                                          "http://192.168.1.6:1234/dmr.xml",
		"HTTP/1.1 200 OK\nLocation: http://192.168.1.7/desc.xml\n":                                             "http://192.168.1.7/desc.xml",
		"HTTP/1.1 200 OK\r\nLOCATION: rtsp://192.168.1.8/\r\n\r\n":                                             "",
	} {
		if got := castLocation([]byte(packet)); got != want {
			t.Errorf("%q 解析出 %q，应为 %q", packet, got, want)
		}
	}
}

func TestCastDescribeReadsGBKDescription(t *testing.T) {
	description := strings.Replace(castTestDescription, `<?xml version="1.0"?>`, `<?xml version="1.0" encoding="GBK"?>`, 1)
	encoded, err := simplifiedchinese.GBK.NewEncoder().String(description)
	if err != nil {
		t.Fatal(err)
	}
	server := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		_, _ = io.WriteString(writer, encoded)
	}))
	defer server.Close()
	device, err := castDescribe(context.Background(), server.URL+"/description.xml")
	if err != nil {
		t.Fatal(err)
	}
	if device.Name != "客厅电视" || device.control != server.URL+"/transport" {
		t.Fatalf("设备描述解析成了 %+v", device)
	}
}

type castDelayedProvider struct {
	started chan struct{}
	release chan struct{}
	once    sync.Once
}

func (provider *castDelayedProvider) Descriptor() SourceDescriptor {
	return SourceDescriptor{ID: "casttest", Name: "test"}
}

func (provider *castDelayedProvider) Categories(context.Context, bool) ([]Category, error) {
	return nil, nil
}

func (provider *castDelayedProvider) CatalogPage(context.Context, int, string) ([]Drama, bool, error) {
	return nil, false, nil
}

func (provider *castDelayedProvider) Detail(context.Context, string) (Drama, []Chapter, error) {
	return Drama{}, nil, nil
}

func (provider *castDelayedProvider) ResolveMedia(ctx context.Context, task Task) (ProviderMedia, error) {
	if task.Index == 1 {
		provider.once.Do(func() { close(provider.started) })
		select {
		case <-provider.release:
		case <-ctx.Done():
			return ProviderMedia{}, ctx.Err()
		}
	}
	return ProviderMedia{URL: "https://media.example/video-" + strings.Repeat("1", max(1, task.Index)) + ".mp4"}, nil
}

func TestCastManualCustomPortAndFastFailure(t *testing.T) {
	renderer := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		if request.URL.Path == "/desc.xml" {
			_, _ = io.WriteString(writer, castTestDescription)
			return
		}
		writer.WriteHeader(http.StatusNotFound)
	}))
	defer renderer.Close()
	address := strings.TrimPrefix(renderer.URL, "http://")
	candidates, err := castManualCandidates(address)
	if err != nil {
		t.Fatal(err)
	}
	if len(candidates) != 6 {
		t.Fatalf("custom port candidates = %v", candidates)
	}
	_, port, err := net.SplitHostPort(address)
	if err != nil {
		t.Fatal(err)
	}
	for _, candidate := range candidates {
		if !strings.Contains(candidate, ":"+port+"/") {
			t.Fatalf("candidate does not use requested port: %s", candidate)
		}
	}
	engine := &nativeEngine{cast: nativeCast{devices: map[string]castDevice{}}}
	device, err := engine.castAddDevice(context.Background(), address)
	if err != nil || device.Name != "客厅电视" {
		t.Fatalf("custom port discovery failed: %v %+v", err, device)
	}

	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	closedAddress := listener.Addr().String()
	_ = listener.Close()
	started := time.Now()
	if _, err := engine.castAddDevice(context.Background(), closedAddress); err == nil {
		t.Fatal("closed custom port unexpectedly discovered a device")
	}
	if elapsed := time.Since(started); elapsed >= 2*time.Second {
		t.Fatalf("failed probes took %s", elapsed)
	}
}

func TestCastDiscoveryIgnoresStaleVersionWrites(t *testing.T) {
	engine := &nativeEngine{}
	engine.cast.mu.Lock()
	engine.cast.discoverVersion = 2
	engine.cast.devices = map[string]castDevice{}
	engine.cast.mu.Unlock()
	engine.castRememberIfCurrent(1, castDevice{ID: "stale", Name: "stale"})
	engine.castRememberIfCurrent(2, castDevice{ID: "current", Name: "current"})
	items := engine.castDiscoverPoll()["items"].([]castDevice)
	if len(items) != 1 || items[0].ID != "current" {
		t.Fatalf("discover items = %+v", items)
	}
}

func TestCastPlayConcurrentDoesNotLeakOldToken(t *testing.T) {
	var callsMu sync.Mutex
	var calls []string
	renderer := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		if request.URL.Path == "/description.xml" {
			_, _ = io.WriteString(writer, castTestDescription)
			return
		}
		callsMu.Lock()
		calls = append(calls, strings.Trim(request.Header.Get("SOAPACTION"), `"`))
		callsMu.Unlock()
		_, _ = io.WriteString(writer, `<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/"><s:Body/></s:Envelope>`)
	}))
	defer renderer.Close()

	device, err := castDescribe(context.Background(), renderer.URL+"/description.xml")
	if err != nil {
		t.Fatal(err)
	}
	provider := &castDelayedProvider{
		started: make(chan struct{}),
		release: make(chan struct{}),
	}
	Replace(provider.Descriptor(), func(Host) Provider { return provider })
	t.Cleanup(func() { Unregister("casttest") })
	engine := &nativeEngine{
		downloader: &Downloader{
			providers: map[string]Provider{"casttest": provider},
		},
		cast: nativeCast{
			devices: map[string]castDevice{device.ID: device},
		},
	}
	stream, err := engine.streamServer()
	if err != nil {
		t.Fatal(err)
	}
	defer stream.server.Close()
	defer stream.lanClose()
	stream.lanListen = "127.0.0.1:0"

	drama := LibraryDrama{ID: "casttest:1", Source: "casttest", Title: "并发投屏"}
	if _, err := engine.castPlay(context.Background(), nativeInput{
		Device:  device.ID,
		Drama:   drama,
		Chapter: Chapter{ID: "c0", Source: "casttest"},
		Index:   0,
	}); err != nil {
		t.Fatal(err)
	}
	engine.cast.mu.Lock()
	initialToken := engine.cast.token
	engine.cast.mu.Unlock()

	staleDone := make(chan error, 1)
	go func() {
		_, playErr := engine.castPlay(context.Background(), nativeInput{
			Device:  device.ID,
			Drama:   drama,
			Chapter: Chapter{ID: "c1", Source: "casttest"},
			Index:   1,
		})
		staleDone <- playErr
	}()
	<-provider.started

	if _, err := engine.castPlay(context.Background(), nativeInput{
		Device:  device.ID,
		Drama:   drama,
		Chapter: Chapter{ID: "c2", Source: "casttest"},
		Index:   2,
	}); err != nil {
		t.Fatal(err)
	}
	close(provider.release)
	if staleErr := <-staleDone; staleErr == nil {
		t.Fatal("stale castPlay unexpectedly succeeded")
	}

	engine.cast.mu.Lock()
	active := engine.cast.active
	currentToken := engine.cast.token
	engine.cast.mu.Unlock()
	if !active || currentToken == "" || currentToken == initialToken {
		t.Fatalf("unexpected active cast state: active=%v token=%q initial=%q", active, currentToken, initialToken)
	}
	stream.mu.Lock()
	sessionCount := len(stream.sessions)
	_, hasCurrent := stream.sessions[currentToken]
	stream.mu.Unlock()
	if sessionCount != 1 || !hasCurrent {
		t.Fatalf("stream sessions leaked: count=%d hasCurrent=%v", sessionCount, hasCurrent)
	}
}

type castMediaProvider struct {
	castDelayedProvider
	media ProviderMedia
}

func (provider *castMediaProvider) ResolveMedia(context.Context, Task) (ProviderMedia, error) {
	return provider.media, nil
}

func castPlaybackTestEngine(t *testing.T, device castDevice, media ProviderMedia) *nativeEngine {
	t.Helper()
	return castPlaybackTestEngineWithProvider(t, device, &castMediaProvider{media: media})
}

func castPlaybackTestEngineWithProvider(t *testing.T, device castDevice, provider Provider) *nativeEngine {
	t.Helper()
	Replace(provider.Descriptor(), func(Host) Provider { return provider })
	t.Cleanup(func() { Unregister("casttest") })
	engine := &nativeEngine{
		downloader: &Downloader{providers: map[string]Provider{"casttest": provider}},
		cast:       nativeCast{devices: map[string]castDevice{device.ID: device}},
	}
	stream, err := engine.streamServer()
	if err != nil {
		t.Fatal(err)
	}
	stream.lanListen = "127.0.0.1:0"
	t.Cleanup(func() {
		engine.castRelease()
		_ = stream.server.Close()
		stream.lanClose()
	})
	return engine
}

func castPlaybackTestInput(device castDevice) nativeInput {
	return nativeInput{
		Device:  device.ID,
		Drama:   LibraryDrama{ID: "casttest:1", Source: "casttest", Title: "投屏测试"},
		Chapter: Chapter{ID: "c1", Source: "casttest"},
		Index:   1,
	}
}

func castStopTestSession(t *testing.T, engine *nativeEngine, device castDevice) (string, string) {
	t.Helper()
	local, token := engine.stream.nativeOpen("casttest", ProviderMedia{
		URL:      "https://media.example/index.m3u8",
		Playlist: "#EXTM3U\n#EXT-X-ENDLIST\n",
	}, true)
	origin, err := engine.stream.lanOrigin(strings.Split(strings.TrimPrefix(device.control, "http://"), "/")[0])
	if err != nil {
		t.Fatal(err)
	}
	engine.cast.mu.Lock()
	engine.cast.device, engine.cast.token, engine.cast.active = device, token, true
	engine.cast.mu.Unlock()
	return origin + strings.TrimPrefix(local, engine.stream.address), token
}

func castAssertStoppedSession(t *testing.T, engine *nativeEngine, token string) {
	t.Helper()
	engine.cast.mu.Lock()
	active, currentToken := engine.cast.active, engine.cast.token
	engine.cast.mu.Unlock()
	engine.stream.mu.Lock()
	_, found := engine.stream.sessions[token]
	lan := engine.stream.lan
	engine.stream.mu.Unlock()
	if active || currentToken != "" || found || lan != nil {
		t.Fatalf("stop leaked its stream: active=%v token=%q session=%v lan=%v", active, currentToken, found, lan != nil)
	}
}

func TestCastStopKeepsStreamUntilRendererResponds(t *testing.T) {
	for _, status := range []int{http.StatusOK, http.StatusInternalServerError} {
		t.Run(fmt.Sprint(status), func(t *testing.T) {
			started := make(chan struct{}, 1)
			release := make(chan struct{})
			var once sync.Once
			unblock := func() { once.Do(func() { close(release) }) }
			renderer := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
				if !strings.HasSuffix(request.Header.Get("SOAPACTION"), "#Stop\"") {
					t.Errorf("unexpected stop action: %s", request.Header.Get("SOAPACTION"))
				}
				_, _ = io.Copy(io.Discard, request.Body)
				started <- struct{}{}
				select {
				case <-release:
					writer.WriteHeader(status)
					_, _ = io.WriteString(writer, `<root/>`)
				case <-request.Context().Done():
				}
			}))
			defer func() {
				unblock()
				renderer.Close()
			}()
			device := castDevice{ID: renderer.URL, Name: "renderer", control: renderer.URL, service: "transport"}
			engine := castPlaybackTestEngine(t, device, ProviderMedia{})
			address, token := castStopTestSession(t, engine, device)
			resumeCtx, cancelResume := context.WithCancel(context.Background())
			defer cancelResume()
			engine.cast.mu.Lock()
			version := engine.cast.playVersion
			engine.cast.resumeCancel = cancelResume
			engine.cast.mu.Unlock()
			done := make(chan error, 1)
			go func() {
				_, err := engine.nativeCast(context.Background(), nativeInput{Command: "stop"})
				done <- err
			}()
			select {
			case <-started:
			case <-time.After(time.Second):
				t.Fatal("renderer did not receive Stop")
			}
			select {
			case <-resumeCtx.Done():
			default:
				t.Fatal("resume was not canceled before Stop")
			}
			engine.cast.mu.Lock()
			invalidated := engine.cast.playVersion > version && engine.cast.resumeCancel == nil
			retained := engine.cast.active && engine.cast.token == token
			engine.cast.mu.Unlock()
			if !invalidated || !retained {
				t.Fatal("Stop did not invalidate playback while retaining its stream")
			}
			client := &http.Client{Timeout: time.Second}
			response, err := client.Get(address)
			if err != nil {
				t.Fatalf("stream closed before the renderer responded: %v", err)
			}
			body, _ := io.ReadAll(response.Body)
			_ = response.Body.Close()
			if response.StatusCode != http.StatusOK || !strings.Contains(string(body), "#EXTM3U") {
				t.Fatalf("stream unavailable during Stop: %d %q", response.StatusCode, body)
			}
			unblock()
			select {
			case err := <-done:
				if (err == nil) != (status == http.StatusOK) {
					t.Fatalf("Stop error for HTTP %d = %v", status, err)
				}
			case <-time.After(time.Second):
				t.Fatal("Stop did not finish after the renderer responded")
			}
			castAssertStoppedSession(t, engine, token)
		})
	}
}

func TestCastStopTimeoutReleasesStream(t *testing.T) {
	for _, item := range []struct {
		name    string
		timeout time.Duration
		minimum time.Duration
		maximum time.Duration
	}{
		{name: "renderer", timeout: 5 * time.Second, minimum: 1500 * time.Millisecond, maximum: 3 * time.Second},
		{name: "parent", timeout: 200 * time.Millisecond, maximum: time.Second},
	} {
		t.Run(item.name, func(t *testing.T) {
			var calls atomic.Int32
			renderer := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
				calls.Add(1)
				_, _ = io.Copy(io.Discard, request.Body)
				<-request.Context().Done()
			}))
			defer renderer.Close()
			device := castDevice{ID: renderer.URL, Name: "renderer", control: renderer.URL, service: "transport"}
			engine := castPlaybackTestEngine(t, device, ProviderMedia{})
			_, token := castStopTestSession(t, engine, device)
			ctx, cancel := context.WithTimeout(context.Background(), item.timeout)
			defer cancel()
			started := time.Now()
			_, err := engine.nativeCast(ctx, nativeInput{Command: "stop"})
			if elapsed := time.Since(started); err == nil || calls.Load() != 1 || elapsed < item.minimum || elapsed >= item.maximum {
				t.Fatalf("Stop timeout did not respect its deadline: elapsed=%s calls=%d err=%v", elapsed, calls.Load(), err)
			}
			castAssertStoppedSession(t, engine, token)
		})
	}
}

func TestCastPendingPlayStopAndPreviousTokenRelease(t *testing.T) {
	for _, operation := range []string{"stop", "releasePreviousToken"} {
		t.Run(operation, func(t *testing.T) {
			renderer := castTestRenderer(t, new([]string))
			defer renderer.Close()
			device, err := castDescribe(context.Background(), renderer.URL+"/description.xml")
			if err != nil {
				t.Fatal(err)
			}
			provider := &castDelayedProvider{started: make(chan struct{}), release: make(chan struct{})}
			engine := castPlaybackTestEngineWithProvider(t, device, provider)
			input := castPlaybackTestInput(device)
			input.Index = 0
			if _, err := engine.castPlay(context.Background(), input); err != nil {
				t.Fatal(err)
			}
			engine.cast.mu.Lock()
			previousToken := engine.cast.token
			engine.cast.mu.Unlock()
			input.Index = 1
			done := make(chan error, 1)
			go func() {
				_, err := engine.castPlay(context.Background(), input)
				done <- err
			}()
			<-provider.started
			if operation == "stop" {
				if _, err := engine.nativeCast(context.Background(), nativeInput{Command: "stop"}); err != nil {
					t.Fatal(err)
				}
			} else {
				engine.castReleaseToken(previousToken)
			}
			close(provider.release)
			err = <-done
			if operation == "stop" {
				if err == nil || engine.cast.active {
					t.Fatal("stopped pending playback became active again")
				}
			} else if err != nil || !engine.cast.active {
				t.Fatalf("releasing the previous token invalidated a newer playback: %v", err)
			}
		})
	}
}

func TestCastDiscoverStopCancelsAndRejectsLateDevices(t *testing.T) {
	engine := &nativeEngine{}
	engine.castDiscoverStart(context.Background())
	defer engine.castDiscoverStop()
	canceled := make(chan struct{})
	engine.cast.mu.Lock()
	version := engine.cast.discoverVersion
	cancel := engine.cast.discoverCancel
	engine.cast.discoverCancel = func() {
		cancel()
		close(canceled)
	}
	engine.cast.mu.Unlock()
	if _, err := engine.nativeCast(context.Background(), nativeInput{Command: "discoverStop"}); err != nil {
		t.Fatal(err)
	}
	select {
	case <-canceled:
	default:
		t.Fatal("discoverStop did not cancel the discovery context")
	}
	engine.cast.mu.Lock()
	stopped := engine.cast.discoverVersion == version+1 && !engine.cast.searching && engine.cast.discoverCancel == nil
	engine.cast.mu.Unlock()
	if !stopped {
		t.Fatal("discoverStop did not invalidate and finish discovery")
	}
	engine.castRememberIfCurrent(version, castDevice{ID: "late", Name: "late"})
	if len(engine.castDiscoverPoll()["items"].([]castDevice)) != 0 {
		t.Fatal("canceled discovery accepted a late device")
	}
}

func TestCastPlayPrefersRouteIndexAndFallsBack(t *testing.T) {
	renderer := castTestRenderer(t, new([]string))
	defer renderer.Close()
	device, err := castDescribe(context.Background(), renderer.URL+"/description.xml")
	if err != nil {
		t.Fatal(err)
	}
	engine := castPlaybackTestEngine(t, device, ProviderMedia{
		URL: "https://media.example/first.mp4", Quality: 720,
		Variants: []ProviderMedia{
			{URL: "file:///invalid.mp4", Quality: 1080},
			{URL: "https://media.example/second.mp4", Quality: 720},
			{URL: "https://media.example/low.mp4", Quality: 480},
		},
	})
	for _, route := range []int{1, -1, 20, 0} {
		input := castPlaybackTestInput(device)
		if err := json.Unmarshal([]byte(fmt.Sprintf(`{"quality":720,"routeIndex":%d}`, route)), &input); err != nil {
			t.Fatal(err)
		}
		if _, err := engine.castPlay(context.Background(), input); err != nil {
			t.Fatal(err)
		}
		want := "https://media.example/first.mp4"
		if route == 1 {
			want = "https://media.example/second.mp4"
		}
		engine.cast.mu.Lock()
		token := engine.cast.token
		engine.cast.mu.Unlock()
		engine.stream.mu.Lock()
		session := engine.stream.sessions[token]
		engine.stream.mu.Unlock()
		session.mu.Lock()
		for _, asset := range session.assets {
			if asset.address != want {
				t.Errorf("route %d selected %q, want %q", route, asset.address, want)
			}
		}
		session.mu.Unlock()
	}
}

func TestCastResumeIsAsyncAndCancelable(t *testing.T) {
	for _, operation := range []string{"stop", "play", "release", "releaseToken"} {
		t.Run(operation, func(t *testing.T) {
			polled := make(chan context.Context, 1)
			finished := make(chan struct{})
			release := make(chan struct{})
			var seeks atomic.Int32
			renderer := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
				if request.URL.Path == "/description.xml" {
					_, _ = io.WriteString(writer, castTestDescription)
					return
				}
				action := request.Header.Get("SOAPACTION")
				if strings.HasSuffix(action, "#GetTransportInfo\"") {
					_, _ = io.Copy(io.Discard, request.Body)
					polled <- request.Context()
					select {
					case <-request.Context().Done():
					case <-release:
					}
					close(finished)
					return
				}
				if strings.HasSuffix(action, "#Seek\"") {
					seeks.Add(1)
				}
				_, _ = io.WriteString(writer, `<root/>`)
			}))
			defer func() {
				close(release)
				renderer.Close()
			}()
			device, err := castDescribe(context.Background(), renderer.URL+"/description.xml")
			if err != nil {
				t.Fatal(err)
			}
			engine := castPlaybackTestEngine(t, device, ProviderMedia{URL: "https://media.example/video.mp4"})
			input := castPlaybackTestInput(device)
			input.StartMS = 63000
			playDone := make(chan error, 1)
			go func() {
				_, playErr := engine.castPlay(context.Background(), input)
				playDone <- playErr
			}()
			select {
			case playErr := <-playDone:
				if playErr != nil {
					t.Fatal(playErr)
				}
			case <-time.After(time.Second):
				t.Fatal("castPlay blocked on resume polling")
			}
			var resumeCtx context.Context
			select {
			case resumeCtx = <-polled:
			case <-time.After(time.Second):
				t.Fatal("background resume did not start")
			}
			engine.cast.mu.Lock()
			token := engine.cast.token
			engine.cast.volumeFailures = 3
			engine.cast.volumeSkipUntil = time.Now().Add(time.Minute)
			engine.cast.muteFailures = 3
			engine.cast.muteSkipUntil = time.Now().Add(time.Minute)
			engine.cast.mu.Unlock()
			switch operation {
			case "stop":
				_, err = engine.nativeCast(context.Background(), nativeInput{Command: "stop"})
			case "play":
				input.StartMS = 0
				input.Index = 2
				_, err = engine.castPlay(context.Background(), input)
			case "release":
				engine.castRelease()
			case "releaseToken":
				engine.castReleaseToken(token)
			}
			if err != nil {
				t.Fatal(err)
			}
			select {
			case <-resumeCtx.Done():
			case <-time.After(time.Second):
				t.Fatal("old resume request was not canceled")
			}
			<-finished
			engine.cast.mu.Lock()
			resumeCleared := engine.cast.resumeCancel == nil
			volumeReset := engine.cast.volumeFailures == 0 && engine.cast.volumeSkipUntil.IsZero() && engine.cast.muteFailures == 0 && engine.cast.muteSkipUntil.IsZero()
			engine.cast.mu.Unlock()
			if !resumeCleared || seeks.Load() != 0 {
				t.Fatal("resume cancellation left a handle or issued a stale seek")
			}
			if operation == "play" && !volumeReset {
				t.Fatal("new playback did not reset volume backoff")
			}
		})
	}
}

func TestCastResumeSurvivesRequestCancellationAndUsesClock(t *testing.T) {
	seek := make(chan string, 1)
	poll := make(chan struct{}, 1)
	ready := make(chan struct{})
	renderer := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		if request.URL.Path == "/description.xml" {
			_, _ = io.WriteString(writer, castTestDescription)
			return
		}
		action := request.Header.Get("SOAPACTION")
		if strings.HasSuffix(action, "#GetTransportInfo\"") {
			poll <- struct{}{}
			select {
			case <-ready:
			case <-request.Context().Done():
				return
			}
			_, _ = io.WriteString(writer, `<root><CurrentTransportState>PLAYING</CurrentTransportState></root>`)
		} else if strings.HasSuffix(action, "#Seek\"") {
			body, _ := io.ReadAll(request.Body)
			seek <- string(body)
			_, _ = io.WriteString(writer, `<root/>`)
		} else {
			_, _ = io.WriteString(writer, `<root/>`)
		}
	}))
	defer renderer.Close()
	device, err := castDescribe(context.Background(), renderer.URL+"/description.xml")
	if err != nil {
		t.Fatal(err)
	}
	engine := castPlaybackTestEngine(t, device, ProviderMedia{URL: "https://media.example/video.mp4"})
	input := castPlaybackTestInput(device)
	input.StartMS = 3725000
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	if _, err := engine.castPlay(ctx, input); err != nil {
		t.Fatal(err)
	}
	cancel()
	select {
	case <-poll:
	case <-time.After(time.Second):
		t.Fatal("resume inherited the completed request cancellation")
	}
	close(ready)
	select {
	case body := <-seek:
		if !strings.Contains(body, "<Target>01:02:05</Target>") {
			t.Fatalf("resume seek = %s", body)
		}
	case <-time.After(time.Second):
		t.Fatal("resume did not seek after the renderer became ready")
	}
}

func TestCastStatusQueriesAllServicesConcurrently(t *testing.T) {
	started := make(chan string, 4)
	release := make(chan struct{})
	var once sync.Once
	unblock := func() { once.Do(func() { close(release) }) }
	renderer := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		started <- request.Header.Get("SOAPACTION")
		select {
		case <-release:
		case <-request.Context().Done():
			return
		}
		_, _ = io.WriteString(writer, `<root><CurrentTransportState>PLAYING</CurrentTransportState><RelTime>00:00:03</RelTime><TrackDuration>00:01:00</TrackDuration><CurrentVolume>40</CurrentVolume><CurrentMute>0</CurrentMute></root>`)
	}))
	defer func() {
		unblock()
		renderer.Close()
	}()
	device := castDevice{control: renderer.URL, service: "transport", HasVolume: true, renderingControl: renderer.URL, renderingService: "rendering"}
	done := make(chan error, 1)
	go func() {
		_, err := (&nativeEngine{}).castStatus(context.Background(), device)
		done <- err
	}()
	for range 4 {
		select {
		case <-started:
		case <-time.After(750 * time.Millisecond):
			unblock()
			t.Fatal("status service requests did not run concurrently")
		}
	}
	unblock()
	if err := <-done; err != nil {
		t.Fatal(err)
	}
}

func TestCastStatusBoundsRenderingRequests(t *testing.T) {
	var calls atomic.Int32
	renderer := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		if request.URL.Path == "/rendering" {
			calls.Add(1)
			_, _ = io.Copy(io.Discard, request.Body)
			<-request.Context().Done()
			return
		}
		_, _ = io.WriteString(writer, `<root><CurrentTransportState>PLAYING</CurrentTransportState><RelTime>00:00:03</RelTime><TrackDuration>00:01:00</TrackDuration></root>`)
	}))
	defer renderer.Close()
	device := castDevice{control: renderer.URL, service: "transport", HasVolume: true, renderingControl: renderer.URL + "/rendering", renderingService: "rendering"}
	engine := &nativeEngine{}
	started := time.Now()
	status, err := engine.castStatus(context.Background(), device)
	if elapsed := time.Since(started); err != nil || elapsed >= 2*time.Second || calls.Load() != 2 || status["volumeKnown"] != false || status["mutedKnown"] != false || status["state"] != "playing" {
		t.Fatalf("slow rendering blocked transport status: elapsed=%s calls=%d status=%v err=%v", elapsed, calls.Load(), status, err)
	}
	device.HasVolume = false
	if _, err := engine.castStatus(context.Background(), device); err != nil || calls.Load() != 2 {
		t.Fatalf("queried rendering for a device without volume support: calls=%d err=%v", calls.Load(), err)
	}
}

func TestCastVolumeFailuresBackOffAndRecover(t *testing.T) {
	var volumeCalls, muteCalls atomic.Int32
	var volumeWorks, muteWorks atomic.Bool
	renderer := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		if request.URL.Path == "/rendering" {
			if strings.HasSuffix(request.Header.Get("SOAPACTION"), "#GetVolume\"") {
				volumeCalls.Add(1)
				if volumeWorks.Load() {
					_, _ = io.WriteString(writer, "<root><CurrentVolume>40</CurrentVolume></root>")
					return
				}
			} else {
				muteCalls.Add(1)
				if muteWorks.Load() {
					_, _ = io.WriteString(writer, "<root><CurrentMute>0</CurrentMute></root>")
					return
				}
			}
			writer.WriteHeader(http.StatusInternalServerError)
			return
		}
		_, _ = io.WriteString(writer, "<root><CurrentTransportState>PLAYING</CurrentTransportState><RelTime>00:00:03</RelTime><TrackDuration>00:01:00</TrackDuration></root>")
	}))
	defer renderer.Close()
	device := castDevice{control: renderer.URL, service: "transport", HasVolume: true, renderingControl: renderer.URL + "/rendering", renderingService: "rendering"}
	engine := &nativeEngine{}
	for range 3 {
		if _, err := engine.castStatus(context.Background(), device); err != nil {
			t.Fatal(err)
		}
	}
	if volumeCalls.Load() != 3 || muteCalls.Load() != 3 || engine.cast.volumeFailures != 3 || engine.cast.muteFailures != 3 || time.Until(engine.cast.volumeSkipUntil) < 14*time.Second || time.Until(engine.cast.muteSkipUntil) < 14*time.Second {
		t.Fatal("independent rendering backoff missing")
	}
	status, err := engine.castStatus(context.Background(), device)
	if err != nil || volumeCalls.Load() != 3 || muteCalls.Load() != 3 || status["volumeKnown"] != false || status["mutedKnown"] != false {
		t.Fatalf("queried rendering during backoff: status=%v err=%v", status, err)
	}
	engine.cast.muteSkipUntil = time.Now().Add(-time.Second)
	muteWorks.Store(true)
	status, err = engine.castStatus(context.Background(), device)
	if err != nil || volumeCalls.Load() != 3 || muteCalls.Load() != 4 || status["mutedKnown"] != true || engine.cast.volumeFailures != 3 || engine.cast.muteFailures != 0 || !engine.cast.muteSkipUntil.IsZero() {
		t.Fatalf("mute recovery changed volume backoff: status=%v err=%v", status, err)
	}
	if _, err := engine.castStatus(context.Background(), device); err != nil || volumeCalls.Load() != 3 || muteCalls.Load() != 5 {
		t.Fatalf("healthy mute was suppressed by volume backoff: %v", err)
	}
	engine.cast.volumeSkipUntil = time.Now().Add(-time.Second)
	volumeWorks.Store(true)
	status, err = engine.castStatus(context.Background(), device)
	if err != nil || volumeCalls.Load() != 4 || muteCalls.Load() != 6 || status["volumeKnown"] != true || engine.cast.volumeFailures != 0 || !engine.cast.volumeSkipUntil.IsZero() {
		t.Fatalf("volume did not recover independently: status=%v err=%v", status, err)
	}
}

func TestCastLocalMediaMIMEAndRange(t *testing.T) {
	for extension, mime := range map[string]string{
		".MP4": "video/mp4", ".M4A": "audio/mp4", ".mp3": "audio/mpeg",
		".aac": "audio/aac", ".flac": "audio/flac", ".ogg": "audio/ogg",
	} {
		t.Run(extension, func(t *testing.T) {
			type mediaRequest struct {
				URI      string `xml:"Body>SetAVTransportURI>CurrentURI"`
				Metadata string `xml:"Body>SetAVTransportURI>CurrentURIMetaData"`
			}
			uris := make(chan mediaRequest, 1)
			renderer := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
				if request.URL.Path == "/description.xml" {
					_, _ = io.WriteString(writer, castTestDescription)
					return
				}
				if strings.HasSuffix(request.Header.Get("SOAPACTION"), "#SetAVTransportURI\"") {
					var media mediaRequest
					if err := xml.NewDecoder(request.Body).Decode(&media); err != nil {
						t.Error(err)
					}
					uris <- media
				}
				_, _ = io.WriteString(writer, `<root/>`)
			}))
			defer renderer.Close()
			device, err := castDescribe(context.Background(), renderer.URL+"/description.xml")
			if err != nil {
				t.Fatal(err)
			}
			engine := castPlaybackTestEngine(t, device, ProviderMedia{})
			input := castPlaybackTestInput(device)
			root := t.TempDir()
			file := "episode" + extension
			if err := os.WriteFile(filepath.Join(root, file), []byte("abcdefgh"), 0600); err != nil {
				t.Fatal(err)
			}
			engine.downloads = &nativeDownloads{root: root, jobs: map[string]*nativeDownloadRecord{
				nativeDownloadID(input.Drama.ID, input.Index): {
					nativeDownloadJob: nativeDownloadJob{Drama: input.Drama, Index: input.Index, State: "completed"},
					File:              file,
				},
			}}
			if _, err := engine.castPlay(context.Background(), input); err != nil {
				t.Fatal(err)
			}
			media := <-uris
			class := "object.item.audioItem.musicTrack"
			if mime == "video/mp4" {
				class = "object.item.videoItem"
			}
			if !strings.Contains(media.Metadata, "http-get:*:"+mime+":*") || !strings.Contains(media.Metadata, class) || !strings.HasSuffix(media.URI, strings.ToLower(extension)) {
				t.Fatalf("incorrect local metadata: %+v", media)
			}
			request, err := http.NewRequest(http.MethodGet, media.URI, nil)
			if err != nil {
				t.Fatal(err)
			}
			request.Header.Set("Range", "bytes=2-5")
			response, err := http.DefaultClient.Do(request)
			if err != nil {
				t.Fatal(err)
			}
			defer response.Body.Close()
			body, _ := io.ReadAll(response.Body)
			if response.StatusCode != http.StatusPartialContent || string(body) != "cdef" || response.Header.Get("Content-Type") != mime || response.Header.Get("Content-Range") != "bytes 2-5/8" {
				t.Fatalf("local media response = %d %v %q", response.StatusCode, response.Header, body)
			}
		})
	}
}

func castAwait[T any](t *testing.T, result <-chan T) T {
	t.Helper()
	select {
	case value := <-result:
		return value
	case <-time.After(3 * time.Second):
		t.Fatal("cast operation did not reach its expected boundary")
		var zero T
		return zero
	}
}

func castWaitUntil(t *testing.T, ready func() bool) {
	t.Helper()
	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		if ready() {
			return
		}
		time.Sleep(5 * time.Millisecond)
	}
	t.Fatal("cast state did not reach its expected boundary")
}

func TestCastOldStopDoesNotReleaseNewPlayback(t *testing.T) {
	for _, differentDevice := range []bool{false, true} {
		t.Run(fmt.Sprint(differentDevice), func(t *testing.T) {
			started, release := make(chan struct{}, 1), make(chan struct{})
			var once sync.Once
			unblock := func() { once.Do(func() { close(release) }) }
			defer unblock()
			var stops atomic.Int32
			renderer := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
				_, _ = io.Copy(io.Discard, request.Body)
				if strings.HasSuffix(request.Header.Get("SOAPACTION"), "#Stop\"") && stops.Add(1) == 1 {
					started <- struct{}{}
					select {
					case <-release:
					case <-request.Context().Done():
						return
					}
				}
				_, _ = io.WriteString(writer, "<root><CurrentTransportState>PLAYING</CurrentTransportState><RelTime>00:00:03</RelTime><TrackDuration>00:01:00</TrackDuration></root>")
			}))
			t.Cleanup(renderer.Close)
			device := castDevice{ID: renderer.URL + "/a", Name: "A", control: renderer.URL + "/a", service: "transport"}
			next := device
			if differentDevice {
				next.ID, next.Name, next.control = renderer.URL+"/b", "B", renderer.URL+"/b"
			}
			engine := castPlaybackTestEngine(t, device, ProviderMedia{URL: "https://media.example/index.m3u8", Playlist: "#EXTM3U\n#EXT-X-ENDLIST\n"})
			engine.castRemember(next)
			_, previousToken := castStopTestSession(t, engine, device)
			stopDone := make(chan error, 1)
			go func() {
				_, err := engine.nativeCast(context.Background(), nativeInput{Command: "stop"})
				stopDone <- err
			}()
			castAwait(t, started)
			statusCtx, cancel := context.WithTimeout(context.Background(), 500*time.Millisecond)
			_, err := engine.castStatus(statusCtx, device)
			cancel()
			if err != nil {
				t.Fatalf("Stop blocked read-only status: %v", err)
			}
			playDone := make(chan error, 1)
			go func() { _, err := engine.castPlay(context.Background(), castPlaybackTestInput(next)); playDone <- err }()
			castWaitUntil(t, func() bool {
				engine.cast.mu.Lock()
				defer engine.cast.mu.Unlock()
				return engine.cast.token != "" && engine.cast.token != previousToken
			})
			unblock()
			if err := castAwait(t, stopDone); err != nil {
				t.Fatal(err)
			}
			if err := castAwait(t, playDone); err != nil {
				t.Fatal(err)
			}
			engine.cast.mu.Lock()
			active, token := engine.cast.active, engine.cast.token
			engine.cast.mu.Unlock()
			engine.stream.mu.Lock()
			_, oldFound := engine.stream.sessions[previousToken]
			_, currentFound := engine.stream.sessions[token]
			lanOpen, sessions := engine.stream.lan != nil, len(engine.stream.sessions)
			engine.stream.mu.Unlock()
			if !active || token == "" || token == previousToken || oldFound || !currentFound || !lanOpen || sessions != 1 {
				t.Fatalf("old Stop damaged new playback: active=%v token=%q old=%v current=%v lan=%v sessions=%d", active, token, oldFound, currentFound, lanOpen, sessions)
			}
		})
	}
}

func TestCastPlayStopAtLANAndSOAPBoundaries(t *testing.T) {
	for _, phase := range []string{"lanOrigin", "SetAVTransportURI", "Play"} {
		t.Run(phase, func(t *testing.T) {
			started, release := make(chan struct{}, 1), make(chan struct{})
			defer close(release)
			var plays atomic.Int32
			renderer := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
				_, _ = io.Copy(io.Discard, request.Body)
				action := request.Header.Get("SOAPACTION")
				if strings.HasSuffix(action, "#"+phase+"\"") {
					started <- struct{}{}
					select {
					case <-release:
					case <-request.Context().Done():
						return
					}
				}
				if strings.HasSuffix(action, "#Play\"") {
					plays.Add(1)
				}
				_, _ = io.WriteString(writer, "<root/>")
			}))
			t.Cleanup(renderer.Close)
			device := castDevice{ID: renderer.URL, Name: "renderer", control: renderer.URL, service: "transport"}
			engine := castPlaybackTestEngine(t, device, ProviderMedia{URL: "https://media.example/video.mp4"})
			var releaseControl func()
			if phase == "lanOrigin" {
				unlock, err := engine.castLockControl(context.Background(), device)
				if err != nil {
					t.Fatal(err)
				}
				var once sync.Once
				releaseControl = func() { once.Do(unlock) }
				defer releaseControl()
			}
			playDone := make(chan error, 1)
			go func() {
				_, err := engine.castPlay(context.Background(), castPlaybackTestInput(device))
				playDone <- err
			}()
			if phase == "lanOrigin" {
				castWaitUntil(t, func() bool {
					engine.stream.mu.Lock()
					defer engine.stream.mu.Unlock()
					return engine.stream.lan != nil
				})
			} else {
				castAwait(t, started)
			}
			engine.cast.mu.Lock()
			token := engine.cast.token
			engine.cast.mu.Unlock()
			stopDone := make(chan error, 1)
			go func() {
				_, err := engine.nativeCast(context.Background(), nativeInput{Command: "stop"})
				stopDone <- err
			}()
			if err := castAwait(t, playDone); err == nil {
				t.Fatal("canceled Play unexpectedly succeeded")
			}
			if releaseControl != nil {
				releaseControl()
			}
			if err := castAwait(t, stopDone); err != nil {
				t.Fatal(err)
			}
			castAssertStoppedSession(t, engine, token)
			if plays.Load() != 0 {
				t.Fatalf("stale Play reached renderer after cancellation: %d", plays.Load())
			}
		})
	}
}

func TestCastReleaseTokenClosesOrphanedLAN(t *testing.T) {
	device := castDevice{ID: "renderer", control: "http://127.0.0.1:9"}
	engine := castPlaybackTestEngine(t, device, ProviderMedia{})
	_, token := engine.stream.nativeOpen("casttest", ProviderMedia{URL: "https://media.example/video.mp4"}, true)
	if _, err := engine.stream.lanOrigin("127.0.0.1:9"); err != nil {
		t.Fatal(err)
	}
	engine.castReleaseToken(token)
	castAssertStoppedSession(t, engine, token)
}

func TestCastPlayBoundsPreviousStop(t *testing.T) {
	renderer := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		_, _ = io.Copy(io.Discard, request.Body)
		if strings.HasSuffix(request.Header.Get("SOAPACTION"), "#Stop\"") {
			<-request.Context().Done()
			return
		}
		_, _ = io.WriteString(writer, "<root/>")
	}))
	t.Cleanup(renderer.Close)
	device := castDevice{ID: renderer.URL, control: renderer.URL, service: "transport"}
	engine := castPlaybackTestEngine(t, device, ProviderMedia{URL: "https://media.example/video.mp4"})
	input := castPlaybackTestInput(device)
	if _, err := engine.castPlay(context.Background(), input); err != nil {
		t.Fatal(err)
	}
	started := time.Now()
	if _, err := engine.castPlay(context.Background(), input); err != nil {
		t.Fatal(err)
	}
	if elapsed := time.Since(started); elapsed < 1500*time.Millisecond || elapsed > 3*time.Second {
		t.Fatalf("previous Stop did not use its own 2s deadline: %s", elapsed)
	}
}

func TestCastManualSeekCancelsPendingResume(t *testing.T) {
	polled, finished, seeks := make(chan context.Context, 1), make(chan struct{}), make(chan string, 4)
	renderer := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		action := request.Header.Get("SOAPACTION")
		body, _ := io.ReadAll(request.Body)
		if strings.HasSuffix(action, "#GetTransportInfo\"") {
			polled <- request.Context()
			<-request.Context().Done()
			close(finished)
			return
		}
		if strings.HasSuffix(action, "#Seek\"") {
			seeks <- string(body)
		}
		_, _ = io.WriteString(writer, "<root/>")
	}))
	t.Cleanup(renderer.Close)
	device := castDevice{ID: renderer.URL, control: renderer.URL, service: "transport"}
	engine := castPlaybackTestEngine(t, device, ProviderMedia{URL: "https://media.example/video.mp4"})
	input := castPlaybackTestInput(device)
	input.StartMS = 63000
	if _, err := engine.castPlay(context.Background(), input); err != nil {
		t.Fatal(err)
	}
	resumeCtx := castAwait(t, polled)
	engine.cast.mu.Lock()
	version, seekVersion := engine.cast.playVersion, engine.cast.seekVersion
	engine.cast.mu.Unlock()
	if _, err := engine.nativeCast(context.Background(), nativeInput{Command: "seek", StartMS: 120000}); err != nil {
		t.Fatal(err)
	}
	castAwait(t, resumeCtx.Done())
	castAwait(t, finished)
	if body := castAwait(t, seeks); !strings.Contains(body, "<Target>00:02:00</Target>") {
		t.Fatalf("manual seek was not preserved: %s", body)
	}
	if err := engine.castSeek(context.Background(), device, input.StartMS, version, seekVersion); err == nil {
		t.Fatal("old resume seek version remained valid")
	}
	engine.cast.mu.Lock()
	cleared := engine.cast.resumeCancel == nil
	engine.cast.mu.Unlock()
	if !cleared || len(seeks) != 0 {
		t.Fatal("manual seek left a stale background resume")
	}
}

func TestCastResumeWaitsWhilePaused(t *testing.T) {
	polled, seek := make(chan struct{}, 4), make(chan string, 1)
	var ready atomic.Bool
	renderer := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		action := request.Header.Get("SOAPACTION")
		if strings.HasSuffix(action, "#GetTransportInfo\"") {
			state := "PAUSED_PLAYBACK"
			if ready.Load() {
				state = "PLAYING"
			}
			_, _ = io.WriteString(writer, "<root><CurrentTransportState>"+state+"</CurrentTransportState></root>")
			select {
			case polled <- struct{}{}:
			default:
			}
		} else if strings.HasSuffix(action, "#Seek\"") {
			body, _ := io.ReadAll(request.Body)
			seek <- string(body)
			_, _ = io.WriteString(writer, "<root/>")
		} else {
			_, _ = io.WriteString(writer, "<root/>")
		}
	}))
	t.Cleanup(renderer.Close)
	device := castDevice{ID: renderer.URL, control: renderer.URL, service: "transport"}
	engine := castPlaybackTestEngine(t, device, ProviderMedia{URL: "https://media.example/video.mp4"})
	input := castPlaybackTestInput(device)
	input.StartMS = 63000
	if _, err := engine.castPlay(context.Background(), input); err != nil {
		t.Fatal(err)
	}
	castAwait(t, polled)
	if len(seek) != 0 {
		t.Fatal("resume sought before playback became ready")
	}
	ready.Store(true)
	if body := castAwait(t, seek); !strings.Contains(body, "<Target>00:01:03</Target>") {
		t.Fatalf("paused resume lost its target: %s", body)
	}
}

func TestCastOfflineStatusDoesNotAdvanceRenderingBackoff(t *testing.T) {
	for _, failed := range []string{"GetTransportInfo", "GetPositionInfo", "all"} {
		t.Run(failed, func(t *testing.T) {
			var online atomic.Bool
			renderer := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
				action := request.Header.Get("SOAPACTION")
				if request.URL.Path == "/rendering" || !online.Load() && (failed == "all" || strings.HasSuffix(action, "#"+failed+"\"")) {
					writer.WriteHeader(http.StatusInternalServerError)
					return
				}
				_, _ = io.WriteString(writer, "<root><CurrentTransportState>PLAYING</CurrentTransportState><RelTime>00:00:03</RelTime><TrackDuration>00:01:00</TrackDuration></root>")
			}))
			defer renderer.Close()
			device := castDevice{control: renderer.URL, service: "transport", HasVolume: true, renderingControl: renderer.URL + "/rendering", renderingService: "rendering"}
			engine := &nativeEngine{}
			for range 4 {
				if _, err := engine.castStatus(context.Background(), device); err == nil {
					t.Fatal("offline transport unexpectedly succeeded")
				}
			}
			if engine.cast.volumeFailures != 0 || engine.cast.muteFailures != 0 || !engine.cast.volumeSkipUntil.IsZero() || !engine.cast.muteSkipUntil.IsZero() {
				t.Fatal("offline transport advanced rendering backoff")
			}
			online.Store(true)
			if _, err := engine.castStatus(context.Background(), device); err != nil || engine.cast.volumeFailures != 1 || engine.cast.muteFailures != 1 {
				t.Fatalf("backoff did not resume after transport recovered: %v", err)
			}
		})
	}
}

func TestCastRemoteAudioMIMEAndRange(t *testing.T) {
	for extension, mime := range map[string]string{".M4A": "audio/mp4", ".MP3": "audio/mpeg", ".aac": "audio/aac", ".flac": "audio/flac", ".ogg": "audio/ogg"} {
		t.Run(extension, func(t *testing.T) {
			upstream := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
				writer.Header().Set("Content-Type", mime)
				http.ServeContent(writer, request, "track"+extension, time.Time{}, strings.NewReader("abcdefgh"))
			}))
			defer upstream.Close()
			type mediaRequest struct {
				URI      string `xml:"Body>SetAVTransportURI>CurrentURI"`
				Metadata string `xml:"Body>SetAVTransportURI>CurrentURIMetaData"`
			}
			uris := make(chan mediaRequest, 1)
			renderer := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
				if strings.HasSuffix(request.Header.Get("SOAPACTION"), "#SetAVTransportURI\"") {
					var media mediaRequest
					if err := xml.NewDecoder(request.Body).Decode(&media); err != nil {
						t.Error(err)
					}
					uris <- media
				}
				_, _ = io.WriteString(writer, "<root/>")
			}))
			t.Cleanup(renderer.Close)
			device := castDevice{ID: renderer.URL, control: renderer.URL, service: "transport"}
			engine := castPlaybackTestEngine(t, device, ProviderMedia{URL: upstream.URL + "/track" + extension + "?token=test"})
			engine.downloader.client = upstream.Client()
			if _, err := engine.castPlay(context.Background(), castPlaybackTestInput(device)); err != nil {
				t.Fatal(err)
			}
			media := castAwait(t, uris)
			if !strings.HasSuffix(media.URI, strings.ToLower(extension)) || !strings.Contains(media.Metadata, "http-get:*:"+mime+":*") || !strings.Contains(media.Metadata, "object.item.audioItem.musicTrack") {
				t.Fatalf("inconsistent remote audio metadata: %+v", media)
			}
			request, err := http.NewRequest(http.MethodGet, media.URI, nil)
			if err != nil {
				t.Fatal(err)
			}
			request.Header.Set("Range", "bytes=2-5")
			response, err := upstream.Client().Do(request)
			if err != nil {
				t.Fatal(err)
			}
			defer response.Body.Close()
			body, _ := io.ReadAll(response.Body)
			if response.StatusCode != http.StatusPartialContent || response.Header.Get("Content-Type") != mime || response.Header.Get("Content-Range") != "bytes 2-5/8" || string(body) != "cdef" {
				t.Fatalf("remote audio response = %d %v %q", response.StatusCode, response.Header, body)
			}
		})
	}
}
