package core

import (
	"bytes"
	"container/list"
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/gotd/td/tg"
	"github.com/gotd/td/tgerr"
)

const (
	telegramChunkSize       = 512 << 10
	telegramBlockCacheLimit = 32 << 20
	telegramDiskCacheLimit  = 256 << 20
	telegramImageLimit      = 16 << 20
	telegramAssetLimit      = 8192
)

type telegramPrivateContextKey struct{}
type telegramMediaSourceContextKey struct{}
type telegramMediaEpochContextKey struct{}

type telegramMediaSource struct {
	channelID int64
	messageID int
}

type telegramMediaAsset struct {
	channelID int64
	messageID int
	key       string
	diskKey   string
	location  tg.InputFileLocationClass
	dc        int
	size      int64
	name      string
	mime      string
	image     bool
	private   bool
	vault     bool
	data      []byte
	gate      chan struct{}
	lastUsed  time.Time
	ctx       context.Context
	cancel    context.CancelFunc
}

type telegramCacheEntry struct {
	key  string
	data []byte
}

type telegramMediaFlight struct {
	cancel  context.CancelFunc
	done    chan struct{}
	waiters int
	data    []byte
	err     error
}

type telegramMediaCache struct {
	manager             *telegramManager
	directory           string
	mu                  sync.Mutex
	diskMu              sync.RWMutex
	diskWriteBytes      int
	diskWriteCount      int
	assets              map[string]*telegramMediaAsset
	identities          map[string]string
	blocks              map[string]*list.Element
	lru                 list.List
	bytes               int
	flights             map[string]*telegramMediaFlight
	videoGate           chan struct{}
	imageGate           chan struct{}
	prefetchGate        chan struct{}
	ctx                 context.Context
	cancel              context.CancelFunc
	mediaPrefetchCancel context.CancelFunc
	epoch               uint64
	clearEpoch          uint64
	revokedChannels     map[int64]bool
	saves               map[uint64]context.CancelFunc
	nextSave            uint64
	fetch               func(context.Context, *telegramMediaAsset, int64, int) ([]byte, error)
}

func newTelegramMediaCache(manager *telegramManager) *telegramMediaCache {
	ctx, cancel := context.WithCancel(context.Background())
	cache := &telegramMediaCache{manager: manager, directory: filepath.Join(manager.engine.cacheDirectory, "tg-media-v1"), assets: map[string]*telegramMediaAsset{}, identities: map[string]string{}, blocks: map[string]*list.Element{}, flights: map[string]*telegramMediaFlight{}, videoGate: make(chan struct{}, 6), imageGate: make(chan struct{}, 4), prefetchGate: make(chan struct{}, 4), ctx: ctx, cancel: cancel, saves: map[uint64]context.CancelFunc{}}
	cache.fetch = cache.fetchTelegram
	return cache
}

