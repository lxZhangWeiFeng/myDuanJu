package core

import (
	"context"
	"encoding/json"
	"errors"
	"net/url"
	"time"
)

const seekPreviewLimit = 128 << 10

type seekPreview struct {
	URL        string `json:"url"`
	Columns    int    `json:"columns"`
	Rows       int    `json:"rows"`
	IntervalMS int    `json:"intervalMs"`
}

func parseSeekPreview(raw []byte) (seekPreview, bool) {
	var preview seekPreview
	if len(raw) == 0 || len(raw) > 4096 || json.Unmarshal(raw, &preview) != nil ||
		preview.Columns < 1 || preview.Columns > 16 || preview.Rows < 1 || preview.Rows > 16 ||
		preview.Rows*preview.Columns > 100 || preview.IntervalMS < 0 || preview.IntervalMS > 3600000 {
		return seekPreview{}, false
	}
	address, err := url.Parse(preview.URL)
	if err != nil || address.Scheme != "https" || address.Hostname() == "" || address.User != nil || !isStandardPort(address.Scheme, address.Port()) {
		return seekPreview{}, false
	}
	return preview, true
}

func (engine *nativeEngine) nativeSeekPreview(ctx context.Context, input nativeInput) (map[string]any, error) {
	engine.mu.Lock()
	choice, ok := engine.playbacks[input.PlaybackSession]
	engine.mu.Unlock()
	if !ok || choice.index < 0 || choice.index >= len(choice.media) || time.Since(choice.created) > 12*time.Hour || !nativeSourceAvailable(choice.source) {
		return nil, errors.New("播放会话已过期")
	}
	if engine.downloader.cacheScope(ctx, choice.source) != nativeCacheDisk {
		return nil, context.Canceled
	}
	preview, valid := parseSeekPreview(choice.media[choice.index].Preview)
	if !valid {
		return nil, errors.New("本集没有可用的预览图")
	}
	provider, _ := engine.downloader.provider(choice.source)
	module, ok := provider.(*jsProvider)
	if !ok {
		return nil, errors.New("站源不支持预览图")
	}
	if _, err := module.allowedAddress(preview.URL); err != nil {
		return nil, err
	}
	ctx = context.WithValue(withProxySource(ctx, choice.source), BackgroundCatalogKey{}, true)
	ctx = context.WithValue(ctx, requestLaneKey{}, "seekPreview")
	response, err := module.host.Fetch(ctx, HTTPRequest{
		Label: "预览图", Method: "GET", URL: preview.URL, Header: map[string]string{"Accept": "image/jpeg"},
		NoRedirect: true, PublicNetworkOnly: true, Limit: seekPreviewLimit,
	})
	if err != nil {
		return nil, err
	}
	body := response.Body
	if response.Status != 200 || len(body) < 3 || len(body) > seekPreviewLimit || body[0] != 0xff || body[1] != 0xd8 || body[2] != 0xff {
		return nil, errors.New("预览图格式无效")
	}
	engine.mu.Lock()
	_, ok = engine.playbacks[input.PlaybackSession]
	engine.mu.Unlock()
	if !ok || engine.downloader.cacheScope(ctx, choice.source) != nativeCacheDisk {
		return nil, context.Canceled
	}
	return map[string]any{"columns": preview.Columns, "rows": preview.Rows, "intervalMs": preview.IntervalMS, "image": body}, ctx.Err()
}
