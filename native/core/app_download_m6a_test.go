package core

import (
	"context"
	"encoding/binary"
	"errors"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

func TestTransferMediaDownloadsHLSAssetsConcurrently(t *testing.T) {
	var active, peak atomic.Int32
	server := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		current := active.Add(1)
		for previous := peak.Load(); current > previous && !peak.CompareAndSwap(previous, current); previous = peak.Load() {
		}
		time.Sleep(40 * time.Millisecond)
		_, _ = writer.Write([]byte("segment"))
		active.Add(-1)
	}))
	defer server.Close()
	var playlist strings.Builder
	playlist.WriteString("#EXTM3U\n#EXT-X-TARGETDURATION:1\n")
	for index := 0; index < 8; index++ {
		playlist.WriteString("#EXTINF:1,\nsegment" + strconv.Itoa(index) + ".ts\n")
	}
	playlist.WriteString("#EXT-X-ENDLIST\n")
	manager := &nativeDownloads{root: t.TempDir(), jobs: map[string]*nativeDownloadRecord{}, engine: &nativeEngine{downloader: &Downloader{client: server.Client()}}}
	job := nativeDownloadJob{ID: "hls-concurrent", State: "downloading", Drama: LibraryDrama{ID: "hongguo:test", Source: "hongguo", Title: "测试"}, Index: 1}
	manager.jobs[job.ID] = &nativeDownloadRecord{nativeDownloadJob: job}
	if _, err := manager.transferMedia(context.Background(), job, ProviderMedia{URL: server.URL + "/index.m3u8", Playlist: playlist.String(), Quality: 720}); err != nil {
		t.Fatal(err)
	}
	if peak.Load() < 2 {
		t.Fatalf("peak active requests = %d, want parallel requests", peak.Load())
	}
}

func TestDirectMP4ConversionMovesOriginalIntoOutput(t *testing.T) {
	root := t.TempDir()
	id := nativeDownloadID("hongguo:direct", 1)
	record := &nativeDownloadRecord{nativeDownloadJob: nativeDownloadJob{ID: id, State: "converting", Drama: LibraryDrama{ID: "hongguo:direct", Source: "hongguo", Title: "直存"}, Index: 1}, File: "media.mp4"}
	manager := &nativeDownloads{root: root, jobs: map[string]*nativeDownloadRecord{id: record}, converting: map[string]bool{id: true}}
	directory := manager.jobDirectory(record.nativeDownloadJob)
	if err := os.MkdirAll(directory, 0700); err != nil {
		t.Fatal(err)
	}
	file := filepath.Join(directory, record.File)
	data := append(append(testMP4Box("ftyp", make([]byte, 8)), testMP4Box("moov", []byte{1})...), testMP4Box("mdat", []byte{2})...)
	if err := os.WriteFile(file, data, 0600); err != nil {
		t.Fatal(err)
	}
	if !nativeDownloadMP4Valid(file) {
		t.Fatal("valid input MP4 was rejected")
	}
	if err := manager.finishConversion(id, "done", 12000); err != nil {
		t.Fatal(err)
	}
	if record.State != "completed" || record.File != "" || record.DurationMS != 12000 {
		t.Fatalf("conversion record = %+v", record)
	}
	if _, err := os.Stat(manager.outputFile(record.Output)); err != nil {
		t.Fatalf("direct output missing: %v", err)
	}
	if _, err := os.Stat(file); !os.IsNotExist(err) {
		t.Fatalf("original input was not moved: %v", err)
	}
}