func (cache *telegramMediaCache) register(ctx context.Context, identity string, asset telegramMediaAsset) (string, string, error) {
	stream, err := cache.manager.engine.streamServer()
	if err != nil {
		return "", "", err
	}
	if err := stream.ensureLoopback(ctx); err != nil {
		return "", "", err
	}
	cache.mu.Lock()
	defer cache.mu.Unlock()
	if err := ctx.Err(); err != nil {
		return "", "", err
	}
	explicitPrivate, _ := ctx.Value(telegramPrivateContextKey{}).(bool)
	mode, _ := ctx.Value(nativeIncognitoKey{}).(string)
	vault := asset.private || explicitPrivate
	private := vault || cache.manager.engine.downloader.incognitoMode() == "all" || mode == "all"
	source, _ := ctx.Value(telegramMediaSourceContextKey{}).(telegramMediaSource)
	if epoch, bound := ctx.Value(telegramMediaEpochContextKey{}).(uint64); bound && (epoch < cache.clearEpoch || epoch != cache.epoch && (vault || cache.revokedChannels[source.channelID])) {
		return "", "", context.Canceled
	}
	asset.channelID, asset.messageID = source.channelID, source.messageID
	asset.vault = vault
	if vault {
		identity += ":vault"
	} else if private {
		identity += ":private"
	}
	embedded := asset.data
	if len(embedded) > telegramImageLimit {
		return "", "", errors.New("Telegram 图片超过缓存上限")
	}
	asset.data = nil
	key, exists := cache.identities[identity]
	if exists {
		old := cache.assets[key]
		if asset.channelID == 0 {
			asset.channelID, asset.messageID = old.channelID, old.messageID
		}
		asset.key, asset.diskKey, asset.private, asset.lastUsed, asset.gate, asset.ctx = key, old.diskKey, private, time.Now(), old.gate, old.ctx
		asset.cancel = old.cancel
		cache.assets[key] = &asset
	} else {
		if len(cache.assets) >= telegramAssetLimit {
			var oldest string
			for token, item := range cache.assets {
				if oldest == "" || item.lastUsed.Before(cache.assets[oldest].lastUsed) {
					oldest = token
				}
			}
			cache.assets[oldest].cancel()
			delete(cache.assets, oldest)
			for name, token := range cache.identities {
				if token == oldest {
					delete(cache.identities, name)
					break
				}
			}
		}
		token := make([]byte, 24)
		if _, err := rand.Read(token); err != nil {
			return "", "", err
		}
		key = hex.EncodeToString(token)
		digest := sha256.Sum256([]byte(identity))
		asset.diskKey = hex.EncodeToString(digest[:])
		concurrency := 3
		if asset.image {
			concurrency = 2
		}
		asset.key, asset.private, asset.lastUsed, asset.gate = key, private, time.Now(), make(chan struct{}, concurrency)
		asset.ctx, asset.cancel = context.WithCancel(cache.ctx)
		cache.assets[key] = &asset
		cache.identities[identity] = key
	}
	if embedded != nil {
		cache.rememberLocked(asset.ctx, key+":embedded", embedded)
	}
	stream.listenerMu.Lock()
	origin := stream.address
	stream.listenerMu.Unlock()
	return key, origin + "/tg/" + key, nil
}

func (cache *telegramMediaCache) asset(key string) (*telegramMediaAsset, bool) {
	cache.mu.Lock()
	defer cache.mu.Unlock()
	asset, ok := cache.assets[key]
	if ok {
		asset.lastUsed = time.Now()
	}
	return asset, ok
}

func (cache *telegramMediaCache) cached(key string) ([]byte, bool) {
	cache.mu.Lock()
	defer cache.mu.Unlock()
	entry, ok := cache.blocks[key]
	if !ok {
		return nil, false
	}
	cache.lru.MoveToFront(entry)
	return entry.Value.(telegramCacheEntry).data, true
}

func (cache *telegramMediaCache) remember(ctx context.Context, key string, data []byte) {
	if len(data) > telegramBlockCacheLimit {
		return
	}
	cache.mu.Lock()
	defer cache.mu.Unlock()
	cache.rememberLocked(ctx, key, data)
}

func (cache *telegramMediaCache) rememberLocked(ctx context.Context, key string, data []byte) {
	if ctx.Err() != nil {
		return
	}
	if entry, ok := cache.blocks[key]; ok {
		cache.bytes -= len(entry.Value.(telegramCacheEntry).data)
		cache.lru.Remove(entry)
	}
	cache.blocks[key] = cache.lru.PushFront(telegramCacheEntry{key: key, data: data})
	cache.bytes += len(data)
	for cache.bytes > telegramBlockCacheLimit {
		oldest := cache.lru.Back()
		value := oldest.Value.(telegramCacheEntry)
		cache.bytes -= len(value.data)
		delete(cache.blocks, value.key)
		cache.lru.Remove(oldest)
	}
}

func (cache *telegramMediaCache) shared(ctx context.Context, asset *telegramMediaAsset, key string, load func(context.Context) ([]byte, error)) ([]byte, error) {
	cache.mu.Lock()
	flight, ok := cache.flights[key]
	if !ok {
		work, cancel := context.WithCancel(asset.ctx)
		flight = &telegramMediaFlight{cancel: cancel, done: make(chan struct{})}
		cache.flights[key] = flight
		go func() {
			flight.data, flight.err = load(work)
			cache.mu.Lock()
			if cache.flights[key] == flight {
				delete(cache.flights, key)
			}
			close(flight.done)
			cache.mu.Unlock()
			cancel()
		}()
	}
	flight.waiters++
	cache.mu.Unlock()
	defer func() {
		cache.mu.Lock()
		flight.waiters--
		if flight.waiters == 0 {
			flight.cancel()
			if cache.flights[key] == flight {
				delete(cache.flights, key)
			}
		}
		cache.mu.Unlock()
	}()
	select {
	case <-ctx.Done():
		return nil, ctx.Err()
	case <-flight.done:
		return flight.data, flight.err
	}
}

