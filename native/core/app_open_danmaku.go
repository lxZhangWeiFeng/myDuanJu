package core

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math"
	"net/http"
	"net/url"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"time"
	"unicode"
)

const openDanmakuLimit = 20000
const openDanmakuTimeout = 14 * time.Second

var openDanmakuEpisodeNumber = regexp.MustCompile(`(?i)(?:^|\b(?:ep?|episode)\.?\s*|第\s*)([0-9]{1,6})(?:\s*[集话話章]|\b|$)`)

var errOpenDanmakuResponse = errors.New("开放弹幕服务返回无效数据")

type openDanmakuEpisode struct {
	ID            int64  `json:"episodeId"`
	AnimeTitle    string `json:"animeTitle"`
	EpisodeTitle  string `json:"episodeTitle"`
	EpisodeNumber int    `json:"episodeNumber,omitempty"`
}

type openDanmakuAnime struct {
	Title    string               `json:"animeTitle"`
	Episodes []openDanmakuEpisode `json:"episodes"`
}

type openDanmakuMatch struct {
	Best       *openDanmakuEpisode  `json:"best,omitempty"`
	Candidates []openDanmakuEpisode `json:"candidates"`
}

func openDanmakuBase(raw string) (*url.URL, error) {
	raw = strings.TrimSpace(raw)
	if strings.IndexFunc(raw, unicode.IsSpace) >= 0 {
		return nil, errors.New("开放弹幕地址无效")
	}
	address, err := url.Parse(raw)
	if len(raw) > 2048 || err != nil || address.Opaque != "" || address.Hostname() == "" ||
		(address.Scheme != "http" && address.Scheme != "https") || address.User != nil || address.Fragment != "" {
		return nil, errors.New("开放弹幕地址无效")
	}
	address.Path = strings.TrimRight(address.Path, "/")
	address.Path = strings.TrimSuffix(address.Path, "/api/v2")
	address.RawPath = ""
	return address, nil
}

func (engine *nativeEngine) nativeOpenDanmaku(ctx context.Context, input nativeInput) (any, error) {
	base, err := openDanmakuBase(input.ServerURL)
	if err != nil {
		return nil, err
	}
	transport := engine.downloader.client.Transport
	if browser, ok := transport.(*huangguoBrowserTransport); ok {
		transport = browser.base
	}
	client := &http.Client{Transport: transport, Timeout: openDanmakuTimeout, CheckRedirect: func(req *http.Request, via []*http.Request) error {
		if len(via) >= 3 || req.URL.Scheme != base.Scheme || !strings.EqualFold(req.URL.Host, base.Host) || req.URL.User != nil {
			return http.ErrUseLastResponse
		}
		return nil
	}}
	ctx, cancel := context.WithTimeout(ctx, openDanmakuTimeout)
	defer cancel()
	switch input.Action {
	case "openDanmakuSearch":
		animes, err := searchOpenDanmaku(ctx, client, base, input.Keyword)
		return map[string]any{"animes": animes}, err
	case "openDanmakuMatch":
		return matchOpenDanmaku(ctx, client, base, input.Title, input.EpisodeLabel, input.EpisodeNumber)
	case "openDanmakuComments":
		items, err := fetchOpenDanmakuComments(ctx, client, base, input.EpisodeID)
		return map[string]any{"items": items}, err
	default:
		return nil, errOpenDanmakuResponse
	}
}

func openDanmakuRequest(ctx context.Context, client *http.Client, base *url.URL, path string, query url.Values, body []byte, output any) error {
	target := *base
	target.Path += "/api/v2/" + path
	params := target.Query()
	for key, values := range query {
		params[key] = values
	}
	target.RawQuery = params.Encode()
	method := http.MethodGet
	if body != nil {
		method = http.MethodPost
	}
	req, err := http.NewRequestWithContext(ctx, method, target.String(), bytes.NewReader(body))
	if err != nil {
		return errOpenDanmakuResponse
	}
	req.Header.Set("Accept", "application/json")
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	response, err := client.Do(req)
	if err != nil {
		return errors.New("无法连接开放弹幕服务")
	}
	defer response.Body.Close()
	if response.StatusCode < 200 || response.StatusCode >= 300 {
		return fmt.Errorf("开放弹幕服务请求失败（HTTP %d）", response.StatusCode)
	}
	data, err := io.ReadAll(io.LimitReader(response.Body, danmakuMaxFileBytes+1))
	if err != nil || len(data) > danmakuMaxFileBytes || json.Unmarshal(data, output) != nil {
		return errOpenDanmakuResponse
	}
	return nil
}

