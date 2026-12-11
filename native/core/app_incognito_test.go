package core

import (
	"bytes"
	"context"
	"encoding/base64"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

type incognitoTestProvider struct {
	Provider
	descriptor SourceDescriptor
}

func (p *incognitoTestProvider) Descriptor() SourceDescriptor { return p.descriptor }

func TestNativeIncognitoPreventsDiskWritesAndClearsMemory(t *testing.T) {
	directory, cache := t.TempDir(), t.TempDir()
	png := append([]byte{0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n'}, bytes.Repeat([]byte{0x2a}, 64)...)
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "image/png")
		_, _ = w.Write(png)
	}))
	defer server.Close()

	adultProvider := &incognitoTestProvider{descriptor: SourceDescriptor{ID: "adult1", Name: "Adult", Adult: true, BaseURL: server.URL}}
	normalProvider := &incognitoTestProvider{descriptor: SourceDescriptor{ID: "normal1", Name: "Normal", Adult: false, BaseURL: server.URL}}

	downloader := &Downloader{
		cfg:         Config{dataDir: directory, cacheDir: cache},
		client:      server.Client(),
		providers:   map[string]Provider{"adult1": adultProvider, "normal1": normalProvider},
		diagnostics: newDiagnosticLog(directory),
	}
	engine := &nativeEngine{
		downloader:     downloader,
		directory:      directory,
		cacheDirectory: cache,
		catalogs:       map[string][]LibraryDrama{},
		catalogStates:  map[string]nativeCatalogState{},
		covers:         newNativeCoverCache(cache, downloader),
	}

	engine.syncIncognito("adult", false)

	adultDrama := LibraryDrama{ID: "adult1:a1", Source: "adult1", Title: "Secret", Cover: server.URL + "/a.png"}
	normalDrama := LibraryDrama{ID: "normal1:n1", Source: "normal1", Title: "Public", Cover: server.URL + "/n.png"}

	adultCatalog := nativeCatalogResult{Items: []LibraryDrama{adultDrama}, Page: 1}
	if err := engine.saveCatalogCache(t.Context(), "adult1", &adultCatalog); err != nil {
		t.Fatalf("save adult catalog: %v", err)
	}
	engine.rememberCategories(t.Context(), "adult1", "1", []Category{{Name: "全部"}, {ID: "c1", Name: "C1"}})
	if _, err := os.Stat(filepath.Join(cache, "catalogs.json")); !os.IsNotExist(err) {
		t.Fatalf("adult catalog wrote catalogs.json: %v", err)
	}

	normalCatalog := nativeCatalogResult{Items: []LibraryDrama{normalDrama}, Page: 1}
	if err := engine.saveCatalogCache(t.Context(), "normal1", &normalCatalog); err != nil {
		t.Fatalf("save normal catalog: %v", err)
	}
	body, err := os.ReadFile(filepath.Join(cache, "catalogs.json"))
	if err != nil {
		t.Fatalf("read catalogs.json: %v", err)
	}
	if !strings.Contains(string(body), "normal1:n1") {
		t.Fatalf("catalogs.json missing normal drama: %s", body)
	}
	if strings.Contains(string(body), "adult1") || strings.Contains(string(body), "Secret") {
		t.Fatalf("catalogs.json leaked adult source: %s", body)
	}

	adultCover, err := engine.loadCover(context.Background(), adultDrama, false)
	if err != nil {
		t.Fatalf("load adult cover: %v", err)
	}
	if adultCover["path"] != nil {
		t.Fatalf("adult cover returned disk path: %v", adultCover["path"])
	}
	encoded, _ := adultCover["bytes"].(string)
	decoded, err := base64.StdEncoding.DecodeString(encoded)
	if err != nil || !bytes.Equal(decoded, png) {
		t.Fatalf("adult cover bytes mismatch: err=%v len=%d", err, len(decoded))
	}
	if entries, err := os.ReadDir(filepath.Join(cache, "covers-v1")); err == nil && len(entries) > 0 {
		t.Fatalf("adult cover wrote files to covers-v1: %d", len(entries))
	}

	normalCover, err := engine.loadCover(context.Background(), normalDrama, false)
	if err != nil {
		t.Fatalf("load normal cover: %v", err)
	}
	if path, _ := normalCover["path"].(string); path == "" {
		t.Fatalf("normal cover missing disk path: %v", normalCover)
	}

	downloader.recordDiagnostic(diagnosticEvent{Event: "stream.err", Source: "adult1", Message: "secret"})
	downloader.recordDiagnostic(diagnosticEvent{Event: "cover_failed", DramaID: "adult1:a1", Message: "secret"})
	if _, err := os.Stat(filepath.Join(directory, "logs", "app.log")); !os.IsNotExist(err) {
		t.Fatalf("adult diagnostics wrote app.log: %v", err)
	}

	engine.syncIncognito("all", false)
	downloader.recordDiagnostic(diagnosticEvent{Event: "stream.err", Source: "normal1", Message: "all-incognito"})
	if _, err := os.Stat(filepath.Join(directory, "logs", "app.log")); !os.IsNotExist(err) {
		t.Fatalf("all-incognito diagnostics wrote app.log: %v", err)
	}
	normalCoverAll, err := engine.loadCover(context.Background(), normalDrama, true)
	if err != nil {
		t.Fatalf("load cover in all incognito: %v", err)
	}
	if normalCoverAll["path"] != nil || normalCoverAll["bytes"] == nil {
		t.Fatalf("expected memory cover in all incognito: %v", normalCoverAll)
	}

	engine.syncIncognito("off", true)
	if len(engine.catalogs["adult1"]) != 0 {
		t.Fatalf("expected adult memory catalog to be cleared")
	}
	if len(engine.covers.memory) != 0 {
		t.Fatalf("expected memory covers to be cleared")
	}
	downloader.recordDiagnostic(diagnosticEvent{Event: "stream.err", Source: "normal1", Message: "after-off"})
	if _, err := os.Stat(filepath.Join(directory, "logs", "app.log")); err != nil {
		t.Fatalf("expected diagnostics to resume after leaving incognito: %v", err)
	}

	private := context.WithValue(t.Context(), nativeIncognitoKey{}, "all")
	normalDrama.Cover = server.URL + "/late.png"
	lateCover, err := engine.loadCover(private, normalDrama, false)
	if err != nil || lateCover["path"] != nil || lateCover["bytes"] == nil {
		t.Fatalf("an in-flight incognito cover used the disk after the mode changed: %v, %v", lateCover, err)
	}
}

