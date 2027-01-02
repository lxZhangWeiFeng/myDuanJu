package core

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/gotd/td/bin"
)

func TestTelegramResumePreservesAuthenticationAndMedia(t *testing.T) {
	for _, state := range []string{"code_sent", "password_required", "qr_waiting", "authorized"} {
		t.Run(state, func(t *testing.T) {
			manager := telegramTestManager(t)
			run := telegramTestRun(t, manager, func(context.Context, bin.Encoder, bin.Decoder) error { return nil })
			manager.status.State = state
			manager.status.TokenURL = "tg://test-token"
			manager.status.ExpiresAt = 123
			manager.phone, manager.codeHash = "+12345678901", "test-code-hash"
			if state == "authorized" {
				manager.status.User = &telegramUser{ID: 123}
			}
			before := manager.snapshot()
			key, _, err := manager.media.register(context.Background(), "resume-public", telegramMediaAsset{size: 5})
			if err != nil {
				t.Fatal(err)
			}
			nativeState.Lock()
			previous := nativeState.engine
			nativeState.engine = manager.engine
			nativeState.Unlock()
			t.Cleanup(func() { nativeState.Lock(); nativeState.engine = previous; nativeState.Unlock() })
			result, err := nativeDispatch(nativeInput{Action: "resetNetwork", PreserveTelegram: true})
			if err != nil || result != true {
				t.Fatalf("resume reset=%v err=%v", result, err)
			}
			after := manager.snapshot()
			if manager.run != run || run.ctx.Err() != nil || after.State != before.State || after.TokenURL != before.TokenURL || after.ExpiresAt != before.ExpiresAt || manager.phone != "+12345678901" || manager.codeHash != "test-code-hash" {
				t.Fatalf("resume destroyed authentication: before=%+v after=%+v", before, after)
			}
			if asset, ok := manager.media.asset(key); !ok || asset.ctx.Err() != nil {
				t.Fatal("resume revoked public media")
			}
		})
	}
}

func TestTelegramVaultRevocationPreservesPublicIncognitoMedia(t *testing.T) {
	manager := telegramTestManager(t)
	manager.engine.downloader.incognito.Store("all")
	cache := manager.media
	register := func(channelID int64, vault bool) (string, *telegramMediaAsset) {
		t.Helper()
		ctx := context.WithValue(context.Background(), telegramMediaSourceContextKey{}, telegramMediaSource{channelID: channelID, messageID: 1})
		ctx = context.WithValue(ctx, telegramPrivateContextKey{}, vault)
		key, _, err := cache.register(ctx, "same-media", telegramMediaAsset{image: true, size: 5, data: []byte("image")})
		if err != nil {
			t.Fatal(err)
		}
		asset, _ := cache.asset(key)
		return key, asset
	}
	publicKey, public := register(7, false)
	privateKey, private := register(8, true)
	if publicKey == privateKey || !public.private || public.vault {
		t.Fatal("public incognito and vault media share revocation state")
	}
	movedCtx := context.WithValue(context.Background(), telegramMediaSourceContextKey{}, telegramMediaSource{channelID: 9, messageID: 1})
	movedKey, _, err := cache.register(movedCtx, "moved-into-vault", telegramMediaAsset{size: 5})
	if err != nil {
		t.Fatal(err)
	}
	moved, _ := cache.asset(movedKey)
	oldCtx := context.WithValue(context.Background(), telegramMediaEpochContextKey{}, cache.epoch)
	cache.clearPrivate([]int64{8, 9})
	if _, ok := cache.asset(publicKey); !ok || public.ctx.Err() != nil {
		t.Fatal("vault locking revoked public incognito media")
	}
	for _, asset := range []*telegramMediaAsset{private, moved} {
		if _, ok := cache.asset(asset.key); ok || !errors.Is(asset.ctx.Err(), context.Canceled) {
			t.Fatal("vault locking retained private or moved media")
		}
		request := httptest.NewRequest(http.MethodGet, "/tg/"+asset.key, nil)
		request.RemoteAddr = "127.0.0.1:1234"
		response := httptest.NewRecorder()
		cache.serve(response, request, asset.key)
		if response.Code != http.StatusGone {
			t.Fatalf("revoked media HTTP status=%d", response.Code)
		}
	}
	if cache.bytes != 5 || len(cache.blocks) != 1 {
		t.Fatalf("private blocks survived: bytes=%d blocks=%d", cache.bytes, len(cache.blocks))
	}
	for _, channelID := range []int64{8, 9} {
		ctx := context.WithValue(oldCtx, telegramMediaSourceContextKey{}, telegramMediaSource{channelID: channelID, messageID: 2})
		if _, _, err := cache.register(ctx, "late-vault-media", telegramMediaAsset{size: 5}); !errors.Is(err, context.Canceled) {
			t.Fatalf("late private media registered: %v", err)
		}
	}
	if _, _, err := cache.register(oldCtx, "late-public-media", telegramMediaAsset{size: 5}); err != nil {
		t.Fatalf("public request was invalidated by vault lock: %v", err)
	}
	freshCtx := context.WithValue(context.Background(), telegramMediaEpochContextKey{}, cache.epoch)
	freshCtx = context.WithValue(freshCtx, telegramPrivateContextKey{}, true)
	freshKey, _, err := cache.register(freshCtx, "same-media", telegramMediaAsset{size: 5})
	if err != nil || freshKey == privateKey {
		t.Fatalf("fresh private request did not renew its revoked token: key=%s err=%v", freshKey, err)
	}
	cache.clearMemory()
	if _, _, err := cache.register(oldCtx, "late-cleared-media", telegramMediaAsset{size: 5}); !errors.Is(err, context.Canceled) {
		t.Fatalf("full revocation accepted an old request: %v", err)
	}
}