func (cache *telegramMediaCache) block(ctx context.Context, asset *telegramMediaAsset, offset int64) ([]byte, error) {
	if err := asset.ctx.Err(); err != nil {
		return nil, err
	}
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	key := fmt.Sprintf("%s:%d", asset.key, offset)
	if data, ok := cache.cached(key); ok {
		return data, nil
	}
	explicitPrivate, _ := ctx.Value(telegramPrivateContextKey{}).(bool)
	mode, _ := ctx.Value(nativeIncognitoKey{}).(string)
	disk := !asset.image && !asset.private && !asset.vault && !explicitPrivate && mode != "all"
	return cache.shared(ctx, asset, key, func(ctx context.Context) ([]byte, error) {
		if data, ok := cache.cached(key); ok {
			return data, nil
		}
		file := filepath.Join(cache.directory, fmt.Sprintf("%s-%d.chunk", asset.diskKey, offset))
		if disk {
			data, err := cache.readDisk(file, telegramChunkSize)
			if err == nil && len(data) > 0 && (asset.size <= 0 || int64(len(data)) == min(int64(telegramChunkSize), asset.size-offset)) {
				cache.remember(ctx, key, data)
				return data, nil
			}
			if !os.IsNotExist(err) {
				cache.diskMu.Lock()
				_ = os.Remove(file)
				cache.diskMu.Unlock()
			}
		}
		select {
		case <-ctx.Done():
			return nil, ctx.Err()
		case asset.gate <- struct{}{}:
		}
		defer func() { <-asset.gate }()
		gate := cache.videoGate
		if asset.image {
			gate = cache.imageGate
		}
		select {
		case <-ctx.Done():
			return nil, ctx.Err()
		case gate <- struct{}{}:
		}
		defer func() { <-gate }()
		data, err := cache.fetch(ctx, asset, offset, telegramChunkSize)
		if err != nil {
			return nil, err
		}
		if len(data) > telegramChunkSize {
			return nil, errors.New("Telegram 文件分块超过上限")
		}
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		complete := len(data) > 0 && (asset.size <= 0 || offset < asset.size && int64(len(data)) == min(int64(telegramChunkSize), asset.size-offset))
		if disk && complete {
			_ = cache.writeDisk(ctx, file, data)
		}
		if complete || asset.image && asset.size == 0 {
			cache.remember(ctx, key, data)
		}
		return data, nil
	})
}

func (cache *telegramMediaCache) fetchTelegram(ctx context.Context, asset *telegramMediaAsset, offset int64, limit int) ([]byte, error) {
	var data []byte
	err := cache.manager.withAPI(ctx, true, func(ctx context.Context, run *telegramRun) error {
		cache.mu.Lock()
		location, dc := asset.location, asset.dc
		cache.mu.Unlock()
		invoker, err := run.fileDC(ctx, dc)
		if err != nil {
			return err
		}
		data, err = telegramGetFile(ctx, invoker, run.fileDC, location, offset, limit, func(ctx context.Context) (tg.InputFileLocationClass, int, error) {
			return cache.refreshReference(ctx, run.api, asset, location)
		})
		return err
	})
	return data, err
}

func (cache *telegramMediaCache) prefetch(ctx context.Context, asset *telegramMediaAsset, offset int64) bool {
	if err := ctx.Err(); err != nil {
		return false
	}
	key := fmt.Sprintf("%s:%d", asset.key, offset)
	cache.mu.Lock()
	_, cached := cache.blocks[key]
	_, inFlight := cache.flights[key]
	cache.mu.Unlock()
	if cached || inFlight {
		return true
	}
	select {
	case <-ctx.Done():
		return false
	case cache.prefetchGate <- struct{}{}:
		go func() {
			defer func() { <-cache.prefetchGate }()
			_, _ = cache.block(ctx, asset, offset)
		}()
		return true
	default:
		return false
	}
}

func (cache *telegramMediaCache) cancelMediaPrefetchLocked() {
	if cache.mediaPrefetchCancel != nil {
		cache.mediaPrefetchCancel()
		cache.mediaPrefetchCancel = nil
	}
}

