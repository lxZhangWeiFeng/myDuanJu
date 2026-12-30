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
	metadata := castMetadata("剧 <1> & 2", "http://192.168.1.2:8000/a/b.m3u8?x=1&y=2", "application/vnd.apple.mpegurl", 0, "")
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
		value := castMetadata("音频", address, "", 0, "")
		if !strings.Contains(value, "object.item.audioItem.musicTrack") || !strings.Contains(value, mime) {
			t.Fatalf("音频元数据 %s = %s", address, value)
		}
	}
	defaultVideo := castMetadata("视频", "http://192.168.1.2/track.unknown", "video/webm", 0, "")
	if !strings.Contains(defaultVideo, "protocolInfo=\"http-get:*:video/mp4:*") || !strings.Contains(defaultVideo, "object.item.videoItem") {
		t.Fatalf("未知媒体类型没有回退到 MP4：%s", defaultVideo)
	}
}

func TestCastManualDeviceAndAddressValidation(t *testing.T) {
	renderer := castTestRenderer(t, new([]string))
	defer renderer.Close()
	engine := &nativeEngine{cast: nativeCast{devices: map[string]castDevice{}}}
	device, err := engine.castAddDevice(context.Background(), renderer.URL+"/description.xml", true)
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
	device, err := engine.castAddDevice(context.Background(), address, true)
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
	if _, err := engine.castAddDevice(context.Background(), closedAddress, true); err == nil {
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
		RelayMode: "relay",
		Device:    device.ID,
		Drama:     drama,
		Chapter:   Chapter{ID: "c0", Source: "casttest"},
		Index:     0,
	}); err != nil {
		t.Fatal(err)
	}
	engine.cast.mu.Lock()
	initialToken := engine.cast.token
	engine.cast.mu.Unlock()

	staleDone := make(chan error, 1)
	go func() {
		_, playErr := engine.castPlay(context.Background(), nativeInput{
			RelayMode: "relay",
			Device:    device.ID,
			Drama:     drama,
			Chapter:   Chapter{ID: "c1", Source: "casttest"},
			Index:     1,
		})
		staleDone <- playErr
	}()
	<-provider.started

	if _, err := engine.castPlay(context.Background(), nativeInput{
		RelayMode: "relay",
		Device:    device.ID,
		Drama:     drama,
		Chapter:   Chapter{ID: "c2", Source: "casttest"},
		Index:     2,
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
		RelayMode: "relay",
		Device:    device.ID,
		Drama:     LibraryDrama{ID: "casttest:1", Source: "casttest", Title: "投屏测试"},
		Chapter:   Chapter{ID: "c1", Source: "casttest"},
		Index:     1,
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
	engine.stream.mu.Unlock()
	engine.stream.lanMu.Lock()
	lan := engine.stream.lan
	engine.stream.lanMu.Unlock()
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
			sessions := len(engine.stream.sessions)
			engine.stream.mu.Unlock()
			engine.stream.lanMu.Lock()
			lanOpen := engine.stream.lan != nil
			engine.stream.lanMu.Unlock()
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
					engine.stream.lanMu.Lock()
					defer engine.stream.lanMu.Unlock()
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

func castTestFault(writer http.ResponseWriter, status int, code string) {
	writer.WriteHeader(status)
	_, _ = fmt.Fprintf(writer, `<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/"><s:Body><s:Fault><detail><UPnPError><errorCode>%s</errorCode><errorDescription>Rejected</errorDescription></UPnPError></detail></s:Fault></s:Body></s:Envelope>`, code)
}

func TestCastDirectModesAndFallback(t *testing.T) {
	for _, item := range []struct {
		name, requested, rejected, mode string
		wantError                       bool
		attempts                        int
	}{
		{name: "default", mode: "direct", attempts: 1},
		{name: "auto", requested: "auto", mode: "direct", attempts: 1},
		{name: "forcedDirect", requested: "direct", mode: "direct", attempts: 1},
		{name: "forcedRelay", requested: "relay", mode: "relay", attempts: 1},
		{name: "uriFallback", rejected: "SetAVTransportURI", mode: "relay", attempts: 2},
		{name: "playFallback", rejected: "Play", mode: "relay", attempts: 2},
		{name: "forcedDirectRefusal", requested: "direct", rejected: "SetAVTransportURI", wantError: true, attempts: 1},
	} {
		t.Run(item.name, func(t *testing.T) {
			const remote = "https://media.example/video.mp4?token=1&route=2"
			var mu sync.Mutex
			var uris, metadata []string
			current := ""
			renderer := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
				action := request.Header.Get("SOAPACTION")
				mu.Lock()
				defer mu.Unlock()
				if strings.HasSuffix(action, "#SetAVTransportURI\"") {
					var body struct {
						URI      string `xml:"Body>SetAVTransportURI>CurrentURI"`
						Metadata string `xml:"Body>SetAVTransportURI>CurrentURIMetaData"`
					}
					if err := xml.NewDecoder(request.Body).Decode(&body); err != nil {
						t.Error(err)
					}
					current = body.URI
					uris, metadata = append(uris, body.URI), append(metadata, body.Metadata)
				}
				if current == remote && item.rejected != "" && strings.HasSuffix(action, "#"+item.rejected+"\"") {
					castTestFault(writer, http.StatusInternalServerError, "714")
					return
				}
				_, _ = io.WriteString(writer, "<root/>")
			}))
			t.Cleanup(renderer.Close)
			device := castDevice{ID: renderer.URL, control: renderer.URL, service: "transport", Name: "TV"}
			engine := castPlaybackTestEngine(t, device, ProviderMedia{URL: remote})
			if item.mode == "direct" || item.wantError {
				engine.stream = nil
			}
			input := castPlaybackTestInput(device)
			input.RelayMode, input.DurationMS, input.Cover = item.requested, 3725000, "https://media.example/cover.jpg?a=1&b=2"
			result, err := engine.castPlay(context.Background(), input)
			if (err != nil) != item.wantError {
				t.Fatalf("play result=%v error=%v", result, err)
			}
			mu.Lock()
			gotURIs, gotMetadata := append([]string(nil), uris...), append([]string(nil), metadata...)
			mu.Unlock()
			if len(gotURIs) != item.attempts {
				t.Fatalf("URI attempts=%v", gotURIs)
			}
			if item.requested != "relay" && gotURIs[0] != remote {
				t.Fatalf("original URL not tried first: %v", gotURIs)
			}
			if item.wantError {
				if engine.cast.active || engine.stream != nil {
					t.Fatal("rejected forced direct retained session or stream")
				}
				return
			}
			values := result.(map[string]any)
			if values["mode"] != item.mode || engine.cast.mode != item.mode {
				t.Fatalf("mode=%v session=%s", values, engine.cast.mode)
			}
			if _, ok := values["vpnWarning"].(bool); !ok {
				t.Fatalf("missing VPN result: %v", values)
			}
			if !strings.Contains(gotMetadata[len(gotMetadata)-1], `duration="01:02:05"`) || !strings.Contains(gotMetadata[len(gotMetadata)-1], "<upnp:albumArtURI>https://media.example/cover.jpg?a=1&amp;b=2</upnp:albumArtURI>") {
				t.Fatalf("metadata not forwarded: %v", gotMetadata)
			}
			if item.mode == "direct" {
				if engine.stream != nil || engine.cast.token != "" {
					t.Fatal("direct created an unnecessary relay")
				}
			} else {
				stream := engine.stream
				stream.mu.Lock()
				defer stream.mu.Unlock()
				if engine.cast.token == "" || len(stream.sessions) != 1 || stream.lan == nil || gotURIs[len(gotURIs)-1] == remote {
					t.Fatalf("missing relay: token=%s sessions=%d uris=%v", engine.cast.token, len(stream.sessions), gotURIs)
				}
			}
		})
	}
}

