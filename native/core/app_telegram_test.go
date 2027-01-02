package core

import (
	"archive/zip"
	"bufio"
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"reflect"
	"runtime"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/gotd/td/bin"
	"github.com/gotd/td/session"
	"github.com/gotd/td/telegram/auth"
	"github.com/gotd/td/telegram/auth/qrlogin"
	"github.com/gotd/td/tg"
	"github.com/gotd/td/tgerr"
)

type telegramTestInvoker func(context.Context, bin.Encoder, bin.Decoder) error

func (invoke telegramTestInvoker) Invoke(ctx context.Context, input bin.Encoder, output bin.Decoder) error {
	return invoke(ctx, input, output)
}

func telegramTestManager(t *testing.T) *telegramManager {
	t.Helper()
	engine := &nativeEngine{directory: t.TempDir(), cacheDirectory: t.TempDir(), downloader: &Downloader{proxyRouter: &proxyRouter{mode: "direct"}}, downloads: &nativeDownloads{root: t.TempDir()}}
	manager, err := newTelegramManager(engine)
	if err != nil {
		t.Fatal(err)
	}
	engine.telegram = manager
	t.Cleanup(func() {
		manager.stop()
		_ = manager.media.clear()
		if engine.stream != nil {
			engine.stream.listenerMu.Lock()
			_ = engine.stream.server.Close()
			engine.stream.listenerMu.Unlock()
		}
	})
	return manager
}

func telegramTestRun(t *testing.T, manager *telegramManager, invoke telegramTestInvoker) *telegramRun {
	t.Helper()
	ctx, cancel := context.WithCancel(context.Background())
	run := &telegramRun{ctx: ctx, cancel: cancel, ready: make(chan struct{}), done: make(chan struct{}), api: tg.NewClient(invoke)}
	close(run.ready)
	go func() { <-ctx.Done(); close(run.done) }()
	manager.mu.Lock()
	manager.run = run
	manager.credentials = telegramCredentials{APIID: 1, APIHash: strings.Repeat("a", 32)}
	manager.status = telegramAuthStatus{State: "authorized", Configured: true, Connected: true}
	manager.mu.Unlock()
	run.qr = qrlogin.NewQR(run.api, 1, strings.Repeat("a", 32), qrlogin.Options{})
	return run
}

func TestTelegramCredentialsAndPrivateStorage(t *testing.T) {
	manager := telegramTestManager(t)
	ctx := context.Background()
	if status := manager.statusResult(ctx); status.State != "unconfigured" || status.Configured {
		t.Fatalf("status=%+v", status)
	}
	for _, credentials := range []telegramCredentials{{}, {APIID: -1, APIHash: strings.Repeat("a", 32)}, {APIID: 1, APIHash: "short"}, {APIID: 1, APIHash: strings.Repeat("g", 32)}} {
		if credentials.validate() == nil {
			t.Fatalf("accepted %+v", credentials)
		}
	}
	input := nativeInput{APIID: 1, APIHash: strings.Repeat("A", 32)}
	status, err := manager.saveCredentials(input)
	if err != nil || status.State != "logged_out" || !status.Configured {
		t.Fatalf("status=%+v err=%v", status, err)
	}
	loaded, err := telegramLoadCredentials(manager.directory)
	if err != nil || loaded.APIHash != strings.Repeat("a", 32) {
		t.Fatalf("loaded=%+v err=%v", loaded, err)
	}
	payload := []byte("test-session-private-data")
	if err := manager.storage.StoreSession(ctx, payload); err != nil {
		t.Fatal(err)
	}
	if data, err := manager.storage.LoadSession(ctx); err != nil || !bytes.Equal(data, payload) {
		t.Fatalf("session=%q err=%v", data, err)
	}
	for _, name := range []string{manager.directory, filepath.Join(manager.directory, "credentials.json"), manager.storage.path} {
		info, err := os.Stat(name)
		if err != nil {
			t.Fatal(err)
		}
		expected := os.FileMode(0600)
		if info.IsDir() {
			expected = 0700
		}
		if runtime.GOOS != "windows" && info.Mode().Perm() != expected {
			t.Fatalf("permissions %s = %o", name, info.Mode().Perm())
		}
	}
	reloaded, err := newTelegramManager(manager.engine)
	if err != nil {
		t.Fatal(err)
	}
	defer reloaded.media.cancel()
	if !reloaded.snapshot().Configured {
		t.Fatal("credentials not restored")
	}
	if data, err := reloaded.storage.LoadSession(ctx); err != nil || !bytes.Equal(data, payload) {
		t.Fatalf("restore=%q err=%v", data, err)
	}
	canceled, cancel := context.WithCancel(ctx)
	cancel()
	if err := manager.storage.StoreSession(canceled, []byte("invalid")); !errors.Is(err, context.Canceled) {
		t.Fatal(err)
	}
	if err := manager.storage.clear(); err != nil {
		t.Fatal(err)
	}
	if _, err := manager.storage.LoadSession(ctx); !errors.Is(err, session.ErrNotFound) {
		t.Fatalf("load after clear=%v", err)
	}
	status, err = manager.saveCredentials(nativeInput{Clear: true})
	if err != nil || status.Configured || status.State != "unconfigured" {
		t.Fatalf("clear=%+v err=%v", status, err)
	}
	if _, err := os.Stat(filepath.Join(manager.directory, "credentials.json")); !os.IsNotExist(err) {
		t.Fatal(err)
	}
}

func TestTelegramStorageRejectsSymlinkAndMalformedCredentials(t *testing.T) {
	directory := t.TempDir()
	secret := filepath.Join(directory, "other")
	if err := os.WriteFile(secret, []byte("other"), 0600); err != nil {
		t.Fatal(err)
	}
	link := filepath.Join(directory, "session.json")
	if err := os.Symlink(secret, link); err != nil {
		t.Skip(err)
	}
	if _, err := telegramPrivateRead(link, 1024); err == nil {
		t.Fatal("read symlink")
	}
	if err := os.WriteFile(filepath.Join(directory, "credentials.json"), []byte("{"), 0600); err != nil {
		t.Fatal(err)
	}
	if _, err := telegramLoadCredentials(directory); err == nil {
		t.Fatal("accepted malformed credentials")
	}
}

func TestTelegramCorruptCredentialsAllowEngineStartupAndReset(t *testing.T) {
	for _, test := range []struct {
		name, data string
	}{{"truncated", `{"apiId":1,`}, {"partial", `{"apiId":1,"apiHash":123}`}, {"invalid", `{"apiId":1,"apiHash":"invalid"}`}} {
		t.Run(test.name, func(t *testing.T) {
			directory := t.TempDir()
			file := filepath.Join(directory, "telegram", "credentials.json")
			if err := telegramPrivateWrite(file, []byte(test.data)); err != nil {
				t.Fatal(err)
			}
			engine, err := newNativeEngine(directory, t.TempDir(), t.TempDir())
			if err != nil {
				t.Fatalf("engine startup failed: %v", err)
			}
			defer engine.store.close()
			manager := engine.telegram
			defer manager.media.cancel()
			defer manager.stop()
			status := manager.statusResult(context.Background())
			if status.State != "error" || status.Configured || status.Error == "" || manager.run != nil || manager.credentials != (telegramCredentials{}) {
				t.Fatalf("status=%+v credentials=%+v", status, manager.credentials)
			}
			if data, err := os.ReadFile(file); err != nil || string(data) != test.data {
				t.Fatalf("corrupt credentials changed: %q err=%v", data, err)
			}
			status, err = manager.saveCredentials(nativeInput{APIID: 1, APIHash: strings.Repeat("a", 32)})
			if err != nil || status.State != "logged_out" || !status.Configured || status.Error != "" {
				t.Fatalf("reset status=%+v err=%v", status, err)
			}
			credentials, err := telegramLoadCredentials(manager.directory)
			if err != nil || credentials != manager.credentials {
				t.Fatalf("reset credentials=%+v err=%v", credentials, err)
			}
		})
	}
}