func (cache *telegramMediaCache) prefetchMedia(ctx context.Context, mediaKey string) error {
	cache.mu.Lock()
	defer cache.mu.Unlock()
	cache.cancelMediaPrefetchLocked()
	if mediaKey == "" {
		return nil
	}
	if err := ctx.Err(); err != nil {
		return err
	}
	asset, ok := cache.assets[mediaKey]
	if !ok {
		return errors.New("Telegram 媒体已失效，请刷新消息")
	}
	if asset.image || asset.size <= 0 {
		return nil
	}
	mode, _ := ctx.Value(nativeIncognitoKey{}).(string)
	private, _ := ctx.Value(telegramPrivateContextKey{}).(bool)
	work := context.WithValue(asset.ctx, nativeIncognitoKey{}, mode)
	work = context.WithValue(work, telegramPrivateContextKey{}, private)
	work, cancel := context.WithTimeout(work, 30*time.Second)
	cache.mediaPrefetchCancel = cancel
	go func() {
		defer cancel()
		offsets := []int64{0}
		if asset.mime == "video/mp4" && asset.size > telegramChunkSize {
			offsets = append(offsets, (asset.size-1)/telegramChunkSize*telegramChunkSize)
		}
		for _, offset := range offsets {
			select {
			case <-work.Done():
				return
			case cache.prefetchGate <- struct{}{}:
			}
			_, err := cache.block(work, asset, offset)
			<-cache.prefetchGate
			if err != nil {
				return
			}
		}
	}()
	return nil
}

func telegramGetFile(ctx context.Context, invoker tg.Invoker, fileDC func(context.Context, int) (tg.Invoker, error), location tg.InputFileLocationClass, offset int64, limit int, refresh func(context.Context) (tg.InputFileLocationClass, int, error)) ([]byte, error) {
	refreshed, migrations := false, 0
	for {
		result, err := tg.NewClient(invoker).UploadGetFile(ctx, &tg.UploadGetFileRequest{Location: location, Offset: offset, Limit: limit})
		if tgerr.Is(err, "FILE_REFERENCE_EXPIRED") && !refreshed && refresh != nil {
			var dc int
			location, dc, err = refresh(ctx)
			if err != nil {
				return nil, err
			}
			invoker, err = fileDC(ctx, dc)
			if err != nil {
				return nil, err
			}
			refreshed = true
			continue
		}
		if migration, ok := tgerr.AsType(err, "FILE_MIGRATE"); ok {
			if migrations == 2 {
				return nil, errors.New("Telegram 文件 DC 迁移次数过多")
			}
			migrations++
			invoker, err = fileDC(ctx, migration.Argument)
			if err != nil {
				return nil, err
			}
			continue
		}
		if err != nil {
			return nil, err
		}
		file, ok := result.(*tg.UploadFile)
		if !ok {
			return nil, fmt.Errorf("Telegram 文件响应类型无效: %T", result)
		}
		return file.Bytes, nil
	}
}

func (cache *telegramMediaCache) refreshReference(ctx context.Context, api *tg.Client, asset *telegramMediaAsset, location tg.InputFileLocationClass) (tg.InputFileLocationClass, int, error) {
	if asset.channelID == 0 || asset.messageID == 0 {
		return nil, 0, errors.New("Telegram 媒体缺少来源消息，请刷新消息")
	}
	channel, err := cache.manager.channelByID(ctx, api, asset.channelID, 0)
	if err != nil {
		return nil, 0, err
	}
	response, err := api.ChannelsGetMessages(ctx, &tg.ChannelsGetMessagesRequest{Channel: telegramInputChannel(channel), ID: []tg.InputMessageClass{&tg.InputMessageID{ID: asset.messageID}}})
	if err != nil {
		return nil, 0, err
	}
	page, err := telegramUnpackMessages(response)
	if err != nil {
		return nil, 0, err
	}
	for _, item := range page.GetMessages() {
		message, ok := item.(*tg.Message)
		if !ok || message.ID != asset.messageID || !telegramSamePeer(message.PeerID, &tg.PeerChannel{ChannelID: asset.channelID}) {
			continue
		}
		var photos []*tg.Photo
		var document *tg.Document
		switch media := message.Media.(type) {
		case *tg.MessageMediaPhoto:
			if photo, ok := media.Photo.(*tg.Photo); ok {
				photos = append(photos, photo)
			}
		case *tg.MessageMediaDocument:
			document, _ = media.Document.(*tg.Document)
			if photo, ok := media.VideoCover.(*tg.Photo); ok {
				photos = append(photos, photo)
			}
		case *tg.MessageMediaWebPage:
			if page, ok := media.Webpage.(*tg.WebPage); ok {
				if photo, ok := page.Photo.(*tg.Photo); ok {
					photos = append(photos, photo)
				}
			}
		}
		var refreshed tg.InputFileLocationClass
		var dc int
		switch previous := location.(type) {
		case *tg.InputDocumentFileLocation:
			if document != nil && document.ID == previous.ID {
				updated := *previous
				updated.AccessHash, updated.FileReference = document.AccessHash, document.FileReference
				refreshed, dc = &updated, document.DCID
			}
		case *tg.InputPhotoFileLocation:
			for _, photo := range photos {
				if photo.ID == previous.ID {
					updated := *previous
					updated.AccessHash, updated.FileReference = photo.AccessHash, photo.FileReference
					refreshed, dc = &updated, photo.DCID
					break
				}
			}
		}
		if refreshed != nil {
			cache.mu.Lock()
			asset.location, asset.dc = refreshed, dc
			cache.mu.Unlock()
			return refreshed, dc, nil
		}
	}
	return nil, 0, errors.New("Telegram 来源消息已删除或媒体已变更")
}