func TestCastDirectEligibility(t *testing.T) {
	for _, item := range []struct {
		name, mode, address, local string
		media                      ProviderMedia
		filterDisabled, want       bool
		proxy                      string
	}{
		{name: "plain", want: true},
		{name: "referer", media: ProviderMedia{Referer: "https://provider.example/"}},
		{name: "blankReferer", media: ProviderMedia{Referer: " \t"}, want: true},
		{name: "credentials", media: ProviderMedia{Credentials: &MediaCredentials{}}},
		{name: "cenc", media: ProviderMedia{CENCKey: []byte{1}}},
		{name: "hlsKey", media: ProviderMedia{HLSKey: []byte{1}}},
		{name: "playlist", media: ProviderMedia{Playlist: "#EXTM3U"}},
		{name: "local", local: "episode.mp4"},
		{name: "hlsFiltered", address: "https://media.example/INDEX.M3U8?x=1"},
		{name: "hlsUnfiltered", address: "https://media.example/INDEX.M3U8?x=1", filterDisabled: true, want: true},
		{name: "forcedRelay", mode: "relay"},
		{name: "forcedDirect", mode: "direct", media: ProviderMedia{Referer: "referer"}, want: true},
		{name: "invalidURL", address: "file:///video.mp4", mode: "direct"},
		{name: "URLCredentials", address: "https://user:pass@media.example/video.mp4"},
		{name: "globalProxy", proxy: "global"},
		{name: "sourceProxy", proxy: "source"},
		{name: "otherSourceProxy", proxy: "other", want: true},
		{name: "sourceDirectOverride", proxy: "sourceDirect", want: true},
	} {
		t.Run(item.name, func(t *testing.T) {
			media := item.media
			media.URL = item.address
			if media.URL == "" {
				media.URL = "https://media.example/video.mp4"
			}
			proxyRequest, _ := http.NewRequest(http.MethodGet, "http://127.0.0.1:7890", nil)
			router := &proxyRouter{mode: "direct", sources: map[string]proxyRoute{}}
			switch item.proxy {
			case "global", "sourceDirect":
				router.mode, router.manual = "manual", proxyRequest.URL
				if item.proxy == "sourceDirect" {
					router.sources["casttest"] = proxyRoute{mode: "direct"}
				}
			case "source":
				router.sources["casttest"] = proxyRoute{mode: "manual", manual: proxyRequest.URL}
			case "other":
				router.sources["other"] = proxyRoute{mode: "manual", manual: proxyRequest.URL}
			}
			engine := &nativeEngine{downloader: &Downloader{proxyRouter: router}}
			engine.downloader.disableHLSAdFilter.Store(item.filterDisabled)
			if got := engine.castDirectAllowed(context.Background(), castMediaSource{media: &media, localFile: item.local, source: "casttest"}, item.mode); got != item.want {
				t.Fatalf("direct=%v want=%v", got, item.want)
			}
			if engine.castDirectAllowed(context.Background(), castMediaSource{}, item.mode) {
				t.Fatal("nil media accepted")
			}
		})
	}
}

func TestCastDirectReleasesPreviousRelay(t *testing.T) {
	renderer := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) { _, _ = io.WriteString(writer, "<root/>") }))
	t.Cleanup(renderer.Close)
	device := castDevice{ID: renderer.URL, control: renderer.URL, service: "transport"}
	engine := castPlaybackTestEngine(t, device, ProviderMedia{URL: "https://media.example/video.mp4"})
	_, token := castStopTestSession(t, engine, device)
	session := engine.stream.sessions[token]
	input := castPlaybackTestInput(device)
	input.RelayMode = "auto"
	if _, err := engine.castPlay(context.Background(), input); err != nil {
		t.Fatal(err)
	}
	castAwait(t, session.ctx.Done())
	if engine.cast.token != "" || engine.cast.mode != "direct" || !engine.cast.active || len(engine.stream.sessions) != 0 || engine.stream.lan != nil {
		t.Fatal("direct retained the previous relay")
	}
}

func TestCastMetadataDurationAndCover(t *testing.T) {
	const title, address, cover = "剧 <1> & 2", "https://media.example/video.mp4?a=1&b=2", "https://media.example/cover.jpg?a=1&b=2"
	metadata := castMetadata(title, address, "video/mp4", 3725999, cover)
	var parsed struct {
		Item struct {
			Title string `xml:"title"`
			Cover string `xml:"albumArtURI"`
			Res   struct {
				Duration string `xml:"duration,attr"`
				URL      string `xml:",chardata"`
			} `xml:"res"`
		} `xml:"item"`
	}
	if err := xml.Unmarshal([]byte(metadata), &parsed); err != nil {
		t.Fatal(err)
	}
	if parsed.Item.Title != title || parsed.Item.Cover != cover || parsed.Item.Res.URL != address || parsed.Item.Res.Duration != "01:02:05" {
		t.Fatalf("metadata=%+v", parsed)
	}
	for _, invalid := range []string{"", "file:///cover.jpg", "javascript:alert(1)", "https:///cover.jpg", "https://user:pass@media.example/cover.jpg"} {
		metadata := castMetadata(title, address, "", 0, invalid)
		if strings.Contains(metadata, "duration=") || strings.Contains(metadata, "albumArtURI") {
			t.Fatalf("optional metadata not omitted: %s", metadata)
		}
	}
}

func TestStreamLANDLNAHeaders(t *testing.T) {
	upstream := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		writer.Header().Set("Content-Type", "video/mp4")
		http.ServeContent(writer, request, "video.mp4", time.Time{}, strings.NewReader("abcdefgh"))
	}))
	t.Cleanup(upstream.Close)
	stream, err := newNativeStreamServer(&Downloader{client: upstream.Client()})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { stream.lanClose(); _ = stream.server.Close() })
	stream.lanListen = "127.0.0.1:0"
	origin, err := stream.lanOrigin("127.0.0.1:9")
	if err != nil {
		t.Fatal(err)
	}
	if stream.lan.IdleTimeout < 90*time.Second {
		t.Fatal("LAN idle timeout too short")
	}
	for _, kind := range []string{"remote", "video", "audio"} {
		t.Run(kind, func(t *testing.T) {
			var local, token string
			if kind == "remote" {
				local, token = stream.nativeOpen("casttest", ProviderMedia{URL: upstream.URL + "/video.mp4"}, true)
			} else {
				extension := ".mp4"
				if kind == "audio" {
					extension = ".mp3"
				}
				file := filepath.Join(t.TempDir(), "media"+extension)
				if err := os.WriteFile(file, []byte("abcdefgh"), 0600); err != nil {
					t.Fatal(err)
				}
				local, token = stream.nativeOpenLocalFile("casttest", file)
			}
			defer stream.nativeRelease(token)
			for _, method := range []string{http.MethodGet, http.MethodHead} {
				for _, feature := range []string{"", "1"} {
					request, _ := http.NewRequest(method, origin+strings.TrimPrefix(local, stream.address), nil)
					request.Header.Set("Range", "bytes=2-5")
					if feature != "" {
						request.Header.Set("getcontentFeatures.dlna.org", feature)
					}
					response, err := upstream.Client().Do(request)
					if err != nil {
						t.Fatal(err)
					}
					body, _ := io.ReadAll(response.Body)
					_ = response.Body.Close()
					if response.StatusCode != http.StatusPartialContent || response.Header.Get("Content-Range") != "bytes 2-5/8" || response.Header.Get("transferMode.dlna.org") != "Streaming" || response.Header.Get("contentFeatures.dlna.org") != "DLNA.ORG_OP=01;DLNA.ORG_CI=0;DLNA.ORG_FLAGS=01700000000000000000000000000000" {
						t.Fatalf("%s feature=%s response=%d %v", method, feature, response.StatusCode, response.Header)
					}
					if method == http.MethodGet && string(body) != "cdef" || method == http.MethodHead && len(body) != 0 {
						t.Fatalf("%s body=%q", method, body)
					}
				}
			}
		})
	}
}

func TestStreamLANRecoversAndReusesPort(t *testing.T) {
	stream, err := newNativeStreamServer(&Downloader{})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { stream.lanClose(); _ = stream.server.Close() })
	stream.lanListen = "127.0.0.1:0"
	origin, err := stream.lanOrigin("127.0.0.1:9")
	if err != nil {
		t.Fatal(err)
	}
	local, token := stream.nativeOpen("", ProviderMedia{URL: "https://media.example/index.m3u8", Playlist: "#EXTM3U\n#EXT-X-ENDLIST\n"}, true)
	defer stream.nativeRelease(token)
	server := stream.lan
	client := &http.Client{Timeout: time.Second}
	response, err := client.Get(origin + strings.TrimPrefix(local, stream.address))
	if err != nil {
		t.Fatal(err)
	}
	_ = response.Body.Close()
	if err := server.Close(); err != nil {
		t.Fatal(err)
	}
	if err := stream.ensureLAN(context.Background()); err != nil {
		t.Fatal(err)
	}
	if stream.lan == server {
		t.Fatal("dead server was not replaced")
	}
	restored, err := stream.lanOrigin("127.0.0.1:9")
	if err != nil || restored != origin {
		t.Fatalf("origin=%s want=%s err=%v", restored, origin, err)
	}
	response, err = client.Get(origin + strings.TrimPrefix(local, stream.address))
	if err != nil {
		t.Fatal(err)
	}
	_ = response.Body.Close()
	if response.StatusCode != http.StatusOK {
		t.Fatal(response.StatusCode)
	}
	stream.lanClose()
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if err := stream.ensureLAN(ctx); err == nil || stream.lan != nil {
		t.Fatal("canceled probe restarted LAN")
	}
	occupied, err := net.Listen("tcp4", strings.TrimPrefix(origin, "http://"))
	if err != nil {
		t.Fatal(err)
	}
	defer occupied.Close()
	if err := stream.ensureLAN(context.Background()); err != nil {
		t.Fatal(err)
	}
	stream.lanMu.Lock()
	port := stream.lanPort
	stream.lanMu.Unlock()
	if port == occupied.Addr().(*net.TCPAddr).Port {
		t.Fatal("did not fall back to an available port")
	}
	if stream.sessions[token] == nil {
		t.Fatal("listener recovery lost its session")
	}
}

