package core

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/gotd/td/bin"
	"github.com/gotd/td/tg"
	"github.com/gotd/td/tgerr"
)

func TestTelegramPrivateAndIncognitoMediaDiskPolicy(t *testing.T) {
	for _, test := range []struct {
		name      string
		mode      string
		requested string
		private   bool
		assetOnly bool
		wantDisk  bool
	}{
		{name: "public", mode: "off", wantDisk: true},
		{name: "adult", mode: "adult", requested: "adult", wantDisk: true},
		{name: "private", mode: "off", private: true},
		{name: "private-adult", mode: "adult", private: true},
		{name: "asset-private", mode: "off", assetOnly: true},
		{name: "all", mode: "all"},
		{name: "request-all", mode: "off", requested: "all"},
	} {
		t.Run(test.name, func(t *testing.T) {
			manager := telegramTestManager(t)
			manager.engine.downloader.incognito.Store(test.mode)
			ctx := context.WithValue(context.Background(), telegramPrivateContextKey{}, test.private)
			ctx = context.WithValue(ctx, nativeIncognitoKey{}, test.requested)
			key, _, err := manager.media.register(ctx, "privacy", telegramMediaAsset{private: test.assetOnly, image: true, size: 5, data: []byte("image"), name: "image.jpg"})
			if err != nil {
				t.Fatal(err)
			}
			asset, _ := manager.media.asset(key)
			if asset.private == test.wantDisk {
				t.Fatalf("private=%v wantDisk=%v", asset.private, test.wantDisk)
			}
			if data, err := manager.media.image(context.Background(), asset); err != nil || string(data) != "image" {
				t.Fatalf("data=%q err=%v", data, err)
			}
			_, err = os.Stat(filepath.Join(manager.media.directory, asset.diskKey+".blob"))
			if test.wantDisk && err != nil || !test.wantDisk && !os.IsNotExist(err) {
				t.Fatalf("disk policy err=%v", err)
			}
		})
	}
}

func TestTelegramAuthLossRevokesTokensAndActiveReads(t *testing.T) {
	manager := telegramTestManager(t)
	run := telegramTestRun(t, manager, func(context.Context, bin.Encoder, bin.Decoder) error { return nil })
	manager.status.User = &telegramUser{ID: 1}
	manager.channels[7] = &tg.Channel{ID: 7}
	key, address, err := manager.media.register(context.Background(), "auth-loss", telegramMediaAsset{size: 10})
	if err != nil {
		t.Fatal(err)
	}
	asset, _ := manager.media.asset(key)
	manager.onAuthLost(&telegramRun{}, errors.New("stale"))
	if _, ok := manager.media.asset(key); !ok {
		t.Fatal("stale connection revoked current token")
	}
	started := make(chan struct{})
	manager.media.fetch = func(ctx context.Context, _ *telegramMediaAsset, _ int64, _ int) ([]byte, error) {
		close(started)
		<-ctx.Done()
		return nil, ctx.Err()
	}
	done := make(chan error, 1)
	go func() { _, err := manager.media.block(context.Background(), asset, 0); done <- err }()
	<-started
	manager.onAuthLost(run, errors.New("AUTH_KEY_UNREGISTERED"))
	select {
	case err := <-done:
		if !errors.Is(err, context.Canceled) {
			t.Fatal(err)
		}
	case <-time.After(3 * time.Second):
		t.Fatal("auth loss retained active media read")
	}
	if _, ok := manager.media.asset(key); ok || manager.snapshot().User != nil || len(manager.channels) != 0 {
		t.Fatal("auth loss retained authorization or media capability")
	}
	request := httptest.NewRequest("GET", address, nil)
	request.RemoteAddr = "127.0.0.1:1234"
	writer := httptest.NewRecorder()
	manager.media.serve(writer, request, key)
	if writer.Code != 410 {
		t.Fatalf("revoked gateway status=%d", writer.Code)
	}
}