func (cache *telegramMediaCache) image(ctx context.Context, asset *telegramMediaAsset) ([]byte, error) {
	if err := asset.ctx.Err(); err != nil {
		return nil, err
	}
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	key := asset.key + ":image"
	if data, ok := cache.cached(key); ok {
		return data, nil
	}
	explicitPrivate, _ := ctx.Value(telegramPrivateContextKey{}).(bool)
	mode, _ := ctx.Value(nativeIncognitoKey{}).(string)
	private := asset.private || asset.vault || explicitPrivate || mode == "all"
	return cache.shared(ctx, asset, key, func(ctx context.Context) ([]byte, error) {
		file := filepath.Join(cache.directory, asset.diskKey+".blob")
		if !private {
			data, err := cache.readDisk(file, telegramImageLimit)
			if err == nil && len(data) > 0 && (asset.size <= 0 || int64(len(data)) == asset.size) {
				cache.remember(ctx, key, data)
				return data, nil
			}
			if !os.IsNotExist(err) {
				cache.diskMu.Lock()
				_ = os.Remove(file)
				cache.diskMu.Unlock()
			}
		}
		data, _ := cache.cached(asset.key + ":embedded")
		if data == nil {
			if asset.size > telegramImageLimit {
				return nil, errors.New("Telegram 图片超过缓存上限")
			}
			var output bytes.Buffer
			for offset := int64(0); ; offset += telegramChunkSize {
				block, err := cache.block(ctx, asset, offset)
				if err != nil {
					return nil, err
				}
				if output.Len()+len(block) > telegramImageLimit {
					return nil, errors.New("Telegram 图片超过缓存上限")
				}
				output.Write(block)
				if len(block) < telegramChunkSize || asset.size > 0 && int64(output.Len()) >= asset.size {
					break
				}
			}
			data = output.Bytes()
			if asset.size > 0 && int64(len(data)) != asset.size {
				return nil, io.ErrUnexpectedEOF
			}
		}
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		if !private {
			_ = cache.writeDisk(ctx, file, data)
		}
		cache.remember(ctx, key, data)
		return data, nil
	})
}

func (cache *telegramMediaCache) readDisk(file string, limit int64) ([]byte, error) {
	cache.diskMu.RLock()
	defer cache.diskMu.RUnlock()
	if cache.manager.engine.downloader.incognitoMode() == "all" {
		return nil, os.ErrNotExist
	}
	info, err := os.Lstat(file)
	if err != nil {
		return nil, err
	}
	if !info.Mode().IsRegular() || info.Size() > limit {
		return nil, errors.New("Telegram 媒体缓存文件无效")
	}
	handle, err := os.Open(file)
	if err != nil {
		return nil, err
	}
	defer handle.Close()
	data, err := io.ReadAll(io.LimitReader(handle, limit+1))
	if err != nil {
		return nil, err
	}
	if int64(len(data)) > limit {
		return nil, errors.New("Telegram 媒体缓存文件过大")
	}
	return data, nil
}

func (cache *telegramMediaCache) writeDisk(ctx context.Context, file string, data []byte) error {
	cache.diskMu.Lock()
	defer cache.diskMu.Unlock()
	if err := ctx.Err(); err != nil {
		return err
	}
	if cache.manager.engine.downloader.incognitoMode() == "all" {
		return nil
	}
	if err := telegramCacheWrite(file, data); err != nil {
		return err
	}
	cache.diskWriteBytes += len(data)
	cache.diskWriteCount++
	if cache.diskWriteBytes >= 16<<20 || cache.diskWriteCount >= 32 {
		if err := cache.pruneDisk(); err != nil {
			return err
		}
		cache.diskWriteBytes, cache.diskWriteCount = 0, 0
	}
	return nil
}