func searchOpenDanmaku(ctx context.Context, client *http.Client, base *url.URL, keyword string) ([]openDanmakuAnime, error) {
	keyword = cleanDanmakuText(keyword, 180)
	if keyword == "" {
		return nil, errors.New("请输入弹幕搜索关键词")
	}
	var response struct {
		Success *bool `json:"success"`
		Animes  []struct {
			Title    string               `json:"animeTitle"`
			Anime    string               `json:"anime"`
			Episodes []openDanmakuEpisode `json:"episodes"`
		} `json:"animes"`
	}
	err := openDanmakuRequest(ctx, client, base, "search/episodes", url.Values{"anime": {keyword}}, nil, &response)
	if err != nil {
		return nil, err
	}
	if response.Success != nil && !*response.Success {
		return nil, errOpenDanmakuResponse
	}
	rows := make([]openDanmakuAnime, 0, min(len(response.Animes), 80))
	for _, anime := range response.Animes[:min(len(response.Animes), 80)] {
		title := cleanDanmakuText(anime.Title, 180)
		if title == "" {
			title = cleanDanmakuText(anime.Anime, 180)
		}
		group := openDanmakuAnime{Title: title, Episodes: make([]openDanmakuEpisode, 0, min(len(anime.Episodes), 500))}
		for _, episode := range anime.Episodes[:min(len(anime.Episodes), 500)] {
			if episode.ID <= 0 {
				continue
			}
			episode.AnimeTitle = title
			episode.EpisodeTitle = cleanDanmakuText(episode.EpisodeTitle, 180)
			group.Episodes = append(group.Episodes, episode)
		}
		if len(group.Episodes) > 0 {
			rows = append(rows, group)
		}
	}
	return rows, nil
}

func matchOpenDanmaku(ctx context.Context, client *http.Client, base *url.URL, title, label string, episodeNumber int) (openDanmakuMatch, error) {
	title, label = cleanDanmakuText(title, 180), cleanDanmakuText(label, 180)
	if title == "" {
		return openDanmakuMatch{}, errors.New("请输入弹幕搜索关键词")
	}
	fileName := title
	if episodeNumber > 0 {
		fileName += fmt.Sprintf(" 第%d集", episodeNumber)
	} else if label != "" {
		fileName += " " + label
	}
	body, _ := json.Marshal(map[string]string{"fileName": fileName + ".mp4"})
	var response struct {
		Matched bool                 `json:"isMatched"`
		Matches []openDanmakuEpisode `json:"matches"`
		Anime   *openDanmakuAnime    `json:"resAnime"`
		Episode *openDanmakuEpisode  `json:"resEpisode"`
	}
	matchErr := openDanmakuRequest(ctx, client, base, "match", nil, body, &response)
	result := openDanmakuMatch{Candidates: []openDanmakuEpisode{}}
	seen := map[int64]bool{}
	add := func(episode openDanmakuEpisode) {
		if episode.ID <= 0 || seen[episode.ID] || len(result.Candidates) >= 200 {
			return
		}
		seen[episode.ID] = true
		episode.AnimeTitle = cleanDanmakuText(episode.AnimeTitle, 180)
		episode.EpisodeTitle = cleanDanmakuText(episode.EpisodeTitle, 180)
		result.Candidates = append(result.Candidates, episode)
	}
	if matchErr == nil {
		for _, episode := range response.Matches {
			add(episode)
		}
		if response.Episode != nil {
			episode := *response.Episode
			if response.Anime != nil && episode.AnimeTitle == "" {
				episode.AnimeTitle = response.Anime.Title
			}
			add(episode)
			if episode.ID > 0 {
				response.Matched = true
			}
		}
		if response.Matched {
			for _, episode := range result.Candidates {
				number := openEpisodeNumber(episode)
				if episodeNumber > 0 && number > 0 && number != episodeNumber {
					continue
				}
				result.Best = &episode
				return result, nil
			}
		}
	}
	groups, err := searchOpenDanmaku(ctx, client, base, title)
	if err != nil && matchErr != nil {
		return result, err
	}
	bestScore := 0
	for _, group := range groups {
		for _, episode := range group.Episodes {
			add(episode)
			if !((episodeNumber > 0 && openEpisodeNumber(episode) == episodeNumber) ||
				(label != "" && openTitleKey(episode.EpisodeTitle) == openTitleKey(label))) {
				continue
			}
			score := 1
			if openTitleKey(group.Title) == openTitleKey(title) {
				score += 2
			}
			if score > bestScore {
				bestScore, result.Best = score, &episode
			}
		}
	}
	return result, nil
}