func TestTelegramProxyCONNECTRoutingAndCancellation(t *testing.T) {
	var authenticated atomic.Bool
	proxyServer := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		if request.Method != http.MethodConnect || request.Host != "149.154.167.50:443" {
			t.Errorf("CONNECT=%s %s", request.Method, request.Host)
			writer.WriteHeader(400)
			return
		}
		authenticated.Store(request.Header.Get("Proxy-Authorization") == "Basic "+base64.StdEncoding.EncodeToString([]byte("user:pass")))
		conn, buffer, err := writer.(http.Hijacker).Hijack()
		if err != nil {
			t.Error(err)
			return
		}
		defer conn.Close()
		if _, err := buffer.WriteString("HTTP/1.1 200 Connection Established\r\n\r\nhello"); err != nil {
			return
		}
		if err := buffer.Flush(); err != nil {
			return
		}
		_, _ = io.Copy(io.Discard, conn)
	}))
	defer proxyServer.Close()
	address, _ := url.Parse(proxyServer.URL)
	address.User = url.UserPassword("user", "pass")
	router := &proxyRouter{mode: "direct", sources: map[string]proxyRoute{"telegram": {mode: "manual", manual: address}}}
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	conn, err := telegramDial(router)(ctx, "tcp", "149.154.167.50:443")
	if err != nil {
		t.Fatal(err)
	}
	data := make([]byte, 5)
	if _, err := io.ReadFull(conn, data); err != nil {
		t.Fatal(err)
	}
	_ = conn.Close()
	if string(data) != "hello" || !authenticated.Load() {
		t.Fatalf("data=%q auth=%v", data, authenticated.Load())
	}
	request, _ := http.NewRequestWithContext(withProxySource(ctx, "another"), http.MethodGet, "https://149.154.167.50", nil)
	if route, err := router.proxy(request); err != nil || route != nil {
		t.Fatalf("other source route=%v err=%v", route, err)
	}
	blocked := make(chan struct{})
	exited := make(chan struct{})
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	go func() {
		defer close(exited)
		conn, err := listener.Accept()
		if err != nil {
			return
		}
		defer conn.Close()
		request, err := http.ReadRequest(bufio.NewReader(conn))
		if err != nil {
			return
		}
		_ = request.Body.Close()
		close(blocked)
		_, _ = io.Copy(io.Discard, conn)
	}()
	address, _ = url.Parse("http://" + listener.Addr().String())
	router.sources["telegram"] = proxyRoute{mode: "manual", manual: address}
	work, stop := context.WithCancel(context.Background())
	done := make(chan error, 1)
	go func() {
		conn, err := telegramDial(router)(work, "tcp", "149.154.167.50:443")
		if conn != nil {
			_ = conn.Close()
		}
		done <- err
	}()
	select {
	case <-blocked:
	case <-time.After(3 * time.Second):
		t.Fatal("CONNECT never started")
	}
	stop()
	select {
	case err := <-done:
		if err == nil {
			t.Fatal("canceled CONNECT succeeded")
		}
	case <-time.After(3 * time.Second):
		t.Fatal("CONNECT cancellation hung")
	}
	select {
	case <-exited:
	case <-time.After(3 * time.Second):
		t.Fatal("CONNECT leaked connection")
	}
}

func TestTelegramSOCKSProxyAuthenticationAndDirect(t *testing.T) {
	for _, scheme := range []string{"socks5", "socks5h"} {
		t.Run(scheme, func(t *testing.T) {
			listener, err := net.Listen("tcp", "127.0.0.1:0")
			if err != nil {
				t.Fatal(err)
			}
			defer listener.Close()
			verified := make(chan error, 1)
			go func() {
				conn, err := listener.Accept()
				if err != nil {
					verified <- err
					return
				}
				defer conn.Close()
				_ = conn.SetDeadline(time.Now().Add(3 * time.Second))
				reader := bufio.NewReader(conn)
				header := make([]byte, 2)
				if _, err := io.ReadFull(reader, header); err != nil {
					verified <- err
					return
				}
				methods := make([]byte, int(header[1]))
				_, _ = io.ReadFull(reader, methods)
				_, _ = conn.Write([]byte{5, 2})
				if _, err := io.ReadFull(reader, header); err != nil {
					verified <- err
					return
				}
				user := make([]byte, int(header[1]))
				_, _ = io.ReadFull(reader, user)
				length, _ := reader.ReadByte()
				password := make([]byte, int(length))
				_, _ = io.ReadFull(reader, password)
				if string(user) != "u" || string(password) != "p" {
					verified <- errors.New("SOCKS auth mismatch")
					return
				}
				_, _ = conn.Write([]byte{1, 0})
				request := make([]byte, 4)
				if _, err := io.ReadFull(reader, request); err != nil {
					verified <- err
					return
				}
				if request[3] != 3 {
					verified <- fmt.Errorf("expected remote DNS, got %d", request[3])
					return
				}
				length, _ = reader.ReadByte()
				host := make([]byte, int(length))
				_, _ = io.ReadFull(reader, host)
				port := make([]byte, 2)
				_, _ = io.ReadFull(reader, port)
				if string(host) != "dc.telegram.test" {
					verified <- fmt.Errorf("host=%q", host)
					return
				}
				_, _ = conn.Write([]byte{5, 0, 0, 1, 127, 0, 0, 1, 1, 187})
				verified <- nil
			}()
			address, _ := url.Parse(scheme + "://u:p@" + listener.Addr().String())
			router := &proxyRouter{mode: "direct", sources: map[string]proxyRoute{"telegram": {mode: "manual", manual: address}}}
			ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
			defer cancel()
			conn, err := telegramDial(router)(ctx, "tcp", "dc.telegram.test:443")
			if err != nil {
				t.Fatal(err)
			}
			_ = conn.Close()
			if err := <-verified; err != nil {
				t.Fatal(err)
			}
		})
	}
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	go func() {
		conn, err := listener.Accept()
		if err == nil {
			_ = conn.Close()
		}
	}()
	conn, err := telegramDial(&proxyRouter{mode: "direct"})(context.Background(), "tcp", listener.Addr().String())
	if err != nil {
		t.Fatal(err)
	}
	_ = conn.Close()
}

func TestTelegramEntitiesPreserveUTF16AndAlbumCaptions(t *testing.T) {
	text := "😀中文 #标签 link"
	entities := []tg.MessageEntityClass{&tg.MessageEntityItalic{Offset: -1, Length: 1}, &tg.MessageEntityBold{Offset: 2, Length: 2}, &tg.MessageEntityTextURL{Offset: 9, Length: 4, URL: "https://example.com"}, &tg.MessageEntityItalic{Offset: 99, Length: 1}, &tg.MessageEntityPre{Offset: 2, Length: 2, Language: "go"}, &tg.MessageEntitySpoiler{Offset: 2, Length: 2}, &tg.MessageEntityItalic{Offset: 2, Length: -1}, &tg.MessageEntityItalic{Offset: 2, Length: int(^uint(0) >> 1)}, &tg.MessageEntityBlockquote{Offset: 2, Length: 2, Collapsed: true}}
	parsed := telegramParseEntities(text, entities)
	if len(parsed) != 5 || parsed[0].Offset != 2 || parsed[1].URL != "https://example.com" || parsed[2].Language != "go" || !parsed[4].Collapsed {
		t.Fatalf("entities=%+v", parsed)
	}
	input := []telegramMessage{{ID: 12, ChannelID: 1, GroupedID: 7, Text: "😀", Entities: []telegramEntity{{Type: "italic", Length: 2}}, MessageIDs: []int{12}, Media: []telegramMedia{{Kind: "photo"}}}, {ID: 11, ChannelID: 1, GroupedID: 7, Text: "中文", Entities: []telegramEntity{{Type: "bold", Length: 2}}, MessageIDs: []int{11}, Media: []telegramMedia{{Kind: "video"}}}, {ID: 10, ChannelID: 1, Text: "gap"}, {ID: 9, ChannelID: 1, GroupedID: 7, Text: "separate", MessageIDs: []int{9}}, {ID: 8, ChannelID: 2, GroupedID: 7, Text: "other channel"}}
	albums := telegramMergeAlbums(input)
	if len(albums) != 3 || albums[0].ID != 12 || len(albums[0].Media) != 2 || albums[0].Media[0].Kind != "video" || albums[0].Media[1].Kind != "photo" || albums[0].Text != "separate\n中文\n😀" || !reflect.DeepEqual(albums[0].Entities, []telegramEntity{{Type: "bold", Offset: 9, Length: 2}, {Type: "italic", Offset: 12, Length: 2}}) || !reflect.DeepEqual(albums[0].MessageIDs, []int{9, 11, 12}) {
		t.Fatalf("albums=%+v", albums)
	}
	if input[0].Text != "😀" || input[0].Media[0].Kind != "photo" || input[0].Entities[0].Offset != 0 {
		t.Fatal("album merge mutated input")
	}
	ascending := telegramMergeAlbums([]telegramMessage{input[3], input[1], input[0]})
	if len(ascending) != 1 || !reflect.DeepEqual(ascending[0], albums[0]) {
		t.Fatalf("ascending=%+v descending=%+v", ascending, albums)
	}
}