func TestTelegramSaveRejectsPrivateDirectoriesAndSymlinks(t *testing.T) {
	manager := telegramTestManager(t)
	key, _, err := manager.media.register(context.Background(), "save-path", telegramMediaAsset{image: true, size: 1, data: []byte("x"), name: "CON.txt"})
	if err != nil {
		t.Fatal(err)
	}
	for _, root := range []string{manager.engine.directory, manager.engine.cacheDirectory} {
		destination := filepath.Join(root, "new", "nested", "file.bin")
		if _, err := manager.saveMedia(context.Background(), nativeInput{MediaKey: key, File: destination}); err == nil {
			t.Fatalf("accepted private destination %s", destination)
		}
		if _, err := os.Stat(filepath.Join(root, "new")); !os.IsNotExist(err) {
			t.Fatalf("rejected path created directories: %v", err)
		}
		t.Run("symlink-"+filepath.Base(root), func(t *testing.T) {
			alias := filepath.Join(t.TempDir(), "alias")
			if err := os.Symlink(root, alias); err != nil {
				t.Skip(err)
			}
			if _, err := manager.saveMedia(context.Background(), nativeInput{MediaKey: key, File: filepath.Join(alias, "new", "file.bin")}); err == nil {
				t.Fatal("accepted symlink into private directory")
			}
		})
	}
	t.Run("dangling-symlink", func(t *testing.T) {
		brokenAlias := filepath.Join(t.TempDir(), "broken-alias")
		if err := os.Symlink(filepath.Join(manager.engine.directory, "missing"), brokenAlias); err != nil {
			t.Skip(err)
		}
		if _, err := manager.saveMedia(context.Background(), nativeInput{MediaKey: key, File: filepath.Join(brokenAlias, "nested", "file.bin")}); err == nil {
			t.Fatal("accepted dangling symlink into private directory")
		}
		if _, err := os.Stat(filepath.Join(manager.engine.directory, "missing")); !os.IsNotExist(err) {
			t.Fatalf("rejected symlink created private directories: %v", err)
		}
	})
	result, err := manager.saveMedia(context.Background(), nativeInput{MediaKey: key})
	if err != nil || filepath.Base(result.(map[string]any)["file"].(string)) != "_CON.txt" {
		t.Fatalf("sanitized save=%v err=%v", result, err)
	}
	for input, want := range map[string]string{
		`C:\path\A:*?"<>|.mp4`: "A_______.mp4",
		"nul.TXT":              "_nul.TXT",
		"LPT9.log":             "_LPT9.log",
		"COM1":                 "_COM1",
		"CONIN$":               "_CONIN$",
		"... ":                 "telegram-media",
		"movie.mp4. ":          "movie.mp4",
	} {
		if got := telegramMediaFileName(input); got != want {
			t.Errorf("name=%q got=%q want=%q", input, got, want)
		}
	}
}

func TestTelegramSavePathWithMissingPrivateRoots(t *testing.T) {
	root, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	engine := &nativeEngine{directory: filepath.Join(root, "new", "data"), cacheDirectory: filepath.Join(root, "new", "cache")}
	destination := filepath.Join(root, "export", "file.bin")
	if result, err := telegramMediaSavePath(engine, destination); err != nil || result != destination {
		t.Fatalf("fresh roots: result=%q err=%v", result, err)
	}
	for _, private := range []string{engine.directory, engine.cacheDirectory} {
		if _, err := telegramMediaSavePath(engine, filepath.Join(private, "nested", "file.bin")); err == nil {
			t.Fatalf("accepted missing private root %q", private)
		}
	}
	t.Run("ancestor-symlink", func(t *testing.T) {
		alias := filepath.Join(t.TempDir(), "alias")
		if err := os.Symlink(root, alias); err != nil {
			t.Skip(err)
		}
		engine.directory = filepath.Join(alias, "new", "data")
		if _, err := telegramMediaSavePath(engine, filepath.Join(root, "new", "data", "file.bin")); err == nil {
			t.Fatal("accepted symlink ancestor into missing private root")
		}
	})
}

