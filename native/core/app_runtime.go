package core

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

type Config struct {
	dataDir         string
	cacheDir        string
	MaxPagesPerSort int
	PageSize        int
	Retries         int
	InsecureTLS     bool
}

type Downloader struct {
	rankings           rankingCache
	cfg                Config
	client             *http.Client
	coverClient        *http.Client
	backgroundClient   *http.Client
	browserCookies     browserCookieJarPool
	reserveMu          sync.Mutex
	reserveNext        uint64
	reservations       map[uint64]reservation
	providerMu         sync.Mutex
	providerHosts      map[string]string
	providersMu        sync.Mutex
	providers          map[string]Provider
	providerRevisions  map[string]uint64
	limiter            *requestLimiter
	proxyRouter        *proxyRouter
	directMu           sync.Mutex
	direct             *http.Client
	diagnostics        *diagnosticLog
	disableHLSAdFilter atomic.Bool
	incognito          atomic.Value
}

func (d *Downloader) filterHLSAdsEnabled() bool {
	return d == nil || !d.disableHLSAdFilter.Load()
}

func DefaultConfig() Config { return Config{MaxPagesPerSort: 50, PageSize: 30, Retries: 2} }

type LibraryDrama struct {
	Remark         string   `json:"remark,omitempty"`
	Kind           string   `json:"kind,omitempty"`
	Layout         string   `json:"layout,omitempty"`
	Open           string   `json:"open,omitempty"`
	ChildCategory  string   `json:"childCategory,omitempty"`
	ChildLayout    string   `json:"childLayout,omitempty"`
	MetadataSchema int      `json:"metadataSchema"`
	ID             string   `json:"id"`
	Source         string   `json:"source"`
	SourceID       string   `json:"sourceId"`
	Title          string   `json:"title"`
	Description    string   `json:"description"`
	Cover          string   `json:"cover"`
	Episodes       int      `json:"episodes"`
	Category       string   `json:"category"`
	VIP            *bool    `json:"vip"`
	Heat           string   `json:"heat,omitempty"`
	Views          string   `json:"views,omitempty"`
	OnlineDate     string   `json:"onlineDate,omitempty"`
	Score          string   `json:"score,omitempty"`
	Tags           []string `json:"tags,omitempty"`
	ReleaseStatus  string   `json:"releaseStatus,omitempty"`
	Badge          string   `json:"badge,omitempty"`
}

type telegramChannelReference struct {
	ChannelID  int64 `json:"channelId"`
	AccessHash int64 `json:"accessHash"`
}

type nativeInput struct {
	Channels        []telegramChannelReference `json:"channels"`
	APIID           int                        `json:"apiId"`
	APIHash         string                     `json:"apiHash"`
	Phone           string                     `json:"phone"`
	Code            string                     `json:"code"`
	Password        string                     `json:"password"`
	Target          string                     `json:"target"`
	ChannelID       int64                      `json:"channelId"`
	ChannelIDs      []int64                    `json:"channelIds"`
	AccessHash      int64                      `json:"accessHash"`
	OffsetID        int                        `json:"offsetId"`
	Limit           int                        `json:"limit"`
	All             bool                       `json:"all"`
	Cursor          telegramDialogCursor       `json:"cursor"`
	MediaFilter     string                     `json:"mediaFilter"`
	Hashtag         string                     `json:"hashtag"`
	MediaKey        string                     `json:"mediaKey"`
	MessageID       int                        `json:"messageId"`
	MessageIDs      []int                      `json:"messageIds"`
	Private         bool                       `json:"private"`
	Transient       bool                       `json:"transient,omitempty"`
	Filters         map[string]string          `json:"filters,omitempty"`
	ProfileEpoch    uint64                     `json:"profileEpoch"`
	Message         string                     `json:"message"`
	SystemProxy     nativeSystemProxy          `json:"systemProxy"`
	Settings        nativeResourceSettings     `json:"settings"`
	JobIDs          []string                   `json:"jobIds"`
	IncludeMissing  bool                       `json:"includeMissing"`
	ExpectedCount   int                        `json:"expectedCount"`
	PlaybackSession string                     `json:"playbackSession"`
	StartMS         int64                      `json:"startMs"`
	DurationMS      int64                      `json:"durationMs"`
	Board           string                     `json:"board"`
	Entries         []nativeDownloadEpisode    `json:"entries"`
	JobID           string                     `json:"jobId"`
	Command         string                     `json:"command"`
	Action          string                     `json:"action"`
	Directory       string                     `json:"directory"`
	Cache           string                     `json:"cache"`
	Downloads       string                     `json:"downloads"`
	Source          string                     `json:"source"`
	Page            int                        `json:"page"`
	Query           string                     `json:"query"`
	Category        string                     `json:"category"`
	Drama           LibraryDrama               `json:"drama"`
	Chapter         Chapter                    `json:"chapter"`
	Index           int                        `json:"index"`
	Quality         int                        `json:"quality"`
	RouteIndex      int                        `json:"routeIndex"`
	RelayMode       string                     `json:"relayMode"`
	Cover           string                     `json:"cover"`
	Session         string                     `json:"session"`
	Sequence        int64                      `json:"sequence"`
	Force           bool                       `json:"force"`
	Bundled         bool                       `json:"bundled"`
	LowPower        bool                       `json:"lowPower"`
	RepositoryID    string                     `json:"repositoryId"`
	RepositoryURL   string                     `json:"repositoryUrl"`
	Repository      ModuleRepository           `json:"repository"`
	Repositories    []ModuleRepository         `json:"repositories"`
	UpdatesOnly     bool                       `json:"updatesOnly"`
	Version         string                     `json:"version"`
	PackageName     string                     `json:"package"`
	SHA256          string                     `json:"sha256"`
	Since           string                     `json:"since"`
	Account         json.RawMessage            `json:"account"`
	Device          string                     `json:"device"`
	File            string                     `json:"file"`
	URL             string                     `json:"url"`
	Address         string                     `json:"address"`
	Token           string                     `json:"token"`
	Tokens          []string                   `json:"tokens"`
	Credential      string                     `json:"credential"`
	Incognito       string                     `json:"incognito"`
	Clear           bool                       `json:"clear"`
	HLSConcurrency  *int                       `json:"hlsConcurrency"`
	SpeedLimitKBps  *int                       `json:"speedLimitKBps"`
	PlaybackState   string                     `json:"playbackState"`
	Bytes           int64                      `json:"bytes"`
	Method          string                     `json:"method"`
	Headers         map[string]string          `json:"headers"`
	Body            string                     `json:"body"`
	MaxBytes        int                        `json:"maxBytes"`
	Volume          int                        `json:"volume"`
	Muted           bool                       `json:"muted"`

	PreserveTelegram bool `json:"preserveTelegram"`

	StoreValue json.RawMessage            `json:"value"`
	StorePatch json.RawMessage            `json:"patch"`
	StoreFiles map[string]json.RawMessage `json:"files"`
	Flush      bool                       `json:"flush"`

	SourceIDs     []string `json:"sourceIds"`
	ServerURL     string   `json:"serverUrl"`
	Title         string   `json:"title"`
	Keyword       string   `json:"keyword"`
	EpisodeNumber int      `json:"episodeNumber"`
	EpisodeLabel  string   `json:"episodeLabel"`
	EpisodeID     int64    `json:"episodeId"`
}