func TestDirectMP4ConversionKeepsOriginalWhenFinalizationFails(t *testing.T) {
	root := t.TempDir()
	id := nativeDownloadID("hongguo:direct-failure", 1)
	record := &nativeDownloadRecord{nativeDownloadJob: nativeDownloadJob{ID: id, State: "converting", Drama: LibraryDrama{ID: "hongguo:direct-failure", Source: "hongguo", Title: "直存失败"}, Index: 1}, File: "media.mp4", Output: "bad-parent/第1集.mp4"}
	manager := &nativeDownloads{root: root, jobs: map[string]*nativeDownloadRecord{id: record}, converting: map[string]bool{id: true}}
	directory := manager.jobDirectory(record.nativeDownloadJob)
	if err := os.MkdirAll(directory, 0700); err != nil {
		t.Fatal(err)
	}
	file := filepath.Join(directory, record.File)
	data := append(append(testMP4Box("ftyp", make([]byte, 8)), testMP4Box("moov", []byte{1})...), testMP4Box("mdat", []byte{2})...)
	if err := os.WriteFile(file, data, 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(root, "bad-parent"), []byte("file"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := manager.finishConversion(id, "done", 12000); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(file); err != nil {
		t.Fatalf("original input was removed: %v", err)
	}
	if record.State != "failed" {
		t.Fatalf("conversion record = %+v", record)
	}
}

func testMP4Box(name string, payload []byte) []byte {
	data := make([]byte, 8+len(payload))
	binary.BigEndian.PutUint32(data[:4], uint32(len(data)))
	copy(data[4:8], name)
	copy(data[8:], payload)
	return data
}

func TestDownloadPolicyPlaybackOwnersAndBounds(t *testing.T) {
	policy := &nativeDownloadPolicy{}
	concurrency, speed := 99, -1
	if err := policy.update(nativeInput{HLSConcurrency: &concurrency, SpeedLimitKBps: &speed}); err != nil {
		t.Fatal(err)
	}
	if policy.limitLocked() != 8 || policy.rate != 0 {
		t.Fatalf("policy bounds = concurrency %d rate %d", policy.limitLocked(), policy.rate)
	}
	if err := policy.update(nativeInput{PlaybackState: "startup", PlaybackSession: "a"}); err != nil {
		t.Fatal(err)
	}
	if err := policy.update(nativeInput{PlaybackState: "playing", PlaybackSession: "b"}); err != nil {
		t.Fatal(err)
	}
	if policy.limitLocked() != 1 {
		t.Fatalf("startup owner did not cap downloads: %d", policy.limitLocked())
	}
	if err := policy.update(nativeInput{PlaybackState: "idle", PlaybackSession: "a"}); err != nil {
		t.Fatal(err)
	}
	if policy.limitLocked() != 2 {
		t.Fatalf("playing owner did not cap downloads: %d", policy.limitLocked())
	}
	if err := policy.update(nativeInput{PlaybackState: "idle", PlaybackSession: "b"}); err != nil {
		t.Fatal(err)
	}
	if policy.limitLocked() != 8 {
		t.Fatalf("idle did not restore configured concurrency: %d", policy.limitLocked())
	}
	if err := policy.update(nativeInput{PlaybackState: "invalid"}); err == nil {
		t.Fatal("invalid playback state accepted")
	}
}

func TestDownloadPolicyRetryClassificationAndCancellation(t *testing.T) {
	if nativeDownloadRetryable(nativeDownloadHTTPError{status: 503}) != true ||
		nativeDownloadRetryable(nativeDownloadHTTPError{status: 401}) ||
		nativeDownloadRetryable(errNativeStorageSpace) {
		t.Fatal("unexpected HTTP retry classification")
	}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	manager := &nativeDownloads{}
	manager.retryWait = func(context.Context, time.Duration) error { return context.Canceled }
	if err := manager.retryDelay(ctx, 0); !errors.Is(err, context.Canceled) {
		t.Fatalf("cancelled retry delay = %v", err)
	}
}

func TestDownloadStorageReservationKeepsReserveAndTracksConcurrentWrites(t *testing.T) {
	storage := &nativeDownloadStorage{free: func(string) int64 { return nativeStorageReserve + 100 }}
	reservation, err := storage.reserve(t.TempDir(), 100)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := storage.reserve(reservation.directory, 1); err == nil {
		t.Fatal("concurrent reservation ignored")
	}
	reservation.consume(40)
	reservation.release()
	if storage.reserved != 0 {
		t.Fatalf("reservation leak: %d", storage.reserved)
	}
}

func TestDownloadMP4ValidatorAcceptsCompleteStructureOnly(t *testing.T) {
	box := func(name string, payload []byte) []byte {
		data := make([]byte, 8+len(payload))
		binary.BigEndian.PutUint32(data[:4], uint32(len(data)))
		copy(data[4:8], name)
		copy(data[8:], payload)
		return data
	}
	root := t.TempDir()
	valid := root + "/valid.mp4"
	if err := writeNativeTestFile(valid, append(append(box("ftyp", make([]byte, 8)), box("moov", []byte{1})...), box("mdat", []byte{2})...)); err != nil {
		t.Fatal(err)
	}
	if !nativeDownloadMP4Valid(valid) {
		t.Fatal("valid MP4 was rejected")
	}
	invalid := root + "/invalid.mp4"
	if err := writeNativeTestFile(invalid, box("ftyp", make([]byte, 8))); err != nil {
		t.Fatal(err)
	}
	if nativeDownloadMP4Valid(invalid) {
		t.Fatal("incomplete MP4 was accepted")
	}
}

func TestHLSSelectionKeepsReferencedAudioAndSubtitleRenditions(t *testing.T) {
	lines := []string{
		"#EXTM3U",
		`#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",NAME="中文",URI="zh.m3u8"`,
		`#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",NAME="English",URI="en.m3u8"`,
		`#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="sub",NAME="中文",URI="zh.vtt"`,
		`#EXT-X-STREAM-INF:BANDWIDTH=1000,RESOLUTION=640x360,AUDIO="aud",SUBTITLES="sub"`,
		"low.m3u8",
		`#EXT-X-STREAM-INF:BANDWIDTH=2000,RESOLUTION=1280x720,AUDIO="aud",SUBTITLES="sub"`,
		"high.m3u8",
	}
	selected, height, ok := nativeHLSSelect(lines, 720)
	if !ok || height != 720 {
		t.Fatalf("selection = %v %d", ok, height)
	}
	joined := ""
	for _, line := range selected {
		joined += line + "\n"
	}
	for _, value := range []string{"zh.m3u8", "en.m3u8", "zh.vtt", "high.m3u8"} {
		if !containsNativeTest(joined, value) {
			t.Fatalf("selection omitted %s: %s", value, joined)
		}
	}
}

func writeNativeTestFile(file string, data []byte) error {
	return os.WriteFile(file, data, 0600)
}

func containsNativeTest(value, needle string) bool {
	return strings.Contains(value, needle)
}