func TestTelegramRepliesRespectPeerQuoteAndSender(t *testing.T) {
	manager := telegramTestManager(t)
	manager.users[3] = &tg.User{ID: 3, FirstName: "Fetched"}
	channel := &tg.Channel{ID: 7}
	for _, peer := range []tg.PeerClass{nil, &tg.PeerChannel{ChannelID: 7}, &tg.PeerChannel{ChannelID: 8}, &tg.PeerUser{UserID: 7}, &tg.PeerChat{ChatID: 7}} {
		for _, quoted := range []bool{false, true} {
			reply := &tg.MessageReplyHeader{ReplyToMsgID: 5, ReplyToPeerID: peer}
			if quoted {
				reply.QuoteText = "Exact quote"
				reply.ReplyFrom = tg.MessageFwdHeader{FromName: "Original sender"}
			}
			message, err := manager.parseMessage(context.Background(), channel, &tg.Message{ID: 10, ReplyTo: reply}, map[int]*tg.Message{5: {ID: 5, FromID: &tg.PeerUser{UserID: 3}, Message: "Fetched message", Media: &tg.MessageMediaEmpty{}}})
			if err != nil {
				t.Fatal(err)
			}
			wantText, wantSender := "", ""
			same := peer == nil || telegramSamePeer(peer, &tg.PeerChannel{ChannelID: 7})
			if same {
				wantText, wantSender = "Fetched message", "Fetched"
			}
			if quoted {
				wantText, wantSender = "Exact quote", "Original sender"
			}
			if message.ReplyTo.Excerpt != wantText || message.ReplyTo.SenderName != wantSender || message.ReplyTo.HasMedia != same {
				t.Fatalf("peer=%T quoted=%v reply=%+v", peer, quoted, message.ReplyTo)
			}
		}
	}
}

func TestTelegramFileReferenceRefreshAndRetryLimit(t *testing.T) {
	for _, kind := range []string{"photo", "document", "thumbnail", "cover", "webpage"} {
		t.Run(kind, func(t *testing.T) {
			manager := telegramTestManager(t)
			channel := &tg.Channel{ID: 7, AccessHash: 17}
			manager.channels[7] = channel
			photo := &tg.Photo{ID: 20, DCID: 4, AccessHash: 30, FileReference: []byte("fresh-photo"), Sizes: []tg.PhotoSizeClass{&tg.PhotoSize{Type: "x", W: 10, H: 10, Size: 5}}}
			document := &tg.Document{ID: 21, DCID: 4, AccessHash: 31, FileReference: []byte("fresh-document"), Size: 5, Thumbs: []tg.PhotoSizeClass{&tg.PhotoSize{Type: "m", W: 10, H: 10, Size: 5}}}
			media := tg.MessageMediaClass(&tg.MessageMediaPhoto{Photo: photo})
			location := tg.InputFileLocationClass(&tg.InputPhotoFileLocation{ID: 20, ThumbSize: "x"})
			wantReference := "fresh-photo"
			if kind == "document" || kind == "thumbnail" {
				media = &tg.MessageMediaDocument{Document: document}
				location = &tg.InputDocumentFileLocation{ID: 21}
				wantReference = "fresh-document"
				if kind == "thumbnail" {
					location.(*tg.InputDocumentFileLocation).ThumbSize = "m"
				}
			} else if kind == "cover" {
				media = &tg.MessageMediaDocument{Document: document, VideoCover: photo}
			} else if kind == "webpage" {
				media = &tg.MessageMediaWebPage{Webpage: &tg.WebPage{Photo: photo}}
			}
			var fetches, refreshes atomic.Int32
			var failAgain atomic.Bool
			invoker := telegramTestInvoker(func(ctx context.Context, input bin.Encoder, output bin.Decoder) error {
				switch request := input.(type) {
				case *tg.UploadGetFileRequest:
					fetches.Add(1)
					var reference []byte
					switch value := request.Location.(type) {
					case *tg.InputPhotoFileLocation:
						reference = value.FileReference
						if value.ThumbSize != "x" {
							t.Errorf("photo variant=%q", value.ThumbSize)
						}
					case *tg.InputDocumentFileLocation:
						reference = value.FileReference
						if kind == "thumbnail" && value.ThumbSize != "m" {
							t.Errorf("document variant=%q", value.ThumbSize)
						}
					}
					if string(reference) != wantReference || failAgain.Load() {
						return tgerr.New(400, "FILE_REFERENCE_EXPIRED")
					}
					output.(*tg.UploadFileBox).File = &tg.UploadFile{Bytes: []byte("media")}
					return nil
				case *tg.ChannelsGetMessagesRequest:
					refreshes.Add(1)
					if request.Channel.(*tg.InputChannel).ChannelID != 7 || len(request.ID) != 1 || request.ID[0].(*tg.InputMessageID).ID != 10 {
						t.Errorf("refresh request=%+v", request)
					}
					output.(*tg.MessagesMessagesBox).Messages = &tg.MessagesChannelMessages{Messages: []tg.MessageClass{&tg.Message{ID: 10, PeerID: &tg.PeerChannel{ChannelID: 7}, Media: media}}}
					return nil
				default:
					return fmt.Errorf("unexpected RPC %T", input)
				}
			})
			run := telegramTestRun(t, manager, invoker)
			run.fileDC = func(context.Context, int) (tg.Invoker, error) { return invoker, nil }
			ctx := context.WithValue(context.Background(), telegramMediaSourceContextKey{}, telegramMediaSource{channelID: 7, messageID: 10})
			key, _, err := manager.media.register(ctx, "expired", telegramMediaAsset{location: location, dc: 2, size: 5})
			if err != nil {
				t.Fatal(err)
			}
			asset, _ := manager.media.asset(key)
			if data, err := manager.media.fetchTelegram(context.Background(), asset, 0, telegramChunkSize); err != nil || string(data) != "media" || fetches.Load() != 2 || refreshes.Load() != 1 {
				t.Fatalf("data=%q fetches=%d refreshes=%d err=%v", data, fetches.Load(), refreshes.Load(), err)
			}
			failAgain.Store(true)
			fetches.Store(0)
			refreshes.Store(0)
			if _, err := manager.media.fetchTelegram(context.Background(), asset, 0, telegramChunkSize); !tgerr.Is(err, "FILE_REFERENCE_EXPIRED") || fetches.Load() != 2 || refreshes.Load() != 1 {
				t.Fatalf("retry limit fetches=%d refreshes=%d err=%v", fetches.Load(), refreshes.Load(), err)
			}
		})
	}
}