type nativeCatalogResult struct {
	Note         string         `json:"note,omitempty"`
	Layout       string         `json:"layout,omitempty"`
	CategoryMeta *CatalogMeta   `json:"categoryMeta,omitempty"`
	Categories   []Category     `json:"categories,omitempty"`
	Items        []LibraryDrama `json:"items"`
	HasMore      bool           `json:"hasMore"`
	Page         int            `json:"page"`
	Warning      string         `json:"warning,omitempty"`
	LocalSearch  bool           `json:"localSearch"`
	Fresh        bool           `json:"fresh"`
	saveError    error
}

type nativePlan struct {
	ExpiresAt       int64             `json:"expiresAt,omitempty"`
	PrefetchedBytes int64             `json:"prefetchedBytes,omitempty"`
	DanmakuID       string            `json:"danmakuId,omitempty"`
	DanmakuLocal    bool              `json:"danmakuLocal,omitempty"`
	HasPreview      bool              `json:"hasPreview,omitempty"`
	Local           bool              `json:"local"`
	URL             string            `json:"url"`
	DecryptedURL    string            `json:"decryptedUrl,omitempty"`
	Headers         map[string]string `json:"headers"`
	Key             string            `json:"decryptionKey,omitempty"`
	Quality         int               `json:"quality"`
	Qualities       []int             `json:"qualities"`
	Session         string            `json:"session,omitempty"`
	RouteIndex      int               `json:"routeIndex"`
	RouteCount      int               `json:"routeCount"`
}

type nativeEngine struct {
	telegram            *telegramManager
	repositories        moduleRepositories
	settingsMu          sync.Mutex
	settings            nativeResourceSettings
	readMu              sync.Mutex
	reads               map[string]nativeReadRequest
	readCount           int
	telegramReadCount   int
	work                map[string]bool
	downloads           *nativeDownloads
	downloader          *Downloader
	directory           string
	cacheDirectory      string
	defaultDownloads    string
	store               nativeStoreBackend
	mu                  sync.Mutex
	responseCacheMu     sync.Mutex
	detailCache         *nativeResponseCache[nativeDetailValue]
	seasonsCache        *nativeResponseCache[[]nativeSeason]
	catalogWriteMu      sync.Mutex
	catalogVersion      uint64
	catalogWriteAttempt uint64
	catalogWriteError   error
	catalogClearEpoch   uint64
	catalogSaveVersion  uint64
	providerSaveVersion uint64
	catalogDiskClosed   bool
	installIDMu         sync.Mutex
	incognitoMu         sync.Mutex
	catalogDirty        map[string]uint64
	transientCatalogs   *transientCatalogCache
	catalogs            map[string][]LibraryDrama
	catalogStates       map[string]nativeCatalogState
	categoryOptions     map[string][]Category
	categoryVersions    map[string]string
	providerStates      map[string]json.RawMessage
	providerStatesSaved []byte
	recommendations     map[string]nativeRecommendationState
	incognitoSources    map[string]bool
	catalogSaveErrors   map[string]error
	catalogFlush        *time.Timer
	catalogClosed       bool
	covers              *nativeCoverCache
	stream              *nativeStreamServer
	cast                nativeCast
	playbacks           map[string]nativePlaybackChoice
	playbackMu          sync.Mutex
	playbackSequence    int64
	playbackCancel      context.CancelFunc
	sourceCatalogMu     sync.Mutex
	sourceCatalogs      map[string]chan struct{}
}

var nativeState struct {
	sync.Mutex
	engine *nativeEngine
}

