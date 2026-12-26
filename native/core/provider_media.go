package core

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strings"
	"sync/atomic"
	"time"
)

type ProviderMedia struct {
	python      *pythonPlayback
	Credentials *MediaCredentials
	URL         string
	Referer     string
	Duration    time.Duration
	Playlist    string
	HLSKey      []byte
	CENCKey     []byte
	Quality     int
	Variants    []ProviderMedia
	Preview     []byte
}

func (d *Downloader) providerBaseURL(source string) string {
	source = canonicalProviderSource(source)
	if descriptor, ok := registeredDescriptor(source); ok {
		if p, ok := d.provider(source); ok {
			if sited, ok := providerAs[Sited](p); ok {
				return strings.TrimRight(sited.BaseURL(), "/")
			}
		}
		return strings.TrimRight(descriptor.BaseURL, "/")
	}
	return "https://d2pypzndaqisk.cloudfront.net"
}

func ProviderSourceForURL(raw string) string {
	parsed, err := url.Parse(raw)
	if err != nil {
		return ""
	}
	host := strings.ToLower(parsed.Hostname())
	if id, ok := registeredSource(host); ok {
		return id
	}
	return ""
}

func (d *Downloader) providerURLCandidates(ctx context.Context, raw string) []string {
	source := ProviderSourceForURL(raw)
	if descriptor, registered := registeredDescriptor(source); source == "" || registered && descriptor.NoHostRotation {
		return []string{raw}
	}
	parsed, _ := url.Parse(raw)
	d.providerMu.Lock()
	preferred := d.providerHosts[source]
	d.providerMu.Unlock()
	var candidates []string
	seen := map[string]bool{}
	add := func(candidate string) {
		if candidate != "" && !seen[candidate] {
			seen[candidate] = true
			candidates = append(candidates, candidate)
		}
	}
	add(RehostProviderURL(parsed, preferred))
	configured := d.providerBaseURL(source)
	add(RehostProviderURL(parsed, configured))
	if ProviderSourceForURL(configured) == "" {
		return candidates
	}
	rotated := []string{raw}
	if mirrors, ok := ctx.Value(providerTextMirrorsKey{}).([]string); ok {
		rotated = mirrors
	} else if p, ok := d.provider(source); ok {
		if rotator, ok := providerAs[URLRotator](p); ok {
			rotated = rotator.URLCandidates(raw)
		}
	}
	for _, candidate := range rotated {
		add(candidate)
	}
	return candidates
}

func uniqueProviderHostCandidates(candidates []string) []string {
	unique := make([]string, 0, len(candidates))
	seen := make(map[string]bool, len(candidates))
	for _, candidate := range candidates {
		parsed, err := url.Parse(candidate)
		host := candidate
		if err == nil && parsed.Hostname() != "" {
			host = strings.ToLower(parsed.Hostname())
		}
		if seen[host] {
			continue
		}
		seen[host] = true
		unique = append(unique, candidate)
	}
	return unique
}

func (d *Downloader) resolveProviderMedia(ctx context.Context, task Task) (ProviderMedia, error) {
	chapter := task.Chapter
	chapter.Source = canonicalProviderSource(chapter.Source)
	if chapter.Source == "" {
		chapter.Source = SourceFromDramaID(task.DramaID)
	}
	p, ok := d.provider(chapter.Source)
	if !ok {
		return ProviderMedia{}, fmt.Errorf("unsupported provider source: %s", chapter.Source)
	}
	return p.ResolveMedia(ctx, task)
}

func (d *Downloader) finishProviderMedia(ctx context.Context, media ProviderMedia, source string) (ProviderMedia, error) {
	if !IsProviderHTTPMediaURL(media.URL) {
		return ProviderMedia{}, fmt.Errorf("%s 未返回有效播放地址，请刷新章节或确认站点访问权限", source)
	}
	parsed, _ := url.Parse(media.URL)
	if strings.HasSuffix(strings.ToLower(parsed.Path), ".m3u8") {
		playlist, finalURL, err := d.fetchMediaPlaylist(ctx, media.URL, media.Referer)
		if err != nil {
			return ProviderMedia{}, fmt.Errorf("获取播放列表失败: %w", err)
		}
		if !strings.HasPrefix(strings.TrimSpace(strings.TrimPrefix(playlist, "\ufeff")), "#EXTM3U") {
			return ProviderMedia{}, fmt.Errorf("站点未返回有效 M3U8，可能需要登录或链接已失效")
		}
		if duration := M3u8Duration(playlist); duration > 0 {
			media.Duration = duration
		}
		media.Playlist = playlist
		media.URL = finalURL
	}
	return media, nil
}