func TestTelegramMessagesByIDsHydratePrivateMedia(t *testing.T) {
	manager := telegramTestManager(t)
	nativeState.Lock()
	previous := nativeState.engine
	nativeState.engine = manager.engine
	nativeState.Unlock()
	t.Cleanup(func() { nativeState.Lock(); nativeState.engine = previous; nativeState.Unlock() })
	manager.channels[7] = &tg.Channel{ID: 7, AccessHash: 17}
	var calls int
	telegramTestRun(t, manager, func(ctx context.Context, input bin.Encoder, output bin.Decoder) error {
		request, ok := input.(*tg.ChannelsGetMessagesRequest)
		if !ok {
			return fmt.Errorf("unexpected RPC %T", input)
		}
		calls++
		if len(request.ID) != 2 || request.Channel.(*tg.InputChannel).AccessHash != 17 {
			t.Errorf("by-ids request=%+v", request)
		}
		photo := &tg.Photo{ID: 20, DCID: 2, Sizes: []tg.PhotoSizeClass{&tg.PhotoSize{Type: "x", W: 10, H: 10, Size: 5}}}
		output.(*tg.MessagesMessagesBox).Messages = &tg.MessagesChannelMessages{Messages: []tg.MessageClass{
			&tg.Message{ID: 10, PeerID: &tg.PeerChannel{ChannelID: 7}, GroupedID: 8, Media: &tg.MessageMediaPhoto{Photo: photo}},
			&tg.Message{ID: 11, PeerID: &tg.PeerChannel{ChannelID: 7}, GroupedID: 8, Message: "caption"},
			&tg.Message{ID: 12, PeerID: &tg.PeerChannel{ChannelID: 7}},
			&tg.Message{ID: 10, PeerID: &tg.PeerChannel{ChannelID: 8}},
		}}
		return nil
	})
	var input nativeInput
	if err := json.Unmarshal([]byte(`{"action":"tgMessagesByIds","channelId":7,"accessHash":17,"messageIds":[11,10,10],"private":true}`), &input); err != nil {
		t.Fatal(err)
	}
	result, err := nativeDispatch(input)
	if err != nil {
		t.Fatal(err)
	}
	items := result.([]telegramMessage)
	if err != nil || len(items) != 1 || !reflect.DeepEqual(items[0].MessageIDs, []int{10, 11}) || len(items[0].Media) != 1 || calls != 1 {
		t.Fatalf("items=%+v calls=%d err=%v", items, calls, err)
	}
	asset, ok := manager.media.asset(items[0].Media[0].MediaKey)
	if !ok || !asset.private || asset.channelID != 7 || asset.messageID != 10 {
		t.Fatalf("hydrated asset=%+v", asset)
	}
	for _, ids := range [][]int{nil, {0}, {-1}, make([]int, 101)} {
		if _, err := manager.messagesByIDs(context.Background(), nativeInput{ChannelID: 7, MessageIDs: ids}); err == nil {
			t.Fatalf("invalid ids accepted: %v", ids)
		}
	}
}