func NativeText(value any) string {
	switch v := value.(type) {
	case string:
		return strings.TrimSpace(v)
	case map[string]any:
		for _, key := range []string{"url", "src", "cover", "image", "pic"} {
			if text := NativeText(v[key]); text != "" {
				return text
			}
		}
	case []any:
		for _, entry := range v {
			if text := NativeText(entry); text != "" {
				return text
			}
		}
	case json.Number:
		return string(v)
	case float64:
		return strconv.Itoa(int(v))
	case int:
		return strconv.Itoa(v)
	}
	return ""
}

func NativeNormalize(drama Drama) LibraryDrama {
	cover := ""
	for _, value := range []any{drama.Cover, drama.CoverURL, drama.CoverURLSnake, drama.Image, drama.ImageURL, drama.ImageURLSnake, drama.Img, drama.Pic, drama.Picture, drama.Poster, drama.Thumb, drama.Thumbnail} {
		candidate := NativeText(value)
		if strings.HasPrefix(candidate, "//") {
			candidate = "https:" + candidate
		}
		if IsProviderHTTPMediaURL(candidate) {
			cover = candidate
			break
		}
	}
	episodes := 0
	for _, value := range []any{drama.TotalEpisode, drama.TotalEpisodeSnake, drama.EpisodeCount, drama.EpisodeCountSnake, drama.ChapterCount, drama.ChapterCountSnake, drama.Total, drama.Episodes} {
		if count, _ := strconv.Atoi(NativeText(value)); count > episodes {
			episodes = count
		}
	}
	source, sourceID, _ := SplitProviderDramaID(drama.ID)
	return LibraryDrama{MetadataSchema: 1, ID: drama.ID, Source: source, SourceID: sourceID, Title: drama.DisplayTitle(),
		Description: FirstNonEmpty(drama.Desc, drama.Intro), Cover: cover, Episodes: episodes,
		Category: nativeDramaCategory(drama), VIP: drama.VIP,
		Remark: drama.Remark, Kind: normalizeEntryKind(drama.Kind), Layout: normalizeCatalogLayout(drama.Layout),
		Open: normalizeEntryOpen(drama.Open), ChildCategory: normalizeChildCategory(drama.ChildCategory), ChildLayout: normalizeCatalogLayout(drama.ChildLayout),
		Heat: drama.Heat, Views: drama.Views, OnlineDate: ProviderReleaseDate(drama.OnlineDate), Score: NativeDramaScore(drama.Score),
		Tags: append([]string(nil), drama.Tags...), ReleaseStatus: drama.ReleaseStatus, Badge: drama.Badge}
}

func NativeDramaScore(score string) string {
	score = strings.TrimSpace(strings.TrimSuffix(strings.TrimPrefix(strings.TrimSpace(score), "评分"), "分"))
	value, err := strconv.ParseFloat(score, 64)
	if err != nil || !(value > 0 && value <= 10) {
		return ""
	}
	return strconv.FormatFloat(value, 'f', 1, 64)
}

func nativeDramaCategory(drama Drama) string {
	category := FirstNonEmpty(drama.CategoryName, drama.CategoryNameSnake, drama.TypeName, drama.TypeNameSnake, drama.SortName, drama.SortNameSnake, drama.Category)
	if category != "" {
		return category
	}
	switch drama.ChannelName {
	case "真人剧", "短剧", "漫剧", "AI 剧", "AI剧", "AI 短剧", "AI 漫剧", "AI 换脸", "AI 魔改":
		return drama.ChannelName
	}
	return ""
}

func (d *Downloader) newNetworkClient(resolver *dnsResolver) *http.Client {
	transport := newCoreTransport(d.proxyRouter.proxy, d.cfg.InsecureTLS)
	if resolver == nil {
		resolver = newDNSResolver(transport)
	}
	cdn := newCDNTransport(transport, resolver)
	return &http.Client{Transport: newHuangguoBrowserTransport(cdn, d), Timeout: 45 * time.Second,
		CheckRedirect: func(request *http.Request, via []*http.Request) error {
			if len(via) >= 10 {
				return errors.New("站源重定向次数过多")
			}
			if len(via) > 0 && !strings.EqualFold(request.URL.Host, via[0].URL.Host) {
				request.Header.Del("X-Preview-Token")
			}
			return nil
		}}
}

func newNativeEngine(directory, cache, downloads string) (*nativeEngine, error) {
	if !filepath.IsAbs(directory) {
		return nil, errors.New("应用数据目录无效")
	}
	if !filepath.IsAbs(cache) {
		return nil, errors.New("应用缓存目录无效")
	}
	if err := os.MkdirAll(directory, 0700); err != nil {
		return nil, err
	}
	if err := os.MkdirAll(cache, 0700); err != nil {
		return nil, err
	}
	moveLegacyNativeCache(directory, cache)
	cfg := DefaultConfig()
	cfg.dataDir = directory
	cfg.cacheDir = cache
	router := &proxyRouter{}
	d := &Downloader{cfg: cfg, providerHosts: map[string]string{}, proxyRouter: router,
		limiter: newRequestLimiter(3, 0), diagnostics: newDiagnosticLog(directory)}
	router.record = d.recordDiagnostic
	d.client = d.newNetworkClient(nil)
	resolver := d.client.Transport.(*huangguoBrowserTransport).base.(*cdnTransport).resolver
	d.coverClient = d.newNetworkClient(resolver)
	d.backgroundClient = d.newNetworkClient(resolver)
	store, err := openNativeStoreBackend(filepath.Join(directory, "store"))
	if err != nil {
		return nil, err
	}
	engine := &nativeEngine{downloader: d, directory: directory, cacheDirectory: cache, defaultDownloads: nativeDefaultDownloads(directory), store: store, catalogs: map[string][]LibraryDrama{}, catalogStates: map[string]nativeCatalogState{}}
	if filepath.IsAbs(downloads) {
		engine.defaultDownloads = filepath.Clean(downloads)
	}
	d.loadModules()
	engine.loadResourceSettings()
	d.loadRankingCache()
	engine.loadCatalogCache()
	engine.covers = newNativeCoverCache(cache, d)
	telegram, err := newTelegramManager(engine)
	if err != nil {
		_ = store.close()
		return nil, err
	}
	engine.telegram = telegram
	engine.downloads = newNativeDownloads(engine)
	return engine, nil
}