func TestTelegramTargetsAndFilters(t *testing.T) {
	for _, target := range []string{"@test_channel", "https://t.me/test_channel", "t.me/s/test_channel", "https://telegram.me/test_channel", "telegram.me/s/test_channel"} {
		name, invite, err := telegramParseTarget(target)
		if err != nil || name != "test_channel" || invite != "" {
			t.Fatalf("target=%q name=%q invite=%q err=%v", target, name, invite, err)
		}
	}
	for _, target := range []string{"https://t.me/+abcdefgh_123", "https://t.me/joinchat/abcdefgh_123", "https://telegram.me/+abcdefgh_123", "telegram.me/joinchat/abcdefgh_123"} {
		_, invite, err := telegramParseTarget(target)
		if err != nil || invite != "abcdefgh_123" {
			t.Fatalf("invite=%q err=%v", invite, err)
		}
	}
	for _, target := range []string{"https://evil.test/test_channel", "https://t.me.evil.test/test_channel", "https://telegram.me.evil.test/test_channel", "https://u@telegram.me/test_channel", "https://t.me/+bad", "https://t.me/test_channel/123", "https://u@t.me/test_channel", "https://t.me/test_channel?next=evil", "a"} {
		if _, _, err := telegramParseTarget(target); err == nil {
			t.Fatalf("accepted %q", target)
		}
	}
	for _, filter := range []string{"all", "video", "photo", "file", "audio", "link"} {
		if _, err := telegramMessageFilter(filter); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := telegramMessageFilter("unknown"); err == nil {
		t.Fatal("accepted invalid filter")
	}
}

func TestTelegramAlbumPreservesMetadataAndCounters(t *testing.T) {
	first := telegramMessage{ID: 10, ChannelID: 1, GroupedID: 7, ForwardedFrom: &telegramForward{Title: "first"}, ReplyTo: &telegramReply{MessageID: 3}, LinkPreview: &telegramLinkPreview{Title: "preview"}, Reactions: []telegramReaction{{Emoticon: "👍", Count: 3}}, Views: 100, Forwards: 8}
	middle := telegramMessage{ID: 11, ChannelID: 1, GroupedID: 7, ForwardedFrom: &telegramForward{Title: "middle"}, Views: 90, Forwards: 10}
	last := telegramMessage{ID: 12, ChannelID: 1, GroupedID: 7, Views: 20, Forwards: 2}
	first.EditDate, first.WebURL = 123, "https://t.me/test/10"
	middle.Pinned = true
	last.EditDate, last.WebURL = 456, "https://t.me/test/12"
	merged := telegramMergeAlbums([]telegramMessage{last, middle, first})[0]
	if !merged.Pinned || merged.EditDate != last.EditDate || merged.WebURL != first.WebURL {
		t.Fatalf("primary metadata=%+v", merged)
	}
	if merged.ID != 12 || merged.ForwardedFrom != first.ForwardedFrom || merged.ReplyTo != first.ReplyTo || merged.LinkPreview != first.LinkPreview || !reflect.DeepEqual(merged.Reactions, first.Reactions) || merged.Views != 100 || merged.Forwards != 10 {
		t.Fatalf("metadata=%+v", merged)
	}
	last.ForwardedFrom = &telegramForward{Title: "last"}
	last.ReplyTo = &telegramReply{MessageID: 9}
	last.LinkPreview = &telegramLinkPreview{Title: "last preview"}
	last.Reactions = []telegramReaction{{Emoticon: "❤️", Count: 5}}
	merged = telegramMergeAlbums([]telegramMessage{last, middle, first})[0]
	if merged.ForwardedFrom != last.ForwardedFrom || merged.ReplyTo != last.ReplyTo || merged.LinkPreview != last.LinkPreview || !reflect.DeepEqual(merged.Reactions, last.Reactions) {
		t.Fatalf("latest metadata overwritten=%+v", merged)
	}
}

func TestTelegramFileDCMigration(t *testing.T) {
	var dc int
	target := telegramTestInvoker(func(ctx context.Context, input bin.Encoder, output bin.Decoder) error {
		request := input.(*tg.UploadGetFileRequest)
		if request.Offset != telegramChunkSize || request.Limit != telegramChunkSize {
			t.Fatalf("file request=%+v", request)
		}
		output.(*tg.UploadFileBox).File = &tg.UploadFile{Bytes: []byte("media")}
		return nil
	})
	source := telegramTestInvoker(func(context.Context, bin.Encoder, bin.Decoder) error { return tgerr.New(303, "FILE_MIGRATE_4") })
	data, err := telegramGetFile(context.Background(), source, func(ctx context.Context, id int) (tg.Invoker, error) { dc = id; return target, nil }, &tg.InputDocumentFileLocation{ID: 1}, telegramChunkSize, telegramChunkSize, nil)
	if err != nil || dc != 4 || string(data) != "media" {
		t.Fatalf("dc=%d data=%q err=%v", dc, data, err)
	}
	_, err = telegramGetFile(context.Background(), source, func(context.Context, int) (tg.Invoker, error) { return source, nil }, &tg.InputDocumentFileLocation{ID: 1}, 0, telegramChunkSize, nil)
	if err == nil {
		t.Fatal("migration loop succeeded")
	}
}

func telegramEventually(t *testing.T, condition func() bool) {
	t.Helper()
	deadline := time.NewTimer(3 * time.Second)
	defer deadline.Stop()
	ticker := time.NewTicker(5 * time.Millisecond)
	defer ticker.Stop()
	for {
		if condition() {
			return
		}
		select {
		case <-deadline.C:
			t.Fatal("condition timed out")
		case <-ticker.C:
		}
	}
}

func TestTelegramRangeGatewayLargeSeekHEADAndSave(t *testing.T) {
	manager := telegramTestManager(t)
	const fileSize = int64(5<<30) + 123
	var requests atomic.Int32
	var lastOffset atomic.Int64
	manager.media.fetch = func(ctx context.Context, asset *telegramMediaAsset, offset int64, limit int) ([]byte, error) {
		requests.Add(1)
		lastOffset.Store(offset)
		if offset%telegramChunkSize != 0 || limit != telegramChunkSize {
			t.Errorf("unaligned read %d %d", offset, limit)
		}
		data := make([]byte, min(int64(limit), asset.size-offset))
		for i := range data {
			data[i] = byte((offset + int64(i)) % 251)
		}
		return data, nil
	}
	key, address, err := manager.media.register(context.Background(), "large-video", telegramMediaAsset{size: fileSize, name: "video.mp4", mime: "video/mp4"})
	if err != nil {
		t.Fatal(err)
	}
	client := &http.Client{Timeout: 3 * time.Second}
	for _, test := range []struct {
		method, header string
		status         int
		start, end     int64
	}{{"HEAD", "", 200, 0, 0}, {"GET", "bytes=4294967299-4294967420", 206, 4294967299, 4294967420}, {"GET", "bytes=-123", 206, fileSize - 123, fileSize - 1}, {"GET", "bytes=5368709243-", 416, 0, 0}} {
		request, _ := http.NewRequest(test.method, address, nil)
		request.Header.Set("Range", test.header)
		before := requests.Load()
		response, err := client.Do(request)
		if err != nil {
			t.Fatal(err)
		}
		body, err := io.ReadAll(response.Body)
		_ = response.Body.Close()
		if err != nil {
			t.Fatal(err)
		}
		if response.StatusCode != test.status {
			t.Fatalf("range=%q status=%d body=%s", test.header, response.StatusCode, body)
		}
		if response.Header.Get("Accept-Ranges") != "bytes" {
			t.Fatal("missing Accept-Ranges")
		}
		if test.method == "HEAD" {
			if requests.Load() != before || len(body) != 0 {
				t.Fatal("HEAD fetched media")
			}
			continue
		}
		if test.status == 206 {
			if int64(len(body)) != test.end-test.start+1 {
				t.Fatalf("range body=%d", len(body))
			}
			for i, b := range body {
				if b != byte((test.start+int64(i))%251) {
					t.Fatal("range data mismatch")
				}
			}
			if response.Header.Get("Content-Range") != fmt.Sprintf("bytes %d-%d/%d", test.start, test.end, fileSize) {
				t.Fatal(response.Header.Get("Content-Range"))
			}
		}
	}
	if lastOffset.Load() == 0 {
		t.Fatal("large seek fetched start")
	}
	request, _ := http.NewRequest("POST", address, nil)
	response, err := client.Do(request)
	if err != nil {
		t.Fatal(err)
	}
	_ = response.Body.Close()
	if response.StatusCode != 405 {
		t.Fatal(response.StatusCode)
	}
	smallKey, _, err := manager.media.register(context.Background(), "save-file", telegramMediaAsset{size: 1024, name: "file.bin", mime: "application/octet-stream"})
	if err != nil {
		t.Fatal(err)
	}
	result, err := manager.saveMedia(context.Background(), nativeInput{MediaKey: smallKey})
	if err != nil {
		t.Fatal(err)
	}
	saved := result.(map[string]any)
	if saved["bytes"].(int64) != 1024 {
		t.Fatal(saved)
	}
	file := saved["file"].(string)
	if data, err := os.ReadFile(file); err != nil || len(data) != 1024 {
		t.Fatalf("save=%d err=%v", len(data), err)
	}
	if _, err := manager.saveMedia(context.Background(), nativeInput{MediaKey: smallKey, File: file}); !os.IsExist(err) {
		t.Fatalf("existing file overwritten: %v", err)
	}
	for suffix := 1; suffix <= 2; suffix++ {
		result, err := manager.saveMedia(context.Background(), nativeInput{MediaKey: smallKey})
		if err != nil {
			t.Fatal(err)
		}
		duplicate := result.(map[string]any)
		expected := filepath.Join(filepath.Dir(file), fmt.Sprintf("file (%d).bin", suffix))
		if duplicate["file"] != expected || duplicate["bytes"].(int64) != 1024 {
			t.Fatalf("duplicate=%v expected=%s", duplicate, expected)
		}
		if data, err := os.ReadFile(expected); err != nil || len(data) != 1024 {
			t.Fatalf("duplicate bytes=%d err=%v", len(data), err)
		}
	}
	if _, err := manager.saveMedia(context.Background(), nativeInput{MediaKey: key, File: filepath.Join(manager.directory, "session.json")}); err == nil {
		t.Fatal("saved inside private directory")
	}
	external := httptest.NewRecorder()
	externalRequest := httptest.NewRequest("GET", address, nil)
	externalRequest.RemoteAddr = "192.168.1.5:5000"
	manager.engine.stream.nativeServe(external, externalRequest)
	if external.Code != http.StatusForbidden {
		t.Fatal(external.Code)
	}
}

func TestTelegramGatewayDisconnectCancelsUpstream(t *testing.T) {
	manager := telegramTestManager(t)
	started := make(chan struct{})
	canceled := make(chan struct{})
	var startOnce, cancelOnce sync.Once
	manager.media.fetch = func(ctx context.Context, _ *telegramMediaAsset, _ int64, _ int) ([]byte, error) {
		startOnce.Do(func() { close(started) })
		<-ctx.Done()
		cancelOnce.Do(func() { close(canceled) })
		return nil, ctx.Err()
	}
	_, address, err := manager.media.register(context.Background(), "cancel-video", telegramMediaAsset{size: 8 << 20, name: "video.mp4", mime: "video/mp4"})
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	request, _ := http.NewRequestWithContext(ctx, "GET", address, nil)
	request.Header.Set("Range", "bytes=0-1023")
	done := make(chan error, 1)
	go func() {
		response, err := http.DefaultClient.Do(request)
		if response != nil {
			_, _ = io.Copy(io.Discard, response.Body)
			_ = response.Body.Close()
		}
		done <- err
	}()
	select {
	case <-started:
	case <-time.After(3 * time.Second):
		t.Fatal("download not started")
	}
	cancel()
	select {
	case <-done:
	case <-time.After(3 * time.Second):
		t.Fatal("HTTP cancellation hung")
	}
	select {
	case <-canceled:
	case <-time.After(3 * time.Second):
		t.Fatal("upstream request leaked")
	}
	telegramEventually(t, func() bool {
		manager.media.mu.Lock()
		defer manager.media.mu.Unlock()
		return len(manager.media.flights) == 0 && len(manager.media.videoGate) == 0 && len(manager.media.imageGate) == 0 && len(manager.media.prefetchGate) == 0
	})
}

func TestTelegramSingleflightAndImageDiskPrivacy(t *testing.T) {
	manager := telegramTestManager(t)
	var calls atomic.Int32
	release := make(chan struct{})
	started := make(chan struct{})
	payload := []byte("image-bytes")
	manager.media.fetch = func(ctx context.Context, _ *telegramMediaAsset, _ int64, _ int) ([]byte, error) {
		if calls.Add(1) == 1 {
			close(started)
		}
		select {
		case <-release:
			return payload, nil
		case <-ctx.Done():
			return nil, ctx.Err()
		}
	}
	key, _, err := manager.media.register(context.Background(), "shared-image", telegramMediaAsset{image: true, size: int64(len(payload)), name: "image.jpg", mime: "image/jpeg"})
	if err != nil {
		t.Fatal(err)
	}
	asset, _ := manager.media.asset(key)
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	first := make(chan error, 1)
	second := make(chan error, 1)
	go func() { _, err := manager.media.image(ctx, asset); first <- err }()
	<-started
	go func() {
		data, err := manager.media.image(context.Background(), asset)
		if err == nil && !bytes.Equal(data, payload) {
			err = errors.New("wrong image")
		}
		second <- err
	}()
	telegramEventually(t, func() bool {
		manager.media.mu.Lock()
		defer manager.media.mu.Unlock()
		flight, ok := manager.media.flights[key+":image"]
		return ok && flight.waiters == 2
	})
	cancel()
	if err := <-first; !errors.Is(err, context.Canceled) {
		t.Fatal(err)
	}
	close(release)
	if err := <-second; err != nil {
		t.Fatal(err)
	}
	if calls.Load() != 1 {
		t.Fatalf("duplicate image downloads=%d", calls.Load())
	}
	entries, err := os.ReadDir(manager.media.directory)
	if err != nil || len(entries) != 1 {
		t.Fatalf("cache entries=%v err=%v", entries, err)
	}
	if runtime.GOOS != "windows" {
		info, err := entries[0].Info()
		if err != nil || info.Mode().Perm() != 0600 {
			t.Fatalf("cache permissions=%v err=%v", info, err)
		}
	}
	manager.media.clearMemory()
	key, _, err = manager.media.register(context.Background(), "shared-image", telegramMediaAsset{image: true, size: int64(len(payload)), name: "image.jpg", mime: "image/jpeg"})
	if err != nil {
		t.Fatal(err)
	}
	asset, _ = manager.media.asset(key)
	if data, err := manager.media.image(context.Background(), asset); err != nil || !bytes.Equal(data, payload) || calls.Load() != 1 {
		t.Fatalf("disk hit=%q calls=%d err=%v", data, calls.Load(), err)
	}
	if err := manager.media.clear(); err != nil {
		t.Fatal(err)
	}
	manager.engine.downloader.incognito.Store("all")
	key, _, err = manager.media.register(context.Background(), "private-image", telegramMediaAsset{image: true, size: int64(len(payload)), name: "private.jpg", mime: "image/jpeg"})
	if err != nil {
		t.Fatal(err)
	}
	asset, _ = manager.media.asset(key)
	if _, err := manager.media.image(context.Background(), asset); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(manager.media.directory); !os.IsNotExist(err) {
		t.Fatalf("private image wrote disk: %v", err)
	}
	if err := manager.media.clear(); err != nil {
		t.Fatal(err)
	}
	if _, ok := manager.media.asset(key); ok {
		t.Fatal("cache clear retained token")
	}
}

func TestTelegramCacheLRULimitsAndInFlightClear(t *testing.T) {
	manager := telegramTestManager(t)
	ctx := context.Background()
	for index := 0; index < 34; index++ {
		manager.media.remember(ctx, fmt.Sprint(index), make([]byte, 1<<20))
	}
	if _, ok := manager.media.cached("0"); ok {
		t.Fatal("oldest memory block retained")
	}
	if manager.media.bytes > telegramBlockCacheLimit {
		t.Fatal("memory limit exceeded")
	}
	if err := telegramPrivateDirectory(manager.media.directory); err != nil {
		t.Fatal(err)
	}
	for index := 0; index < 3; index++ {
		name := filepath.Join(manager.media.directory, fmt.Sprintf("%d.blob", index))
		file, err := os.OpenFile(name, os.O_CREATE|os.O_WRONLY, 0600)
		if err != nil {
			t.Fatal(err)
		}
		if err := file.Truncate(100 << 20); err != nil {
			t.Fatal(err)
		}
		_ = file.Close()
		stamp := time.Unix(int64(index+1), 0)
		if err := os.Chtimes(name, stamp, stamp); err != nil {
			t.Fatal(err)
		}
	}
	if err := manager.media.pruneDisk(); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Join(manager.media.directory, "0.blob")); !os.IsNotExist(err) {
		t.Fatalf("disk LRU retained oldest: %v", err)
	}
	started := make(chan struct{})
	manager.media.fetch = func(ctx context.Context, _ *telegramMediaAsset, _ int64, _ int) ([]byte, error) {
		close(started)
		<-ctx.Done()
		return nil, ctx.Err()
	}
	key, _, err := manager.media.register(ctx, "clear-active", telegramMediaAsset{image: true, size: 1024, name: "active.jpg", mime: "image/jpeg"})
	if err != nil {
		t.Fatal(err)
	}
	asset, _ := manager.media.asset(key)
	done := make(chan error, 1)
	go func() { _, err := manager.media.image(ctx, asset); done <- err }()
	<-started
	if err := manager.media.clear(); err != nil {
		t.Fatal(err)
	}
	select {
	case err := <-done:
		if !errors.Is(err, context.Canceled) {
			t.Fatal(err)
		}
	case <-time.After(3 * time.Second):
		t.Fatal("clear did not cancel download")
	}
	if _, err := os.Stat(manager.media.directory); !os.IsNotExist(err) {
		t.Fatalf("cache recreated after clear: %v", err)
	}
}