func TestTelegramProxyTunnelSurvivesDialContextCancellation(t *testing.T) {
	proxyServer := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		conn, buffer, err := writer.(http.Hijacker).Hijack()
		if err != nil {
			return
		}
		defer conn.Close()
		_, _ = buffer.WriteString("HTTP/1.1 200 Connection Established\r\n\r\n")
		if err := buffer.Flush(); err != nil {
			return
		}
		data := make([]byte, 4)
		if _, err := io.ReadFull(conn, data); err != nil {
			return
		}
		_, _ = conn.Write(data)
	}))
	defer proxyServer.Close()
	route, _ := url.Parse(proxyServer.URL)
	router := &proxyRouter{mode: "direct", sources: map[string]proxyRoute{"telegram": {mode: "manual", manual: route}}}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	conn, err := telegramDial(router)(ctx, "tcp", "149.154.167.50:443")
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	cancel()
	if err := conn.SetDeadline(time.Now().Add(3 * time.Second)); err != nil {
		t.Fatal(err)
	}
	if _, err := conn.Write([]byte("ping")); err != nil {
		t.Fatal(err)
	}
	data := make([]byte, 4)
	if _, err := io.ReadFull(conn, data); err != nil || string(data) != "ping" {
		t.Fatalf("handed-off tunnel=%q err=%v", data, err)
	}
}

func TestTelegramLogoutLocalSuccessDespiteRemoteError(t *testing.T) {
	manager := telegramTestManager(t)
	telegramTestRun(t, manager, func(context.Context, bin.Encoder, bin.Decoder) error { return errors.New("remote unavailable") })
	manager.status.User = &telegramUser{ID: 1}
	if err := manager.storage.StoreSession(context.Background(), []byte("session")); err != nil {
		t.Fatal(err)
	}
	key, _, err := manager.media.register(context.Background(), "logout", telegramMediaAsset{})
	if err != nil {
		t.Fatal(err)
	}
	status, err := manager.logout(context.Background())
	if err != nil || status.State != "logged_out" || status.User != nil || status.Error != "" {
		t.Fatalf("logout=%+v err=%v", status, err)
	}
	if _, err := os.Stat(manager.storage.path); !os.IsNotExist(err) {
		t.Fatalf("session retained: %v", err)
	}
	if _, ok := manager.media.asset(key); ok {
		t.Fatal("logout retained token")
	}
}

func TestTelegramStatusAvatarFailureKeepsAuthError(t *testing.T) {
	manager := telegramTestManager(t)
	telegramTestRun(t, manager, func(context.Context, bin.Encoder, bin.Decoder) error { return nil })
	manager.status.User = &telegramUser{ID: 1}
	manager.status.Error = "authorization marker"
	manager.users[1] = &tg.User{ID: 1, Photo: &tg.UserProfilePhoto{PhotoID: 2}}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	status := manager.statusResult(ctx)
	if status.Error != "authorization marker" || status.State != "authorized" {
		t.Fatalf("avatar changed auth status=%+v", status)
	}
}

func TestTelegramClearMediaDispatchRevokesCachedAssets(t *testing.T) {
	manager := telegramTestManager(t)
	nativeState.Lock()
	previous := nativeState.engine
	nativeState.engine = manager.engine
	nativeState.Unlock()
	t.Cleanup(func() { nativeState.Lock(); nativeState.engine = previous; nativeState.Unlock() })
	key, _, err := manager.media.register(context.Background(), "dispatch-clear", telegramMediaAsset{image: true, size: 5, data: []byte("image")})
	if err != nil {
		t.Fatal(err)
	}
	asset, _ := manager.media.asset(key)
	if _, err := manager.media.image(context.Background(), asset); err != nil {
		t.Fatal(err)
	}
	if result, err := nativeDispatch(nativeInput{Action: "tgClearMedia"}); err != nil || result != true {
		t.Fatalf("clear=%v err=%v", result, err)
	}
	if _, ok := manager.media.asset(key); ok {
		t.Fatal("clear retained token")
	}
	if _, err := manager.media.image(context.Background(), asset); !errors.Is(err, context.Canceled) {
		t.Fatalf("revoked image read=%v", err)
	}
	if _, err := manager.media.block(context.Background(), asset, 0); !errors.Is(err, context.Canceled) {
		t.Fatalf("revoked block read=%v", err)
	}
}