func NativeRequest(raw string) (result string) {
	defer func() {
		if recover() != nil {
			result = `{"ok":false,"error":"本地核心处理失败，请重试"}`
		}
	}()
	input := nativeInput{Settings: defaultResourceSettings()}
	if len(raw) > nativeStoreMaxRequestSize || json.Unmarshal([]byte(raw), &input) != nil {
		return `{"ok":false,"error":"请求格式无效"}`
	}
	data, err := nativeDispatch(input)
	envelope := map[string]any{"ok": err == nil}
	if err != nil {
		envelope["error"] = PublicError(err).Error()
		if errors.Is(err, errNativeLocalFile) {
			envelope["code"] = "local_media"
		}
		if errors.Is(err, ErrSourceLogin) {
			envelope["code"] = "source_login"
		}
		if errors.Is(err, ErrSourceUnavailable) {
			envelope["code"] = "source_unavailable"
		}
		if errors.Is(err, errNativeStoreCorrupt) {
			envelope["code"] = "store_corrupt"
		}
		if errors.Is(err, errModuleLoad) {
			envelope["code"] = "module_load"
			nativeState.Lock()
			engine := nativeState.engine
			nativeState.Unlock()
			if engine != nil {
				envelope["sources"] = engine.sourceList()
			}
		}
		var backoff *RequestBackoff
		if errors.As(err, &backoff) {
			envelope["code"] = "source_blocked"
			envelope["retryAt"] = backoff.until
		}
	} else {
		envelope["data"] = data
	}
	body, marshalErr := json.Marshal(envelope)
	if marshalErr != nil {
		return `{"ok":false,"error":"无法读取站源返回的数据"}`
	}
	return string(body)
}