type providerStopRaceError struct {
	err error
}

func (err providerStopRaceError) Error() string  { return err.err.Error() }
func (err providerStopRaceError) Unwrap() error  { return err.err }
func (err providerStopRaceError) StopRace() bool { return true }

type providerTextResult struct {
	body     []byte
	response *http.Response
	retry    bool
}

func (d *Downloader) fetchProviderRequest(ctx context.Context, rawURL, referer string, payload []byte) (string, error) {
	if referer == "" {
		referer = rawURL
	}
	allCandidates := d.providerURLCandidates(ctx, rawURL)
	candidates := uniqueProviderHostCandidates(allCandidates)
	if len(candidates) == 0 {
		return "", errors.New("没有可用的站源地址")
	}
	var result providerTextResult
	var err error
	var attempts atomic.Int32
	fetchSequential := func(candidates []string, timeout time.Duration) (providerTextResult, error) {
		var result providerTextResult
		var err error
		for _, candidate := range candidates {
			if ctx.Err() != nil {
				return providerTextResult{}, ctx.Err()
			}
			attempts.Add(1)
			result, err = d.fetchProviderCandidate(ctx, candidate, rawURL, referer, payload, timeout)
			if err == nil || !result.retry {
				break
			}
		}
		return result, err
	}
	if payload != nil {
		timeout := 5 * time.Second
		if len(allCandidates) == 1 {
			timeout = ProviderTimeout
		}
		result, err = fetchSequential(allCandidates, timeout)
	} else if len(candidates) > 1 {
		ctx = context.WithValue(ctx, mirrorGroupKey{}, &mirrorGroup{hosts: map[string]bool{}})
		result, err = raceCandidates(ctx, len(candidates), 3, 650*time.Millisecond, func(ctx context.Context, index int) (providerTextResult, error) {
			attempts.Add(1)
			result, err := d.fetchProviderCandidate(ctx, candidates[index], rawURL, referer, nil, 5*time.Second)
			if err != nil && !result.retry {
				return result, providerStopRaceError{err: err}
			}
			return result, err
		}, nil)
		if err != nil && ctx.Err() == nil {
			var stop providerStopRaceError
			if !errors.As(err, &stop) {
				raced := make(map[string]bool, len(candidates))
				for _, candidate := range candidates {
					raced[candidate] = true
				}
				fallback := make([]string, 0, len(allCandidates)-len(candidates))
				for _, candidate := range allCandidates {
					if !raced[candidate] {
						fallback = append(fallback, candidate)
					}
				}
				if len(fallback) > 0 {
					result, err = fetchSequential(fallback, 5*time.Second)
				}
			} else {
				err = stop.err
			}
			if err != nil {
				name := "站源"
				if descriptor, ok := registeredDescriptor(ProviderSourceForURL(rawURL)); ok && descriptor.Name != "" {
					name = descriptor.Name
				}
				return "", fmt.Errorf("%s请求失败：已尝试 %d 个地址，最后错误：%w", name, attempts.Load(), err)
			}
		}
	} else if len(allCandidates) > 1 {
		result, err = fetchSequential(allCandidates, 5*time.Second)
	} else {
		retries := d.cfg.Retries
		if retries <= 0 {
			retries = 3
		}
		for attempt := range retries {
			if attempt > 0 {
				select {
				case <-time.After(800 * time.Millisecond):
				case <-ctx.Done():
					return "", ctx.Err()
				}
			}
			attempts.Add(1)
			result, err = d.fetchProviderCandidate(ctx, candidates[0], rawURL, referer, nil, ProviderTimeout)
			if err == nil || !result.retry {
				break
			}
		}
	}
	if ctx.Err() != nil {
		return "", ctx.Err()
	}
	if err != nil {
		return "", err
	}
	if source := ProviderSourceForURL(rawURL); source != "" {
		effective := result.response.Request.URL
		d.RememberSite(source, effective.Scheme+"://"+effective.Host)
	}
	rememberPlaybackResponseURL(ctx, rawURL, result.response)
	return string(result.body), nil
}