type telegramTestAuthenticator struct {
	state string
	user  *tg.User
}

func (authenticator *telegramTestAuthenticator) SendCode(ctx context.Context, phone string, _ auth.SendCodeOptions) (tg.AuthSentCodeClass, error) {
	if phone != "+8613800000000" {
		return nil, errors.New("wrong phone")
	}
	authenticator.state = "sent"
	return &tg.AuthSentCode{PhoneCodeHash: "phone-code-hash"}, nil
}
func (authenticator *telegramTestAuthenticator) SignIn(ctx context.Context, phone, code, hash string) (*tg.AuthAuthorization, error) {
	if code != "12345" || hash != "phone-code-hash" {
		return nil, errors.New("wrong code")
	}
	authenticator.state = "password"
	return nil, auth.ErrPasswordAuthNeeded
}
func (authenticator *telegramTestAuthenticator) Password(ctx context.Context, password string) (*tg.AuthAuthorization, error) {
	if authenticator.state != "password" || password != "test-password" {
		return nil, auth.ErrPasswordInvalid
	}
	return &tg.AuthAuthorization{User: authenticator.user}, nil
}

func TestTelegramPhoneTwoFactorAndLogout(t *testing.T) {
	manager := telegramTestManager(t)
	var loggedOut atomic.Bool
	run := telegramTestRun(t, manager, func(ctx context.Context, input bin.Encoder, output bin.Decoder) error {
		switch input.(type) {
		case *tg.AccountGetPasswordRequest:
			*output.(*tg.AccountPassword) = tg.AccountPassword{Hint: "password hint"}
			return nil
		case *tg.AuthLogOutRequest:
			loggedOut.Store(true)
			return nil
		default:
			return fmt.Errorf("unexpected request %T", input)
		}
	})
	run.auth = &telegramTestAuthenticator{user: &tg.User{ID: 123, FirstName: "Test", Phone: "8613800000000"}}
	manager.mu.Lock()
	manager.status.State = "logged_out"
	manager.mu.Unlock()
	if _, err := manager.authAction(context.Background(), nativeInput{Action: "tgAuthSendCode", Phone: "13800000000"}); err == nil {
		t.Fatal("invalid phone accepted")
	}
	for _, test := range []struct {
		input nativeInput
		state string
	}{{nativeInput{Action: "tgAuthSendCode", Phone: "+8613800000000"}, "code_sent"}, {nativeInput{Action: "tgAuthVerifyCode", Code: "12345"}, "password_required"}, {nativeInput{Action: "tgAuthVerifyPassword", Password: "test-password"}, "authorized"}} {
		status, err := manager.authAction(context.Background(), test.input)
		if err != nil || status.State != test.state {
			t.Fatalf("action=%s status=%+v err=%v", test.input.Action, status, err)
		}
		if test.state == "password_required" && status.Hint != "password hint" {
			t.Fatal(status)
		}
	}
	status := manager.snapshot()
	if status.User.PhoneMasked != "*********0000" {
		t.Fatalf("unmasked phone=%s", status.User.PhoneMasked)
	}
	if err := manager.storage.StoreSession(context.Background(), []byte("session")); err != nil {
		t.Fatal(err)
	}
	if err := telegramPrivateWrite(filepath.Join(manager.media.directory, "test.blob"), []byte("cache")); err != nil {
		t.Fatal(err)
	}
	status, err := manager.logout(context.Background())
	if err != nil || status.State != "logged_out" || !loggedOut.Load() {
		t.Fatalf("logout=%+v err=%v", status, err)
	}
	if _, err := os.Stat(manager.storage.path); !os.IsNotExist(err) {
		t.Fatal("logout retained session")
	}
	if _, err := os.Stat(manager.media.directory); !os.IsNotExist(err) {
		t.Fatal("logout retained media")
	}
}