func nativeDispatch(input nativeInput) (any, error) {
	if err := nativeAuthorizeInput(input); err != nil {
		return nil, err
	}
	nativeState.Lock()
	if input.Action == "initialize" {
		if nativeState.engine == nil {
			engine, err := newNativeEngine(input.Directory, input.Cache, input.Downloads)
			if err != nil {
				nativeState.Unlock()
				return nil, err
			}
			nativeState.engine = engine
		}
		engine := nativeState.engine
		nativeState.Unlock()
		return map[string]any{"version": "0.2.17", "standalone": true, "sources": engine.sourceList()}, nil
	}
	engine := nativeState.engine
	nativeState.Unlock()
	if engine == nil {
		return nil, errors.New("应用核心尚未就绪，请重新打开应用")
	}
	if input.Action == "cancelRead" {
		engine.cancelRead(input)
		return true, nil
	}
	if input.Action == "flushCatalog" {
		return true, engine.writeCatalogDisk(context.Background())
	}
	mode := input.Incognito
	if validIncognitoMode(mode) {
		if input.Action != "seekPreview" {
			engine.syncIncognito(mode, input.Action == "setIncognito" && input.Clear)
		}
	} else if input.Action == "setIncognito" {
		return nil, errors.New("无痕模式无效")
	} else {
		mode = engine.downloader.incognitoMode()
	}
	if input.Action == "setIncognito" {
		return true, nil
	}
	duration := 60 * time.Second
	if input.Action == "tgSaveMedia" {
		duration = 24 * time.Hour
	} else if input.Action == "moveDownloads" || input.Action == "deleteAllData" {
		duration = 10 * time.Minute
	} else if input.Action == "prepareModule" || input.Action == "exportModuleBundle" {
		duration = 3 * time.Minute
	} else if input.Action == "moduleIndex" {
		duration = 90 * time.Second
	} else if input.Action == "cacheDownloadDanmaku" {
		duration = 2 * time.Minute
	} else if input.Action == "danmaku" {
		duration = 10 * time.Second
	} else if input.Action == "seekPreview" {
		duration = 1200 * time.Millisecond
	} else if input.Action == "preload" {
		duration = 15 * time.Second
	}
	ctx, cancel := context.WithTimeout(context.WithValue(context.Background(), nativeIncognitoKey{}, mode), duration)
	defer cancel()
	ctx = context.WithValue(ctx, telegramPrivateContextKey{}, input.Private)
	if strings.HasPrefix(input.Action, "tg") {
		engine.telegram.media.mu.Lock()
		ctx = context.WithValue(ctx, telegramMediaEpochContextKey{}, engine.telegram.media.epoch)
		engine.telegram.media.mu.Unlock()
	}
	if input.Action == "seekPreview" || input.Action == "danmaku" || input.Action == "preload" || input.Session != "" && (input.Action == "catalog" || input.Action == "categories" || input.Action == "suggestions" || input.Action == "recommendations" || input.Action == "metadata" || input.Action == "detail" || input.Action == "seasons" || input.Action == "tgDialogs" || input.Action == "tgChannelSnapshots" || input.Action == "tgMessages" || input.Action == "tgMessagesByIds") {
		work, finish, err := engine.beginRead(ctx, input)
		if err != nil {
			return nil, err
		}
		defer finish()
		ctx = work
	}
	switch input.Action {
	case "tgStatus":
		return engine.telegram.statusResult(ctx), nil
	case "tgSaveCredentials":
		return engine.telegram.saveCredentials(input)
	case "tgTestConnection":
		return engine.telegram.testConnection(ctx)
	case "tgAuthStartQr":
		return engine.telegram.startQR(ctx)
	case "tgAuthSendCode", "tgAuthVerifyCode", "tgAuthVerifyPassword", "tgAuthCancel":
		return engine.telegram.authAction(ctx, input)
	case "tgAuthLogout":
		return engine.telegram.logout(ctx)
	case "tgChannelSnapshots":
		return engine.telegram.channelSnapshots(ctx, input)
	case "tgDialogs":
		return engine.telegram.dialogs(ctx, input)
	case "tgResolveChannel":
		return engine.telegram.resolve(ctx, input)
	case "tgJoinChannel":
		return engine.telegram.join(ctx, input)
	case "tgLeaveChannel":
		return engine.telegram.leave(ctx, input)
	case "tgMessages":
		return engine.telegram.messages(ctx, input)
	case "tgMessagesByIds":
		return engine.telegram.messagesByIDs(ctx, input)
	case "tgMarkRead":
		return engine.telegram.markRead(ctx, input)
	case "tgSaveMedia":
		return engine.telegram.saveMedia(ctx, input)
	case "tgPrefetchMedia":
		return true, engine.telegram.media.prefetchMedia(ctx, input.MediaKey)
	case "tgClearMedia":
		if input.Private {
			engine.telegram.media.clearPrivate(input.ChannelIDs)
		} else {
			engine.telegram.media.clearMemory()
		}
		return true, nil
	case "tgCancelSaves":
		engine.telegram.media.cancelSaves()
		return true, nil
	case "recordVideoDiagnostic":
		if engine.downloader == nil || engine.downloader.diagnostics == nil ||
			engine.downloader.cacheScope(ctx, input.Source) != nativeCacheDisk {
			return true, nil
		}
		message := Truncate(redactErrorString(input.Message), 4096)
		return true, engine.downloader.diagnostics.write(diagnosticEvent{
			Event: "video.decoder", Level: "info", Source: input.Source, Message: message,
		})
	case "updateSystemProxy":
		return true, engine.updateSystemProxy(input.SystemProxy)
	case "resetNetwork":
		if input.PreserveTelegram {
			engine.resetNetworkTransports()
		} else {
			engine.resetNetwork()
		}
		return true, nil
	case "resourceSettings":
		return engine.resourceSettings(), nil
	case "webDavCredential":
		return engine.webDavCredential(input.Command, input.Credential)
	case "saveResourceSettings":
		return engine.saveResourceSettings(input.Settings)
	case "controlDownloadBatch":
		return engine.downloads.controlBatch(ctx, input.JobIDs, input.Command)
	case "preload":
		return engine.nativePreload(ctx, input)
	case "seekPreview":
		return engine.nativeSeekPreview(ctx, input)
	case "danmaku":
		return engine.nativeDanmaku(ctx, input)
	case "openDanmakuMatch", "openDanmakuSearch", "openDanmakuComments":
		return engine.nativeOpenDanmaku(ctx, input)
	case "recommendations":
		return engine.nativeRecommendations(ctx, input)
	case "cachedRecommendations":
		return engine.cachedRecommendations(nativeActionSource(input), input.Category)
	case "modules":
		items, err := engine.modules()
		return map[string]any{"items": items}, err
	case "exportBackupArchive":
		file, err := engine.exportBackupArchive(ctx, []byte(input.Body))
		return map[string]string{"file": file}, err
	case "prepareBackupArchive":
		body, items, err := engine.prepareBackupArchive(ctx, input.File)
		return map[string]any{"body": body, "items": items}, err
	case "checkSourceHealth":
		items, err := engine.checkSourceHealth(ctx, input.SourceIDs)
		return map[string]any{"items": items}, err
	case "moduleRepositories":
		return map[string]any{"repositories": engine.moduleRepositoryStatuses()}, nil
	case "saveModuleRepository":
		items, err := engine.saveModuleRepository(input.Repository)
		return map[string]any{"repositories": items}, err
	case "saveModuleRepositories":
		if input.Repositories == nil {
			return nil, errors.New("订阅源配置无效")
		}
		items, err := engine.saveModuleRepositories(input.Repositories)
		return map[string]any{"repositories": items}, err
	case "deleteModuleRepository":
		items, err := engine.deleteModuleRepository(input.RepositoryID)
		return map[string]any{"repositories": items}, err
	case "testModuleRepository":
		return engine.testModuleRepository(ctx, input.URL)
	case "moduleIndex":
		return engine.moduleStore(ctx, moduleIndexOptions{force: input.Force, updatesOnly: input.UpdatesOnly, repositoryID: input.RepositoryID})
	case "prepareModule":
		if input.LowPower {
			ctx = context.WithValue(ctx, moduleLowPowerKey{}, true)
		}
		return engine.prepareModule(ctx, input.File, input.URL, input.Source, input.Bundled, input.RepositoryID, input.RepositoryURL, input.Version)
	case "exportModuleBundle":
		file, err := engine.exportModuleBundle(ctx, input.SourceIDs)
		return map[string]string{"file": file}, err
	case "prepareModuleBundle":
		items, err := engine.prepareModuleBundle(ctx, input.File)
		return map[string]any{"items": items}, err
	case "discardModulePackages":
		return true, engine.discardModulePackages(input.Tokens)
	case "installModule":
		return engine.installModulePackage(input.Token, input.Source)
	case "uninstallModule":
		return engine.uninstallModule(input.Source)
	case "sourceDevices":
		return engine.sourceDevices(ctx, nativeActionSource(input), input.Command == "register")
	case "soraniAccount", "sourceAccount":
		return engine.sourceAccount(ctx, nativeActionSource(input), input.Command, input.Account)
	case "rankingBoards":
		boards := []RankingBoard{}
		for _, board := range allRankingBoards() {
			if nativeSourceAvailable(board.Source) {
				boards = append(boards, board)
			}
		}
		return map[string]any{"items": boards}, nil
	case "rankings":
		return engine.nativeRanking(ctx, input)
	case "suggestions":
		items, err := engine.suggestions(ctx, nativeActionSource(input), input.Query)
		return map[string]any{"items": items}, err
	case "downloadDirectory":
		engine.downloads.mu.Lock()
		root := engine.downloads.root
		engine.downloads.mu.Unlock()
		return map[string]string{"directory": root}, nil
	case "webDavRequest":
		return engine.webDavRequest(ctx, input)
	case "storage":
		return engine.storage()
	case "storageSpace":
		directory := input.Directory
		if directory == "" {
			engine.downloads.mu.Lock()
			directory = engine.downloads.root
			engine.downloads.mu.Unlock()
		}
		return true, engine.downloads.storage.check(directory, input.Bytes)
	case "store":
		switch input.Command {
		case "exists":
			exists, err := engine.store.exists()
			return map[string]bool{"exists": exists}, err
		case "read":
			value, fallback, err := engine.store.readWithStatus(input.File)
			return map[string]any{"value": value, "fallback": fallback}, err
		case "write":
			return true, engine.store.write(input.File, input.StoreValue, input.Flush)
		case "patchLibrary":
			return true, engine.store.patchLibrary(input.Directory, input.StoreFiles)
		case "patch":
			return true, engine.store.patch(input.File, input.StorePatch, input.Flush)
		case "flush":
			return true, engine.store.flush()
		case "compact":
			return true, engine.store.compact(input.File)
		case "quarantine":
			return true, engine.store.quarantine(input.File)
		case "replaceAll":
			return true, engine.store.replaceAll(input.StoreFiles)
		case "remove":
			return true, engine.store.remove(input.Directory)
		case "dump":
			return engine.store.dump()
		default:
			return nil, errors.New("不支持的本地存储操作")
		}
	case "installId":
		id, err := engine.installID()
		return map[string]string{"id": id}, err
	case "cache":
		return map[string]int64{"bytes": engine.cacheBytes()}, nil
	case "clearCache":
		return true, engine.clearCache()
	case "deleteAllData":
		leftover, err := engine.deleteAllData()
		return map[string]any{"leftover": leftover}, err
	case "moveDownloads":
		leftover, reason, err := engine.moveDownloads(ctx, input.Directory)
		return map[string]string{"leftover": leftover, "leftoverReason": reason}, err
	case "workLease":
		count, err := engine.workLease(input.JobID, input.Command)
		return map[string]int{"count": count}, err
	case "downloadPolicy", "playbackActivity":
		return true, engine.downloads.policy.update(input)
	case "downloads":
		snapshot, err := engine.downloads.snapshotSince(input.Since)
		if !input.IncludeMissing {
			delete(snapshot, "missing")
		}
		return snapshot, err
	case "removeMissingDownloads":
		return true, engine.downloads.removeMissingDownloads(input.Source, input.ExpectedCount)
	case "enqueueDownloads":
		added, err := engine.downloads.enqueueContext(ctx, input)
		return map[string]int{"added": added}, err
	case "controlDownloads":
		return true, engine.downloads.control(input.JobID, input.Command)
	case "beginConversion":
		return engine.downloads.beginConversion(input.JobID)
	case "finishConversion":
		return true, engine.downloads.finishConversion(input.JobID, input.Command, input.DurationMS)
	case "cacheDownloadDanmaku":
		return engine.cacheDownloadDanmaku(ctx, input.JobID, input.DurationMS)
	case "localPlayback":
		plan, _, err := engine.downloads.localPlan(input.Drama.ID, input.Index)
		if err == nil {
			plan = engine.attachLocalPlayback(ctx, plan, input.Drama.ID, input.Index)
		}
		return plan, err
	case "catalog":
		result, err := engine.nativeCatalog(ctx, input)
		if errors.Is(err, context.DeadlineExceeded) {
			return nil, errors.New("站源响应超时，请重试")
		}
		return result, err
	case "cached":
		if !ValidNativeCategory(canonicalProviderSource(input.Source), input.Category) {
			if err := nativeSourceError(input.Source); err != nil {
				return nil, err
			}
			return nil, errors.New("内容分类无效")
		}
		key := filteredNativeCatalogKey(input.Source, input.Category, normalizeCatalogFilters(input.Filters))
		return engine.nativeCached(key, input.Transient), nil
	case "categories":
		options, err := engine.nativeCategoryOptions(ctx, input.Source, input.Force)
		result := map[string]any{"items": options.Items}
		if options.IncludeAll != nil && !*options.IncludeAll {
			result["includeAll"] = false
		}
		return result, err
	case "cover":
		return engine.loadCover(ctx, input.Drama, input.Force)
	case "prepareCover":
		return engine.prepareCover(ctx, input.Drama)
	case "detail":
		return engine.nativeDetail(ctx, input.Drama, input.Force)
	case "seasons":
		return engine.nativeSeasons(ctx, input.Drama, input.Force)
	case "metadata":
		return engine.nativeMetadata(ctx, input.Drama)
	case "followCheck":
		return engine.nativeFollowCheck(ctx, input.Drama)
	case "followSeasons":
		return engine.nativeFollowSeasons(ctx, input.Drama)
	case "resolve", "fallback", "switchRoute":
		playback, finish, err := engine.nativeBeginPlayback(ctx, input.Sequence)
		if err != nil {
			return nil, err
		}
		defer finish()
		switch input.Action {
		case "fallback":
			return engine.nativeNextPlayback(playback, input.Session)
		case "switchRoute":
			if input.Index < 0 {
				return nil, errors.New("该集没有其他可用的播放线路")
			}
			return engine.nativePlaybackRoute(playback, input.Session, input.Index)
		}
		return engine.nativeResolve(playback, input)
	case "cancelPlayback":
		engine.nativeCancelPlayback(input.Sequence)
		return true, nil
	case "release":
		engine.nativeReleasePlayback(input.Session)
		return true, nil
	case "cast":
		return engine.nativeCast(ctx, input)
	default:
		return nil, errors.New("不支持的应用操作")
	}
}