func (d *Downloader) fetchProviderCandidate(ctx context.Context, candidate, rawURL, referer string, payload []byte, timeout time.Duration) (providerTextResult, error) {
	method, requestBody := http.MethodGet, io.Reader(nil)
	if payload != nil {
		method, requestBody = http.MethodPost, bytes.NewReader(payload)
	}
	req, err := http.NewRequestWithContext(ctx, method, candidate, requestBody)
	if err != nil {
		return providerTextResult{}, err
	}
	if payload != nil {
		req.Header.Set("Content-Type", "application/json")
		req.Header.Set("Accept", "application/json")
	}
	req.Header.Set("User-Agent", UserAgent)
	if agent, ok := ctx.Value(providerTextUserAgentKey{}).(string); ok && agent != "" {
		req.Header.Set("User-Agent", agent)
	}
	if ProviderSourceForURL(rawURL) != "" {
		req.Header.Set("Referer", providerRefererForURL(candidate, referer))
	} else {
		req.Header.Set("Referer", referer)
	}
	req.Header.Set("Accept-Language", "zh-CN,zh;q=0.9")
	if cookie, ok := ctx.Value(providerTextCookieKey{}).(string); ok && cookie != "" {
		provider := ProviderSourceForURL(rawURL)
		targetProvider := ProviderSourceForURL(candidate)
		origin, parseErr := url.Parse(rawURL)
		sameOrigin := parseErr == nil && strings.EqualFold(origin.Scheme, req.URL.Scheme) && strings.EqualFold(origin.Host, req.URL.Host)
		if provider != "" && targetProvider == provider || sameOrigin {
			req.Header.Set("Cookie", cookie)
		}
	}
	if noCache, _ := ctx.Value(providerTextNoCacheKey{}).(bool); noCache {
		req.Header.Set("Cache-Control", "no-cache")
	}
	resp, err := d.doCatalogRequestWithTimeout(req, timeout)
	if err != nil {
		var backoff *RequestBackoff
		return providerTextResult{retry: !errors.As(err, &backoff)}, err
	}
	body, readErr := io.ReadAll(io.LimitReader(resp.Body, ProviderMaxBodyBytes+1))
	closeErr := resp.Body.Close()
	if readErr != nil {
		closeIdleOnTimeout(ctx, d.clientForContext(ctx), readErr)
		return providerTextResult{retry: true}, readErr
	}
	if closeErr != nil {
		return providerTextResult{retry: true}, closeErr
	}
	if len(body) > ProviderMaxBodyBytes {
		return providerTextResult{retry: true}, fmt.Errorf("response exceeds %d bytes", ProviderMaxBodyBytes)
	}
	blocked := catalogResponseBlockReason(resp, body) != ""
	if resp.StatusCode < 200 || resp.StatusCode >= 300 || blocked {
		retry := !blocked && (resp.StatusCode < 400 || resp.StatusCode >= 500 || resp.StatusCode == http.StatusRequestTimeout)
		return providerTextResult{retry: retry}, d.catalogResponseError(req, resp, body)
	}
	if resp.Request == nil || resp.Request.URL == nil {
		resp.Request = req
	}
	return providerTextResult{body: body, response: resp}, nil
}

func RehostProviderURL(u *url.URL, mirror string) string {
	mu, err := url.Parse(mirror)
	if err != nil || mu.Host == "" {
		return ""
	}
	copyURL := *u
	copyURL.Scheme = mu.Scheme
	copyURL.Host = mu.Host
	return copyURL.String()
}

func providerRefererForURL(candidate, fallback string) string {
	target, err := url.Parse(candidate)
	previous, previousErr := url.Parse(fallback)
	if err != nil || target.Host == "" || previousErr != nil || previous.Host == "" {
		return fallback
	}
	if source := ProviderSourceForURL(fallback); source != "" && (source == ProviderSourceForURL(candidate) || ProviderSourceForURL(candidate) == "") {
		previous.Scheme, previous.Host = target.Scheme, target.Host
	}
	previous.Fragment = ""
	return previous.String()
}

func (d *Downloader) GetHuangguoChapters(ctx context.Context, source, sourceID string) (string, []Chapter, error) {
	p, ok := d.provider(source)
	if !ok {
		return "", nil, fmt.Errorf("unsupported provider source: %s", source)
	}
	drama, chapters, err := p.Detail(ctx, sourceID)
	return drama.DisplayTitle(), chapters, err
}

func (d *Downloader) repairCover(drama LibraryDrama) string {
	if d == nil {
		return drama.Cover
	}
	for _, source := range []string{drama.Source, SourceFromDramaID(drama.ID)} {
		if p, ok := d.provider(source); ok {
			if repairer, ok := providerAs[CoverRepairer](p); ok {
				return repairer.RepairCover(drama)
			}
		}
	}
	return drama.Cover
}

func (d *Downloader) mediaAuthorizer(address *url.URL) MediaAuthorizer {
	for _, descriptor := range networkDescriptors() {
		if p, ok := d.provider(descriptor.ID); ok {
			if authorizer, ok := providerAs[MediaAuthorizer](p); ok && authorizer.AuthorizesMedia(address) {
				return authorizer
			}
		}
	}
	return nil
}