func (cache *telegramMediaCache) pruneDisk() error {
	entries, err := os.ReadDir(cache.directory)
	if err != nil {
		return err
	}
	var files []os.FileInfo
	var total int64
	for _, entry := range entries {
		if !strings.HasSuffix(entry.Name(), ".blob") && !strings.HasSuffix(entry.Name(), ".chunk") {
			continue
		}
		info, err := entry.Info()
		if err != nil {
			return err
		}
		if !info.Mode().IsRegular() {
			continue
		}
		total += info.Size()
		files = append(files, info)
	}
	sort.Slice(files, func(i, j int) bool { return files[i].ModTime().Before(files[j].ModTime()) })
	for _, file := range files {
		if total <= telegramDiskCacheLimit {
			break
		}
		if err := os.Remove(filepath.Join(cache.directory, file.Name())); err != nil {
			return err
		}
		total -= file.Size()
	}
	return nil
}

func (cache *telegramMediaCache) clearMemory() {
	cache.mu.Lock()
	cache.cancelMediaPrefetchLocked()
	cache.cancel()
	cache.ctx, cache.cancel = context.WithCancel(context.Background())
	cache.epoch++
	cache.clearEpoch = cache.epoch
	clear(cache.revokedChannels)
	clear(cache.assets)
	clear(cache.identities)
	clear(cache.flights)
	clear(cache.blocks)
	cache.lru.Init()
	cache.bytes = 0
	cache.mu.Unlock()
}

func (cache *telegramMediaCache) clearPrivate(channelIDs []int64) {
	cache.mu.Lock()
	defer cache.mu.Unlock()
	cache.cancelMediaPrefetchLocked()
	cache.epoch++
	cache.revokedChannels = make(map[int64]bool, len(channelIDs))
	for _, id := range channelIDs {
		cache.revokedChannels[id] = true
	}
	revoked := map[string]bool{}
	for key, asset := range cache.assets {
		if asset.vault || cache.revokedChannels[asset.channelID] {
			asset.cancel()
			revoked[key] = true
			delete(cache.assets, key)
		}
	}
	for identity, key := range cache.identities {
		if revoked[key] {
			delete(cache.identities, identity)
		}
	}
	for key, entry := range cache.blocks {
		token, _, _ := strings.Cut(key, ":")
		if revoked[token] {
			cache.bytes -= len(entry.Value.(telegramCacheEntry).data)
			cache.lru.Remove(entry)
			delete(cache.blocks, key)
		}
	}
	for key, flight := range cache.flights {
		token, _, _ := strings.Cut(key, ":")
		if revoked[token] {
			flight.cancel()
			delete(cache.flights, key)
		}
	}
}

func (cache *telegramMediaCache) cancelSaves() {
	cache.mu.Lock()
	defer cache.mu.Unlock()
	for _, cancel := range cache.saves {
		cancel()
	}
}

func (cache *telegramMediaCache) clear() error {
	cache.clearMemory()
	cache.diskMu.Lock()
	defer cache.diskMu.Unlock()
	cache.diskWriteBytes, cache.diskWriteCount = 0, 0
	return os.RemoveAll(cache.directory)
}

type telegramMediaReader struct {
	ctx            context.Context
	cache          *telegramMediaCache
	asset          *telegramMediaAsset
	position       int64
	readAhead      bool
	readStart      int64
	prefetchNext   int64
	prefetchCtx    context.Context
	cancelPrefetch context.CancelFunc
}

func (reader *telegramMediaReader) Seek(offset int64, whence int) (int64, error) {
	next := offset
	switch whence {
	case io.SeekStart:
	case io.SeekCurrent:
		next += reader.position
	case io.SeekEnd:
		next += reader.asset.size
	default:
		return 0, errors.New("Telegram 文件 Seek 模式无效")
	}
	if next < 0 {
		return 0, errors.New("Telegram 文件偏移不能为负数")
	}
	if next != reader.position {
		reader.readStart = next
		if reader.cancelPrefetch != nil {
			reader.cancelPrefetch()
			reader.cancelPrefetch = nil
		}
	}
	reader.position = next
	return next, nil
}