func TestTelegramQRRefreshMigrationAndPassword(t *testing.T) {
	for _, mode := range []string{"authorized", "password"} {
		t.Run(mode, func(t *testing.T) {
			manager := telegramTestManager(t)
			signal := make(chan struct{}, 1)
			var exports atomic.Int32
			var migrated atomic.Int32
			run := telegramTestRun(t, manager, func(ctx context.Context, input bin.Encoder, output bin.Decoder) error {
				switch input.(type) {
				case *tg.AuthExportLoginTokenRequest:
					box := output.(*tg.AuthLoginTokenBox)
					if exports.Add(1) == 1 {
						box.LoginToken = &tg.AuthLoginToken{Token: []byte("qr-token"), Expires: int(time.Now().Add(time.Minute).Unix())}
					} else {
						box.LoginToken = &tg.AuthLoginTokenMigrateTo{DCID: 4, Token: []byte("migrated-token")}
					}
					return nil
				case *tg.AuthImportLoginTokenRequest:
					if mode == "password" {
						return tgerr.New(401, "SESSION_PASSWORD_NEEDED")
					}
					output.(*tg.AuthLoginTokenBox).LoginToken = &tg.AuthLoginTokenSuccess{Authorization: &tg.AuthAuthorization{User: &tg.User{ID: 123, FirstName: "QR"}}}
					return nil
				case *tg.AccountGetPasswordRequest:
					*output.(*tg.AccountPassword) = tg.AccountPassword{Hint: "QR hint"}
					return nil
				default:
					return fmt.Errorf("unexpected QR request %T", input)
				}
			})
			run.qr = qrlogin.NewQR(run.api, 1, strings.Repeat("a", 32), qrlogin.Options{Migrate: func(ctx context.Context, dc int) error { migrated.Store(int32(dc)); return nil }})
			run.loggedIn = signal
			manager.mu.Lock()
			manager.status.State = "logged_out"
			manager.mu.Unlock()
			ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
			defer cancel()
			status, err := manager.startQR(ctx)
			if err != nil || status.State != "qr_waiting" || !strings.HasPrefix(status.TokenURL, "tg://login?token=") || status.ExpiresAt <= time.Now().UnixMilli() {
				t.Fatalf("QR status=%+v err=%v", status, err)
			}
			signal <- struct{}{}
			expected := "authorized"
			if mode == "password" {
				expected = "password_required"
			}
			telegramEventually(t, func() bool { return manager.snapshot().State == expected })
			status = manager.snapshot()
			if migrated.Load() != 4 || status.TokenURL != "" {
				t.Fatalf("QR migration=%d status=%+v", migrated.Load(), status)
			}
			if mode == "password" && status.Hint != "QR hint" {
				t.Fatal(status)
			}
		})
	}
}