func TestCastInvokeServiceKeepsNestedXMLIsolated(t *testing.T) {
	const fields = "<CurrentTransportState>PLAYING</CurrentTransportState><RelTime>00:01:03.500</RelTime><TrackDuration>00:02:05</TrackDuration><CurrentVolume>42</CurrentVolume><CurrentMute>1</CurrentMute>"
	const nested = "<TrackMetaData><item><CurrentTransportState>STOPPED</CurrentTransportState><RelTime>99:59:59</RelTime><TrackDuration>99:59:59</TrackDuration><CurrentVolume>100</CurrentVolume><CurrentMute>0</CurrentMute></item></TrackMetaData>"
	for _, reversed := range []bool{false, true} {
		t.Run(fmt.Sprint(reversed), func(t *testing.T) {
			contents := nested + fields + nested
			if reversed {
				contents = fields + nested
			}
			renderer := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
				_, _ = io.WriteString(writer, `<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/"><s:Header>`+fields+`</s:Header><s:Body><u:GetPositionInfoResponse xmlns:u="transport">`+contents+`</u:GetPositionInfoResponse></s:Body></s:Envelope>`)
			}))
			defer renderer.Close()
			values, err := castInvokeService(context.Background(), renderer.URL, "transport", "TV", "GetPositionInfo")
			if err != nil {
				t.Fatal(err)
			}
			for key, want := range map[string]string{"CurrentTransportState": "PLAYING", "RelTime": "00:01:03.500", "TrackDuration": "00:02:05", "CurrentVolume": "42", "CurrentMute": "1"} {
				if values[key] != want {
					t.Fatalf("%s=%q want=%q", key, values[key], want)
				}
			}
		})
	}
	for _, status := range []int{http.StatusOK, http.StatusInternalServerError} {
		renderer := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
			writer.WriteHeader(status)
			_, _ = io.WriteString(writer, `<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/"><s:Body><s:Fault><detail><errorCode>999</errorCode><UPnPError><errorCode>501</errorCode><errorDescription>Action <![CDATA[not supported]]></errorDescription><nested><errorCode>711</errorCode><errorDescription>Wrong</errorDescription></nested></UPnPError><errorDescription>Wrong</errorDescription></detail></s:Fault></s:Body></s:Envelope>`)
		}))
		_, err := castInvokeService(context.Background(), renderer.URL, "transport", "TV", "SetNextAVTransportURI")
		renderer.Close()
		if err == nil || !strings.Contains(err.Error(), "501 Action not supported") || strings.Contains(err.Error(), "999") || strings.Contains(err.Error(), "Wrong") {
			t.Fatalf("fault=%v", err)
		}
	}
}

func TestCastResumeDelaysAndVerifiesSeek(t *testing.T) {
	for _, item := range []struct {
		name, relTime string
		seeks         int
	}{
		{name: "ignored", relTime: "00:00:01", seeks: 2},
		{name: "applied", relTime: "00:01:03", seeks: 1},
		{name: "withinTolerance", relTime: "00:01:08", seeks: 1},
		{name: "invalid", relTime: "NOT_IMPLEMENTED", seeks: 1},
	} {
		t.Run(item.name, func(t *testing.T) {
			playing, seeks, positions := make(chan time.Time, 1), make(chan time.Time, 3), make(chan time.Time, 1)
			renderer := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
				action := request.Header.Get("SOAPACTION")
				switch {
				case strings.Contains(action, "#GetTransportInfo"):
					playing <- time.Now()
					_, _ = io.WriteString(writer, "<root><CurrentTransportState>PLAYING</CurrentTransportState></root>")
				case strings.Contains(action, "#GetPositionInfo"):
					positions <- time.Now()
					_, _ = io.WriteString(writer, "<root><RelTime>"+item.relTime+"</RelTime></root>")
				case strings.Contains(action, "#Seek"):
					seeks <- time.Now()
					_, _ = io.WriteString(writer, "<root/>")
				}
			}))
			defer renderer.Close()
			engine := &nativeEngine{cast: nativeCast{active: true, playVersion: 2, seekVersion: 3}}
			device := castDevice{control: renderer.URL, service: "transport"}
			ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
			defer cancel()
			done := make(chan struct{})
			go func() { engine.castResume(ctx, device, 63000, 2, 3); close(done) }()
			start, first := castAwait(t, playing), castAwait(t, seeks)
			if first.Sub(start) < 350*time.Millisecond {
				t.Fatalf("initial seek delay=%s", first.Sub(start))
			}
			checked := castAwait(t, positions)
			if checked.Sub(first) < 600*time.Millisecond {
				t.Fatalf("verification delay=%s", checked.Sub(first))
			}
			castAwait(t, done)
			if len(seeks)+1 != item.seeks {
				t.Fatalf("seek count=%d want=%d", len(seeks)+1, item.seeks)
			}
		})
	}
}

func TestCastResumeDelayAndRetryRemainCancelable(t *testing.T) {
	for _, phase := range []string{"initialDelay", "verificationDelay"} {
		t.Run(phase, func(t *testing.T) {
			reached := make(chan struct{}, 1)
			var seeks, positions atomic.Int32
			renderer := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
				action := request.Header.Get("SOAPACTION")
				if strings.Contains(action, "#GetTransportInfo") {
					if phase == "initialDelay" {
						reached <- struct{}{}
					}
					_, _ = io.WriteString(writer, "<root><CurrentTransportState>PLAYING</CurrentTransportState></root>")
				} else {
					if strings.Contains(action, "#Seek") {
						seeks.Add(1)
						reached <- struct{}{}
					}
					if strings.Contains(action, "#GetPositionInfo") {
						positions.Add(1)
					}
					_, _ = io.WriteString(writer, "<root/>")
				}
			}))
			defer renderer.Close()
			engine := &nativeEngine{cast: nativeCast{active: true}}
			ctx, cancel := context.WithCancel(context.Background())
			defer cancel()
			done := make(chan struct{})
			go func() {
				engine.castResume(ctx, castDevice{control: renderer.URL, service: "transport"}, 63000, 0, 0)
				close(done)
			}()
			castAwait(t, reached)
			cancel()
			castAwait(t, done)
			want := int32(0)
			if phase == "verificationDelay" {
				want = 1
			}
			if seeks.Load() != want || positions.Load() != 0 {
				t.Fatalf("seeks=%d positionChecks=%d", seeks.Load(), positions.Load())
			}
		})
	}
}

func TestCastStatusRelTimeValidityAndMode(t *testing.T) {
	for _, clock := range []string{"", "NOT_IMPLEMENTED", "invalid", "00:60:00", "00:00:60", "-1:00:00", "00:00:NaN", "00:00:Inf", "00:00:1e1", "999999999999999999:00:00", "00:00:00", "00:01:03.500"} {
		t.Run(clock, func(t *testing.T) {
			renderer := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
				_, _ = io.WriteString(writer, "<root><CurrentTransportState>NO_MEDIA_PRESENT</CurrentTransportState><RelTime>"+clock+"</RelTime><TrackDuration>00:02:00</TrackDuration></root>")
			}))
			defer renderer.Close()
			engine := &nativeEngine{cast: nativeCast{active: true, mode: "direct"}}
			status, err := engine.castStatus(context.Background(), castDevice{control: renderer.URL, service: "transport"})
			if err != nil {
				t.Fatal(err)
			}
			valid := clock == "00:00:00" || clock == "00:01:03.500"
			if status["relTimeValid"] != valid || status["transportState"] != "NO_MEDIA_PRESENT" || status["state"] != "stopped" || status["mode"] != "direct" || engine.stream != nil {
				t.Fatalf("status=%v", status)
			}
			if clock == "00:01:03.500" && status["positionMs"] != int64(63500) {
				t.Fatal(status)
			}
		})
	}
}

type castTestNextRequest struct {
	URI      string `xml:"Body>SetNextAVTransportURI>NextURI"`
	Metadata string `xml:"Body>SetNextAVTransportURI>NextURIMetaData"`
}