func (reader *telegramMediaReader) Read(output []byte) (int, error) {
	if err := reader.ctx.Err(); err != nil {
		return 0, err
	}
	if len(output) == 0 {
		return 0, nil
	}
	if reader.position >= reader.asset.size {
		return 0, io.EOF
	}
	offset := reader.position / telegramChunkSize * telegramChunkSize
	data, err := reader.cache.block(reader.ctx, reader.asset, offset)
	if err != nil {
		return 0, err
	}
	index := reader.position - offset
	if index >= int64(len(data)) {
		return 0, io.ErrUnexpectedEOF
	}
	remaining := min(int64(len(data))-index, reader.asset.size-reader.position)
	n := copy(output, data[index:index+remaining])
	reader.position += int64(n)
	if reader.readAhead && reader.position-reader.readStart >= 64<<10 {
		if reader.cancelPrefetch == nil {
			reader.prefetchCtx, reader.cancelPrefetch = context.WithCancel(reader.ctx)
			reader.prefetchNext = offset + telegramChunkSize
		}
		reader.prefetchNext = max(reader.prefetchNext, offset+telegramChunkSize)
		for reader.prefetchNext < min(reader.asset.size, offset+4*telegramChunkSize) {
			if !reader.cache.prefetch(reader.prefetchCtx, reader.asset, reader.prefetchNext) {
				break
			}
			reader.prefetchNext += telegramChunkSize
		}
	}
	return n, nil
}

func (cache *telegramMediaCache) serve(writer http.ResponseWriter, request *http.Request, key string) {
	host, _, err := net.SplitHostPort(request.RemoteAddr)
	if err != nil || !net.ParseIP(host).IsLoopback() {
		http.Error(writer, "仅允许本机访问", http.StatusForbidden)
		return
	}
	asset, ok := cache.asset(key)
	if !ok {
		http.Error(writer, "Telegram 媒体已过期", http.StatusGone)
		return
	}
	ctx, cancel := context.WithCancel(request.Context())
	defer cancel()
	stop := context.AfterFunc(asset.ctx, cancel)
	defer stop()
	writer.Header().Set("Content-Type", asset.mime)
	writer.Header().Set("Cache-Control", "no-store")
	writer.Header().Set("X-Content-Type-Options", "nosniff")
	writer.Header().Set("Accept-Ranges", "bytes")
	if asset.image {
		data, err := cache.image(ctx, asset)
		if err != nil {
			http.Error(writer, "Telegram 图片加载失败", http.StatusBadGateway)
			return
		}
		http.ServeContent(writer, request, asset.name, time.Time{}, bytes.NewReader(data))
		return
	}
	if asset.mime == "video/mp4" && request.Method == http.MethodGet &&
		telegramStartupMP4Range(request.Header.Get("Range")) &&
		asset.size > telegramChunkSize {
		tail := (asset.size - 1) / telegramChunkSize * telegramChunkSize
		cache.prefetch(ctx, asset, tail)
		if asset.size > 2*telegramChunkSize {
			beforeTail := tail - telegramChunkSize
			cache.prefetch(ctx, asset, beforeTail)
			if beforeTail != telegramChunkSize {
				cache.prefetch(ctx, asset, telegramChunkSize)
			}
		}
	}
	reader := &telegramMediaReader{ctx: ctx, cache: cache, asset: asset, readAhead: true}
	http.ServeContent(writer, request, asset.name, time.Time{}, reader)
}

func telegramStartupMP4Range(header string) bool {
	if header == "" {
		return true
	}
	spec, ok := strings.CutPrefix(strings.TrimSpace(header), "bytes=")
	if !ok || strings.Contains(spec, ",") {
		return false
	}
	startText, endText, ok := strings.Cut(strings.TrimSpace(spec), "-")
	if !ok || startText != "0" {
		return false
	}
	if endText == "" {
		return true
	}
	end, err := strconv.ParseInt(endText, 10, 64)
	return err == nil && end >= 64<<10
}