func (engine *nativeEngine) nativeCatalog(ctx context.Context, input nativeInput) (nativeCatalogResult, error) {
	source := canonicalProviderSource(input.Source)
	if !registeredProviderSource(source) {
		return nativeCatalogResult{}, errors.New("请选择有效站源")
	}
	category := strings.TrimSpace(input.Category)
	if !ValidNativeCategory(source, category) {
		if err := nativeSourceError(source); err != nil {
			return nativeCatalogResult{}, err
		}
		return nativeCatalogResult{}, errors.New("内容分类无效")
	}
	filters := normalizeCatalogFilters(input.Filters)
	cacheKey := filteredNativeCatalogKey(source, category, filters)
	engine.mu.Lock()
	transient := input.Transient || engine.transientCatalogKeyLocked(cacheKey)
	engine.mu.Unlock()
	if err := ctx.Err(); err != nil {
		return nativeCatalogResult{}, err
	}
	ctx = engine.withCatalogEpoch(ctx)
	ctx = context.WithValue(ctx, transientCatalogKey{}, input.Transient)
	ctx = context.WithValue(ctx, catalogProviderRevisionKey{}, engine.downloader.providerRevision(source))
	page := max(1, input.Page)
	query := strings.TrimSpace(input.Query)
	if query == "" && !transient {
		if retried, err := engine.retryCatalogSave(ctx, source); retried {
			cached := engine.nativeCached(cacheKey)
			if err != nil || len(cached.Items) > 0 {
				return cached, nil
			}
		}
	}
	if query == "" && page == 1 && !input.Force {
		if cached := engine.nativeCached(cacheKey, input.Transient); cached.Fresh {
			return cached, nil
		}
	}
	d := engine.downloader
	result := nativeCatalogResult{Items: []LibraryDrama{}, Page: page}
	registered, hasProvider := d.provider(source)
	if searcher, ok := providerAs[WarningSearcher](registered); ok && query != "" {
		items, more, warning, err := searcher.SearchWithWarning(ctx, page, query)
		if err != nil {
			return result, err
		}
		for _, drama := range items {
			result.Items = append(result.Items, NativeNormalize(drama))
		}
		result.Warning, result.HasMore = warning, more
		return result, nil
	}
	if searcher, ok := providerAs[Searcher](registered); ok && query != "" {
		items, more, err := searcher.Search(ctx, page, query)
		if err != nil {
			return result, err
		}
		for _, drama := range items {
			result.Items = append(result.Items, NativeNormalize(drama))
		}
		result.HasMore = more
		return result, nil
	}
	if query != "" {
		engine.mu.Lock()
		items := append([]LibraryDrama{}, engine.catalogs[source]...)
		engine.mu.Unlock()
		for _, item := range items {
			if item.Open == "collection" {
				continue
			}
			text := NativeSearchText(item.Title + " " + item.Description + " " + strings.Join(item.Tags, " "))
			matches := true
			for _, word := range strings.Fields(query) {
				matches = matches && strings.Contains(text, NativeSearchText(word))
			}
			if matches {
				result.Items = append(result.Items, item)
			}
		}
		result.LocalSearch = true
		return result, nil
	}
	if !hasProvider {
		return result, errors.New("请选择有效站源")
	}
	descriptor := registered.Descriptor()
	unlock, lockErr := engine.lockSourceCatalog(ctx, source)
	if lockErr != nil {
		return nativeCatalogResult{}, lockErr
	}
	defer unlock()
	if err := ctx.Err(); err != nil {
		return result, err
	}
	var items []Drama
	var err error
	allowEmptyCatalog := descriptor.AllowEmptyCatalog
	if descriptor.ContinuousFeed {
		engine.mu.Lock()
		known := make(map[string]bool, len(engine.catalogs[cacheKey]))
		for _, drama := range engine.catalogs[cacheKey] {
			known[drama.ID] = true
		}
		engine.mu.Unlock()
		ctx = context.WithValue(ctx, LibraryKnownKey{}, known)
		if page > 1 {
			ctx = context.WithValue(ctx, LibraryMoreKey{}, true)
		}
	}
	if provider, ok := registered.(FilteredCatalogProvider); ok {
		var response ProviderCatalogPage
		response, err = provider.FilteredCatalogPage(ctx, page, category, filters)
		if err == nil && response.Warning != "" {
			err = errors.New(response.Warning)
		}
		items, result.HasMore, result.Warning = response.Items, response.HasMore, response.Warning
		result.Note, result.Layout, result.CategoryMeta = response.Note, normalizeCatalogLayout(response.Layout), normalizeCatalogMeta(response.CategoryMeta)
	} else {
		items, result.HasMore, err = registered.CatalogPage(ctx, page, category)
	}
	if err != nil && len(items) == 0 {
		return result, err
	}
	if len(items) == 0 && page == 1 && !allowEmptyCatalog && result.Note == "" {
		return result, errors.New("站源暂未返回剧集，请稍后刷新")
	}
	if err != nil {
		result.Warning = PublicError(err).Error()
	}
	seen := map[string]bool{}
	for _, drama := range items {
		if drama.ID == "" || seen[drama.ID] {
			continue
		}
		seen[drama.ID] = true
		result.Items = append(result.Items, NativeNormalize(drama))
	}
	engine.saveCatalogCache(ctx, cacheKey, &result)
	return result, nil
}