func TestTelegramStatusRestartsCompletedConnection(t *testing.T) {
	manager := telegramTestManager(t)
	connected := make(chan struct{}, 1)
	proxyServer := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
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
	manager.status.User = &telegramUser{ID: 123}
	route, _ := url.Parse(proxyServer.URL)
	manager.engine.downloader.proxyRouter.sources = map[string]proxyRoute{"telegram": {mode: "manual", manual: route}}
	oldRun.cancel()
	<-oldRun.done
	status := manager.statusResult(context.Background())
	manager.mu.Lock()
	restarted := manager.run != nil && manager.run != oldRun
	manager.mu.Unlock()
	if !restarted || status.State != "authorized" || status.Connected || status.User == nil || status.User.ID != 123 {
		t.Fatalf("restart=%v status=%+v", restarted, status)
	}
	select {
	case <-connected:
	case <-time.After(3 * time.Second):
		t.Fatal("status polling did not restart completed run")
	}
	manager.stop()
}

func TestTelegramIncognitoTransitionsMatchAllMode(t *testing.T) {
	manager := telegramTestManager(t)
	for _, transition := range []struct {
		from, to      string
		clear, revoke bool
	}{
		{from: "off", to: "adult"},
		{from: "adult", to: "off"},
		{from: "adult", to: "adult", clear: true},
		{from: "adult", to: "all", revoke: true},
		{from: "all", to: "adult", revoke: true},
		{from: "all", to: "off", revoke: true},
		{from: "all", to: "all", clear: true, revoke: true},
	} {
		manager.engine.downloader.incognito.Store(transition.from)
		key, _, err := manager.media.register(context.Background(), fmt.Sprintf("transition-%+v", transition), telegramMediaAsset{})
		if err != nil {
			t.Fatal(err)
		}
		manager.engine.syncIncognito(transition.to, transition.clear)
		if _, ok := manager.media.asset(key); ok == transition.revoke {
			t.Fatalf("transition=%+v retained=%v", transition, ok)
		}
	}
}

func TestTelegramAlbumCompletionDoesNotSkipInterleavedMessages(t *testing.T) {
	for _, filtered := range []bool{false, true} {
		t.Run(fmt.Sprint(filtered), func(t *testing.T) {
			manager := telegramTestManager(t)
			manager.channels[7] = &tg.Channel{ID: 7, AccessHash: 17}
			photo := &tg.Photo{ID: 20, DCID: 2, Sizes: []tg.PhotoSizeClass{&tg.PhotoSize{Type: "x", W: 10, H: 10, Size: 5}}}
			first := &tg.Message{ID: 100, PeerID: &tg.PeerChannel{ChannelID: 7}, GroupedID: 8, Media: &tg.MessageMediaPhoto{Photo: photo}}
			last := &tg.Message{ID: 98, PeerID: &tg.PeerChannel{ChannelID: 7}, GroupedID: 8, Media: &tg.MessageMediaDocument{Document: &tg.Document{ID: 21, DCID: 2, Size: 5, Attributes: []tg.DocumentAttributeClass{&tg.DocumentAttributeVideo{}}}}}
			gap := &tg.Message{ID: 99, PeerID: &tg.PeerChannel{ChannelID: 7}, Message: "gap", Media: &tg.MessageMediaPhoto{Photo: photo}}
			telegramTestRun(t, manager, func(ctx context.Context, input bin.Encoder, output bin.Decoder) error {
				switch request := input.(type) {
				case *tg.MessagesGetHistoryRequest:
					items := []tg.MessageClass{first}
					if request.OffsetID == 100 {
						items = []tg.MessageClass{gap}
					}
					output.(*tg.MessagesMessagesBox).Messages = &tg.MessagesChannelMessages{Messages: items}
				case *tg.MessagesSearchRequest:
					items := []tg.MessageClass{first}
					if request.OffsetID == 100 {
						items = []tg.MessageClass{gap}
					}
					output.(*tg.MessagesMessagesBox).Messages = &tg.MessagesChannelMessages{Messages: items}
				case *tg.ChannelsGetMessagesRequest:
					output.(*tg.MessagesMessagesBox).Messages = &tg.MessagesChannelMessages{Messages: []tg.MessageClass{first, gap, last}}
				default:
					return fmt.Errorf("unexpected RPC %T", input)
				}
				return nil
			})
			input := nativeInput{ChannelID: 7, Limit: 1}
			if filtered {
				input.MediaFilter = "photo"
			}
			page, err := manager.messages(context.Background(), input)
			wantMedia := 2
			if filtered {
				wantMedia = 1
			}
			if err != nil || page.NextOffsetID != 100 || len(page.Items) != 1 || len(page.Items[0].Media) != wantMedia {
				t.Fatalf("first page=%+v err=%v", page, err)
			}
			input.OffsetID = page.NextOffsetID
			next, err := manager.messages(context.Background(), input)
			if err != nil || len(next.Items) != 1 || next.Items[0].ID != 99 {
				t.Fatalf("gap skipped=%+v err=%v", next, err)
			}
		})
	}
}