func TestTelegramMessagesAlbumBoundaryReplyAndSearch(t *testing.T) {
	manager := telegramTestManager(t)
	channel := &tg.Channel{ID: 7, AccessHash: 17, Title: "Channel", Username: "test_channel", Broadcast: true}
	manager.channels[7] = channel
	manager.channels[9] = &tg.Channel{ID: 9, Title: "Forward", Username: "forward_channel"}
	manager.users[3] = &tg.User{ID: 3, FirstName: "Sender"}
	first := &tg.Message{ID: 100, PeerID: &tg.PeerChannel{ChannelID: 7}, Date: 123, Message: "😀 caption", Entities: []tg.MessageEntityClass{&tg.MessageEntityItalic{Offset: 1000, Length: 2}, &tg.MessageEntityBold{Offset: 0, Length: 2}}, GroupedID: 8, Media: &tg.MessageMediaPhoto{Photo: &tg.Photo{ID: 50, DCID: 2, Sizes: []tg.PhotoSizeClass{&tg.PhotoSize{Type: "x", W: 800, H: 600, Size: 1234}}}}, FwdFrom: tg.MessageFwdHeader{FromID: &tg.PeerChannel{ChannelID: 9}, Date: 100, ChannelPost: 4}, ReplyTo: &tg.MessageReplyHeader{ReplyToMsgID: 80}}
	second := &tg.Message{ID: 99, PeerID: &tg.PeerChannel{ChannelID: 7}, GroupedID: 8, Media: &tg.MessageMediaDocument{Document: &tg.Document{ID: 51, DCID: 4, MimeType: "video/mp4", Size: 5 << 30, Attributes: []tg.DocumentAttributeClass{&tg.DocumentAttributeVideo{W: 1920, H: 1080, Duration: 12.5, SupportsStreaming: true}, &tg.DocumentAttributeFilename{FileName: "video.mp4"}}}}}
	var searched atomic.Bool
	var replyBatches atomic.Int32
	run := telegramTestRun(t, manager, func(ctx context.Context, input bin.Encoder, output bin.Decoder) error {
		switch request := input.(type) {
		case *tg.MessagesGetHistoryRequest:
			if request.Limit != 1 {
				t.Errorf("limit=%d", request.Limit)
			}
			output.(*tg.MessagesMessagesBox).Messages = &tg.MessagesChannelMessages{Messages: []tg.MessageClass{first}}
			return nil
		case *tg.MessagesSearchRequest:
			if request.Q != "query #tag" {
				t.Errorf("search=%q", request.Q)
			}
			if _, ok := request.Filter.(*tg.InputMessagesFilterVideo); !ok {
				t.Errorf("filter=%T", request.Filter)
			}
			searched.Store(true)
			output.(*tg.MessagesMessagesBox).Messages = &tg.MessagesChannelMessages{Messages: []tg.MessageClass{second}}
			return nil
		case *tg.ChannelsGetMessagesRequest:
			replyBatches.Add(1)
			output.(*tg.MessagesMessagesBox).Messages = &tg.MessagesChannelMessages{Messages: []tg.MessageClass{first, second, &tg.Message{ID: 80, PeerID: &tg.PeerChannel{ChannelID: 7}, FromID: &tg.PeerUser{UserID: 3}, Message: "replied"}}}
			return nil
		default:
			return fmt.Errorf("unexpected messages request %T", input)
		}
	})
	_ = run
	page, err := manager.messages(context.Background(), nativeInput{ChannelID: 7, Limit: 1})
	if err != nil {
		t.Fatal(err)
	}
	if len(page.Items) != 1 || len(page.Items[0].Media) != 2 || page.NextOffsetID != 100 || !page.HasMore {
		t.Fatalf("messages=%+v", page)
	}
	message := page.Items[0]
	if message.ForwardedFrom.Title != "Forward" || message.ReplyTo.Excerpt != "replied" || message.ReplyTo.SenderName != "Sender" {
		t.Fatalf("metadata=%+v", message)
	}
	if message.ID != 100 || !reflect.DeepEqual(message.MessageIDs, []int{99, 100}) || !reflect.DeepEqual(message.Entities, []telegramEntity{{Type: "bold", Length: 2}}) {
		t.Fatalf("album=%+v", message)
	}
	if message.Media[0].FileSize != 5<<30 || !message.Media[0].SupportsStreaming || !strings.Contains(message.Media[0].StreamURL, "/tg/") {
		t.Fatalf("document=%+v", message.Media[0])
	}
	page, err = manager.messages(context.Background(), nativeInput{ChannelID: 7, Query: "query", Hashtag: "tag", MediaFilter: "video", Limit: 1})
	if err != nil || !searched.Load() || replyBatches.Load() != 2 {
		t.Fatalf("search=%v batches=%d err=%v", searched.Load(), replyBatches.Load(), err)
	}
	if len(page.Items) != 1 || len(page.Items[0].Media) != 1 || page.Items[0].Media[0].Kind != "video" || page.NextOffsetID != 99 {
		t.Fatalf("filtered album=%+v", page)
	}
	first.Media = &tg.MessageMediaDocument{Document: &tg.Document{ID: 52, DCID: 4, MimeType: "video/mp4", Size: 10, Attributes: []tg.DocumentAttributeClass{&tg.DocumentAttributeAnimated{}}}}
	page, err = manager.messages(context.Background(), nativeInput{ChannelID: 7, Query: "query", Hashtag: "tag", MediaFilter: "video", Limit: 1})
	if err != nil || len(page.Items) != 1 || len(page.Items[0].Media) != 2 || page.Items[0].Media[1].Kind != "gif" || page.NextOffsetID != 99 {
		t.Fatalf("filtered GIF album=%+v err=%v", page, err)
	}
	if _, err := manager.messages(context.Background(), nativeInput{ChannelID: 7, Limit: 101}); err == nil {
		t.Fatal("invalid limit accepted")
	}
}

func TestTelegramDocumentUsesLargestThumbnail(t *testing.T) {
	manager := telegramTestManager(t)
	for _, test := range []struct {
		name   string
		thumbs []tg.PhotoSizeClass
		size   int64
	}{{"resolution", []tg.PhotoSizeClass{&tg.PhotoSize{Type: "s", W: 80, H: 60, Size: 100}, &tg.PhotoSize{Type: "x", W: 800, H: 600, Size: 90}, &tg.PhotoSize{Type: "m", W: 320, H: 240, Size: 200}}, 90}, {"bytes", []tg.PhotoSizeClass{&tg.PhotoSize{Type: "s", W: 800, H: 600, Size: 100}, &tg.PhotoSizeProgressive{Type: "x", W: 800, H: 600, Sizes: []int{50, 200}}, &tg.PhotoSizeEmpty{Type: "z"}}, 200}} {
		t.Run(test.name, func(t *testing.T) {
			media, err := manager.documentMedia(context.Background(), &tg.Document{ID: int64(len(test.name)), DCID: 2, Size: 1000, MimeType: "video/mp4", Thumbs: test.thumbs}, false)
			if err != nil {
				t.Fatal(err)
			}
			address, err := url.Parse(media.ThumbURL)
			if err != nil {
				t.Fatal(err)
			}
			asset, ok := manager.media.asset(strings.TrimPrefix(address.Path, "/tg/"))
			if !ok {
				t.Fatalf("thumbnail not registered: %s", media.ThumbURL)
			}
			location := asset.location.(*tg.InputDocumentFileLocation)
			if location.ThumbSize != "x" || asset.size != test.size {
				t.Fatalf("thumb=%s size=%d", location.ThumbSize, asset.size)
			}
		})
	}
}

func TestTelegramFullMediaPollPreviewAndReactions(t *testing.T) {
	manager := telegramTestManager(t)
	channel := &tg.Channel{ID: 7, Username: "test_channel"}
	for _, test := range []struct {
		kind       string
		attributes []tg.DocumentAttributeClass
		mime       string
	}{{"gif", []tg.DocumentAttributeClass{&tg.DocumentAttributeAnimated{}}, "video/mp4"}, {"audio", []tg.DocumentAttributeClass{&tg.DocumentAttributeAudio{Duration: 30}}, "audio/mpeg"}, {"voice", []tg.DocumentAttributeClass{&tg.DocumentAttributeAudio{Duration: 30, Voice: true}}, "audio/ogg"}, {"sticker", []tg.DocumentAttributeClass{&tg.DocumentAttributeSticker{}}, "image/webp"}, {"document", []tg.DocumentAttributeClass{&tg.DocumentAttributeFilename{FileName: "../../file.zip"}}, "application/zip"}} {
		result, err := manager.documentMedia(context.Background(), &tg.Document{ID: int64(len(test.kind)), DCID: 2, Size: 100, MimeType: test.mime, Attributes: test.attributes}, true)
		if err != nil || result.Kind != test.kind || !result.Spoiler || strings.Contains(result.FileName, "/") {
			t.Fatalf("media=%+v err=%v", result, err)
		}
	}
	poll := &tg.Message{ID: 1, Media: &tg.MessageMediaPoll{Poll: tg.Poll{Question: tg.TextWithEntities{Text: "Question"}, Quiz: true, Closed: true, Answers: []tg.PollAnswerClass{&tg.PollAnswer{Text: tg.TextWithEntities{Text: "Answer"}, Option: []byte("a")}}}, Results: tg.PollResults{TotalVoters: 8, Results: []tg.PollAnswerVoters{{Option: []byte("a"), Voters: 5, Chosen: true, Correct: true}}}}}
	poll.Reactions.Results = []tg.ReactionCount{{Reaction: &tg.ReactionEmoji{Emoticon: "👍"}, Count: 3}}
	poll.Reactions.Results[0].SetChosenOrder(0)
	result, err := manager.parseMessage(context.Background(), channel, poll, nil)
	if err != nil {
		t.Fatal(err)
	}
	if result.Poll.Question != "Question" || result.Poll.Options[0].Voters != 5 || !result.Poll.Options[0].Correct || !result.Reactions[0].Chosen {
		t.Fatalf("poll=%+v reactions=%+v", result.Poll, result.Reactions)
	}
	preview := &tg.Message{ID: 2, Media: &tg.MessageMediaWebPage{Webpage: &tg.WebPage{URL: "https://example.com", Title: "Title", SiteName: "Site", Description: "Description"}}}
	result, err = manager.parseMessage(context.Background(), channel, preview, nil)
	if err != nil || result.LinkPreview.Title != "Title" {
		t.Fatalf("preview=%+v err=%v", result, err)
	}
}

