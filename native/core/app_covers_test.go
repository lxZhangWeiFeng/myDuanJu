package core

import (
	"bytes"
	"context"
	"crypto/aes"
	"crypto/cipher"
	"errors"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

func TestNativeDecodeCoverSingleByteXOR(t *testing.T) {
	png := append([]byte{0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n'}, bytes.Repeat([]byte{0x42, 0x19, 0xef}, 120)...)
	key := byte(0x5a)
	encrypted := make([]byte, len(png)+1)
	encrypted[0] = key
	for index, value := range png {
		encrypted[index+1] = value ^ key
	}
	snapshot := append([]byte(nil), encrypted...)

	decoded := nativeDecodeCover(encrypted)
	if !bytes.Equal(decoded, png) {
		t.Fatalf("decoded png mismatch: got len %d, want len %d", len(decoded), len(png))
	}
	if !bytes.Equal(encrypted, snapshot) {
		t.Fatalf("nativeDecodeCover mutated input slice")
	}

	webp := append([]byte("RIFF\x24\x00\x00\x00WEBP"), bytes.Repeat([]byte{0x7c}, 20)...)
	webpEncrypted := make([]byte, len(webp)+1)
	webpEncrypted[0] = 0xc3
	for index, value := range webp {
		webpEncrypted[index+1] = value ^ 0xc3
	}
	if got := nativeDecodeCover(webpEncrypted); !bytes.Equal(got, webp) {
		t.Fatalf("decoded webp mismatch")
	}
}

func TestNativeDecodeCoverSingleByteXORRejectsInvalidOrTooShort(t *testing.T) {
	shortJPEG := []byte{0x33, 0xff ^ 0x33, 0xd8 ^ 0x33, 0xff ^ 0x33, 0x01, 0x02}
	if got := nativeDecodeCover(shortJPEG); !bytes.Equal(got, shortJPEG) {
		t.Fatalf("expected short payload to fall back unchanged")
	}

	garbage := bytes.Repeat([]byte{0x11, 0x22, 0x33, 0x44}, 16)
	if got := nativeDecodeCover(garbage); !bytes.Equal(got, garbage) {
		t.Fatalf("expected unrecognized payload to fall back unchanged")
	}
}

func TestNativeDecodeCoverFixedKeysTakePrecedenceOverSingleByteXOR(t *testing.T) {
	xorKey := []byte("2019ysapp7527")
	collision := make([]byte, 32)
	collision[0] = 0xaa
	collision[1] = 0xff ^ collision[0]
	collision[2] = 0xd8 ^ collision[0]
	collision[3] = 0xff ^ collision[0]
	want := make([]byte, len(collision))
	for index := 0; index < 4; index++ {
		want[index] = collision[index] ^ xorKey[index]
	}
	copy(want[4:12], "ftypavif")
	for index := 12; index < len(want); index++ {
		want[index] = byte(index)
	}
	for index := 4; index < len(collision); index++ {
		collision[index] = want[index] ^ xorKey[index%len(xorKey)]
	}

	if got := nativeDecodeCover(collision); !bytes.Equal(got, want) {
		t.Fatalf("expected fixed XOR key branch to win over single-byte XOR fallback")
	}

	jpeg := append([]byte{0xff, 0xd8, 0xff, 0xe0}, bytes.Repeat([]byte{0x21}, 28)...)
	block, err := aes.NewCipher([]byte("f5d965df75336270"))
	if err != nil {
		t.Fatalf("new aes cipher: %v", err)
	}
	encrypted := make([]byte, len(jpeg))
	cipher.NewCBCEncrypter(block, []byte("97b60394abc2fbe1")).CryptBlocks(encrypted, jpeg)
	if got := nativeDecodeCover(encrypted); !bytes.Equal(got, jpeg) {
		t.Fatalf("expected AES-CBC cover to decode cleanly")
	}
}

func TestNativeCoverCancellationReleasesSlot(t *testing.T) {
	started, canceled := make(chan struct{}), make(chan struct{})
	var startedOnce, canceledOnce sync.Once
	server := httptest.NewServer(http.HandlerFunc(func(_ http.ResponseWriter, request *http.Request) {
		startedOnce.Do(func() { close(started) })
		<-request.Context().Done()
		canceledOnce.Do(func() { close(canceled) })
	}))
	defer server.Close()
	cache := newNativeCoverCache(t.TempDir(), &Downloader{client: server.Client()})
	ctx, cancel := context.WithCancel(context.Background())
	result := make(chan error, 1)
	go func() {
		_, err := cache.loadAddress(ctx, LibraryDrama{ID: "cover-test:1", Source: "cover-test", Cover: server.URL}, false)
		result <- err
	}()
	<-started
	cancel()
	select {
	case err := <-result:
		if !errors.Is(err, context.Canceled) {
			t.Fatalf("取消请求返回 %v", err)
		}
	case <-time.After(time.Second):
		t.Fatal("取消调用方后封面请求未及时返回")
	}
	select {
	case <-canceled:
	case <-time.After(time.Second):
		t.Fatal("后台下载未收到取消")
	}
	deadline := time.Now().Add(time.Second)
	for time.Now().Before(deadline) {
		cache.mu.Lock()
		slots, pending := len(cache.slots), len(cache.pending)
		cache.mu.Unlock()
		if slots == 0 && pending == 0 {
			return
		}
		time.Sleep(time.Millisecond)
	}
	t.Fatal("取消后未及时释放封面槽位")
}

func TestNativeCoverSharedRequestSurvivesOneWaiterCancellation(t *testing.T) {
	started, canceled, release := make(chan struct{}), make(chan struct{}), make(chan struct{})
	var requests atomic.Int32
	var startedOnce, canceledOnce sync.Once
	image := []byte{0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n', 1, 2, 3}
	server := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		requests.Add(1)
		startedOnce.Do(func() { close(started) })
		select {
		case <-request.Context().Done():
			canceledOnce.Do(func() { close(canceled) })
		case <-release:
			_, _ = writer.Write(image)
		}
	}))
	defer server.Close()
	cache := newNativeCoverCache(t.TempDir(), &Downloader{client: server.Client()})
	drama := LibraryDrama{ID: "cover-test:2", Source: "cover-test", Cover: server.URL}
	firstContext, cancelFirst := context.WithCancel(context.Background())
	firstResult, secondResult := make(chan error, 1), make(chan error, 1)
	go func() {
		_, err := cache.loadAddress(firstContext, drama, false)
		firstResult <- err
	}()
	<-started
	go func() {
		path, err := cache.loadAddress(context.Background(), drama, false)
		if err == nil {
			if _, statErr := os.Stat(path); statErr != nil {
				err = statErr
			}
		}
		secondResult <- err
	}()
	deadline := time.Now().Add(time.Second)
	for time.Now().Before(deadline) {
		cache.mu.Lock()
		call := cache.pending
		waiters := 0
		for _, pending := range call {
			waiters = pending.waiters
		}
		cache.mu.Unlock()
		if waiters == 2 {
			break
		}
		time.Sleep(time.Millisecond)
	}
	cache.mu.Lock()
	waiters := 0
	for _, pending := range cache.pending {
		waiters = pending.waiters
	}
	cache.mu.Unlock()
	if waiters != 2 {
		t.Fatal("并发封面请求未合并")
	}
	cancelFirst()
	select {
	case err := <-firstResult:
		if !errors.Is(err, context.Canceled) {
			t.Fatalf("单个等待者取消返回 %v", err)
		}
	case <-time.After(time.Second):
		t.Fatal("取消等待者未及时返回")
	}
	select {
	case <-canceled:
		t.Fatal("单个等待者取消中断了共享下载")
	case <-time.After(30 * time.Millisecond):
	}
	close(release)
	select {
	case err := <-secondResult:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(time.Second):
		t.Fatal("剩余等待者未收到封面")
	}
}

func TestNativeCoverPruneRestoresAccountingOnRemoveError(t *testing.T) {
	cache := newNativeCoverCache(t.TempDir(), nil)
	blocked := filepath.Join(cache.directory, "blocked.img")
	if err := os.MkdirAll(blocked, 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(blocked, "child"), []byte("old cover"), 0600); err != nil {
		t.Fatal(err)
	}
	now := time.Now()
	old := nativeCoverEntry{size: 9, updatedAt: now.Add(-time.Hour), usedAt: now.Add(-time.Hour)}
	cache.entries["blocked"] = old
	cache.entries["missing"] = nativeCoverEntry{size: 4, usedAt: now}
	cache.touchDiskLocked("blocked")
	cache.touchDiskLocked("missing")
	cache.size = 13
	cache.limit = 1
	cache.mu.Lock()
	victims := cache.pruneLocked("")
	cache.mu.Unlock()
	if len(victims) != 2 {
		t.Fatalf("预期两个待淘汰条目，实际 %d", len(victims))
	}
	cache.removePruned(cache.detachPruned(victims))
	if cache.entries["blocked"] != old || cache.size != old.size || len(cache.entries) != 1 {
		t.Fatalf("淘汰失败或文件不存在后账目有误：entries=%v size=%d", cache.entries, cache.size)
	}
}

func TestNativeCoverWriteCancellationPreservesOrClearsCache(t *testing.T) {
	for _, mode := range []string{"waiter", "cancel-pending", "clear"} {
		t.Run(mode, func(t *testing.T) {
			image := []byte{0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n', 1, 2, 3}
			var requests atomic.Int32
			server := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, _ *http.Request) {
				if requests.Add(1) == 1 {
					_, _ = writer.Write(image[:8])
					return
				}
				_, _ = writer.Write(image)
			}))
			defer server.Close()
			cache := newNativeCoverCache(t.TempDir(), &Downloader{client: server.Client()})
			drama := LibraryDrama{ID: "cover-write-test:1", Source: "cover-write-test", Cover: server.URL}
			path, err := cache.loadAddress(t.Context(), drama, false)
			if err != nil {
				t.Fatal(err)
			}
			key := strings.TrimSuffix(filepath.Base(path), ".img")
			writeStarted, releaseWrite := make(chan struct{}), make(chan struct{})
			release := sync.OnceFunc(func() { close(releaseWrite) })
			defer release()
			cache.writeCacheFile = func(path string, data []byte) error {
				close(writeStarted)
				<-releaseWrite
				return writeNativeCacheFileWithoutSync(path, data)
			}
			ctx, cancel := context.WithCancel(t.Context())
			defer cancel()
			result := make(chan error, 1)
			go func() {
				_, err := cache.loadAddress(ctx, drama, true)
				result <- err
			}()
			select {
			case <-writeStarted:
			case <-time.After(time.Second):
				t.Fatal("封面刷新未开始写盘")
			}
			cache.mu.Lock()
			call := cache.pending[key]
			cache.mu.Unlock()
			if call == nil {
				t.Fatal("写盘期间未保留 pending 请求")
			}
			if hit, err := cache.loadAddress(t.Context(), drama, false); err != nil || hit != path {
				t.Fatalf("刷新期间未命中原缓存：%q, %v", hit, err)
			}
			if mode == "waiter" {
				cancel()
				select {
				case err := <-result:
					if !errors.Is(err, context.Canceled) {
						t.Fatalf("取消等待者返回 %v", err)
					}
				case <-time.After(time.Second):
					t.Fatal("取消等待者未及时返回")
				}
			} else if mode == "cancel-pending" {
				cache.cancelPending()
			}
			var clearDone chan struct{}
			if mode == "clear" {
				clearDone = make(chan struct{})
				go func() {
					_ = cache.clear()
					close(clearDone)
				}()
				deadline := time.Now().Add(time.Second)
				for {
					cache.mu.Lock()
					cancelled := call.cancelled
					cache.mu.Unlock()
					if cancelled {
						break
					}
					if time.Now().After(deadline) {
						t.Fatal("清理未取消正在写盘的请求")
					}
					time.Sleep(time.Millisecond)
				}
			}
			release()
			select {
			case <-call.done:
			case <-time.After(time.Second):
				t.Fatal("封面写盘任务未完成")
			}
			if clearDone != nil {
				select {
				case <-clearDone:
				case <-time.After(time.Second):
					t.Fatal("缓存清理未完成")
				}
			}
			if mode != "waiter" {
				if err := <-result; !errors.Is(err, context.Canceled) {
					t.Fatalf("显式取消返回 %v", err)
				}
			}
			cache.mu.Lock()
			entry, found := cache.entries[key]
			size := cache.size
			cache.mu.Unlock()
			if mode == "waiter" {
				body, err := os.ReadFile(path)
				if err != nil || !bytes.Equal(body, image) || !found || entry.size != int64(len(image)) || size != entry.size {
					t.Fatalf("普通等待者取消破坏了有效缓存：entry=%+v found=%t size=%d read=%v", entry, found, size, err)
				}
				if _, err := cache.loadAddress(t.Context(), drama, false); err != nil || requests.Load() != 2 {
					t.Fatalf("保留的封面缓存不可复用：requests=%d err=%v", requests.Load(), err)
				}
			} else {
				if found || size != 0 {
					t.Fatalf("显式清理后账目未清空：found=%t size=%d", found, size)
				}
				if _, err := os.Stat(path); !os.IsNotExist(err) {
					t.Fatalf("显式清理后文件仍存在：%v", err)
				}
			}
		})
	}
}