func (engine *nativeEngine) nativeDetail(ctx context.Context, drama LibraryDrama, refresh ...bool) (any, error) {
	ctx = engine.withCatalogEpoch(ctx)
	source, sourceID, valid := SplitProviderDramaID(drama.ID)
	if !valid {
		return nil, errors.New("剧集信息无效，请刷新剧库")
	}
	p, ok := engine.downloader.provider(source)
	if !ok {
		return nil, errors.New("请选择有效站源")
	}
	force := len(refresh) > 0 && refresh[0]
	scope := engine.downloader.cacheScope(ctx, source)
	key := nativeResponseKey{nativeResponseScope: nativeResponseScope{source: source, scope: scope},
		sourceID: sourceID, revision: engine.downloader.providerRevision(source)}
	value, err := engine.detailResponses().getOrFetch(ctx, key, force, scope != nativeCacheSkip, func(work context.Context) (nativeDetailValue, error) {
		raw, chapters, err := p.Detail(work, sourceID)
		if err != nil {
			return nativeDetailValue{}, err
		}
		if len(chapters) == 0 {
			return nativeDetailValue{}, errors.New("该剧暂时没有可播放的分集")
		}
		normalized := NativeNormalize(raw)
		fresh := LibraryDrama{MetadataSchema: 1}
		if normalized.Source == source && normalized.SourceID == sourceID {
			fresh = normalized
		}
		fresh.ID, fresh.Source, fresh.SourceID = ProviderDramaID(source, sourceID), source, sourceID
		fresh.Episodes = len(chapters)
		if p.Descriptor().KeepDetailEpisodes {
			fresh.Episodes = max(fresh.Episodes, normalized.Episodes)
		}
		return nativeDetailValue{Drama: fresh, Chapters: chapters}, nil
	})
	if err != nil {
		return nil, err
	}
	if engine.downloader.cacheScope(ctx, source) != scope || engine.downloader.providerRevision(source) != key.revision {
		return nil, context.Canceled
	}
	value.Drama.ID = drama.ID
	fresh := MergeNativeDrama(cloneLibraryDrama(drama), value.Drama)
	warning := ""
	if err := engine.saveDetailMetadata(ctx, value.Drama); err != nil {
		warning = err.Error()
	}
	return map[string]any{"drama": fresh, "chapters": value.Chapters, "warning": warning}, nil
}