func TestTelegramDialogsPaginationPrivateResolveJoinAndRead(t *testing.T) {
	manager := telegramTestManager(t)
	channel := &tg.Channel{ID: 7, AccessHash: 17, Title: "Channel", Broadcast: true}
	var calls atomic.Int32
	var fullCalls atomic.Int32
	var marked atomic.Int32
	var joined atomic.Bool
	telegramTestRun(t, manager, func(ctx context.Context, input bin.Encoder, output bin.Decoder) error {
		switch request := input.(type) {
		case *tg.MessagesGetDialogsRequest:
			if calls.Add(1) == 1 {
				output.(*tg.MessagesDialogsBox).Dialogs = &tg.MessagesDialogsSlice{Count: 3, Dialogs: []tg.DialogClass{&tg.Dialog{Peer: &tg.PeerChannel{ChannelID: 7}, TopMessage: 100, UnreadCount: 4}, &tg.Dialog{Peer: &tg.PeerUser{UserID: 3}, TopMessage: 99}}, Chats: []tg.ChatClass{channel}, Users: []tg.UserClass{&tg.User{ID: 3, AccessHash: 13}}, Messages: []tg.MessageClass{&tg.Message{ID: 100, PeerID: &tg.PeerChannel{ChannelID: 7}, Date: 123, Message: "preview"}, &tg.Message{ID: 99, PeerID: &tg.PeerChannel{ChannelID: 7}, Date: 999}, &tg.MessageService{ID: 99, PeerID: &tg.PeerUser{UserID: 3}, Date: 122}}}
			} else {
				if peer, ok := request.OffsetPeer.(*tg.InputPeerUser); !ok || peer.UserID != 3 || request.OffsetID != 99 || request.OffsetDate != 122 {
					t.Errorf("cursor=%+v", request)
				}
				output.(*tg.MessagesDialogsBox).Dialogs = &tg.MessagesDialogs{}
			}
			return nil
		case *tg.ChannelsGetFullChannelRequest:
			fullCalls.Add(1)
			*output.(*tg.MessagesChatFull) = tg.MessagesChatFull{FullChat: &tg.ChannelFull{ID: 7, About: "About", ParticipantsCount: 20}}
			return nil
		case *tg.MessagesCheckChatInviteRequest:
			output.(*tg.ChatInviteBox).ChatInvite = &tg.ChatInvite{Channel: true, Broadcast: true, Title: "Private", About: "Private about", ParticipantsCount: 10}
			return nil
		case *tg.MessagesImportChatInviteRequest:
			joined.Store(true)
			output.(*tg.MessagesChatInviteJoinResultBox).ChatInviteJoinResult = &tg.MessagesChatInviteJoinResultOk{Updates: &tg.Updates{Chats: []tg.ChatClass{channel}}}
			return nil
		case *tg.ChannelsReadHistoryRequest:
			marked.Store(int32(request.MaxID))
			return nil
		default:
			return fmt.Errorf("unexpected channel request %T", input)
		}
	})
	dialogs, err := manager.dialogs(context.Background(), nativeInput{Limit: 2})
	if err != nil || len(dialogs.Items) != 1 || !dialogs.HasMore || calls.Load() != 1 {
		t.Fatalf("dialogs=%+v calls=%d err=%v", dialogs, calls.Load(), err)
	}
	if dialogs.Items[0].About != "" || fullCalls.Load() != 0 || dialogs.Items[0].UnreadCount != 4 || dialogs.Items[0].LastMessagePreview != "preview" {
		t.Fatal(dialogs.Items)
	}
	if dialogs.NextCursor == nil || dialogs.NextCursor.PeerKind != "user" {
		t.Fatalf("missing next cursor: %+v", dialogs)
	}
	next, err := manager.dialogs(context.Background(), nativeInput{Limit: 2, Cursor: *dialogs.NextCursor})
	if err != nil || next.HasMore || next.NextCursor != nil || calls.Load() != 2 {
		t.Fatalf("next=%+v calls=%d err=%v", next, calls.Load(), err)
	}
	resolved, err := manager.resolve(context.Background(), nativeInput{Target: "https://t.me/+abcdefgh_123"})
	if err != nil || resolved.Joined || resolved.Channel.Title != "Private" || len(resolved.Messages) != 0 {
		t.Fatalf("resolve=%+v err=%v", resolved, err)
	}
	if result, err := manager.join(context.Background(), nativeInput{Target: "https://t.me/+abcdefgh_123"}); err != nil || !joined.Load() || result.(map[string]any)["channelId"] != int64(7) {
		t.Fatalf("join=%v err=%v", result, err)
	}
	if ok, err := manager.markRead(context.Background(), nativeInput{ChannelID: 7, MessageID: 100}); err != nil || !ok || marked.Load() != 100 {
		t.Fatalf("read=%v err=%v", ok, err)
	}
}

func TestTelegramDialogsReturnSummariesWithoutDetailRPCs(t *testing.T) {
	manager := telegramTestManager(t)
	manager.details[1] = telegramChannelDetail{full: &tg.ChannelFull{ID: 1, About: "cached", ParticipantsCount: 20, UnreadCount: 99}, fetched: time.Now()}
	manager.details[2] = telegramChannelDetail{full: &tg.ChannelFull{ID: 2, About: "expired", ParticipantsCount: 30}, fetched: time.Now().Add(-2 * time.Minute)}
	telegramTestRun(t, manager, func(ctx context.Context, input bin.Encoder, output bin.Decoder) error {
		if _, ok := input.(*tg.MessagesGetDialogsRequest); !ok {
			return fmt.Errorf("list requested extra RPC %T", input)
		}
		response := &tg.MessagesDialogs{}
		for id := int64(1); id <= 3; id++ {
			response.Dialogs = append(response.Dialogs, &tg.Dialog{Peer: &tg.PeerChannel{ChannelID: id}, UnreadCount: 4})
			response.Chats = append(response.Chats, &tg.Channel{ID: id, Broadcast: true, ParticipantsCount: 10})
		}
		output.(*tg.MessagesDialogsBox).Dialogs = response
		return nil
	})
	dialogs, err := manager.dialogs(context.Background(), nativeInput{})
	if err != nil || len(dialogs.Items) != 3 {
		t.Fatalf("dialogs=%+v err=%v", dialogs, err)
	}
	for _, channel := range dialogs.Items {
		if channel.About != "" || channel.AvatarURL != "" || channel.ParticipantsCount != 10 || channel.UnreadCount != 4 {
			t.Fatalf("channel=%+v", channel)
		}
	}
}

func TestTelegramChannelSnapshotsUseOnePrivateBatch(t *testing.T) {
	manager := telegramTestManager(t)
	var calls atomic.Int32
	telegramTestRun(t, manager, func(ctx context.Context, input bin.Encoder, output bin.Decoder) error {
		request, ok := input.(*tg.ChannelsGetChannelsRequest)
		if !ok {
			return fmt.Errorf("unexpected snapshot request %T", input)
		}
		if ctx.Value(telegramPrivateContextKey{}) != true {
			t.Error("snapshot read did not retain private media context")
		}
		if calls.Add(1) != 1 || len(request.ID) != 2 {
			t.Errorf("snapshot batch calls=%d ids=%d", calls.Load(), len(request.ID))
		}
		for index, reference := range request.ID {
			channel := reference.(*tg.InputChannel)
			if channel.ChannelID != int64(index+7) || channel.AccessHash != int64(index+17) {
				t.Errorf("reference=%+v", channel)
			}
		}
		output.(*tg.MessagesChatsBox).Chats = &tg.MessagesChats{Chats: []tg.ChatClass{
			&tg.Channel{ID: 7, AccessHash: 17, Title: "Seven", Username: "seven", Broadcast: true},
			&tg.Channel{ID: 8, AccessHash: 18, Title: "Eight", Megagroup: true},
		}}
		return nil
	})
	result, err := manager.channelSnapshots(context.Background(), nativeInput{Channels: []telegramChannelReference{
		{ChannelID: 7, AccessHash: 17}, {ChannelID: 8, AccessHash: 18},
	}})
	if err != nil || len(result.Items) != 2 || result.Items[0].Title != "Seven" || result.Items[1].Username != "" || calls.Load() != 1 {
		t.Fatalf("snapshots=%+v calls=%d err=%v", result, calls.Load(), err)
	}
	if _, err := manager.channelSnapshots(context.Background(), nativeInput{Channels: []telegramChannelReference{{ChannelID: 7}}}); err == nil {
		t.Fatal("invalid access hash was accepted")
	}
}

func TestTelegramFFIInputAndUnconfiguredDispatch(t *testing.T) {
	manager := telegramTestManager(t)
	nativeState.Lock()
	previous := nativeState.engine
	nativeState.engine = manager.engine
	nativeState.Unlock()
	t.Cleanup(func() { nativeState.Lock(); nativeState.engine = previous; nativeState.Unlock() })
	response := NativeRequest("{\"action\":\"tgStatus\"}")
	var envelope struct {
		OK    bool
		Data  telegramAuthStatus
		Error string
	}
	if err := json.Unmarshal([]byte(response), &envelope); err != nil || !envelope.OK || envelope.Data.State != "unconfigured" {
		t.Fatalf("FFI=%s err=%v", response, err)
	}
	response = NativeRequest("{\"action\":\"tgSaveCredentials\",\"apiId\":1,\"apiHash\":\"invalid\"}")
	if err := json.Unmarshal([]byte(response), &envelope); err != nil || envelope.OK {
		t.Fatalf("invalid FFI=%s err=%v", response, err)
	}
	if data, err := nativeDispatch(nativeInput{Action: "tgAuthCancel"}); err != nil || data.(telegramAuthStatus).State != "unconfigured" {
		t.Fatalf("cancel=%+v err=%v", data, err)
	}
}