func (manager *telegramManager) saveMedia(ctx context.Context, input nativeInput) (any, error) {
	asset, ok := manager.media.asset(input.MediaKey)
	if !ok {
		return nil, errors.New("Telegram 媒体已过期，请刷新消息")
	}
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	stop := context.AfterFunc(asset.ctx, cancel)
	defer stop()
	if input.Private {
		ctx = context.WithValue(ctx, telegramPrivateContextKey{}, true)
	}
	manager.media.mu.Lock()
	manager.media.nextSave++
	saveID := manager.media.nextSave
	manager.media.saves[saveID] = cancel
	manager.media.mu.Unlock()
	defer func() {
		manager.media.mu.Lock()
		delete(manager.media.saves, saveID)
		manager.media.mu.Unlock()
	}()
	destination := input.File
	if destination == "" {
		manager.engine.downloads.mu.Lock()
		root := manager.engine.downloads.root
		manager.engine.downloads.mu.Unlock()
		destination = filepath.Join(root, "Telegram", telegramMediaFileName(asset.name))
	}
	if !filepath.IsAbs(destination) || filepath.Base(destination) == "." {
		return nil, errors.New("保存路径必须为绝对文件路径")
	}
	destination, err := telegramMediaSavePath(manager.engine, destination)
	if err != nil {
		return nil, err
	}
	if err := os.MkdirAll(filepath.Dir(destination), 0700); err != nil {
		return nil, err
	}
	destination, err = telegramMediaSavePath(manager.engine, destination)
	if err != nil {
		return nil, err
	}
	file, err := os.OpenFile(destination, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0600)
	if input.File == "" {
		original := destination
		extension := filepath.Ext(original)
		stem := strings.TrimSuffix(original, extension)
		for suffix := 1; os.IsExist(err); suffix++ {
			if err := ctx.Err(); err != nil {
				return nil, err
			}
			destination = fmt.Sprintf("%s (%d)%s", stem, suffix, extension)
			file, err = os.OpenFile(destination, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0600)
		}
	}
	if err != nil {
		return nil, err
	}
	completed := false
	defer func() {
		_ = file.Close()
		if !completed {
			_ = os.Remove(destination)
		}
	}()
	var source io.Reader = &telegramMediaReader{ctx: ctx, cache: manager.media, asset: asset}
	if asset.image {
		data, err := manager.media.image(ctx, asset)
		if err != nil {
			return nil, err
		}
		source = bytes.NewReader(data)
	}
	n, err := io.CopyBuffer(file, source, make([]byte, 64<<10))
	if err != nil {
		return nil, err
	}
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	if err := file.Sync(); err != nil {
		return nil, err
	}
	if err := file.Close(); err != nil {
		return nil, err
	}
	completed = true
	return map[string]any{"file": destination, "bytes": n}, nil
}

func telegramMediaFileName(name string) string {
	name = filepath.Base(strings.ReplaceAll(name, "\\", "/"))
	name = strings.Map(func(r rune) rune {
		if r < 0x20 || r == 0x7f || strings.ContainsRune(`:*?"<>|`, r) {
			return '_'
		}
		return r
	}, name)
	name = strings.TrimRight(name, " .")
	if name == "" {
		return "telegram-media"
	}
	stem, _, _ := strings.Cut(strings.ToUpper(name), ".")
	if nativeReservedFileNames[strings.TrimRight(stem, " ")] || stem == "CONIN$" || stem == "CONOUT$" {
		name = "_" + name
	}
	return name
}

func telegramMediaSavePath(engine *nativeEngine, destination string) (string, error) {
	parent, err := telegramResolveMediaDirectory(filepath.Dir(destination))
	if err != nil {
		return "", err
	}
	resolvedDestination := filepath.Join(parent, filepath.Base(destination))
	for _, root := range []string{engine.directory, engine.cacheDirectory} {
		resolvedRoot, err := telegramResolveMediaDirectory(root)
		if err != nil {
			return "", err
		}
		if nativePathInside(root, destination) || nativePathInside(resolvedRoot, resolvedDestination) {
			return "", errors.New("不能保存到应用数据或缓存目录")
		}
	}
	return resolvedDestination, nil
}

func telegramResolveMediaDirectory(parent string) (string, error) {
	var missing []string
	for {
		resolved, err := filepath.EvalSymlinks(parent)
		if err == nil {
			parent = resolved
			break
		}
		if !os.IsNotExist(err) || filepath.Dir(parent) == parent {
			return "", err
		}
		if info, statErr := os.Lstat(parent); statErr == nil && info.Mode()&os.ModeSymlink != 0 {
			return "", errors.New("保存目录包含无法解析的符号链接")
		} else if statErr != nil && !os.IsNotExist(statErr) {
			return "", statErr
		}
		missing = append(missing, filepath.Base(parent))
		parent = filepath.Dir(parent)
	}
	for index := len(missing) - 1; index >= 0; index-- {
		parent = filepath.Join(parent, missing[index])
	}
	return parent, nil
}