func (engine *nativeEngine) nativeResolve(ctx context.Context, input nativeInput) (nativePlan, error) {
	if _, _, valid := SplitProviderDramaID(input.Drama.ID); !valid {
		return nativePlan{}, errors.New("剧集信息无效")
	}
	if !input.Force && engine.downloads != nil {
		if plan, found, err := engine.downloads.localChapterPlan(input.Drama.ID, input.Index, input.Chapter.ID); found || err != nil {
			if err == nil {
				plan = engine.attachLocalPlayback(ctx, plan, input.Drama.ID, input.Index)
			}
			return plan, err
		}
	}
	task := Task{DramaID: input.Drama.ID, DramaTitle: input.Drama.Title, Chapter: input.Chapter, Index: input.Index}
	media, err := engine.downloader.resolveProviderMedia(ctx, task)
	if err != nil {
		return nativePlan{}, err
	}
	choice := nativePlaybackChoices(media, input.Quality)
	choice.source = SourceFromDramaID(task.DramaID)
	if p, ok := engine.downloader.provider(choice.source); ok {
		if danmaku, ok := providerAs[DanmakuProvider](p); ok {
			if series, video, valid := danmaku.DanmakuIDs(task); valid {
				choice.danmakuSource, choice.danmakuSeries, choice.danmakuVideo = p.Descriptor().ID, series, video
			}
		}
	}
	return engine.nativeOpenPlayback(ctx, choice)
}