func TestCastSetNextLifecycle(t *testing.T) {
	for _, cleanup := range []string{"stop", "play", "release"} {
		t.Run(cleanup, func(t *testing.T) {
			requests := make(chan castTestNextRequest, 3)
			var plays, stops atomic.Int32
			renderer := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
				action := request.Header.Get("SOAPACTION")
				switch {
				case strings.Contains(action, "#SetNextAVTransportURI"):
					var body castTestNextRequest
					if err := xml.NewDecoder(request.Body).Decode(&body); err != nil {
						t.Error(err)
					}
					requests <- body
				case strings.Contains(action, "#Play"):
					plays.Add(1)
				case strings.Contains(action, "#Stop"):
					stops.Add(1)
				}
				_, _ = io.WriteString(writer, "<root/>")
			}))
			t.Cleanup(renderer.Close)
			device := castDevice{ID: renderer.URL, control: renderer.URL, service: "transport"}
			engine := castPlaybackTestEngine(t, device, ProviderMedia{URL: "https://media.example/next.mp4"})
			input := castPlaybackTestInput(device)
			if _, err := engine.castPlay(context.Background(), input); err != nil {
				t.Fatal(err)
			}
			current, version := engine.cast.token, engine.cast.playVersion
			input.Command, input.Index, input.DurationMS, input.Cover = "setNext", 2, 125000, "https://media.example/cover.jpg"
			result, err := engine.nativeCast(context.Background(), input)
			if err != nil || result.(map[string]any)["supported"] != true || result.(map[string]any)["mode"] != "relay" {
				t.Fatalf("setNext=%v %v", result, err)
			}
			body := castAwait(t, requests)
			firstNext := engine.cast.nextToken
			firstSession := engine.stream.sessions[firstNext]
			if firstNext == "" || firstNext == current || firstSession == nil || engine.cast.token != current || engine.cast.playVersion != version || !engine.cast.active || plays.Load() != 1 || stops.Load() != 0 || !strings.Contains(body.Metadata, `duration="00:02:05"`) || !strings.Contains(body.Metadata, "albumArtURI") {
				t.Fatalf("setNext altered current playback or metadata: %v", body)
			}
			input.Index = 3
			if _, err := engine.nativeCast(context.Background(), input); err != nil {
				t.Fatal(err)
			}
			castAwait(t, requests)
			castAwait(t, firstSession.ctx.Done())
			next := engine.cast.nextToken
			nextSession := engine.stream.sessions[next]
			if next == "" || next == firstNext || len(engine.stream.sessions) != 2 || engine.stream.sessions[firstNext] != nil {
				t.Fatal("replacing next leaked or displaced a token")
			}
			switch cleanup {
			case "release":
				engine.castRelease()
			case "stop":
				if _, err := engine.nativeCast(context.Background(), nativeInput{Command: "stop"}); err != nil {
					t.Fatal(err)
				}
			case "play":
				if _, err := engine.castPlay(context.Background(), castPlaybackTestInput(device)); err != nil {
					t.Fatal(err)
				}
			}
			castAwait(t, nextSession.ctx.Done())
			if engine.cast.nextToken != "" || engine.cast.nextURI != "" || engine.stream.sessions[next] != nil || engine.stream.sessions[current] != nil {
				t.Fatal("cleanup leaked a queued or previous token")
			}
			if cleanup == "play" {
				if !engine.cast.active || len(engine.stream.sessions) != 1 {
					t.Fatal("next cleanup damaged new playback")
				}
			} else {
				castAssertStoppedSession(t, engine, current)
			}
		})
	}
}

func TestCastSetNextUnsupportedPreservesPlayback(t *testing.T) {
	for _, mode := range []string{"direct", "relay"} {
		for _, code := range []string{"401", "402", "501", "711", "714"} {
			t.Run(mode+code, func(t *testing.T) {
				renderer := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
					if strings.Contains(request.Header.Get("SOAPACTION"), "#SetNextAVTransportURI") {
						castTestFault(writer, http.StatusInternalServerError, code)
						return
					}
					_, _ = io.WriteString(writer, "<root/>")
				}))
				t.Cleanup(renderer.Close)
				device := castDevice{ID: renderer.URL, control: renderer.URL, service: "transport"}
				engine := castPlaybackTestEngine(t, device, ProviderMedia{URL: "https://media.example/next.mp4"})
				input := castPlaybackTestInput(device)
				input.RelayMode = mode
				if _, err := engine.castPlay(context.Background(), input); err != nil {
					t.Fatal(err)
				}
				current, version := engine.cast.token, engine.cast.playVersion
				input.Command, input.RelayMode = "setNext", "relay"
				result, err := engine.nativeCast(context.Background(), input)
				if err != nil || result.(map[string]any)["supported"] != false {
					t.Fatalf("unsupported=%v err=%v", result, err)
				}
				count := 0
				if mode == "relay" {
					count = 1
				}
				if engine.cast.token != current || !engine.cast.active || engine.cast.playVersion != version || engine.cast.mode != mode || engine.cast.nextToken != "" || len(engine.stream.sessions) != count || (engine.stream.lan != nil) != (mode == "relay") {
					t.Fatal("unsupported action damaged current session or leaked next token/LAN")
				}
			})
		}
	}
}

func TestCastSetNextRejectionKeepsPreviousNext(t *testing.T) {
	var reject atomic.Bool
	renderer := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		if reject.Load() && strings.Contains(request.Header.Get("SOAPACTION"), "#SetNextAVTransportURI") {
			castTestFault(writer, http.StatusInternalServerError, "501")
			return
		}
		_, _ = io.WriteString(writer, "<root/>")
	}))
	t.Cleanup(renderer.Close)
	device := castDevice{ID: renderer.URL, control: renderer.URL, service: "transport"}
	engine := castPlaybackTestEngine(t, device, ProviderMedia{URL: "https://media.example/next.mp4"})
	_, current := castStopTestSession(t, engine, device)
	input := castPlaybackTestInput(device)
	input.Command = "setNext"
	if _, err := engine.nativeCast(context.Background(), input); err != nil {
		t.Fatal(err)
	}
	previous := engine.cast.nextToken
	reject.Store(true)
	result, err := engine.nativeCast(context.Background(), input)
	if err != nil || result.(map[string]any)["supported"] != false || engine.cast.nextToken != previous || engine.cast.token != current || len(engine.stream.sessions) != 2 || engine.stream.sessions[previous] == nil {
		t.Fatalf("previous queue damaged: %v %v", result, err)
	}
}

func TestCastSetNextUsesLocalDownload(t *testing.T) {
	renderer := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) { _, _ = io.WriteString(writer, "<root/>") }))
	t.Cleanup(renderer.Close)
	device := castDevice{ID: renderer.URL, control: renderer.URL, service: "transport"}
	engine := castPlaybackTestEngine(t, device, ProviderMedia{})
	_, current := castStopTestSession(t, engine, device)
	input := castPlaybackTestInput(device)
	input.Command, input.Index, input.RelayMode = "setNext", 2, "auto"
	root := t.TempDir()
	if err := os.WriteFile(filepath.Join(root, "next.mp4"), []byte("abcdefgh"), 0600); err != nil {
		t.Fatal(err)
	}
	engine.downloads = &nativeDownloads{root: root, jobs: map[string]*nativeDownloadRecord{
		nativeDownloadID(input.Drama.ID, input.Index): {nativeDownloadJob: nativeDownloadJob{Drama: input.Drama, Index: input.Index, State: "completed"}, File: "next.mp4"},
	}}
	result, err := engine.nativeCast(context.Background(), input)
	if err != nil || result.(map[string]any)["mode"] != "relay" || engine.cast.token != current {
		t.Fatalf("local next=%v %v", result, err)
	}
	session := engine.stream.sessions[engine.cast.nextToken]
	if session == nil {
		t.Fatal("no local next session")
	}
	for _, asset := range session.assets {
		if asset.kind != "local_file" || asset.localFile != filepath.Join(root, "next.mp4") {
			t.Fatalf("local next asset=%+v", asset)
		}
	}
}

func TestCastStatusPromotesNextAndReleasesPreviousToken(t *testing.T) {
	for _, currentMode := range []string{"direct", "relay"} {
		for _, nextMode := range []string{"direct", "relay"} {
			t.Run(currentMode+"To"+nextMode, func(t *testing.T) {
				var track atomic.Value
				track.Store("")
				requests := make(chan castTestNextRequest, 1)
				renderer := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
					if strings.Contains(request.Header.Get("SOAPACTION"), "#SetNextAVTransportURI") {
						var body castTestNextRequest
						if err := xml.NewDecoder(request.Body).Decode(&body); err != nil {
							t.Error(err)
						}
						requests <- body
					}
					_, _ = io.WriteString(writer, "<root><CurrentTransportState>PLAYING</CurrentTransportState><RelTime>00:00:01</RelTime><TrackURI>"+castEscape(track.Load().(string))+"</TrackURI></root>")
				}))
				t.Cleanup(renderer.Close)
				device := castDevice{ID: renderer.URL, control: renderer.URL, service: "transport"}
				provider := &castMediaProvider{media: ProviderMedia{URL: "https://media.example/current.mp4"}}
				engine := castPlaybackTestEngineWithProvider(t, device, provider)
				input := castPlaybackTestInput(device)
				input.RelayMode = currentMode
				if _, err := engine.castPlay(context.Background(), input); err != nil {
					t.Fatal(err)
				}
				current := engine.cast.token
				provider.media = ProviderMedia{URL: "https://media.example/next.mp4"}
				input.Command, input.Index, input.RelayMode = "setNext", 2, nextMode
				if _, err := engine.nativeCast(context.Background(), input); err != nil {
					t.Fatal(err)
				}
				next := engine.cast.nextToken
				before, err := engine.castStatus(context.Background(), device)
				if err != nil || before["advancedToNext"] != false {
					t.Fatalf("next advanced before TrackURI matched: %v %v", before, err)
				}
				track.Store(castAwait(t, requests).URI)
				status, err := engine.castStatus(context.Background(), device)
				if err != nil {
					t.Fatal(err)
				}
				count := 0
				if nextMode == "relay" {
					count = 1
				}
				if status["advancedToNext"] != true || status["mode"] != nextMode || engine.cast.mode != nextMode || engine.cast.token != next || engine.cast.nextToken != "" || engine.cast.nextURI != "" || len(engine.stream.sessions) != count || (engine.stream.lan != nil) != (nextMode == "relay") {
					t.Fatalf("next promotion failed: %v", status)
				}
				after, err := engine.castStatus(context.Background(), device)
				if err != nil || after["advancedToNext"] != false {
					t.Fatalf("next advancement notified more than once: %v %v", after, err)
				}
				if current != "" && engine.stream.sessions[current] != nil {
					t.Fatal("previous token retained after transition")
				}
			})
		}
	}
}

