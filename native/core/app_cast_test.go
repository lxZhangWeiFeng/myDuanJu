package core

import (
	"context"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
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
		*calls = append(*calls, action+"\n"+string(body))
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
	if !strings.Contains(seek, "#Seek") || !strings.Contains(seek, "<Unit>REL_TIME</Unit><Target>1:02:05</Target>") {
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