type delayedCategoriesProvider struct {
	Provider
	started chan struct{}
	finish  chan struct{}
}

func (p *delayedCategoriesProvider) Categories(ctx context.Context, force bool) ([]Category, error) {
	if !force {
		return []Category{{ID: "public", Name: "Public"}}, nil
	}
	close(p.started)
	select {
	case <-p.finish:
		return []Category{{ID: "private", Name: "Private"}}, nil
	case <-ctx.Done():
		return nil, ctx.Err()
	}
}

func TestNativeIncognitoDropsCategoriesCompletedAfterLeaving(t *testing.T) {
	const source = "testprivatecatalog"
	provider := &delayedCategoriesProvider{started: make(chan struct{}), finish: make(chan struct{})}
	Register(SourceDescriptor{ID: source}, func(Host) Provider { return provider })
	t.Cleanup(func() { Unregister(source) })
	engine := &nativeEngine{downloader: &Downloader{}, cacheDirectory: t.TempDir()}
	nativeState.Lock()
	previous := nativeState.engine
	nativeState.engine = engine
	nativeState.Unlock()
	t.Cleanup(func() {
		nativeState.Lock()
		nativeState.engine = previous
		nativeState.Unlock()
	})
	done := make(chan error, 1)
	go func() {
		_, err := nativeDispatch(nativeInput{Action: "categories", Source: source, Force: true, Incognito: "all"})
		done <- err
	}()
	select {
	case <-provider.started:
	case err := <-done:
		t.Fatalf("private request ended before the mode change: %v", err)
	}
	_, err := nativeDispatch(nativeInput{Action: "setIncognito", Incognito: "off", Clear: true})
	close(provider.finish)
	if err != nil {
		t.Fatal(err)
	}
	if err := <-done; err != nil {
		t.Fatal(err)
	}
	engine.mu.Lock()
	late := engine.categoryOptions[source]
	engine.mu.Unlock()
	if len(late) != 0 {
		t.Errorf("late private categories entered the public cache: %v", late)
	}
	if _, err := nativeDispatch(nativeInput{Action: "categories", Source: source, Incognito: "off"}); err != nil {
		t.Fatal(err)
	}
	engine.mu.Lock()
	err = engine.writeCatalogDiskLocked()
	engine.mu.Unlock()
	if err != nil {
		t.Fatal(err)
	}
	body, err := os.ReadFile(filepath.Join(engine.cacheDirectory, "catalogs.json"))
	if err != nil || strings.Contains(string(body), "Private") || !strings.Contains(string(body), "Public") {
		t.Fatalf("expected only public categories on disk: %s (%v)", body, err)
	}
}