func TestCastSetNextCanceledWithPlayback(t *testing.T) {
	for _, operation := range []string{"stop", "play", "release", "releaseToken"} {
		t.Run(operation, func(t *testing.T) {
			started := make(chan struct{}, 1)
			renderer := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
				_, _ = io.Copy(io.Discard, request.Body)
				if strings.Contains(request.Header.Get("SOAPACTION"), "#SetNextAVTransportURI") {
					started <- struct{}{}
					<-request.Context().Done()
					return
				}
				_, _ = io.WriteString(writer, "<root/>")
			}))
			t.Cleanup(renderer.Close)
			device := castDevice{ID: renderer.URL, control: renderer.URL, service: "transport"}
			engine := castPlaybackTestEngine(t, device, ProviderMedia{URL: "https://media.example/next.mp4"})
			_, token := castStopTestSession(t, engine, device)
			input := castPlaybackTestInput(device)
			input.Command = "setNext"
			done := make(chan error, 1)
			go func() { _, err := engine.nativeCast(context.Background(), input); done <- err }()
			castAwait(t, started)
			switch operation {
			case "release":
				engine.castRelease()
			case "releaseToken":
				engine.castReleaseToken(token)
			case "stop":
				if _, err := engine.nativeCast(context.Background(), nativeInput{Command: "stop"}); err != nil {
					t.Fatal(err)
				}
			case "play":
				if _, err := engine.castPlay(context.Background(), castPlaybackTestInput(device)); err != nil {
					t.Fatal(err)
				}
			}
			if err := castAwait(t, done); err == nil {
				t.Fatal("stale next request succeeded")
			}
			if engine.cast.nextToken != "" || engine.cast.nextCancel != nil {
				t.Fatal("stale next state retained")
			}
			if operation == "play" {
				if !engine.cast.active || len(engine.stream.sessions) != 1 || engine.stream.sessions[engine.cast.token] == nil {
					t.Fatal("stale next damaged replacement playback")
				}
			} else {
				castAssertStoppedSession(t, engine, token)
			}
		})
	}
}

func TestCastUDNDeduplicationAndDescription(t *testing.T) {
	description := strings.Replace(castTestDescription, "<friendlyName>", "<UDN> uuid:renderer-1 </UDN><friendlyName>", 1)
	renderer := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) { _, _ = io.WriteString(writer, description) }))
	defer renderer.Close()
	device, err := castDescribe(context.Background(), renderer.URL+"/description.xml")
	if err != nil || device.UDN != "uuid:renderer-1" {
		t.Fatalf("device=%+v err=%v", device, err)
	}
	engine := &nativeEngine{}
	engine.castRememberIfCurrent(0, device)
	alias := device
	alias.ID, alias.Name, alias.UDN = renderer.URL+"/desc.xml", "Updated", "UUID:RENDERER-1"
	engine.castRememberIfCurrent(0, alias)
	engine.castRememberIfCurrent(0, castDevice{ID: "legacy", Name: "Legacy"})
	engine.castRememberIfCurrent(0, castDevice{ID: "legacy", Name: "Legacy updated"})
	engine.castRememberIfCurrent(0, castDevice{ID: "other", Name: "Other"})
	items := engine.castDiscoverPoll()["items"].([]castDevice)
	if len(items) != 3 || len(engine.cast.devices) != 3 || engine.cast.devices[device.ID].ID != "" || engine.cast.devices[alias.ID].Name != "Updated" {
		t.Fatalf("UDN merge=%+v cache=%v", items, engine.cast.devices)
	}
	if len(castSortedDevices(map[string]castDevice{"one": device, "two": alias})) != 1 {
		t.Fatal("poll did not deduplicate existing aliases")
	}
}

func TestCastManualDevicesSurviveSearchAndHistoryProbe(t *testing.T) {
	renderer := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		if strings.HasSuffix(request.URL.Path, ".xml") {
			_, _ = io.WriteString(writer, strings.Replace(castTestDescription, "<friendlyName>", "<UDN>uuid:history</UDN><friendlyName>", 1))
			return
		}
		_, _ = io.WriteString(writer, "<root/>")
	}))
	t.Cleanup(renderer.Close)
	device, err := castDescribe(context.Background(), renderer.URL+"/description.xml")
	if err != nil {
		t.Fatal(err)
	}
	engine := castPlaybackTestEngine(t, device, ProviderMedia{URL: "https://media.example/video.mp4"})
	engine.cast.devices = map[string]castDevice{}
	var group sync.WaitGroup
	errors := make(chan error, 3)
	for _, input := range []nativeInput{{Command: "probeDevice", URL: device.ID}, {Command: "probeDevice", Address: device.ID}, {Command: "probeDevice", Device: device.ID}} {
		group.Add(1)
		go func(input nativeInput) {
			defer group.Done()
			_, err := engine.nativeCast(context.Background(), input)
			errors <- err
		}(input)
	}
	group.Wait()
	close(errors)
	for err := range errors {
		if err != nil {
			t.Fatal(err)
		}
	}
	if len(engine.cast.devices) != 1 || len(engine.cast.manualDevices) != 0 {
		t.Fatal("history probes did not register device or polluted manual devices")
	}
	input := castPlaybackTestInput(device)
	input.RelayMode = "auto"
	if _, err := engine.castPlay(context.Background(), input); err != nil {
		t.Fatalf("history click could not use probed device: %v", err)
	}
	engine.castRelease()
	engine.castRememberIfCurrent(engine.cast.discoverVersion, castDevice{ID: "ephemeral", Name: "Ephemeral"})
	engine.castDiscoverStart(context.Background())
	defer engine.castDiscoverStop()
	engine.castDiscoverStop()
	if items := engine.castDiscoverPoll()["items"].([]castDevice); len(items) != 0 {
		t.Fatalf("search retained automatic history as manual devices: %v", items)
	}
	if _, err := engine.nativeCast(context.Background(), nativeInput{Command: "addDevice", URL: device.ID}); err != nil {
		t.Fatal(err)
	}
	if len(engine.cast.manualDevices) != 1 {
		t.Fatal("explicit manual device was not remembered")
	}
	engine.castDiscoverStart(context.Background())
	engine.castDiscoverStop()
	items := engine.castDiscoverPoll()["items"].([]castDevice)
	if len(items) != 1 || items[0].ID != device.ID {
		t.Fatalf("search lost explicit manual device: %v", items)
	}
	engine.cast.mu.Lock()
	engine.cast.devices = map[string]castDevice{}
	engine.cast.mu.Unlock()
	if _, err := engine.castPlay(context.Background(), input); err != nil {
		t.Fatalf("manual history fallback failed: %v", err)
	}
}

func TestCastManualCandidatesIncludeCommonPorts(t *testing.T) {
	candidates, err := castManualCandidates("192.168.1.2")
	if err != nil {
		t.Fatal(err)
	}
	seen := map[string]bool{}
	for _, candidate := range candidates {
		if seen[candidate] {
			t.Fatalf("duplicate candidate=%s", candidate)
		}
		seen[candidate] = true
	}
	for _, port := range []int{49154, 38400, 52235, 25826, 8080, 9999, 1540} {
		for _, path := range []string{"/description.xml", "/desc.xml", "/rootDesc.xml", "/dlna/Render/desc.xml"} {
			candidate := fmt.Sprintf("http://192.168.1.2:%d%s", port, path)
			if !seen[candidate] {
				t.Errorf("missing candidate=%s", candidate)
			}
		}
	}
}

func TestCastInterfaceFilteringAndVPNWarning(t *testing.T) {
	flags := net.FlagUp | net.FlagMulticast
	physical := castNetworkInterface{name: "en0", flags: flags, ips: []net.IP{net.ParseIP("192.168.1.2"), net.ParseIP("2001:db8::1")}}
	interfaces := []castNetworkInterface{
		{name: "lo0", flags: flags | net.FlagLoopback, ips: []net.IP{net.ParseIP("127.0.0.1")}},
		{name: "down", flags: net.FlagMulticast, ips: []net.IP{net.ParseIP("192.168.2.2")}},
		{name: "nomulticast", flags: net.FlagUp, ips: []net.IP{net.ParseIP("192.168.3.2")}},
		physical,
	}
	for _, name := range []string{"utun0", "tun0", "tap0", "ppp0", "wg0", "tailscale0", "docker0", "veth0", "vmnet1"} {
		interfaces = append(interfaces, castNetworkInterface{name: name, flags: flags, ips: []net.IP{net.ParseIP("198.18.0.1")}})
	}
	ips := castDiscoveryIPs(interfaces)
	if len(ips) != 1 || !ips[0].Equal(physical.ips[0]) {
		t.Fatalf("SSDP bind IPs=%v", ips)
	}
	if castVPNWarning(physical.ips[0], interfaces, nil) {
		t.Fatal("normal LAN incorrectly warned")
	}
	for _, address := range []string{"198.18.0.1", "198.19.255.1", "100.64.0.1", "100.127.255.1"} {
		if !castVPNWarning(net.ParseIP(address), interfaces, nil) {
			t.Errorf("VPN IP not warned: %s", address)
		}
	}
	if !castVPNWarning(net.ParseIP("192.168.2.2"), interfaces[:3], nil) || castVPNWarning(net.ParseIP("192.168.1.2"), nil, nil) {
		t.Fatal("missing or unavailable interface information incorrectly warned")
	}
	if castInterfacePriority("en0") >= castInterfacePriority("virtual") {
		t.Fatal("physical interfaces not preferred")
	}
}