func TestTelegramQRTokenRefreshAndCancel(t *testing.T) {
	manager := telegramTestManager(t)
	var exports atomic.Int32
	run := telegramTestRun(t, manager, func(ctx context.Context, input bin.Encoder, output bin.Decoder) error {
		if _, ok := input.(*tg.AuthExportLoginTokenRequest); !ok {
			return fmt.Errorf("unexpected QR request %T", input)
		}
		count := exports.Add(1)
		expires := time.Now().Add(time.Minute).Unix()
		if count == 1 {
			expires = time.Now().Unix() - 1
		}
		output.(*tg.AuthLoginTokenBox).LoginToken = &tg.AuthLoginToken{Token: []byte(fmt.Sprint(count)), Expires: int(expires)}
		return nil
	})
	_ = run
	manager.mu.Lock()
	manager.status.State = "logged_out"
	manager.mu.Unlock()
	status, err := manager.startQR(context.Background())
	if err != nil || status.State != "qr_waiting" {
		t.Fatalf("QR=%+v err=%v", status, err)
	}
	first := status.TokenURL
	telegramEventually(t, func() bool {
		status := manager.snapshot()
		return status.State == "qr_waiting" && status.TokenURL != first && exports.Load() >= 2
	})
	status, err = manager.authAction(context.Background(), nativeInput{Action: "tgAuthCancel"})
	if err != nil || status.State != "logged_out" || status.TokenURL != "" || status.Connected {
		t.Fatalf("cancel=%+v err=%v", status, err)
	}
}

func TestTelegramConcurrentReadersRespectLimits(t *testing.T) {
	manager := telegramTestManager(t)
	var active, maxActive atomic.Int32
	release := make(chan struct{})
	manager.media.fetch = func(ctx context.Context, asset *telegramMediaAsset, offset int64, limit int) ([]byte, error) {
		count := active.Add(1)
		defer active.Add(-1)
		for old := maxActive.Load(); count > old; old = maxActive.Load() {
			if maxActive.CompareAndSwap(old, count) {
				break
			}
		}
		select {
		case <-release:
			return make([]byte, limit), nil
		case <-ctx.Done():
			return nil, ctx.Err()
		}
	}
	key, _, err := manager.media.register(context.Background(), "parallel-video", telegramMediaAsset{size: 8 * telegramChunkSize, name: "video.mp4", mime: "video/mp4"})
	if err != nil {
		t.Fatal(err)
	}
	asset, _ := manager.media.asset(key)
	var workers sync.WaitGroup
	failures := make(chan error, 8)
	for index := 0; index < 8; index++ {
		workers.Add(1)
		go func(index int) {
			defer workers.Done()
			_, err := manager.media.block(context.Background(), asset, int64(index)*telegramChunkSize)
			if err != nil {
				failures <- err
			}
		}(index)
	}
	telegramEventually(t, func() bool { return active.Load() == 3 })
	close(release)
	workers.Wait()
	close(failures)
	for err := range failures {
		t.Error(err)
	}
	if maxActive.Load() != 3 {
		t.Fatalf("concurrent file reads=%d", maxActive.Load())
	}
}

func TestTelegramNetworkResetUsesUpdatedProxy(t *testing.T) {
	manager := telegramTestManager(t)
	connected := make(chan struct{}, 1)
	proxyServer := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		if request.Method != "CONNECT" {
			writer.WriteHeader(400)
			return
		}
		conn, buffer, err := writer.(http.Hijacker).Hijack()
		if err != nil {
			return
		}
		defer conn.Close()
		_, _ = buffer.WriteString("HTTP/1.1 200 Connection Established\r\n\r\n")
		if err := buffer.Flush(); err != nil {
			return
		}
		select {
		case connected <- struct{}{}:
		default:
		}
		_, _ = io.Copy(io.Discard, conn)
	}))
	defer proxyServer.Close()
	oldRun := telegramTestRun(t, manager, func(context.Context, bin.Encoder, bin.Decoder) error { return nil })
	manager.status.User = &telegramUser{ID: 123, FirstName: "Authorized"}
	route, _ := url.Parse(proxyServer.URL)
	router := manager.engine.downloader.proxyRouter
	router.mu.Lock()
	router.sources = map[string]proxyRoute{"telegram": {mode: "manual", manual: route}}
	router.mu.Unlock()
	manager.engine.resetNetwork()
	if status := manager.snapshot(); status.State != "authorized" || status.User == nil || status.User.ID != 123 || status.Connected {
		t.Fatalf("network reset lost authorization=%+v", status)
	}
	if !errors.Is(oldRun.ctx.Err(), context.Canceled) {
		t.Fatal("old Telegram connection survived network reset")
	}
	select {
	case <-connected:
	case <-time.After(3 * time.Second):
		t.Fatal("new Telegram connection did not use updated proxy")
	}
	manager.stop()
}

func TestTelegramPrivateFilesExcludedFromBackup(t *testing.T) {
	manager := telegramTestManager(t)
	manager.engine.downloader.cfg.dataDir = manager.engine.directory
	manifest, code := moduleBundleFixture(t)
	if err := manager.engine.downloader.writeModuleLocked("jsexample", []byte(manifest), []byte(code)); err != nil {
		t.Fatal(err)
	}
	if _, err := manager.saveCredentials(nativeInput{APIID: 1, APIHash: strings.Repeat("a", 32)}); err != nil {
		t.Fatal(err)
	}
	if err := manager.storage.StoreSession(context.Background(), []byte("private-session")); err != nil {
		t.Fatal(err)
	}
	body, err := json.Marshal(map[string]any{"schema": 1, "app": "zhenguojian", "modules": []string{"jsexample"}})
	if err != nil {
		t.Fatal(err)
	}
	file, err := manager.engine.exportBackupArchive(context.Background(), body)
	if err != nil {
		t.Fatal(err)
	}
	archive, err := zip.OpenReader(file)
	if err != nil {
		t.Fatal(err)
	}
	defer archive.Close()
	if len(archive.File) != 3 {
		t.Fatalf("backup entries=%d", len(archive.File))
	}
	for _, entry := range archive.File {
		if strings.Contains(entry.Name, "telegram") {
			t.Fatalf("private Telegram file exported: %s", entry.Name)
		}
	}
}

func TestTelegramDialogsPinnedPageDoesNotSkipUnpinnedHistory(t *testing.T) {
	manager := telegramTestManager(t)
	var calls int
	telegramTestRun(t, manager, func(ctx context.Context, input bin.Encoder, output bin.Decoder) error {
		request, ok := input.(*tg.MessagesGetDialogsRequest)
		if !ok {
			return fmt.Errorf("unexpected request %T", input)
		}
		calls++
		if calls == 1 {
			if request.ExcludePinned {
				t.Fatal("first page excluded pinned dialogs")
			}
			output.(*tg.MessagesDialogsBox).Dialogs = &tg.MessagesDialogsSlice{
				Count:    2,
				Dialogs:  []tg.DialogClass{&tg.Dialog{Pinned: true, Peer: &tg.PeerChannel{ChannelID: 7}, TopMessage: 100}},
				Chats:    []tg.ChatClass{&tg.Channel{ID: 7, AccessHash: 17, Broadcast: true}},
				Messages: []tg.MessageClass{&tg.Message{ID: 100, PeerID: &tg.PeerChannel{ChannelID: 7}, Date: 123}},
			}
		} else {
			if !request.ExcludePinned || request.OffsetID != 0 {
				t.Fatalf("pinned cursor skipped history: %+v", request)
			}
			output.(*tg.MessagesDialogsBox).Dialogs = &tg.MessagesDialogs{
				Dialogs: []tg.DialogClass{&tg.Dialog{Peer: &tg.PeerChannel{ChannelID: 8}, TopMessage: 200}},
				Chats:   []tg.ChatClass{&tg.Channel{ID: 8, AccessHash: 18, Broadcast: true}},
			}
		}
		return nil
	})
	first, err := manager.dialogs(context.Background(), nativeInput{Limit: 1})
	if err != nil || !first.HasMore || first.NextCursor == nil || first.Items[0].ChannelID != 7 {
		t.Fatalf("first=%+v err=%v", first, err)
	}
	next, err := manager.dialogs(context.Background(), nativeInput{Limit: 1, Cursor: *first.NextCursor})
	if err != nil || next.HasMore || len(next.Items) != 1 || next.Items[0].ChannelID != 8 || calls != 2 {
		t.Fatalf("next=%+v calls=%d err=%v", next, calls, err)
	}
}