type telegramDeletionStore struct {
	nativeStoreBackend
	onClose  func() error
	onReopen func() error
}

func (store telegramDeletionStore) close() error  { return store.onClose() }
func (store telegramDeletionStore) reopen() error { return store.onReopen() }

func TestTelegramDeleteAllDataHoldsMaintenanceUntilCleanup(t *testing.T) {
	manager := telegramTestManager(t)
	engine := manager.engine
	entered := make(chan struct{})
	release := make(chan struct{})
	engine.store = telegramDeletionStore{
		onClose: func() error { close(entered); <-release; return nil },
		onReopen: func() error {
			manager.mu.Lock()
			maintaining := manager.maintaining
			manager.mu.Unlock()
			if !maintaining {
				return errors.New("maintenance ended before cleanup")
			}
			if manager.operationMu.TryLock() {
				manager.operationMu.Unlock()
				return errors.New("operation lock released before cleanup")
			}
			for _, root := range []string{engine.directory, engine.cacheDirectory} {
				entries, err := os.ReadDir(root)
				if err != nil {
					return err
				}
				if len(entries) != 0 {
					return fmt.Errorf("cleanup incomplete: %s", root)
				}
			}
			return nil
		},
	}
	writeDataFile(t, filepath.Join(engine.cacheDirectory, "pending"))
	done := make(chan error, 1)
	go func() {
		leftovers, err := engine.deleteAllData()
		if len(leftovers) > 0 {
			err = fmt.Errorf("leftovers=%v err=%v", leftovers, err)
		}
		done <- err
	}()
	<-entered
	if manager.operationMu.TryLock() {
		manager.operationMu.Unlock()
		t.Error("operation lock released before directory cleanup")
	}
	if _, err := manager.ensure(context.Background()); err == nil || !strings.Contains(err.Error(), "重置") {
		t.Errorf("connections not suspended: %v", err)
	}
	close(release)
	if err := <-done; err != nil {
		t.Fatal(err)
	}
	manager.mu.Lock()
	maintaining := manager.maintaining
	manager.mu.Unlock()
	if maintaining {
		t.Fatal("maintenance was not released")
	}
	if !manager.operationMu.TryLock() {
		t.Fatal("operation lock was not released")
	}
	manager.operationMu.Unlock()
}

func TestTelegramClearCachePreservesConcurrentMediaDirectory(t *testing.T) {
	manager := telegramTestManager(t)
	manager.engine.covers = newNativeCoverCache(manager.engine.cacheDirectory, nil)
	reachedCoverClear := make(chan struct{})
	manager.engine.covers.pending["clear-boundary"] = &nativeCoverCall{cancel: func() { close(reachedCoverClear) }}
	key, _, err := manager.media.register(context.Background(), "old-token", telegramMediaAsset{})
	if err != nil {
		t.Fatal(err)
	}
	manager.engine.covers.diskMu.Lock()
	done := make(chan error, 1)
	go func() { done <- manager.engine.clearCache() }()
	<-reachedCoverClear
	manager.media.diskMu.Lock()
	file := filepath.Join(manager.media.directory, "new-image.blob")
	err = telegramPrivateWrite(file, []byte("concurrent cache"))
	manager.media.diskMu.Unlock()
	manager.engine.covers.diskMu.Unlock()
	if err != nil {
		t.Fatal(err)
	}
	if err := <-done; err != nil {
		t.Fatal(err)
	}
	if _, ok := manager.media.asset(key); ok {
		t.Fatal("clear retained old token")
	}
	if data, err := os.ReadFile(file); err != nil || string(data) != "concurrent cache" {
		t.Fatalf("concurrent media removed twice: %q %v", data, err)
	}
}