func TestTelegramSavesAreCountedAndCancelWithoutRevokingPublicMedia(t *testing.T) {
	manager := telegramTestManager(t)
	started := make(chan struct{}, 2)
	manager.media.fetch = func(ctx context.Context, _ *telegramMediaAsset, _ int64, _ int) ([]byte, error) {
		started <- struct{}{}
		<-ctx.Done()
		return nil, ctx.Err()
	}
	start := func(identity string, private bool) (string, string, <-chan error) {
		t.Helper()
		ctx := context.WithValue(context.Background(), telegramPrivateContextKey{}, private)
		key, _, err := manager.media.register(ctx, identity, telegramMediaAsset{size: telegramChunkSize})
		if err != nil {
			t.Fatal(err)
		}
		destination := filepath.Join(manager.engine.downloads.root, identity+".bin")
		done := make(chan error, 1)
		go func() {
			_, err := manager.saveMedia(context.Background(), nativeInput{MediaKey: key, File: destination})
			done <- err
		}()
		return key, destination, done
	}
	publicKey, publicFile, publicDone := start("public-save", false)
	_, privateFile, privateDone := start("private-save", true)
	telegramEventually(t, func() bool { return len(started) == 2 })
	if count, err := manager.engine.workLease("", ""); err != nil || count != 2 {
		t.Fatalf("active saves count=%d err=%v", count, err)
	}
	waitCanceled := func(done <-chan error) {
		t.Helper()
		select {
		case err := <-done:
			if !errors.Is(err, context.Canceled) {
				t.Fatalf("save error=%v", err)
			}
		case <-time.After(3 * time.Second):
			t.Fatal("save did not stop after cancellation")
		}
	}
	manager.media.clearPrivate(nil)
	waitCanceled(privateDone)
	if count, err := manager.engine.workLease("", ""); err != nil || count != 1 {
		t.Fatalf("vault lock interrupted public save: count=%d err=%v", count, err)
	}
	manager.media.cancelSaves()
	waitCanceled(publicDone)
	if count, err := manager.engine.workLease("", ""); err != nil || count != 0 {
		t.Fatalf("canceled saves retained work: count=%d err=%v", count, err)
	}
	for _, name := range []string{publicFile, privateFile} {
		if _, err := os.Stat(name); !os.IsNotExist(err) {
			t.Fatalf("partial save remains at %s: %v", name, err)
		}
	}
	if asset, ok := manager.media.asset(publicKey); !ok || asset.ctx.Err() != nil {
		t.Fatal("canceling saves revoked public playback")
	}
}