func TestCastResetNetworkPreservesActiveBrowserState(t *testing.T) {
	for _, mode := range []string{"direct", "relay"} {
		t.Run(mode, func(t *testing.T) {
			router := &proxyRouter{mode: "direct", systemRead: time.Now(), pacFailures: map[string]time.Time{"host": time.Now()}}
			d := &Downloader{proxyRouter: router}
			jar := d.browserCookies.jar("casttest")
			browser := &stubBrowserClient{}
			transport := newHuangguoBrowserTransport(&http.Transport{}, d)
			transport.clients["cast"] = browser
			d.client = &http.Client{Transport: transport}
			engine := &nativeEngine{downloader: d, cast: nativeCast{active: true, mode: mode}}
			engine.resetNetwork()
			if d.browserCookies.jar("casttest") != jar || transport.clients["cast"] != browser || browser.closed.Load() != 1 || router.systemRead.IsZero() || len(router.pacFailures) != 1 {
				t.Fatal("active cast network reset discarded cookies, browser clients or routes")
			}
			engine.cast.active = false
			engine.resetNetwork()
			if d.browserCookies.jar("casttest") == jar || len(transport.clients) != 0 || browser.closed.Load() != 2 || !router.systemRead.IsZero() {
				t.Fatal("inactive network reset did not clear state")
			}
		})
	}
}

func TestCastDirectCancellationDoesNotStartFallback(t *testing.T) {
	started := make(chan struct{}, 1)
	var attempts atomic.Int32
	renderer := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		_, _ = io.Copy(io.Discard, request.Body)
		if strings.Contains(request.Header.Get("SOAPACTION"), "#SetAVTransportURI") {
			attempts.Add(1)
			started <- struct{}{}
			<-request.Context().Done()
			return
		}
		_, _ = io.WriteString(writer, "<root/>")
	}))
	t.Cleanup(renderer.Close)
	device := castDevice{ID: renderer.URL, control: renderer.URL, service: "transport"}
	engine := castPlaybackTestEngine(t, device, ProviderMedia{URL: "https://media.example/video.mp4"})
	input := castPlaybackTestInput(device)
	input.RelayMode = "auto"
	done := make(chan error, 1)
	go func() { _, err := engine.castPlay(context.Background(), input); done <- err }()
	castAwait(t, started)
	if _, err := engine.nativeCast(context.Background(), nativeInput{Command: "stop"}); err != nil {
		t.Fatal(err)
	}
	if err := castAwait(t, done); err == nil {
		t.Fatal("canceled direct succeeded")
	}
	if attempts.Load() != 1 || engine.cast.active || len(engine.stream.sessions) != 0 || engine.stream.lan != nil {
		t.Fatal("canceled direct started or leaked fallback")
	}
}

func TestCastStatusDoesNotOpenLANForPendingDirectNext(t *testing.T) {
	renderer := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		_, _ = io.WriteString(writer, "<root><CurrentTransportState>PLAYING</CurrentTransportState><RelTime>00:00:01</RelTime></root>")
	}))
	t.Cleanup(renderer.Close)
	device := castDevice{ID: renderer.URL, control: renderer.URL, service: "transport"}
	engine := castPlaybackTestEngine(t, device, ProviderMedia{})
	engine.cast.active, engine.cast.mode = true, "direct"
	_, cancel := context.WithCancel(context.Background())
	engine.cast.nextCancel = cancel
	defer cancel()
	status, err := engine.castStatus(context.Background(), device)
	if err != nil || status["mode"] != "direct" || engine.stream.lan != nil {
		t.Fatalf("pending direct next opened LAN: status=%v err=%v", status, err)
	}
}

func TestCastFallbackRetriesRelayOnlyOnce(t *testing.T) {
	var attempts atomic.Int32
	renderer := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		if strings.Contains(request.Header.Get("SOAPACTION"), "#SetAVTransportURI") {
			attempts.Add(1)
			castTestFault(writer, http.StatusInternalServerError, "714")
			return
		}
		_, _ = io.WriteString(writer, "<root/>")
	}))
	t.Cleanup(renderer.Close)
	device := castDevice{ID: renderer.URL, control: renderer.URL, service: "transport"}
	engine := castPlaybackTestEngine(t, device, ProviderMedia{URL: "https://media.example/video.mp4"})
	input := castPlaybackTestInput(device)
	input.RelayMode = "auto"
	if _, err := engine.castPlay(context.Background(), input); err == nil {
		t.Fatal("both refused attempts unexpectedly succeeded")
	}
	if attempts.Load() != 2 {
		t.Fatalf("fallback attempts=%d", attempts.Load())
	}
	castAssertStoppedSession(t, engine, "")
	if len(engine.stream.sessions) != 0 {
		t.Fatal("failed fallback leaked a stream")
	}
}

func TestCastConcurrentSetNextKeepsNewestToken(t *testing.T) {
	started := make(chan struct{}, 1)
	var attempts atomic.Int32
	renderer := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		_, _ = io.Copy(io.Discard, request.Body)
		if strings.Contains(request.Header.Get("SOAPACTION"), "#SetNextAVTransportURI") && attempts.Add(1) == 1 {
			started <- struct{}{}
			<-request.Context().Done()
			return
		}
		_, _ = io.WriteString(writer, "<root/>")
	}))
	t.Cleanup(renderer.Close)
	device := castDevice{ID: renderer.URL, control: renderer.URL, service: "transport"}
	engine := castPlaybackTestEngine(t, device, ProviderMedia{URL: "https://media.example/next.mp4"})
	_, current := castStopTestSession(t, engine, device)
	input := castPlaybackTestInput(device)
	input.Command = "setNext"
	done := make(chan error, 1)
	go func() { _, err := engine.nativeCast(context.Background(), input); done <- err }()
	castAwait(t, started)
	result, err := engine.nativeCast(context.Background(), input)
	if err != nil || result.(map[string]any)["supported"] != true {
		t.Fatalf("replacement next=%v err=%v", result, err)
	}
	if err := castAwait(t, done); err == nil {
		t.Fatal("stale next succeeded")
	}
	if !engine.cast.active || engine.cast.token != current || engine.cast.nextToken == "" || engine.cast.nextToken == current || engine.cast.nextCancel != nil || len(engine.stream.sessions) != 2 || engine.stream.sessions[engine.cast.nextToken] == nil {
		t.Fatal("concurrent next damaged the current or newest token")
	}
}

func TestCastClockParsesMillisecondsExactly(t *testing.T) {
	for _, item := range []struct {
		clock string
		want  int64
	}{
		{"00:00:01.001", 1001}, {"0:00:01.0009", 1000}, {"00:00:01.1", 1100}, {"00:00:59.999", 59999}, {"2562047788015:12:55.807", 9223372036854775807},
	} {
		if got, valid := castParseClock(item.clock); !valid || got != item.want {
			t.Errorf("clock=%s got=%d valid=%v want=%d", item.clock, got, valid, item.want)
		}
	}
	if _, valid := castParseClock("2562047788015:12:55.808"); valid {
		t.Fatal("overflowing clock accepted")
	}
}

func TestCastDiscoveryFallbackWhenInterfacesUnavailable(t *testing.T) {
	physical := castNetworkInterface{name: "en0", flags: net.FlagUp | net.FlagMulticast, ips: []net.IP{net.ParseIP("192.168.1.2")}}
	vpn := castNetworkInterface{name: "utun0", flags: net.FlagUp | net.FlagMulticast, ips: []net.IP{net.ParseIP("198.18.0.1")}}
	for _, item := range []struct {
		name              string
		interfaces        []castNetworkInterface
		err               error
		ip                string
		wildcard, warning bool
	}{
		{name: "permissionDenied", err: fmt.Errorf("operation not permitted"), ip: "192.168.1.2", wildcard: true},
		{name: "emptyInterfaces", ip: "192.168.1.2", wildcard: true},
		{name: "emptySlice", interfaces: []castNetworkInterface{}, ip: "192.168.1.2", wildcard: true},
		{name: "physical", interfaces: []castNetworkInterface{physical}, ip: "192.168.1.2"},
		{name: "onlyVPN", interfaces: []castNetworkInterface{vpn}, ip: "198.18.0.1", wildcard: true, warning: true},
		{name: "knownNoPhysicalLAN", interfaces: []castNetworkInterface{vpn}, ip: "192.168.1.2", wildcard: true, warning: true},
		{name: "partialInterfacesOnError", interfaces: []castNetworkInterface{vpn}, err: fmt.Errorf("interface enumeration failed"), ip: "192.168.1.2", wildcard: true},
		{name: "benchmarkOnError", err: fmt.Errorf("operation not permitted"), ip: "198.19.0.1", wildcard: true, warning: true},
		{name: "CGNATOnError", err: fmt.Errorf("operation not permitted"), ip: "100.64.0.1", wildcard: true, warning: true},
		{name: "benchmarkWithoutInterfaces", ip: "198.18.0.1", wildcard: true, warning: true},
		{name: "CGNATWithoutInterfaces", ip: "100.127.255.1", wildcard: true, warning: true},
	} {
		t.Run(item.name, func(t *testing.T) {
			bind := castSearchBindings(item.interfaces)
			if len(bind) != 1 || (bind[0] == nil) != item.wildcard {
				t.Fatalf("SSDP bind=%v wildcard=%v", bind, item.wildcard)
			}
			if !item.wildcard && !bind[0].Equal(physical.ips[0]) {
				t.Fatalf("physical SSDP binding=%v", bind)
			}
			if warning := castVPNWarning(net.ParseIP(item.ip), item.interfaces, item.err); warning != item.warning {
				t.Fatalf("VPN warning=%v want=%v", warning, item.warning)
			}
		})
	}
}