func openTitleKey(text string) string {
	return strings.Map(func(r rune) rune {
		if r >= 0xff01 && r <= 0xff5e {
			r -= 0xfee0
		}
		if unicode.IsSpace(r) || unicode.IsPunct(r) {
			return -1
		}
		return unicode.ToLower(r)
	}, text)
}

func openEpisodeNumber(episode openDanmakuEpisode) int {
	if episode.EpisodeNumber > 0 {
		return episode.EpisodeNumber
	}
	match := openDanmakuEpisodeNumber.FindStringSubmatch(strings.Map(func(r rune) rune {
		if r >= 0xff10 && r <= 0xff19 {
			return r - 0xfee0
		}
		return r
	}, episode.EpisodeTitle))
	if len(match) == 0 {
		return 0
	}
	number, _ := strconv.Atoi(match[1])
	return number
}

func fetchOpenDanmakuComments(ctx context.Context, client *http.Client, base *url.URL, id int64) ([]DanmakuItem, error) {
	if id <= 0 {
		return nil, errors.New("弹幕分集无效")
	}
	var response struct {
		Success  *bool             `json:"success"`
		Comments []json.RawMessage `json:"comments"`
	}
	err := openDanmakuRequest(ctx, client, base, "comment/"+strconv.FormatInt(id, 10), url.Values{"withRelated": {"true"}}, nil, &response)
	if err != nil {
		return nil, err
	}
	if response.Success != nil && !*response.Success {
		return nil, errOpenDanmakuResponse
	}
	items := make([]DanmakuItem, 0, min(len(response.Comments), openDanmakuLimit))
	type key struct {
		time  int64
		mode  DanmakuMode
		color uint32
		text  string
	}
	seen := make(map[key]bool)
	for _, raw := range response.Comments {
		var row struct {
			P string `json:"p"`
			M string `json:"m"`
		}
		if json.Unmarshal(raw, &row) != nil {
			continue
		}
		fields := strings.SplitN(row.P, ",", 4)
		if len(fields) < 3 {
			continue
		}
		seconds, err := strconv.ParseFloat(strings.TrimSpace(fields[0]), 64)
		if err != nil || math.IsNaN(seconds) || seconds < 0 || seconds >= DanmakuMaxDurationMS/1000 {
			continue
		}
		rgb, err := strconv.ParseUint(strings.TrimSpace(fields[2]), 10, 24)
		var color uint32
			if err == nil && rgb != 0 {
			color = 0xff000000 | uint32(rgb)
		}
		item := DanmakuItem{TimeMS: int64(math.Round(seconds * 1000)), Mode: parseDanmakuMode(strings.TrimSpace(fields[1])), Color: color, Text: cleanDanmakuText(row.M, 181)}
		if item.Text == "" || item.TimeMS >= DanmakuMaxDurationMS {
			continue
		}
		k := key{item.TimeMS, item.Mode, item.Color, item.Text}
		if seen[k] {
			continue
		}
		seen[k] = true
		item.ID = strconv.Itoa(len(items) + 1)
		items = append(items, item)
		if len(items) == openDanmakuLimit {
			break
		}
	}
	sort.SliceStable(items, func(i, j int) bool { return items[i].TimeMS < items[j].TimeMS })
	return items, nil
}

func cleanDanmakuText(text string, limit int) string {
	var result strings.Builder
	for _, r := range text {
		if limit == 0 {
			break
		}
		if unicode.IsControl(r) || r == '\u2028' || r == '\u2029' {
			r = ' '
		}
		result.WriteRune(r)
		limit--
	}
	return strings.TrimSpace(result.String())
}
