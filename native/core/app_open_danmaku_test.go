package core

import (
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestOpenDanmakuBaseRejectsUnsafeURLs(t *testing.T) {
	for _, raw := range []string{
		"",
		"ftp://example.com",
		"file:///tmp/danmaku",
		"https://user:pass@example.com",
		"https://example.com/#fragment",
		"https://example.com/a b",
	} {
		if _, err := openDanmakuBase(raw); err == nil {
			t.Errorf("openDanmakuBase(%q) accepted unsafe URL", raw)
		}
	}
	base, err := openDanmakuBase("https://example.com/api/v2/")
	if err != nil || base.Path != "" {
		t.Fatalf("normalized API base = %#v, %v", base, err)
	}
}

func TestOpenDanmakuMatchSearchAndComments(t *testing.T) {
	var calls []string
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, request *http.Request) {
		calls = append(calls, request.Method+" "+request.URL.Path)
		w.Header().Set("Content-Type", "application/json")
		switch request.URL.Path {
		case "/api/v2/match":
			if request.Method != http.MethodPost {
				t.Fatalf("match method = %s", request.Method)
			}
			_, _ = io.WriteString(w, `{"isMatched":true,"resAnime":{"animeTitle":"测试番"},"resEpisode":{"episodeId":42,"episodeTitle":"第2话"}}`)
		case "/api/v2/search/episodes":
			_, _ = io.WriteString(w, `{"success":true,"animes":[{"animeTitle":"测试番","episodes":[{"episodeId":42,"episodeTitle":"第2话"},{"episodeId":0,"episodeTitle":"坏数据"}]}]}`)
		case "/api/v2/comment/42":
			_, _ = io.WriteString(w, `{"success":true,"comments":[{"p":"1.25,5,16777215,0","m":"顶部\u0000弹幕"},{"p":"2,4,255,0","m":"底部"},{"p":"1.25,5,16777215,0","m":"顶部\u0000弹幕"},{"p":"-1,1,0,0","m":"无效"},{"p":"bad","m":"无效"}]}`)
		default:
			http.NotFound(w, request)
		}
	}))
	defer server.Close()

	engine := &nativeEngine{downloader: &Downloader{client: server.Client()}}
	matched, err := engine.nativeOpenDanmaku(context.Background(), nativeInput{
		Action: "openDanmakuMatch", ServerURL: server.URL, Title: "测试番", EpisodeNumber: 2,
	})
	if err != nil {
		t.Fatalf("match failed: %v", err)
	}
	match := matched.(openDanmakuMatch)
	if match.Best == nil || match.Best.ID != 42 || len(match.Candidates) != 1 {
		t.Fatalf("unexpected match: %#v", match)
	}

	searched, err := engine.nativeOpenDanmaku(context.Background(), nativeInput{
		Action: "openDanmakuSearch", ServerURL: server.URL, Keyword: "测试番",
	})
	if err != nil {
		t.Fatalf("search failed: %v", err)
	}
	groups := searched.(map[string]any)["animes"].([]openDanmakuAnime)
	if len(groups) != 1 || len(groups[0].Episodes) != 1 || groups[0].Episodes[0].ID != 42 {
		t.Fatalf("unexpected search: %#v", groups)
	}

	comments, err := engine.nativeOpenDanmaku(context.Background(), nativeInput{
		Action: "openDanmakuComments", ServerURL: server.URL, EpisodeID: 42,
	})
	if err != nil {
		t.Fatalf("comments failed: %v", err)
	}
	items := comments.(map[string]any)["items"].([]DanmakuItem)
	if len(items) != 2 || items[0].Mode != DanmakuTop || items[1].Mode != DanmakuBottom {
		t.Fatalf("unexpected comments: %#v", items)
	}
	if !strings.Contains(items[0].Text, "顶部") || strings.ContainsRune(items[0].Text, '\x00') {
		t.Fatalf("comment text was not sanitized: %q", items[0].Text)
	}
	if len(calls) != 3 {
		t.Fatalf("unexpected endpoint calls: %v", calls)
	}
}

func TestOpenDanmakuMatchFallsBackToSearch(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, request *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		switch request.URL.Path {
		case "/api/v2/match":
			w.WriteHeader(http.StatusBadGateway)
		case "/api/v2/search/episodes":
			_, _ = io.WriteString(w, `{"animes":[{"animeTitle":"Fallback","episodes":[{"episodeId":8,"episodeTitle":"Episode 3"}]}]}`)
		default:
			http.NotFound(w, request)
		}
	}))
	defer server.Close()
	engine := &nativeEngine{downloader: &Downloader{client: server.Client()}}
	value, err := engine.nativeOpenDanmaku(context.Background(), nativeInput{
		Action: "openDanmakuMatch", ServerURL: server.URL, Title: "Fallback", EpisodeNumber: 3,
	})
	if err != nil {
		t.Fatalf("fallback match failed: %v", err)
	}
	match := value.(openDanmakuMatch)
	if match.Best == nil || match.Best.ID != 8 {
		t.Fatalf("fallback match = %#v", match)
	}
}

func TestOpenDanmakuResponseSizeLimit(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, request *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		_, _ = io.WriteString(w, `{"comments":[{"p":"1,1,1,0","m":"`)
		_, _ = io.Copy(w, strings.NewReader(strings.Repeat("x", danmakuMaxFileBytes)))
		_, _ = io.WriteString(w, `"}]}`)
	}))
	defer server.Close()
	engine := &nativeEngine{downloader: &Downloader{client: server.Client()}}
	_, err := engine.nativeOpenDanmaku(context.Background(), nativeInput{
		Action: "openDanmakuComments", ServerURL: server.URL, EpisodeID: 1,
	})
	if err == nil {
		t.Fatal("oversized response was accepted")
	}
}

func TestOpenDanmakuModeAndColorCompatibility(t *testing.T) {
	for raw, want := range map[string]DanmakuMode{
		`"1"`:       DanmakuScroll,
		`"scroll"`:  DanmakuScroll,
		`"5"`:       DanmakuTop,
		`5`:         DanmakuTop,
		`"4"`:       DanmakuBottom,
		`4`:         DanmakuBottom,
		`"unknown"`: DanmakuScroll,
	} {
		var mode DanmakuMode
		if err := json.Unmarshal([]byte(raw), &mode); err != nil || mode != want {
			t.Errorf("mode %s = %q, want %q, err=%v", raw, mode, want, err)
		}
	}
}