func TestCastSetNextAutoRelayStrategy(t *testing.T) {
	for _, item := range []struct {
		name, currentMode, nextMode, code, mode string
		currentRefused, relayRefused            bool
		supported                               bool
		attempts                                int
	}{
		{name: "inheritDowngradedRelay", currentMode: "auto", currentRefused: true, supported: true, mode: "relay", attempts: 1},
		{name: "inheritRelay", currentMode: "relay", nextMode: "auto", supported: true, mode: "relay", attempts: 1},
		{name: "directOverride", currentMode: "relay", nextMode: "direct", supported: true, mode: "direct", attempts: 1},
		{name: "resource714", currentMode: "auto", nextMode: "auto", code: "714", supported: true, mode: "relay", attempts: 2},
		{name: "resource716", currentMode: "auto", code: "716", supported: true, mode: "relay", attempts: 2},
		{name: "invalidArgs402", currentMode: "auto", code: "402", supported: true, mode: "relay", attempts: 2},
		{name: "unsupported401", currentMode: "auto", code: "401", attempts: 1},
		{name: "unsupported501", currentMode: "auto", code: "501", attempts: 1},
		{name: "forcedDirectRefused", currentMode: "auto", nextMode: "direct", code: "714", attempts: 1},
		{name: "forcedRelay", currentMode: "auto", nextMode: "relay", supported: true, mode: "relay", attempts: 1},
		{name: "bothRefused", currentMode: "auto", code: "714", relayRefused: true, attempts: 2},
	} {
		t.Run(item.name, func(t *testing.T) {
			const currentRemote = "https://media.example/current.mp4"
			const remote = "https://media.example/next.mp4"
			var mu sync.Mutex
			var nextURIs []string
			renderer := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
				action := request.Header.Get("SOAPACTION")
				if strings.Contains(action, "#SetAVTransportURI") {
					var body struct {
						URI string `xml:"Body>SetAVTransportURI>CurrentURI"`
					}
					if err := xml.NewDecoder(request.Body).Decode(&body); err != nil {
						t.Error(err)
					}
					if item.currentRefused && body.URI == currentRemote {
						castTestFault(writer, http.StatusInternalServerError, "714")
						return
					}
				}
				if strings.Contains(action, "#SetNextAVTransportURI") {
					var body castTestNextRequest
					if err := xml.NewDecoder(request.Body).Decode(&body); err != nil {
						t.Error(err)
					}
					mu.Lock()
					nextURIs = append(nextURIs, body.URI)
					mu.Unlock()
					if item.code != "" && (body.URI == remote || item.relayRefused) {
						castTestFault(writer, http.StatusInternalServerError, item.code)
						return
					}
				}
				_, _ = io.WriteString(writer, "<root/>")
			}))
			t.Cleanup(renderer.Close)
			device := castDevice{ID: renderer.URL, control: renderer.URL, service: "transport"}
			provider := &castMediaProvider{media: ProviderMedia{URL: currentRemote}}
			engine := castPlaybackTestEngineWithProvider(t, device, provider)
			input := castPlaybackTestInput(device)
			input.RelayMode = item.currentMode
			if _, err := engine.castPlay(context.Background(), input); err != nil {
				t.Fatal(err)
			}
			current, version, currentMode := engine.cast.token, engine.cast.playVersion, engine.cast.mode
			provider.media = ProviderMedia{URL: remote}
			input.Command, input.Index, input.RelayMode = "setNext", 2, item.nextMode
			result, err := engine.nativeCast(context.Background(), input)
			if err != nil || result.(map[string]any)["supported"] != item.supported {
				t.Fatalf("next=%v err=%v", result, err)
			}
			mu.Lock()
			uris := append([]string(nil), nextURIs...)
			mu.Unlock()
			if len(uris) != item.attempts {
				t.Fatalf("URI attempts=%v", uris)
			}
			if item.attempts == 2 && (uris[0] != remote || uris[1] == remote) {
				t.Fatalf("direct-to-relay retry=%v", uris)
			}
			if item.supported && (result.(map[string]any)["mode"] != item.mode || engine.cast.nextMode != item.mode) {
				t.Fatalf("next mode=%v stored=%s", result, engine.cast.nextMode)
			}
			if (item.currentRefused || item.name == "inheritRelay") && uris[0] == remote {
				t.Fatal("automatic next ignored current relay mode")
			}
			if !engine.cast.active || engine.cast.token != current || engine.cast.playVersion != version || engine.cast.mode != currentMode {
				t.Fatal("next strategy changed current playback")
			}
			count := 0
			if currentMode == "relay" {
				count++
			}
			if item.supported && item.mode == "relay" {
				count++
			}
			engine.stream.mu.Lock()
			sessions := len(engine.stream.sessions)
			engine.stream.mu.Unlock()
			engine.stream.lanMu.Lock()
			lanOpen := engine.stream.lan != nil
			engine.stream.lanMu.Unlock()
			if sessions != count || lanOpen != (count > 0) {
				t.Fatalf("next leaked resources: sessions=%d want=%d LAN=%v", sessions, count, lanOpen)
			}
			if !item.supported && (engine.cast.nextToken != "" || engine.cast.nextURI != "") {
				t.Fatal("unsupported next retained queued state")
			}
		})
	}
}

func TestStreamLANLifecycleDoesNotLockSessions(t *testing.T) {
	stream, err := newNativeStreamServer(&Downloader{})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { stream.lanClose(); _ = stream.server.Close() })
	stream.lanListen = "127.0.0.1:0"
	for _, phase := range []string{"start", "probe", "close"} {
		t.Run(phase, func(t *testing.T) {
			done := make(chan error, 1)
			stream.mu.Lock()
			go func() {
				if phase == "close" {
					stream.lanClose()
					done <- nil
					return
				}
				done <- stream.ensureLAN(context.Background())
			}()
			blocked := false
			select {
			case err = <-done:
			case <-time.After(time.Second):
				blocked = true
			}
			stream.mu.Unlock()
			if blocked {
				castAwait(t, done)
				t.Fatal("LAN lifecycle waited for stream session lock")
			}
			if err != nil {
				t.Fatal(err)
			}
		})
	}
}

func TestStreamDLNAHeaderCaseOnWire(t *testing.T) {
	stream, err := newNativeStreamServer(&Downloader{})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { stream.lanClose(); _ = stream.server.Close() })
	stream.lanListen = "127.0.0.1:0"
	file := filepath.Join(t.TempDir(), "media.mp4")
	if err := os.WriteFile(file, []byte("abcdefgh"), 0600); err != nil {
		t.Fatal(err)
	}
	local, token := stream.nativeOpenLocalFile("casttest", file)
	defer stream.nativeRelease(token)
	origin, err := stream.lanOrigin("127.0.0.1:9")
	if err != nil {
		t.Fatal(err)
	}
	for _, method := range []string{http.MethodGet, http.MethodHead} {
		t.Run(method, func(t *testing.T) {
			request := httptest.NewRequest(method, local, nil)
			request.Header.Set("Range", "bytes=2-5")
			recorder := httptest.NewRecorder()
			stream.nativeServe(recorder, request)
			for name, value := range map[string]string{"transferMode.dlna.org": "Streaming", "contentFeatures.dlna.org": "DLNA.ORG_OP=01;DLNA.ORG_CI=0;DLNA.ORG_FLAGS=01700000000000000000000000000000"} {
				if values := recorder.Header()[name]; len(values) != 1 || values[0] != value {
					t.Fatalf("header %s=%v", name, values)
				}
			}
			host := strings.TrimPrefix(origin, "http://")
			dialer := net.Dialer{Timeout: time.Second}
			conn, err := dialer.DialContext(context.Background(), "tcp4", host)
			if err != nil {
				t.Fatal(err)
			}
			defer conn.Close()
			_ = conn.SetDeadline(time.Now().Add(2 * time.Second))
			path := strings.TrimPrefix(local, stream.address)
			if _, err := fmt.Fprintf(conn, "%s %s HTTP/1.1\r\nHost: %s\r\nRange: bytes=2-5\r\ngetcontentFeatures.dlna.org: 1\r\nConnection: close\r\n\r\n", method, path, host); err != nil {
				t.Fatal(err)
			}
			body, err := io.ReadAll(conn)
			if err != nil {
				t.Fatal(err)
			}
			headers, _, _ := strings.Cut(string(body), "\r\n\r\n")
			if !strings.HasPrefix(headers, "HTTP/1.1 206 ") || !strings.Contains(headers, "\r\ntransferMode.dlna.org: Streaming") || !strings.Contains(headers, "\r\ncontentFeatures.dlna.org: DLNA.ORG_OP=01;DLNA.ORG_CI=0;DLNA.ORG_FLAGS=01700000000000000000000000000000") {
				t.Fatalf("wire headers changed case: %s", headers)
			}
		})
	}
}

type castResetLockProbe struct{ check func() }

func (probe *castResetLockProbe) RoundTrip(*http.Request) (*http.Response, error) {
	return nil, fmt.Errorf("unused")
}
func (probe *castResetLockProbe) CloseIdleConnections() { probe.check() }

func TestCastResetNetworkReleasesCastLockBeforeClosingIdle(t *testing.T) {
	for _, active := range []bool{false, true} {
		t.Run(fmt.Sprint(active), func(t *testing.T) {
			engine := &nativeEngine{cast: nativeCast{active: active}}
			checks := 0
			probe := &castResetLockProbe{check: func() {
				checks++
				if !engine.cast.mu.TryLock() {
					t.Error("network cleanup retained cast lock")
					return
				}
				engine.cast.mu.Unlock()
			}}
			engine.downloader = &Downloader{client: &http.Client{Transport: probe}}
			engine.resetNetwork()
			if checks != 1 {
				t.Fatalf("idle cleanup checks=%d", checks)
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

func TestCastSetNextRejectsSameURIAndTracksGeneration(t *testing.T) {
	const firstURL = "https://media.example/same.mp4"
	const secondURL = "https://media.example/next.mp4"
	var mu sync.Mutex
	trackURI := firstURL
	nextCalls := 0
	renderer := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		action := request.Header.Get("SOAPACTION")
		mu.Lock()
		defer mu.Unlock()
		switch {
		case strings.HasSuffix(action, "#SetNextAVTransportURI\""):
			nextCalls++
			_, _ = io.WriteString(writer, "<root/>")
		case strings.HasSuffix(action, "#GetTransportInfo\""):
			_, _ = io.WriteString(writer, "<root><CurrentTransportState>PLAYING</CurrentTransportState></root>")
		case strings.HasSuffix(action, "#GetPositionInfo\""):
			_, _ = io.WriteString(writer, "<root><RelTime>00:00:10</RelTime><TrackDuration>00:01:00</TrackDuration><TrackURI>"+trackURI+"</TrackURI></root>")
		default:
			_, _ = io.WriteString(writer, "<root/>")
		}
	}))
	t.Cleanup(renderer.Close)
	device := castDevice{ID: renderer.URL, control: renderer.URL, service: "transport", Name: "TV"}
	provider := &castMediaProvider{media: ProviderMedia{URL: firstURL}}
	engine := castPlaybackTestEngineWithProvider(t, device, provider)
	input := castPlaybackTestInput(device)
	input.RelayMode = "direct"
	if _, err := engine.castPlay(context.Background(), input); err != nil {
		t.Fatal(err)
	}
	sameResult, err := engine.castSetNext(context.Background(), input)
	if err != nil {
		t.Fatal(err)
	}
	if sameResult.(map[string]any)["supported"] != false || nextCalls != 0 {
		t.Fatalf("same URI setNext=%v nextCalls=%d", sameResult, nextCalls)
	}
	provider.media = ProviderMedia{URL: secondURL}
	input.Index = 2
	nextResult, err := engine.castSetNext(context.Background(), input)
	if err != nil || nextResult.(map[string]any)["supported"] != true {
		t.Fatalf("next=%v err=%v", nextResult, err)
	}
	mu.Lock()
	trackURI = secondURL
	mu.Unlock()
	status, err := engine.castStatus(context.Background(), device)
	if err != nil {
		t.Fatal(err)
	}
	if status["advancedToNext"] != true || status["trackGeneration"] != uint64(2) {
		t.Fatalf("status=%v", status)
	}
	repeat, err := engine.castStatus(context.Background(), device)
	if err != nil {
		t.Fatal(err)
	}
	if repeat["advancedToNext"] != false || repeat["trackGeneration"] != uint64(2) {
		t.Fatalf("repeat=%v", repeat)
	}
}

func TestCastDirectModeSkipsLocalDownload(t *testing.T) {
	root := t.TempDir()
	if err := os.WriteFile(filepath.Join(root, "ep1.mp4"), []byte("local-data"), 0o600); err != nil {
		t.Fatal(err)
	}
	const remote = "https://media.example/remote.mp4"
	var gotURI string
	renderer := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		if strings.HasSuffix(request.Header.Get("SOAPACTION"), "#SetAVTransportURI\"") {
			var body struct {
				URI string `xml:"Body>SetAVTransportURI>CurrentURI"`
			}
			_ = xml.NewDecoder(request.Body).Decode(&body)
			gotURI = body.URI
		}
		_, _ = io.WriteString(writer, "<root/>")
	}))
	t.Cleanup(renderer.Close)
	device := castDevice{ID: renderer.URL, control: renderer.URL, service: "transport", Name: "TV"}
	engine := castPlaybackTestEngine(t, device, ProviderMedia{URL: remote})
	input := castPlaybackTestInput(device)
	input.RelayMode = "direct"
	engine.downloads = &nativeDownloads{
		root: root,
		jobs: map[string]*nativeDownloadRecord{
			nativeDownloadID(input.Drama.ID, input.Index): {
				nativeDownloadJob: nativeDownloadJob{Drama: input.Drama, Index: input.Index, State: "completed"},
				File:              "ep1.mp4",
			},
		},
	}
	result, err := engine.castPlay(context.Background(), input)
	if err != nil {
		t.Fatal(err)
	}
	if result.(map[string]any)["mode"] != "direct" || gotURI != remote {
		t.Fatalf("direct mode used local file: result=%v uri=%s", result, gotURI)
	}
}

func TestCastPlayNetworkErrorDoesNotFallbackToRelay(t *testing.T) {
	closed := httptest.NewServer(http.HandlerFunc(func(http.ResponseWriter, *http.Request) {}))
	closedURL := closed.URL
	closed.Close()
	device := castDevice{ID: closedURL, control: closedURL, service: "transport", Name: "TV"}
	engine := castPlaybackTestEngine(t, device, ProviderMedia{URL: "https://media.example/video.mp4"})
	engine.stream = nil
	input := castPlaybackTestInput(device)
	input.RelayMode = "auto"
	if _, err := engine.castPlay(context.Background(), input); err == nil {
		t.Fatal("expected network error")
	}
	if engine.stream != nil || engine.cast.active {
		t.Fatal("network error unexpectedly created relay or retained active session")
	}
}

func TestCastStatusReportsLANPortChange(t *testing.T) {
	renderer := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		_, _ = io.WriteString(writer, "<root><CurrentTransportState>PLAYING</CurrentTransportState><RelTime>00:00:05</RelTime></root>")
	}))
	t.Cleanup(renderer.Close)
	device := castDevice{ID: renderer.URL, control: renderer.URL, service: "transport", Name: "TV"}
	engine := castPlaybackTestEngine(t, device, ProviderMedia{URL: "https://media.example/video.mp4"})
	input := castPlaybackTestInput(device)
	input.RelayMode = "relay"
	if _, err := engine.castPlay(context.Background(), input); err != nil {
		t.Fatal(err)
	}
	oldPort := engine.cast.lanPort
	if oldPort == 0 {
		t.Fatal("expected active lanPort")
	}
	engine.stream.lanClose()
	occupied, err := net.Listen("tcp4", fmt.Sprintf("127.0.0.1:%d", oldPort))
	if err != nil {
		t.Fatal(err)
	}
	defer occupied.Close()
	if _, err := engine.castStatus(context.Background(), device); err == nil || !strings.Contains(err.Error(), "端口已变更") {
		t.Fatalf("expected port change error, got %v", err)
	}
}

func TestCastResponseValuesCaseInsensitiveAndFallback(t *testing.T) {
	renderer := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		_, _ = io.WriteString(writer, `<s:envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/"><s:body><u:CustomPositionReply xmlns:u="transport"><RelTime>00:00:42</RelTime></u:CustomPositionReply></s:body></s:envelope>`)
	}))
	defer renderer.Close()
	values, err := castInvokeService(context.Background(), renderer.URL, "transport", "TV", "GetPositionInfo")
	if err != nil {
		t.Fatal(err)
	}
	if values["RelTime"] != "00:00:42" {
		t.Fatalf("RelTime=%q", values["RelTime"])
	}
}
